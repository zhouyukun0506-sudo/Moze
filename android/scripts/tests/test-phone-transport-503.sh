#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib" || { echo "Prepare the Gradle wrapper first" >&2; exit 1; }
classes="$(mktemp -d)"
trap 'rm -rf "$classes"' EXIT
d=app/src/main/java/com/openmausbot/android
java -Xmx512m -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)" \
  "$d/PhoneCollaborationTransportPolicy.kt" "$d/PhoneWorkspaceSnapshot.kt" \
  "$d/PhoneRelayGuard.kt" "$d/PhoneRelayNetwork.kt" scripts/tests/PhoneTransport503Test.kt -d "$classes"
java -cp "$lib/*:$classes" com.openmausbot.android.PhoneTransport503TestKt
