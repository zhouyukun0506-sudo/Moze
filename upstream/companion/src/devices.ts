// Paired phones. The harness trusts loopback, so off loopback a device token is
// the credential. Only its SHA-256 is stored: a stolen devices.json is not a
// stolen fleet.
import { createHash, randomBytes, randomInt, randomUUID, timingSafeEqual } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

import { DATA_DIR, ensureDataDir, writeFileAtomic } from "./state.ts";

/** Fine-grained per-device grants were introduced in companion protocol 2. A
 * phone confirms support on pairing and with an authenticated request header;
 * older clients stay restricted for these capabilities and get an upgrade
 * hint instead of silently receiving broader access. */
export const CLIENT_CAPABILITIES_VERSION = 2;
export const CLIENT_CAPABILITIES_HEADER = "x-moze-client-capabilities";

/** Capabilities the computer owner can grant or revoke per paired device. */
export type DeviceCapability =
  | "cloudDesktop"
  | "browserControl"
  | "desktopView"
  | "desktopControl"
  | "desktopFile"
  | "desktopExec"
  | "continuationHandoff";

/** A positive safe integer advertised by an authenticated client, else 0. */
export function parseClientCapabilities(value: unknown): number {
  const parsed =
    typeof value === "number"
      ? value
      : typeof value === "string" && /^\s*\d{1,6}\s*$/.test(value)
        ? Number(value.trim())
        : NaN;
  return Number.isSafeInteger(parsed) && parsed > 0 ? Math.min(parsed, 1_000_000) : 0;
}

export interface DeviceRecord {
  id: string;
  name: string;
  /** sha256 of the bearer token — never the token itself */
  tokenHash: string;
  createdAt: number;
  lastSeenAt: number;
  /** Off on every new and migrated device until the computer owner enables it. */
  cloudDesktopAccess: boolean;
  /** A separate grant from cloudDesktopAccess: a browser signed into the
   * person's real accounts is a different risk from a disposable VM. Off on
   * every new and migrated device until the computer owner enables it. */
  browserControlAccess: boolean;
  /** Legacy aggregate grant for the embedded Mac desktop. Kept for older
   * callers and persisted records: true while any of the three fine-grained
   * desktop grants below is on. Off on every new and migrated device. */
  desktopAccess: boolean;
  /** View the Mac screen: desktop info/health/frame/stream/h264/windows and
   * macOS permission prompts. Off on every new and migrated device. */
  desktopViewAccess: boolean;
  /** Control input on the Mac: pointer, scroll, keyboard, paste and window
   * focus. Separate from viewing so a held mouse/keyboard grant can be revoked
   * while the screen stays visible. Off on every new and migrated device. */
  desktopControlAccess: boolean;
  /** Transfer files to the Mac (desktop upload append/finish/verify/cancel). */
  desktopFileAccess: boolean;
  /** Explicit continuation handoff grant (draft/location/doc copy between paired devices); never inferred from pairing or remote control. */
  continuationHandoffAccess: boolean;
  /** A separate, stricter assistant grant for shell commands on the Mac desktop
   * (/api/companion/desktop/exec). Off by default; requires at least one Mac
   * desktop grant or cloudDesktopAccess as well. */
  desktopExecAccess: boolean;
  /** Highest fine-grained capability protocol the phone confirmed (2+).
   * 0 for legacy records and phones that never advertised support; those stay
   * denied on the fine-grained desktop surface with an upgrade hint. */
  capabilitiesVersion: number;
  /** "local": Wi-Fi and Tailscale only. The relay never admits it and its psk is never tried there. */
  routes: DeviceRoutes;
  /** First end-to-end encrypted session. From then on its token is refused on the plain listener. */
  e2eAt?: number;
}

export type DeviceRoutes = "any" | "local";

export type PublicDevice = Omit<DeviceRecord, "tokenHash">;

/** A refused `POST /api/pair`: `code` is one of the phone protocol's PairingErrorCode values. */
export interface PairingRefusal {
  error: string;
  code: "pairing_bad_request" | "pairing_not_open" | "pairing_too_many" | "pairing_code_wrong" | "pairing_device_limit" | "pairing_failed";
}

/** `token` rides in the QR, has enough entropy to stand alone and is never
 * persisted. `code` is six digits, so it lives two minutes and dies after a
 * few wrong guesses. Redeeming either burns both. */
export interface PairingWindow {
  code: string;
  token: string;
  expiresAt: number;
  attemptsLeft: number;
}

/** Lets the same request recover a lost response through another advertised
 * address. The token stays memory-only; a replay needs the original pairing
 * credential and the client's request id. */
interface PairingReplay {
  requestId: string;
  credentialHash: string;
  expiresAt: number;
  result: { device: PublicDevice; token: string };
}

const DEVICES_FILE = join(DATA_DIR, "devices.json");
export const PAIRING_TTL_MS = 120_000;
export const MAX_PAIRING_ATTEMPTS = 5;
export const MAX_DEVICES = 20;
/** lastSeen is a UI nicety, not an audit log. */
const LAST_SEEN_WRITE_MS = 60_000;

const sha256 = (value: string) => createHash("sha256").update(value).digest("hex");

/** Constant-time: a plain === leaks a prefix through timing. */
function sameDigest(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  try {
    return timingSafeEqual(Buffer.from(a, "hex"), Buffer.from(b, "hex"));
  } catch {
    return false;
  }
}

function sameCredential(a: string, b: string): boolean {
  const left = Buffer.from(a, "utf8");
  const right = Buffer.from(b, "utf8");
  if (left.length !== right.length) return false;
  return timingSafeEqual(left, right);
}

/** Untrusted display text from the phone. */
export function cleanDeviceName(raw: unknown): string {
  const name = String(raw ?? "")
    // oxlint-disable-next-line no-control-regex -- strips control characters from a display name
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    .trim()
    .slice(0, 60);
  return name || "Companion";
}

/** `0` and negatives would date a device to 1970. */
const timestamp = (value: unknown, fallback: number): number =>
  typeof value === "number" && Number.isFinite(value) && value > 0 ? value : fallback;

/** A record saved before the split only has `desktopAccess`: an explicit old
 * grant maps to all three abilities it covered. New bits default off, and a
 * record with any fine-grained field uses only those booleans. */
function normalizeDesktopGrants(record: Partial<DeviceRecord>): {
  desktopAccess: boolean;
  desktopViewAccess: boolean;
  desktopControlAccess: boolean;
  desktopFileAccess: boolean;
} {
  const hasFineGrained =
    typeof record.desktopViewAccess === "boolean" ||
    typeof record.desktopControlAccess === "boolean" ||
    typeof record.desktopFileAccess === "boolean";
  const legacy = record.desktopAccess === true;
  const desktopViewAccess = hasFineGrained ? record.desktopViewAccess === true : legacy;
  const desktopControlAccess = hasFineGrained ? record.desktopControlAccess === true : legacy;
  const desktopFileAccess = hasFineGrained ? record.desktopFileAccess === true : legacy;
  return {
    desktopViewAccess,
    desktopControlAccess,
    desktopFileAccess,
    desktopAccess: desktopViewAccess || desktopControlAccess || desktopFileAccess,
  };
}

/** `lastSeenAt` falls back to `createdAt`: a device not heard from since
 * pairing was last seen when it paired. */
function normalizeDevice(record: Partial<DeviceRecord> & { id: string; tokenHash: string }): DeviceRecord {
  const createdAt = timestamp(record.createdAt, Date.now());
  return {
    id: record.id,
    tokenHash: record.tokenHash,
    name: cleanDeviceName(record.name),
    createdAt,
    lastSeenAt: timestamp(record.lastSeenAt, createdAt),
    cloudDesktopAccess: record.cloudDesktopAccess === true,
    browserControlAccess: record.browserControlAccess === true,
    ...normalizeDesktopGrants(record),
    continuationHandoffAccess: record.continuationHandoffAccess === true,
    desktopExecAccess: record.desktopExecAccess === true,
    capabilitiesVersion: parseClientCapabilities(record.capabilitiesVersion),
    routes: record.routes === "local" ? "local" : "any",
    ...(typeof record.e2eAt === "number" && record.e2eAt > 0 ? { e2eAt: record.e2eAt } : {}),
  };
}

/** A device saved at pairing whose token was never used: the phone never got its reply, or lost it. Dropped after this. */
export const UNCONFIRMED_DEVICE_MS = 5 * 60_000;

export class DeviceRegistry {
  private devices: DeviceRecord[] = [];
  /** Paired in this run and not yet used; a restart forgets these, and such a device then stays until removed. */
  private unconfirmed = new Map<string, ReturnType<typeof setTimeout>>();
  private droppedListeners = new Set<(id: string) => void>();
  private replacedListeners = new Set<(id: string) => void>();
  // Opaque, process-local UI correlation only. Never derive a handle from
  // a six-digit code or retain a credential for a control-page poll.
  private readonly serverPairingRefs = new WeakMap<PairingWindow, string>();
  private latestReceipt: { ref: string; id: string; until: number } | null = null;
  private window: PairingWindow | null = null;
  /** The window a renewal replaced: still valid until its own expiry, so a phone mid-scan never misses. */
  private previousWindow: PairingWindow | null = null;
  private replay: PairingReplay | null = null;
  private replayExpiryTimer: ReturnType<typeof setTimeout> | null = null;
  private lastSeenWrites = new Map<string, number>();
  /** devices.json exists but could not be read: "no devices" is a guess. */
  private unreadable = false;
  private changeListeners = new Set<() => void>();

  /** Pairing, removal, a route restriction, or a pairing window opening or closing. */
  onChange(listener: () => void): () => void {
    this.changeListeners.add(listener);
    return () => this.changeListeners.delete(listener);
  }

  /** A device dropped because its phone never used it. */
  onDropped(listener: (id: string) => void): void {
    this.droppedListeners.add(listener);
  }

  /** The phone holds the token: it authenticated with it, or opened an encrypted session keyed by it. */
  confirm(id: string): void {
    const timer = this.unconfirmed.get(id);
    if (!timer) return;
    clearTimeout(timer);
    this.unconfirmed.delete(id);
  }

  private changed(): void {
    for (const listener of this.changeListeners) listener();
  }

  /** Records, token hashes included: the E2E layer derives each psk and admission value from them. */
  records(): readonly DeviceRecord[] {
    return this.devices;
  }

  /** Only `id` and `tokenHash` make a record a device; the rest is display and
   * gets defaults. */
  constructor() {
    try {
      const parsed = JSON.parse(readFileSync(DEVICES_FILE, "utf8"));
      if (Array.isArray(parsed?.devices)) {
        this.devices = parsed.devices
          .filter(
            (d: unknown): d is Partial<DeviceRecord> & { id: string; tokenHash: string } =>
              typeof (d as DeviceRecord)?.id === "string" &&
              typeof (d as DeviceRecord)?.tokenHash === "string",
          )
          .map(normalizeDevice);
      } else {
        this.unreadable = true;
      }
    } catch (error) {
      this.unreadable = (error as NodeJS.ErrnoException)?.code !== "ENOENT";
    }
  }

  /** Atomic: a torn file reads as empty and would sign every phone out. */
  private persist() {
    ensureDataDir();
    writeFileAtomic(DEVICES_FILE, JSON.stringify({ devices: this.devices }, null, 2));
    this.unreadable = false;
  }

  list(): PublicDevice[] {
    return this.devices.map(({ tokenHash: _tokenHash, ...rest }) => rest);
  }

  /** Until the next successful save. The list is then empty only because
   * nothing could be read, so it must not read as "nothing is paired". */
  devicesUnreadable(): boolean {
    return this.unreadable;
  }

  count(): number {
    return this.devices.length;
  }

  private pairingReference(window: PairingWindow): string {
    let ref = this.serverPairingRefs.get(window);
    if (!ref) {
      ref = randomUUID();
      this.serverPairingRefs.set(window, ref);
    }
    return ref;
  }

  isAwaitingConfirmation(id: string): boolean {
    return this.unconfirmed.has(id);
  }

  /** A redeemed QR is pending until a phone proves that it received the
   * credential. A cancelled, replaced, disconnected or lost response must
   * never be reported as success just because the pairing window closed. */
  pairingProgress(window: PairingWindow | null) {
    const last = this.latestReceipt;
    const receipt = last && last.until > Date.now() && this.devices.some((d) => d.id === last.id)
      ? { ref: last.ref, id: last.id, confirmed: !this.isAwaitingConfirmation(last.id) }
      : null;
    return { openRef: window ? this.pairingReference(window) : null, receipt };
  }

  /** The newest window. Expiry is evaluated on read. */
  pairing(): PairingWindow | null {
    return this.pairingWindows()[0] ?? null;
  }

  /** Newest first: at most the current window and the one a renewal replaced. */
  pairingWindows(): PairingWindow[] {
    const now = Date.now();
    let expired = false;
    if (this.previousWindow && this.previousWindow.expiresAt <= now) {
      this.previousWindow = null;
      expired = true;
    }
    if (this.window && this.window.expiresAt <= now) {
      this.window = this.previousWindow;
      this.previousWindow = null;
      expired = true;
    }
    if (expired) this.changed();
    return [this.window, this.previousWindow].filter((window): window is PairingWindow => window !== null);
  }

  /** A fresh code while the pairing screen stays open; the one before keeps its remaining time. */
  renewPairing(): PairingWindow {
    const current = this.pairing();
    const next = this.newWindow();
    this.previousWindow = current;
    this.window = next;
    this.changed();
    return next;
  }

  /** `randomInt`, not `Math.random`: the code is a credential. */
  private newWindow(): PairingWindow {
    return {
      code: String(randomInt(0, 1_000_000)).padStart(6, "0"),
      token: `omb_pair_${randomBytes(32).toString("base64url")}`,
      expiresAt: Date.now() + PAIRING_TTL_MS,
      attemptsLeft: MAX_PAIRING_ATTEMPTS,
    };
  }

  /** Replaces any open window. */
  openPairing(): PairingWindow {
    this.clearReplay();
    this.previousWindow = null;
    this.window = this.newWindow();
    this.changed();
    return this.window;
  }

  /** With a token: the newest window's closes both; the replaced one's closes only that one. */
  closePairing(expectedToken?: string): boolean {
    const [newest, previous] = this.pairingWindows();
    if (expectedToken !== undefined && newest?.token !== expectedToken) {
      if (!previous || previous.token !== expectedToken) return false;
      this.previousWindow = null;
      this.changed();
      return true;
    }
    const wasOpen = newest !== undefined;
    this.window = null;
    this.previousWindow = null;
    this.clearReplay();
    if (wasOpen) this.changed();
    return true;
  }

  /** Erase the only in-memory copy of an issued token. Timed, so an expired
   * recovery window never leaves a raw bearer in a long-lived process. */
  private clearReplay() {
    this.replay = null;
    if (this.replayExpiryTimer) clearTimeout(this.replayExpiryTimer);
    this.replayExpiryTimer = null;
  }

  /** A device replaced by a re-pairing, after the save that removed it. */
  onReplaced(listener: (id: string) => void): void {
    this.replacedListeners.add(listener);
  }

  private deviceWithToken(token: unknown): DeviceRecord | undefined {
    if (typeof token !== "string" || !token) return undefined;
    const hash = sha256(token);
    return this.devices.find((d) => sameDigest(d.tokenHash, hash));
  }

  /** A client that supplies a request id may repeat the same redemption until
   * the window's original expiry. There is no general token-read endpoint.
   *
   * `replacesToken`: the token this phone already holds here. Its device is removed in the same save, so re-pairing
   * never grows the list. Security: it acts only after a valid pairing credential, and only for a holder of that
   * token, who could already use everything that device can; the new device starts with a fresh pairing's grants.
   * An unknown token is ignored and the reply is the same either way. */
  redeem(
    credential: string,
    name: unknown,
    pairRequestId?: unknown,
    replacesToken?: unknown,
    capabilitiesVersion?: unknown,
  ): { device: PublicDevice; token: string } | PairingRefusal {
    const presented = String(credential ?? "");
    const requestId =
      typeof pairRequestId === "string" && /^[A-Za-z0-9._-]{16,128}$/.test(pairRequestId)
        ? pairRequestId
        : null;

    if (this.replay && this.replay.expiresAt <= Date.now()) this.clearReplay();
    if (
      requestId &&
      this.replay &&
      sameCredential(this.replay.requestId, requestId) &&
      sameDigest(this.replay.credentialHash, sha256(presented))
    ) {
      return this.replay.result;
    }

    const windows = this.pairingWindows();
    const window = windows.find((candidate) => sameCredential(candidate.code, presented) || sameCredential(candidate.token, presented));
    if (windows.length === 0) return { error: "no pairing is in progress — open Phone settings on your computer", code: "pairing_not_open" };
    if (!window) {
      // Every open window pays for a wrong guess: without burning them, six digits is seconds of guessing.
      for (const open of windows) open.attemptsLeft -= 1;
      if (windows.some((open) => open.attemptsLeft <= 0)) {
        this.closePairing();
        return { error: "too many incorrect codes — start pairing again", code: "pairing_too_many" };
      }
      return { error: "that pairing credential is not right", code: "pairing_code_wrong" };
    }
    // After the code check: a full fleet must not answer wrong guesses, which
    // would leak state and cost no attempts.
    const replaced = this.deviceWithToken(replacesToken);
    if (this.devices.length - (replaced ? 1 : 0) >= MAX_DEVICES) {
      return { error: "too many paired devices — remove an old phone on your computer first", code: "pairing_device_limit" };
    }
    // Consume every open window without clearing a replay; `closePairing` clears both.
    this.window = null;
    this.previousWindow = null;

    const token = `omb_${randomBytes(32).toString("base64url")}`;
    const device: DeviceRecord = {
      id: randomUUID(),
      name: cleanDeviceName(name),
      tokenHash: sha256(token),
      createdAt: Date.now(),
      lastSeenAt: Date.now(),
      cloudDesktopAccess: false,
      browserControlAccess: false,
      desktopAccess: false,
      desktopViewAccess: false,
      desktopControlAccess: false,
      desktopFileAccess: false,
      continuationHandoffAccess: false,
      desktopExecAccess: false,
      capabilitiesVersion: parseClientCapabilities(capabilitiesVersion),
      // The owner's restriction carries over; a grant never does.
      routes: replaced?.routes ?? "any",
    };
    const previous = this.devices;
    this.devices = [...previous.filter((d) => d !== replaced), device];
    // Unlike lastSeenAt, a failed write rolls the registration back: a device
    // only in memory is paired until the next restart, then silently is not.
    try {
      this.persist();
    } catch (e) {
      this.devices = previous;
      return { error: `could not save the pairing: ${(e as Error).message}`, code: "pairing_failed" };
    }
    if (replaced) {
      this.lastSeenWrites.delete(replaced.id);
      this.confirm(replaced.id);
    }
    this.changed();
    if (replaced) for (const listener of this.replacedListeners) listener(replaced.id);
    const unconfirmed = setTimeout(() => {
      this.unconfirmed.delete(device.id);
      try {
        if (!this.revoke(device.id)) return;
      } catch {
        return;
      }
      for (const listener of this.droppedListeners) listener(device.id);
    }, UNCONFIRMED_DEVICE_MS);
    unconfirmed.unref?.();
    this.unconfirmed.set(device.id, unconfirmed);
    this.latestReceipt = {
      ref: this.pairingReference(window), id: device.id, until: Date.now() + UNCONFIRMED_DEVICE_MS,
    };
    const { tokenHash: _tokenHash, ...pub } = device;
    const result = { device: pub, token };
    if (requestId) {
      this.replay = {
        requestId,
        credentialHash: sha256(presented),
        expiresAt: window.expiresAt,
        result,
      };
      this.replayExpiryTimer = setTimeout(
        () => this.clearReplay(),
        Math.max(0, window.expiresAt - Date.now()),
      );
      this.replayExpiryTimer.unref?.();
    }
    return result;
  }

  authenticate(token: string | undefined): DeviceRecord | null {
    if (!token) return null;
    const hash = sha256(token);
    const device = this.devices.find((d) => sameDigest(d.tokenHash, hash));
    if (!device) return null;
    this.confirm(device.id);
    const now = Date.now();
    if (now - (this.lastSeenWrites.get(device.id) ?? 0) > LAST_SEEN_WRITE_MS) {
      device.lastSeenAt = now;
      this.lastSeenWrites.set(device.id, now);
      // A failed lastSeenAt write must never stop a valid token authenticating.
      try {
        this.persist();
      } catch {
      }
    }
    return device;
  }

  /** False when nothing matched, so the page cannot report a no-op as success. */
  revoke(id: string): boolean {
    const previous = this.devices;
    this.devices = previous.filter((d) => d.id !== id);
    if (this.devices.length === previous.length) return false;
    try {
      this.persist();
    } catch (error) {
      this.devices = previous;
      throw error;
    }
    this.lastSeenWrites.delete(id);
    this.confirm(id);
    this.changed();
    return true;
  }

  setRoutes(id: string, routes: DeviceRoutes): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = device.routes;
    device.routes = routes;
    try {
      this.persist();
    } catch (error) {
      device.routes = previous;
      throw error;
    }
    this.changed();
    return true;
  }

  /** Once: the first end-to-end session ratchets this device off the plain listener for good. */
  markE2E(id: string): void {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device || device.e2eAt) return;
    device.e2eAt = Date.now();
    try {
      this.persist();
    } catch {
      // Kept in memory; the next successful write saves it.
    }
  }

  /** Per device, so one phone does not inherit another's permission. */
  setCloudDesktopAccess(id: string, allowed: boolean): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = device.cloudDesktopAccess;
    device.cloudDesktopAccess = allowed;
    try {
      this.persist();
    } catch (error) {
      device.cloudDesktopAccess = previous;
      throw error;
    }
    return true;
  }

  setBrowserControlAccess(id: string, allowed: boolean): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = device.browserControlAccess;
    device.browserControlAccess = allowed;
    try {
      this.persist();
    } catch (error) {
      device.browserControlAccess = previous;
      throw error;
    }
    return true;
  }

  /** Legacy aggregate: enables or revokes all three fine-grained desktop grants. */
  setDesktopAccess(id: string, allowed: boolean): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = {
      desktopAccess: device.desktopAccess,
      desktopViewAccess: device.desktopViewAccess,
      desktopControlAccess: device.desktopControlAccess,
      desktopFileAccess: device.desktopFileAccess,
    };
    device.desktopViewAccess = allowed;
    device.desktopControlAccess = allowed;
    device.desktopFileAccess = allowed;
    device.desktopAccess = allowed;
    try {
      this.persist();
    } catch (error) {
      Object.assign(device, previous);
      throw error;
    }
    return true;
  }

  private setDesktopGrant(
    id: string,
    grant: "desktopViewAccess" | "desktopControlAccess" | "desktopFileAccess",
    allowed: boolean,
  ): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = {
      desktopAccess: device.desktopAccess,
      desktopViewAccess: device.desktopViewAccess,
      desktopControlAccess: device.desktopControlAccess,
      desktopFileAccess: device.desktopFileAccess,
    };
    device[grant] = allowed;
    device.desktopAccess = device.desktopViewAccess || device.desktopControlAccess || device.desktopFileAccess;
    try {
      this.persist();
    } catch (error) {
      Object.assign(device, previous);
      throw error;
    }
    return true;
  }

  /** Host UI only: view the Mac screen; revoking it leaves control/file grants intact. */
  setDesktopViewAccess(id: string, allowed: boolean): boolean {
    return this.setDesktopGrant(id, "desktopViewAccess", allowed);
  }

  /** Host UI only: control Mac input; revoking it keeps picture streams available. */
  setDesktopControlAccess(id: string, allowed: boolean): boolean {
    return this.setDesktopGrant(id, "desktopControlAccess", allowed);
  }

  /** Host UI only: upload files to the Mac. */
  setDesktopFileAccess(id: string, allowed: boolean): boolean {
    return this.setDesktopGrant(id, "desktopFileAccess", allowed);
  }

  /** Host UI only: bidirectional continuation handoff is an independent content grant, off by default. */
  setContinuationHandoffAccess(id: string, allowed: boolean): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = device.continuationHandoffAccess;
    device.continuationHandoffAccess = allowed;
    try {
      this.persist();
    } catch (error) {
      device.continuationHandoffAccess = previous;
      throw error;
    }
    return true;
  }

  /** Host UI only: shell execution is an independent grant, off unless explicitly enabled. */
  setDesktopExecAccess(id: string, allowed: boolean): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    if (!device) return false;
    const previous = device.desktopExecAccess;
    device.desktopExecAccess = allowed;
    try {
      this.persist();
    } catch (error) {
      device.desktopExecAccess = previous;
      throw error;
    }
    return true;
  }

  /** Records the fine-grained capability version an authenticated phone advertised.
   * Never lowers a stored version; a failed save keeps the previous value. */
  confirmClientCapabilities(id: string, version: unknown): boolean {
    const device = this.devices.find((candidate) => candidate.id === id);
    const parsed = parseClientCapabilities(version);
    if (!device || parsed < CLIENT_CAPABILITIES_VERSION || device.capabilitiesVersion >= parsed) return false;
    const previous = device.capabilitiesVersion;
    device.capabilitiesVersion = parsed;
    try {
      this.persist();
    } catch (error) {
      device.capabilitiesVersion = previous;
      throw error;
    }
    return true;
  }
}

/** The scheme is case-insensitive (RFC 7235 §2.1). A header with nothing after
 * the scheme is `undefined`, never "". */
export function bearerToken(header: string | undefined): string | undefined {
  if (!header) return undefined;
  const match = /^Bearer[ \t]+(.+)$/i.exec(header.trim());
  return match ? match[1].trim() || undefined : undefined;
}
