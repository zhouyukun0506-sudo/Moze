#!/usr/bin/env bash
# Type-checks the Android half of Settings → Tools and data → Terminal & CLI
# without running Gradle (which needs a writable ~/.gradle).
#
# It compiles the real CliCore/CliToolStore/CliTerminalEngine/ApkUpdate and the
# channel against the installed Android platform jar, the Flutter embedding jar
# and AndroidX Core, plus tiny stand-ins for the four app classes those files
# only touch as APIs (AppEnv and WorkspaceStore are the real sources).
set -euo pipefail
cd "$(dirname "$0")/../.."

ANDROID_SDK="${ANDROID_HOME:-$(sed -nE 's/^sdk\.dir=//p' local.properties)}"
ANDROID_SDK="${ANDROID_SDK:-$HOME/Library/Android/sdk}"
ANDROID_JAR="$(find "$ANDROID_SDK/platforms" -maxdepth 2 -name android.jar -print 2>/dev/null | sort -V | tail -1)"
test -f "$ANDROID_JAR" || { echo "No Android platform jar found under $ANDROID_SDK/platforms" >&2; exit 1; }

CACHES="${GRADLE_USER_HOME:-$HOME/.gradle}/caches"
FLUTTER_JAR="$(find "$CACHES/modules-2" -name 'flutter_embedding_debug-*.jar' -print 2>/dev/null | sort -V | tail -1)"
test -f "$FLUTTER_JAR" || { echo "No Flutter embedding jar found under $CACHES/modules-2" >&2; exit 1; }
CORE_JAR="$(find "$CACHES" -path '*core-1.13*' -name 'classes.jar' -print 2>/dev/null | head -1)"
test -f "$CORE_JAR" || { echo "No AndroidX Core classes.jar found under $CACHES" >&2; exit 1; }

# Prefer the project's own Kotlin compiler (2.3.x) from the Gradle cache: the
# compiler embedded in the Gradle distribution is older than the language
# features WorkspaceStore.kt already uses.
COMPILER="$(find "$CACHES/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-compiler-embeddable" -name 'kotlin-compiler-embeddable-*.jar' -print 2>/dev/null | sort -V | tail -1)"
STDLIB="$(find "$CACHES/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-stdlib" -name 'kotlin-stdlib-2*.jar' -print 2>/dev/null | sort -V | tail -1)"
if [[ -z "$COMPILER" || -z "$STDLIB" ]]; then
  version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
  lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
  test -d "$lib" || { echo "Run ./gradlew --version to prepare the wrapper" >&2; exit 1; }
  COMPILER_CP="$lib/*"
  STDLIB="$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit)"
else
  REFLECT="$(find "$CACHES/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-reflect" -name 'kotlin-reflect-*.jar' -print 2>/dev/null | sort -V | tail -1)"
  SCRIPT_RUNTIME="$(find "$CACHES/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-script-runtime" -name 'kotlin-script-runtime-*.jar' -print 2>/dev/null | sort -V | tail -1)"
  COROUTINES="$(find "$CACHES/modules-2/files-2.1/org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm" -name 'kotlinx-coroutines-core-jvm-*.jar' -print 2>/dev/null | sort -V | tail -1)"
  ANNOTATIONS="$(find "$CACHES/modules-2/files-2.1/org.jetbrains/annotations" -name 'annotations-*.jar' -print 2>/dev/null | sort -V | tail -1)"
  COMPILER_CP="$COMPILER:$STDLIB:$REFLECT:$SCRIPT_RUNTIME:$COROUTINES:$ANNOTATIONS"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/stubs" "$work/out"

cat > "$work/stubs/AppStubs.kt" <<'KT'
package com.openmausbot.android

import android.content.Context
import java.io.File

/** Stand-ins for generated/build-time classes the feature only reads. */
object BuildConfig {
    const val VERSION_NAME: String = "0.2.1+android.1"
    const val APPLICATION_ID: String = "app.moze.android"
    const val LOOPBACK_PORT: Int = 8801
}

object BackendClient {
    const val PORT: Int = 8801
}

object SkillSeeder {
    fun seedWorkspace(dir: File) {}
    fun seedHarnessSkills(homeDir: File) {}
    fun seedDataDirWorkspaces(dataDir: File) {}
}

object DiagnosticsExporter {
    const val AUTHORITY_SUFFIX: String = ".files"
    fun authority(context: Context): String = context.packageName + AUTHORITY_SUFFIX
}
KT
cat > "$work/stubs/EngineSetupBridge.kt" <<'KT'
package com.openmausbot.android.feature.flutter
object EngineSetupBridge {
    fun perform(context: android.content.Context, call: io.flutter.plugin.common.MethodCall) = emptyMap<String, Any>()
}
KT

java="${JAVA_HOME:-$(/usr/libexec/java_home -v 21 2>/dev/null || echo /usr/lib/jvm)}/bin/java"
"$java" -cp "$COMPILER_CP" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-reflect -no-stdlib \
  -classpath "$ANDROID_JAR:$FLUTTER_JAR:$CORE_JAR:$STDLIB" \
  -d "$work/out" \
  app/src/main/java/com/openmausbot/android/AppEnv.kt \
  app/src/main/java/com/openmausbot/android/WorkspaceStore.kt \
  app/src/main/java/com/openmausbot/android/WorkspacePublication.kt \
  app/src/main/java/com/openmausbot/android/feature/cli/InteractiveShell.kt \
  app/src/main/java/com/openmausbot/android/feature/cli/CliCore.kt \
  app/src/main/java/com/openmausbot/android/feature/cli/CliToolStore.kt \
  app/src/main/java/com/openmausbot/android/feature/cli/CliTerminalEngine.kt \
  app/src/main/java/com/openmausbot/android/feature/cli/ApkUpdate.kt \
  app/src/main/java/com/openmausbot/android/feature/flutter/MozeCliTerminalChannel.kt \
  "$work"/stubs/*.kt

echo "OK: Terminal & CLI Kotlin sources type-check against $ANDROID_JAR"
