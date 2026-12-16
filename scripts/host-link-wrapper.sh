#!/usr/bin/env bash
#
# host-link-wrapper.sh — link a *host* (macOS) build tool while gyp emits
# GNU-ld style flags because the target OS is Android.
#
# GYP picks its link rules from the target OS, so cross-compiling Node.js for
# Android on macOS makes host tools (node_js2c, mksnapshot, torque, icupkg,
# ...) link with `-Wl,--start-group` / `-Wl,--end-group`, which Apple's ld64
# rejects. This wrapper drops/translates those flags and delegates to the
# real host C++ compiler.
#
# Used via:  LINK_host=scripts/host-link-wrapper.sh HOST_CXX=/usr/bin/clang++
#
set -euo pipefail

CXX="${HOST_CXX:-/usr/bin/clang++}"

args=()
for arg in "$@"; do
  case "$arg" in
    # GNU ld archive grouping: ld64 loads archives as needed; dropping the
    # markers is safe for these single-binary host tools.
    -Wl,--start-group|-Wl,--end-group) ;;
    -Wl,--whole-archive) args+=("-Wl,-all_load") ;;
    -Wl,--no-whole-archive) ;;
    -Wl,--as-needed|-Wl,--no-as-needed) ;;
    -Wl,--no-undefined) args+=("-Wl,-undefined,error") ;;
    *) args+=("$arg") ;;
  esac
done

if [ "${OMB_HOST_LINK_VERBOSE:-0}" = "1" ]; then
  printf 'host-link: %s' "$CXX" >&2
  printf ' %q' ${args[@]+"${args[@]}"} >&2
  printf '\n' >&2
fi

# Host tools compile abseil/cctz with Apple's predefined macros (__APPLE__),
# which makes `local_time_zone()` depend on CoreFoundation. GYP only emits
# mac link settings when the *target* OS is mac, so add the framework here.
extra=()
if [ "${OMB_HOST_LINK_NO_FRAMEWORKS:-0}" != "1" ]; then
  extra+=("-framework" "CoreFoundation")
fi

exec "$CXX" ${args[@]+"${args[@]}"} ${extra[@]+"${extra[@]}"}
