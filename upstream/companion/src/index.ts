#!/usr/bin/env node
import { createContinuationHandoffStore, createPhoneRelay } from "./phone-relay.ts";
import { createPhoneSnapshotStore } from "./phone-workspace-snapshot.ts";
// The sidecar: `node companion/src/index.ts`. Running it is the opt-in.
//
//   :8810  0.0.0.0    devices     token required, allowlisted, scrubbed
//   :8811  127.0.0.1  you         pairing and revocation, never off-machine
//   :8799  127.0.0.1  the harness spoken to as this machine, unmodified
//   UDS/pipe            one Electron-owned sidecar generation, never TCP
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createServer } from "node:http";
import { createServer as createHttpsServer } from "node:https";
import type { Server as NetServer } from "node:net";

import { createAddressWatcher } from "./advertise-watch.ts";
import { createControlServer, hostCandidates, initialControlToken } from "./control.ts";
import { createConnectedDeviceTracker } from "./connected-devices.ts";
import { DeviceRegistry } from "./devices.ts";
import { companionEndpointCandidates, hostedCompanionUrl } from "./endpoints.ts";
import { tailnetName, tailscaleAddress } from "./listener.ts";
import { acceptsConnection, anyDirectRoute, directRoutes, directRoutesFromEnv, routedAddresses, setDirectRoutes } from "./direct-routes.ts";
import {
  advertisableAddresses,
  clampBytes,
  defaultHostName,
  dnsLabel,
  MdnsResponder,
  type ServiceInfo,
} from "./mdns.ts";
import { notifyDeviceRevoked } from "./harness-notice.ts";
import { createProxyHandler, type CompanionDesktopSnapshot } from "./proxy.ts";
import { parseE2EMessage, parseRelayConfig, relayBaseUrlOverride, standaloneTransportKey, type RelayConfig } from "./e2e/config.ts";
import { b64u } from "./e2e/credentials.ts";
import { handleDirectUpgrade, isE2EUpgrade } from "./e2e/direct.ts";
import { CLOSE, TRANSPORT_RELAY } from "./e2e/noise.ts";
import { createE2EOrigin } from "./e2e/origin.ts";
import { E2ERegistry } from "./e2e/registry.ts";
import { allowFarRelay, RelayClient } from "./e2e/relay-client.ts";
import { companionOriginSocket, listenCompanionOrigin } from "./origin.ts";
import { gzipTunnelReplies } from "./tunnel-gzip.ts";
import { normalizedPhoneSecretPublicKey } from "./phone-secret-key.ts";
import { machineNameFromConfig } from "./machine-name.ts";
import { DATA_DIR } from "./state.ts";
import { acknowledgeCompanionTlsChange, ensureCompanionTls, type CompanionTlsMaterial } from "./tls.ts";

// Only Electron supplies this port; Electron children fail closed until initialized.
const parentPort = (process as NodeJS.Process & {
  parentPort?: {
    on(event: "message", listener: (event: { data?: unknown }) => void): void;
    postMessage(message: unknown): void;
  };
}).parentPort;
let mutationToken: string | null = null;
let controlToken = initialControlToken(process.env, Boolean(parentPort));
let controlTokenReceived = (): void => {};
const controlReady = controlToken ? Promise.resolve() : new Promise<void>((resolve) => { controlTokenReceived = resolve; });
type ProviderKeyReply = { status: number; body: unknown };
const providerKeySaves = new Map<number, (reply: ProviderKeyReply) => void>();
let providerKeySaveId = 0;
parentPort?.on("message", ({ data }) => {
  if (!data || typeof data !== "object") return;
  const message = data as Record<string, unknown>;
  if (message.type === "openmausbot:companion-provider-key-result" && typeof message.status === "number") {
    return void providerKeySaves.get(message.id as number)?.({ status: message.status, body: message.body });
  }
  if (message.type === "openmausbot:companion-e2e") return void configureE2E(message);
  if (message.type === "openmausbot:companion-e2e-redial") return void relay?.redial();
  if (message.type !== "openmausbot:companion-mutation-token") return;
  if (typeof message.token === "string" && /^[A-Za-z0-9_-]{43}$/.test(message.token)) {
    mutationToken = message.token;
  }
  if (controlToken === null && typeof message.controlToken === "string" && /^[A-Za-z0-9_-]{43}$/.test(message.controlToken)) {
    controlToken = message.controlToken;
    controlTokenReceived();
  }
});

/** A phone's key goes to the desktop app, which saves it the way its own Settings do. */
const saveProviderKey = (port: NonNullable<typeof parentPort>) => (patch: unknown): Promise<ProviderKeyReply> =>
  new Promise((resolve) => {
    const id = ++providerKeySaveId;
    const done = (reply: ProviderKeyReply) => {
      clearTimeout(timer);
      providerKeySaves.delete(id);
      resolve(reply);
    };
    const timer = setTimeout(() => done({ status: 504, body: { error: "The computer took too long to save the key. Try again." } }), 60_000);
    providerKeySaves.set(id, done);
    port.postMessage({ type: "openmausbot:companion-provider-key", id, patch });
  });

/** A typo'd port must not become port 0. */
const num = (value: string | undefined, fallback: number): number => {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 && parsed < 65536 ? parsed : fallback;
};

const HARNESS_PORT = num(process.env.OMB_PORT, 8799);
const WEBHOOK_PORT = num(process.env.OMB_WEBHOOK_PORT, HARNESS_PORT + 1);
const COMPANION_PORT = num(process.env.OMB_COMPANION_PORT, 8810);
const CONTROL_PORT = num(process.env.OMB_CONTROL_PORT, 8811);
/** Written by the macOS host app: local desktop metadata (RustDesk), no secrets. */
const DESKTOP_INFO_FILE = process.env.OMB_DESKTOP_INFO_FILE?.trim() || "";
/** The macOS host app's own embedded desktop server. Loopback only; its token is
 * random per launch and never leaves this machine except to this child process. */
const DESKTOP_PORT = num(process.env.OMB_DESKTOP_PORT, 0);
const DESKTOP_TOKEN = process.env.OMB_DESKTOP_TOKEN?.trim() || "";
const SERVICE_TYPE = "_openmausbot._tcp";
let hostedUrl = hostedCompanionUrl(process.env.OMB_COMPANION_HOSTED_URL);
directRoutesFromEnv(process.env);
const PRIVATE_ORIGIN = companionOriginSocket(process.env.OMB_COMPANION_INTERNAL_ORIGIN);
const SECRET_PUBLIC_KEY = normalizedPhoneSecretPublicKey(
  process.env.OMB_PHONE_SECRET_PUBLIC_KEY ?? "",
);

/** Checked up front: the collision is a race, and the loser's error surfaces
 * nowhere near here. */
const HARNESS_PORTS = new Map([
  [HARNESS_PORT, "the harness itself"],
  [WEBHOOK_PORT, "the harness's webhook receiver"],
]);

const conflict = (name: string, port: number): string | null => {
  const owner = HARNESS_PORTS.get(port);
  return owner ? `${name} is set to port ${port}, which is ${owner}` : null;
};

/** OMB_COMPANION_NAME wins; otherwise the name set in Settings or the owner's profile name, re-read every 30
 * seconds so a rename, or a harness that answered late, reaches the phone. Failures keep the last name. */
const fixedName = process.env.OMB_COMPANION_NAME?.trim() || "";
let cachedName = fixedName;

const machineName = (): string => cachedName || "OpenMausBot";

/** True when the name changed. */
async function refreshMachineName(): Promise<boolean> {
  if (fixedName) return false;
  try {
    const res = await fetch(`http://127.0.0.1:${HARNESS_PORT}/api/config`, {
      signal: AbortSignal.timeout(3000),
    });
    if (!res.ok) return false;
    const next = machineNameFromConfig(await res.json());
    if (next === cachedName) return false;
    cachedName = next;
    return true;
  } catch {
    return false;
  }
}

let nameTimer: ReturnType<typeof setInterval> | null = null;
let stopping = false;

const devices = new DeviceRegistry();
const mdns = new MdnsResponder();
const e2e = new E2ERegistry(devices);
let relay: RelayClient | null = null;
const relayBaseUrl = relayBaseUrlOverride(process.env.OMB_COMPANION_RELAY_URL);
const tlsRequired = process.env.OMB_COMPANION_TLS === "1";
let tlsMaterial: CompanionTlsMaterial | null = null;
let tlsError: string | null = null;
if (tlsRequired) {
  try {
    tlsMaterial = ensureCompanionTls(DATA_DIR);
    console.log(
      `companion: TLS enabled (fp=${tlsMaterial.fingerprint.slice(0, 12)}…)${tlsMaterial.changed ? ", certificate changed — re-verify or re-pair phones" : ""}`,
    );
  } catch (error) {
    // Fail closed: never silently expose device tokens, pairing and chat over
    // plaintext HTTP just because the certificate could not be prepared.
    tlsError = error instanceof Error ? error.message : String(error);
    console.error(`companion: TLS required but initialization failed; remote device access disabled: ${tlsError}`);
  }
}
/** Local control/harness work stays up, but no remote listener is exposed without TLS when required. */
const directCapable = (): boolean => !tlsRequired || tlsMaterial !== null;
/** Whether the direct device listener is bound right now. */
let directListening = false;

/** Advertise when a network appears, re-advertise when DHCP moves us, withdraw
 * when it goes. */
const watcher = createAddressWatcher({
  addresses: advertisableAddresses,
  name: machineName,
  // Called when the address set (or the name) changes: a relay socket that crossed networks may be dead without knowing it.
  advertise: async () => {
    relay?.checkAlive();
    if (directCapable() && directListening) return mdns.advertise(service());
    await mdns.stop();
    return false;
  },
  withdraw: () => (relay?.checkAlive(), mdns.stop()),
  log: (line) => console.log(`bonjour: ${line}`),
  // On a Mac a failed join is not papered over by the default-route
  // membership, so a join that fails while an interface settles is retried.
  failureRetries: process.platform === "darwin" ? 3 : 0,
});

const service = (): ServiceInfo => ({
  name: dnsLabel(machineName()),
  type: SERVICE_TYPE,
  port: COMPANION_PORT,
  host: defaultHostName(),
  addresses: advertisableAddresses(),
  txt: [
    "v=1",
    `name=${clampBytes(machineName(), 200)}`,
    ...(tlsMaterial ? ["tls=1", `fp=${tlsMaterial.fingerprint}`] : []),
  ],
});

const connectedDevices = createConnectedDeviceTracker();
/** The macOS host app's local desktop metadata (RustDesk), read from the file it writes; the file holds no secrets,
 * and an absent or unreadable one only means the phone is told nothing about a desktop. */
const desktopInfo = (): CompanionDesktopSnapshot | null => {
  if (!DESKTOP_INFO_FILE) return null;
  try {
    const bytes = readFileSync(DESKTOP_INFO_FILE);
    if (bytes.byteLength > 8 * 1024) return null;
    const parsed: unknown = JSON.parse(bytes.toString("utf8"));
    if (!parsed || typeof parsed !== "object") return null;
    const rustdesk = (parsed as { rustdesk?: unknown }).rustdesk;
    if (!rustdesk || typeof rustdesk !== "object" || Array.isArray(rustdesk)) return null;
    return { rustdesk: rustdesk as NonNullable<CompanionDesktopSnapshot["rustdesk"]> };
  } catch {
    return null;
  }
};
const phoneWorkspaceSnapshots = process.env.MOZE_NATIVE_PHONE_SNAPSHOTS === "1" && tlsMaterial
  ? createPhoneSnapshotStore() : null;
// Only native, pinned direct Companion sessions use this mailbox. No listener is added.
const phoneRelay = phoneWorkspaceSnapshots ? createPhoneRelay(Date.now, phoneWorkspaceSnapshots.clear) : undefined;
const continuationHandoffs = createContinuationHandoffStore(Date.now, join(DATA_DIR, "continuation-handoffs.json"));
const proxy = createProxyHandler({
    phoneRelay,
    continuationHandoffs,
    acceptPhoneWorkspaceSnapshot: phoneWorkspaceSnapshots?.put,
    harnessPort: HARNESS_PORT,
    mutationToken: parentPort ? () => mutationToken : undefined,
    // Also stamps lastSeenAt.
    authenticate: (token) => devices.authenticate(token),
    confirmClientCapabilities: (deviceId, version) => {
      devices.confirmClientCapabilities(deviceId, version);
    },
    redeem: (code, deviceName, pairRequestId, replacesToken, capabilitiesVersion) =>
      devices.redeem(code, deviceName, pairRequestId, replacesToken, capabilitiesVersion),
    serverName: machineName,
    version: process.env.OMB_APP_VERSION,
    hosts: () => hostCandidates(),
    endpoints: () => directCapable()
      ? companionEndpointCandidates(COMPANION_PORT, undefined, undefined, hostedUrl, undefined, tlsMaterial ? "https" : "http")
      : [],
    connected: connectedDevices.open,
    e2eDescriptor: (deviceId) => e2e.descriptor(deviceId),
    e2ePaired: (context, deviceId) => e2e.paired(context, deviceId),
    ...(DESKTOP_INFO_FILE ? { desktop: desktopInfo } : {}),
    ...(DESKTOP_PORT > 0 && DESKTOP_TOKEN ? { desktopServer: { port: DESKTOP_PORT, token: DESKTOP_TOKEN } } : {}),
    saveProviderKey: parentPort ? saveProviderKey(parentPort) : undefined,
  });
const e2eOrigin = createE2EOrigin((req, res) => proxy(req, res), (req, socket, head) => proxy.upgrade(req, socket, head));
const companion = tlsMaterial
  ? createHttpsServer({ key: tlsMaterial.key, cert: tlsMaterial.cert }, (req, res) => proxy(req, res, "lan"))
  : createServer((req, res) => proxy(req, res, "lan"));
const directSockets = new Set<import("node:net").Socket>();
// Loopback is accepted on the direct listener only when the connection is
// already encrypted (TLS, so a VPS tunnel sees ciphertext and still needs a
// device token) or in the documented local test rig that points the test
// relay URL at loopback. Plaintext loopback tunnels are refused.
const loopbackDirectAllowed = (): boolean => Boolean(tlsMaterial)
  || /^wss?:\/\/(?:127\.0\.0\.1|localhost|\[::1\])(?::\d+)?(?:\/|$)/i.test(process.env.OMB_COMPANION_RELAY_URL ?? "");
const acceptsDirect = (local: string | undefined, remote: string | undefined): boolean =>
  acceptsConnection(local, remote, directRoutes(), undefined, { allowLoopback: loopbackDirectAllowed() });
companion.on("connection", (socket) => {
  if (!acceptsDirect(socket.localAddress, socket.remoteAddress)) return void socket.destroy();
  directSockets.add(socket);
  socket.once("close", () => directSockets.delete(socket));
});
/** Binds the device port while Same Wi-Fi or Tailscale is on, and drops connections on a way in just turned off. */
async function syncDirectListener(): Promise<void> {
  for (const socket of directSockets) if (!directCapable() || !acceptsDirect(socket.localAddress, socket.remoteAddress)) socket.destroy();
  if (!directCapable()) {
    if (directListening) {
      directListening = false;
      companion.closeAllConnections?.();
      await new Promise<void>((resolve) => companion.close(() => resolve()));
    }
    return;
  }
  if (anyDirectRoute() && !directListening) {
    await listen(companion, COMPANION_PORT, "0.0.0.0");
    directListening = true;
  } else if (!anyDirectRoute() && directListening) {
    directListening = false;
    companion.closeAllConnections?.();
    await new Promise<void>((resolve) => companion.close(() => resolve()));
  }
}
// `createServer` handles plain HTTP only; noVNC's WebSocket and /v1/e2e arrive as Node's separate `upgrade` event.
companion.on("upgrade", (req, socket, head) =>
  isE2EUpgrade(req) ? handleDirectUpgrade(req, socket, head, e2e, e2eOrigin) : proxy.upgrade(req, socket, head, "lan"));
// Large JSON replies go gzipped here: this is the only listener whose replies go up the home connection to Cloudflare.
const managedOrigin = PRIVATE_ORIGIN ? createServer(gzipTunnelReplies((req, res) => proxy(req, res, "origin"))) : null;
managedOrigin?.on("upgrade", (req, socket, head) => proxy.upgrade(req, socket, head, "origin"));

function applyRelay(config: RelayConfig | null): void {
  const sameHost = relay && config && e2e.relay?.hostId.equals(config.hostId);
  if (!config || !e2e.enabled || !sameHost) {
    relay?.stop();
    relay = null;
  }
  e2e.setRelay(config && e2e.enabled ? { hostId: config.hostId, nodes: config.nodes } : null);
  if (!config || !e2e.enabled) return;
  if (relay) return relay.setToken(config.token, config.nodes);
  allowFarRelay();
  relay = new RelayClient({
    nodes: config.nodes,
    token: config.token,
    admissionSet: () => e2e.admissionSet(),
    accept: (transport) => {
      const session = e2e.accept(transport, TRANSPORT_RELAY, "relay", (context) => e2eOrigin.connect(context));
      return session && { receive: (data, binary) => session.receive(data, binary), transportClosed: (code) => session.transportClosed(code) };
    },
    tokenRejected: () => parentPort?.postMessage({ type: "openmausbot:companion-e2e-token-rejected" }),
    statusChanged: (status, node) => console.log(`e2e: relay ${status}${node ? ` via ${node}` : ""}`),
    baseUrl: relayBaseUrl,
  });
  relay.start();
}

/** The desktop app's message; a malformed one changes nothing. */
function configureE2E(message: Record<string, unknown>): void {
  const config = parseE2EMessage(message);
  if (!config) return void console.warn("e2e: ignored a malformed configuration");
  e2e.setKey(config.transportKey);
  applyRelay(config.relay);
}

/** A removal closes the device's sessions with an authenticated GoAway(3) first; the relay drops a session whose
 * admission leaves the set at once (4404), so the smaller set follows a moment later. */
const ADMISSION_SETTLE_MS = 300;
devices.onChange(() => setTimeout(() => relay?.refreshAdmission(), ADMISSION_SETTLE_MS).unref());
e2e.onAdmissionChange(() => relay?.refreshAdmission());
devices.onDropped((deviceId) => {
  phoneRelay?.clear(deviceId);
  e2e.closeDevice(deviceId);
  console.log("companion: dropped a paired device its phone never used");
});

function disconnectDevice(deviceId: string): void {
  phoneRelay?.clear(deviceId);
  continuationHandoffs.clearDevice(deviceId);
  connectedDevices.disconnect(deviceId);
  proxy.disconnectDevice(deviceId);
}

// The harness hears a phone as this computer, so only the sidecar can tell
// it the phone lost access and end the Live call that phone holds.
function deviceRevoked(deviceId: string): void {
  e2e.closeDevice(deviceId);
  if (parentPort && !mutationToken) return;
  void notifyDeviceRevoked({ harnessPort: HARNESS_PORT, deviceId, mutationToken: mutationToken ?? undefined });
}

// After the pairing reply is written: until then the session carrying it may still belong to the replaced device.
devices.onReplaced((deviceId) => setImmediate(() => {
  disconnectDevice(deviceId);
  deviceRevoked(deviceId);
}));

const control = createControlServer({
  phoneRelay,
  continuationHandoffs,
  phoneWorkspaceSnapshot: phoneWorkspaceSnapshots?.get,
  devices,
  controlToken: () => controlToken,
  companionPort: COMPANION_PORT,
  secretPublicKey: () => SECRET_PUBLIC_KEY,
  hostedUrl: () => hostedUrl,
  setHostedUrl: (next) => {
    hostedUrl = next;
  },
  discovery: () => ({ advertising: mdns.advertising, name: service().name }),
  connectedDeviceIds: connectedDevices.ids,
  disconnectDevice,
  revokeCapability: (deviceId, capability) => proxy.revokeCapability(deviceId, capability),
  revoked: deviceRevoked,
  setDirectRoutes: (body) => {
    const next = body && typeof body === "object" ? (body as Record<string, unknown>) : null;
    if (!next || typeof next.wifi !== "boolean" || typeof next.tailscale !== "boolean") return false;
    setDirectRoutes(next);
    void syncDirectListener().catch((error: Error) => console.warn(`companion: ${error.message}`));
    void watcher.check();
    return true;
  },
  e2e: () => ({ enabled: e2e.enabled, relay: relay?.status ?? "off", node: relay?.node ?? null, relayProblem: relay?.problem ?? null, descriptor: e2e.descriptor(null) }),
  liveRoutes: () => e2e.routes(),
  // The phone hears where it may connect from inside its session first. Narrowed, the relay keeps it a moment so that
  // lands, then refuses it (4404) and its relay sessions close; direct ones stay. Widened, it is admitted before it hears.
  routesChanged: (deviceId, routes) => {
    if (routes === "any") {
      relay?.refreshAdmission();
      proxy.sendEndpoints(deviceId);
      return;
    }
    const held = e2e.holdAdmission(deviceId, ADMISSION_SETTLE_MS);
    proxy.sendEndpoints(deviceId);
    void held.then(() => e2e.closeDevice(deviceId, CLOSE.normal, "relay"));
  },
  setRelay: (body) => {
    const config = parseRelayConfig(body);
    if (config === "invalid" || !e2e.enabled) return false;
    applyRelay(config);
    return true;
  },
  tlsFingerprint: () => tlsMaterial?.fingerprint ?? null,
  tlsRequired: () => tlsRequired,
  tlsError: () => tlsError,
  tlsIdentityChanged: () => tlsMaterial?.changed === true,
  acknowledgeTlsIdentity: () => {
    if (!tlsMaterial) return false;
    try {
      acknowledgeCompanionTlsChange(DATA_DIR);
      tlsMaterial = { ...tlsMaterial, changed: false, previousFingerprint: undefined };
      return true;
    } catch {
      return false;
    }
  },
  directListening: () => directListening,
});

const listen = (server: NetServer, port: number, host: string): Promise<void> =>
  new Promise((resolve, reject) => {
    const onError = (error: NodeJS.ErrnoException) => {
      server.removeListener("listening", onListening);
      const hint = ` — another copy of the companion may already be running; ${
        port === COMPANION_PORT ? "OMB_COMPANION_PORT" : "OMB_CONTROL_PORT"
      } chooses a different one`;
      reject(
        error.code === "EADDRINUSE"
          ? new Error(`port ${port} is already in use${hint}`)
          : error,
      );
    };
    const onListening = () => {
      server.removeListener("error", onError);
      // A listening socket still emits `error` (EMFILE on accept, a vanished
      // interface), and an unhandled one is an uncaught exception.
      server.on("error", (error: NodeJS.ErrnoException) => {
        console.warn(`companion: error on ${host}:${port} — ${error.message}`);
      });
      resolve();
    };
    server.once("error", onError);
    server.once("listening", onListening);
    server.listen(port, host);
  });

async function main(): Promise<void> {
  const clash =
    conflict("OMB_COMPANION_PORT", COMPANION_PORT) ?? conflict("OMB_CONTROL_PORT", CONTROL_PORT);
  if (clash) throw new Error(`${clash}. Pick another port.`);

  // 127.0.0.1 and 0.0.0.0 on one port collide; name it rather than EADDRINUSE.
  if (COMPANION_PORT === CONTROL_PORT) {
    throw new Error(
      `OMB_COMPANION_PORT and OMB_CONTROL_PORT are both port ${COMPANION_PORT}, and they cannot share one: ` +
        `the first is open to your network and the second must never be. Pick another port.`,
    );
  }

  await controlReady;
  // Standing alone, end-to-end is opt-in and keeps its own key; the desktop app sends its key over its port.
  if (!parentPort && process.env.OMB_COMPANION_E2E === "1") {
    const key = standaloneTransportKey();
    e2e.setKey(key);
    console.log(`e2e: on, transport key ${b64u(key.publicKey).slice(0, 8)}…`);
  }
  await listen(control, CONTROL_PORT, "127.0.0.1");
  await syncDirectListener();
  if (managedOrigin && PRIVATE_ORIGIN && directCapable()) {
    await listenCompanionOrigin(managedOrigin, PRIVATE_ORIGIN);
  } else if (managedOrigin && PRIVATE_ORIGIN) {
    console.error("companion: hosted origin listener skipped because TLS could not be initialized");
  }

  // Before advertising, so the first record already carries the name; a later rename withdraws the old one.
  await refreshMachineName();

  // Through the watcher: a laptop may have no addresses yet, and they change
  // under a running sidecar. Discovery failing is never fatal. Never
  // advertise a device port that is not actually listening.
  if (directCapable() && process.env.OMB_COMPANION_BONJOUR !== "0") {
    await watcher.check();
    watcher.start();
  }
  // A rename in Settings reaches the phone within one tick: the watcher re-advertises when the name moves.
  nameTimer = setInterval(
    () => void refreshMachineName().then((changed) => (changed && !stopping && directCapable() ? watcher.check() : undefined)),
    30_000,
  );
  nameTimer.unref?.();

  const addresses = routedAddresses();
  const tailscale = tailscaleAddress(addresses);
  const reach = tailnetName() ?? tailscale ?? addresses[0];
  const on = Object.entries(directRoutes()).filter(([name, value]) => name !== "tailnetName" && value).map(([name]) => name);
  const scheme = tlsMaterial ? "https" : "http";
  console.log(!directCapable()
    ? `companion  remote device access disabled (TLS required, failed to initialize)  →  harness 127.0.0.1:${HARNESS_PORT}`
    : directListening
      ? `companion  ${scheme}://0.0.0.0:${COMPANION_PORT} (${on.join(", ")})  →  harness 127.0.0.1:${HARNESS_PORT}`
      : `companion  no direct way in is on  →  harness 127.0.0.1:${HARNESS_PORT}`);
  if (!parentPort) console.log(`pair here  http://127.0.0.1:${CONTROL_PORT}/#token=${controlToken}`);
  if (reach && directListening) console.log(`on your phone, enter  ${reach}:${COMPANION_PORT}`);
}

const shutdown = async (signal: string): Promise<void> => {
  console.log(`\n${signal} — stopping`);
  // The watcher first, or a tick (or a name refresh already in flight) could re-advertise the withdrawn record.
  stopping = true;
  watcher.stop();
  if (nameTimer) clearInterval(nameTimer);
  await mdns.stop().catch(() => {});
  // close() waits for open connections, and an SSE stream never ends on its own.
  relay?.stop();
  e2e.closeAll();
  e2eOrigin.close();
  proxy.closeViewers();
  companion.closeAllConnections?.();
  control.closeAllConnections?.();
  managedOrigin?.closeAllConnections?.();
  await Promise.all([
    new Promise<void>((r) => companion.close(() => r())),
    new Promise<void>((r) => control.close(() => r())),
    ...(managedOrigin ? [new Promise<void>((r) => managedOrigin.close(() => r()))] : []),
  ]);
  process.exit(0);
};

process.on("SIGINT", () => void shutdown("SIGINT"));
process.on("SIGTERM", () => void shutdown("SIGTERM"));

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
});
