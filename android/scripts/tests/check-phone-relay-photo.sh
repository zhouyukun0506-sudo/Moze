#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
source_file=app/src/main/java/com/openmausbot/android/feature/flutter/PhoneRelayPhoto.kt
python3 - "$source_file" "$work/PhonePhotoReview.kt" <<'PY'
import sys,pathlib
src=pathlib.Path(sys.argv[1]).read_text()
start=src.index('internal class PhonePhotoReview')
end=src.index('/** Called after',start)
pathlib.Path(sys.argv[2]).write_text(
  'package com.openmausbot.android.feature.flutter\nimport java.util.Base64\nimport java.util.UUID\n'+src[start:end])
PY
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)" \
  "$work/PhonePhotoReview.kt" scripts/tests/PhoneRelayPhotoTest.kt -d "$work/classes"
java -Djava.awt.headless=true -cp "$lib/*:$work/classes" com.openmausbot.android.feature.flutter.PhoneRelayPhotoTestKt
