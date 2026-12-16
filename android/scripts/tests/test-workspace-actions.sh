#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
dist="${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists"
lib="$(find "$dist" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
java="${JAVA_HOME:-$(/usr/libexec/java_home -v 21)}/bin/java"
"$java" -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)" \
  app/src/main/java/com/openmausbot/android/feature/files/WorkspaceFileActions.kt \
  scripts/tests/WorkspaceFileActionsTest.kt -d "$work"
"$java" -cp "$lib/*:$work" com.openmausbot.android.feature.files.WorkspaceFileActionsTestKt
