#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
src=app/src/main/java/com/openmausbot/android/feature/flutter
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)" \
  "$src/OutboxCipher.kt" "$src/PhoneShareVault.kt" scripts/tests/PhoneTransferTest.kt -d "$work/classes"
java -Djava.awt.headless=true -cp "$lib/*:$work/classes" com.openmausbot.android.feature.flutter.PhoneTransferTestKt
if [[ "$(uname)" == Darwin ]]; then
  swiftc -module-cache-path "$work/modules" macos_host/macos/Runner/MozeOutbox.swift \
    scripts/tests/MozeOutboxTest.swift -o "$work/outbox"
  "$work/outbox" "$work"
else
  echo "SKIP Swift CryptoKit / Security integration (macOS required)"
fi
