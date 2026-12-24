// The forwarding half of the sidecar. The harness serves only a loopback Host
// (a DNS-rebinding defence), so a device's request is replayed to 127.0.0.1
// as this process, never with the device's Host or Origin.
import { request as httpRequest, type IncomingMessage, type ServerResponse } from "node:http";
import type { Duplex, Readable } from "node:stream";
import { StringDecoder } from "node:string_decoder";
import { createGzip, type Gzip } from "node:zlib";

import { readPhoneRelayBody, type ContinuationHandoffStore, type PhoneRelay } from "./phone-relay.ts";
import {
  bearerToken,
  CLIENT_CAPABILITIES_HEADER,
  CLIENT_CAPABILITIES_VERSION,
  parseClientCapabilities,
  type DeviceCapability,
  type PairingRefusal,
} from "./devices.ts";
import type { E2EDescriptor } from "./e2e/descriptor.ts";
import { e2eContextOf } from "./e2e/origin.ts";
import type { E2EContext } from "./e2e/registry.ts";
import {
  COMPANION_ENDPOINT_KINDS,
  MAX_COMPANION_ENDPOINTS,
  type CompanionEndpoint,
} from "./endpoints.ts";
import {
  denyReason,
  desktopCapabilityFor,
  isBrowserControlAccess,
  isCloudDesktopAccess,
  isDesktopAccess,
  isMessageFileDownload,
  type DesktopCapability,
} from "./routes.ts";
import { createJsonScrubber } from "./json-scrub.ts";
import { acceptsGzip, gzipCandidate, sendTunnelJson, varyOnEncoding } from "./tunnel-gzip.ts";
import { forwardWebSession, forwardWebSessionUpgrade, webSessionPeer, type WebSessionTarget } from "./session-route.ts";
import { CompanionViewerRelay, requestTarget } from "./viewer-relay.ts";
import { createSseScrubber, isJson, scrub } from "./wire.ts";

/** The host computer's local desktop metadata, offered to a paired phone in the endpoint list. */
export interface CompanionDesktopSnapshot {
  rustdesk?: { installed: boolean; running: boolean; ready: boolean; id: string | null; version?: string };
}

export interface ProxyOptions {
  phoneRelay?: PhoneRelay;
  continuationHandoffs?: ContinuationHandoffStore;
  acceptPhoneWorkspaceSnapshot?: (subject: string, body: unknown, delegatedMs?:number) => unknown | null;
  harnessPort: number;
  /** null: bootstrap is not ready yet; undefined: a plain Node harness. */
  mutationToken?: () => string | null;
  authenticate: (
    token: string | undefined,
  ) => {
    id?: string;
    name?: string;
    cloudDesktopAccess: boolean;
    browserControlAccess: boolean;
    /** Legacy aggregate embedded desktop grant; when the fine-grained fields
     * below are absent, this covers view, control and file. */
    desktopAccess?: boolean;
    /** Fine-grained host-confirmed embedded desktop grants; absent means off. */
    desktopViewAccess?: boolean;
    desktopControlAccess?: boolean;
    desktopFileAccess?: boolean;
    /** Explicit continuation handoff grant; absent means off. */
    continuationHandoffAccess?: boolean;
    /** Separate host-confirmed shell grant; absent means off. */
    desktopExecAccess?: boolean;
    /** Phone-confirmed fine-grained capability protocol (2+); 0 is legacy. */
    capabilitiesVersion?: number;
    e2eAt?: number;
  } | null;
  /** Records a phone's authenticated capability advertisement on its device
   * record; the caller may omit it in tests that supply the version directly. */
  confirmClientCapabilities?: (deviceId: string, version: number) => void;
  /** Pairing is handled here and never forwarded: the harness has no such route. */
  redeem: (
    code: string,
    deviceName: unknown,
    pairRequestId?: unknown,
    replacesToken?: unknown,
    capabilitiesVersion?: unknown,
  ) => { token: string; device: unknown } | PairingRefusal;
  serverName: () => string;
  /** The desktop app's version: told only to a paired device. */
  version?: string;
  /** Every host the phone could dial later, best first, sent with the pairing
   * response as an advisory fallback list. */
  hosts?: () => string[];
  /** Complete connection URLs for mobile clients. */
  endpoints?: () => CompanionEndpoint[];
  /** The host's local desktop state (RustDesk), read from a file the host app writes; never throws. */
  desktop?: () => CompanionDesktopSnapshot | null;
  /** The host app's embedded remote-desktop server: loopback only, called with its own token.
   * No separate app and no public listener is involved; the paired device reaches it
   * only through this authenticated sidecar. */
  desktopServer?: { port: number; token: string } | null;
  /** Register one authenticated, live event stream. The tracker can terminate
   * it synchronously on revoke; the returned disposer is called exactly once. */
  connected?: (deviceId: string, disconnect: () => void) => () => void;
  headersTimeoutMs?: number;
  /** Tests only: a lower whole-body ceiling, so a reply past it need not be tens of MiB. */
  wholeJsonBodyBytes?: number;
  /** The `e2e` descriptor for one device (null: the phone pairing now); null when end-to-end is off. */
  e2eDescriptor?: (deviceId: string | null) => E2EDescriptor | null;
  /** A phone paired through an encrypted session keyed by the pairing token: the session is now that device's. */
  e2ePaired?: (context: E2EContext, deviceId: string) => void;
  /** The desktop app's own key save (encrypted store first). When set, a phone's `PUT /api/config` goes here and
   * never to the harness, which would keep the key only in its config file. */
  saveProviderKey?: (patch: unknown) => Promise<{ status: number; body: unknown }>;
}

/** Which listener a request reached. Only `lan` (port 8810, plain HTTP) refuses a device that has gone end-to-end;
 * requests arriving through an encrypted stream are recognised by their socket, whatever this says. */
export type ProxyListener = "lan" | "origin";

/** §11 rule 4 of the wire spec: a phone that has used the encrypted connection never goes back to plain HTTP. */
const UPDATE_APP = { error: "update_app" } as const;

const PAIRING_SESSION_PATHS = new Set(["POST /api/pair", "GET /api/health"]);

/** Requests whose body carries a provider key. */
const KEY_CARRYING = new Set(["PUT /api/config", "POST /api/keys/test"]);

const RELEASE_VERSION = /^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(-[0-9A-Za-z.-]{1,64})?(\+[0-9A-Za-z.-]{1,64})?$/;

/** A token presented inside a session must belong to the device whose psk opened it. */
function e2eRefusal(context: E2EContext, method: string, path: string, deviceId: string | undefined): string | null {
  if (context.peer.kind === "pairing") return PAIRING_SESSION_PATHS.has(`${method} ${path}`) ? null : "pair this phone first";
  return deviceId && deviceId !== context.peer.id ? "this connection belongs to another device" : null;
}

export interface CompanionEndpointSnapshot {
  serverName: string;
  endpoints: CompanionEndpoint[];
}

/** Headers only: an SSE stream deliberately never ends, so the body has no
 * deadline. */
const HEADERS_TIMEOUT_MS = 30_000;
// Must outlast the server's 90-second private-save deadline and stay inside
// the hosted proxy's.
const PHONE_SECRET_HEADERS_TIMEOUT_MS = 105_000;
const PHONE_SECRET_PROVIDE_PATH = /^\/api\/bots\/[\w-]+\/secret-cards\/[\w-]+\/provide(?:\?|$)/;

export function proxyHeadersTimeoutMs(url: string, override?: number): number {
  return override
    ?? (PHONE_SECRET_PROVIDE_PATH.test(url) ? PHONE_SECRET_HEADERS_TIMEOUT_MS : HEADERS_TIMEOUT_MS);
}

/** A JSON reply up to this size is scrubbed whole; past it, it is scrubbed as it streams, so a long history reaches a
 * paired device as it reaches the desktop. Whole, the companion briefly holds several times the body (bytes, text,
 * parsed objects, the re-serialised copy). */
const WHOLE_JSON_BODY_BYTES = 32 * 1024 * 1024;

/** Bounded: an unbounded read on an unauthenticated route is a
 * memory-exhaustion vector. */
const readJson = (req: IncomingMessage, limit = 64 * 1024): Promise<Record<string, unknown>> =>
  new Promise((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > limit) {
        reject(new Error("body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("error", reject);
    req.on("end", () => {
      const text = Buffer.concat(chunks).toString("utf8").trim();
      if (!text) return resolve({});
      try {
        const parsed: unknown = JSON.parse(text);
        resolve(parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : {});
      } catch {
        reject(new Error("invalid JSON body"));
      }
    });
  });

const isPlainValue = (value: unknown): value is string | number | null | undefined =>
  value == null || typeof value === "string" || typeof value === "number";

const PRIVATE_RESPONSE_HEADERS = {
  "cache-control": "private, no-store",
  "cdn-cache-control": "no-store",
  "cloudflare-cdn-cache-control": "no-store",
  pragma: "no-cache",
  vary: "Authorization",
} as const;

/** Responses can cross a public CDN on the managed HTTPS endpoint, so none may
 * become a shared cache entry. Overrides the harness's own headers. */
const privateHeaders = (headers: IncomingMessage["headers"] = {}): IncomingMessage["headers"] => ({
  ...headers,
  ...PRIVATE_RESPONSE_HEADERS,
});

const sendJson = (res: ServerResponse, status: number, body: unknown): void => {
  if (res.headersSent) {
    res.destroy();
    return;
  }
  const text = JSON.stringify(body);
  const headers = { "content-type": "application/json", ...PRIVATE_RESPONSE_HEADERS };
  if (sendTunnelJson(res, status, headers, text)) return;
  res.writeHead(status, { ...headers, "content-length": Buffer.byteLength(text) });
  res.end(text);
};

/** Writes to a device and holds `source` back until that write has reached the socket. Paced by the write's own
 * callback, not the response's 'drain': on Node 24 on Linux a chunked response that wrote a large piece can finish
 * flushing with `writableNeedDrain` still set and never emit 'drain', which left the reply stalled for good. */
function toDevice(res: ServerResponse, data: string | Buffer, source: Readable): void {
  let held = false;
  held = !res.write(data, () => {
    if (held) source.resume();
  });
  if (held) source.pause();
}

/** A JSON reply past the whole-body ceiling, scrubbed as it streams. Bytes that were never JSON go on verbatim, as a
 * small body's do; a body that stops being JSON after its start is out can only be cut off. */
function streamScrubbedJson(harness: IncomingMessage, res: ServerResponse, held: Buffer[]): void {
  const status = harness.statusCode ?? 200;
  const scrubber = createJsonScrubber();
  const decoder = new StringDecoder("utf8");
  const head = Buffer.concat(held);
  let first: string;
  try {
    first = scrubber.write(decoder.write(head));
  } catch {
    res.writeHead(status, privateHeaders(harness.headers));
    toDevice(res, head, harness);
    harness.on("data", (chunk: Buffer) => toDevice(res, chunk, harness));
    harness.on("end", () => res.end());
    return;
  }
  const headers = { ...harness.headers };
  delete headers["content-length"];
  delete headers["content-encoding"];
  delete headers["transfer-encoding"];
  const reply = privateHeaders(headers);
  let zip: Gzip | null = null;
  // A phone tunnel gzips a whole JSON reply; this one is gzipped as it goes.
  if (gzipCandidate(res, status, reply, first)) {
    const vary = varyOnEncoding(reply.vary ?? res.getHeader("vary"));
    if (acceptsGzip(res.req.headers["accept-encoding"])) {
      res.writeHead(status, { ...reply, vary, "content-encoding": "gzip" });
      zip = createGzip();
      const gzipped = zip;
      gzipped.on("data", (chunk: Buffer) => toDevice(res, chunk, gzipped));
      gzipped.on("end", () => res.end());
      gzipped.on("error", () => res.destroy());
      // zlib's own 'drain' is an ordinary stream's, and it holds the harness back while it compresses.
      gzipped.on("drain", () => harness.resume());
    } else {
      res.writeHead(status, { ...reply, vary });
    }
  } else {
    res.writeHead(status, reply);
  }
  const send = (text: string): void => {
    if (!zip) toDevice(res, text, harness);
    else if (!zip.write(text)) harness.pause();
  };
  const finish = (text: string): void => {
    if (zip) zip.end(text);
    else res.end(text);
  };
  const cut = (): void => {
    harness.destroy();
    zip?.destroy();
    res.destroy();
  };
  send(first);
  harness.on("data", (chunk: Buffer) => {
    let text: string;
    try {
      text = scrubber.write(decoder.write(chunk));
    } catch {
      return cut();
    }
    if (text) send(text);
  });
  harness.on("end", () => {
    let rest: string;
    try {
      rest = scrubber.write(decoder.end()) + scrubber.end();
    } catch {
      return cut();
    }
    finish(rest);
  });
}

/** Validated and capped at the network boundary so no producer can publish an
 * extra field, a path-bearing URL or an unbounded list. */
const endpointSnapshot = (options: ProxyOptions): CompanionEndpointSnapshot => {
  const endpoints: CompanionEndpoint[] = [];
  const seen = new Set<string>();
  for (const candidate of options.endpoints?.() ?? []) {
    if (endpoints.length >= MAX_COMPANION_ENDPOINTS) break;
    if (
      !candidate ||
      !COMPANION_ENDPOINT_KINDS.includes(candidate.kind) ||
      typeof candidate.url !== "string" ||
      !Number.isSafeInteger(candidate.priority) ||
      candidate.priority < 0 ||
      candidate.priority > 10_000 ||
      Buffer.byteLength(candidate.url) > 2_048
    ) {
      continue;
    }
    let parsed: URL;
    try {
      parsed = new URL(candidate.url);
    } catch {
      continue;
    }
    if (
      !["http:", "https:"].includes(parsed.protocol) ||
      parsed.username ||
      parsed.password ||
      (parsed.pathname !== "" && parsed.pathname !== "/") ||
      parsed.search ||
      parsed.hash
    ) {
      continue;
    }
    const url = parsed.origin;
    if (seen.has(url)) continue;
    seen.add(url);
    endpoints.push({
      kind: candidate.kind,
      priority: candidate.priority,
      url,
    });
  }
  return {
    serverName: [...options.serverName()].slice(0, 200).join(""),
    endpoints,
  };
};

/** RustDesk IDs are numeric; anything else is treated as missing, never relayed. */
const RUSTDESK_ID = /^\d{5,12}$/;

/** Allowlisted and type-checked at the boundary: the file behind this getter is local, but the phone must never see an
 * unvalidated field. */
const desktopSnapshot = (options: ProxyOptions): CompanionDesktopSnapshot | null => {
  try {
    const snapshot: unknown = options.desktop?.();
    if (!snapshot || typeof snapshot !== "object") return null;
    const rustdesk = (snapshot as { rustdesk?: unknown }).rustdesk;
    if (!rustdesk || typeof rustdesk !== "object" || Array.isArray(rustdesk)) return null;
    const source = rustdesk as Record<string, unknown>;
    const sanitized: NonNullable<CompanionDesktopSnapshot["rustdesk"]> = {
      installed: source.installed === true,
      running: source.running === true,
      ready: source.ready === true,
      id: typeof source.id === "string" && RUSTDESK_ID.test(source.id) ? source.id : null,
    };
    if (typeof source.version === "string") {
      const version = source.version.trim().slice(0, 32);
      if (version) sanitized.version = version;
    }
    return { rustdesk: sanitized };
  } catch {
    return null;
  }
};

export function companionIdentityHeaders(authenticatedDeviceId?: string, mutationToken?: string): Record<string, string> {
  const out: Record<string, string> = {
    // Carries no authority; it only narrows behavior at the harness.
    "x-openmausbot-companion": "1",
  };
  // Never a caller-supplied header: this id comes only from the registry entry
  // that authenticated the bearer.
  if (authenticatedDeviceId && /^[\w-]{1,128}$/.test(authenticatedDeviceId)) {
    out["x-openmausbot-companion-device"] = authenticatedDeviceId;
    if (mutationToken) out["x-openmausbot-companion-auth"] = mutationToken;
  }
  return out;
}

/** An allowlist: `host` and `origin` must not travel, `authorization` is the
 * sidecar's own credential, and hop-by-hop headers are not ours to relay. */
const forwardHeaders = (req: IncomingMessage, authenticatedDeviceId?: string, mutationToken?: string): Record<string, string> => {
  const out: Record<string, string> = {
    accept: String(req.headers.accept ?? "*/*"),
    ...companionIdentityHeaders(authenticatedDeviceId, mutationToken),
  };
  const contentType = req.headers["content-type"];
  if (contentType) out["content-type"] = String(contentType);
  // A trustworthy byte count lets the harness reserve disk quota up front.
  const contentLength = req.headers["content-length"];
  if (
    typeof contentLength === "string"
    && /^(?:0|[1-9]\d*)$/.test(contentLength)
    && Number.isSafeInteger(Number(contentLength))
  ) {
    out["content-length"] = contentLength;
  }
  // Last-Event-ID lets a reconnecting client resume instead of re-hydrating.
  const lastEventId = req.headers["last-event-id"];
  if (lastEventId) out["last-event-id"] = String(lastEventId);
  // Only canonical single-range shapes travel; anything else gets the
  // complete file.
  const range = req.headers.range;
  if (typeof range === "string") {
    const canonical = range.trim();
    if (/^bytes=\d*-\d*$/.test(canonical)) out.range = canonical;
  }
  return out;
};

/** Read-only (`action: "check"`); every failure is "no". */
function harnessControlCheck(options: ProxyOptions) {
  return (deviceId: string, botId: string, controlLeaseId: string): Promise<boolean> => new Promise((resolve) => {
    const mutationToken = options.mutationToken?.();
    if (options.mutationToken && !mutationToken) return resolve(false);
    const body = JSON.stringify({ action: "check", controlLeaseId });
    const headers: Record<string, string> = {
      accept: "application/json",
      "content-type": "application/json",
      "content-length": String(Buffer.byteLength(body)),
      "x-openmausbot-companion": "1",
      "x-openmausbot-companion-device": deviceId,
    };
    if (mutationToken) headers["x-openmausbot-companion-auth"] = mutationToken;
    const request = httpRequest({
      hostname: "127.0.0.1",
      port: options.harnessPort,
      path: `/api/bots/${encodeURIComponent(botId)}/computer/control`,
      method: "POST",
      headers,
    }, (response) => {
      const chunks: Buffer[] = [];
      let size = 0;
      response.on("data", (chunk: Buffer) => {
        size += chunk.length;
        if (size > 16_384) return request.destroy();
        chunks.push(chunk);
      });
      response.once("end", () => {
        try {
          const parsed = JSON.parse(Buffer.concat(chunks).toString("utf8")) as { owned?: unknown };
          resolve(response.statusCode === 200 && parsed.owned === true);
        } catch {
          resolve(false);
        }
      });
      response.once("error", () => resolve(false));
    });
    request.setTimeout(5_000, () => request.destroy());
    request.once("error", () => resolve(false));
    request.end(body);
  });
}

/** The fine-grained grants a device currently holds. A test or caller that
 * only supplies the legacy aggregate gets all three from that bit; production
 * device records always carry the fine-grained fields. */
function desktopGrants(device: {
  desktopAccess?: boolean;
  desktopViewAccess?: boolean;
  desktopControlAccess?: boolean;
  desktopFileAccess?: boolean;
}): { view: boolean; control: boolean; file: boolean } {
  const legacy = device.desktopAccess === true;
  return {
    view: device.desktopViewAccess === undefined ? legacy : device.desktopViewAccess === true,
    control: device.desktopControlAccess === undefined ? legacy : device.desktopControlAccess === true,
    file: device.desktopFileAccess === undefined ? legacy : device.desktopFileAccess === true,
  };
}

const DESKTOP_STREAM_CAPABILITY: Record<DesktopCapability, DeviceCapability> = {
  view: "desktopView",
  control: "desktopControl",
  file: "desktopFile",
  exec: "desktopExec",
};

const CLIENT_UPGRADE_ERROR =
  "Update Moze on your phone to use per-device Mac desktop permissions; this paired device cannot confirm them yet.";

type DesktopRefusal = { status: number; error: string; code?: string };

/** Empty `desktopServer` still answers the release attempt as a no-op. */
export function createProxyHandler(options: ProxyOptions) {
  const webSessionTarget = (req: IncomingMessage): WebSessionTarget =>
    ({ harnessPort: options.harnessPort, headersTimeoutMs: proxyHeadersTimeoutMs(req.url ?? "", options.headersTimeoutMs) });
  const viewers = new CompanionViewerRelay({ checkControl: harnessControlCheck(options) });
  type CapabilityStream = { capability: DeviceCapability; close: () => void };
  const capabilityStreams = new Map<string, Set<CapabilityStream>>();
  /** Best effort: tell the local desktop server to release any mouse button or
   * key a revoked phone may have left held. The host also has a 30s fallback. */
  const releaseDesktopInput = (): void => {
    const desktop = options.desktopServer;
    if (!desktop) return;
    const payload = JSON.stringify({
      events: [
        { type: "release" },
        { type: "mouse", action: "up", button: "left" },
      ],
    });
    try {
      const request = httpRequest({
        host: "127.0.0.1",
        port: desktop.port,
        method: "POST",
        path: "/input",
        headers: {
          "x-moze-desktop-token": desktop.token,
          "content-type": "application/json",
          "content-length": String(Buffer.byteLength(payload)),
        },
      }, (reply) => {
        reply.resume();
      });
      request.on("socket", (socket) => socket.unref?.());
      request.setTimeout(2_000, () => request.destroy());
      request.on("error", () => {});
      request.end(payload);
    } catch {
      // The host's own idle release still protects the desktop.
    }
  };
  const closeCapabilityStreams = (deviceId: string, capability?: DeviceCapability): void => {
    const open = capabilityStreams.get(deviceId);
    if (!open) return;
    for (const entry of [...open]) {
      if (capability && entry.capability !== capability) continue;
      open.delete(entry);
      entry.close();
    }
    if (open.size === 0 && capabilityStreams.get(deviceId) === open) capabilityStreams.delete(deviceId);
  };
  /** Each device's open `/api/events` streams, for the events the sidecar itself sends. */
  const eventStreams = new Map<string, Set<(event: string) => void>>();
  const version = options.version !== undefined && RELEASE_VERSION.test(options.version) ? options.version : undefined;
  const endpointsFor = (deviceId: string | null) => {
    const descriptor = options.e2eDescriptor?.(deviceId) ?? null;
    const desktop = desktopSnapshot(options);
    return {
      ...endpointSnapshot(options),
      ...(version ? { version } : {}),
      ...(descriptor ? { e2e: descriptor } : {}),
      ...(desktop ? { desktop } : {}),
    };
  };
  const forwardDesktop = (
    req: IncomingMessage,
    res: ServerResponse,
    path: string,
    method: string,
    guard?: {
      deviceId?: string;
      refusal: () => DesktopRefusal | null;
      grants?: () => { view: boolean; control: boolean; file: boolean } | null;
    },
  ): void => {
    const refuse = (): boolean => {
      const denied = guard?.refusal() ?? null;
      if (!denied) return false;
      if (!res.headersSent) {
        sendJson(res, denied.status, {
          error: denied.error,
          ...(denied.code ? { code: denied.code } : {}),
        });
      } else if (!res.destroyed) res.destroy();
      return true;
    };
    if (refuse()) return;
    const desktop = options.desktopServer;
    if (!desktop) {
      return sendJson(res, 503, { error: "the Mac desktop service is not running; open Moze on the Mac and try again" });
    }
    const suffix = path.slice("/api/companion/desktop".length);
    const routes = new Map<string, string>([
      ["/info", "GET"],
      ["/health", "GET"],
      ["/frame", "GET"],
      ["/stream", "GET"],
      ["/h264", "GET"],
      ["/windows", "GET"],
      ["/window/focus", "POST"],
      ["/input", "POST"],
      ["/upload", "POST"],
      ["/delegate", "POST"],
      ["/exec", "POST"],
      ["/request-permissions", "POST"],
    ]);
    if (routes.get(suffix) !== method) {
      return sendJson(res, 404, { error: `no route: ${method} ${path}` });
    }
    const query = (() => {
      const raw = req.url ?? "";
      const at = raw.indexOf("?");
      return at >= 0 ? raw.slice(at) : "";
    })();
    const isContinuousStream = suffix === "/stream" || suffix === "/h264";
    let upstream: ReturnType<typeof httpRequest> | null = null;
    let released = false;
    let unregister: (() => void) | null = null;
    const deviceId = guard?.deviceId;
    const desktopRequestCapability = desktopCapabilityFor(method, path);
    if (deviceId && desktopRequestCapability) {
      // A capability or device revocation closes requests already in flight,
      // including long /exec runs, uploads and open frame streams. Each stream
      // is tagged with its own capability so revoking input leaves picture
      // streams open, and revoking picture leaves input open.
      const close = () => {
        try {
          upstream?.destroy();
        } catch {
        }
        if (!res.destroyed) res.destroy();
      };
      const entry: CapabilityStream = {
        capability: DESKTOP_STREAM_CAPABILITY[desktopRequestCapability],
        close,
      };
      const open = capabilityStreams.get(deviceId) ?? new Set<CapabilityStream>();
      open.add(entry);
      capabilityStreams.set(deviceId, open);
      unregister = () => {
        open.delete(entry);
        if (open.size === 0 && capabilityStreams.get(deviceId) === open) capabilityStreams.delete(deviceId);
      };
    }
    const finish = () => {
      if (released) return;
      released = true;
      unregister?.();
      unregister = null;
    };
    res.once("close", finish);
    res.once("finish", finish);
    const send = (body: Record<string, unknown> | null) => {
      if (released) return;
      // Re-check after the (possibly asynchronous) body read: a token or
      // capability revoked while the body arrived must not reach the desktop.
      if (refuse()) {
        finish();
        return;
      }
      const payload = body ? JSON.stringify(body) : null;
      // A shell command can legitimately run for minutes; the desktop's /exec
      // answer arrives only when it finishes, so do not cut it off at the
      // ordinary 30s idle timeout. `/stream` & `/h264` are continuous streams.
      const execSeconds = suffix === "/exec"
        ? Math.min(900, Math.max(1, Number(body?.timeout_seconds) || 120))
        : 0;
      const idleTimeoutMs = isContinuousStream
        ? 0
        : (execSeconds ? execSeconds * 1_000 + 15_000 : 30_000);
      if (isContinuousStream) {
        req.socket?.setNoDelay(true);
        res.socket?.setNoDelay(true);
      }
      const request = httpRequest({
        host: "127.0.0.1",
        port: desktop.port,
        method,
        path: suffix + query,
        headers: {
          "x-moze-desktop-token": desktop.token,
          ...(payload ? {
            "content-type": "application/json",
            "content-length": String(Buffer.byteLength(payload)),
          } : {}),
        },
      }, (reply) => {
        // Authorization can change while the desktop is preparing headers.
        if (refuse()) {
          reply.resume();
          finish();
          return;
        }
        if (suffix === "/info" && method === "GET") {
          // Overlay the device's grants on the host's macOS permission report
          // so a revoked control grant disables input on the next info refresh
          // even while screen viewing continues.
          const chunks: Buffer[] = [];
          let size = 0;
          let cut = false;
          reply.on("data", (chunk: Buffer) => {
            size += chunk.length;
            if (size > 65_536) {
              cut = true;
              reply.destroy();
              finish();
              if (!res.headersSent) sendJson(res, 502, { error: "the Mac desktop service sent an oversized reply" });
              return;
            }
            chunks.push(chunk);
          });
          reply.on("error", () => {
            if (cut) return;
            finish();
            if (res.headersSent || res.destroyed) return;
            sendJson(res, 503, { error: "the Mac desktop service did not answer" });
          });
          reply.on("end", () => {
            if (cut || res.destroyed) return;
            if (refuse()) {
              finish();
              return;
            }
            const grants = guard?.grants?.() ?? null;
            let parsed: unknown = null;
            try {
              parsed = JSON.parse(Buffer.concat(chunks).toString("utf8"));
            } catch {
              parsed = null;
            }
            if (!grants || !parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
              const raw = Buffer.concat(chunks);
              const type = typeof reply.headers["content-type"] === "string"
                ? reply.headers["content-type"]
                : "application/json";
              res.writeHead(reply.statusCode ?? 502, {
                "content-type": type,
                "cache-control": "no-store",
                "content-length": String(raw.byteLength),
              });
              res.end(raw);
              finish();
              return;
            }
            const info = parsed as Record<string, unknown>;
            const hostControl = typeof info.controlAvailable === "boolean"
              ? info.controlAvailable
              : info.accessibility === true;
            info.controlAvailable = hostControl && grants.control;
            const rawCapabilities = info.capabilities;
            if (rawCapabilities && typeof rawCapabilities === "object" && !Array.isArray(rawCapabilities)) {
              const capabilities = { ...(rawCapabilities as Record<string, unknown>) };
              if (typeof capabilities.control === "boolean") {
                capabilities.control = capabilities.control && grants.control;
              }
              if (typeof capabilities.upload === "boolean") {
                capabilities.upload = capabilities.upload && grants.file;
              }
              if (typeof capabilities.picture === "boolean") {
                capabilities.picture = capabilities.picture && grants.view;
              }
              info.capabilities = capabilities;
            }
            const text = JSON.stringify(info);
            res.writeHead(reply.statusCode ?? 502, {
              "content-type": "application/json",
              "cache-control": "no-store",
              "content-length": String(Buffer.byteLength(text)),
            });
            res.end(text);
            finish();
          });
          return;
        }
        const headers: Record<string, string> = {
          "cache-control": "no-store",
          ...(isContinuousStream ? { "x-accel-buffering": "no" } : {}),
        };
        for (const name of ["content-type", "content-length", "x-frame-width", "x-frame-height", "x-frame-seq"]) {
          const value = reply.headers[name];
          if (typeof value === "string") headers[name] = value;
        }
        res.writeHead(reply.statusCode ?? 502, headers);
        if (isContinuousStream && typeof res.flushHeaders === "function") {
          res.flushHeaders();
        }
        reply.pipe(res);
      });
      upstream = request;
      request.on("error", (error) => {
        finish();
        if (res.destroyed) return;
        if (!res.headersSent) sendJson(res, 503, { error: `the Mac desktop service did not answer: ${error.message}` });
        else res.destroy(error);
      });
      if (idleTimeoutMs > 0) {
        request.setTimeout(idleTimeoutMs, () => request.destroy(new Error("desktop request timed out")));
      }
      if (payload) request.write(payload);
      request.end();
    };
    if (method !== "POST") return send(null);
    readJson(req, suffix === "/upload" ? 384 * 1024 : suffix === "/delegate" ? 512 * 1024 : 64 * 1024).then((body) => send(body), () => {
      finish();
      if (!res.headersSent) sendJson(res, 400, { error: "invalid JSON body" });
    });
  };

  const handle = function handle(req: IncomingMessage, res: ServerResponse, listener: ProxyListener = "lan"): void {
    const target = requestTarget(req.url);
    if (!target) return sendJson(res, 400, { error: "invalid request target" });
    const path = (req.url ?? "/").split("?")[0];
    const method = req.method ?? "GET";

    // A native app sends no Origin: anything with one is a browser, refused
    // before the token is looked at.
    if (req.headers.origin) {
      return sendJson(res, 403, { error: "forbidden: cross-origin request" });
    }

    const token = bearerToken(req.headers.authorization);
    const device = options.authenticate(token);
    // A phone that advertises the fine-grained permission protocol proves it
    // on an authenticated request; record it so the owner can manage grants.
    const advertisedCapabilities = parseClientCapabilities(req.headers[CLIENT_CAPABILITIES_HEADER]);
    if (device?.id && advertisedCapabilities >= CLIENT_CAPABILITIES_VERSION) {
      try {
        options.confirmClientCapabilities?.(device.id, advertisedCapabilities);
      } catch {
        // The header still confirms this request; the next one retries the save.
      }
    }
    const e2e = e2eContextOf(req.socket);
    // Reserve these paths before any harness or web-session forwarding.
    if (path.startsWith("/api/companion/phone/relay") || target.pathname.startsWith("/api/companion/phone/relay")) {
      const relay = options.phoneRelay;
      const action = /^\/api\/companion\/phone\/relay\/(poll|check|finish|disconnect)$/.exec(path)?.[1];
      if (!relay || listener !== "lan" || e2e || !(req.socket as {encrypted?: boolean}).encrypted ||
          req.headers.origin !== undefined || method !== "POST" || req.url !== path || !action) {
        return sendJson(res, 404, {error: "unavailable"});
      }
      if (!token || !device?.id || device.e2eAt) return sendJson(res, 401, {error: "paired device required"});
      const subject = device.id;
      res.setHeader("cache-control", "no-store");
      readPhoneRelayBody(req, action !== "finish").then(async raw => {
        if (res.destroyed) return;
        const authorized = () => {
          const current = options.authenticate(token);
          return !!current && current.id === subject && !current.e2eAt;
        };
        if (!authorized()) return sendJson(res, 401, {error: "paired device required"});
        if (action === "poll" && relay.paused(subject, raw)) {
          return sendJson(res, 409, {error: "device access paused"});
        }
        const cancel = new AbortController();
        if (action === "poll") res.once("close", () => cancel.abort());
        const reply = action === "poll" ? await relay.waitForPoll(subject, raw, cancel.signal, authorized) :
          action === "finish" ? relay.finish(subject, raw) :
          action === "check" ? relay.check(subject, raw) : relay.disconnect(subject, raw, true);
        if (res.destroyed || cancel.signal.aborted) return;
        if (action === "poll") {
          if (!authorized()) return sendJson(res, 401, {error: "paired device required"});
          if (relay.paused(subject, raw)) return sendJson(res, 409, {error: "device access paused"});
        }
        if (!reply) return sendJson(res, 400, {error: "invalid or expired phone operation"});
        return sendJson(res, 200, reply);
      }, () => { if (!res.destroyed) sendJson(res, 400, {error: "invalid request"}); }).catch(() => {
        if (!res.destroyed && !res.headersSent) sendJson(res, 503, {error: "relay unavailable"});
      });
      return;
    }
    const webPeer = webSessionPeer(e2e, req);
    if (webPeer) return forwardWebSession(webSessionTarget(req), webPeer, req, res);
    if (!e2e && listener === "lan" && device?.e2eAt && path !== "/api/health") return sendJson(res, 426, UPDATE_APP);
    const e2eDenial = e2e ? e2eRefusal(e2e, method, path, device?.id) : null;
    if (e2eDenial) return sendJson(res, 401, { error: e2eDenial });
    if (path === "/api/companion/handoff/offer" || path === "/api/companion/handoff/inbox" || path.startsWith("/api/companion/handoff/")) {
      const store = options.continuationHandoffs;
      if (!store) return sendJson(res, 404, { error: "unavailable" });
      if (!device?.id) return sendJson(res, 401, { error: "paired device required" });
      res.setHeader("cache-control", "no-store");
      if (method === "GET" && path === "/api/companion/handoff/inbox") {
        const current = options.authenticate(token);
        if (!current?.id || current.id !== device.id) return sendJson(res, 401, { error: "paired device required" });
        if (current.continuationHandoffAccess !== true) {
          return sendJson(res, 403, { error: "continuation handoff is off for this device", code: "handoff_revoked" });
        }
        return sendJson(res, 200, { schemaVersion: 1, items: store.list(device.id) });
      }
      if (method === "POST" && path === "/api/companion/handoff/offer") {
        readJson(req, 384 * 1024).then((body) => {
          const current = options.authenticate(token);
          if (!current?.id || current.id !== device.id) return sendJson(res, 401, { error: "paired device required" });
          if (current.continuationHandoffAccess !== true) {
            return sendJson(res, 403, { error: "continuation handoff is off for this device", code: "handoff_revoked" });
          }
          const offered = store.offer(current.id, current.name ?? "Phone", "phoneToMac", body);
          if (!offered.ok) return sendJson(res, offered.status, { error: offered.error, code: offered.code });
          return sendJson(res, offered.deduplicated ? 200 : 201, { handoff: offered.handoff, deduplicated: offered.deduplicated });
        }, () => { if (!res.headersSent) sendJson(res, 400, { error: "invalid handoff body" }); });
        return;
      }
      const statusMatch = /^\/api\/companion\/handoff\/([A-Za-z0-9_.:-]{8,96})$/.exec(path);
      if (method === "GET" && statusMatch) {
        const current = options.authenticate(token);
        if (!current?.id || current.id !== device.id) return sendJson(res, 401, { error: "paired device required" });
        const item = store.getReadOnly(current.id, statusMatch[1]!);
        if (!item) return sendJson(res, 404, { error: "handoff not found", code: "handoff_not_found" });
        return sendJson(res, 200, { handoff: item });
      }
      const respondMatch = /^\/api\/companion\/handoff\/([A-Za-z0-9_.:-]{8,96})\/respond$/.exec(path);
      if (method === "POST" && respondMatch) {
        readJson(req, 4096).then((body) => {
          const current = options.authenticate(token);
          if (!current?.id || current.id !== device.id) return sendJson(res, 401, { error: "paired device required" });
          if (current.continuationHandoffAccess !== true) {
            return sendJson(res, 403, { error: "continuation handoff is off for this device", code: "handoff_revoked" });
          }
          const resBody = store.respond(current.id, respondMatch[1]!, body.decision, "macToPhone");
          if (!resBody.ok) return sendJson(res, resBody.status, { error: resBody.error, code: resBody.code });
          return sendJson(res, 200, { handoff: resBody.handoff });
        }, () => { if (!res.headersSent) sendJson(res, 400, { error: "invalid decision body" }); });
        return;
      }
      const revokeMatch = /^\/api\/companion\/handoff\/([A-Za-z0-9_.:-]{8,96})\/revoke$/.exec(path);
      if (method === "POST" && revokeMatch) {
        const current = options.authenticate(token);
        if (!current?.id || current.id !== device.id) return sendJson(res, 401, { error: "paired device required" });
        const resBody = store.revoke(current.id, revokeMatch[1]!, "phoneToMac");
        if (!resBody.ok) return sendJson(res, resBody.status, { error: resBody.error, code: resBody.code, ...(resBody.handoff ? { handoff: resBody.handoff } : {}) });
        return sendJson(res, 200, { handoff: resBody.handoff });
      }
      return sendJson(res, 404, { error: `no route: ${method} ${path}` });
    }
    if (path === "/api/companion/phone/snapshot") {
      const store = options.acceptPhoneWorkspaceSnapshot;
      if (!store || listener !== "lan" || !(req.socket as { encrypted?: boolean }).encrypted ||
          e2e || (method !== "POST" && method !== "GET") || req.url !== path) {
        return sendJson(res, 404, { error: "unavailable" });
      }
      if (!device?.id) return sendJson(res, 401, { error: "paired device required" });
      if (method === "GET") {
        return sendJson(res, 200, {v: 1, deviceId: device.id, available: true});
      }
      readJson(req, 64 * 1024).then((body) => {
        const current = options.authenticate(token);
        if (!current?.id || current.id !== device.id) return sendJson(res, 401, { error: "paired device required" });
        // A delegated snapshot is shorter lived than a manually previewed one.
        // Its generation is an authorization fence, not a wire credential.
        let snapshot:unknown = body;
        let delegatedMs:number|undefined;
        if (body && typeof body === "object" && Object.hasOwn(body,"grantId")) {
          const {grantId,...projection} = body as Record<string,unknown>;
          delegatedMs = options.phoneRelay?.snapshotLease(current.id,grantId,true);
          if (!delegatedMs) return sendJson(res,403,{error:"grant expired"});
          snapshot = projection;
        }
        const accepted = store(current.id,snapshot,delegatedMs);
        if (!accepted) return sendJson(res, 400, { error: "invalid or expired snapshot" });
        return sendJson(res, 200, accepted);
      }, () => { if (!res.headersSent) sendJson(res, 400, { error: "invalid snapshot" }); });
      return;
    }
    const browserRequest = isBrowserControlAccess(method, path);
    const browserRefusal = () => {
      if (!browserRequest) return null;
      const current = options.authenticate(token);
      if (!current || current.id !== device?.id) {
        return { status: 401, error: "pair this device from Remote access settings on the host computer" };
      }
      return current.browserControlAccess ? null : {
        status: 403,
        error: "browser control is off for this device — enable it in Remote access settings on the host computer",
      };
    };
    const desktopRequest = isDesktopAccess(method, path);
    const desktopRefusal = (): DesktopRefusal | null => {
      if (!desktopRequest) return null;
      const current = options.authenticate(token);
      if (!current?.id || current.id !== device?.id) {
        return { status: 401, error: "pair this device from Remote access settings on the host computer" };
      }
      const clientVersion = Math.max(
        current.capabilitiesVersion ?? 0,
        advertisedCapabilities,
      );
      if (clientVersion < CLIENT_CAPABILITIES_VERSION) {
        return { status: 403, error: CLIENT_UPGRADE_ERROR, code: "client_upgrade_required" };
      }
      const capability = desktopCapabilityFor(method, path);
      const grants = desktopGrants(current);
      if (capability === "exec") {
        if (current.desktopExecAccess !== true) {
          return {
            status: 403,
            code: "exec_revoked",
            error: "command execution on this Mac is off for this device — enable it explicitly in Remote access settings on the host computer",
          };
        }
        if (!grants.view && !grants.control && !grants.file && current.cloudDesktopAccess !== true) {
          return {
            status: 403,
            code: "exec_revoked",
            error: "command execution needs a Mac desktop or assistant grant for this device — enable one in Remote access settings on the host computer first",
          };
        }
        return null;
      }
      if (capability === "view" && !grants.view) {
        return {
          status: 403,
          code: "view_revoked",
          error: "viewing the Mac screen is off for this device — enable View screen in Remote access settings on the host computer",
        };
      }
      if (capability === "control" && !grants.control) {
        return {
          status: 403,
          code: "control_revoked",
          error: "control input on this Mac is off for this device — enable Control input in Remote access settings on the host computer",
        };
      }
      if (capability === "file" && !grants.file) {
        return {
          status: 403,
          code: "file_revoked",
          error: "file transfer to this Mac is off for this device — enable File transfer in Remote access settings on the host computer",
        };
      }
      return null;
    };
    if (viewers.isViewerPath(req.url)) {
      viewers.handleHttp(req, res, device);
      return;
    }
    const denial = denyReason({
      path,
      method,
      authenticated: Boolean(device),
    });
    if (denial) return sendJson(res, denial.status, { error: denial.error });

    // A provider key never crosses the LAN in the clear: on the plain listener it must arrive inside an encrypted session.
    if (!e2e && listener === "lan" && KEY_CARRYING.has(`${method} ${path}`)) {
      return sendJson(res, 403, { error: "API keys can only be sent over an encrypted connection. Update the app and try again." });
    }

    // Pairing grants the ordinary companion surface, not a computer's browser
    // session; the owner enables this per device, off by default.
    if (isCloudDesktopAccess(method, path) && !device?.cloudDesktopAccess) {
      return sendJson(res, 403, {
        error: "computer access is off for this device — enable it in OpenMausBot → Settings → Remote access",
      });
    }

    // A separate grant: this browser is normally signed into the person's own accounts.
    if (isBrowserControlAccess(method, path) && !device?.browserControlAccess) {
      return sendJson(res, 403, {
        error: "browser control is off for this device — open Remote access on the computer and turn on \"Allow browser control\" for it",
      });
    }

    // The host app's embedded desktop: sidecar-owned and authenticated by the
    // same device token, but every request needs an explicit per-device host
    // grant. /exec needs a second, separate grant; both default off.
    if (desktopRequest) {
      const refusal = desktopRefusal();
      if (refusal) {
        return sendJson(res, refusal.status, {
          error: refusal.error,
          ...(refusal.code ? { code: refusal.code } : {}),
        });
      }
      return forwardDesktop(req, res, path, method, {
        deviceId: device?.id,
        refusal: desktopRefusal,
        grants: () => {
          const current = options.authenticate(token);
          if (!current?.id || current.id !== device?.id) return null;
          return desktopGrants(current);
        },
      });
    }

    const viewerClose = /^\/api\/bots\/([\w-]+)\/computer\/viewer-close$/.exec(path);
    if (viewerClose && device?.id) viewers.close(device.id, viewerClose[1]);

    if (method === "POST" && path === "/api/pair") {
      readJson(req).then(
        (body) => {
          const credential = body.credential ?? body.code;
          if (!isPlainValue(credential) || !isPlainValue(body.deviceName)) {
            return sendJson(res, 400, { error: "invalid pairing request", code: "pairing_bad_request" } satisfies PairingRefusal);
          }
          const result = options.redeem(
            String(credential ?? ""),
            body.deviceName,
            body.pairRequestId,
            body.replacesToken,
            body.capabilitiesVersion,
          );
          if ("error" in result) return sendJson(res, 401, { error: result.error, code: result.code } satisfies PairingRefusal);
          const pairedId = (result.device as { id?: unknown } | null)?.id;
          if (e2e && typeof pairedId === "string") options.e2ePaired?.(e2e, pairedId);
          const hosts = options.hosts?.() ?? [];
          const endpoints = options.endpoints?.() ?? [];
          const descriptor = options.e2eDescriptor?.(typeof pairedId === "string" ? pairedId : null) ?? null;
          const response: typeof result & {
            serverName: string;
            hosts?: string[];
            endpoints?: CompanionEndpoint[];
            e2e?: E2EDescriptor;
            capabilitiesVersion?: number;
          } = {
            ...result,
            serverName: options.serverName(),
            capabilitiesVersion: CLIENT_CAPABILITIES_VERSION,
          };
          if (hosts.length) response.hosts = hosts;
          if (endpoints.length) response.endpoints = endpoints;
          if (descriptor) response.e2e = descriptor;
          return sendJson(res, 201, response);
        },
        (error: Error) => sendJson(res, 400, { error: error.message, code: "pairing_bad_request" } satisfies PairingRefusal),
      ).catch((error: unknown) => {
        console.error("companion: pairing failed", error);
        sendJson(res, 500, { error: "could not complete the pairing", code: "pairing_failed" } satisfies PairingRefusal);
      });
      return;
    }

    // Sidecar-owned state: answered here after the bearer and default-deny
    // checks, never sent to the harness.
    if (method === "GET" && path === "/api/companion/endpoints") {
      return sendJson(res, 200, endpointsFor(device?.id ?? null));
    }
    if (method === "GET" && path === "/api/companion/capabilities") {
      if (!device) {
        return sendJson(res, 401, {
          ok: false,
          status: "unpaired",
          code: "unpaired",
          error: "This Mac pairing is no longer valid.",
        });
      }
      const grants = desktopGrants(device);
      return sendJson(res, 200, {
        ok: true,
        paired: true,
        deviceId: device.id ?? null,
        serverName: options.serverName(),
        capabilitiesVersion: device.capabilitiesVersion ?? 0,
        checkedAtMs: Date.now(),
        capabilities: {
          pair: true,
          assistantFiles: grants.file,
          transferFile: grants.file,
          desktopFile: grants.file,
          remote: grants.view || grants.control,
          desktopView: grants.view,
          desktopControl: grants.control,
          desktopExec: device.desktopExecAccess === true,
          continuationHandoff: device.continuationHandoffAccess === true,
          cloudDesktop: device.cloudDesktopAccess === true,
          browserControl: device.browserControlAccess === true,
        },
      });
    }

    const { saveProviderKey } = options;
    if (device && saveProviderKey && method === "PUT" && path === "/api/config") {
      readJson(req, 8 * 1024).then(
        (body) => saveProviderKey(body).then((reply) => sendJson(res, reply.status, scrub(reply.body))),
        (error: Error) => sendJson(res, 400, { error: error.message }),
      ).catch(() => sendJson(res, 502, { error: "the key could not be saved on this computer" }));
      return;
    }

    const mutationToken = device ? options.mutationToken?.() : undefined;
    if (device && options.mutationToken && !mutationToken) {
      return sendJson(res, 503, { error: "The desktop connection is starting. Please try again shortly." });
    }
    const upstream = httpRequest(
      {
        hostname: "127.0.0.1",
        port: options.harnessPort,
        path: req.url,
        method,
        headers: forwardHeaders(req, device?.id, mutationToken ?? undefined),
      },
      (harness) => {
        clearTimeout(headersDeadline);
        // A grant revoked while the native browser opens must not expose frames.
        const refusal = browserRefusal();
        if (refusal) {
          harness.destroy();
          return sendJson(res, refusal.status, { error: refusal.error });
        }
        // Health comes from the harness, read under a tiny bound and replaced
        // whole so its pid/static fields never cross the public tunnel.
        if (method === "GET" && path === "/api/health") {
          const chunks: Buffer[] = [];
          let size = 0;
          let finished = false;
          const fail = () => {
            if (finished) return;
            finished = true;
            sendJson(res, 502, { error: "OpenMausBot is not ready on this computer" });
          };
          harness.on("data", (chunk: Buffer) => {
            size += chunk.length;
            if (size > 4_096) {
              harness.destroy();
              fail();
              return;
            }
            chunks.push(chunk);
          });
          harness.on("error", fail);
          harness.on("end", () => {
            if (finished) return;
            let identity: unknown;
            try {
              identity = JSON.parse(Buffer.concat(chunks).toString("utf8"));
            } catch {
              fail();
              return;
            }
            // SAFETY: identity is untrusted JSON; the assertion only permits
            // reading one optional property compared to a fixed literal.
            if (
              (harness.statusCode ?? 500) < 200 ||
              (harness.statusCode ?? 500) >= 300 ||
              (identity as { app?: unknown } | null)?.app !== "openmausbot"
            ) {
              fail();
              return;
            }
            finished = true;
            sendJson(res, 200, { app: "openmausbot", ...(device && version ? { version } : {}) });
          });
          return;
        }

        const contentType = harness.headers["content-type"];
        const isStream = String(contentType ?? "").includes("text/event-stream");

        if (isStream) {
          const streamStatus = harness.statusCode ?? 500;
          const tracksDeviceConnection = method === "GET"
            && path === "/api/events"
            && streamStatus >= 200
            && streamStatus < 300
            && Boolean(device?.id);
          const currentDevice = tracksDeviceConnection ? options.authenticate(token) : device;
          if (tracksDeviceConnection && currentDevice?.id !== device?.id) {
            harness.destroy();
            return sendJson(res, 401, {
              error: "pair this device from Remote access settings on the host computer",
            });
          }
          const disconnect = () => {
            if (!harness.destroyed) harness.destroy();
            if (!res.destroyed) res.destroy();
          };
          let releaseConnection =
            tracksDeviceConnection && currentDevice?.id
              ? options.connected?.(currentDevice.id, disconnect) ?? null
              : null;
          // Capability-only streams must close when the capability is revoked;
          // `connected` covers only /api/events.
          const capabilityOwner = isBrowserControlAccess(method, path) ? device?.id : undefined;
          const capabilityEntry: CapabilityStream | null = capabilityOwner
            ? { capability: "browserControl", close: disconnect }
            : null;
          if (capabilityOwner && capabilityEntry) {
            const open = capabilityStreams.get(capabilityOwner) ?? new Set<CapabilityStream>();
            open.add(capabilityEntry);
            capabilityStreams.set(capabilityOwner, open);
          }
          // The scrubber hands on whole events only, so an event written here never splits one of the harness's.
          const pushTo = tracksDeviceConnection && currentDevice?.id ? currentDevice.id : undefined;
          const push = (event: string) => {
            if (!res.destroyed && !res.writableEnded) res.write(event);
          };
          if (pushTo) {
            const open = eventStreams.get(pushTo) ?? new Set<(event: string) => void>();
            open.add(push);
            eventStreams.set(pushTo, open);
          }
          const release = () => {
            releaseConnection?.();
            releaseConnection = null;
            if (pushTo) {
              const open = eventStreams.get(pushTo);
              open?.delete(push);
              if (open && open.size === 0) eventStreams.delete(pushTo);
            }
            if (capabilityOwner && capabilityEntry) {
              const open = capabilityStreams.get(capabilityOwner);
              open?.delete(capabilityEntry);
              if (open && open.size === 0) capabilityStreams.delete(capabilityOwner);
            }
          };
          // content-length is meaningless here, and content-encoding would be a
          // lie once the bytes are rewritten.
          res.writeHead(harness.statusCode ?? 200, {
            "content-type": "text/event-stream",
            ...PRIVATE_RESPONSE_HEADERS,
            "cache-control": "private, no-store, no-transform",
            connection: "keep-alive",
            "x-accel-buffering": "no",
          });
          res.flushHeaders?.();
          res.socket?.setNoDelay(true);
          // TCP keepalive, so a vanished phone cannot leave the desktop
          // indicator green on a half-open connection.
          res.socket?.setKeepAlive(true, 30_000);

          const scrubStream = createSseScrubber();
          harness.setEncoding("utf8");
          harness.on("data", (chunk: string) => {
            let rewritten: string;
            try {
              rewritten = scrubStream(chunk);
            } catch {
              // Over the buffer ceiling: half an event cannot be forwarded safely.
              release();
              harness.destroy();
              res.end();
              return;
            }
            if (!rewritten) return;
            // Backpressure, or a slow phone buffers unbounded in this process.
            if (!res.write(rewritten)) harness.pause();
          });
          res.on("drain", () => harness.resume());
          harness.on("end", () => {
            release();
            res.end();
          });
          harness.on("error", () => {
            release();
            res.destroy();
          });
          // Otherwise the harness accumulates readers nobody is listening to.
          res.on("close", () => {
            release();
            harness.destroy();
          });
          return;
        }

        const encoding = String(harness.headers["content-encoding"] ?? "")
          .trim()
          .toLowerCase();
        if (
          isMessageFileDownload(method, path)
          || !isJson(String(contentType ?? ""))
          || (encoding && encoding !== "identity")
        ) {
          // Byte-for-byte, unscrubbed. forwardHeaders never sends
          // accept-encoding, so an encoded body arriving here passes through
          // intact rather than scrubbed and broken.
          res.writeHead(harness.statusCode ?? 200, privateHeaders(harness.headers));
          // `pipe` does not carry a source failure to the destination; without
          // this a half-sent body leaves the phone waiting forever.
          harness.on("error", () => res.destroy());
          harness.pipe(res);
          return;
        }

        const chunks: Buffer[] = [];
        let size = 0;
        const hold = (chunk: Buffer) => {
          size += chunk.length;
          chunks.push(chunk);
          if (size <= (options.wholeJsonBodyBytes ?? WHOLE_JSON_BODY_BYTES)) return;
          harness.off("data", hold);
          harness.off("end", finish);
          // These two are rewritten or withdrawn whole, so neither can start before its end.
          if (browserRequest || viewers.rewritesJoin(path)) {
            harness.destroy();
            sendJson(res, 502, { error: "the response from OpenMausBot was too large" });
            return;
          }
          streamScrubbedJson(harness, res, chunks);
        };
        harness.on("data", hold);
        harness.on("error", () => res.destroy());
        const finish = (): void => {
          const refusal = browserRefusal();
          if (refusal) return sendJson(res, refusal.status, { error: refusal.error });
          const body = Buffer.concat(chunks).toString("utf8");

          // A body that does not parse was never JSON (or an empty 204):
          // forward it verbatim.
          let parsed: unknown;
          try {
            parsed = JSON.parse(body);
          } catch {
            forward(body, harness.headers, harness.statusCode ?? 200);
            return;
          }

          // A body that parses but will not scrub must not fall back to raw:
          // scrub keeps the resume cursors off the wire, and it recurses, so
          // deep nesting throws RangeError where JSON.parse does not.
          let text: string;
          try {
            parsed = viewers.rewriteJoinResponse(
              path,
              parsed,
              device?.id,
              target.searchParams.get("controlLeaseId"),
            );
            text = JSON.stringify(scrub(parsed));
          } catch {
            sendJson(res, 502, { error: "the response could not be prepared for this device" });
            return;
          }
          forward(text, harness.headers, harness.statusCode ?? 200);
        };
        harness.on("end", finish);

        /** The body was re-serialised, so the harness's framing headers are
         * dropped: Node's parser rejects transfer-encoding alongside
         * content-length. */
        function forward(text: string, upstreamHeaders: IncomingMessage["headers"], status: number): void {
          const headers = { ...upstreamHeaders };
          delete headers["content-length"];
          delete headers["content-encoding"];
          delete headers["transfer-encoding"];
          const reply = privateHeaders(headers);
          if (sendTunnelJson(res, status, reply, text)) return;
          res.writeHead(status, { ...reply, "content-length": Buffer.byteLength(text) });
          res.end(text);
        }
      },
    );

    // Tear down the upstream whenever the phone goes away; guarded on
    // `writableEnded` so a finished response keeps its keep-alive socket.
    res.on("close", () => {
      if (!res.writableEnded) upstream.destroy();
    });
    req.on("error", () => upstream.destroy());

    // `http.request` has no deadline of its own for the headers phase.
    let timedOut = false;
    const headersTimeoutMs = proxyHeadersTimeoutMs(req.url ?? "", options.headersTimeoutMs);
    const headersDeadline = setTimeout(() => {
      timedOut = true;
      upstream.destroy(new Error("the harness sent no response headers"));
    }, headersTimeoutMs);
    headersDeadline.unref?.();

    upstream.on("error", () => {
      clearTimeout(headersDeadline);
      // Headers already sent: writeHead would throw ERR_HTTP_HEADERS_SENT out
      // of an event handler and take the sidecar down, so drop the socket.
      if (res.headersSent || res.writableEnded) {
        res.destroy();
        return;
      }
      sendJson(
        res,
        timedOut ? 504 : 502,
        timedOut
          ? { error: "OpenMausBot did not respond" }
          : { error: "OpenMausBot is not running on this computer" },
      );
    });
    req.pipe(upstream);
  };

  handle.upgrade = (req: IncomingMessage, socket: Duplex, head: Buffer, listener: ProxyListener = "lan"): void => {
    if (req.headers.origin) {
      socket.destroy();
      return;
    }
    const token = bearerToken(req.headers.authorization);
    const device = options.authenticate(token);
    const e2e = e2eContextOf(req.socket);
    const webPeer = webSessionPeer(e2e, req);
    if (webPeer) return forwardWebSessionUpgrade(webSessionTarget(req), webPeer, req, socket, head);
    if (!e2e && listener === "lan" && device?.e2eAt) {
      socket.end("HTTP/1.1 426 Upgrade Required\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
      return;
    }
    if (e2e && e2eRefusal(e2e, req.method ?? "GET", (req.url ?? "/").split("?")[0], device?.id)) {
      socket.destroy();
      return;
    }
    viewers.handleUpgrade(req, socket, head, device);
  };
  handle.closeViewers = (): void => viewers.closeAll();
  /** The endpoint list again, as an event on every event stream the device holds: a phone hears a change of where it
   * may connect from inside its session, before the relay acts on it. No `id:`, so the replay cursor stays put. */
  handle.sendEndpoints = (deviceId: string): number => {
    const open = eventStreams.get(deviceId);
    if (!open) return 0;
    const event = `data: ${JSON.stringify({ kind: "companion.endpoints", ...endpointsFor(deviceId) })}\n\n`;
    for (const push of open) push(event);
    return open.size;
  };
  handle.disconnectDevice = (deviceId: string): void => {
    viewers.closeDevice(deviceId);
    // Revoking a capability closes the streams it already granted.
    closeCapabilityStreams(deviceId);
    releaseDesktopInput();
  };
  /** Revoking one fine-grained grant closes only its streams (picture streams
   * survive a control revoke) and releases held input for control. */
  handle.revokeCapability = (deviceId: string, capability: DeviceCapability): void => {
    if (capability === "cloudDesktop") viewers.closeDevice(deviceId);
    closeCapabilityStreams(deviceId, capability);
    if (capability === "desktopControl") releaseDesktopInput();
  };
  return handle;
}
