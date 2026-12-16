#!/usr/bin/env bash
#
# build-codex-android.sh — cross-compile openai/codex `codex-cli` (the `codex`
# binary: TUI, `exec`, `app-server`, …) for Android arm64 (API 26) on a macOS
# arm64 host, and stage it as a 16 KB-page-aligned PIE ELF
# (`jniLibs/arm64-v8a/libcodex.so`).
#
# The script is idempotent. Patches in patches/codex-<version>/ are applied once and
# skipped when already present. `upstream/` is never touched.
#
# Usage:
#   scripts/build-codex-android.sh              # clone/apply/build/stage/verify
#   scripts/build-codex-android.sh --verify-only  # verify the staged artifacts only
#   scripts/build-codex-android.sh --check-staged-release # verify release and hash without the NDK
#   scripts/build-codex-android.sh --clean      # remove build + staged outputs
#   scripts/build-codex-android.sh --distclean  # --clean plus sources/codex
#   scripts/build-codex-android.sh --host-smoke # also build/run the host CLI smoke
#
# Environment overrides:
#   CODEX_COMMIT=58a34cd...        pinned openai/codex release commit
#   OMB_CODEX_RELEASE_VERSION=0.177.3   workspace version at that commit
#   ANDROID_NDK=/path/to/ndk       default: ~/Library/Android/sdk/ndk/28.2.13676358
#   ANDROID_API=26                 target API level for the clang wrappers
#   JOBS=2                         parallel cargo jobs (default: CPU count, capped
#                                  at 2 below 24 GiB RAM because thin LTO is heavy)
#   LINK_LIBCXX=static|shared      default: static; "shared" stages the NDK
#                                  libc++_shared.so when the binary needs it
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

CODEX_REPO_URL="${CODEX_REPO_URL:-https://github.com/openai/codex.git}"
CODEX_COMMIT="${CODEX_COMMIT:-58a34cdec07973026e933ce8ee6d436df11d22b9}"
CODEX_RELEASE_VERSION="${OMB_CODEX_RELEASE_VERSION:-0.177.3}"
ANDROID_NDK="${ANDROID_NDK:-$HOME/Library/Android/sdk/ndk/28.2.13676358}"
ANDROID_API="${ANDROID_API:-26}"

ABI="arm64-v8a"
TARGET="aarch64-linux-android"
CLANG_TRIPLE="${TARGET}${ANDROID_API}"
if [ -z "${JOBS:-}" ]; then
  JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  # Thin LTO links several final crates; on 16 GiB hosts cap cargo's fan-out.
  MEM_BYTES="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
  if [ "$MEM_BYTES" -gt 0 ] && [ "$MEM_BYTES" -lt 25769803776 ]; then
    JOBS=2
  fi
fi
LINK_LIBCXX="${LINK_LIBCXX:-static}"

[[ "$CODEX_RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid Codex release" >&2; exit 1; }
SRC_DIR="$ROOT_DIR/sources/codex-$CODEX_RELEASE_VERSION"
WORKSPACE_DIR="$SRC_DIR/codex-rs"
PATCH_DIR="$ROOT_DIR/patches/codex-$CODEX_RELEASE_VERSION"
RUNTIME_PROFILE="${MOZE_RUNTIME_PROFILE:-community-byo}"
case "$RUNTIME_PROFILE" in
  daily) ;;
  community-byo)
    [ "$CODEX_RELEASE_VERSION" = 0.177.3 ] &&
    [ "$CODEX_REPO_URL" = https://github.com/openai/codex.git ] &&
    [ "$CODEX_COMMIT" = 58a34cdec07973026e933ce8ee6d436df11d22b9 ] ||
      { echo 'Unapproved Community Codex source' >&2; exit 2; }
    PATCH_DIR="$PATCH_DIR-community-byo"
    ;;
  *) echo 'Invalid Android runtime profile' >&2; exit 2 ;;
esac
TARGET_DIR="$WORKSPACE_DIR/target-android"
HOST_TARGET_DIR="$WORKSPACE_DIR/target-host"
STAGE_DIR="$ROOT_DIR/staged/jniLibs/$ABI"
STAGED_BIN="$STAGE_DIR/libcodex.so"
BUILD_RECORD="$STAGE_DIR/libcodex.build"
STAGED_CXX="$STAGE_DIR/libc++_shared.so"
CXX_MARKER="$STAGE_DIR/.libcxx-shared-from-codex"
READOBJ_LOG="$STAGE_DIR/libcodex.readobj.txt"

DO_BUILD=1
DO_VERIFY=1
CHECK_RELEASE_ONLY=0
DO_HOST_SMOKE=0
CLEAN=0
DISTCLEAN=0

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,35p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --verify-only) DO_BUILD=0; DO_VERIFY=1 ;;
    --check-staged-release) CHECK_RELEASE_ONLY=1 ;;
    --no-verify)   DO_VERIFY=0 ;;
    --host-smoke)  DO_HOST_SMOKE=1 ;;
    --clean)       CLEAN=1 ;;
    --distclean)   CLEAN=1; DISTCLEAN=1 ;;
    -h|--help)     usage ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
  shift
done

clean_outputs() {
  log "Cleaning build outputs"
  rm -rf "$TARGET_DIR" "$HOST_TARGET_DIR"
  rm -f "$STAGED_BIN" "$BUILD_RECORD" "$READOBJ_LOG"
  # Only remove libc++_shared.so when this script staged it; Node may own it.
  if [ -f "$CXX_MARKER" ]; then
    rm -f "$STAGED_CXX" "$CXX_MARKER"
  fi
}

if [ "$CLEAN" = 1 ]; then
  clean_outputs
  if [ "$DISTCLEAN" = 1 ]; then
    log "Removing $SRC_DIR"
    rm -rf "$SRC_DIR"
  fi
  log "Clean complete"
  exit 0
fi

host_toolchain_dir() {
  local prebuilt
  prebuilt="$(ls "$ANDROID_NDK/toolchains/llvm/prebuilt" 2>/dev/null | head -1)"
  [ -n "$prebuilt" ] || return 1
  printf '%s' "$ANDROID_NDK/toolchains/llvm/prebuilt/$prebuilt"
}

setup_toolchain() {
  [ -d "$ANDROID_NDK" ] || die "Android NDK not found: $ANDROID_NDK"
  TOOLCHAIN_DIR="$(host_toolchain_dir)" || die "no LLVM prebuilt in $ANDROID_NDK"
  CLANG="$TOOLCHAIN_DIR/bin/${CLANG_TRIPLE}-clang"
  CLANGXX="$TOOLCHAIN_DIR/bin/${CLANG_TRIPLE}-clang++"
  LLVM_AR="$TOOLCHAIN_DIR/bin/llvm-ar"
  LLVM_STRIP="$TOOLCHAIN_DIR/bin/llvm-strip"
  LLVM_READOBJ="$TOOLCHAIN_DIR/bin/llvm-readobj"
  LLVM_READELF="$TOOLCHAIN_DIR/bin/llvm-readelf"
  for tool in "$CLANG" "$CLANGXX" "$LLVM_AR" "$LLVM_STRIP" "$LLVM_READOBJ"; do
    [ -x "$tool" ] || die "missing NDK tool: $tool"
  done

  # cc-rs / cmake / pkg-config all read the target-scoped names.
  export CC_${TARGET//-/_}="$CLANG"
  export CXX_${TARGET//-/_}="$CLANGXX"
  export AR_${TARGET//-/_}="$LLVM_AR"
  export AS_${TARGET//-/_}="$CLANG"
  export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CLANG"
  export CMAKE_TOOLCHAIN_FILE="$ANDROID_NDK/build/cmake/android.toolchain.cmake"
  export CMAKE_ANDROID_NDK="$ANDROID_NDK"
  export ANDROID_NDK_HOME="$ANDROID_NDK"
  export ANDROID_ABI="$ABI"
  export ANDROID_PLATFORM="android-$ANDROID_API"
  # Android 15+ requires 16 KB ELF segment alignment.
  export RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"
  export CARGO_TARGET_DIR="$TARGET_DIR"
  export CARGO_BUILD_JOBS="$JOBS"
}

clone_sources() {
  if [ ! -d "$SRC_DIR/.git" ]; then
    log "Fetching Codex $CODEX_RELEASE_VERSION ($CODEX_COMMIT)"
    git init -q "$SRC_DIR"
  fi
  if ! git -C "$SRC_DIR" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$SRC_DIR" fetch --depth 1 "$CODEX_REPO_URL" "$CODEX_COMMIT"
    git -C "$SRC_DIR" checkout --detach FETCH_HEAD
  fi

  local actual
  actual="$(git -C "$SRC_DIR" rev-parse HEAD)"
  [ "$actual" = "$CODEX_COMMIT" ] \
    || die "versioned Codex source is at $actual, expected $CODEX_COMMIT. Use a checkout of the pinned release."
}

verify_source_version() {
  local version
  version="$(awk '
    /^\[workspace\.package\]/ { reading = 1; next }
    /^\[/ { reading = 0 }
    reading && /^version = "/ { split($0, parts, "\""); print parts[2] }
  ' "$WORKSPACE_DIR/Cargo.toml")"
  [ "$version" != "0.0.0" ] && [ "$version" = "$CODEX_RELEASE_VERSION" ] \
    || die "Codex workspace reports ${version:-no version}, expected release $CODEX_RELEASE_VERSION"
  info "openai/codex $version ($CODEX_COMMIT)"
}

apply_patches() {
  local patch applied=0
  shopt -s nullglob
  local patches=("$PATCH_DIR"/*.patch)
  shopt -u nullglob
  [ "${#patches[@]}" -gt 0 ] || { warn "no patches in $PATCH_DIR"; return 1; }

  for patch in "${patches[@]}"; do
    if git -C "$SRC_DIR" apply --reverse --check "$patch" >/dev/null 2>&1; then
      info "already applied: $(basename "$patch")"
      continue
    fi
    if ! git -C "$SRC_DIR" apply --check "$patch" >/dev/null 2>&1; then
      die "$(basename "$patch") does not apply to this tree"
    fi
    git -C "$SRC_DIR" apply "$patch"
    info "applied: $(basename "$patch")"
    applied=$((applied + 1))
  done
  [ "$applied" -eq 0 ] || info "$applied patch(es) applied"
}

ensure_rust_target() {
  local channel=""
  if [ -f "$WORKSPACE_DIR/rust-toolchain.toml" ]; then
    channel="$(sed -n 's/^channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$WORKSPACE_DIR/rust-toolchain.toml" | head -1)"
  fi
  if [ -n "$channel" ] && command -v rustup >/dev/null 2>&1; then
    rustup target add --toolchain "$channel" "$TARGET" >/dev/null
  elif ! rustup target list --installed 2>/dev/null | grep -qx "$TARGET"; then
    die "rustup target $TARGET is not installed"
  fi
  if [ -n "$channel" ]; then
    rustup target list --installed --toolchain "$channel" | grep -qx "$TARGET" \
      || die "rustup target $TARGET missing from toolchain $channel"
    info "rust $channel · $TARGET installed"
  fi
}

check_disk() {
  local avail_kb
  avail_kb="$(df -Pk "$ROOT_DIR" | awk 'NR==2 {print $4}')"
  if [ "${avail_kb:-0}" -lt 12000000 ]; then
    warn "only $((avail_kb / 1024 / 1024)) GiB free; codex needs ~8 GiB while building"
  fi
}

build_android() {
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    for home_var in CARGO_HOME RUSTUP_HOME; do
      home_path="${!home_var:-}"
      [ -d "$home_path" ] && [ ! -L "$home_path" ] || die "Create an isolated $home_var inside this build root"
      home_real="$(cd "$home_path" && pwd -P)"
      case "$home_real" in "$ROOT_DIR"/*) ;; *) die "Use an isolated $home_var inside this build root" ;; esac
    done
  fi
  setup_toolchain
  check_disk
  clone_sources
  ensure_rust_target
  apply_patches
  verify_source_version

  log "Building codex-cli for $TARGET (release, $JOBS jobs)"
  (
    cd "$WORKSPACE_DIR"
    export RUSTUP_TOOLCHAIN="$(sed -n 's/^channel = "\(.*\)"$/\1/p' rust-toolchain.toml | head -1)"
    # Keep the Android link within memory on the 16 GB release machine.
    export CARGO_PROFILE_RELEASE_LTO="${CARGO_PROFILE_RELEASE_LTO:-false}"
    export CARGO_PROFILE_RELEASE_CODEGEN_UNITS="${CARGO_PROFILE_RELEASE_CODEGEN_UNITS:-32}"
    export CARGO_PROFILE_RELEASE_OPT_LEVEL="${CARGO_PROFILE_RELEASE_OPT_LEVEL:-1}"
    export CARGO_PROFILE_RELEASE_STRIP=symbols CARGO_PROFILE_RELEASE_DEBUG=false CARGO_PROFILE_RELEASE_INCREMENTAL=false
    cargo build --release --locked --target "$TARGET" -p codex-cli --bin codex
  )

  local built="$TARGET_DIR/$TARGET/release/codex"
  [ -f "$built" ] || die "cargo did not produce $built"
  info "built: $(ls -lh "$built" | awk '{print $5}')"

  mkdir -p "$STAGE_DIR"
  log "Stripping and staging libcodex.so"
  local staged_tmp
  staged_tmp="$(mktemp "$STAGE_DIR/libcodex.so.XXXXXX")"
  if ! "$LLVM_STRIP" --strip-all -o "$staged_tmp" "$built"; then
    rm -f "$staged_tmp"
    die "could not strip Codex"
  fi
  chmod 755 "$staged_tmp"
  build_record "$staged_tmp" > "$staged_tmp.build"
  mv -f "$staged_tmp" "$STAGED_BIN"
  mv -f "$staged_tmp.build" "$BUILD_RECORD"
}

build_record() {
  local digest
  digest="$(shasum -a 256 "$1" | awk '{print $1}')"
  printf 'version=%s\ncommit=%s\nsha256=%s\n' "$CODEX_RELEASE_VERSION" "$CODEX_COMMIT" "$digest"
  if [ "$RUNTIME_PROFILE" = "community-byo" ]; then
    [ -r "$PATCH_DIR/0001-android-runtime.patch" ] && [ -r "$PATCH_DIR/0002-android-lock.patch" ] ||
      die "missing verified Community portability patches"
    printf 'profile=community-byo\npatchesSha256=%s\n' \
      "$(cat "$PATCH_DIR"/000*.patch | shasum -a 256 | awk '{print $1}')"
  fi
}

needed_libs() {
  "$LLVM_READOBJ" --needed-libs "$1" | awk '
    /NeededLibraries \[/ {inside = 1; next}
    inside && /^\]/ {inside = 0}
    inside {gsub(/^[ \t]+|[ \t]+$/, ""); if ($0 != "") print}
  ' | sort -u
}

stage_cxx_shared_if_needed() {
  local needs_cxx=0 libs
  libs="$(needed_libs "$STAGED_BIN")"
  if printf '%s\n' "$libs" | grep -qx 'libc++_shared.so'; then
    needs_cxx=1
  fi
  if [ "$needs_cxx" = 0 ]; then
    if [ -f "$CXX_MARKER" ]; then
      rm -f "$STAGED_CXX" "$CXX_MARKER"
    fi
    return 0
  fi
  if [ "$LINK_LIBCXX" = "static" ]; then
    die "libcodex.so needs libc++_shared.so; re-run with LINK_LIBCXX=shared"
  fi
  local src="$TOOLCHAIN_DIR/sysroot/usr/lib/$TARGET/libc++_shared.so"
  [ -f "$src" ] || die "NDK libc++_shared.so not found: $src"
  cp -f "$src" "$STAGED_CXX"
  chmod 755 "$STAGED_CXX"
  touch "$CXX_MARKER"
  info "staged $(basename "$STAGED_CXX") ($(ls -lh "$STAGED_CXX" | awk '{print $5}'))"
}

verify_binary() {
  local bin="$1" label="$2"
  [ -f "$bin" ] || die "$label not found: $bin"

  log "Verifying $label"
  file "$bin"
  ls -lh "$bin"

  local headers
  headers="$("$LLVM_READOBJ" --file-headers "$bin")"
  printf '%s\n' "$headers" | grep -Eq 'Format: elf64-littleaarch64|Format: ELF64-aarch64' \
    || die "$label is not an AArch64 ELF"
  local elf_header elf_programs
  elf_header="$("$LLVM_READELF" -h "$bin")"
  elf_programs="$("$LLVM_READELF" -l "$bin")"
  printf '%s\n' "$elf_header" | grep -Eq 'Type:[[:space:]]+DYN' \
    || die "$label is not ET_DYN (16 KB-compatible PIE)"
  if [ "$label" = "libcodex.so" ]; then
    printf '%s\n' "$elf_programs" | grep -q '/system/bin/linker64' \
      || die "$label has no Android linker interpreter"
  fi

  local load_lines bad_align
  load_lines="$("$LLVM_READELF" -l "$bin" | awk '$1 == "LOAD" {print}')"
  [ -n "$load_lines" ] || die "$label has no PT_LOAD segments"
  bad_align="$(printf '%s\n' "$load_lines" | awk '$NF != "0x4000" {print}')"
  [ -z "$bad_align" ] || die "$label has PT_LOAD alignment other than 0x4000: $bad_align"

  local libs
  libs="$(needed_libs "$bin")"
  printf '%s\n' "$libs" | sed 's/^/    NEEDED /'
  local lib
  while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    case "$lib" in
      libc.so|libdl.so|libm.so|liblog.so|libz.so|libc++_shared.so|libandroid.so) ;;
      *) die "$label needs non-Android library: $lib" ;;
    esac
  done <<< "$libs"

  info "ELF: AArch64 ET_DYN PIE, all PT_LOAD aligned 0x4000"
}

verify_staged_release() {
  [ -f "$STAGED_BIN" ] || die "missing $STAGED_BIN (run without --verify-only)"
  [ -f "$BUILD_RECORD" ] && cmp -s "$BUILD_RECORD" <(build_record "$STAGED_BIN") \
    || die "staged Codex does not match release $CODEX_RELEASE_VERSION; rebuild it before packaging"
}

verify_all() {
  verify_staged_release
  setup_toolchain
  stage_cxx_shared_if_needed
  "$LLVM_READOBJ" --file-headers --program-headers --needed-libs "$STAGED_BIN" > "$READOBJ_LOG"
  verify_binary "$STAGED_BIN" "libcodex.so"
  if [ -f "$STAGED_CXX" ]; then
    verify_binary "$STAGED_CXX" "libc++_shared.so"
  fi
  info "verification log: ${READOBJ_LOG#$ROOT_DIR/}"
}

host_smoke() {
  setup_toolchain
  clone_sources
  apply_patches
  verify_source_version
  # dev-small keeps the flag/protocol probe fast: no LTO, no debuginfo.
  log "Building host codex for CLI smoke (dev-small profile)"
  (
    cd "$WORKSPACE_DIR"
    env -u RUSTFLAGS -u CMAKE_TOOLCHAIN_FILE -u CMAKE_ANDROID_NDK -u ANDROID_ABI \
      -u ANDROID_PLATFORM -u ANDROID_NDK_HOME \
      CARGO_TARGET_DIR="$HOST_TARGET_DIR" cargo build --profile dev-small --locked -p codex-cli --bin codex
  )
  local host_bin="$HOST_TARGET_DIR/dev-small/codex"
  [ -x "$host_bin" ] || die "host codex missing"

  log "Host CLI smoke"
  "$host_bin" --version
  "$host_bin" exec --help >/dev/null
  "$host_bin" app-server --help >/dev/null
  info "codex exec / app-server flags present"

  local smoke_home
  smoke_home="$(mktemp -d "${TMPDIR:-/tmp}/codex-smoke.XXXXXX")"
  CODEX_HOME="$smoke_home" "$host_bin" login status || true
  CODEX_HOME="$smoke_home" python3 - "$host_bin" <<'PY'
import json, os, select, subprocess, sys, time
proc = subprocess.Popen([sys.argv[1], "app-server"], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                        env={**os.environ, "RUST_LOG": "error"})

def send(message):
    proc.stdin.write(json.dumps(message) + "\n")
    proc.stdin.flush()

def wait_for(request_id, timeout=30):
    deadline = time.time() + timeout
    while True:
        remaining = deadline - time.time()
        if remaining <= 0:
            raise SystemExit(f"timed out waiting for response {request_id}")
        ready, _, _ = select.select([proc.stdout], [], [], remaining)
        if not ready:
            raise SystemExit(f"timed out waiting for response {request_id}")
        line = proc.stdout.readline()
        if not line:
            raise SystemExit("app-server closed stdout")
        line = line.strip()
        if not line:
            continue
        message = json.loads(line)
        if message.get("id") == request_id:
            return message

try:
    send({"jsonrpc":"2.0","id":1,"method":"initialize",
          "params":{"clientInfo":{"name":"openmausbot","version":"1"}}})
    reply = wait_for(1)
    if "error" in reply:
        raise SystemExit(f"initialize failed: {reply['error']}")
    send({"jsonrpc":"2.0","method":"initialized","params":{}})
    print("initialize ok")

    # The catalog read OpenMausBot performs (codex-catalog.ts).
    send({"jsonrpc":"2.0","id":2,"method":"model/list","params":{"cursor":None,"limit":100}})
    reply = wait_for(2)
    if "error" in reply:
        print(f"model/list answered with error (auth-dependent): {reply['error'].get('message')}")
    else:
        data = reply.get("result", {}).get("data", [])
        print(f"model/list ok ({len(data)} models)")
finally:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
PY
  rm -rf "$smoke_home"
  info "host app-server initialize/model-list smoke done"
}

if [ "$CHECK_RELEASE_ONLY" = 1 ]; then
  verify_staged_release
  exit 0
fi

if [ "$DO_BUILD" = 1 ]; then
  build_android
fi
if [ "$DO_VERIFY" = 1 ]; then
  verify_all
fi
if [ "$DO_HOST_SMOKE" = 1 ]; then
  host_smoke
fi

log "Done"
