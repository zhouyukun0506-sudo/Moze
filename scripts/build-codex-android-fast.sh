#!/usr/bin/env bash
#
# build-codex-android-fast.sh — fast iteration build for the bundled Android
# codex CLI. The full scripts/build-codex-android.sh uses the release profile
# with LTO, which costs 50+ minutes on a 16 GB / 10-core Mac because the final
# link is single-process and memory hungry. For *functional* checks (does this
# codex build accept model X? does it boot?) a lighter profile is enough: no
# LTO, 16 codegen units, opt-level 1, stripped symbols. It links in a couple
# of minutes and the resulting binary runs fine on device.
#
# Output: /tmp/codex-fast/codex  (nothing under staged/ or android/ is touched,
# so no APK rebuild is needed to test it: adb push it and run it with run-as).
#
# Usage:
#   scripts/build-codex-android-fast.sh            # build (incremental)
#   JOBS=6 scripts/build-codex-android-fast.sh
#   CODEX_COMMIT=<sha> scripts/build-codex-android-fast.sh
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
SRC_DIR="$ROOT_DIR/sources/codex-${OMB_CODEX_RELEASE_VERSION:-0.177.3}"
WORKSPACE_DIR="$SRC_DIR/codex-rs"
OUT_DIR="${OUT_DIR:-/tmp/codex-fast}"
OUT_BIN="$OUT_DIR/codex"

ANDROID_NDK="${ANDROID_NDK:-$HOME/Library/Android/sdk/ndk/28.2.13676358}"
ANDROID_API="${ANDROID_API:-26}"
TARGET="aarch64-linux-android"
ABI="arm64-v8a"
JOBS="${JOBS:-6}"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

[ -d "$WORKSPACE_DIR" ] || { echo "missing $WORKSPACE_DIR (run scripts/build-codex-android.sh once to clone)"; exit 1; }
[ -d "$ANDROID_NDK" ] || { echo "missing Android NDK at $ANDROID_NDK"; exit 1; }

log "codex tree: $(git -C "$SRC_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
log "ndk: $ANDROID_NDK (api $ANDROID_API), jobs=$JOBS, OUTPUT=$OUT_BIN"

export CC_aarch64_linux_android="$ANDROID_NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android${ANDROID_API}-clang"
export CXX_aarch64_linux_android="$ANDROID_NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android${ANDROID_API}-clang++"
export AR_aarch64_linux_android="$ANDROID_NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_AR="$AR_aarch64_linux_android"
export ANDROID_NDK_HOME="$ANDROID_NDK"
export ANDROID_PLATFORM="android-$ANDROID_API"
export RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"
export CARGO_TARGET_DIR="$WORKSPACE_DIR/target-android-fast"
export CARGO_BUILD_JOBS="$JOBS"
# The fast profile: no LTO, more codegen units, opt-level 1, symbols stripped.
export CARGO_PROFILE_RELEASE_LTO=false
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export CARGO_PROFILE_RELEASE_OPT_LEVEL=1
export CARGO_PROFILE_RELEASE_STRIP=symbols
export CARGO_PROFILE_RELEASE_DEBUG=false
export CARGO_PROFILE_RELEASE_INCREMENTAL=true

cd "$WORKSPACE_DIR"
mkdir -p "$OUT_DIR"
log "cargo build (fast release profile)"
cargo build --locked --release --offline --target "$TARGET" -p codex-cli --bin codex || {
  log "offline build failed, retrying with network"
  cargo build --locked --release --target "$TARGET" -p codex-cli --bin codex
}
cp "$CARGO_TARGET_DIR/$TARGET/release/codex" "$OUT_BIN"
chmod +x "$OUT_BIN"
ls -la "$OUT_BIN"
log "done — push it to a device to test: adb push $OUT_BIN /data/local/tmp/codex-fast"
