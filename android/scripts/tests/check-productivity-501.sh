#!/usr/bin/env bash
# Offline host fixtures, no adb, app launches, sign-in or real workspace.
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib" || { echo "Prepare the Gradle wrapper first" >&2; exit 1; }
stdlib="$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)"
d=app/src/main/java/com/openmausbot/android
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
# Compile exactly the pure cursor used by the shell, without linking Android's
# system APIs or starting a PTY. The complete native file is built by Gradle.
{ head -1 "$d/feature/cli/InteractiveShell.kt"
  sed -n '/^internal class PtyReadCursor {/,$p' "$d/feature/cli/InteractiveShell.kt"
} > "$out/PtyReadCursor.kt"
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$stdlib" "$out/PtyReadCursor.kt" "$d/PhoneWorkspaceSnapshot.kt" \
  "$d/feature/flutter/DocumentLines.kt" "$d/feature/flutter/MozeBackupPreview.kt" \
  "$d/feature/flutter/PhoneSearchRow.kt" scripts/tests/MozeProductivity501Test.kt -d "$out/classes"
java -cp "$out/classes:$stdlib" com.openmausbot.android.feature.flutter.MozeProductivity501TestKt
if [ "$(uname -s)" = Darwin ]; then
  swiftc macos_host/macos/Runner/MozeDocumentOutput.swift scripts/tests/MozeDocuments501.swift -o "$out/documents"
  "$out/documents"
fi
