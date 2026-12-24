// A loopback-only page for pairing and revoking devices. Never serve it
// anywhere else: it is the control plane the companion listener withholds
// from phones. Every route but the page itself needs the per-launch control
// token, which only the launching app and the link the sidecar prints carry.
import { randomBytes, timingSafeEqual } from "node:crypto";
import { createServer, type Server, type ServerResponse } from "node:http";

import { readPhoneRelayBody, relayId, type ContinuationHandoffStore, type PhoneRelay } from "./phone-relay.ts";
import {
  CLIENT_CAPABILITIES_VERSION,
  type DeviceCapability,
  type DeviceRegistry,
  type DeviceRoutes,
} from "./devices.ts";
import type { E2EDescriptor } from "./e2e/descriptor.ts";
import type { LiveRoute } from "./e2e/registry.ts";
import { companionEndpointCandidates, hostedCompanionUrl } from "./endpoints.ts";
import { directRoutes, routedAddresses } from "./direct-routes.ts";
import { lanInterfaces, tailnetName, tailscaleAddress } from "./listener.ts";
import { defaultHostName } from "./mdns.ts";
import { hostFirewall, type HostFirewall } from "./host-firewall.ts";
import { publicNetworks } from "./windows-network.ts";

export const CONTROL_TOKEN_HEADER = "x-openmausbot-control-token";

export interface ControlOptions {
  phoneRelay?: PhoneRelay;
  continuationHandoffs?: ContinuationHandoffStore;
  phoneWorkspaceSnapshot?: (id: string) => unknown | null;
  devices: DeviceRegistry;
  /** Null until the launching app has sent it: every route but the page answers 403. */
  controlToken: () => string | null;
  companionPort: number;
  /** HPKE recipient public key shown in pairing QRs; the private key never
   * leaves Electron's encrypted store. */
  secretPublicKey?: () => string | null;
  hostedUrl?: () => string | null;
  /** Electron publishes a route after its connector health check succeeds
   * and withdraws it on connector loss. */
  setHostedUrl?: (url: string | null) => void;
  discovery: () => { advertising: boolean; name: string };
  connectedDeviceIds?: () => string[];
  /** Terminate every event stream and viewer relay session a device owns. */
  disconnectDevice?: (deviceId: string) => void;
  /** Revoke one fine-grained capability's streams and release held input for
   * control without tearing down unrelated streams. */
  revokeCapability?: (deviceId: string, capability: DeviceCapability) => void;
  /** Revoked, not merely changed: the harness ends the Live call that phone holds. */
  revoked?: (deviceId: string) => void;
  /** `PUT /routes` from the desktop app: which direct ways in are on, and the tailnet name it learned. */
  setDirectRoutes?: (body: unknown) => boolean;
  publicNetworks?: () => ReadonlySet<string>;
  /** Linux: a host firewall that likely drops a phone on the device port. */
  hostFirewall?: (port: number) => HostFirewall | null;
  /** End-to-end status; absent or `enabled: false` while it is off. */
  e2e?: () => E2EStatus;
  /** The best live encrypted route of each connected device. */
  liveRoutes?: () => Record<string, LiveRoute>;
  /** After a device's allowed routes change: the relay admission set and its relay sessions follow. */
  routesChanged?: (deviceId: string, routes: DeviceRoutes) => void;
  /** A standalone sidecar's relay identity and token (`PUT /e2e/relay`); false when refused. */
  setRelay?: (body: unknown) => boolean;
  /** SHA-256 fingerprint of the direct listener's self-signed TLS certificate, if enabled. */
  tlsFingerprint?: () => string | null;
  /** True when TLS was requested: plaintext must never fall back silently. */
  tlsRequired?: () => boolean;
  /** Why TLS could not initialize, when required and unavailable. */
  tlsError?: () => string | null;
  /** True when the certificate changed since the last verified identity. */
  tlsIdentityChanged?: () => boolean;
  /** Records that the new certificate was verified and phones re-paired. */
  acknowledgeTlsIdentity?: () => boolean;
  /** Whether the device listener is actually bound. */
  directListening?: () => boolean;
}

export interface E2EStatus {
  enabled: boolean;
  relay: "connected" | "connecting" | "off";
  node: string | null;
  /** Why the relay's control socket is not connected; null once the relay acknowledged it. */
  relayProblem?: "no_answer" | "token_refused" | "busy" | "unreachable" | "replaced" | null;
  /** What the pairing QR carries as `e2e`. */
  descriptor: E2EDescriptor | null;
}

/** A bracketed IPv6 literal has colons of its own. A malformed authority comes
 * back unchanged, so it fails the allowlist instead of skipping it. */
export function hostOf(authority: string): string {
  if (!authority.startsWith("[")) return authority.split(":")[0].toLowerCase();
  const end = authority.indexOf("]");
  // Only a port may follow the bracket, or `[::1].evil.example` unwraps to `::1`.
  const rest = end > 1 ? authority.slice(end + 1) : "";
  const bracketed = end > 1 && (rest === "" || /^:\d+$/.test(rest));
  return (bracketed ? authority.slice(1, end) : authority).toLowerCase();
}

/** `[::1]` too: `new URL()` keeps the brackets on an IPv6 hostname. */
const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "::1", "[::1]"]);

/** Absent counts as yes: non-browser clients send no Origin. An opaque "null"
 * origin fails, and parsing (not prefix-matching) refuses
 * `https://127.0.0.1.evil.example`. The caller also requires this server's own
 * origin. */
export function originIsLoopback(origin: string | undefined): boolean {
  if (!origin) return true;
  try {
    return LOOPBACK_HOSTS.has(new URL(origin).hostname.toLowerCase());
  } catch {
    return false;
  }
}

/** Null when the desktop app launched this sidecar: it sends the token over its private port, and the control port
 * opens only then. Standing alone, the token is OMB_CONTROL_TOKEN when a script chose one, else random. */
export function initialControlToken(env: NodeJS.ProcessEnv, launchedByApp: boolean): string | null {
  if (launchedByApp) return null;
  const chosen = env.OMB_CONTROL_TOKEN ?? "";
  return /^[A-Za-z0-9_-]{43}$/.test(chosen) ? chosen : randomBytes(32).toString("base64url");
}

function tokenMatches(presented: string | string[] | undefined, expected: string | null): boolean {
  if (!expected || typeof presented !== "string") return false;
  const left = Buffer.from(presented);
  const right = Buffer.from(expected);
  return left.length === right.length && timingSafeEqual(left, right);
}

const json = (res: ServerResponse, status: number, body: unknown) => {
  const text = JSON.stringify(body);
  res.writeHead(status, { "content-type": "application/json", "content-length": Buffer.byteLength(text) });
  res.end(text);
};

interface HostedEndpointPayload {
  url: string | null;
}

/** Dependency-free (the packaged sidecar has no node_modules) and exact: one
 * own enumerable `url` property, no extras. */
const isHostedEndpointPayload = (value: unknown): value is HostedEndpointPayload => {
  if (value === null || typeof value !== "object" || Array.isArray(value)) return false;
  const keys = Object.keys(value);
  if (keys.length !== 1 || keys[0] !== "url") return false;
  const url = (value as { url?: unknown }).url;
  return url === null || typeof url === "string";
};

const readHostedEndpoint = (
  req: import("node:http").IncomingMessage,
): Promise<HostedEndpointPayload> =>
  new Promise((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > 4096) {
        reject(new Error("body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("error", reject);
    req.on("end", () => {
      try {
        const parsed: unknown = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        if (!isHostedEndpointPayload(parsed)) throw new Error("invalid shape");
        resolve(parsed);
      } catch {
        reject(new Error("invalid JSON body"));
      }
    });
  });

/** A small JSON body of any shape, for the caller to validate. */
const readSmallJson = (req: import("node:http").IncomingMessage): Promise<unknown> =>
  new Promise((resolve, reject) => {
    let text = "";
    req.setEncoding("utf8");
    req.on("data", (chunk: string) => {
      text += chunk;
      if (text.length > 4096) {
        reject(new Error("body too large"));
        req.destroy();
      }
    });
    req.on("error", reject);
    req.on("end", () => {
      try {
        resolve(JSON.parse(text));
      } catch {
        reject(new Error("invalid JSON body"));
      }
    });
  });

const readContinuationJson = (req: import("node:http").IncomingMessage): Promise<unknown> =>
  new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let bytes = 0;
    req.on("data", (chunk: Buffer) => {
      bytes += chunk.length;
      if (bytes > 384 * 1024) {
        reject(new Error("body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("error", reject);
    req.on("end", () => {
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
      } catch {
        reject(new Error("invalid JSON body"));
      }
    });
  });

const currentHostedUrl = (options: Pick<ControlOptions, "hostedUrl">): string | null =>
  options.hostedUrl?.() ?? null;

/** Best first: the MagicDNS name, the LAN addresses, then the sidecar's mDNS
 * name, which resolves only while it runs. The bare tailnet address is absent:
 * iOS refuses plain HTTP to 100.64/10. */
export function hostCandidates(
  addresses: string[] = routedAddresses(),
  magicDnsName: string | null = tailnetName(),
  bonjourHost: string | null = directRoutes().wifi ? defaultHostName() : null,
): string[] {
  const tailscale = tailscaleAddress(addresses);
  const out: string[] = [];
  if (tailscale && magicDnsName) out.push(magicDnsName);
  for (const address of addresses) {
    if (address !== tailscale) out.push(address);
  }
  if (bonjourHost) out.push(bonjourHost);
  return out;
}

/** Recomputed per request: addresses change when you join another network. */
export function companionState(options: Omit<ControlOptions, "controlToken">) {
  const routed = new Set(routedAddresses());
  const interfaces = lanInterfaces().filter((entry) => routed.has(entry.address));
  const addresses = interfaces.map((entry) => entry.address);
  const tailscale = tailscaleAddress(addresses);
  const lead = interfaces.find((entry) => entry.address !== tailscale) ?? null;
  const name = tailnetName();
  const pairing = options.devices.pairing();
  // Asked only while pairing is open: on Windows the answer is a PowerShell process.
  const publicNetwork = pairing && lead && (options.publicNetworks ?? publicNetworks)().has(lead.name)
    ? lead.name
    : null;
  // Read from /etc only while pairing is open, and only when a Wi-Fi address is offered.
  const firewall = pairing && lead ? (options.hostFirewall ?? hostFirewall)(options.companionPort) : null;
  const secretPublicKey = options.secretPublicKey?.() ?? null;
  const tlsFingerprint = options.tlsFingerprint?.() ?? null;
  const tlsRequired = options.tlsRequired?.() === true;
  const tlsError = options.tlsError?.() ?? null;
  const directListening = options.directListening
    ? options.directListening()
    : !tlsRequired || Boolean(tlsFingerprint);
  const protocol = !directListening ? "disabled" : tlsFingerprint ? "https" : "http";
  const scheme = protocol === "https" ? "https" : "http";
  const routes = directRoutes();
  // A background phone may have no foreground SSE stream at all. Expose
  // only fresh, confirmed, direct-TLS identities; authorization continues to
  // require the exact grant, scope and post-wait pairing checks per request.
  const devices = options.devices.list();
  const delegatedPhoneIds = tlsFingerprint && options.phoneRelay && !options.devices.devicesUnreadable()
    ? devices.filter(device => !device.e2eAt && !options.devices.isAwaitingConfirmation(device.id) &&
        options.phoneRelay?.state(device.id).delegated === true).map(device => device.id)
    : [];
  return {
    // Lets a parent tell this sidecar from an unrelated process on the control port.
    pid: process.pid,
    port: options.companionPort,
    protocol,
    listening: directListening,
    tls: Boolean(tlsFingerprint),
    tlsRequired,
    ...(tlsFingerprint ? { tlsFingerprint } : {}),
    ...(tlsError ? { tlsError } : {}),
    ...(options.tlsIdentityChanged?.() ? { tlsIdentityChanged: true } : {}),
    addresses: directListening ? addresses : [],
    ...(directListening && tailscale ? { tailscale } : {}),
    ...(directListening && tailscale && name ? { tailnetName: name } : {}),
    directRoutes: { wifi: routes.wifi, tailscale: routes.tailscale },
    lan: directListening ? lead?.address ?? null : null,
    // Windows has this network as Public, so its firewall likely drops a phone.
    ...(directListening && publicNetwork ? { publicNetwork } : {}),
    // ufw is on, its rules are readable, and none lets the device port in.
    ...(directListening && firewall ? { hostFirewall: firewall } : {}),
    hosts: directListening ? hostCandidates(addresses, name) : [],
    endpoints: directListening
      ? companionEndpointCandidates(
        options.companionPort,
        addresses,
        name,
        currentHostedUrl(options),
        undefined,
        scheme,
      )
      : [],
    ...(secretPublicKey ? { secretPublicKey } : {}),
    pairing: directListening && pairing ? { code: pairing.code, token: pairing.token, expiresAt: pairing.expiresAt } : null,
    pairingProgress: options.devices.pairingProgress(pairing),
    devices: devices.map((device) => ({
      ...device,
      pending: options.devices.isAwaitingConfirmation(device.id),
      capabilitiesConfirmed: device.capabilitiesVersion >= CLIENT_CAPABILITIES_VERSION,
      route: options.liveRoutes?.()[device.id] ?? null,
    })),
    e2e: options.e2e?.() ?? { enabled: false, relay: "off", node: null, descriptor: null },
    // An empty list from an unreadable file must not read as "nothing paired".
    ...(options.devices.devicesUnreadable() ? { devicesUnreadable: true } : {}),
    connectedDeviceIds: options.connectedDeviceIds?.() ?? [],
    ...(delegatedPhoneIds.length ? {delegatedPhoneIds} : {}),
    discovery: options.discovery(),
  };
}

/** Per-device capability endpoints. Every card lists exactly these grants. */
const GRANT_ROUTES: ReadonlyArray<{
  segment: string;
  capability?: DeviceCapability;
  set: (devices: DeviceRegistry, id: string, allowed: boolean) => boolean;
  error: string;
  needsFineGrainedClient?: boolean;
  /** Legacy all-or-nothing desktop grant; revoking it closes every desktop
   * stream and releases input through the fine-grained capabilities. */
  legacyAll?: boolean;
}> = [
  {
    segment: "cloud-desktop",
    capability: "cloudDesktop",
    set: (devices, id, allowed) => devices.setCloudDesktopAccess(id, allowed),
    error: "could not save cloud desktop access",
  },
  {
    segment: "browser-control",
    capability: "browserControl",
    set: (devices, id, allowed) => devices.setBrowserControlAccess(id, allowed),
    error: "could not save browser control access",
  },
  {
    segment: "desktop-view",
    capability: "desktopView",
    set: (devices, id, allowed) => devices.setDesktopViewAccess(id, allowed),
    error: "could not save screen viewing access",
    needsFineGrainedClient: true,
  },
  {
    segment: "desktop-control",
    capability: "desktopControl",
    set: (devices, id, allowed) => devices.setDesktopControlAccess(id, allowed),
    error: "could not save control input access",
    needsFineGrainedClient: true,
  },
  {
    segment: "desktop-file",
    capability: "desktopFile",
    set: (devices, id, allowed) => devices.setDesktopFileAccess(id, allowed),
    error: "could not save file transfer access",
    needsFineGrainedClient: true,
  },
  {
    segment: "desktop-access",
    set: (devices, id, allowed) => devices.setDesktopAccess(id, allowed),
    error: "could not save desktop access",
    needsFineGrainedClient: true,
    legacyAll: true,
  },
  {
    segment: "desktop-exec",
    capability: "desktopExec",
    set: (devices, id, allowed) => devices.setDesktopExecAccess(id, allowed),
    error: "could not save command execution access",
    needsFineGrainedClient: true,
  },
  {
    segment: "continuation-handoff",
    capability: "continuationHandoff",
    set: (devices, id, allowed) => devices.setContinuationHandoffAccess(id, allowed),
    error: "could not save continuation handoff access",
    needsFineGrainedClient: true,
  },
];

export function createControlServer(options: ControlOptions): Server {
  return createServer((req, res) => {
    let requestUrl: URL;
    try {
      requestUrl = new URL(req.url ?? "/", "http://127.0.0.1");
    } catch {
      return json(res, 400, { error: "invalid request target" });
    }
    const path = requestUrl.pathname;
    const method = req.method ?? "GET";
    const directListening = () =>
      options.directListening ? options.directListening() : !(options.tlsRequired?.() === true && !options.tlsFingerprint?.());
    const listenRefusal = () =>
      directListening() ? null : { error: "TLS is required but could not start; remote device access is disabled" };

    // The bind already makes a non-loopback Host impossible; refused anyway. An
    // absent Host (HTTP/1.0) passes; a present one that parses to nothing fails.
    const authority = String(req.headers.host ?? "");
    const host = hostOf(authority);
    if (authority && !LOOPBACK_HOSTS.has(host)) {
      return json(res, 403, { error: "forbidden: loopback only" });
    }

    // Host stops DNS rebinding, not a page posting here unpreflighted. Only an
    // origin that parses to loopback and matches Host passes, for every method.
    const origin = req.headers.origin;
    if (origin && !(originIsLoopback(origin) && origin === `http://${authority}`)) {
      return json(res, 403, { error: "forbidden: cross-origin request" });
    }

    if (method === "GET" && (path === "/" || path === "/index.html")) {
      const html = page();
      res.writeHead(200, { "content-type": "text/html; charset=utf-8", "content-length": Buffer.byteLength(html) });
      return res.end(html);
    }
    if (!tokenMatches(req.headers[CONTROL_TOKEN_HEADER], options.controlToken())) {
      return json(res, 403, { error: "forbidden: open the companion's control page from the link it printed" });
    }
    if (method === "GET" && path === "/state") return json(res, 200, companionState(options));
    if (path.startsWith("/phone-relay/")) {
      const relay = options.phoneRelay;
      res.setHeader("cache-control", "no-store");
      const route = /^\/phone-relay\/([A-Za-z0-9_-]{1,128})\/(request|state|disconnect|result\/([0-9a-f-]{36}))$/.exec(path);
      const loopback = ["127.0.0.1", "::1", "::ffff:127.0.0.1"].includes(req.socket.remoteAddress ?? "");
      if (!loopback || req.headers.origin !== undefined) return json(res, 403, {error: "private control only"});
      if (!relay || !route || req.url !== path) return json(res, 404, {error: "unavailable"});
      const [, subject, action, id] = route;
      const paired = () => !options.devices.devicesUnreadable() &&
        options.devices.list().some(entry => entry.id === subject && !entry.e2eAt);
      if (!paired()) {
        relay.clear(subject);
        return json(res, 404, {error: "unavailable"});
      }
      if (method === "GET" && action === "state") return json(res, 200, relay.state(subject));
      if (method === "GET" && relayId(id)) {
        const wait = req.headers["x-moze-wait-ms"];
        if (wait === undefined) return json(res, 200, relay.result(subject, id));
        if (typeof wait !== "string" || !/^(?:0|[1-9]\d{0,3})$/.test(wait) || Number(wait) > 5000) {
          return json(res, 400, {error: "invalid result wait"});
        }
        const cancel = new AbortController();
        res.once("close", () => cancel.abort());
        // Neither the token nor the pairing captured before suspension can
        // authorize a response after it. No body leaves the relay until here.
        relay.waitForResult(subject, id, Number(wait), cancel.signal).then(() => {
          if (res.destroyed || cancel.signal.aborted) return;
          if (!tokenMatches(req.headers[CONTROL_TOKEN_HEADER], options.controlToken())) {
            return json(res, 403, {error: "authorization changed"});
          }
          if (!paired()) {
            relay.clear(subject);
            return json(res, 404, {error: "unavailable"});
          }
          return json(res, 200, relay.result(subject, id));
        }).catch(() => {
          if (!res.destroyed && !res.headersSent) json(res, 503, {error: "result unavailable"});
        });
        return;
      }
      if (method !== "POST" || (action !== "request" && action !== "disconnect")) {
        return json(res, 404, {error: "unavailable"});
      }
      readPhoneRelayBody(req, action === "disconnect").then(raw => {
        if (res.destroyed) return;
        if (!paired() || !tokenMatches(req.headers[CONTROL_TOKEN_HEADER], options.controlToken())) {
          return json(res, 403, {error: "authorization changed"});
        }
        const reply = action === "request" ? relay.request(subject, raw) : relay.disconnect(subject, raw);
        if (!reply) return json(res, 400, {error: "invalid phone operation"});
        if (reply === "full") return json(res, 429, {error: "phone queue full"});
        if (reply === "duplicate") return json(res, 409, {error: "already pending"});
        return json(res, 200, reply);
      }, () => { if (!res.destroyed) json(res, 400, {error: "invalid request"}); });
      return;
    }
    const snapshotRead = /^\/phone-workspace\/([A-Za-z0-9_-]{1,128})$/.exec(path);
    if (method === "GET" && snapshotRead && options.phoneWorkspaceSnapshot && req.url === path) {
      const id = snapshotRead[1];
      res.setHeader("cache-control", "no-store");
      return json(res, 200, {snapshot: options.devices.list().some((entry) => entry.id === id)
        ? options.phoneWorkspaceSnapshot(id) : null});
    }
    if (path === "/handoff/inbox" || path.startsWith("/handoff/")) {
      const store = options.continuationHandoffs;
      if (!store) return json(res, 404, { error: "continuation handoff unavailable" });
      res.setHeader("cache-control", "no-store");
      if (method === "GET" && path === "/handoff/inbox") {
        const deviceId = requestUrl.searchParams.get("deviceId") || undefined;
        return json(res, 200, { schemaVersion: 1, items: store.list(deviceId) });
      }
      if (method === "POST" && path === "/handoff/offer-to-phone") {
        readContinuationJson(req).then((body) => {
          const rec = body && typeof body === "object" && !Array.isArray(body) ? (body as Record<string, unknown>) : null;
          const deviceId = typeof rec?.deviceId === "string" ? rec.deviceId : "";
          const device = options.devices.list().find((entry) => entry.id === deviceId);
          if (!device) return json(res, 404, { error: "no such paired device", code: "handoff_device_missing" });
          if (device.continuationHandoffAccess !== true) {
            return json(res, 403, { error: "continuation handoff is off for this device", code: "handoff_revoked" });
          }
          const offered = store.offer(device.id, device.name, "macToPhone", rec);
          if (!offered.ok) return json(res, offered.status, { error: offered.error, code: offered.code });
          return json(res, offered.deduplicated ? 200 : 201, { handoff: offered.handoff, deduplicated: offered.deduplicated });
        }, (error: Error) => json(res, 400, { error: error.message }));
        return;
      }
      const statusMatch = /^\/handoff\/([A-Za-z0-9_.:-]{8,96})\/status$/.exec(path);
      if (method === "GET" && statusMatch) {
        const item = store.findReadOnlyById(statusMatch[1]!);
        if (!item) return json(res, 404, { error: "handoff not found", code: "handoff_not_found" });
        return json(res, 200, { handoff: item });
      }
      const respondMatch = /^\/handoff\/([A-Za-z0-9_.:-]{8,96})\/respond$/.exec(path);
      if (method === "POST" && respondMatch) {
        readSmallJson(req).then((body) => {
          const decision = (body && typeof body === "object" ? (body as { decision?: unknown }).decision : undefined);
          const resBody = store.respond(undefined, respondMatch[1]!, decision, "phoneToMac");
          if (!resBody.ok) return json(res, resBody.status, { error: resBody.error, code: resBody.code });
          return json(res, 200, { handoff: resBody.handoff });
        }, (error: Error) => json(res, 400, { error: error.message }));
        return;
      }
      const revokeMatch = /^\/handoff\/([A-Za-z0-9_.:-]{8,96})\/revoke$/.exec(path);
      if (method === "POST" && revokeMatch) {
        const resBody = store.revoke(undefined, revokeMatch[1]!, "macToPhone");
        if (!resBody.ok) return json(res, resBody.status, { error: resBody.error, code: resBody.code, ...(resBody.handoff ? { handoff: resBody.handoff } : {}) });
        return json(res, 200, { handoff: resBody.handoff });
      }
      return json(res, 404, { error: "unknown handoff route" });
    }

    const setRoutes = options.setDirectRoutes;
    if (method === "PUT" && path === "/routes" && setRoutes) {
      readSmallJson(req).then(
        (body) => (setRoutes(body) ? json(res, 200, companionState(options)) : json(res, 400, { error: "routes must name wifi and tailscale as booleans" })),
        (error: Error) => json(res, 400, { error: error.message }),
      );
      return;
    }
    if (method === "POST" && path === "/tls/reverify" && options.acknowledgeTlsIdentity) {
      if (!options.acknowledgeTlsIdentity()) {
        return json(res, 500, { error: "could not record the certificate verification" });
      }
      return json(res, 200, companionState(options));
    }
    if (method === "POST" && path === "/pairing") {
      const refused = listenRefusal();
      if (refused) return json(res, 503, refused);
      const window = options.devices.openPairing();
      // Credentials at the top level too, for native clients that do not poll.
      return json(res, 201, {
        ...companionState(options),
        code: window.code,
        token: window.token,
      });
    }
    const setRelay = options.setRelay;
    if (method === "PUT" && path === "/e2e/relay" && setRelay) {
      readSmallJson(req).then(
        (body) => (setRelay(body) ? json(res, 200, companionState(options)) : json(res, 400, { error: "invalid relay configuration" })),
        (error: Error) => json(res, 400, { error: error.message }),
      );
      return;
    }
    if (method === "POST" && path === "/pairing/renew") {
      const refused = listenRefusal();
      if (refused) return json(res, 503, refused);
      const window = options.devices.renewPairing();
      return json(res, 201, { ...companionState(options), code: window.code, token: window.token });
    }
    if (method === "DELETE" && path === "/pairing") {
      const expectedToken = requestUrl.searchParams.get("expectedToken") ?? undefined;
      options.devices.closePairing(expectedToken);
      return json(res, 200, companionState(options));
    }
    const updateHostedUrl = options.setHostedUrl;
    if (method === "PUT" && path === "/hosted-endpoint" && updateHostedUrl) {
      readHostedEndpoint(req).then(
        (body) => {
          try {
            const requested = body.url == null || body.url === "" ? null : hostedCompanionUrl(body.url);
            updateHostedUrl(requested);
            return json(res, 200, companionState(options));
          } catch {
            return json(res, 400, { error: "invalid hosted endpoint" });
          }
        },
        (error: Error) => json(res, 400, { error: error.message }),
      );
      return;
    }
    const grant = path.match(/^\/devices\/([\w-]+)\/([a-z-]+)$/);
    if (grant && (method === "POST" || method === "DELETE")) {
      const [, id, segment] = grant;
      const route = GRANT_ROUTES.find((candidate) => candidate.segment === segment);
      if (route) {
        const device = options.devices.list().find((candidate) => candidate.id === id);
        if (!device) return json(res, 404, { error: "no such device" });
        const allowed = method === "POST";
        // A phone that has not confirmed the fine-grained protocol cannot use
        // the new desktop grants yet: do not silently store a grant it cannot
        // reflect, and show the upgrade path instead. Existing assistant grants
        // (cloud desktop, browser control) stay available to older phones.
        if (route.needsFineGrainedClient && allowed && device.capabilitiesVersion < CLIENT_CAPABILITIES_VERSION) {
          return json(res, 409, {
            error: "Update Moze on your phone to use per-device Mac desktop permissions for this device.",
            code: "client_upgrade_required",
          });
        }
        try {
          if (!route.set(options.devices, id, allowed)) {
            return json(res, 404, { error: "no such device" });
          }
        } catch {
          return json(res, 500, { error: route.error });
        }
        if (route.legacyAll) {
          if (!allowed) {
            const revoke = options.revokeCapability;
            if (revoke) {
              revoke(id, "desktopView");
              revoke(id, "desktopControl");
              revoke(id, "desktopFile");
            } else {
              options.disconnectDevice?.(id);
            }
          }
        } else if (route.capability === "cloudDesktop" || route.capability === "browserControl") {
          // Existing assistant capabilities always closed existing streams on
          // grant and revoke; keep that so stale live channels never linger.
          options.disconnectDevice?.(id);
        } else if (!allowed && route.capability) {
          if (options.revokeCapability) options.revokeCapability(id, route.capability);
          else options.disconnectDevice?.(id);
        }
        return json(res, 200, companionState(options));
      }
    }
    const routes = path.match(/^\/devices\/([\w-]+)\/routes$/);
    if (routes && method === "PUT") {
      readSmallJson(req).then(
        (body) => {
          const next = (body as { routes?: unknown } | null)?.routes;
          if (next !== "any" && next !== "local") return json(res, 400, { error: 'routes must be "any" or "local"' });
          try {
            if (!options.devices.setRoutes(routes[1], next)) return json(res, 404, { error: "no such device" });
          } catch {
            return json(res, 500, { error: "could not save where this device connects from" });
          }
          options.routesChanged?.(routes[1], next);
          return json(res, 200, companionState(options));
        },
        (error: Error) => json(res, 400, { error: error.message }),
      );
      return;
    }
    const revoke = path.match(/^\/devices\/([\w-]+)$/);
    if (revoke && method === "DELETE") {
      try {
        if (!options.devices.revoke(revoke[1])) return json(res, 404, { error: "no such device" });
      } catch {
        return json(res, 500, { error: "could not save the device removal" });
      }
      options.disconnectDevice?.(revoke[1]);
      options.revoked?.(revoke[1]);
      return json(res, 200, companionState(options));
    }
    return json(res, 404, { error: `no route: ${method} ${path}` });
  });
}

function page(): string {
  return `<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>OpenMausBot Companion</title>
<style>
  :root { color-scheme: light dark; --fg: #111; --dim: #666; --line: #0002; --bg: #fff; --card: #fafafa; }
  @media (prefers-color-scheme: dark) {
    :root { --fg: #eee; --dim: #999; --line: #fff2; --bg: #151515; --card: #1e1e1e; }
  }
  body { font: 15px/1.55 ui-sans-serif, system-ui, sans-serif; color: var(--fg); background: var(--bg);
         margin: 0; padding: 2.5rem 1.25rem; }
  main { max-width: 34rem; margin: 0 auto; }
  h1 { font-size: 1.25rem; margin: 0 0 .35rem; }
  p.sub { color: var(--dim); margin: 0 0 1.75rem; }
  section { background: var(--card); border: 1px solid var(--line); border-radius: 12px;
            padding: 1rem 1.15rem; margin-bottom: 1rem; }
  h2 { font-size: .95rem; margin: 0 0 .5rem; }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
  .code { font: 600 2rem/1.2 ui-monospace, SFMono-Regular, Menlo, monospace; letter-spacing: .3em; }
  .dim { color: var(--dim); }
  button { font: inherit; padding: .4rem .8rem; border-radius: 8px; border: 1px solid var(--line);
           background: transparent; color: inherit; cursor: pointer; }
  button:hover { background: var(--line); }
  ul { list-style: none; padding: 0; margin: .5rem 0 0; }
  li { display: flex; align-items: center; gap: .75rem; padding: .5rem 0; border-top: 1px solid var(--line); }
  li .grow { flex: 1; min-width: 0; }
  .name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  li { align-items: flex-start; }
  .caps { margin: .5rem 0 .35rem; display: grid; gap: .35rem; }
  .cap { display: flex; align-items: center; gap: .5rem; flex-wrap: wrap; }
  .cap .capname { flex: 1 1 9rem; min-width: 0; }
  .cap button { padding: .2rem .6rem; font-size: .85rem; }
  .warn { background: var(--line); border-radius: 8px; padding: .45rem .6rem; font-size: .85rem; }
  button[disabled] { opacity: .5; cursor: not-allowed; }
</style>
<main>
  <h1>OpenMausBot Companion</h1>
  <p class="sub">Your phone reaches this computer through here. Only pair a device you trust.</p>
  <section id="where"></section>
  <section id="pair"></section>
  <section id="devices"></section>
</main>
<script type="module">
/** Shorthand for the handful of nodes this page updates. */
const el = (id) => document.getElementById(id);
/** Escape before interpolating. Device names are user-supplied and end up in
 * innerHTML, which is the one place here that has to be airtight. */
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
/** A timestamp as "3 minutes ago", for the paired-device list. */
const ago = (at) => {
  const s = Math.round((Date.now() - at) / 1000);
  if (s < 90) return "just now";
  const m = Math.round(s / 60);
  if (m < 60) return m + " min ago";
  const h = Math.round(m / 60);
  return h < 24 ? h + " h ago" : Math.round(h / 24) + " d ago";
};

// The link the companion printed carries the control token in its fragment, which never leaves this page.
const token = new URLSearchParams(location.hash.slice(1)).get("token") ?? "";
history.replaceState(null, "", location.pathname);

/** Call the control API and return the state it answers with. */
async function api(path, method) {
  const res = await fetch(path, { method: method ?? "GET", headers: { "x-openmausbot-control-token": token } });
  if (res.status === 403) {
    document.querySelector("main").innerHTML = "<h1>OpenMausBot Companion</h1><p class=sub>Open this page from the link the companion printed when it started.</p>";
    throw new Error("control token required");
  }
  const body = await res.json();
  if (!res.ok) throw new Error(body && body.error ? body.error : "Request failed (" + res.status + ")");
  return body;
}

/** One card per grant: label, current state, and the allow/revoke action. */
const GRANTS = [
  ["desktop-view", "View screen", "desktopViewAccess", true],
  ["desktop-control", "Control input", "desktopControlAccess", true],
  ["desktop-file", "File transfer", "desktopFileAccess", true],
  ["cloud-desktop", "Assistant: Cloud desktop", "cloudDesktopAccess", false],
  ["browser-control", "Assistant: Browser control", "browserControlAccess", false],
  ["desktop-exec", "Assistant: Command execution", "desktopExecAccess", true],
];
let lastState = null;
let notice = "";

function grantRows(d, confirmed) {
  return GRANTS.map(([segment, label, key, gated]) => {
    const allowed = d[key] === true;
    const locked = gated && !confirmed && !allowed;
    return "<div class=cap><span class=capname>" + esc(label) + "</span>" +
      "<span class=dim>" + (allowed ? "Authorized" : "Not authorized") + "</span>" +
      "<button data-grant='" + segment + "' data-device='" + esc(d.id) + "' data-allowed='" + (allowed ? "1" : "0") + "'" +
      (locked ? " disabled title='Update Moze on your phone first'" : "") + ">" +
      (allowed ? "Revoke" : "Allow") + "</button></div>";
  }).join("");
}

async function act(path, method) {
  try {
    const next = await api(path, method);
    notice = "";
    render(next);
  } catch (e) {
    notice = e instanceof Error ? e.message : String(e);
    if (lastState && document.getElementById("devices")) render(lastState);
  }
}

/** Redraw the whole page from one state object, listeners included. */
function render(s) {
  lastState = s;
  // The tailnet name beats the address: iOS refuses plain HTTP to 100.64/10,
  // which is CGNAT space rather than one of the ranges its local-networking
  // exemption covers, and ATS exceptions match by name rather than subnet.
  const reach = s.tailnetName ?? s.tailscale ?? s.addresses[0];
  const unavailable = s.listening === false || s.protocol === "disabled";
  const schemeLabel = s.protocol === "https" ? "https" : "http";
  el("where").innerHTML =
    "<h2>Where to connect</h2>" +
    (unavailable
      ? "<p><strong>Remote device access is disabled.</strong> " +
        esc(s.tlsError || "The encrypted listener is not available.") +
        " Local work on this computer still works; check the desktop app and restart the companion.</p>"
      : "<p>Connection protocol: <code>" + esc(schemeLabel) + "</code>" +
        (s.tlsFingerprint ? " · identity <code>" + esc(s.tlsFingerprint.slice(0, 16)) + "…</code>" : "") + "</p>" +
        (s.tlsIdentityChanged
          ? "<p><strong>The TLS certificate changed.</strong> Existing phones must verify the new identity or pair again. " +
            "<button id=reverify>Mark verified / re-paired</button></p>"
          : "")) +
    (unavailable
      ? ""
      : reach
        ? "<p>Enter <code>" + esc(schemeLabel) + "://" + esc(reach) + ":" + s.port + "</code> on your phone." +
          (s.tailnetName ? " That works from any network." : "") + "</p>"
        : "<p class=dim>No network address yet.</p>") +
    (unavailable || !s.tailnetName || !s.lan ? "" : "<p class=dim>On this network only: <code>" + esc(s.lan) + ":" + s.port + "</code></p>") +
    (unavailable || !s.tailscale || s.tailnetName
      ? ""
      : "<p class=dim>On a tailnet, but this computer's MagicDNS name could not be read from Tailscale — either MagicDNS is off, or nobody gave it one. iPhones cannot connect to a bare tailnet address: turn Tailscale on in the desktop app, or set OMB_COMPANION_TAILNET_NAME.</p>") +
    (unavailable || s.tailscale
      ? ""
      : "<p class=dim>Reachable on this network only. Install Tailscale on both this computer and your phone to reach it from anywhere — including networks that stop devices from seeing each other.</p>") +
    (!unavailable && s.discovery.advertising
      ? "<p class=dim>Your phone can also find this computer as \\u201c" + esc(s.discovery.name) + "\\u201d.</p>"
      : "");

  el("pair").innerHTML = unavailable
    ? "<h2>Pair a phone</h2><p class=dim>Pairing is unavailable until the encrypted listener is running.</p>"
    : s.pairing
      ? "<h2>Pair a phone</h2><div class=code>" + esc(s.pairing.code) + "</div>" +
        "<p class=dim>Expires in <span id=left></span>s. Enter it on your phone.</p>" +
        "<button id=cancel>Cancel</button>"
      : "<h2>Pair a phone</h2><p class=dim>The code lasts two minutes.</p><button id=start>Start pairing</button>";

  el("devices").innerHTML =
    "<h2>Paired devices</h2>" +
    (s.devices.length
      ? (notice ? "<p class=warn role=status>" + esc(notice) + "</p>" : "") +
        "<ul>" + s.devices.map((d) => {
          const confirmed = d.capabilitiesConfirmed === true || (Number(d.capabilitiesVersion) || 0) >= 2;
          return "<li><div class='grow'><div class=name>" + esc(d.name) + "</div>" +
            "<div class=dim>Paired · Last seen " + ago(d.lastSeenAt) + "</div>" +
            (confirmed
              ? ""
              : "<p class=warn>This phone has not confirmed fine-grained permissions. Update Moze on your phone; screen, input, file and command grants stay off until then. Assistant grants already allowed keep working.</p>") +
            "<div class=caps>" + grantRows(d, confirmed) + "</div>" +
            "<p class=dim>Revoking a permission keeps this phone paired and keeps projects and conversations.</p></div>" +
            "<button data-revoke='" + esc(d.id) + "'>Remove pairing</button></li>";
        }).join("") + "</ul>"
      : (notice ? "<p class=warn role=status>" + esc(notice) + "</p>" : "") +
        "<p class=dim>No phones are paired yet.</p>");

  el("start")?.addEventListener("click", () => act("/pairing", "POST"));
  el("cancel")?.addEventListener("click", () => act("/pairing", "DELETE"));
  for (const b of document.querySelectorAll("[data-revoke]")) {
    b.addEventListener("click", () => act("/devices/" + b.dataset.revoke, "DELETE"));
  }
  for (const b of document.querySelectorAll("[data-grant]")) {
    b.addEventListener("click", () => act(
      "/devices/" + b.dataset.device + "/" + b.dataset.grant,
      b.dataset.allowed === "1" ? "DELETE" : "POST"
    ));
  }
  document.getElementById("reverify")?.addEventListener("click", () => act("/tls/reverify", "POST"));
  if (s.pairing) {
    const tick = () => {
      const left = Math.max(0, Math.round((s.pairing.expiresAt - Date.now()) / 1000));
      const node = el("left");
      if (node) node.textContent = left;
    };
    tick();
  }
}

render(await api("/state"));
// Two cadences, keyed to what the page is actually waiting for.
//
// While a code is on screen it has to count down, and the same tick is what
// notices the phone on the other end finishing the handshake — one second.
// With no pairing open there is nothing moving faster than the user, and a
// fixed one-second poll is a request every second for as long as the tab
// stays open, which on a page people leave sitting there is most of them.
//
// Self-scheduling rather than setInterval: a slow reply cannot stack up
// another poll behind it.
const poll = async () => {
  try {
    const s = await api("/state");
    if (document.getElementById("devices")) render(s);
    setTimeout(poll, s.pairing ? 1000 : 10000);
  } catch {
    setTimeout(poll, 10000);
  }
};
setTimeout(poll, 1000);
</script>
`;
}
