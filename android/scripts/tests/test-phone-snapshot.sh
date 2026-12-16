#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib" || { echo "Prepare the Gradle wrapper first" >&2; exit 1; }
classes="$(mktemp -d)"
trap 'rm -rf "$classes"' EXIT
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit):$(find "$lib" -name 'gson-[0-9]*.jar' -print -quit)" \
  app/src/main/java/com/openmausbot/android/PhoneWorkspaceSnapshot.kt \
  scripts/tests/PhoneWorkspaceSnapshotTest.kt -d "$classes"
java -cp "$lib/*:$classes" com.openmausbot.android.PhoneWorkspaceSnapshotTestKt "$classes/fixture.json"
node --experimental-strip-types --input-type=module - "$classes/fixture.json" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createPhoneSnapshotStore } from '../upstream/companion/src/phone-workspace-snapshot.ts';
const wire = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const store = createPhoneSnapshotStore();
assert.equal(store.put('unpaired_subject', wire), null);
assert.equal(store.put('fixture_phone', wire).accepted, true);
assert.deepEqual(store.get('fixture_phone').rows, wire.rows);
assert.equal(store.put('fixture_phone', wire), null);
console.log('PASS Kotlin 100-row projection -> actual Companion TS parser/store, subject mismatch & replay blocked (host-side serialization)');
JS
