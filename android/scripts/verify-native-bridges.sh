#!/usr/bin/env bash
# Static wiring checks for the Flutter <-> native bridge methods.
#
# The Android module has no JVM unit-test source set, so this verifies the
# channel dispatch, the result/error keys Flutter reads and the workspace file
# guards without starting an emulator or touching app data. Compile separately:
#   ./gradlew :app:compileDebugKotlin -PskipDependencyChecks=true
# Pass --compile to run that here too.
set -euo pipefail
cd "$(dirname "$0")/.."

ACTIVITY=app/src/main/java/com/openmausbot/android/feature/flutter/FlutterHomeActivity.kt
BRIDGES=app/src/main/java/com/openmausbot/android/feature/flutter/NativeBridges.kt
WORKSPACE=app/src/main/java/com/openmausbot/android/WorkspaceStore.kt
MODELS=app/src/main/java/com/openmausbot/android/core/state/models/Models.kt
REPOSITORY=app/src/main/java/com/openmausbot/android/core/state/repositories/BotsRepository.kt
SURFACES=app/src/main/java/com/openmausbot/android/SurfacesApi.kt

fail=0
check() {
  local file=$1 pattern=$2 label=$3
  if ! grep -qE -- "$pattern" "$file"; then
    echo "MISSING: $label ($file)"
    fail=1
  fi
}

for method in \
  getBotEditData getBotModelCatalog patchBotDetails setBotSidebarHidden listHiddenBots \
  updateRoom deleteRoom renameWorkspaceFile deleteWorkspaceFile shareWorkspaceFile; do
  check "$ACTIVITY" "\"$method\"[[:space:]]*->" "channel method $method"
done

check "$ACTIVITY" '"humanized" to jsonValue\(message.humanized\)' "chat snapshot original reply"
check app/src/main/java/com/openmausbot/android/feature/chat/ChatModel.kt 'humanized = json.optJSONObject\("humanized"\)' "original reply parser"
check "$ACTIVITY" '"busySince"[[:space:]]*to' "chat snapshot busySince"
check "$ACTIVITY" '"activity"[[:space:]]*to' "chat snapshot activity"
check "$ACTIVITY" '"archived"[[:space:]]*to' "chat snapshot archived"
check "$ACTIVITY" '"archive",[[:space:]]*"unarchive"|"unarchive",[[:space:]]*"archive"|"archive"[[:space:]]*->|"unarchive"[[:space:]]*->' "thread archive actions"
check "$ACTIVITY" 'patchGroupThread|patchThread' "thread patch calls"

check "$BRIDGES" 'bot_edit_load_failed' "bot edit load error code"
check "$BRIDGES" 'bot_save_failed' "bot save error code"
check "$BRIDGES" 'room_update_failed' "room update error code"
check "$BRIDGES" 'room_delete_failed' "room delete error code"
check "$BRIDGES" '"instances" to' "model catalog shape"
check "$BRIDGES" '"available" to' "model catalog availability"
check "$BRIDGES" 'sidebarHidden' "hidden sidebar filter"

check "$WORKSPACE" 'fun countMessageFilesReferencing' "message reference scan helper"
check "$WORKSPACE" 'fun renameActiveFile' "workspace rename"
check "$WORKSPACE" 'fun deleteActiveFile' "workspace delete"
check "$WORKSPACE" 'file_exists' "existing target refusal"
check "$WORKSPACE" 'file_referenced' "referenced file refusal"
check "$WORKSPACE" 'TRANSCRIPT_SCAN_LIMIT' "bounded transcript scan"
check "$WORKSPACE" 'NOFOLLOW_LINKS' "regular-file only guard"

check "$MODELS" 'val soul: String' "BotSummary.soul"
check "$MODELS" 'val title: String' "BotSummary.title"
check "$MODELS" 'val defaultBot: Boolean' "BotSummary.defaultBot"
check "$MODELS" 'val sidebarHidden: Boolean' "BotSummary.sidebarHidden"
check "$REPOSITORY" 'soul = bot.optString\("soul"\)' "BotsRepository soul parse"
check "$REPOSITORY" 'defaultBot = defaultBot\(bot\)' "BotsRepository defaultBot parse"
check "$SURFACES" 'fun updateRoom' "SurfacesApi.updateRoom"

if [ "$fail" -ne 0 ]; then
  echo "Native bridge wiring check failed."
  exit 1
fi

echo "Native bridge wiring OK: 10 new channel methods + chat snapshot/thread actions."
echo "Compile: ./gradlew :app:compileDebugKotlin -PskipDependencyChecks=true"

if [ "${1:-}" = "--compile" ]; then
  ./gradlew :app:compileDebugKotlin -PskipDependencyChecks=true --console=plain
fi
