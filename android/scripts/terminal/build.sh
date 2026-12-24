#!/usr/bin/env bash
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$src/../../.." && pwd)"
ndk="${ANDROID_NDK:-$HOME/Library/Android/sdk/ndk/28.2.13676358}"
case "$(uname -s)" in
  Darwin) host_prebuilt="darwin-x86_64" ;;
  Linux)  host_prebuilt="linux-x86_64" ;;
  *) echo "Unsupported host OS: $(uname -s)" >&2; exit 1 ;;
esac
tool="$ndk/toolchains/llvm/prebuilt/$host_prebuilt/bin"
jni="$root/staged/jniLibs/arm64-v8a"
npm="$root/sources/node/node-v24.22.3/deps/npm"
test -f "$npm/bin/npm-cli.js"
for pair in pty:libmozepty.so command:libmozeexec.so;do
  dst="$jni/${pair#*:}"
  "$tool/aarch64-linux-android26-clang" -fPIE -pie -O2 -Wall -Werror -Wl,-z,max-page-size=16384 -Wl,-z,relro,-z,now "$src/${pair%:*}.c" -o "$dst.new"
  chmod 755 "$dst.new"
  mv "$dst.new" "$dst"
done
dest="$root/staged/assets/app/npm"
mkdir -p "$dest"
rsync -a --delete --exclude=.DS_Store --exclude='._*' --exclude=__MACOSX/ --exclude=.bin/ "$npm/" "$dest/"
for cli in npm npx; do cp "$src/npm-entry.cjs" "$dest/moze-$cli.cjs";done
cp "$src/terminal.rc" "$dest/terminal.rc"
