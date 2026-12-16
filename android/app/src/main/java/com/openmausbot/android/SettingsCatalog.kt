package com.openmausbot.android

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * The native Settings entry catalog — the single contract between the shell and
 * the settings data.
 *
 * Everything the root page draws (rows, grouping, order, icons, i18n keys and
 * where a row leads) lives in [rows] / [groups] / [advancedBlock]. The layout
 * code in [SettingsActivity] only walks this list, so a later update can add a
 * row, reorder the groups or move a row from native to the embedded web host
 * without touching layout code:
 *
 *  - add a row here (and its `settings_row_*` strings) → it appears;
 *  - drop `assets/settings-catalog.json` with the same shape → it overrides
 *    this built-in catalog when `contractVersion >= CONTRACT_VERSION`;
 *  - an unknown `target.kind` falls back to the embedded web host instead of
 *    dead-ending.
 *
 * Keep [CONTRACT_VERSION] in step with the shape below. Bump it when a field
 * changes meaning, not when a row is added.
 */
object SettingsCatalog {

    /** Shape version of the catalog contract (serialised as `contractVersion` and `version`). */
    const val CONTRACT_VERSION = 1

    /** Optional asset that can override the built-in catalog. */
    const val ASSET_FILE = "settings-catalog.json"

    enum class TargetKind {
        /** A native page rendered by SettingsActivity/SettingsNativePages. */
        NATIVE,

        /** The matching web settings page, opened in the embedded WebView host. */
        WEB,

        /** A native route without a row page (kept for future deep links). */
        ROUTE,

        /** A root-level switch block (advanced mode). */
        TOGGLE,
    }

    data class Group(
        val id: String,
        val titleKey: String,
        val order: Int,
    )

    /**
     * One row of the root list.
     *
     * @param titleKey Android string resource name (stable i18n key, looked up
     *   at runtime — later rows only need a new string, never new layout code).
     * @param subtitleKey optional static subtitle string resource name.
     * @param dynamicSubtitle one of [DYNAMIC_*]; the shell fills the subtitle
     *   from live state instead of a string resource.
     * @param icon stable icon key, mapped by [SettingsIcons].
     * @param page native page id ([TargetKind.NATIVE]) or web settings page id
     *   ([TargetKind.WEB]) exactly as the web app renders it.
     */
    data class Row(
        val id: String,
        val groupId: String,
        val titleKey: String,
        val subtitleKey: String? = null,
        val dynamicSubtitle: String? = null,
        val icon: String = "row",
        val kind: TargetKind = TargetKind.WEB,
        val page: String? = null,
        val order: Int = 0,
        val requiresAdvanced: Boolean = false,
        /** Identity-coloured leading tile instead of an icon (workspace/account/app). */
        val identity: Boolean = false,
    )

    data class ToggleBlock(
        val id: String,
        val titleKey: String,
        val subtitleKey: String,
        val icon: String,
    )

    const val DYNAMIC_PLACE_STATUS = "place-status"
    const val DYNAMIC_ACCOUNT = "account"
    const val DYNAMIC_APP = "app"

    // ------------------------------------------------------------- built-ins

    val groups: List<Group> = listOf(
        Group("place", "settings_group_place", 10),
        Group("account", "settings_group_account", 20),
        Group("app", "settings_group_app", 30),
    )

    /**
     * Mirrors the web app's root settings list 1:1 (labels, order and grouping),
     * verified against SettingsModal in the shipped bundle:
     * place group = overview, devices, ai, vault, usage, transfer, features;
     * account group = account, plan; app group = app, appearance.
     */
    val rows: List<Row> = listOf(
        Row("overview", "place", "settings_row_this_device", dynamicSubtitle = DYNAMIC_PLACE_STATUS, icon = "identity", kind = TargetKind.NATIVE, page = "overview", order = 10, identity = true),
        Row("devices", "place", "settings_row_devices", icon = "devices", kind = TargetKind.NATIVE, page = "devices", order = 20),
        Row("ai", "place", "settings_row_ai", icon = "ai", kind = TargetKind.NATIVE, page = "ai", order = 30),
        Row("vault", "place", "settings_row_vault", icon = "vault", kind = TargetKind.NATIVE, page = "vault", order = 40),
        Row("usage", "place", "settings_row_spending", icon = "spending", kind = TargetKind.NATIVE, page = "usage", order = 50),
        Row("transfer", "place", "settings_row_import_export", icon = "transfer", kind = TargetKind.NATIVE, page = "transfer", order = 60),
        Row("features", "place", "settings_row_features", icon = "features", kind = TargetKind.NATIVE, page = "features", order = 70),
        Row("account", "account", "settings_row_account", dynamicSubtitle = DYNAMIC_ACCOUNT, icon = "account", kind = TargetKind.NATIVE, page = "account", order = 10, identity = true),
        Row("plan", "account", "settings_row_plan", icon = "plan", kind = TargetKind.NATIVE, page = "plan", order = 20),
        Row("app", "app", "settings_row_app", dynamicSubtitle = DYNAMIC_APP, icon = "app", kind = TargetKind.NATIVE, page = "app", order = 10, identity = true),
        Row("appearance", "app", "settings_row_appearance", icon = "appearance", kind = TargetKind.NATIVE, page = "appearance", order = 20),
    )

    /** The advanced-mode block under the three groups, as the web root shows it. */
    val advancedBlock: ToggleBlock = ToggleBlock(
        id = "advanced-mode",
        titleKey = "settings_advanced_mode_title",
        subtitleKey = "settings_advanced_mode_subtitle",
        icon = "advanced",
    )

    fun group(id: String?): Group? = groups.firstOrNull { it.id == id }

    fun row(id: String?): Row? = rows.firstOrNull { it.id == id }

    /** Rows for a group, in order, with advanced rows filtered when the switch is off. */
    fun visibleRows(advanced: Boolean): List<Row> =
        rows.filter { advanced || !it.requiresAdvanced }.sortedBy { it.order }

    fun rowsForGroup(groupId: String, advanced: Boolean): List<Row> =
        visibleRows(advanced).filter { it.groupId == groupId }

    // -------------------------------------------------------------- contract

    /** The serialisable contract, used by diagnostics and as the JSON-file template. */
    fun toJson(): JSONObject = JSONObject().apply {
        put("contractVersion", CONTRACT_VERSION)
        // Alias so tooling that only knows a plain `version` field can read the
        // same number; `contractVersion` stays authoritative on parse.
        put("version", CONTRACT_VERSION)
        put("generatedBy", "SettingsCatalog.kt")
        put("advancedBlock", advancedBlock.toJson())
        put("groups", JSONArray().apply { groups.sortedBy { it.order }.forEach { put(it.toJson()) } })
        put("rows", JSONArray().apply { rows.sortedBy { it.order }.forEach { put(it.toJson()) } })
    }

    private fun Group.toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("titleKey", titleKey)
        put("order", order)
    }

    private fun Row.toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("groupId", groupId)
        put("titleKey", titleKey)
        if (subtitleKey != null) put("subtitleKey", subtitleKey)
        if (dynamicSubtitle != null) put("dynamicSubtitle", dynamicSubtitle)
        put("icon", icon)
        put("order", order)
        if (requiresAdvanced) put("requiresAdvanced", true)
        if (identity) put("identity", true)
        put("target", JSONObject().apply {
            put("kind", kind.name.lowercase())
            if (page != null) put("page", page)
        })
    }

    private fun ToggleBlock.toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("titleKey", titleKey)
        put("subtitleKey", subtitleKey)
        put("icon", icon)
        put("target", JSONObject().put("kind", "toggle"))
    }

    /**
     * The catalog the shell draws. The built-in table is authoritative; an
     * `assets/settings-catalog.json` override is honoured only when it parses,
     * declares `contractVersion >= CONTRACT_VERSION`, and every row resolves.
     * A malformed override fails closed (built-ins stay), never blank.
     */
    fun resolved(context: Context): Snapshot {
        val builtIn = Snapshot(CONTRACT_VERSION, groups, visibleRows(advanced = true), advancedBlock, fromAsset = false)
        return try {
            val raw = context.assets.open(ASSET_FILE).bufferedReader().use { it.readText() }
            return parseOverride(raw, context) ?: builtIn
        } catch (_: Throwable) {
            builtIn
        }
    }

    data class Snapshot(
        val contractVersion: Int,
        val groups: List<Group>,
        val rows: List<Row>,
        val advancedBlock: ToggleBlock,
        val fromAsset: Boolean,
    )

    private fun parseOverride(raw: String, context: Context): Snapshot? = try {
        val json = JSONObject(raw)
        val version = if (json.has("contractVersion")) {
            json.optInt("contractVersion", -1)
        } else {
            json.optInt("version", -1)
        }
        if (version < CONTRACT_VERSION) return null
        val groupArray = json.optJSONArray("groups") ?: return null
        val parsedGroups = buildList {
            for (i in 0 until groupArray.length()) {
                val item = groupArray.optJSONObject(i) ?: return null
                val id = item.optString("id").ifBlank { return null }
                val titleKey = item.optString("titleKey").ifBlank { "settings_group_$id" }
                add(Group(id, titleKey, item.optInt("order", 0)))
            }
        }
        if (parsedGroups.isEmpty()) return null
        val rowArray = json.optJSONArray("rows") ?: return null
        val parsedRows = buildList {
            for (i in 0 until rowArray.length()) {
                val item = rowArray.optJSONObject(i) ?: return null
                val id = item.optString("id").ifBlank { return null }
                val target = item.optJSONObject("target") ?: JSONObject()
                val kind = when (target.optString("kind").lowercase()) {
                    "native" -> TargetKind.NATIVE
                    "web" -> TargetKind.WEB
                    "route" -> TargetKind.ROUTE
                    "toggle" -> TargetKind.TOGGLE
                    else -> TargetKind.WEB
                }
                add(
                    Row(
                        id = id,
                        groupId = item.optString("groupId", parsedGroups.first().id),
                        titleKey = item.optString("titleKey", "settings_row_$id"),
                        subtitleKey = item.optString("subtitleKey").ifBlank { null },
                        dynamicSubtitle = item.optString("dynamicSubtitle").ifBlank { null },
                        icon = item.optString("icon", "row"),
                        kind = kind,
                        page = target.optString("page").ifBlank { null },
                        order = item.optInt("order", 0),
                        requiresAdvanced = item.optBoolean("requiresAdvanced", false),
                        identity = item.optBoolean("identity", false),
                    ),
                )
            }
        }
        if (parsedRows.isEmpty()) return null
        val blockJson = json.optJSONObject("advancedBlock")
        val block = if (blockJson != null) {
            ToggleBlock(
                id = blockJson.optString("id", "advanced-mode"),
                titleKey = blockJson.optString("titleKey", "settings_advanced_mode_title"),
                subtitleKey = blockJson.optString("subtitleKey", "settings_advanced_mode_subtitle"),
                icon = blockJson.optString("icon", "advanced"),
            )
        } else {
            advancedBlock
        }
        Snapshot(version, parsedGroups, parsedRows, block, fromAsset = true)
    } catch (_: Throwable) {
        null
    }
}

/** Icon key -> drawable map, kept in one place so catalog rows never name resources directly. */
object SettingsIcons {
    private val map: Map<String, Int> = mapOf(
        "devices" to R.drawable.ic_settings_devices,
        "ai" to R.drawable.ic_settings_ai,
        "vault" to R.drawable.ic_settings_vault,
        "spending" to R.drawable.ic_settings_spending,
        "transfer" to R.drawable.ic_settings_transfer,
        "features" to R.drawable.ic_settings_features,
        "plan" to R.drawable.ic_settings_plan,
        "appearance" to R.drawable.ic_settings_appearance,
        "advanced" to R.drawable.ic_settings_advanced,
        "row" to R.drawable.ic_settings_advanced,
    )

    fun drawable(key: String?): Int = map[key] ?: R.drawable.ic_settings_advanced
}
