#!/usr/bin/env bash
#
# build-node-android.sh — build Node.js v24 LTS (>= 24.9.0, node:sqlite
# enabled) for Android arm64 (API 26) on a macOS arm64 host, stage it as a
# 16 KB-page-aligned PIE ELF (`jniLibs/arm64-v8a/libnode.so`) and compile the
# tiny C launchers `libdsh_cli.so` / `libopencode_cli.so` around it.
#
# The script is idempotent (safe to re-run) and resumable (make picks up where
# it stopped). All work stays inside the repository; `upstream/` is untouched.
#
# Usage:
#   scripts/build-node-android.sh                 # download/configure/build/stage/verify
#   scripts/build-node-android.sh --skip-node     # reuse the built node: restage + relink wrappers
#   scripts/build-node-android.sh --reconfigure   # force re-running ./configure
#   scripts/build-node-android.sh --verify-only   # restage + verify existing artifacts only
#   scripts/build-node-android.sh --clean         # remove build tree + staged outputs
#   scripts/build-node-android.sh --distclean     # --clean + remove downloaded/extracted sources
#
# Environment overrides:
#   NODE_VERSION=24.22.3            Node source version (>= 24.9.0; the patch
#                                   set in patches/node is pinned to 24.22.3)
#   ANDROID_NDK=/path/to/ndk        default: $HOME/Library/Android/sdk/ndk/28.2.13676358
#   ANDROID_API=26                  target API level for the clang wrappers
#   JOBS=10                         parallel make jobs
#   LINK_LIBCXX=static|shared       default: static (-static-libstdc++); "shared"
#                                   links libc++_shared.so and copies it to staging
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

NODE_VERSION="${NODE_VERSION:-24.22.3}"
ANDROID_NDK="${ANDROID_NDK:-$HOME/Library/Android/sdk/ndk/28.2.13676358}"
ANDROID_API="${ANDROID_API:-26}"
ABI="arm64-v8a"
DEST_CPU="arm64"
TOOLCHAIN_PREFIX="aarch64-linux-android"
LINK_LIBCXX="${LINK_LIBCXX:-static}"
RUNTIME_PROFILE="${MOZE_RUNTIME_PROFILE:-community-byo}"
case "$RUNTIME_PROFILE" in
  daily) ;;
  community-byo) [ "$NODE_VERSION" = 24.22.3 ] && [ "$ANDROID_API" = 26 ] ||
    { echo 'Unapproved Android Community core Node version or API level' >&2; exit 2; } ;;
  *) echo 'Invalid runtime profile' >&2; exit 2 ;;
esac


SRC_ROOT="$ROOT_DIR/sources/node"
STAGE_DIR="$ROOT_DIR/staged/jniLibs/$ABI"
DOWNLOADS_DIR="$SRC_ROOT/downloads"

JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
case "$(uname -s)" in
  Darwin)
    NDK_HOST_TAG="darwin-x86_64"
    GYP_HOST_OS="darwin"
    HOST_CC="${HOST_CC:-/usr/bin/clang}"
    HOST_CXX="${HOST_CXX:-/usr/bin/clang++}"
    HOST_AR="${HOST_AR:-/usr/bin/ar}"
    HOST_LINK_WRAPPER="$SCRIPT_DIR/host-link-wrapper.sh"
    HOST_AR_WRAPPER="$SCRIPT_DIR/host-ar-wrapper.sh"
    ;;
  Linux)
    NDK_HOST_TAG="linux-x86_64"
    GYP_HOST_OS="linux"
    HOST_CC="${HOST_CC:-$(command -v gcc || command -v clang)}"
    HOST_CXX="${HOST_CXX:-$(command -v g++ || command -v clang++)}"
    HOST_AR="${HOST_AR:-$(command -v ar)}"
    HOST_LINK_WRAPPER="$HOST_CXX"
    HOST_AR_WRAPPER="$HOST_AR"
    ;;
  *)
    echo "Unsupported host OS: $(uname -s)" >&2
    exit 1
    ;;
esac

# 16 KB page size support is mandatory for Android 15+ devices.
LINKER_FLAGS="-Wl,-z,max-page-size=16384"
COMMON_CFLAGS="-fPIE"

DO_NODE=1
DO_WRAPPERS=1
[ "$RUNTIME_PROFILE" = daily ] || DO_WRAPPERS=0
DO_VERIFY=1
FORCE_RECONFIGURE=0
CLEAN=0
DISTCLEAN=0

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-node)      DO_NODE=0 ;;
    --skip-wrappers)  DO_WRAPPERS=0 ;;
    --reconfigure)    FORCE_RECONFIGURE=1 ;;
    --verify-only)    DO_NODE=0; DO_WRAPPERS=0 ;;
    --no-verify)      DO_VERIFY=0 ;;
    --clean)          CLEAN=1 ;;
    --distclean)      CLEAN=1; DISTCLEAN=1 ;;
    -j|--jobs)        shift; JOBS="${1:?missing job count}" ;;
    -h|--help)        usage ;;
    *)                die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

# ---------------------------------------------------------------------------
# Toolchain
# ---------------------------------------------------------------------------
HOST_TOOLCHAIN="$ANDROID_NDK/toolchains/llvm/prebuilt/$NDK_HOST_TAG"
CLANG="$HOST_TOOLCHAIN/bin/${TOOLCHAIN_PREFIX}${ANDROID_API}-clang"
CLANGXX="$HOST_TOOLCHAIN/bin/${TOOLCHAIN_PREFIX}${ANDROID_API}-clang++"
LLVM_AR="$HOST_TOOLCHAIN/bin/llvm-ar"
LLVM_STRIP="$HOST_TOOLCHAIN/bin/llvm-strip"
LLVM_READOBJ="$HOST_TOOLCHAIN/bin/llvm-readobj"
LLVM_READELF="$HOST_TOOLCHAIN/bin/llvm-readelf"
SYSROOT_LIB_DIR="$HOST_TOOLCHAIN/sysroot/usr/lib/$TOOLCHAIN_PREFIX"

# Host node/pnpm must come from Homebrew (system node is too old).
export PATH="/opt/homebrew/opt/node/bin:/opt/homebrew/bin:$HOST_TOOLCHAIN/bin:$PATH"
export LC_ALL=C

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

need_toolchain() {
  [ -x "$CLANG" ] || die "NDK clang not found: $CLANG (set ANDROID_NDK)"
  [ -x "$LLVM_READOBJ" ] || die "llvm-readobj not found: $LLVM_READOBJ"
  [ -x "$HOST_CC" ] || die "host clang not found: $HOST_CC (set HOST_CC)"
}

# download <version> -> sets TARBALL, verifies it against SHASUMS256.txt
download_node_source() {
  local version="$1"
  local tarball="$DOWNLOADS_DIR/node-v$version.tar.xz"
  local shasums="$DOWNLOADS_DIR/SHASUMS256.txt.$version"
  local expected actual

  mkdir -p "$DOWNLOADS_DIR"
  if [ -s "$shasums" ]; then
    info "using cached SHASUMS256.txt for v$version"
  else
    info "fetching SHASUMS256.txt for v$version"
    curl -fsSL --retry 3 -o "$shasums.part" \
      "https://nodejs.org/dist/v$version/SHASUMS256.txt" \
      || die "cannot download https://nodejs.org/dist/v$version/SHASUMS256.txt"
    mv "$shasums.part" "$shasums"
  fi
  expected="$(awk -v f="node-v$version.tar.xz" '$2 == f {print $1}' "$shasums")"
  [ -n "$expected" ] || die "node-v$version.tar.xz missing from SHASUMS256.txt"

  if [ -s "$tarball" ] && [ "$(sha256_of "$tarball")" = "$expected" ]; then
    info "tarball already downloaded and verified: $tarball"
  else
    info "downloading node-v$version.tar.xz"
    curl -fL --retry 3 -C - -o "$tarball" \
      "https://nodejs.org/dist/v$version/node-v$version.tar.xz" \
      || die "cannot download node-v$version.tar.xz"
    actual="$(sha256_of "$tarball")"
    [ "$actual" = "$expected" ] || die "checksum mismatch for $tarball
  expected: $expected
  actual:   $actual"
    info "sha256 verified: $actual"
  fi
  TARBALL="$tarball"
}

extract_node_source() {
  local version="$1" tarball="$2"
  local src="$SRC_ROOT/node-v$version"
  if [ -f "$src/configure.py" ] && [ -f "$src/node.gyp" ]; then
    info "source tree already extracted: $src"
    return 0
  fi
  log "Extracting node-v$version.tar.xz"
  rm -rf "$src"
  tar -xf "$tarball" -C "$SRC_ROOT"
  [ -f "$src/configure.py" ] || die "extraction failed: $src/configure.py missing"
}

# Apply any repository-local patches (none required today; the mechanism keeps
# the build reproducible if a future Node/NDK combination needs a fix).
apply_patches() {
  local version="$1"
  local src="$SRC_ROOT/node-v$version"
  local patch_dir="$ROOT_DIR/patches/node"
  local p base
  if [ ! -d "$patch_dir" ]; then
    info "no patches directory; building pristine sources"
    return 0
  fi
  shopt -s nullglob
  for p in "$patch_dir"/*.patch; do
    base="$(basename "$p")"
    # BSD patch can report success for a reverse dry-run on pristine sources.
    # A positive reverse check from git is required before declaring a patch present.
    if git -C "$src" apply --reverse --check "$p" >/dev/null 2>&1; then
      info "patch already verified: $base"
    elif git -C "$src" apply --check "$p" >/dev/null 2>&1; then
      git -C "$src" apply "$p"
      git -C "$src" apply --reverse --check "$p"
      info "applied and verified patch: $base"
    else
      die "patch failed to apply: $p"
    fi
  done
  shopt -u nullglob
}

configure_node() {
  local version="$1"
  local src="$SRC_ROOT/node-v$version"
  local stamp="$src/.omb-configure.stamp"
  local want patch_hash
  patch_hash="$(cat "$ROOT_DIR"/patches/node/*.patch 2>/dev/null | (sha256sum 2>/dev/null || shasum -a 256) | awk '{print $1}')"
  want="node=$version ndk=$ANDROID_NDK api=$ANDROID_API cpu=$DEST_CPU libcxx=$LINK_LIBCXX patches=$patch_hash"

  if [ "$FORCE_RECONFIGURE" -eq 0 ] && [ -f "$stamp" ] && [ -f "$src/out/Makefile" ]; then
    if [ "$(cat "$stamp")" = "$want" ]; then
      info "already configured ($want); use --reconfigure to force"
      return 0
    fi
    warn "configuration changed, re-running ./configure"
  fi

  log "Configuring Node.js v$version for $DEST_CPU Android (API $ANDROID_API)"
  rm -rf "$src/out"

  (
    cd "$src"
    export CC="$CLANG" CXX="$CLANGXX" AR="$LLVM_AR" NM="$HOST_TOOLCHAIN/bin/llvm-nm"
    export CC_host="$HOST_CC" CXX_host="$HOST_CXX" LINK_host="$HOST_LINK_WRAPPER"
    export AR_host="$HOST_AR_WRAPPER" HOST_AR="$HOST_AR" HOST_CXX="$HOST_CXX"
    export CFLAGS="$COMMON_CFLAGS"
    export CXXFLAGS="$COMMON_CFLAGS"
    local ldflags="-pie $LINKER_FLAGS"
    if [ "$LINK_LIBCXX" = "static" ]; then
      ldflags="$ldflags -static-libstdc++"
    fi
    export LDFLAGS="$ldflags"
    export GYP_DEFINES="target_arch=$DEST_CPU v8_target_arch=$DEST_CPU android_target_arch=$DEST_CPU host_os=$GYP_HOST_OS OS=android android_ndk_path=$ANDROID_NDK"

    ./configure \
      --dest-cpu="$DEST_CPU" \
      --dest-os=android \
      --openssl-no-asm \
      --cross-compiling
  )
  printf '%s\n' "$want" > "$stamp"
}

build_node() {
  local version="$1"
  local src="$SRC_ROOT/node-v$version"
  local log_file="$SRC_ROOT/build-node-v$version.log"
  log "Building node (log: $log_file)"
  (
    cd "$src"
    export CC="$CLANG" CXX="$CLANGXX" AR="$LLVM_AR"
    export CC_host="$HOST_CC" CXX_host="$HOST_CXX" LINK_host="$HOST_LINK_WRAPPER"
    export AR_host="$HOST_AR_WRAPPER" HOST_AR="$HOST_AR" HOST_CXX="$HOST_CXX"
    export CFLAGS="$COMMON_CFLAGS" CXXFLAGS="$COMMON_CFLAGS"
    local ldflags="-pie $LINKER_FLAGS"
    if [ "$LINK_LIBCXX" = "static" ]; then
      ldflags="$ldflags -static-libstdc++"
    fi
    export LDFLAGS="$ldflags"
    set -o pipefail
    make -C out -j"$JOBS" BUILDTYPE=Release node 2>&1 | tee "$log_file"
  ) || {
    warn "build failed; last 40 log lines:"
    tail -40 "$log_file" >&2 || true
    return 1
  }
  [ -x "$src/out/Release/node" ] || die "build finished but out/Release/node is missing"
}

# ---------------------------------------------------------------------------
# Staging + verification
# ---------------------------------------------------------------------------
needed_libs() {
  "$LLVM_READOBJ" --needed-libs "$1" | awk '/NeededLibraries \[/{f=1;next} /\]/{f=0} f{print $1}'
}

verify_pie_elf() {
  local file="$1" label="$2"
  local hdr program needed lib
  [ -f "$file" ] || die "$label: missing file $file"

  hdr="$("$LLVM_READOBJ" --file-headers "$file")" || die "$label: llvm-readobj failed"
  program="$("$LLVM_READOBJ" --program-headers "$file")" || die "$label: llvm-readobj failed"

  printf '%s' "$hdr" | grep -q 'Format: elf64-littleaarch64' \
    || die "$label: not a 64-bit little-endian ELF"
  printf '%s' "$hdr" | grep -q 'Arch: aarch64' \
    || die "$label: not an AArch64 ELF"
  if ! printf '%s' "$hdr" | grep -qE 'Type: SharedObject \(0x3\)'; then
    die "$label: not ET_DYN (PIE) — got: $(printf '%s' "$hdr" | awk -F': ' '/Type:/{print $2}')"
  fi

  # PIE executables must ask for the Android linker.
  local interp
  interp="$("$LLVM_READELF" --program-headers "$file" \
    | sed -n 's/.*Requesting program interpreter: \(.*\)\]$/\1/p')"
  if [ -n "$interp" ] && [ "$interp" != "/system/bin/linker64" ]; then
    die "$label: unexpected ELF interpreter $interp"
  fi

  # Every PT_LOAD segment must be 16 KB-page compatible.
  local aligns
  aligns="$("$LLVM_READELF" --program-headers "$file" | awk '$1=="LOAD"{print $NF}')"
  [ -n "$aligns" ] || die "$label: no PT_LOAD segments found"
  while read -r align; do
    [ -n "$align" ] || continue
    local dec hex
    hex="${align#0x}"
    hex="${hex#0X}"
    case "$hex" in
      ''|*[!0-9a-fA-F]*) die "$label: cannot parse PT_LOAD alignment '$align'" ;;
    esac
    dec=$((16#$hex))
    if [ "$dec" -lt 16384 ]; then
      die "$label: PT_LOAD alignment 0x$align < 0x4000 (16 KB page size)"
    fi
  done <<< "$aligns"

  # No RPATH/RUNPATH, no absolute/foreign library dependency names.
  if "$LLVM_READOBJ" --dynamic-table "$file" | grep -qiE 'RPATH|RUNPATH'; then
    die "$label: contains DT_RPATH/DT_RUNPATH"
  fi
  needed="$(needed_libs "$file")"
  while read -r lib; do
    [ -n "$lib" ] || continue
    case "$lib" in
      */*) die "$label: NEEDED entry contains a path: $lib" ;;
    esac
  done <<< "$needed"
  if printf '%s' "$needed" | grep -qiE 'termux|/opt/homebrew|/Users/|\.dylib|libSystem'; then
    die "$label: host/Termux library dependency detected: $needed"
  fi
  if [ -n "$(LC_ALL=C grep -a -o -m1 -e '/data/data/com.termux' "$file" || true)" ]; then
    warn "$label: contains a Termux path string (not a library dependency)"
  fi

  info "$label: $(basename "$file") $(wc -c < "$file" | awk '{printf "%.1f MiB", $1/1048576}')"
  info "$label: ET_DYN PIE, PT_LOAD align(s): $(printf '%s' "$aligns" | tr '\n' ' ')"
  info "$label: needed: $(printf '%s' "$needed" | tr '\n' ' ')"
}

stage_node() {
  local version="$1"
  local src="$SRC_ROOT/node-v$version"
  local built="$src/out/Release/node"
  [ -f "$built" ] || die "missing $built (run without --skip-node)"
  mkdir -p "$STAGE_DIR"

  log "Staging libnode.so (strip + 16 KB pages)"
  cp "$built" "$STAGE_DIR/libnode.so"
  "$LLVM_STRIP" --strip-unneeded "$STAGE_DIR/libnode.so"
  chmod 755 "$STAGE_DIR/libnode.so"

  local needed
  needed="$(needed_libs "$STAGE_DIR/libnode.so")"
  if printf '%s\n' "$needed" | grep -qx 'libc++_shared.so'; then
    log "libnode.so needs libc++_shared.so — copying the NDK copy"
    local src_cxx="$SYSROOT_LIB_DIR/libc++_shared.so"
    [ -f "$src_cxx" ] || die "libc++_shared.so not found in $SYSROOT_LIB_DIR"
    cp "$src_cxx" "$STAGE_DIR/libc++_shared.so"
    chmod 755 "$STAGE_DIR/libc++_shared.so"
    info "staged $STAGE_DIR/libc++_shared.so"
  else
    info "libc++ is statically linked (no libc++_shared.so dependency)"
    rm -f "$STAGE_DIR/libc++_shared.so"
  fi
}

build_wrappers() {
  local name upper entry_rel entry_env node_flags source="$SCRIPT_DIR/cli-wrapper.c"
  [ -f "$source" ] || die "missing $source"
  mkdir -p "$STAGE_DIR"
  log "Compiling C launchers"

  for name in dsh opencode; do
    upper="$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')"
    entry_rel="harnesses/$name/entry.mjs"
    entry_env="OMB_${upper}_ENTRY"
    # The Node flags each harness entry re-execs itself for. Handing them to the
    # first process removes that second startup, which a cold `--version` probe
    # (8 s budget) cannot afford on slow phone storage.
    case "$name" in
      dsh)      node_flags="--expose-internals" ;;
      opencode) node_flags="--use-system-ca --disable-warning=ExperimentalWarning" ;;
    esac
    "$CLANG" -O2 -fPIE -pie "$LINKER_FLAGS" \
      -Wall -Wextra \
      -DOMB_WRAPPER_NAME="\"$name\"" \
      -DOMB_ENTRY_ENV="\"$entry_env\"" \
      -DOMB_ENTRY_REL="\"$entry_rel\"" \
      -DOMB_NODE_FLAGS="\"$node_flags\"" \
      "$source" -o "$STAGE_DIR/lib${name}_cli.so"
    "$LLVM_STRIP" --strip-unneeded "$STAGE_DIR/lib${name}_cli.so"
    chmod 755 "$STAGE_DIR/lib${name}_cli.so"
    info "built $STAGE_DIR/lib${name}_cli.so (entry: \$$entry_env, default: \$OMB_APP_DIR/$entry_rel, node flags: $node_flags)"
  done
}

verify_all() {
  log "Verifying staged artifacts"
  verify_pie_elf "$STAGE_DIR/libnode.so" "node"
  if [ "$RUNTIME_PROFILE" = daily ]; then
  verify_pie_elf "$STAGE_DIR/libdsh_cli.so" "dsh"
  verify_pie_elf "$STAGE_DIR/libopencode_cli.so" "opencode"
  # The compiled-in Node flags let the harness entry skip its re-exec; a wrapper
  # built without them still works, but a cold --version probe may time out.
  if LC_ALL=C grep -aq -- "--expose-internals" "$STAGE_DIR/libdsh_cli.so"; then
    info "dsh: pre-supplies --expose-internals to the first Node process"
  else
    warn "dsh: --expose-internals is not compiled in (entry will re-exec)"
  fi
  if LC_ALL=C grep -aq -- "--use-system-ca" "$STAGE_DIR/libopencode_cli.so"; then
    info "opencode: pre-supplies --use-system-ca to the first Node process"
  else
    warn "opencode: --use-system-ca is not compiled in (entry will re-exec)"
  fi
  fi
  if [ -f "$STAGE_DIR/libc++_shared.so" ]; then
    verify_pie_elf "$STAGE_DIR/libc++_shared.so" "libc++_shared"
  fi
  printf '\n'
  ls -lh "$STAGE_DIR"
}

clean_all() {
  log "Cleaning build tree and staged outputs"
  rm -rf "$SRC_ROOT"/node-v*/out
  rm -f "$SRC_ROOT"/node-v*/.omb-configure.stamp
  rm -rf "$STAGE_DIR"
  if [ "$DISTCLEAN" -eq 1 ]; then
    log "Removing downloaded and extracted sources"
    rm -rf "$SRC_ROOT"/node-v*
    rm -rf "$DOWNLOADS_DIR"
  fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
if [ "$CLEAN" -eq 1 ]; then
  clean_all
fi
[ "$DO_NODE" -eq 1 ] || [ "$DO_WRAPPERS" -eq 1 ] || [ "$DO_VERIFY" -eq 1 ] || usage

need_toolchain

if [ "$DO_NODE" -eq 1 ]; then
  download_node_source "$NODE_VERSION"
  extract_node_source "$NODE_VERSION" "$TARBALL"
  apply_patches "$NODE_VERSION"
  configure_node "$NODE_VERSION"

  build_node "$NODE_VERSION" || die "Node build failed (see log above)"
  stage_node "$NODE_VERSION"
elif [ -x "$SRC_ROOT/node-v$NODE_VERSION/out/Release/node" ]; then
  # --skip-node / --verify-only: reuse an existing build, still (re)stage it.
  stage_node "$NODE_VERSION"
fi

if [ "$DO_WRAPPERS" -eq 1 ]; then
  build_wrappers
fi

if [ "$DO_VERIFY" -eq 1 ]; then
  verify_all
fi

log "Done"
info "Node.js: v$NODE_VERSION"
info "Stage:   $STAGE_DIR"
