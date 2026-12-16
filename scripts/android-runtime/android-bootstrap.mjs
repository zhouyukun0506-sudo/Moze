/**
 * android-bootstrap.mjs — OpenMausBot Android runtime prelude.
 *
 * Loaded in every Node.js process that runs on the device:
 *
 *   NODE_OPTIONS="--import file:///…/assets/app/android-bootstrap.mjs"
 *
 * It is also safe to `import()` directly (the export at the bottom makes that
 * possible) and it is deliberately side-effect-only otherwise: no console
 * output, no timers, no signal handlers and no unhandled rejections, so that
 * inheriting it through NODE_OPTIONS cannot disturb child processes
 * (`dsh`, `opencode`, MCP servers, worklets …).
 *
 * Everything here exists because Android is not a desktop Unix:
 *
 *   1. SELinux denies `link(2)` inside the app data directory (fuse/sdcardfs
 *      and the app sandbox both answer EACCES/EPERM).  Node core and many
 *      dependencies use hardlinks as an "atomic write" primitive
 *      (`fs.linkSync(tmp, final)`), so we transparently fall back to an
 *      exclusive copy.  The copy is not atomic, but it is correct for the
 *      lease/attachment/database paths that use hardlinks as a no-clobber
 *      guard.
 *   2. Android has no `/etc/resolv.conf`, and Node's c-ares therefore reports
 *      ECONNREFUSED for every lookup.  Kotlin passes the live DNS servers
 *      from ConnectivityManager via OMB_ANDROID_DNS_SERVERS.
 *   3. Android has no `/etc/ssl/certs`; the CA bundle ships in the APK and
 *      Kotlin normally exports SSL_CERT_FILE/NODE_EXTRA_CA_CERTS.  If those
 *      are missing we point them at the bundled file ourselves (only when the
 *      file actually exists, so a desktop run is never altered).
 *   4. `/proc` is usually mounted, but not every file is readable, and a
 *      desktop `HOME`/`TMPDIR` may not exist.  Any helper that reads those
 *      must fail soft rather than abort startup.
 */

import fs from "node:fs";
import fsp from "node:fs/promises";
import dns from "node:dns";
import module from "node:module";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const MARK = Symbol.for("openmausbot.androidBootstrap");
const LINK_FALLBACK_CODES = new Set(["EACCES", "EPERM", "EXDEV", "ENOSYS"]);

/** `1` forces every hardlink to fail once, so the copy fallback can be tested on a desktop. */
const SIMULATE_NO_LINK = /^(?:1|true|yes|on)$/i.test(String(process.env.OMB_SIMULATE_NO_LINK ?? ""));

function hasCode(error) {
  return Boolean(error) && LINK_FALLBACK_CODES.has(String(error.code ?? ""));
}

function simulatedLinkError(src, dst) {
  const error = new Error(`simulated EACCES: link '${src}' -> '${dst}'`);
  error.code = "EACCES";
  error.errno = -13;
  error.syscall = "link";
  error.path = src;
  error.dest = dst;
  return error;
}

/** A true hardlink when the kernel allows it; an exclusive copy when it does not. */
// Capture the originals before patching: `node:fs/promises` and `fs.promises`
// are the same object, so calling `fs.promises.link` from inside the patch
// would otherwise recurse into itself.
const originalLinkSync = fs.linkSync;
const originalLink = fs.link;
const originalLinkAsync = fs.promises.link;

function linkOrCopySync(src, dst) {
  try {
    if (SIMULATE_NO_LINK) throw simulatedLinkError(src, dst);
    return originalLinkSync(src, dst);
  } catch (error) {
    if (!hasCode(error)) throw error;
    return fs.copyFileSync(src, dst, fs.constants.COPYFILE_EXCL);
  }
}

/** `fs.link(src, dst, cb)` — same callback contract as core (one `error` argument). */
function linkOrCopy(src, dst, callback) {
  if (typeof callback !== "function") {
    // Match core: no callback is a programming error, not a silent no-op.
    throw new TypeError('The "callback" argument must be of type function.');
  }
  const copy = () => fs.copyFile(src, dst, fs.constants.COPYFILE_EXCL, (copyError) => callback(copyError ?? null));
  if (SIMULATE_NO_LINK) {
    process.nextTick(copy);
    return;
  }
  originalLink(src, dst, (error) => {
    if (!error) return callback(null);
    if (!hasCode(error)) return callback(error);
    copy();
  });
}

/** `fs.promises.link(src, dst)`. */
async function linkOrCopyAsync(src, dst) {
  try {
    if (SIMULATE_NO_LINK) throw simulatedLinkError(src, dst);
    return await originalLinkAsync.call(fsp, src, dst);
  } catch (error) {
    if (!hasCode(error)) throw error;
    return fsp.copyFile(src, dst, fs.constants.COPYFILE_EXCL);
  }
}

function patchHardlinks() {
  fs.linkSync = linkOrCopySync;
  fs.link = linkOrCopy;
  fs.promises.link = linkOrCopyAsync;
  // `node:fs/promises` is the very same object as `fs.promises`, but patch it
  // explicitly so a future Node split cannot leave a stale reference behind.
  try {
    fsp.link = linkOrCopyAsync;
  } catch {}
  // Refresh the ESM named exports (`import { linkSync } from "node:fs"`) so
  // already-loaded modules see the patched functions.  This is what makes the
  // patch effective for dependencies loaded before/after us.
  try {
    module.syncBuiltinESMExports();
  } catch {}
}

/** `host[:port]` / `[v6][:port]` entries from Kotlin's ConnectivityManager list. */
function parseDnsServers(raw) {
  if (typeof raw !== "string") return [];
  const out = [];
  for (const piece of raw.split(",")) {
    const entry = piece.trim();
    if (!entry) continue;
    // `dns.setServers` wants a bare address, optionally with `:port`; strip a
    // zone-less interface suffix and reject anything that is obviously junk.
    let value = entry;
    if (value.startsWith("[")) {
      const close = value.indexOf("]");
      if (close < 0) continue;
      value = value.slice(1, close) + value.slice(close + 1);
    }
    if (!/^[0-9a-fA-F:.]+(?::\d{1,5})?$/.test(value)) continue;
    out.push(value);
  }
  // Deduplicate while preserving Kotlin's preference order.
  return [...new Set(out)];
}

const FALLBACK_DNS = ["8.8.8.8", "1.1.1.1"];

function hasResolvConf() {
  try {
    return fs.existsSync("/etc/resolv.conf");
  } catch {
    return false;
  }
}

function configureDns(env = process.env) {
  const configured = parseDnsServers(env.OMB_ANDROID_DNS_SERVERS);
  const servers = configured.length > 0 ? configured : hasResolvConf() ? null : FALLBACK_DNS;
  if (!servers) return { source: "system", servers: null };
  try {
    dns.setServers(servers);
  } catch {
    // Never let a bad list take the process down: fall back to the public
    // resolvers only when we have not already tried them.
    if (servers !== FALLBACK_DNS) {
      try {
        dns.setServers(FALLBACK_DNS);
      } catch {}
    }
  }
  return { source: configured.length > 0 ? "env" : "fallback", servers };
}

/** Best-effort CA bundle discovery; Kotlin sets these first, this is only a safety net. */
function configureCertificates(env = process.env) {
  if (env.SSL_CERT_FILE && env.NODE_EXTRA_CA_CERTS) return;
  const candidates = [
    env.OMB_CACERT_FILE,
    path.join(path.dirname(fileURLToPath(import.meta.url)), "cacert.pem"),
    env.OMB_APP_DIR ? path.join(env.OMB_APP_DIR, "cacert.pem") : undefined,
  ].filter((value) => typeof value === "string" && value.length > 0);
  for (const candidate of candidates) {
    try {
      if (!fs.statSync(candidate).isFile()) continue;
    } catch {
      continue;
    }
    // Both variables are read by Node/OpenSSL during process start-up, so for
    // THIS process they only matter if Kotlin already exported them (it does).
    // A direct `node entry.mjs` launch still benefits from the CA bundle being
    // found, and every child process (dsh, opencode, MCP servers) inherits the
    // paths and loads the bundle normally.
    env.SSL_CERT_FILE ||= candidate;
    env.NODE_EXTRA_CA_CERTS ||= candidate;
    return;
  }
}

/**
 * `/proc` and a desktop environment are optional.  Anything that reads them
 * (upstream's data-dir lease, host checks, tmp usage samplers) must degrade to
 * a safe default instead of aborting the server before it can listen.
 */
function ensureRuntimeDirs(env = process.env) {
  if (!env.HOME) {
    try {
      env.HOME = os.homedir();
    } catch {}
  }
  // Kotlin always exports TMPDIR inside the app's cache. These fallbacks only
  // matter for a direct `node` launch (adb shell triage), where `/tmp` and
  // `/data/local/tmp` are both unwritable from the app sandbox.
  const candidates = [
    env.TMPDIR,
    env.TMP,
    env.TEMP,
    env.HOME ? path.join(env.HOME, "tmp") : undefined,
    os.tmpdir ? safeTmpdir() : undefined,
    "/data/local/tmp",
  ].filter((value) => typeof value === "string" && value.length > 0);
  for (const candidate of candidates) {
    try {
      fs.mkdirSync(candidate, { recursive: true, mode: 0o700 });
      env.TMPDIR = candidate;
      break;
    } catch {
      // Try the next candidate.
    }
  }
  for (const key of ["OMB_DATA_DIR"]) {
    const value = env[key];
    if (!value) continue;
    try {
      fs.mkdirSync(value, { recursive: true, mode: 0o700 });
    } catch {}
  }
}

function safeTmpdir() {
  try {
    return os.tmpdir();
  } catch {
    return undefined;
  }
}

/** True when a `/proc` file can be read; callers use this instead of assuming it exists. */
export function procFileReadable(candidate) {
  try {
    fs.accessSync(candidate, fs.constants.R_OK);
    return true;
  } catch {
    return false;
  }
}

export function install(options = {}) {
  if (globalThis[MARK]) return globalThis[MARK];
  const patchLinks = options.patchLinks !== false;
  const env = options.env ?? process.env;
  const state = {
    links: false,
    dns: null,
    certificates: false,
    runtime: false,
    platform: process.platform,
    isAndroid: process.platform === "linux" && (Boolean(env.ANDROID_DATA) || Boolean(env.OMB_ANDROID)),
  };
  if (patchLinks) {
    try {
      patchHardlinks();
      state.links = true;
    } catch (error) {
      // A partial patch is still better than refusing to boot.
      state.links = false;
      state.linkError = String(error?.message ?? error);
    }
  }
  try {
    state.dns = configureDns(env);
  } catch (error) {
    state.dns = { source: "error", servers: null, error: String(error?.message ?? error) };
  }
  try {
    configureCertificates(env);
    state.certificates = true;
  } catch {}
  try {
    ensureRuntimeDirs(env);
    state.runtime = true;
  } catch {}
  Object.freeze(state);
  globalThis[MARK] = state;
  return state;
}

export const bootstrap = install();

export default bootstrap;
