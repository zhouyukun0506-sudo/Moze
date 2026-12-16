package com.openmausbot.android

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Durable storage for Intelligence UI widgets and their saved state, under
 * `<dataDir>/widgets/`.
 *
 * Two file families live side by side:
 *   - `<widgetId>.json`        — full widget payloads registered through the
 *                                `android_intelligence_ui` MCP tool; a chat
 *                                message that only carries
 *                                `{"widgetId": "..."}` resolves its payload
 *                                here through `widget.get`.
 *   - `state-<key>.json`       — interactive state saved by the widget runtime
 *                                through `widget.saveState`, restored by
 *                                `widget.getState` (quizzes, sliders, scores).
 *
 * Keys are sanitized to `[A-Za-z0-9_-]` and writes are atomic (`.tmp` rename),
 * because both the bridge threads and the device-bridge IO pool touch them.
 */
class WidgetStore(private val context: android.content.Context) {

    val dir: File get() = File(AppEnv(context).dataDir, "widgets")

    private fun safeKey(raw: String, prefix: String = ""): String {
        val key = raw.replace(Regex("[^A-Za-z0-9_-]"), "").take(80)
        if (key.isBlank()) throw IllegalArgumentException("Invalid widget key.")
        return prefix + key
    }

    private fun fileFor(key: String, prefix: String = ""): File = File(dir, "${safeKey(key, prefix)}.json")

    /** Full payload stored by the MCP tool, or null when the id is unknown. */
    fun get(widgetId: String): JSONObject? {
        val file = fileFor(widgetId)
        if (!file.isFile) return null
        return try {
            JSONObject(file.readText())
        } catch (_: Throwable) {
            null
        }
    }

    /** Registers a full widget payload under a fresh `w-<ts>-<rand>` id. */
    fun put(title: String, kind: String, payload: JSONObject): JSONObject {
        dir.mkdirs()
        val id = "w-" + java.lang.Long.toString(System.currentTimeMillis(), 36) +
            "-" + (0 until 4).joinToString("") { "%02x".format((0..255).random()) }
        val record = JSONObject(payload.toString()).apply {
            put("widgetId", id)
            put("title", title)
            put("kind", kind)
            put("createdAt", System.currentTimeMillis())
        }
        atomicWrite(fileFor(id), record)
        return record
    }

    /** Saves interactive widget state; returns the state echo. */
    fun saveState(key: String, state: JSONObject): JSONObject {
        dir.mkdirs()
        atomicWrite(fileFor(key, "state-"), state)
        return state
    }

    fun getState(key: String): JSONObject {
        val file = fileFor(key, "state-")
        if (!file.isFile) return JSONObject()
        return try {
            JSONObject(file.readText())
        } catch (_: Throwable) {
            JSONObject()
        }
    }

    /** Lists registered widget payloads (newest first). */
    fun list(): JSONArray {
        val out = JSONArray()
        dir.mkdirs()
        dir.listFiles { file -> file.isFile && file.name.endsWith(".json") && file.name.startsWith("w-") }
            ?.sortedByDescending { it.lastModified() }
            ?.take(100)
            ?.forEach { file ->
                try {
                    val json = JSONObject(file.readText())
                    out.put(JSONObject().apply {
                        put("widgetId", json.optString("widgetId", file.name.removeSuffix(".json")))
                        put("title", json.optString("title"))
                        put("kind", json.optString("kind"))
                        put("createdAt", json.optLong("createdAt", file.lastModified()))
                        put("bytes", file.length())
                    })
                } catch (_: Throwable) {
                }
            }
        return out
    }

    private fun atomicWrite(target: File, value: JSONObject) {
        val temp = File(target.parentFile, "${target.name}.tmp")
        temp.writeText(value.toString())
        if (!temp.renameTo(target)) {
            target.delete()
            temp.renameTo(target)
        }
    }
}
