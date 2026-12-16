#!/bin/bash
# Only called after the Community lock was verified by Xcode. Standalone Node
# is an official intact Mach-O, not a Homebrew dylib set nor a llama helper.
set -euo pipefail
res="$1"
cont="$2"
test -x "$res/runtime/node" && test -f "$res/runtime/LICENSE"
test -f "$res/server/index.js" && test -f "$res/companion/src/index.ts"
test ! -e "$cont/Helpers/llama-server" && test ! -e "$cont/Resources/bin/llama-server"
test ! -e "$cont/MacOS/moze-node" && test ! -e "$cont/Frameworks/MozeNode" &&
  test ! -e "$cont/Resources/server" && test ! -e "$cont/Resources/companion" &&
  test ! -e "$cont/Resources/MozeNode-LICENSE.txt" || {
    printf '%s\n' 'Use a fresh output directory for Community packaging.' >&2; exit 1;
  }
mkdir -p "$cont/MacOS" "$cont/Resources"
cp -p "$res/runtime/node" "$cont/MacOS/moze-node"
cp -p "$res/runtime/LICENSE" "$cont/Resources/MozeNode-LICENSE.txt"
cp -R "$res/server" "$cont/Resources/server"
cp -R "$res/companion" "$cont/Resources/companion"

/usr/bin/python3 "$(dirname "$0")/community-runtime.py" directory-exclusion "$(dirname "$cont")"
