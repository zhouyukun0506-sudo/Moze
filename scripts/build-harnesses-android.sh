#!/usr/bin/env bash
#
# build-harnesses-android.sh — stage the JavaScript harnesses, the CA bundle and
# the built server/UI for the OpenMausBot Android APK.
#
# Produces (all under staged/assets/):
#
#   app/android-bootstrap.mjs      Android runtime prelude (fs.link, DNS, CAs)
#   app/dist/                      upstream Vite React UI  (copied verbatim)
#   app/dist-server/               upstream Node server   (copied, then Android-guarded)
#   cacert.pem                     Mozilla CA bundle
#   harnesses/android-mcp/server.mjs  built-in Android device MCP server
#   harnesses/dsh/entry.mjs        `dsh --profile acp` entry point
#   harnesses/dsh/node_modules/    @deepseek-ai/dsh + plugins, desktop natives
#                                  removed, pure-JS fallbacks for the native
#                                  addons bionic cannot run
#   harnesses/opencode/entry.mjs   `opencode acp` entry point
#   harnesses/opencode/bundle.mjs  upstream build:node Vite bundle (one file)
#   harnesses/opencode/assets/     portable bundle assets (wasm, audio)
#
# The script is idempotent: sources are only installed/built when missing (or
# when --force is given) and staging always rewrites the derived files.
# --verify-only rebuilds nothing; it only runs the checks and leaves a short
# record under staged/verify/ (outside the APK asset tree).
#
# Usage:
#   scripts/build-harnesses-android.sh                  # stage everything + verify
#   scripts/build-harnesses-android.sh --dsh            # dsh harness only
#   scripts/build-harnesses-android.sh --opencode       # OpenCode harness only
#   scripts/build-harnesses-android.sh --assets         # cacert + dist copies
#   scripts/build-harnesses-android.sh --verify-only    # smoke tests only
#   scripts/build-harnesses-android.sh --force          # reinstall/reclone sources
#   scripts/build-harnesses-android.sh --no-verify      # stage only
#   scripts/build-harnesses-android.sh --clean          # remove staged outputs
#
# Environment:
#   DSH_VERSION=0.2.2-rc.5   @deepseek-ai/dsh version to install
#   OPENCODE_REPO=...        git URL for anomalyco/opencode
#   OMB_SIZE_BUDGET_MB=400   warn when staged/assets exceeds this
#   OMB_SKIP_OPENCODE_APP=1  default 1: bundle an empty OpenCode web-UI archive
#                            (the APK never serves it); 0 builds the real UI
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

# The host toolchain: Homebrew Node 26 + pnpm/bun, never the v22 shim.
export PATH="/opt/homebrew/opt/node/bin:/opt/homebrew/bin:$PATH"

UPSTREAM_DIR="$ROOT_DIR/upstream"
SOURCES_DIR="$ROOT_DIR/sources"
DSH_SRC="$SOURCES_DIR/dsh"
OC_SRC="$SOURCES_DIR/opencode"
STAGED="$ROOT_DIR/staged/assets"
SHIMS="$SCRIPT_DIR/android-shims"

APP_OUT="$STAGED/app"
DSH_OUT="$STAGED/harnesses/dsh"
OC_OUT="$STAGED/harnesses/opencode"
ANDROID_MCP_OUT="$STAGED/harnesses/android-mcp"
CACERT_OUT="$STAGED/cacert.pem"
VERIFY_OUT="$ROOT_DIR/staged/verify"

DSH_VERSION="${DSH_VERSION:-0.2.2-rc.5}"
RUNTIME_PROFILE="${MOZE_RUNTIME_PROFILE:-community-byo}"
case "$RUNTIME_PROFILE" in daily|community-byo) ;; *) echo "Invalid runtime profile" >&2; exit 2 ;; esac

OPENCODE_REPO="${OPENCODE_REPO:-https://github.com/anomalyco/opencode.git}"
SIZE_BUDGET_MB="${OMB_SIZE_BUDGET_MB:-400}"

DO_DSH=0
DO_OPENCODE=0
DO_ASSETS=0
DO_VERIFY=1
FORCE=0
CLEAN=0
ANY_SELECTION=0

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --dsh) DO_DSH=1; ANY_SELECTION=1 ;;
    --opencode) DO_OPENCODE=1; ANY_SELECTION=1 ;;
    --assets) DO_ASSETS=1; ANY_SELECTION=1 ;;
    --verify-only) DO_VERIFY=1; ANY_SELECTION=1; FORCE=0 ;;
    --no-verify) DO_VERIFY=0 ;;
    --force) FORCE=1 ;;
    --clean) CLEAN=1 ;;
    -h|--help) usage ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

if [ "$ANY_SELECTION" = 0 ] && [ "$CLEAN" = 0 ]; then
  DO_ASSETS=1
  if [ "$RUNTIME_PROFILE" = "daily" ]; then DO_DSH=1; DO_OPENCODE=1; fi
fi

need() { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }
if [ "$RUNTIME_PROFILE" = "community-byo" ] && { [ "$DO_DSH" = 1 ] || [ "$DO_OPENCODE" = 1 ]; }; then
  die "Community APK only stages the core runtime and Android MCP, not optional CLI frameworks"
fi


du_mb() { du -sm "$1" 2>/dev/null | awk '{print $1}'; }

# ---------------------------------------------------------------- clean -----

if [ "$CLEAN" = 1 ]; then
  log "cleaning staged outputs"
  rm -rf "$DSH_OUT" "$OC_OUT" "$APP_OUT/dist" "$APP_OUT/dist-server"
  rm -rf "$ANDROID_MCP_OUT"
  # Keep app/android-bootstrap.mjs: it is a source file, not a build product.
  rm -f "$CACERT_OUT"
  info "kept $APP_OUT/android-bootstrap.mjs"
  exit 0
fi

# ------------------------------------------------------------------ dsh -----

strip_dsh_natives() {
  local nm="$DSH_OUT/node_modules"
  # Desktop / non-bionic prebuilds. None of these can be loaded by libnode.so
  # on Android, and they are the bulk of the tree.
  rm -rf \
    "$nm/@deepseek-ai/libreoffice-kit-darwin-arm64" \
    "$nm/@deepseek-ai/libreoffice-kit-darwin-x64" \
    "$nm/@deepseek-ai/libreoffice-kit-wasm" \
    "$nm/@deepseek-ai/node-addon-system-darwin-arm64" \
    "$nm/@deepseek-ai/node-addon-system-linux-arm64" \
    "$nm/@deepseek-ai/libreoffice-kit/frame-forwarding/prebuilds" \
    "$nm/@img" \
    "$nm/@koromix" \
    "$nm/@vscode/ripgrep-darwin-arm64" \
    "$nm/@vscode/ripgrep-linux-arm64" \
    "$nm/node-addon-require-builtin-darwin-arm64" \
    "$nm/node-pty/prebuilds" \
    "$nm/node-pty/third_party" \
    "$nm/sherpa-onnx-darwin-arm64" \
    "$nm/koffi/build"
  # Anything that slipped through: a .node/.dylib/.dll/.exe is unusable here.
  find "$nm" -type f \( -name '*.node' -o -name '*.dylib' -o -name '*.dll' -o -name '*.exe' \) -print -delete
  # Source maps (`.js.map`, `.cjs.map`, `.mjs.map`) and TypeScript
  # declarations are ~200 MB of dead weight.
  find "$nm" -type f \( -name '*.map' -o -name '*.d.ts' -o -name '*.d.mts' -o -name '*.d.cts' -o -name '*.tsbuildinfo' \) -delete
  # Browser-only bundles and macOS-only helpers: the ACP profile never mounts
  # them (dsh-base's cordis.patch.yml lists no client-ui / web / inspector rows).
  rm -rf "$nm/@deepseek-ai/dsh-web-frontend/dist" \
    "$nm"/@deepseek-ai/dsh-client-ui-* \
    "$nm/@deepseek-ai/dsh-experimental-client-ui-forge" \
    "$nm/@deepseek-ai/dsh-experimental-cua-macos" \
    "$nm/@deepseek-ai/dsh-experimental-inspector" \
    "$nm/@deepseek-ai/dsh-experimental-liveshare"
}

patch_dsh_bash_shell() {
  python3 - "$DSH_OUT/node_modules/@deepseek-ai/dsh-bash-local/lib/index.js" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    source = handle.read()

if "OMB_DSH_SHELL" in source:
    raise SystemExit(0)  # already patched

anchor = 'import { MAX_TIMER_DELAY_MS, clampTimeout, deadline, timeoutOf } from "@deepseek-ai/dsh-timeout";\n'
if anchor not in source:
    raise SystemExit(f"dsh-bash-local: anchor not found in {path}")

patch = anchor + '''import { existsSync } from "node:fs";
// OpenMausBot (Android): there is no `bash` binary on the device. Resolve the
// first usable POSIX shell instead of failing every command with ENOENT.
const SHELL_PATH = (() => {
\tconst configured = process.env.OMB_DSH_SHELL || process.env.DSH_SHELL;
\tif (configured) return configured;
\tif (process.platform === "linux") {
\t\tfor (const candidate of ["/system/bin/sh", "/bin/sh", "/usr/bin/sh", "/bin/bash", "/usr/bin/bash"]) {
\t\t\ttry { if (existsSync(candidate)) return candidate; } catch {}
\t\t}
\t}
\treturn "bash";
})();
'''
source = source.replace(anchor, patch, 1)

argv_old = '''\t\treturn this.executeArgv(spec, [
\t\t\t"bash",
\t\t\t"-c",
\t\t\tspec.command
\t\t]);'''
argv_new = '''\t\treturn this.executeArgv(spec, [
\t\t\tSHELL_PATH,
\t\t\t"-c",
\t\t\tspec.command
\t\t]);'''
if argv_old not in source:
    raise SystemExit(f"dsh-bash-local: argv anchor not found in {path}")
source = source.replace(argv_old, argv_new, 1)

source = source.replace(
    "export { ENV_OVERRIDES, LocalBashExecutor, LocalBashExecutor as default, assertServiceableBashConfig };",
    "export { ENV_OVERRIDES, LocalBashExecutor, LocalBashExecutor as default, SHELL_PATH, assertServiceableBashConfig };",
    1,
)

with open(path, "w", encoding="utf-8") as handle:
    handle.write(source)
PY
}

stage_dsh() {
  log "staging DeepSeek Harness (@deepseek-ai/dsh@$DSH_VERSION)"
  need node
  need npm
  need rsync
  need python3

  mkdir -p "$DSH_SRC"
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    [ "$DSH_VERSION" = 0.2.2-rc.5 ] || die "Unapproved Community DSH version"
    for name in package.json package-lock.json; do
      approved="$ROOT_DIR/tools/runtime-locks/dsh/$name"
      [ -f "$approved" ] || die "Missing standard npm registry Community lock: $name"
      if [ -e "$DSH_SRC/$name" ]; then
        cmp -s "$approved" "$DSH_SRC/$name" || die "Community DSH inputs do not match the approved registry lock"
      else
        cp "$approved" "$DSH_SRC/$name"
      fi
    done
    info "npm ci on the pinned Community DSH registry lock"
    ( cd "$DSH_SRC" && npm ci --registry https://registry.npmjs.org --no-audit --no-fund --ignore-scripts )
  else
  if [ ! -f "$DSH_SRC/package.json" ]; then
    cat > "$DSH_SRC/package.json" <<JSON
{
  "name": "openmausbot-dsh-stage",
  "private": true,
  "version": "1.0.0",
  "dependencies": {
    "@deepseek-ai/dsh": "$DSH_VERSION"
  }
}
JSON
  fi

  if [ "$FORCE" = 1 ] || [ ! -d "$DSH_SRC/node_modules/@deepseek-ai/dsh" ]; then
    info "npm install in $DSH_SRC"
    ( cd "$DSH_SRC" && npm install --no-audit --no-fund --ignore-scripts )
  fi

  # npm nests a copy of every shared dependency inside each plugin package;
  # hoisting them is worth ~550 MB.
  if [ ! -f "$DSH_SRC/.deduped" ]; then
    info "npm dedupe (hoisting duplicated plugin dependencies)"
    ( cd "$DSH_SRC" && npm dedupe --no-audit --no-fund --ignore-scripts >/dev/null 2>&1 || true )
    touch "$DSH_SRC/.deduped"
  fi
  fi

  mkdir -p "$DSH_OUT"
  info "copying node_modules"
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    # The app calls the pinned JS entry directly; npm installation symlinks are not runtime files.
    rsync -a --delete --exclude=.DS_Store --exclude='._*' --exclude=__MACOSX/ --exclude=.bin/ "$DSH_SRC/node_modules/" "$DSH_OUT/node_modules/"
  else
  rsync -a --delete "$DSH_SRC/node_modules/" "$DSH_OUT/node_modules/"
  fi

  info "removing desktop native binaries and dead weight"
  strip_dsh_natives

  info "installing pure-JS native fallbacks"
  cp "$SHIMS/dsh-require-builtin.cjs" "$DSH_OUT/node_modules/node-addon-require-builtin/lib/index.js"
  cp "$SHIMS/dsh-flock.mjs" "$DSH_OUT/node_modules/@deepseek-ai/node-addon-system/lib/flock.js"
  patch_dsh_bash_shell
  cp "$SHIMS/dsh-entry.mjs" "$DSH_OUT/entry.mjs"

  local sandbox_note="private/daily Android compatibility policy"
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then sandbox_note="Community workspace sandbox required; no unrestricted fallback"; fi
  cat > "$DSH_OUT/HARNESS.json" <<JSON
{
  "harness": "dsh",
  "package": "@deepseek-ai/dsh",
  "version": "$DSH_VERSION",
  "versionLine": "$DSH_VERSION",
  "runtimeProfile": "$RUNTIME_PROFILE",
  "entry": "entry.mjs",
  "args": ["--profile", "acp"],
  "patches": [
    "node-addon-require-builtin: pure-JS shim delegating to require() under --expose-internals",
    "@deepseek-ai/node-addon-system/flock: directory lock fallback (no flock(2) on Android)",
    "@deepseek-ai/dsh-bash-local: shell resolved to /system/bin/sh when bash is absent",
    "entry.mjs: $sandbox_note",
    "removed desktop prebuilds (darwin/win32/x64 .node), source maps, type declarations and browser-only bundles"
  ]
}
JSON

  info "dsh staged: $(du_mb "$DSH_OUT") MB"
}

# ------------------------------------------------------------- opencode -----

strip_opencode_natives() {
  local assets="$OC_OUT/assets"
  [ -d "$assets" ] || return 0
  find "$assets" -type f \( -name '*.node' -o -name '*.dylib' -o -name '*.dll' -o -name '*.exe' -o -name '*.so' \) -print -delete
  rm -rf "$assets/opencode-pty"
  find "$assets" -type d -name prebuilds -prune -exec rm -rf {} + 2>/dev/null || true
  find "$OC_OUT" -type f -name '*.map' -delete
}

# The bundle's prelude points OPENCODE_NODE_PTY_PATH at
# assets/<node-pty package for the build target>/lib/index.js. Read that path
# back out so the pipe fallback lands exactly where the module loader looks.
opencode_pty_asset() {
  python3 - "$OC_OUT/bundle.mjs" <<'PY'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    source = handle.read()
matches = re.findall(r'"(@lydell/node-pty-[^"]*?/lib/index\.js)"', source)
print(matches[0] if matches else "")
PY
}

install_opencode_pty_fallback() {
  local relative
  relative="$(opencode_pty_asset)"
  if [ -z "$relative" ]; then
    warn "could not find the node-pty asset path in bundle.mjs; skipping the pipe fallback"
    return 0
  fi
  local target="$OC_OUT/assets/$relative"
  mkdir -p "$(dirname "$target")"
  cp "$SHIMS/node-pty-fallback.cjs" "$target"
  local pkg_dir
  pkg_dir="$(dirname "$(dirname "$target")")"
  if [ ! -f "$pkg_dir/package.json" ]; then
    printf '{"name":"%s","version":"0.0.0-openmausbot-fallback","main":"lib/index.js"}\n' \
      "$(printf '%s' "$relative" | cut -d/ -f1)" > "$pkg_dir/package.json"
  fi
  info "node-pty pipe fallback: assets/$relative"
}

stage_opencode() {
  log "staging OpenCode node bundle (anomalyco/opencode)"
  need node
  need git
  need bun
  need python3

  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    local pin=c02e6ecc1a56bc5cf32736e6712d8f9021358b68
    [ "$OPENCODE_REPO" = https://github.com/anomalyco/opencode.git ] || die "Unapproved Community OpenCode source"
    [ "$FORCE" != 1 ] || die "Community OpenCode requires a fresh build root instead of deleting an existing checkout"
    if [ ! -d "$OC_SRC/.git" ]; then
      git init -q "$OC_SRC"
      git -C "$OC_SRC" fetch --depth 1 "$OPENCODE_REPO" "$pin"
      git -C "$OC_SRC" checkout --detach FETCH_HEAD
    fi
    [ "$(git -C "$OC_SRC" rev-parse HEAD)" = "$pin" ] &&
    [ "$(git -C "$OC_SRC" rev-parse 'HEAD^{tree}')" = b85b25f6a63f4079836f31b9e1ed001c4d4311d3 ] &&
    git -C "$OC_SRC" diff --quiet HEAD -- . ||
      die "Unexpected source drift in Community OpenCode"
    ( cd "$OC_SRC" && bun install --frozen-lockfile --ignore-scripts )
  else
  if [ "$FORCE" = 1 ] && [ -d "$OC_SRC" ]; then
    info "--force: recloning $OC_SRC"
    rm -rf "$OC_SRC"
  fi
  if [ ! -d "$OC_SRC/.git" ]; then
    info "git clone --depth 1 $OPENCODE_REPO"
    git clone --depth 1 "$OPENCODE_REPO" "$OC_SRC"
  fi

  if [ "$FORCE" = 1 ] || [ ! -d "$OC_SRC/node_modules/vite" ]; then
    info "bun install (workspace dependencies)"
    ( cd "$OC_SRC" && bun install --ignore-scripts )
  fi
  fi

  local outdir="$OC_SRC/packages/cli/dist-node"
  rm -rf "$outdir"

  local version
  version="$(node -p "require('$OC_SRC/packages/cli/package.json').version" 2>/dev/null || echo 0.0.0)"
  info "bundle version: $version"

  local archive_dir="" archive_path=""
  if [ "${OMB_SKIP_OPENCODE_APP:-1}" = "1" ]; then
    archive_dir="$(mktemp -d "${TMPDIR:-/tmp}/omb-oc-app.XXXXXX")"
    archive_path="$archive_dir/app-archive.bin"
    bun "$SHIMS/empty-app-archive.ts" "$archive_path"
    info "web UI archive: empty (OPENCODE_APP_ARCHIVE)"
  else
    info "web UI archive: full build of packages/app"
  fi

  info "bun run build:node --bundle-only (Vite SSR bundle)"
  local extra_env=()
  [ -n "$archive_path" ] && extra_env+=("OPENCODE_APP_ARCHIVE=$archive_path")
  (
    cd "$OC_SRC/packages/cli" &&
      env OPENCODE_VERSION="$version" OPENCODE_CHANNEL=latest \
        ${extra_env[@]+"${extra_env[@]}"} \
        bun run script/build-node.ts --bundle-only --skip-install
  )
  [ -n "$archive_dir" ] && rm -rf "$archive_dir"

  [ -f "$outdir/opencode.mjs" ] || die "opencode bundle missing: $outdir/opencode.mjs"

  mkdir -p "$OC_OUT"
  rm -rf "$OC_OUT/assets" "$OC_OUT/bundle.mjs" "$OC_OUT/entry.mjs" "$OC_OUT/opencode-bun-compat.mjs"
  cp "$outdir/opencode.mjs" "$OC_OUT/bundle.mjs"
  if [ -d "$outdir/assets" ]; then
    if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
      rsync -a --exclude=.DS_Store --exclude='._*' --exclude=__MACOSX/ "$outdir/assets/" "$OC_OUT/assets/"
    else
      cp -R "$outdir/assets" "$OC_OUT/assets"
    fi
  else
    mkdir -p "$OC_OUT/assets"
  fi

  info "removing native bundle assets"
  strip_opencode_natives

  info "rewriting Bun-only call sites"
  python3 "$SHIMS/rewrite-bun-calls.py" "$OC_OUT/bundle.mjs"

  install_opencode_pty_fallback
  cp "$SHIMS/opencode-bun-compat.mjs" "$OC_OUT/opencode-bun-compat.mjs"
  cp "$SHIMS/opencode-entry.mjs" "$OC_OUT/entry.mjs"

  local revision
  revision="$(cd "$OC_SRC" && git describe --tags --always 2>/dev/null || echo unknown)"
  cat > "$OC_OUT/HARNESS.json" <<JSON
{
  "harness": "opencode",
  "source": "$OPENCODE_REPO",
  "revision": "$revision",
  "version": "$version",
  "versionLine": "opencode2-node v$version",
  "entry": "entry.mjs",
  "args": ["acp"],
  "bundle": "bundle.mjs",
  "webUiArchive": "$([ "${OMB_SKIP_OPENCODE_APP:-1}" = "1" ] && echo empty || echo full)",
  "patches": [
    "Bun-only call sites (Bun.stdin.stream, Bun.file/write/which/sleep/resolveSync/Glob) rewritten to globalThis.__omb.* over Node core",
    "@lydell/node-pty replaced by a child_process pipe fallback (no PTY on Android)",
    "removed native bundle assets (node-pty .node, @parcel/watcher .node, fff dylib, ffi-rs .node, opentui dylib, opencode-pty)"
  ]
}
JSON

  info "opencode staged: $(du_mb "$OC_OUT") MB"
}

# --------------------------------------------------------------- assets -----

stage_assets() {
  log "staging app assets (CA bundle + upstream build output)"
  need rsync
  need curl

  mkdir -p "$APP_OUT"
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    bootstrap="$SCRIPT_DIR/android-runtime/android-bootstrap.mjs"
    [ -f "$bootstrap" ] || die "missing source-controlled Android bootstrap"
    if [ -e "$APP_OUT/android-bootstrap.mjs" ]; then
      cmp -s "$bootstrap" "$APP_OUT/android-bootstrap.mjs" || die "old bootstrap differs; use a fresh staging tree"
    else
      cp "$bootstrap" "$APP_OUT/android-bootstrap.mjs"
    fi
  fi
  [ -f "$APP_OUT/android-bootstrap.mjs" ] || die "missing $APP_OUT/android-bootstrap.mjs"

  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    python3 "$SCRIPT_DIR/stage-community-ca.py" --dest "$STAGED"
  elif [ "$FORCE" = 1 ] || [ ! -s "$CACERT_OUT" ]; then
    info "downloading Mozilla CA bundle"
    local tmp="$CACERT_OUT.tmp"
    curl -fsSL --retry 3 --max-time 120 https://curl.se/ca/cacert.pem -o "$tmp"
    grep -q 'BEGIN CERTIFICATE' "$tmp" || die "cacert.pem download looks empty"
    mv "$tmp" "$CACERT_OUT"
  fi
  info "cacert.pem: $(grep -c 'BEGIN CERTIFICATE' "$CACERT_OUT") certificates, $(du -k "$CACERT_OUT" | awk '{print $1}') KB"

  [ -d "$UPSTREAM_DIR/dist" ] || die "missing $UPSTREAM_DIR/dist (build upstream first)"
  [ -d "$UPSTREAM_DIR/dist-server" ] || die "missing $UPSTREAM_DIR/dist-server (build upstream first)"
  local asset_filter=()
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    asset_filter=(--exclude=.DS_Store --exclude=._\* --exclude=__MACOSX/)
  fi
  info "copying upstream dist -> $APP_OUT/dist"
  rsync -a --delete ${asset_filter[@]+"${asset_filter[@]}"} "$UPSTREAM_DIR/dist/" "$APP_OUT/dist/"
  info "copying upstream dist-server -> $APP_OUT/dist-server"
  rsync -a --delete ${asset_filter[@]+"${asset_filter[@]}"} "$UPSTREAM_DIR/dist-server/" "$APP_OUT/dist-server/"

  # upstream/dist-server has no cloud/ directory: the Cloud account port is
  # tracked in android/cloud/ plus the verbatim upstream/electron modules. This
  # restores it after every rsync --delete and hash-verifies every file.
  info "staging the Android Cloud account port"
  python3 "$ROOT_DIR/android/scripts/stage-android-cloud.py" --dest "$APP_OUT/dist-server"

  info "guarding the server for Android (browser engine, Codex version)"
  python3 "$SCRIPT_DIR/patch-android-server.py" "$APP_OUT/dist-server"

  info "staging the Android device MCP server"
  mkdir -p "$ANDROID_MCP_OUT"
  rm -f "$ANDROID_MCP_OUT/server.mjs"
  cp "$SCRIPT_DIR/android-mcp/server.mjs" "$ANDROID_MCP_OUT/server.mjs"
  chmod 644 "$ANDROID_MCP_OUT/server.mjs"

  # Source maps in either tree are large and never served on a device.
  find "$APP_OUT/dist" "$APP_OUT/dist-server" -type f -name '*.map' -delete

  info "app assets: dist=$(du_mb "$APP_OUT/dist") MB dist-server=$(du_mb "$APP_OUT/dist-server") MB"
}

# --------------------------------------------------------------- verify -----

FAILURES=0
fail() { printf '\033[1;31mFAIL\033[0m %s\n' "$*" >&2; FAILURES=$((FAILURES + 1)); }
pass() { printf '\033[1;32mok\033[0m   %s\n' "$*"; }

verify_layout() {
  log "verifying staged layout"
  local required=(
    "$APP_OUT/android-bootstrap.mjs"
    "$APP_OUT/dist/index.html"
    "$APP_OUT/dist-server/index.js"
    "$APP_OUT/dist-server/cloud/cloud-routes.mjs"
    "$APP_OUT/dist-server/cloud-manifest.json"
    "$CACERT_OUT"
    "$ANDROID_MCP_OUT/server.mjs"
  )
  if [ "$RUNTIME_PROFILE" = "daily" ]; then
    required+=("$DSH_OUT/entry.mjs" "$DSH_OUT/node_modules/@deepseek-ai/dsh/lib/bin.js" "$OC_OUT/entry.mjs" "$OC_OUT/bundle.mjs")
  fi
  for path in "${required[@]}"; do
    [ -e "$path" ] && pass "present: ${path#$ROOT_DIR/}" || fail "missing: ${path#$ROOT_DIR/}"
  done

  log "checking Android server guards"
  if python3 "$SCRIPT_DIR/patch-android-server.py" "$APP_OUT/dist-server" --check >/dev/null 2>&1; then
    pass "staged server: Android browser/Codex guards present"
  else
    fail "staged server: Android guards missing (run with --assets)"
  fi
  if python3 "$ROOT_DIR/android/scripts/stage-android-cloud.py" --check --dest "$APP_OUT/dist-server" >/dev/null 2>&1; then
    pass "staged server: Android Cloud port present and hash-verified"
  else
    fail "staged server: Android Cloud port missing or not matching android/cloud/manifest.json (run with --assets)"
  fi
  if node "$ANDROID_MCP_OUT/server.mjs" --self-test 2>/dev/null | grep -q '"android_device_info"'; then
    pass "android-mcp: tools list is valid"
  else
    fail "android-mcp: self-test failed"
  fi

  log "checking for unusable binaries"
  local offenders
  offenders="$(find "$STAGED" -type f \( -name '*.node' -o -name '*.dylib' -o -name '*.dll' -o -name '*.exe' \) 2>/dev/null || true)"
  if [ -n "$offenders" ]; then
    printf '%s\n' "$offenders" | sed 's/^/       /' >&2
    fail "native desktop binaries still staged ($(printf '%s\n' "$offenders" | wc -l | tr -d ' ') files)"
  else
    pass "no .node/.dylib/.dll/.exe binaries staged"
  fi

  local maps
  maps="$(find "$STAGED" -type f \( -name '*.map' -o -name '*.tsbuildinfo' \) 2>/dev/null | head -5)"
  [ -z "$maps" ] && pass "no source maps staged" || { printf '%s\n' "$maps" >&2; fail "source maps staged"; }

  log "size budget (${SIZE_BUDGET_MB} MB)"
  local total
  total="$(du_mb "$STAGED")"
  for section in app harnesses/dsh harnesses/opencode; do
    printf '    %-20s %s MB\n' "$section" "$(du_mb "$STAGED/$section")"
  done
  printf '    %-20s %s MB\n' "total" "$total"
  [ "$total" -le "$SIZE_BUDGET_MB" ] && pass "staged/assets within budget" \
    || fail "staged/assets is ${total} MB (> ${SIZE_BUDGET_MB} MB)"
}

verify_bootstrap() {
  log "verifying android-bootstrap.mjs"
  local out
  out="$(mktemp "${TMPDIR:-/tmp}/omb-bootstrap-verify.XXXXXX")"
  if OMB_ANDROID_DNS_SERVERS=" 1.1.1.1 , 8.8.8.8 " OMB_SIMULATE_NO_LINK=1 \
      node "$SHIMS/verify-bootstrap.mjs" "$APP_OUT/android-bootstrap.mjs" >"$out" 2>&1; then
    sed -n 's/^bootstrap: ok   /    ok   /p' "$out"
    pass "link fallback, exclusive copy, DNS env parsing, idempotent import"
  else
    sed 's/^/       /' "$out" >&2
    fail "android-bootstrap.mjs behaviour"
  fi
  rm -f "$out"

  # Inherited through NODE_OPTIONS by every child process: a clean environment
  # must import it without changing DNS or failing on the host.
  if node -e '
    import(process.argv[1]).then((state) => {
      const ok = state.bootstrap.links === true && state.bootstrap.dns.source === "system";
      process.exit(ok ? 0 : 1);
    }).catch(() => process.exit(1));
  ' "file://$APP_OUT/android-bootstrap.mjs"; then
    pass "imports cleanly with no OMB_* environment (host, system DNS kept)"
  else
    fail "android-bootstrap.mjs clean-environment import"
  fi
}

verify_dsh() {
  log "verifying dsh harness"
  local home
  home="$(mktemp -d "${TMPDIR:-/tmp}/omb-dsh-verify.XXXXXX")"
  local env=(HOME="$home" DSH_HOME="$home/.dsh" OMB_SIMULATE_NO_LINK=1)

  # Static proof that the Android patches are in place (a staged tree that was
  # copied from a fresh install would silently lose them).
  grep -q "OMB_DSH_SHELL" "$DSH_OUT/node_modules/@deepseek-ai/dsh-bash-local/lib/index.js" \
    && pass "dsh-bash-local: /system/bin/sh fallback present" \
    || fail "dsh-bash-local: shell fallback missing"
  grep -q "openmausbot-android-fallback" "$DSH_OUT/node_modules/node-addon-require-builtin/lib/index.js" \
    && pass "node-addon-require-builtin: pure-JS fallback present" \
    || fail "node-addon-require-builtin: pure-JS fallback missing"
  grep -q ".omb-flock" "$DSH_OUT/node_modules/@deepseek-ai/node-addon-system/lib/flock.js" \
    && pass "node-addon-system/flock: directory-lock fallback present" \
    || fail "node-addon-system/flock: fallback missing"
  printf 'Object.defineProperty(process, "platform", { value: "linux", configurable: true });\n' > "$home/fake-android.cjs"
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    # No vendor handler should run with unrestricted permission in the public profile.
    # The separate fixture checks the no-runner case before any upstream import.
    if DSH_PERMISSION_MODE=danger-full-access HOME="$home" DSH_HOME="$home/.dsh" \
        node "$DSH_OUT/entry.mjs" --help >"$home/community-refusal.log" 2>&1; then
      fail "Community sandbox guard did not refuse unrestricted permission"
    elif grep -q "Community DSH refuses unrestricted filesystem access" "$home/community-refusal.log"; then
      pass "Community: unrestricted permission is refused"
    else
      fail "Community sandbox guard did not emit its refusal"
    fi
  else
  grep -q "danger-full-access" "$DSH_OUT/entry.mjs" \
    && pass "entry: Android sandbox fallback present" \
    || fail "entry: Android sandbox fallback missing"

  # Simulate a device (`process.platform === "linux"` + ANDROID_DATA) and check
  # that the missing Landlock launcher downgrades the sandbox mode loudly.
  if OMB_ANDROID=1 HOME="$home" DSH_HOME="$home/.dsh" \
      node --require "$home/fake-android.cjs" "$DSH_OUT/entry.mjs" --help 2>&1 \
      | grep -q "sandbox mode defaults to danger-full-access"; then
    pass "Android: missing sandbox runner warns and falls back to danger-full-access"
  else
    fail "Android sandbox fallback did not trigger"
  fi

  fi

  if node --require "$home/fake-android.cjs" -e '
    import(process.argv[1]).then((module) => {
      const shell = module.SHELL_PATH;
      process.stderr.write(`shell=${shell}\n`);
      process.exit(typeof shell === "string" && shell.startsWith("/") ? 0 : 1);
    }).catch(() => process.exit(1));
  ' "$DSH_OUT/node_modules/@deepseek-ai/dsh-bash-local/lib/index.js" 2>"$home/shell.txt"; then
    pass "dsh-bash-local: linux resolves $(sed -n 's/^shell=//p' "$home/shell.txt")"
  else
    fail "dsh-bash-local: shell resolution"
  fi

  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    need bash
    bash "$SCRIPT_DIR/tests/community-dsh-boundary.sh"
    if ! command -v bwrap >/dev/null 2>&1 && ! command -v landlock-run >/dev/null 2>&1; then
      fail "A compatible Community Android workspace sandbox remains unverified; not running unconfined ACP"
      return
    fi
  fi

  if ( cd "$home" && env "${env[@]}" node "$DSH_OUT/entry.mjs" --help >/dev/null 2>"$home/help.err" ); then
    pass "node entry.mjs --help"
  else
    sed 's/^/       /' "$home/help.err" >&2
    fail "dsh --help"
  fi

  # OMB_SIMULATE_NO_LINK=1 forces every hardlink to fail with EACCES the way
  # SELinux does on device, so session persistence must use the copy fallback.
  local out="$home/acp.out" err="$home/acp.err"
  if ( cd "$home" && env "${env[@]}" node "$SCRIPTS_ACP_PROBE" --session --cwd "$home" --timeout-ms 180000 -- node "$DSH_OUT/entry.mjs" --profile acp ) >"$out" 2>"$err"; then
    local init session
    init="$(head -1 "$out")"
    session="$(sed -n 2p "$out")"
    pass "dsh ACP initialize: $(printf '%s' "$init" | cut -c1-200)"
    pass "dsh ACP session/new: $(printf '%s' "$session" | cut -c1-120)"
    printf '%s\n%s\n' "$init" "$session" > "$VERIFY_OUT/dsh-acp.jsonl"
  else
    tail -20 "$err" | sed 's/^/       /' >&2
    fail "dsh ACP initialize/session"
  fi
  rm -rf "$home"
}

verify_opencode() {
  log "verifying opencode harness"
  local home
  home="$(mktemp -d "${TMPDIR:-/tmp}/omb-oc-verify.XXXXXX")"
  local env=(HOME="$home" XDG_DATA_HOME="$home/.local/share" XDG_CONFIG_HOME="$home/.config" XDG_CACHE_HOME="$home/.cache")

  grep -q "globalThis.__omb.stdinStream()" "$OC_OUT/bundle.mjs" \
    && pass "bundle: ACP stdin uses the Node stream shim" \
    || fail "bundle: Bun.stdin call site not rewritten"

  local pty_path
  pty_path="$OC_OUT/assets/$(opencode_pty_asset)"
  if [ -f "$pty_path" ] && grep -q "pipe fallback" "$pty_path"; then
    pass "node-pty: child_process pipe fallback installed"
    if node -e '
      const pty = require(process.argv[1]);
      const proc = pty.spawn("/bin/sh", ["-c", "echo OUT-LINE; echo ERR-LINE 1>&2; exit 3"], { cols: 100, rows: 40 });
      let out = "";
      proc.onData((chunk) => { out += chunk; });
      proc.onExit((exit) => {
        const ok = proc.pid > 0 && exit.exitCode === 3 && out.includes("OUT-LINE") && out.includes("ERR-LINE");
        process.exit(ok ? 0 : 1);
      });
    ' "$pty_path"; then
      pass "node-pty fallback executes a shell and streams stdout/stderr"
    else
      fail "node-pty fallback did not stream output"
    fi
  else
    fail "node-pty fallback missing at ${pty_path#$ROOT_DIR/}"
  fi

  local version
  if version="$(cd "$home" && env "${env[@]}" node "$OC_OUT/entry.mjs" --version 2>"$home/version.err")"; then
    pass "node entry.mjs --version: $(printf '%s' "$version" | head -1)"
  else
    sed 's/^/       /' "$home/version.err" >&2
    fail "opencode --version"
  fi

  local out="$home/acp.out" err="$home/acp.err"
  if ( cd "$home" && env "${env[@]}" node "$SCRIPTS_ACP_PROBE" --timeout-ms 240000 -- node "$OC_OUT/entry.mjs" acp ) >"$out" 2>"$err"; then
    local init
    init="$(head -1 "$out")"
    pass "opencode ACP initialize: $(printf '%s' "$init" | cut -c1-200)"
    printf '%s\n' "$init" > "$VERIFY_OUT/opencode-acp.jsonl"
  else
    tail -30 "$err" | sed 's/^/       /' >&2
    fail "opencode ACP initialize"
  fi
  rm -rf "$home"
}

verify_server() {
  log "verifying staged server (http://127.0.0.1:18799/api/health)"
  local work port=18799
  work="$(mktemp -d "${TMPDIR:-/tmp}/omb-server-verify.XXXXXX")"
  mkdir -p "$work/home" "$work/data" "$work/tmp"

  if command -v lsof >/dev/null 2>&1 && lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    fail "port $port is already in use; a previous run left a server behind"
    rm -rf "$work"
    return 0
  fi

  local log="$work/server.log"
  (
    cd "$work" || exit 1
    # `exec` makes $! the node process itself, so cleanup signals reach it.
    exec env OMB_HOST=127.0.0.1 OMB_PORT="$port" OMB_LOOPBACK_TRUST=owner \
      OMB_STATIC_DIR="$APP_OUT/dist" OMB_DATA_DIR="$work/data" \
      HOME="$work/home" TMPDIR="$work/tmp" \
      node --import "file://$APP_OUT/android-bootstrap.mjs" "$APP_OUT/dist-server/index.js"
  ) >"$log" 2>&1 &
  local pid=$!

  local code="" attempt
  for attempt in $(seq 1 120); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    code="$(curl -s -o "$work/health.json" -m 2 -w '%{http_code}' "http://127.0.0.1:$port/api/health" || true)"
    [ "$code" = "200" ] && break
    sleep 0.5
  done

  if [ "$code" = "200" ] && grep -q "\"pid\":$pid" "$work/health.json"; then
    pass "GET /api/health -> 200 $(head -c 240 "$work/health.json")"
    head -c 600 "$work/health.json" > "$VERIFY_OUT/server-health.json"
  elif [ "$code" = "200" ]; then
    pass "GET /api/health -> 200 (answered by another process on port $port)"
    head -c 600 "$work/health.json" > "$VERIFY_OUT/server-health.json"
  else
    tail -30 "$log" | sed 's/^/       /' >&2
    fail "GET /api/health -> ${code:-no response}"
  fi

  kill "$pid" 2>/dev/null || true
  for _ in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true

  if command -v lsof >/dev/null 2>&1 && lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    fail "server still listening on $port after shutdown"
  else
    pass "server stopped cleanly (port $port released)"
  fi
  rm -rf "$work"
}

verify_all() {
  need node
  need curl
  need python3
  mkdir -p "$VERIFY_OUT"
  SCRIPTS_ACP_PROBE="$SHIMS/acp-probe.mjs"
  verify_layout
  verify_bootstrap
  if [ "$RUNTIME_PROFILE" = "daily" ]; then
    [ -f "$DSH_OUT/entry.mjs" ] && verify_dsh
    [ -f "$OC_OUT/entry.mjs" ] && verify_opencode
  fi
  [ -f "$APP_OUT/dist-server/index.js" ] && verify_server
  echo
  if [ "$FAILURES" -gt 0 ]; then
    log "$FAILURES verification step(s) failed"
    exit 1
  fi
  log "all verifications passed"
}

# ----------------------------------------------------------------- main -----

[ "$DO_DSH" = 1 ] && stage_dsh
[ "$DO_OPENCODE" = 1 ] && stage_opencode
[ "$DO_ASSETS" = 1 ] && stage_assets
[ "$DO_VERIFY" = 1 ] && verify_all

exit 0
