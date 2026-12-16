#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
cache="${GRADLE_USER_HOME:-$HOME/.gradle}/caches/modules-2/files-2.1"
last_jar() { find "$cache/$1/$2" -name "$3" -print | sort -V | tail -1; }
stdlib="$(last_jar org.jetbrains.kotlin kotlin-stdlib 'kotlin-stdlib-2*.jar')"
coros="$(last_jar org.jetbrains.kotlinx kotlinx-coroutines-core-jvm 'kotlinx-coroutines-core-jvm-*.jar')"
compiler="$(last_jar org.jetbrains.kotlin kotlin-compiler-embeddable 'kotlin-compiler-embeddable-*.jar')"
reflect="$(last_jar org.jetbrains.kotlin kotlin-reflect 'kotlin-reflect-*.jar')"
script="$(last_jar org.jetbrains.kotlin kotlin-script-runtime 'kotlin-script-runtime-*.jar')"
anno="$(last_jar org.jetbrains annotations 'annotations-*.jar')"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
java -cp "$compiler:$stdlib:$coros:$reflect:$script:$anno" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -cp "$stdlib:$coros:$anno" -d "$work/out" \
  app/src/main/java/com/openmausbot/android/core/state/StateStore.kt scripts/tests/WorkspaceGenerationTest.kt
java -cp "$work/out:$stdlib:$coros" WorkspaceGenerationTestKt
