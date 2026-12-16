#!/usr/bin/env bash
#
# host-ar-wrapper.sh — create *non-thin* archives for macOS host build tools.
#
# GYP's Linux/Android make flavour always emits `ar crsT` (thin archives,
# `T` = store member paths only). Apple's ld64 cannot read thin archives
# ("ld: unknown file type in 'libfoo.a'"), so strip the `T` for host archives.
# Target (Android) archives keep using the NDK's llvm-ar with thin archives.
#
# Used via:  AR_host=scripts/host-ar-wrapper.sh HOST_AR=/usr/bin/ar
#
set -euo pipefail

AR="${HOST_AR:-/usr/bin/ar}"

args=()
for arg in "$@"; do
  case "$arg" in
    crsT) args+=("crs") ;;
    crsTU) args+=("crsU") ;;
    @*)
      # GYP passes the object list as an `@response-file`; Apple's ar does not
      # understand those, so expand it here.
      list="${arg#@}"
      if [ -f "$list" ]; then
        while IFS= read -r line; do
          [ -n "$line" ] && args+=("$line")
        done < "$list"
      else
        args+=("$arg")
      fi
      ;;
    *) args+=("$arg") ;;
  esac
done

exec "$AR" ${args[@]+"${args[@]}"}
