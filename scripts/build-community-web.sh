#!/usr/bin/env bash
# Run only in a separate Community checkout containing the public source tree.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/upstream"
for blocked in \
  public/app-icon-192.png public/app-icon-512.png public/apple-touch-icon.png \
  src/assets/mausbot-steel src/assets/whats-new src/assets/bubblav/logo.png src/assets/whop/logo.png; do
  if [ -e "$blocked" ] || [ -L "$blocked" ]; then
    echo "Community web build refuses unreviewed artwork: $blocked" >&2
    exit 1
  fi
done
cmp -s public/app-icon.svg ../android/flutter_module/assets/brand/moze_logo.svg ||
  { echo "Community web mark is not the Moze source asset" >&2; exit 1; }
pnpm exec vite build --mode moze-community
test -s dist/index.html && test -s dist/rail.html
python3 ../android/scripts/community-runtime.py directory-exclusion dist
