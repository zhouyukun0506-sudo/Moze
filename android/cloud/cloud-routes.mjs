/**
 * MausBot Cloud account routes for the Android app's bundled Node server.
 *
 * The desktop app keeps the Cloud account in Electron main (`electron/cloud-account.mjs`) and
 * exposes it to the renderer through `electron/preload.cjs` as `window.ogb.cloudAccount`
 * (`state()`, `onState(cb)`, `signIn`/`begin`, `signOut()`, `files`). The Android port has no
 * Electron main, so this module runs the same account client inside the local server and
 * serves the equivalent calls over loopback HTTP for `ogb-shim.js` to wire up:
 *
 *   GET  /api/cloud/account/state          → the `cloudAccount` state snapshot (as state())
 *   POST /api/cloud/account/signin         → begins the device-code sign-in (as begin())
 *   POST /api/cloud/account/signin/verify  → reads the state while the sign-in polls (poll/verify)
 *   POST /api/cloud/account/signout        → signs out (as signOut())
 *   GET  /api/cloud/account/events         → newline-delimited JSON state stream (as onState(cb))
 *
 * Every successful response is the state object the desktop's `cloudAccount.state()` returns,
 * so the shim can feed it straight to the UI. Sign-in adds `verificationUri` while connecting;
 * the state itself already carries `enrollment.userCode` and `enrollment.expiresAt`.
 *
 * Auth: the routes are only reachable through the server's loopback listener, and are called
 * from `index.js` only after the server's own request auth gate (they require the same owner
 * trust as the other local routes: `auth.kind === "loopback"` and not `auth.trust === "service"`,
 * i.e. `OMB_LOOPBACK_TRUST=owner`, which the Android app always sets). Nothing here talks to a
 * renderer directly; the shim is expected to call these over `fetch` to the local server.
 *
 * Loaded lazily by the "omb-cloud-routes" hook in `index.js`, installed by
 * `scripts/patch-android-cloud.py`.
 */
import os from "node:os";
import path from "node:path";
import { createAndroidCloudEncryption } from "./android-storage.mjs";
import { cloudTarget, createCloudAccountClient, createCloudAccountStore } from "./cloud-account.mjs";

export const CLOUD_ROUTE_PREFIX = "/api/cloud/account";
export const CLOUD_STATE_PATH = `${CLOUD_ROUTE_PREFIX}/state`;
export const CLOUD_SIGNIN_PATH = `${CLOUD_ROUTE_PREFIX}/signin`;
export const CLOUD_SIGNIN_VERIFY_PATH = `${CLOUD_ROUTE_PREFIX}/signin/verify`;
export const CLOUD_SIGNOUT_PATH = `${CLOUD_ROUTE_PREFIX}/signout`;
export const CLOUD_EVENTS_PATH = `${CLOUD_ROUTE_PREFIX}/events`;

/** One event every 2 s, as the desktop publishes state changes; a single stream lasts at most 30 min. */
const EVENT_INTERVAL_MS = 2_000;
const EVENTS_MAX_MS = 30 * 60_000;
/** A phone has one person: cap concurrent streams in case a page reloads without closing the old one. */
const EVENTS_MAX_STREAMS = 4;
const BODY_LIMIT = 64 * 1024;
/** How long a route waits for the saved sign-in to be read at startup before answering with "restoring". */
const READY_WAIT_MS = 2_000;

const ROUTES = new Map([
  [CLOUD_STATE_PATH, "GET"],
  [CLOUD_SIGNIN_PATH, "POST"],
  [CLOUD_SIGNIN_VERIFY_PATH, "POST"],
  [CLOUD_SIGNOUT_PATH, "POST"],
  [CLOUD_EVENTS_PATH, "GET"],
]);

let client = null;
let startPromise = null;
let lastBrowser = null;
let eventStreams = 0;

/** The data directory the Android app passes as OMB_DATA_DIR; the server's own default elsewhere. */
function dataDirPath() {
  const configured = process.env.OMB_DATA_DIR?.trim();
  return configured || path.join(os.homedir(), ".openmausbot");
}

/** A device name the Admin can show in the account's device list. */
function deviceName() {
  const configured = process.env.OMB_ANDROID_DEVICE_NAME?.trim();
  if (configured) return configured.slice(0, 100);
  const host = String(os.hostname() ?? "").trim();
  return host && host !== "localhost" ? host.slice(0, 100) : "Android phone";
}

/** The app's own version when the native shell exports it (OMB_APP_VERSION), otherwise neutral. */
function appVersion() {
  const value = process.env.OMB_APP_VERSION?.trim();
  return value && /^[0-9A-Za-z][0-9A-Za-z.+-]{0,39}$/.test(value) ? value : "0.0.0";
}

/**
 * One account client for the server's lifetime, exactly as Electron main keeps one for the app:
 * the sign-in is restored from the encrypted record on first use, and state changes are then
 * published by the client itself (the events stream reads them).
 */
function ensureClient() {
  if (client) return client;
  const target = cloudTarget(process.env);
  const root = dataDirPath();
  const encryption = createAndroidCloudEncryption({
    keyFile: path.join(root, target.staging ? "cloud-account-staging.key" : "cloud-account.key"),
  });
  const store = createCloudAccountStore({ file: path.join(root, target.file), encryption });
  const account = createCloudAccountClient({
    store,
    platform: "linux",
    deviceName: deviceName(),
    appVersion: appVersion(),
    origin: target.origin,
    // The phone cannot open a browser from the server process: keep the sign-in page's address
    // so the `signin` route can hand it to the shim (which opens it with the native shell).
    openBrowser: async (url) => {
      lastBrowser = { url: String(url), at: Date.now() };
    },
    warn: (message) => console.warn(`[cloud] ${message}`),
  });
  client = account;
  startPromise = account.start().catch((error) => {
    console.warn(`[cloud] saved sign-in could not be restored: ${error?.message ?? error}`);
  });
  return account;
}

/** Wait for the initial restore, but never more than READY_WAIT_MS: an unreachable Admin must not stall a route. */
function readyForRoute() {
  if (!startPromise) return Promise.resolve();
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, READY_WAIT_MS);
    timer.unref?.();
    const done = () => {
      clearTimeout(timer);
      resolve();
    };
    startPromise.then(done, done);
  });
}

function replyJson(res, json) {
  if (typeof json === "function") return json;
  return (response, status, body) => {
    const data = JSON.stringify(body);
    response.writeHead(status, { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" });
    response.end(data);
  };
}

/** Owner-only loopback routes: the server's auth gate already refused remote/browser callers. */
function ownerAllowed(auth) {
  if (auth && typeof auth === "object") return auth.kind === "loopback" && auth.trust !== "service";
  // Called outside index.js's gate (tests, a future caller): require the Android owner trust explicitly.
  return process.env.OMB_LOOPBACK_TRUST === "owner" || process.env.OMB_ANDROID_APP === "1" || process.env.OMB_ANDROID === "1";
}

function methodOf(value, req) {
  return String(value ?? req?.method ?? "GET").toUpperCase();
}

function pathOf(url, req) {
  try {
    if (url && typeof url === "object" && typeof url.pathname === "string") return url.pathname;
    return new URL(String(url ?? req?.url ?? "/"), "http://127.0.0.1").pathname;
  } catch {
    return "";
  }
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    // Another middleware may already have drained the body; never wait for an "end" that will not come.
    if (req.readableEnded) return resolve({});
    let size = 0;
    let done = false;
    const chunks = [];
    const fail = (status, message) => {
      if (done) return;
      done = true;
      reject(Object.assign(new Error(message), { status }));
    };
    req.on("data", (chunk) => {
      if (done) return;
      const bytes = typeof chunk === "string" ? Buffer.byteLength(chunk) : chunk.length;
      size += bytes;
      if (size > BODY_LIMIT) {
        fail(413, "The MausBot Cloud request body is too large.");
        req.resume?.();
        return;
      }
      chunks.push(typeof chunk === "string" ? Buffer.from(chunk) : chunk);
    });
    req.on("end", () => {
      if (done) return;
      done = true;
      const raw = Buffer.concat(chunks).toString("utf8").trim();
      if (!raw) return resolve({});
      let value;
      try {
        value = JSON.parse(raw);
      } catch {
        return reject(Object.assign(new Error("The MausBot Cloud request body must be JSON."), { status: 400 }));
      }
      if (!value || typeof value !== "object" || Array.isArray(value)) {
        return reject(Object.assign(new Error("The MausBot Cloud request body must be a JSON object."), { status: 400 }));
      }
      resolve(value);
    });
    req.on("error", () => fail(400, "The MausBot Cloud request body could not be read."));
  });
}

/** Newline-delimited state: one JSON state per line, every 2 s, until the client goes away. */
function streamState(req, res, account, send) {
  if (eventStreams >= EVENTS_MAX_STREAMS) {
    send(res, 429, { error: "Too many MausBot Cloud state streams are open.", code: "cloud_events_busy" });
    return;
  }
  eventStreams++;
  let closed = false;
  let interval = null;
  let deadline = null;
  const cleanup = () => {
    if (closed) return;
    closed = true;
    eventStreams = Math.max(0, eventStreams - 1);
    if (interval) clearInterval(interval);
    if (deadline) clearTimeout(deadline);
    interval = null;
    deadline = null;
    try {
      if (!res.writableEnded) res.end();
    } catch {}
  };
  const write = () => {
    if (closed || res.writableEnded) return cleanup();
    try {
      res.write(`${JSON.stringify(account.state())}\n`);
    } catch {
      cleanup();
    }
  };
  res.writeHead(200, {
    "content-type": "application/x-ndjson; charset=utf-8",
    "cache-control": "no-store, no-transform",
    "x-accel-buffering": "no",
  });
  res.on("close", cleanup);
  res.on("error", cleanup);
  req.on("aborted", cleanup);
  write();
  interval = setInterval(write, EVENT_INTERVAL_MS);
  interval.unref?.();
  deadline = setTimeout(cleanup, EVENTS_MAX_MS);
  deadline.unref?.();
}

async function route({ req, res, url, method, json, auth }) {
  const pathname = pathOf(url, req);
  const verb = methodOf(method, req);
  const expected = ROUTES.get(pathname);
  if (!expected) return false;
  const send = replyJson(res, json);
  if (!ownerAllowed(auth)) {
    send(res, 403, { error: "MausBot Cloud account routes are owner-only local routes.", code: "cloud_forbidden" });
    return true;
  }
  res.setHeader?.("cache-control", "no-store");
  if (verb !== expected) {
    res.setHeader?.("allow", expected);
    send(res, 405, { error: `Use ${expected} for ${pathname}.`, code: "cloud_method_not_allowed" });
    return true;
  }
  try {
    if (pathname === CLOUD_STATE_PATH) {
      const account = ensureClient();
      await readyForRoute();
      send(res, 200, account.state());
      return true;
    }
    if (pathname === CLOUD_SIGNIN_PATH) {
      const account = ensureClient();
      await readyForRoute();
      await readJsonBody(req);
      lastBrowser = null;
      const state = await account.begin();
      const answer = state?.status === "connecting" && lastBrowser ? { ...state, verificationUri: lastBrowser.url } : state;
      send(res, 200, answer);
      return true;
    }
    if (pathname === CLOUD_SIGNIN_VERIFY_PATH) {
      // The client exchanges the device code on its own timer (as the desktop app does); reading
      // the state here is the verify/poll step the shim repeats until it is connected or ended.
      const account = ensureClient();
      await readyForRoute();
      await readJsonBody(req);
      send(res, 200, account.state());
      return true;
    }
    if (pathname === CLOUD_SIGNOUT_PATH) {
      const account = ensureClient();
      await readyForRoute();
      await readJsonBody(req);
      send(res, 200, await account.signOut());
      return true;
    }
    if (pathname === CLOUD_EVENTS_PATH) {
      const account = ensureClient();
      streamState(req, res, account, send);
      return true;
    }
    return false;
  } catch (error) {
    if (Number.isSafeInteger(error?.status) && error.status >= 400 && error.status < 500) {
      send(res, error.status, { error: error.message, code: "cloud_bad_request" });
      return true;
    }
    console.warn(`[cloud] account route failed: ${error?.message ?? error}`);
    send(res, 500, { error: "The MausBot Cloud account request failed.", code: "cloud_failed" });
    return true;
  }
}

/**
 * Handles one MausBot Cloud account request. Returns true when the request was handled (the
 * response is finished or streaming), false when the path is not one of ours (the server then
 * continues with its own routing). Passed the server's `json` helper so hooks (member body
 * filtering, tunnel JSON) keep working when the route is mounted inside index.js.
 */
export async function handleCloudRoute(context = {}) {
  try {
    return await route(context);
  } catch (error) {
    console.warn(`[cloud] account routes failed: ${error?.message ?? error}`);
    try {
      const send = replyJson(context.res, context.json);
      send(context.res, 500, { error: "The MausBot Cloud account routes failed.", code: "cloud_failed" });
    } catch {}
    return true;
  }
}
