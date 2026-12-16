package com.openmausbot.android.feature.flutter

import android.content.Context
import com.openmausbot.android.SettingsApi
import com.openmausbot.android.SurfacesApi
import org.json.JSONArray
import org.json.JSONObject

/**
 * The reads and writes behind Flutter's bot/room editors.
 *
 * Every value comes from the same `GET /api/bots` and `GET /api/instances`
 * payloads the web app renders, and every write posts the editor's fields
 * unchanged. The server validates them: dropping an unknown key here would let
 * the UI report a save that the server never made.
 */
internal object NativeBridges {

    private const val BOTS_PATH = "/api/bots?messages=0"
    private const val PATCH_TIMEOUT_MS = 20_000

    /** The runtime fields a chat thread carries while it is running or archived. */
    data class LiveThreadState(val busySince: Long?, val activity: String, val archived: Boolean)

    // ------------------------------------------------------------------ bots

    fun botEditData(context: Context, botId: String): Map<String, Any?> {
        if (botId.isBlank()) throw BridgeFailure("bot_edit_load_failed", "No bot was chosen to edit.")
        val bot = botIn(fleet(context, "bot_edit_load_failed"), botId)
            ?: throw BridgeFailure("bot_edit_load_failed", "This bot no longer exists.", 404)
        return mapOf(
            "id" to bot.optString("id"),
            "name" to bot.optString("name"),
            "title" to bot.optString("title"),
            "description" to bot.optString("description"),
            "soul" to bot.optString("soul"),
            "color" to bot.optString("color"),
            "mascotBody" to plain(bot.opt("mascotBody")),
            "mascotExpression" to plain(bot.opt("mascotExpression")),
            "mascotFaceColor" to plain(bot.opt("mascotFaceColor")),
            "mascotBodyColor" to plain(bot.opt("mascotBodyColor")),
            "mascotMaterial" to plain(bot.opt("mascotMaterial")),
            "avatarUrl" to plain(bot.opt("avatarUrl")),
            "avatarCrop" to plain(bot.opt("avatarCrop")),
            "avatarZoom" to plain(bot.opt("avatarZoom")),
            "avatarFocusX" to plain(bot.opt("avatarFocusX")),
            "avatarFocusY" to plain(bot.opt("avatarFocusY")),
            "modelSelection" to (plain(bot.optJSONObject("modelSelection")) ?: emptyMap<String, Any?>()),
            "defaultBot" to defaultBot(bot),
            "sidebarHidden" to bot.optBoolean("sidebarHidden", false),
            // A bot whose main chat the server has not resolved yet falls back
            // to its active thread; that is the same target for a model edit.
            "mainThreadId" to bot.optString("mainThreadId").ifBlank { bot.optString("threadId") },
        )
    }

    fun modelCatalog(context: Context): Map<String, Any?> {
        val result = SettingsApi.call(context, "GET", "/api/instances")
        if (!result.ok) {
            throw BridgeFailure(
                "bot_models_load_failed",
                result.error ?: "Models could not be loaded (HTTP ${result.code}).",
                result.code,
            )
        }
        val root = parseObject(result.body)
            ?: throw BridgeFailure("bot_models_load_failed", "The server sent a model catalog this app could not read.", result.code)
        val instances = ArrayList<Map<String, Any?>>()
        val array = root.optJSONArray("instances") ?: JSONArray()
        for (index in 0 until array.length()) {
            val instance = array.optJSONObject(index) ?: continue
            val instanceId = instance.optString("instanceId").ifBlank { instance.optString("id") }
            if (instanceId.isBlank()) continue
            val models = ArrayList<Map<String, Any?>>()
            val options = instance.optJSONObject("models")?.optJSONArray("options") ?: JSONArray()
            for (modelIndex in 0 until options.length()) {
                val model = options.optJSONObject(modelIndex) ?: continue
                val id = model.optString("id")
                if (id.isBlank()) continue
                models.add(mapOf("id" to id, "label" to model.optString("label").ifBlank { id }))
            }
            val effortLevels = ArrayList<String>()
            instance.optJSONObject("capabilities")?.optJSONArray("effortLevels")?.let { levels ->
                for (levelIndex in 0 until levels.length()) {
                    levels.optString(levelIndex).takeIf { it.isNotBlank() }?.let(effortLevels::add)
                }
            }
            val state = instance.optJSONObject("snapshot")?.optString("state").orEmpty()
            instances.add(
                mapOf(
                    "instanceId" to instanceId,
                    "displayName" to instance.optString("displayName").ifBlank {
                        instance.optString("label").ifBlank { instance.optString("driverKind").ifBlank { instanceId } }
                    },
                    "available" to (state == "available"),
                    "models" to models,
                    "effortLevels" to effortLevels,
                ),
            )
        }
        return mapOf("instances" to instances)
    }

    fun patchBotDetails(context: Context, botId: String, fields: Map<String, Any?>): Boolean {
        if (botId.isBlank()) throw BridgeFailure("bot_save_failed", "No bot was chosen to save.")
        val body = JSONObject()
        fields.forEach { (key, value) -> body.put(key, wire(value)) }
        val result = SettingsApi.call(context, "PATCH", "/api/bots/$botId", body.toString(), PATCH_TIMEOUT_MS)
        if (!result.ok) {
            throw BridgeFailure(
                "bot_save_failed",
                result.error ?: "The bot could not be saved (HTTP ${result.code}).",
                result.code,
            )
        }
        return true
    }

    fun setBotSidebarHidden(context: Context, botId: String, hidden: Boolean): Boolean =
        patchBotDetails(context, botId, mapOf("sidebarHidden" to hidden))

    fun hiddenBots(context: Context): List<Map<String, Any?>> {
        val fleet = fleet(context, "hidden_bots_load_failed")
        val array = fleet.optJSONArray("bots") ?: return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        for (index in 0 until array.length()) {
            val bot = array.optJSONObject(index) ?: continue
            if (!bot.optBoolean("sidebarHidden", false) && !bot.optBoolean("hidden", false)) continue
            out.add(
                mapOf(
                    "id" to bot.optString("id"),
                    "name" to bot.optString("name"),
                    "description" to bot.optString("description"),
                    "defaultBot" to defaultBot(bot),
                    "sidebarHidden" to bot.optBoolean("sidebarHidden", false),
                    "color" to bot.optString("color"),
                    "mascotBody" to plain(bot.opt("mascotBody")),
                    "mascotExpression" to plain(bot.opt("mascotExpression")),
                    "mascotFaceColor" to plain(bot.opt("mascotFaceColor")),
                    "mascotBodyColor" to plain(bot.opt("mascotBodyColor")),
                    "mascotMaterial" to plain(bot.opt("mascotMaterial")),
                    "avatarUrl" to plain(bot.opt("avatarUrl")),
                    "avatarCrop" to plain(bot.opt("avatarCrop")),
                    "avatarZoom" to plain(bot.opt("avatarZoom")),
                    "avatarFocusX" to plain(bot.opt("avatarFocusX")),
                    "avatarFocusY" to plain(bot.opt("avatarFocusY")),
                ),
            )
        }
        return out
    }

    // ----------------------------------------------------------------- rooms

    fun updateRoom(context: Context, roomId: String, fields: Map<String, Any?>): Map<String, Any?> {
        if (roomId.isBlank()) throw BridgeFailure("room_update_failed", "No room was chosen to save.")
        val payload = JSONObject()
        fields.forEach { (key, value) -> payload.put(key, wire(value)) }
        val result = SurfacesApi.updateRoom(context, roomId, payload)
        if (!result.ok) {
            throw BridgeFailure(
                "room_update_failed",
                result.error ?: "The room could not be saved (HTTP ${result.code}).",
                result.code,
            )
        }
        // The web room page re-reads the shared snapshot after a save; do the
        // same so member names and any server-side normalisation are current.
        val fleet = runCatching { fleet(context, "room_update_failed") }.getOrNull()
        val group = fleet?.let { groupIn(it, roomId) } ?: result.body?.optJSONObject("group")
        if (group != null) {
            val names = if (fleet != null) botNames(fleet) else emptyMap()
            return roomMap(group, names)
        }
        val memberIds = stringList(fields["memberIds"])
        return mapOf(
            "id" to roomId,
            "name" to (fields["name"] as? String).orEmpty(),
            "description" to (fields["description"] as? String).orEmpty(),
            "memberIds" to memberIds,
            "memberNames" to memberIds,
        )
    }

    fun deleteRoom(context: Context, roomId: String): Boolean {
        if (roomId.isBlank()) throw BridgeFailure("room_delete_failed", "No room was chosen to delete.")
        val result = SurfacesApi.deleteRoom(context, roomId)
        if (!result.ok) {
            throw BridgeFailure(
                "room_delete_failed",
                result.error ?: "The room could not be deleted (HTTP ${result.code}).",
                result.code,
            )
        }
        return true
    }

    // ------------------------------------------------------------------ chat

    /**
     * `busySince`, `activity` and `archived` live on the task (or, for a room
     * turn, on the group), so they need one raw snapshot: the chat's typed
     * models do not carry the runtime start timestamp.
     */
    fun liveThreadState(context: Context, botId: String, groupId: String, threadId: String): LiveThreadState? {
        if (threadId.isBlank()) return null
        val fleet = fleet(context, "chat_load_failed")
        if (groupId.isNotBlank()) {
            val group = groupIn(fleet, groupId) ?: return null
            val task = taskIn(group.optJSONArray("tasks"), threadId) ?: return null
            val busySince = task.optLongOrNull("turnStartedAt")
                ?: group.optLongOrNull("turnStartedAt").takeIf { group.optString("threadId") == threadId }
            return LiveThreadState(
                busySince = busySince,
                activity = task.optString("activity"),
                archived = task.hasArchivedAt(),
            )
        }
        val bot = botIn(fleet, botId) ?: return null
        val task = taskIn(bot.optJSONArray("tasks"), threadId) ?: return null
        return LiveThreadState(
            busySince = task.optLongOrNull("turnStartedAt"),
            activity = task.optString("activity"),
            archived = task.hasArchivedAt(),
        )
    }

    // ---------------------------------------------------------------- helpers

    private fun fleet(context: Context, code: String): JSONObject {
        val result = SettingsApi.call(context, "GET", BOTS_PATH)
        if (!result.ok) {
            throw BridgeFailure(
                code,
                result.error ?: "The bot list could not be loaded (HTTP ${result.code}).",
                result.code,
            )
        }
        return parseObject(result.body)
            ?: throw BridgeFailure(code, "The server sent a bot list this app could not read.", result.code)
    }

    private fun parseObject(raw: String): JSONObject? = try {
        JSONObject(raw)
    } catch (_: Throwable) {
        null
    }

    private fun botIn(fleet: JSONObject, botId: String): JSONObject? {
        val array = fleet.optJSONArray("bots") ?: return null
        for (index in 0 until array.length()) {
            val bot = array.optJSONObject(index) ?: continue
            if (bot.optString("id") == botId) return bot
        }
        return null
    }

    private fun groupIn(fleet: JSONObject, groupId: String): JSONObject? {
        val array = fleet.optJSONArray("groups") ?: return null
        for (index in 0 until array.length()) {
            val group = array.optJSONObject(index) ?: continue
            if (group.optString("id") == groupId) return group
        }
        return null
    }

    private fun taskIn(tasks: JSONArray?, threadId: String): JSONObject? {
        if (tasks == null) return null
        for (index in 0 until tasks.length()) {
            val task = tasks.optJSONObject(index) ?: continue
            if (task.optString("threadId") == threadId) return task
        }
        return null
    }

    private fun botNames(fleet: JSONObject): Map<String, String> {
        val names = HashMap<String, String>()
        val array = fleet.optJSONArray("bots") ?: return names
        for (index in 0 until array.length()) {
            val bot = array.optJSONObject(index) ?: continue
            val id = bot.optString("id").ifBlank { continue }
            names[id] = bot.optString("name").ifBlank { id }
        }
        return names
    }

    private fun roomMap(group: JSONObject, names: Map<String, String>): Map<String, Any?> {
        val memberIds = stringList(group.optJSONArray("memberIds"))
        return mapOf(
            "id" to group.optString("id"),
            "name" to group.optString("name"),
            "description" to group.optString("description"),
            "memberIds" to memberIds,
            "memberNames" to memberIds.map { names[it] ?: it },
        )
    }

    private fun stringList(raw: Any?): List<String> = when (raw) {
        is JSONArray -> (0 until raw.length()).mapNotNull { index ->
            raw.optString(index).takeIf { it.isNotBlank() }
        }
        is Iterable<*> -> raw.mapNotNull { value -> value?.toString()?.takeIf { it.isNotBlank() } }
        is Array<*> -> raw.mapNotNull { value -> value?.toString()?.takeIf { it.isNotBlank() } }
        else -> emptyList()
    }

    private fun defaultBot(bot: JSONObject): Boolean = when (val mark = bot.opt("defaultBot")) {
        null, JSONObject.NULL -> false
        is Boolean -> mark
        is JSONObject -> true
        else -> false
    }

    private fun JSONObject.optLongOrNull(key: String): Long? =
        if (!has(key) || isNull(key)) null else optLong(key).takeIf { it > 0L }

    private fun JSONObject.hasArchivedAt(): Boolean = has("archivedAt") && !isNull("archivedAt")

    /** Flutter's standard-codec values (maps/lists) become the JSON the server parses. */
    private fun wire(value: Any?): Any = when (value) {
        null -> JSONObject.NULL
        is JSONObject, is JSONArray -> value
        is Map<*, *> -> JSONObject().apply {
            value.forEach { (key, item) -> put(key.toString(), wire(item)) }
        }
        is Iterable<*> -> JSONArray().apply { value.forEach { put(wire(it)) } }
        is Array<*> -> JSONArray().apply { value.forEach { put(wire(it)) } }
        is Boolean, is Number, is String -> value
        else -> value.toString()
    }

    /** `JSONObject` values as the maps/lists the method channel encodes. */
    private fun plain(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> value.keys().asSequence().associateWith { key -> plain(value.opt(key)) }
        is JSONArray -> (0 until value.length()).map { index -> plain(value.opt(index)) }
        is Number, is String, is Boolean -> value
        else -> value.toString()
    }
}

/** A bridge call the channel reports as a `PlatformException`. */
internal class BridgeFailure(
    val code: String,
    message: String,
    val status: Int = 0,
) : Exception(message) {
    fun details(): Map<String, Any?> = mapOf("status" to status)
}
