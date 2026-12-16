#!/usr/bin/env bash
# Compiles and runs the Android-free Terminal & CLI core with plain Kotlin.
# Fixtures live in a temporary directory; no app data or device is touched.
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
dist="${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists"
lib="$(find "$dist" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib" || { echo "Run ./gradlew --version to prepare the wrapper" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
java="${JAVA_HOME:-$(/usr/libexec/java_home -v 21 2>/dev/null || echo /usr/lib/jvm)}/bin/java"
"$java" -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)" \
  app/src/main/java/com/openmausbot/android/feature/cli/CliCore.kt \
  scripts/tests/CliCoreTest.kt -d "$work"
"$java" -cp "$lib/*:$work" com.openmausbot.android.feature.cli.CliCoreTest
