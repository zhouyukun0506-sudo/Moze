/**
 * OpenMausBot — OpenCode (anomalyco/opencode) Android entry point.
 *
 * `libopencode_cli.so` execs `libnode.so` with this file:
 *
 *   node stage/assets/harnesses/opencode/entry.mjs --version
 *   node stage/assets/harnesses/opencode/entry.mjs acp
 *
 * The JavaScript half is the upstream `build:node` Vite bundle
 * (`bundle.mjs`, produced by `packages/cli/script/build-node.ts
 * --bundle-only`), which is platform independent; the native assets the SEA
 * build normally ships (node-pty, @parcel/watcher, fff binaries, ffi-rs) are
 * removed because none of them runs on bionic/arm64. OpenCode treats those as
 * optional capabilities: terminals, native file watching and the fast file
 * finder degrade, while ACP, the built-in `bash`/`read`/`write`/`edit`/`grep`
 * tools and every cloud provider keep working.
 *
 * `bundle.mjs` must stay next to `assets/` and `opencode-bun-compat.mjs`: its
 * prelude resolves `OPENCODE_NODE_ASSETS_DIR` from `import.meta.url`, and the
 * staging step rewrites the handful of Bun-only call sites (notably
 * `Bun.stdin.stream()` in the ACP transport) to `globalThis.__omb.*`.
 *
 * Three runtime flags are part of upstream's launch contract (see
 * `packages/cli/src/node/target.ts`), and OpenCode forwards them to the
 * services it spawns (`src/util/process.ts`). A flag this Node build does not
 * know would abort startup, so only supported ones are added, and the process
 * re-execs itself once to gain them.
 */

import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { installBunCompat } from "./opencode-bun-compat.mjs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const SELF = fileURLToPath(import.meta.url);
const HERE = dirname(SELF);
const entryPath = SELF;
const harnessDir = HERE;

const WANTED_FLAGS = ["--experimental-ffi", "--use-system-ca", "--disable-warning=ExperimentalWarning"];
const REEXEC_MARKER = "OMB_OPENCODE_REEXEC";
const SIGNALS = ["SIGINT", "SIGTERM", "SIGHUP", "SIGUSR1"];

/**
 * `opencode acp` starts the standalone server with `selfCommand()`, which only
 * treats an `execPath` named `node`/`nodejs`/`bun` as an interpreter and adds
 * the CLI entry point to the argv; any other name is re-executed as if the
 * runtime *were* the CLI. PackageManager only extracts executables as
 * `lib*.so`, so ours is `libnode.so`: the child ran `libnode.so serve …`, Node
 * read `serve` as a script path, exited, and `acp` failed with "Standalone
 * server exited before reporting readiness".
 *
 * Pointing `execPath` at the `filesDir/bin/node` symlink (which AppEnv creates
 * and PATH already uses) restores the interpreter branch without touching the
 * minified bundle. Assignment is safe: Node defines `execPath` as a writable,
 * configurable property, and every spawn in this file follows symlinks.
 */
function aliasExecPathAsNode() {
  const base = process.execPath.toLowerCase().split("/").pop() ?? "";
  if (base === "node" || base === "nodejs") return;
  const alias = join(HERE, "..", "..", "bin", "node");
  try {
    if (!existsSync(alias)) return;
    process.execPath = alias;
  } catch {
    // A frozen process object leaves execPath as it is; only `acp` depends on it.
  }
}

async function loadBootstrap() {
  const candidate = join(HERE, "..", "..", "app", "android-bootstrap.mjs");
  try {
    if (!existsSync(candidate)) return;
    await import(pathToFileURL(candidate).href);
  } catch {
    // Optional: never block the harness on the prelude.
  }
}

/** Flags this Node understands (`allowedNodeEnvironmentFlags` mirrors the compiled-in option list). */
function supportedFlags() {
  const allowed = process.allowedNodeEnvironmentFlags;
  const out = [];
  for (const flag of WANTED_FLAGS) {
    const base = flag.split("=")[0];
    let supported = false;
    try {
      supported = allowed.has(flag) || allowed.has(base);
    } catch {
      supported = false;
    }
    if (supported) out.push(flag);
  }
  return out;
}

function reexec(flags) {
  const missing = flags.filter((flag) => {
    const base = flag.split("=")[0];
    return !process.execArgv.some((arg) => arg === flag || arg === base || arg.startsWith(`${base}=`));
  });
  const carried = process.execArgv.filter(
    (arg) => !/^(-e|--eval|-p|--print|--input-type)(=|$)/.test(arg) && !arg.startsWith("--import"),
  );
  const nodeArgs = [...missing, ...carried, SELF, ...process.argv.slice(2)];
  const env = { ...process.env, [REEXEC_MARKER]: "1" };

  if (typeof process.execve === "function") {
    try {
      process.execve(process.execPath, [process.execPath, ...nodeArgs], env);
      return;
    } catch {
      // Fall back to spawn.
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
    process.stderr.write(`opencode: cannot re-exec node: ${error.message}\n`);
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

  aliasExecPathAsNode();

  const flags = supportedFlags();
  const needsReexec = flags.some((flag) => {
    const base = flag.split("=")[0];
    return !process.execArgv.some((arg) => arg === flag || arg.startsWith(`${base}=`) || arg === base);
  });
  if (needsReexec && process.env[REEXEC_MARKER] !== "1") return reexec(flags);

  // Upstream's standalone installs disable the self-updater; a packaged harness
  // must never replace its own files either.
  process.env.OPENCODE_DISABLE_AUTOUPDATE ||= "1";

  // Bun APIs that survived the Node build (ACP stdin, `Bun.file` in the
  // permission/content paths, codemode helpers).
  installBunCompat();

  await import("./bundle.mjs");
}

main().catch((error) => {
  process.stderr.write(`opencode: ${error && error.stack ? error.stack : String(error)}\n`);
  process.exit(1);
});

export { entryPath, harnessDir };
