/**
 * OpenMausBot — DeepSeek Harness (dsh) Android entry point.
 *
 * `libdsh_cli.so` execs `libnode.so` with this file, and the harness is also
 * runnable directly:
 *
 *   node staged/assets/harnesses/dsh/entry.mjs --help
 *   node staged/assets/harnesses/dsh/entry.mjs --profile acp
 *
 * Two Android-specific adjustments happen here, before dsh boots:
 *
 *   1. The Android runtime prelude (`../../app/android-bootstrap.mjs`) is
 *      imported when present. Kotlin normally injects it through NODE_OPTIONS,
 *      but a direct `node entry.mjs` launch (adb shell smoke test, crash
 *      triage) then still gets the `fs.link` → copy fallback and the DNS
 *      configuration.
 *
 *   2. `dsh` reaches Node's internal module loader. Upstream does that through
 *      the prebuilt Node-API addon `node-addon-require-builtin`, which has no
 *      bionic/arm64 build; the bundled pure-JS fallback in
 *      `node_modules/node-addon-require-builtin` delegates to `require()`,
 *      which needs the `--expose-internals` flag. A running process cannot
 *      gain that flag, so this entry point re-execs the same Node runtime with
 *      it once (`process.execve` where available, `spawn` otherwise).
 *
 * `--version` is answered from HARNESS.json (see `answerVersionRequest`).
 * Otherwise, while running as the ACP transport, stdout belongs to JSON-RPC:
 * nothing else in this file writes to stdout.
 */

import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const SELF = fileURLToPath(import.meta.url);
const HERE = dirname(SELF);
const entryPath = SELF;
const harnessDir = HERE;
const EXPOSE_INTERNALS = "--expose-internals";
const REEXEC_MARKER = "OMB_DSH_REEXEC";
const SIGNALS = ["SIGINT", "SIGTERM", "SIGHUP", "SIGUSR1"];

async function loadBootstrap() {
  const candidate = join(HERE, "..", "..", "app", "android-bootstrap.mjs");
  try {
    if (!existsSync(candidate)) return;
    await import(pathToFileURL(candidate).href);
  } catch {
    // The prelude is optional: a harness that cannot load it must still boot.
  }
}

/** Whether a kernel-level confinement runner (bwrap or Landlock) is usable here. */
function hasSandboxRunner() {
  const searchPath = String(process.env.PATH ?? "");
  for (const dir of searchPath.split(process.platform === "win32" ? ";" : ":")) {
    if (!dir) continue;
    try {
      if (existsSync(join(dir, "bwrap"))) return true;
    } catch {}
  }
  try {
    const manifest = createRequire(import.meta.url).resolve(
      `@deepseek-ai/node-addon-system-${process.platform}-${process.arch}/package.json`,
    );
    return existsSync(join(dirname(manifest), "bin", "landlock-run"));
  } catch {
    return false;
  }
}

/**
 * dsh's default file-effect boundary is `workspace-write`, enforced by bwrap or
 * the Landlock launcher. Android ships neither (and the glibc `landlock-run`
 * prebuild cannot load under bionic), so every `bash` call would fail closed
 * with SANDBOX_UNAVAILABLE. On a device the app already runs in Android's own
 * per-app sandbox (unique UID, SELinux domain, no access outside filesDir), so
 * the harness falls back to `danger-full-access` — loudly, once, and only when
 * the caller has not chosen a mode itself.
 */
function publicDshProfile() {
  if (process.env.MOZE_RUNTIME_PROFILE === "community-byo") return true;
  try {
    return JSON.parse(readFileSync(join(harnessDir, "HARNESS.json"), "utf8")).runtimeProfile === "community-byo";
  } catch {
    return false;
  }
}

function configureSandboxFallback() {
  if (publicDshProfile()) {
    // Presence alone is not a sandbox guarantee. Preserve workspace-write (or
    // read-only) so upstream can still reject unusable confinement.
    const requested = process.env.DSH_PERMISSION_MODE || "workspace-write";
    const unsafeArg = process.argv.slice(2).some((arg) => /danger-full-access/i.test(arg));
    if (!["workspace-write", "read-only"].includes(requested) || unsafeArg) {
      throw new Error("Community DSH refuses unrestricted filesystem access.");
    }
    if (!hasSandboxRunner()) {
      throw new Error("Community DSH needs a compatible workspace sandbox. No unrestricted fallback was started.");
    }
    process.env.DSH_PERMISSION_MODE = requested;
    process.env.OMB_DSH_REQUIRE_SANDBOX = "1";
    return;
  }
  if (process.env.OMB_DSH_SANDBOX_NOTIFIED === "1") return;
  if (process.env.DSH_PERMISSION_MODE) return;
  if (process.env.OMB_DSH_REQUIRE_SANDBOX === "1") return;
  const android = process.platform === "linux" && Boolean(process.env.ANDROID_DATA || process.env.OMB_ANDROID);
  if (!android) return;
  if (hasSandboxRunner()) return;
  process.env.DSH_PERMISSION_MODE = "danger-full-access";
  process.env.OMB_DSH_SANDBOX_NOTIFIED = "1";
  process.stderr.write(
    "dsh: no bwrap/Landlock launcher on this device; sandbox mode defaults to danger-full-access " +
      "(Android's per-app sandbox still applies). Set DSH_PERMISSION_MODE to override.\n",
  );
}

function hasExposeInternals() {
  const inExecArgv = process.execArgv.some(
    (arg) => arg === EXPOSE_INTERNALS || arg.startsWith(`${EXPOSE_INTERNALS}=`),
  );
  if (inExecArgv) return true;
  return String(process.env.NODE_OPTIONS ?? "").split(/\s+/).includes(EXPOSE_INTERNALS);
}

/** Node flags worth preserving across the re-exec; `-e`/`-p` would replace our entry. */
function forwardableExecArgv() {
  return process.execArgv.filter(
    (arg) => !/^(-e|--eval|-p|--print|--input-type)(=|$)/.test(arg) && !arg.startsWith("--import"),
  );
}

function reexec() {
  const nodeArgs = [EXPOSE_INTERNALS, ...forwardableExecArgv(), SELF, ...process.argv.slice(2)];
  const env = { ...process.env, [REEXEC_MARKER]: "1" };

  if (typeof process.execve === "function") {
    try {
      process.execve(process.execPath, [process.execPath, ...nodeArgs], env);
      return; // only reachable if execve returns without replacing the image
    } catch {
      // Fall through to the portable spawn path (non-Linux hosts).
    }
  }

  const child = spawn(process.execPath, nodeArgs, { stdio: "inherit", env });
  for (const signal of SIGNALS) {
    process.on(signal, () => {
      try {
        child.kill(signal);
      } catch {}
    });
  }
  child.on("error", (error) => {
    process.stderr.write(`dsh: cannot re-exec node: ${error.message}\n`);
    process.exit(127);
  });
  child.on("exit", (code, signal) => {
    if (signal && signal !== "SIGKILL" && signal !== "SIGUSR1") {
      try {
        process.kill(process.pid, signal);
        return;
      } catch {}
    }
    process.exit(signal ? 1 : (code ?? 0));
  });
}

/**
 * Answer `--version` from HARNESS.json instead of evaluating the harness bundle.
 *
 * The server decides whether this harness is installed by running
 * `<cli> --version` with an 8 s budget. Loading the agent runtime to print one
 * line costs 1-2 s on a phone and far more on slow storage or a cold first run,
 * which turned a working harness into "version check timed out" in Settings.
 * HARNESS.json is written by the same build as the bundle and records the exact
 * line the CLI prints, so this is the CLI's own answer, just without the boot.
 */
async function answerVersionRequest() {
  const args = process.argv.slice(2);
  if (args.length !== 1 || args[0] !== "--version") return false;
  let line;
  try {
    line = JSON.parse(readFileSync(new URL("./HARNESS.json", import.meta.url), "utf8")).versionLine;
  } catch {
    return false;
  }
  if (typeof line !== "string" || line.length === 0) return false;
  await new Promise((resolve) => process.stdout.write(`${line}\n`, resolve));
  return true;
}

async function main() {
  if (await answerVersionRequest()) return;

  await loadBootstrap();

  configureSandboxFallback();

  if (!hasExposeInternals() && process.env[REEXEC_MARKER] !== "1") {
    return reexec();
  }

  const { runCli } = await import("./node_modules/@deepseek-ai/dsh/lib/bin.js");
  await runCli();
}

// dsh owns its own SIGINT/SIGTERM shutdown policy, so we only surface real
// startup errors here instead of installing another handler.
main().catch((error) => {
  process.stderr.write(`dsh: ${error && error.stack ? error.stack : String(error)}\n`);
  process.exit(1);
});

export { entryPath, harnessDir, main as runDshEntry };
