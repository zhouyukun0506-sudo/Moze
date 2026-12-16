#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib"
classes="$(mktemp -d)"
trap 'rm -rf "$classes"' EXIT
src=app/src/main/java/com/openmausbot/android/feature/flutter
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
    -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)" \
    "$src/CompanionInbox.kt" "$src/PhoneRelayFileGrants.kt" \
    scripts/tests/PhoneRelayFilesTest.kt -d "$classes"
java -cp "$lib/*:$classes" com.openmausbot.android.feature.flutter.PhoneRelayFilesTestKt
