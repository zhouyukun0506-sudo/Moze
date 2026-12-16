package com.openmausbot.android

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * The identities, modes and persistence model for the free-window workspace
 * ("全景虚拟屏" / panoramic free windows).
 *
 * A workspace is a pannable canvas that holds up to four live panels. The chat
 * panel is always the live app WebView; the other ids name the native surfaces
 * that can be promoted into a panel. A layout is stored in *viewport fractions*
 * rather than pixels so a phone portrait layout, a tablet layout and a
 * foldable's half-open layout all restore sensibly when the window is resized.
 */
object WorkspacePanels {
    const val CHAT = "chat"
    const val SETTINGS = "settings"
    const val INBOX = "inbox"
    const val FILES = "files"
    const val BROWSER = "browser"

    /** Display order in the add-panel sheet. */
    val ORDER = listOf(CHAT, SETTINGS, INBOX, FILES, BROWSER)

    /**
     * Four live windows is the ColorOS 16 ceiling; the chat panel counts as
     * one of them. The canvas itself stays pannable so four windows are not a
     * hard limit on the number of places a person can put them.
     */
    const val MAX_PANELS = 4

    fun isPanel(id: String): Boolean = id in ORDER
}

/** The two interaction modes the toolbar and the four-finger pinch toggle. */
enum class WorkspaceMode { FLOATING, SPLIT }

/** The split arrangements offered by the layout menu. */
enum class WorkspaceSplit { MAIN_SIDE, HALF, NINETY_TEN, STACKED }

/** One panel in viewport fractions. Values may be negative or exceed 1 when a window is parked off-screen. */
data class StoredPanel(
    val id: String,
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
)

/** A whole workspace: panel frames, mode, mode arrangement and the canvas pan offset. */
data class StoredLayout(
    val panels: List<StoredPanel>,
    val mode: WorkspaceMode,
    val split: WorkspaceSplit?,
    val panX: Float,
    val panY: Float,
    val maximized: String?,
)

/**
 * Persists the auto-restored workspace and a small library of named layouts.
 *
 * Everything lives in one SharedPreferences string so a save is a single
 * atomic write. The auto layout is rewritten whenever the workspace closes or a
 * panel moves, so "reopen the workspace" always restores the last arrangement;
 * named layouts are what the save button and the layout library work with.
 */
class WorkspaceLayoutStore(context: Context) {

    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // ------------------------------------------------------------------ auto

    fun auto(): StoredLayout? = readLayout(prefs.getString(KEY_AUTO, null))

    fun saveAuto(layout: StoredLayout) {
        prefs.edit().putString(KEY_AUTO, writeLayout(layout).toString()).apply()
    }

    fun clearAuto() {
        prefs.edit().remove(KEY_AUTO).apply()
    }

    // ----------------------------------------------------------------- named

    fun named(): List<Pair<String, StoredLayout>> {
        val raw = prefs.getString(KEY_NAMED, null) ?: return emptyList()
        return try {
            val array = JSONArray(raw)
            buildList {
                for (index in 0 until array.length()) {
                    val entry = array.optJSONObject(index) ?: continue
                    val name = entry.optString("name").trim()
                    if (name.isEmpty()) continue
                    val layout = readLayout(entry.optJSONObject("layout")) ?: continue
                    add(name to layout)
                }
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    /**
     * Saves (or replaces) a named layout. Returns false when the name is blank;
     * the library keeps at most [MAX_NAMED] entries, evicting the oldest save
     * so a person can keep saving without managing a list.
     */
    fun saveNamed(name: String, layout: StoredLayout): Boolean {
        val clean = name.trim().take(40)
        if (clean.isEmpty()) return false
        val existing = named().toMutableList()
        val replaced = existing.indexOfFirst { it.first.equals(clean, ignoreCase = true) }
        if (replaced >= 0) existing[replaced] = clean to layout else existing.add(clean to layout)
        while (existing.size > MAX_NAMED) existing.removeAt(0)
        val array = JSONArray()
        existing.forEach { (label, value) ->
            array.put(
                JSONObject().apply {
                    put("name", label)
                    put("layout", writeLayout(value))
                },
            )
        }
        prefs.edit().putString(KEY_NAMED, array.toString()).apply()
        return true
    }

    fun deleteNamed(name: String) {
        val remaining = named().filterNot { it.first.equals(name, ignoreCase = true) }
        if (remaining.isEmpty()) {
            prefs.edit().remove(KEY_NAMED).apply()
            return
        }
        val array = JSONArray()
        remaining.forEach { (label, value) ->
            array.put(
                JSONObject().apply {
                    put("name", label)
                    put("layout", writeLayout(value))
                },
            )
        }
        prefs.edit().putString(KEY_NAMED, array.toString()).apply()
    }

    // ------------------------------------------------------------------ json

    private fun readLayout(raw: String?): StoredLayout? = try {
        if (raw.isNullOrBlank()) null else readLayout(JSONObject(raw))
    } catch (_: Throwable) {
        null
    }

    private fun readLayout(json: JSONObject?): StoredLayout? {
        json ?: return null
        val panelsJson = json.optJSONArray("panels") ?: return null
        val panels = ArrayList<StoredPanel>()
        for (index in 0 until panelsJson.length()) {
            val panel = panelsJson.optJSONObject(index) ?: continue
            val id = panel.optString("id").trim()
            if (!WorkspacePanels.isPanel(id)) continue
            panels.add(
                StoredPanel(
                    id = id,
                    x = panel.optDouble("x", 0.0).toFloat(),
                    y = panel.optDouble("y", 0.0).toFloat(),
                    w = panel.optDouble("w", 0.6).toFloat(),
                    h = panel.optDouble("h", 0.8).toFloat(),
                ),
            )
        }
        if (panels.isEmpty()) return null
        val mode = when (json.optString("mode")) {
            "split" -> WorkspaceMode.SPLIT
            else -> WorkspaceMode.FLOATING
        }
        val split = when (json.optString("split")) {
            "main_side" -> WorkspaceSplit.MAIN_SIDE
            "half" -> WorkspaceSplit.HALF
            "ninety_ten" -> WorkspaceSplit.NINETY_TEN
            "stacked" -> WorkspaceSplit.STACKED
            else -> null
        }
        val maximized = json.optString("maximized").trim().takeIf { it.isNotEmpty() && WorkspacePanels.isPanel(it) }
        return StoredLayout(
            panels = panels,
            mode = mode,
            split = split,
            panX = json.optDouble("panX", 0.0).toFloat(),
            panY = json.optDouble("panY", 0.0).toFloat(),
            maximized = maximized,
        )
    }

    private fun writeLayout(layout: StoredLayout): JSONObject = JSONObject().apply {
        put("mode", if (layout.mode == WorkspaceMode.SPLIT) "split" else "floating")
        layout.split?.let {
            put(
                "split",
                when (it) {
                    WorkspaceSplit.MAIN_SIDE -> "main_side"
                    WorkspaceSplit.HALF -> "half"
                    WorkspaceSplit.NINETY_TEN -> "ninety_ten"
                    WorkspaceSplit.STACKED -> "stacked"
                },
            )
        }
        put("panX", layout.panX.toDouble())
        put("panY", layout.panY.toDouble())
        layout.maximized?.let { put("maximized", it) }
        put(
            "panels",
            JSONArray().apply {
                layout.panels.forEach { panel ->
                    put(
                        JSONObject().apply {
                            put("id", panel.id)
                            put("x", panel.x.toDouble())
                            put("y", panel.y.toDouble())
                            put("w", panel.w.toDouble())
                            put("h", panel.h.toDouble())
                        },
                    )
                }
            },
        )
    }

    private companion object {
        const val PREFS = "omb_workspace_layouts"
        const val KEY_AUTO = "auto"
        const val KEY_NAMED = "named"
        const val MAX_NAMED = 5
    }
}
