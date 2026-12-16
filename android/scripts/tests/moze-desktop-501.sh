#!/bin/bash
# Compile the exact shipping model, allowlist and IO code, without starting
# AppKit, an existing Moze process, a PTY, a helper, or network services.
set -eu
cd "$(dirname "$0")/../.."
root="$(mktemp -d "${TMPDIR:-/tmp}/moze-desktop-501.XXXXXXXX")"
trap 'rm -rf -- "$root"' EXIT
runner=macos_host/macos/Runner
{
  echo 'import Foundation'
  sed -n '/^struct MozeDesktopTarget {/,/^private final class MozeDetachedEvents/{ /^private final class MozeDetachedEvents/!p; }' "$runner/MozeDesktopTools.swift"
} > "$root/Scope.swift"
swiftc -swift-version 5 -parse-as-library "$root/Scope.swift" "$runner/MozeDirectoryHistory.swift" scripts/tests/MozeDesktop501Tests.swift -o "$root/verify"
"$root/verify" "$root"
plutil -lint macos_host/macos/Runner.xcodeproj/project.pbxproj
