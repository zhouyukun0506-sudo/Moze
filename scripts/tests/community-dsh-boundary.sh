#!/bin/bash
set -euo pipefail
base="$(cd "$(dirname "$0")/.." && pwd)"
f="$(mktemp -d)"
node="$(command -v node)"
mkdir "$f/no-runners"
cp "$base/android-shims/dsh-entry.mjs" "$f/entry.mjs"
printf '%s\n' '{"runtimeProfile":"community-byo","version":"synthetic"}' >"$f/HARNESS.json"
if env -i PATH="$f/no-runners" HOME="$f" "$node" "$f/entry.mjs" --help >"$f/no-runner.log" 2>&1; then
  echo 'Unexpected start without workspace sandbox'; exit 1
fi
grep -q 'No unrestricted fallback was started' "$f/no-runner.log"
if env -i PATH="$f/no-runners" HOME="$f" DSH_PERMISSION_MODE=danger-full-access "$node" "$f/entry.mjs" --help >"$f/unsafe.log" 2>&1; then
  echo 'Unexpected start with unrestricted permission'; exit 1
fi
grep -q 'Community DSH refuses unrestricted filesystem access' "$f/unsafe.log"
if env -i PATH="$f/no-runners" HOME="$f" "$node" "$f/entry.mjs" --permission-mode danger-full-access >"$f/arg.log" 2>&1; then
  echo 'Unexpected start with unrestricted command flag'; exit 1
fi
grep -q 'Community DSH refuses unrestricted filesystem access' "$f/arg.log"
echo 'Three Community DSH boundary fixtures passed. No upstream CLI or commands were loaded.'
