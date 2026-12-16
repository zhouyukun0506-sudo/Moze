#!/usr/bin/env bash
# sync-macos-runtime.sh — sync upstream server bundle & companion source into macos_host Resources.
set -euo pipefail

ANDROID_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(cd "$ANDROID_DIR/.." && pwd)"
UPSTREAM_DIR="$ROOT_DIR/upstream"
RESOURCES_DIR="$ANDROID_DIR/macos_host/macos/Runner/Resources"

SERVER_SRC="$UPSTREAM_DIR/dist-server"
COMPANION_SRC="$UPSTREAM_DIR/companion/src"
SERVER_DST="$RESOURCES_DIR/server"
COMPANION_DST="$RESOURCES_DIR/companion/src"

[ -f "$SERVER_SRC/index.js" ] || { echo "error: missing $SERVER_SRC/index.js" >&2; exit 1; }
[ -f "$COMPANION_SRC/index.ts" ] || { echo "error: missing $COMPANION_SRC/index.ts" >&2; exit 1; }
[ -f "$COMPANION_SRC/proxy.ts" ] || { echo "error: missing $COMPANION_SRC/proxy.ts" >&2; exit 1; }

mkdir -p "$SERVER_DST" "$COMPANION_DST"

rsync -a --delete "$SERVER_SRC/" "$SERVER_DST/"
rsync -a --delete "$COMPANION_SRC/" "$COMPANION_DST/"

[ -f "$SERVER_DST/index.js" ] || { echo "error: sync failed, missing $SERVER_DST/index.js" >&2; exit 1; }
[ -f "$COMPANION_DST/index.ts" ] || { echo "error: sync failed, missing $COMPANION_DST/index.ts" >&2; exit 1; }
[ -f "$COMPANION_DST/proxy.ts" ] || { echo "error: sync failed, missing $COMPANION_DST/proxy.ts" >&2; exit 1; }

echo "Synced macOS runtime resources:"
echo "  server    -> $SERVER_DST"
echo "  companion -> $COMPANION_DST"
