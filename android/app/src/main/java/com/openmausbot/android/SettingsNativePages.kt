package com.openmausbot.android

import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.Resource
import com.openmausbot.android.core.state.StateStore
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The native Settings detail pages (wave 3).
 *
 * Every page is built on the OmbUi design system: an [OmbScaffold] body
 * ([SettingsOmb.page]) of grouped cards and [OmbUi] rows, with the loading,
 * empty, error and retry states drawn by [SettingsOmb] / [OmbUiEmptyState].
 * Information architecture is the wave-2 page set plus the four rows that used
 * to open the embedded web host (Devices, Vault, Spending, Features) and the
 * "This app" additions (update check, notifications, accessibility, theme).
 *
 * Data rules:
 *  - shared domains come from [AppState] (`configFlow`, `botsFlow`, `usageFlow`,
 *    `harnessFlow`), never a per-page fetch;
 *  - settings-only domains come from [SettingsData]'s single cached stores;
 *  - mutations go through [SettingsApi] / [SettingsData] and invalidate the
 *    affected store and the matching AppState domain, exactly like the web
 *    settings page does.
 *
 * Web fallbacks that remain are explicit, documented [R.string] rows — see the
 * TODOs in this file — and each is one level away from an equivalent native
 * action, never the only way to do the thing.
 */
class SettingsNativePages(private val activity: SettingsActivity) {

    private val ui: OmbUi get() = activity.ombUi
    private val appPages = SettingsAppPages(activity)
    private val w5 = SettingsW5Pages(activity)

    // AI page transient state (search text, expanded provider groups).
    private var aiQuery: String = ""
    private var aiExpanded: MutableSet<ProviderGroup> = HashSet()
    private var aiSearchInstalled: Boolean = false
    private var providerDetail: SettingsApi.Engine? = null

    private enum class ProviderGroup { READY, SETUP, MISSING }

    private data class Provider(val engine: SettingsApi.Engine, val group: ProviderGroup, val status: String)

    private val providerOrder = listOf(
        "opencodeGo", "codex", "claude", "antigravity", "cursor", "kimi", "grok",
        "openaiCompat", "modelgo", "mistralVibe", "mistral", "cerebras", "groq",
    )

    fun build(page: String): View? = when (page) {
        "overview" -> overviewPage()
        "devices" -> devicesPage()
        "ai" -> aiPage()
        "provider" -> providerPage()
        "vault" -> vaultPage()
        "usage" -> usagePage()
        "features" -> featuresPage()
        "devices-add" -> w5.build(page)
        "provider-signin" -> w5.build(page)
        "vault-managers" -> w5.build(page)
        "usage-traces" -> w5.build(page)
        "usage-trace" -> w5.build(page)
        else -> appPages.build(page)
    }

    /** Called after every page push/pop so page-local transient state can reset. */
    fun onPageChanged(page: String) {
        if (page != "ai" && page != "provider") {
            aiExpanded = HashSet()
            aiQuery = ""
            if (aiSearchInstalled) {
                aiSearchInstalled = false
                activity.scaffold.hideSearch()
            }
        }
        w5.onPageChanged(page)
        appPages.onPageChanged(page)
    }

    // ---------------------------------------------------------------- overview

    private fun overviewPage(): View {
        val health = SettingsData.health
        activity.need(health, PAGE_OVERVIEW)
        activity.ensureAppState("config")
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            activity.need(health, PAGE_OVERVIEW, force = true)
        }
        val healthData = health.state.value
        val building = healthData.loading && healthData.data == null
        val status = HarnessStatusStore.read(activity)
        val phaseTone = when (status?.phase) {
            HarnessPhase.READY -> Tone.SUCCESS
            HarnessPhase.ERROR -> Tone.DANGER
            HarnessPhase.STOPPED -> Tone.WARNING
            else -> Tone.NEUTRAL
        }
        val phaseText = when (status?.phase) {
            HarnessPhase.READY -> activity.getString(R.string.settings_overview_phase_ready)
            HarnessPhase.ERROR -> activity.getString(R.string.settings_sub_needs_attention)
            HarnessPhase.STOPPED -> activity.getString(R.string.settings_overview_phase_stopped)
            else -> activity.getString(R.string.settings_overview_phase_unknown)
        }

        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_row_this_device),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        activity.getString(R.string.settings_overview_status),
                        phaseText,
                        phaseTone,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(ui, activity.getString(R.string.settings_overview_address), BackendClient.BASE, mono = true),
                    ui.rowDivider(),
                    if (building) {
                        SettingsOmb.infoRow(ui, activity.getString(R.string.settings_overview_server), activity.getString(R.string.settings_loading))
                    } else {
                        SettingsOmb.infoRow(ui, activity.getString(R.string.settings_overview_server), serverLine(healthData), mono = true)
                    },
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_overview_app),
                        "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                    ),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_overview_device),
                        "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL} · Android ${android.os.Build.VERSION.RELEASE}",
                    ),
                ),
            )
            if (healthData.error != null) {
                caption(healthData.error)
                raw(
                    SettingsOmb.empty(
                        ui,
                        OmbIllustration.ERROR,
                        activity.getString(R.string.settings_overview_health_down),
                        activity.getString(R.string.settings_error),
                        activity.getString(R.string.settings_check_again),
                        { activity.need(health, PAGE_OVERVIEW, force = true) },
                    ),
                )
            }

            section(
                activity.getString(R.string.settings_overview_storage),
                listOf<View>(
                    SettingsOmb.pathBlock(
                        ui,
                        activity.getString(R.string.settings_overview_workspace),
                        workspaceDir() ?: "-",
                        activity.getString(R.string.settings_overview_copy_workspace),
                    ) {
                        val path = workspaceDir() ?: return@pathBlock
                        if (activity.copyText(path)) activity.toast(activity.getString(R.string.settings_overview_copied))
                    },
                    ui.rowDivider(),
                    SettingsOmb.pathBlock(
                        ui,
                        activity.getString(R.string.settings_overview_data),
                        AppEnv(activity).dataDir.absolutePath,
                        null,
                    ),
                ),
            )

            raw(
                SettingsOmb.button(ui, activity.getString(R.string.settings_overview_restart), SettingsOmb.ButtonStyle.FILLED) {
                    activity.confirmRestartServer()
                },
            )
            raw(
                SettingsOmb.button(ui, activity.getString(R.string.settings_overview_app_settings), SettingsOmb.ButtonStyle.OUTLINED) {
                    activity.openSystemAppSettings()
                },
            )
            caption(activity.getString(R.string.settings_overview_note, BackendClient.PORT))
        }
    }

    private fun serverLine(resource: Resource<SettingsData.HealthInfo>): String {
        val data = resource.data ?: return activity.getString(R.string.settings_loading)
        return buildString {
            append(activity.getString(R.string.settings_overview_health_ok))
            if (data.version.isNotBlank()) append(" · v").append(data.version)
            if (data.pid > 0) append(" · pid ").append(data.pid)
            if (data.uptimeMs > 0) append(" · ").append(SettingsData.uptimeText(data.uptimeMs))
        }
    }

    private fun workspaceDir(): String? = try {
        WorkspaceStore(activity).active().dir.absolutePath
    } catch (_: Throwable) {
        null
    }

    // ----------------------------------------------------------------- devices

    private fun devicesPage(): View {
        val engines = SettingsData.engines
        val sessions = SettingsData.sessions
        val health = SettingsData.health
        activity.need(engines, PAGE_DEVICES)
        activity.need(sessions, PAGE_DEVICES)
        activity.need(health, PAGE_DEVICES)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(engines, sessions, health)
        }
        val engineData = engines.state.value
        val sessionData = sessions.state.value
        val healthData = health.state.value

        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_devices_this_device),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}",
                        "Android ${android.os.Build.VERSION.RELEASE} (SDK ${android.os.Build.VERSION.SDK_INT}) · ${workspaceName()}",
                        Tone.ACCENT,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(ui, activity.getString(R.string.settings_overview_address), BackendClient.BASE, mono = true),
                    ui.rowDivider(),
                    if (healthData.data == null && healthData.loading) {
                        SettingsOmb.infoRow(ui, activity.getString(R.string.settings_app_server_version), activity.getString(R.string.settings_loading))
                    } else {
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_app_server_version),
                            healthData.data?.version?.ifBlank { "-" } ?: activity.getString(R.string.settings_overview_health_down),
                            mono = true,
                        )
                    },
                ),
            )

            section(
                activity.getString(R.string.settings_devices_ports),
                listOf<View>(
                    SettingsOmb.infoRow(ui, activity.getString(R.string.settings_devices_server_port), "${BackendClient.PORT}"),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(ui, activity.getString(R.string.settings_devices_harness_port), harnessPort()),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(ui, activity.getString(R.string.settings_devices_bridge_port), bridgePort()),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(ui, activity.getString(R.string.settings_devices_web_bridge_port), webBridgePort()),
                ),
            )
            caption(activity.getString(R.string.settings_devices_ports_note))

            if (engineData.loading && engineData.data == null) {
                section(activity.getString(R.string.settings_devices_engines), listOf<View>(SettingsOmb.skeleton(ui, 3)))
            } else if (engineData.error != null && engineData.data == null) {
                section(
                    activity.getString(R.string.settings_devices_engines),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_ai_providers_offline_title),
                            engineData.error ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(engines, PAGE_DEVICES, force = true) },
                        ),
                    ),
                )
            } else {
                val list = engineData.data.orEmpty()
                caption(
                    activity.getString(R.string.settings_devices_engines_count, list.count { it.ready }, list.size),
                )
                if (list.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_devices_engines),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.SETTINGS,
                                activity.getString(R.string.settings_ai_no_providers),
                                activity.getString(R.string.settings_devices_engines_note),
                                activity.getString(R.string.settings_ai_providers),
                                { activity.showNativePage("ai", activity.str("settings_row_ai")) },
                            ),
                        ),
                    )
                } else {
                    val rows = ArrayList<View>(list.size)
                    list.forEach { engine ->
                        rows.add(
                            ui.baseRow(
                                title = engine.displayName,
                                subtitle = engine.state + if (engine.options.isNotEmpty()) " · ${engine.options.size} models" else "",
                                leading = ui.iconTile(R.drawable.ic_settings_ai),
                                trailing = if (engine.ready) {
                                    ui.chevron()
                                } else {
                                    ui.statusPill(activity.getString(R.string.settings_ai_attention), Tone.WARNING)
                                },
                                onClick = { activity.showNativePage("ai", activity.str("settings_row_ai")) },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_devices_engines), rows)
                }
            }

            // Paired browsers/phones: the server's own session list. This is what
            // the web Devices page can revoke on Android; deep pairing flows
            // (phone code + Tailscale map) stay in the web page on a desktop.
            if (sessionData.loading && sessionData.data == null) {
                section(activity.getString(R.string.settings_devices_paired), listOf<View>(SettingsOmb.skeleton(ui, 2)))
            } else if (sessionData.error != null && sessionData.data == null) {
                section(
                    activity.getString(R.string.settings_devices_paired),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_devices_paired_error),
                            sessionData.error ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(sessions, PAGE_DEVICES, force = true) },
                        ),
                    ),
                )
            } else {
                val paired = sessionData.data?.rows.orEmpty()
                if (paired.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_devices_paired),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.DATA,
                                activity.getString(R.string.settings_devices_paired_empty_title),
                                activity.getString(R.string.settings_devices_paired_empty_body),
                                activity.getString(R.string.settings_check_again),
                                { activity.need(sessions, PAGE_DEVICES, force = true) },
                            ),
                        ),
                    )
                } else {
                    val rows = ArrayList<View>(paired.size)
                    paired.forEach { session ->
                        rows.add(
                            ui.baseRow(
                                title = session.label,
                                subtitle = buildString {
                                    append(SettingsData.formatTimeAgo(session.lastSeenAt ?: session.createdAt))
                                    if (session.scopes.isNotEmpty()) append(" · ").append(session.scopes.joinToString(", "))
                                },
                                leading = ui.iconTile(R.drawable.ic_settings_devices),
                                trailing = SettingsOmb.button(
                                    ui,
                                    activity.getString(R.string.settings_devices_revoke),
                                    SettingsOmb.ButtonStyle.TEXT,
                                    fillWidth = false,
                                ) { revokeSession(session) },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_devices_paired), rows)
                }
                caption(activity.getString(R.string.settings_devices_paired_note))
            }

            // Pair a device natively (a real pairing code on /api/auth/pairing).
            // The Tailscale and other-computer steps live on the same native
            // page, with the exact bridge gap stated there.
            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_devices_add_title),
                        activity.getString(R.string.settings_w5_devices_add_hint),
                        activity.getString(R.string.settings_action_open),
                    ) {
                        activity.showNativePage(
                            SettingsW5Pages.PAGE_DEVICES_ADD,
                            activity.getString(R.string.settings_w5_devices_add_title),
                        )
                    },
                ),
            )
        }
    }

    private fun workspaceName(): String = try {
        WorkspaceStore(activity).active().name
    } catch (_: Throwable) {
        activity.getString(R.string.settings_row_this_device)
    }

    private fun harnessPort(): String = try {
        HarnessStatusStore.read(activity)?.port?.toString() ?: BackendClient.PORT.toString()
    } catch (_: Throwable) {
        BackendClient.PORT.toString()
    }

    private fun bridgePort(): String = try {
        val file = AppEnv(activity).deviceBridgeFile
        if (file.isFile) JSONObject(file.readText()).optInt("port", 0).takeIf { it > 0 }?.toString() ?: "-" else "-"
    } catch (_: Throwable) {
        "-"
    }

    private fun webBridgePort(): String = try {
        val file = java.io.File(AppEnv(activity).filesDir, "web-bridge.json")
        if (file.isFile) JSONObject(file.readText()).optInt("port", 0).takeIf { it > 0 }?.toString() ?: "-" else "-"
    } catch (_: Throwable) {
        "-"
    }

    private fun revokeSession(session: SettingsData.PairedSessionRow) {
        activity.confirm(
            activity.getString(R.string.settings_devices_revoke),
            activity.getString(R.string.settings_devices_revoke_confirm, session.label),
            activity.getString(R.string.settings_devices_revoke),
            danger = true,
        ) {
            Thread({
                val result = SettingsData.revokeSession(activity, session.id)
                activity.runOnUiThread {
                    if (result.ok) {
                        activity.toast(activity.getString(R.string.settings_devices_revoked))
                        refreshStores(SettingsData.sessions)
                    } else {
                        activity.toast(activity.getString(R.string.settings_key_failed, result.error ?: ""))
                    }
                }
            }, "omb-settings-sessions").start()
        }
    }

    // ---------------------------------------------------------------------- ai

    private fun aiPage(): View {
        val engines = SettingsData.engines
        val config = SettingsData.configRaw
        val iui = SettingsData.iuiFrequency
        activity.need(engines, PAGE_AI)
        activity.need(config, PAGE_AI)
        activity.need(iui, PAGE_AI)
        activity.ensureAppState("bots")
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(engines, config, iui)
        }
        val engineData = engines.state.value
        val configData = config.state.value
        val iuiData = iui.state.value
        val botsState: Resource<com.openmausbot.android.core.state.models.BotsSnapshot> = AppState.botsFlow.value
        if (botsState.loading && botsState.data == null) {
            activity.pageScope.launch {
                AppState.botsFlow.first { !it.loading }
                if (activity.currentPageId() == PAGE_AI) activity.redrawCurrentPage()
            }
        }

        val providers = engineData.data?.map { classify(it) }.orEmpty()
        val filtered = providers.filter { provider ->
            aiQuery.isBlank() ||
                provider.engine.displayName.contains(aiQuery, ignoreCase = true) ||
                provider.engine.instanceId.contains(aiQuery, ignoreCase = true)
        }

        return SettingsOmb.page(ui) {
            if (engineData.loading && engineData.data == null) {
                section(activity.getString(R.string.settings_ai_providers), listOf<View>(SettingsOmb.skeleton(ui, 5)))
                caption(activity.getString(R.string.settings_ai_checking))
            } else if (engineData.error != null && engineData.data == null) {
                section(
                    activity.getString(R.string.settings_ai_providers),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_ai_providers_offline_title),
                            engineData.error ?: activity.getString(R.string.settings_ai_providers_offline_detail),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(engines, PAGE_AI, force = true) },
                        ),
                    ),
                )
            } else if (providers.isEmpty()) {
                section(
                    activity.getString(R.string.settings_ai_providers),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.SETTINGS,
                            activity.getString(R.string.settings_ai_providers_empty_title),
                            activity.getString(R.string.settings_ai_providers_empty_detail),
                        ),
                    ),
                )
            } else {
                if (providers.size > 8) {
                    installProviderSearch()
                }
                if (filtered.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_ai_providers),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.SEARCH,
                                activity.getString(R.string.settings_ai_search_empty_title),
                                activity.getString(R.string.settings_ai_search_empty_detail),
                            ),
                        ),
                    )
                } else {
                    for (group in ProviderGroup.values()) {
                        val list = filtered.filter { it.group == group }.sortedWith(
                            compareBy(
                                { providerOrder.indexOf(it.engine.instanceId).let { index -> if (index < 0) providerOrder.size else index } },
                                { it.engine.displayName },
                            ),
                        )
                        if (list.isEmpty()) continue
                        val expanded = aiExpanded.contains(group)
                        val limit = if (group == ProviderGroup.READY) list.size else 6
                        val shown = if (expanded) list else list.take(limit)
                        val rows = ArrayList<View>(shown.size + 1)
                        shown.forEach { provider ->
                            rows.add(
                                ui.baseRow(
                                    title = provider.engine.displayName,
                                    subtitle = provider.status,
                                    leading = ui.iconTile(R.drawable.ic_settings_ai),
                                    trailing = if (group == ProviderGroup.READY) {
                                        ui.chevron()
                                    } else {
                                        ui.statusPill(groupLabelShort(group), toneFor(group))
                                    },
                                    onClick = { openProvider(provider.engine) },
                                ),
                            )
                        }
                        if (list.size > limit) {
                            rows.add(
                                SettingsOmb.actionRow(
                                    ui,
                                    activity.getString(
                                        if (expanded) R.string.settings_ai_show_less else R.string.settings_ai_show_all,
                                        list.size,
                                    ),
                                    null,
                                    activity.getString(if (expanded) R.string.settings_ai_show_less else R.string.settings_ai_show_all, list.size),
                                ) {
                                    if (expanded) aiExpanded.remove(group) else aiExpanded.add(group)
                                    activity.redrawCurrentPage()
                                },
                            )
                        }
                        section(groupLabel(group), rows)
                    }
                }
                caption(activity.getString(R.string.settings_ai_status_hint))
            }

            renderKeySection(configData)
            renderModelSection(configData, engineData.data, botsState)

            // IUI frequency: read from config.json, written through the durable
            // save path, then re-read so the selected chip reflects the store.
            val frequency = iuiData.data ?: "always"
            val frequencies = listOf("always", "often", "auto", "off")
            val labels = listOf(
                activity.getString(R.string.settings_ai_iui_always),
                activity.getString(R.string.settings_ai_iui_often),
                activity.getString(R.string.settings_ai_iui_auto),
                activity.getString(R.string.settings_ai_iui_off),
            )
            section(
                activity.getString(R.string.settings_ai_iui),
                listOf<View>(
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_ai_iui),
                        subtitle = null,
                        options = labels,
                        selected = frequencies.indexOf(frequency).coerceAtLeast(0),
                        onSelect = { index -> saveFrequency(frequencies[index]) },
                        forceFull = true,
                    ),
                ),
            )
            caption(activity.getString(R.string.settings_ai_iui_hint))
            if (iuiData.error != null) {
                caption(iuiData.error ?: "")
            }

            // Provider sign-in and CLI setup are native now: the page drives
            // /api/instances/{id}/auth/... and /api/cli-candidates + /api/cli-test.
            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_ai_setup_title),
                        activity.getString(R.string.settings_w5_ai_setup_hint),
                        activity.getString(R.string.settings_action_open),
                    ) {
                        activity.showNativePage(
                            SettingsW5Pages.PAGE_PROVIDER_SIGNIN,
                            activity.getString(R.string.settings_w5_providers_title),
                        )
                    },
                ),
            )
        }
    }

    private fun installProviderSearch() {
        if (aiSearchInstalled) {
            if (aiQuery.isNotEmpty() && activity.scaffold.searchQuery() != aiQuery) {
                activity.scaffold.setSearchQuery(aiQuery)
            }
            return
        }
        activity.scaffold.setSearch(activity.getString(R.string.settings_ai_search_hint), { query ->
            if (query != aiQuery) {
                aiQuery = query
                activity.redrawCurrentPage()
            }
        })
        aiSearchInstalled = true
        if (aiQuery.isNotEmpty()) activity.scaffold.setSearchQuery(aiQuery)
    }

    private fun OmbScaffold.PageBuilder.renderKeySection(configResource: Resource<JSONObject>) {
        val rows = ArrayList<View>(SettingsApi.keyEntries.size)
        SettingsApi.keyEntries.forEach { entry ->
            val configured = configResource.data?.let { SettingsApi.configured(it, entry.section) } == true
            rows.add(
                ui.baseRow(
                    title = entry.label,
                    subtitle = if (configured) activity.getString(R.string.settings_ai_key_masked) else activity.getString(R.string.settings_ai_config_never),
                    leading = ui.iconTile(R.drawable.ic_settings_key),
                    trailing = activity.getString(if (configured) R.string.settings_ai_key_replace else R.string.settings_ai_key_add).let {
                        ui.text(it, ui.theme.type.footnote, ui.theme.colors.accentText, maxLines = 1)
                    },
                    onClick = { editKey(entry, configured) { refreshStores(SettingsData.configRaw) } },
                ),
            )
        }
        section(activity.getString(R.string.settings_ai_keys), rows)
        caption(activity.getString(R.string.settings_ai_keys_hint))
    }

    private fun OmbScaffold.PageBuilder.renderModelSection(
        configResource: Resource<JSONObject>,
        engines: List<SettingsApi.Engine>?,
        bots: Resource<com.openmausbot.android.core.state.models.BotsSnapshot>,
    ) {
        val stored = SettingsApi.defaultModelSelection(activity)
        val current = stored?.let {
            val instanceId = it.optString("instanceId")
            val model = it.optString("model")
            if (instanceId.isBlank() || model.isBlank()) null else instanceId to model
        }
        val rows = ArrayList<View>()
        rows.add(
            ui.baseRow(
                title = activity.getString(R.string.settings_ai_default_model),
                subtitle = current?.let { selectionLabel(engines, it.first, it.second) }
                    ?: activity.getString(R.string.settings_ai_model_none),
                leading = ui.iconTile(R.drawable.ic_settings_ai),
                onClick = { pickModel(engines, current?.first, current?.second) { engine, model -> saveDefaultModel(engine, model) } },
            ),
        )
        bots.data?.bots.orEmpty().forEach { bot ->
            val engine = engines?.firstOrNull { it.instanceId == bot.modelLabel?.substringBefore("/") }
            val model = bot.modelLabel?.substringAfter("/", "")
            rows.add(
                ui.baseRow(
                    title = bot.name,
                    subtitle = bot.modelLabel ?: activity.getString(R.string.settings_ai_model_none),
                    leading = ui.identityTile(bot.initials, bot.colorName),
                    onClick = {
                        pickModel(engines, engine?.instanceId ?: bot.modelLabel?.substringBefore("/"), model?.ifBlank { null }) { picked, option ->
                            saveBotModel(bot.id, picked, option)
                        }
                    },
                ),
            )
        }
        if (bots.loading && bots.data == null) {
            section(activity.getString(R.string.settings_ai_models), listOf<View>(SettingsOmb.skeleton(ui, 2)))
        } else {
            section(activity.getString(R.string.settings_ai_models), rows)
        }
        if (configResource.error != null && configResource.data == null) {
            caption(configResource.error ?: "")
        }
    }

    private fun selectionLabel(engines: List<SettingsApi.Engine>?, instanceId: String?, model: String?): String? {
        if (instanceId.isNullOrBlank() || model.isNullOrBlank()) return null
        val engine = engines?.firstOrNull { it.instanceId == instanceId }
        val optionLabel = engine?.options?.firstOrNull { it.id == model }?.label
        val label = optionLabel ?: model
        val provider = engine?.displayName ?: instanceId
        return "$provider · $label"
    }

    private fun groupLabel(group: ProviderGroup): String = activity.getString(
        when (group) {
            ProviderGroup.READY -> R.string.settings_ai_group_ready
            ProviderGroup.SETUP -> R.string.settings_ai_group_setup
            ProviderGroup.MISSING -> R.string.settings_ai_group_missing
        },
    )

    private fun groupLabelShort(group: ProviderGroup): String = activity.getString(
        when (group) {
            ProviderGroup.READY -> R.string.settings_ai_ready
            ProviderGroup.SETUP -> R.string.settings_ai_attention
            ProviderGroup.MISSING -> R.string.settings_ai_status_missing
        },
    )

    private fun toneFor(group: ProviderGroup): Tone = when (group) {
        ProviderGroup.READY -> Tone.SUCCESS
        ProviderGroup.SETUP -> Tone.WARNING
        ProviderGroup.MISSING -> Tone.NEUTRAL
    }

    private fun classify(engine: SettingsApi.Engine): Provider {
        if (engine.ready) {
            val models = engine.options.size
            val status = if (models > 0) {
                activity.getString(R.string.settings_ai_status_ready_models, models)
            } else {
                activity.getString(R.string.settings_ai_status_ready)
            }
            return Provider(engine, ProviderGroup.READY, status)
        }
        val reason = engine.reason.lowercase()
        return when {
            reason.contains("api key") || reason.contains("api_key") || reason.contains("credential") ->
                Provider(engine, ProviderGroup.SETUP, activity.getString(R.string.settings_ai_status_needs_key))
            reason.contains("not installed") || reason.contains("not found") || reason.contains("missing") ||
                reason.contains("no longer") || reason.contains("does not publish") ||
                reason.contains("unsupported") || reason.contains("android-arm64") ->
                Provider(engine, ProviderGroup.MISSING, activity.getString(R.string.settings_ai_status_missing))
            reason.contains("executable") || reason.contains("permission") || reason.contains("could not run") ->
                Provider(engine, ProviderGroup.SETUP, activity.getString(R.string.settings_ai_status_needs_permission))
            else -> Provider(engine, ProviderGroup.SETUP, activity.getString(R.string.settings_ai_attention))
        }
    }

    internal fun openProvider(engine: SettingsApi.Engine) {
        providerDetail = engine
        activity.showNativePage("provider", engine.displayName)
    }

    // ----------------------------------------------------------------- provider

    private fun providerPage(): View {
        val engine = providerDetail
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(SettingsData.engines, SettingsData.configRaw)
        }
        if (engine == null) {
            return SettingsOmb.page(ui) {
                section(
                    activity.getString(R.string.settings_ai_providers),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.SETTINGS,
                            activity.getString(R.string.settings_ai_providers_empty_title),
                            activity.getString(R.string.settings_ai_providers_empty_detail),
                            activity.getString(R.string.settings_row_ai),
                            { activity.showNativePage("ai", activity.str("settings_row_ai")) },
                        ),
                    ),
                )
            }
        }
        val config = SettingsData.configRaw
        activity.need(config, PAGE_PROVIDER)
        val provider = classify(engine)
        val keyEntry = keyEntryFor(engine)
        val configured = keyEntry != null && config.state.value.data?.let { SettingsApi.configured(it, keyEntry.section) } == true

        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_provider_status),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        engine.displayName,
                        provider.status,
                        toneFor(provider.group),
                        ui.statusPill(groupLabelShort(provider.group), toneFor(provider.group)),
                    ),
                    if (!engine.ready && engine.reason.isNotBlank()) {
                        SettingsOmb.pathBlock(
                            ui,
                            activity.getString(R.string.settings_provider_status),
                            engine.reason,
                            activity.getString(R.string.settings_provider_copy),
                        ) {
                            if (activity.copyText(engine.reason)) activity.toast(activity.getString(R.string.settings_provider_copied))
                        }
                    } else {
                        View(activity).apply { visibility = View.GONE }
                    },
                ),
            )

            if (!engine.ready) {
                val fixRows = ArrayList<View>()
                if (keyEntry != null) {
                    fixRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            if (configured) activity.getString(R.string.settings_provider_key_replace) else activity.getString(R.string.settings_provider_key_add),
                            keyEntry.label,
                            activity.getString(if (configured) R.string.settings_ai_key_replace else R.string.settings_ai_key_add),
                        ) { editKey(keyEntry, configured) { refreshStores(SettingsData.configRaw, SettingsData.engines) } },
                    )
                }
                if (engine.reason.contains("permission", ignoreCase = true) ||
                    engine.reason.contains("executable", ignoreCase = true)
                ) {
                    fixRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_provider_android_settings),
                            activity.getString(R.string.settings_provider_android_settings_hint),
                            activity.getString(R.string.settings_provider_android_settings),
                        ) { activity.openSystemAppSettings() },
                    )
                }
                // Provider sign-in and CLI setup drive the server routes natively.
                if (engine.hasAuth && engine.authenticated == false) {
                    fixRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_provider_signin),
                            engine.reason.ifBlank { activity.getString(R.string.settings_w5_providers_ready) },
                            activity.getString(R.string.settings_w5_providers_signin),
                        ) { w5.openProviderSignIn(engine) },
                    )
                }
                if (engine.needsCli) {
                    fixRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_provider_setup_cli),
                            activity.getString(R.string.settings_w5_provider_setup_hint),
                            activity.getString(R.string.settings_w5_providers_setup),
                        ) { w5.openProviderCli(engine) },
                    )
                }
                section(activity.getString(R.string.settings_provider_fix), fixRows)
            } else if (engine.signOut && engine.hasAuth && engine.authenticated == true) {
                section(
                    activity.getString(R.string.settings_provider_fix),
                    listOf<View>(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_provider_signout),
                            engine.accountEmail ?: activity.getString(R.string.settings_ai_ready),
                            activity.getString(R.string.settings_w5_providers_signout),
                            Tone.DANGER,
                        ) { w5.confirmProviderSignOut(engine) },
                    ),
                )
            }

            val modelRows = ArrayList<View>()
            modelRows.add(
                SettingsOmb.infoRow(
                    ui,
                    activity.getString(R.string.settings_provider_available),
                    if (engine.options.isEmpty()) {
                        activity.getString(R.string.settings_provider_models_none)
                    } else {
                        engine.options.size.toString()
                    },
                    mono = true,
                ),
            )
            if (engine.options.isNotEmpty()) {
                modelRows.add(ui.rowDivider())
                modelRows.add(
                    ui.baseRow(
                        title = activity.getString(R.string.settings_ai_default_model),
                        subtitle = engine.defaultModel ?: activity.getString(R.string.settings_ai_model_none),
                        leading = ui.iconTile(R.drawable.ic_settings_ai),
                        trailing = ui.statusPill(
                            activity.getString(R.string.settings_provider_default),
                            Tone.ACCENT,
                        ),
                        onClick = {
                            pickModelForEngine(engine, engine.defaultModel) { option -> saveProviderModel(engine, option) }
                        },
                    ),
                )
            }
            val shownModels = if (engine.options.size > 8) engine.options.take(8) else engine.options
            shownModels.forEach { option ->
                modelRows.add(ui.rowDivider())
                modelRows.add(
                    ui.baseRow(
                        title = option.label,
                        subtitle = option.id.takeIf { it != option.label },
                        trailing = if (engine.defaultModel == option.id) {
                            ui.statusPill(activity.getString(R.string.settings_provider_default), Tone.ACCENT)
                        } else {
                            null
                        },
                        onClick = { pickModelForEngine(engine, option.id) { picked -> saveProviderModel(engine, picked) } },
                    ),
                )
            }
            if (engine.options.size > shownModels.size) {
                modelRows.add(ui.rowDivider())
                modelRows.add(
                    SettingsOmb.caption(
                        ui,
                        activity.getString(R.string.settings_provider_more_models, engine.options.size - shownModels.size),
                    ),
                )
            }
            section(activity.getString(R.string.settings_provider_models), modelRows)
        }
    }

    private fun keyEntryFor(engine: SettingsApi.Engine): SettingsApi.KeyEntry? =
        SettingsApi.keyEntryFor(engine.instanceId)

    // -------------------------------------------------------------------- keys

    private fun editKey(entry: SettingsApi.KeyEntry, configured: Boolean, refresh: () -> Unit) {
        val value = arrayOf("")
        val config = OmbSheetConfig(
            title = "${entry.label} · ${activity.getString(R.string.settings_key_title)}",
            detent = OmbSheetDetent.HALF,
        )
        activity.presentSheet(config) { controller ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_key_title),
                    value = "",
                    suffixText = if (configured) "••••••••" else null,
                    onChanged = { typed -> value[0] = typed },
                    maxLength = 512,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            column.addView(card)
            column.addView(
                SettingsOmb.caption(
                    ui,
                    if (configured) activity.getString(R.string.settings_key_replace_hint) else activity.getString(R.string.settings_key_placeholder),
                ),
            )
            column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_key_note)))
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_key_save), SettingsOmb.ButtonStyle.FILLED) {
                    val typed = value[0].trim()
                    if (typed.isBlank()) {
                        activity.toast(activity.getString(R.string.settings_key_empty))
                        return@button
                    }
                    controller.close()
                    Thread({
                        val result = SettingsApi.saveKey(activity, entry, typed)
                        activity.runOnUiThread {
                            activity.toast(
                                activity.getString(
                                    if (result.ok) R.string.settings_key_saved else R.string.settings_key_failed,
                                    result.error ?: "",
                                ),
                            )
                            if (result.ok) refresh()
                        }
                    }, "omb-settings-key").start()
                },
            )
            if (configured) {
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_key_remove), SettingsOmb.ButtonStyle.DANGER) {
                        controller.close()
                        Thread({
                            val result = SettingsApi.clearKey(activity, entry)
                            activity.runOnUiThread {
                                activity.toast(
                                    activity.getString(
                                        if (result.ok) R.string.settings_key_removed else R.string.settings_key_failed,
                                        result.error ?: "",
                                    ),
                                )
                                if (result.ok) refresh()
                            }
                        }, "omb-settings-key").start()
                    },
                )
            }
            column
        }
    }

    // ------------------------------------------------------------------ models

    private fun pickModel(
        engines: List<SettingsApi.Engine>?,
        currentInstance: String?,
        currentModel: String?,
        onPick: (SettingsApi.Engine, SettingsApi.ModelOption) -> Unit,
    ) {
        val available = engines?.sortedByDescending { it.ready }.orEmpty()
        if (available.isEmpty()) {
            activity.toast(activity.getString(R.string.settings_ai_unavailable))
            return
        }
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_ai_choose_provider), OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
            val card = ui.card()
            available.forEachIndexed { index, engine ->
                if (index > 0) card.addView(ui.rowDivider())
                card.addView(
                    ui.baseRow(
                        title = engine.displayName,
                        subtitle = if (engine.ready) null else engine.state,
                        leading = ui.iconTile(R.drawable.ic_settings_ai),
                        trailing = if (engine.instanceId == currentInstance) {
                            ui.icon(R.drawable.ic_check, ui.theme.colors.accentText, 18)
                        } else {
                            null
                        },
                        onClick = {
                            if (engine.options.isEmpty()) {
                                activity.toast(activity.getString(R.string.settings_ai_no_models))
                            } else {
                                sheet.pushPage(
                                    modelPickerPage(engine, currentInstance, currentModel, onPick, sheet),
                                    engine.displayName,
                                )
                            }
                        },
                    ),
                )
            }
            column.addView(card)
            column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_ai_choose_provider_hint)))
            OmbSheet.page(ui) { host -> host.addView(column) }
        }
    }

    private fun pickModelForEngine(engine: SettingsApi.Engine, currentModel: String?, onPick: (SettingsApi.ModelOption) -> Unit) {
        if (engine.options.isEmpty()) {
            activity.toast(activity.getString(R.string.settings_ai_no_models))
            return
        }
        activity.presentSheet(
            OmbSheetConfig(engine.displayName, OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
            val card = ui.card()
            engine.options.forEachIndexed { index, option ->
                if (index > 0) card.addView(ui.rowDivider())
                card.addView(
                    ui.baseRow(
                        title = option.label,
                        subtitle = option.id.takeIf { it != option.label },
                        trailing = if (option.id == currentModel) ui.icon(R.drawable.ic_check, ui.theme.colors.accentText, 18) else null,
                        onClick = {
                            sheet.close()
                            onPick(option)
                        },
                    ),
                )
            }
            column.addView(card)
            OmbSheet.page(ui) { it.addView(column) }
        }
    }

    private fun modelPickerPage(
        engine: SettingsApi.Engine,
        currentInstance: String?,
        currentModel: String?,
        onPick: (SettingsApi.Engine, SettingsApi.ModelOption) -> Unit,
        sheet: OmbSheetController,
    ): View {
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val card = ui.card()
        engine.options.forEachIndexed { index, option ->
            if (index > 0) card.addView(ui.rowDivider())
            card.addView(
                ui.baseRow(
                    title = option.label,
                    subtitle = option.id.takeIf { it != option.label },
                    trailing = if (engine.instanceId == currentInstance && option.id == currentModel) {
                        ui.icon(R.drawable.ic_check, ui.theme.colors.accentText, 18)
                    } else {
                        null
                    },
                    onClick = {
                        sheet.close()
                        onPick(engine, option)
                    },
                ),
            )
        }
        column.addView(card)
        return OmbSheet.page(ui) { it.addView(column) }
    }

    private fun saveDefaultModel(engine: SettingsApi.Engine, model: SettingsApi.ModelOption) {
        Thread({
            val result = SettingsApi.saveDefaultModel(activity, engine.instanceId, model.id)
            activity.runOnUiThread {
                activity.toast(
                    activity.getString(
                        if (result.ok) R.string.settings_model_default_saved else R.string.settings_model_failed,
                        result.error ?: "",
                    ),
                )
                if (result.ok) refreshStores(SettingsData.configRaw)
            }
        }, "omb-settings-model").start()
    }

    private fun saveBotModel(botId: String, engine: SettingsApi.Engine, model: SettingsApi.ModelOption) {
        Thread({
            val result = SettingsApi.saveBotModel(activity, botId, engine.instanceId, model.id)
            activity.runOnUiThread {
                activity.toast(
                    activity.getString(
                        if (result.ok) R.string.settings_model_saved else R.string.settings_model_failed,
                        result.error ?: "",
                    ),
                )
                if (result.ok) {
                    AppState.invalidateBots()
                    AppState.refreshBots()
                    activity.redrawCurrentPage()
                }
            }
        }, "omb-settings-model").start()
    }

    private fun saveProviderModel(engine: SettingsApi.Engine, option: SettingsApi.ModelOption) {
        saveDefaultModel(engine, option)
    }

    private fun saveFrequency(value: String) {
        Thread({
            val ok = SettingsApi.saveIuiFrequencyDurable(activity, value)
            val stored = SettingsApi.iuiFrequency(activity)
            activity.runOnUiThread {
                if (activity.currentPageId() != PAGE_AI) return@runOnUiThread
                activity.toast(
                    activity.getString(
                        if (ok && stored == value) R.string.settings_ai_iui_saved else R.string.settings_ai_iui_failed,
                    ),
                )
                refreshStores(SettingsData.iuiFrequency, SettingsData.configRaw)
                AppState.invalidateConfig()
            }
        }, "omb-settings-iui").start()
    }

    // --------------------------------------------------------------------- vault

    private fun vaultPage(): View {
        val vault = SettingsData.vault
        activity.need(vault, PAGE_VAULT, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(vault)
        }
        val data = vault.state.value
        return SettingsOmb.page(ui) {
            if (data.loading && data.data == null) {
                section(activity.getString(R.string.settings_vault_section), listOf<View>(SettingsOmb.skeleton(ui, 4)))
                caption(activity.getString(R.string.settings_loading))
            } else if (data.error != null && data.data == null) {
                section(
                    activity.getString(R.string.settings_vault_section),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_vault_error_title),
                            data.error ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(vault, PAGE_VAULT, force = true) },
                        ),
                    ),
                )
            } else {
                val vaultData = data.data ?: SettingsData.VaultData(emptyList(), 0, 0, false, false)
                if (vaultData.secrets.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_vault_section),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.DATA,
                                activity.getString(R.string.settings_vault_empty_title),
                                activity.getString(R.string.settings_vault_empty_body),
                                activity.getString(R.string.settings_vault_add),
                                { addSecret() },
                            ),
                        ),
                    )
                } else {
                    val rows = ArrayList<View>(vaultData.secrets.size + 1)
                    vaultData.secrets.forEach { secret ->
                        rows.add(
                            ui.baseRow(
                                title = secret.name,
                                subtitle = buildString {
                                    append(botsLabel(secret.bots))
                                    append(" · ")
                                    append(SettingsData.formatTimeAgo(secret.updatedAt.takeIf { it > 0 } ?: secret.createdAt))
                                    if (secret.refOnly) append(" · ref only")
                                },
                                leading = ui.iconTile(R.drawable.ic_settings_vault),
                                trailing = SettingsOmb.button(
                                    ui,
                                    activity.getString(R.string.settings_vault_delete),
                                    SettingsOmb.ButtonStyle.TEXT,
                                    fillWidth = false,
                                ) { removeSecret(secret) },
                            ),
                        )
                    }
                    rows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_vault_add),
                            activity.getString(R.string.settings_vault_add_hint),
                            activity.getString(R.string.settings_ai_key_add),
                        ) { addSecret() },
                    )
                    section(activity.getString(R.string.settings_vault_section), rows)
                }
                if (vaultData.linkedCount > 0 || vaultData.onePasswordConnected || vaultData.bitwardenConnected) {
                    val managerRows = ArrayList<View>()
                    managerRows.add(
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_vault_linked),
                            vaultData.linkedCount.toString(),
                        ),
                    )
                    if (vaultData.onePasswordConnected) {
                        managerRows.add(ui.rowDivider())
                        managerRows.add(SettingsOmb.infoRow(ui, "1Password", activity.getString(R.string.settings_vault_connected)))
                    }
                    if (vaultData.bitwardenConnected) {
                        managerRows.add(ui.rowDivider())
                        managerRows.add(SettingsOmb.infoRow(ui, "Bitwarden", activity.getString(R.string.settings_vault_connected)))
                    }
                    section(activity.getString(R.string.settings_vault_managers), managerRows)
                }
                section(
                    null,
                    listOf<View>(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_managers_open),
                            activity.getString(R.string.settings_w5_managers_open_hint),
                            activity.getString(R.string.settings_action_open),
                        ) {
                            activity.showNativePage(
                                SettingsW5Pages.PAGE_VAULT_MANAGERS,
                                activity.getString(R.string.settings_w5_managers_open),
                            )
                        },
                    ),
                )
                caption(activity.getString(R.string.settings_vault_security_note))
            }
        }
    }

    private fun botsLabel(bots: String): String = when {
        bots.isBlank() || bots == "all" -> activity.getString(R.string.settings_vault_bots_all)
        bots.contains(",") -> activity.getString(R.string.settings_vault_bots_some, bots.split(",").size)
        else -> bots
    }

    private fun addSecret() {
        val name = arrayOf("")
        val value = arrayOf("")
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_vault_add), OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_vault_name),
                    value = "",
                    onChanged = { typed -> name[0] = typed },
                    maxLength = 120,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_vault_value),
                    value = "",
                    onChanged = { typed -> value[0] = typed },
                    maxLength = 4096,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            column.addView(card)
            column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_vault_note)))
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_vault_save), SettingsOmb.ButtonStyle.FILLED) {
                    val secretName = name[0].trim()
                    val secretValue = value[0].trim()
                    if (secretName.isBlank()) {
                        activity.toast(activity.getString(R.string.settings_vault_name_required))
                        return@button
                    }
                    if (secretValue.isBlank()) {
                        activity.toast(activity.getString(R.string.settings_vault_value_required))
                        return@button
                    }
                    sheet.close()
                    Thread({
                        val result = SettingsData.saveVaultSecret(activity, secretName, secretValue)
                        activity.runOnUiThread {
                            activity.toast(
                                activity.getString(
                                    if (result.ok) R.string.settings_vault_saved else R.string.settings_vault_failed,
                                    result.error ?: "",
                                ),
                            )
                            if (result.ok) refreshStores(SettingsData.vault)
                        }
                    }, "omb-settings-vault").start()
                },
            )
            column
        }
    }

    private fun removeSecret(secret: SettingsData.VaultSecretRow) {
        activity.confirm(
            activity.getString(R.string.settings_vault_delete),
            activity.getString(R.string.settings_vault_delete_confirm, secret.name),
            activity.getString(R.string.settings_vault_delete),
            danger = true,
        ) {
            Thread({
                val result = SettingsData.removeVaultSecret(activity, secret.id)
                activity.runOnUiThread {
                    if (result.ok) {
                        activity.toast(activity.getString(R.string.settings_vault_deleted))
                        refreshStores(SettingsData.vault)
                    } else {
                        activity.toast(activity.getString(R.string.settings_vault_failed, result.error ?: ""))
                    }
                }
            }, "omb-settings-vault").start()
        }
    }

    // --------------------------------------------------------------------- usage

    private fun usagePage(): View {
        val usage = SettingsData.usage
        activity.need(usage, PAGE_USAGE)
        activity.ensureAppState("usage")
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            AppState.refreshUsage(force = true)
            refreshStores(usage)
        }
        val data = usage.state.value
        val window = SettingsData.usageWindowDays
        val appUsage = AppState.usageFlow.value

        if (data.loading && data.data == null) {
            return SettingsOmb.page(ui) {
                section(
                    activity.getString(R.string.settings_usage_summary),
                    listOf<View>(SettingsOmb.skeleton(ui, 3)),
                )
                caption(activity.getString(R.string.settings_loading))
            }
        }
        if (data.error != null && data.data == null) {
            return SettingsOmb.page(ui) {
                section(
                    activity.getString(R.string.settings_usage_summary),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_usage_error_title),
                            data.error ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(usage, PAGE_USAGE, force = true) },
                        ),
                    ),
                )
            }
        }
        val usageData = data.data ?: SettingsData.UsageData(
            fromDay = "", toDay = "", groupBy = "bot", groups = emptyList(), totalTurns = 0,
            totalUnpriced = 0, totalCostUsd = 0.0, totalTokens = 0L, budget = null, caps = null,
            notBilledUsd = 0.0, notBilledTurns = 0, currency = "",
        )
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_usage_summary),
                listOf<View>(
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_usage_period),
                        subtitle = null,
                        options = listOf(
                            activity.getString(R.string.settings_usage_days, 7),
                            activity.getString(R.string.settings_usage_days, 30),
                        ),
                        selected = if (window <= 7) 0 else 1,
                        onSelect = { index -> SettingsData.setUsageWindow(if (index == 0) 7 else 30); refreshStores(usage) },
                        forceFull = true,
                    ),
                ),
            )
            section(
                null,
                listOf<View>(
                    SettingsOmb.statRow(
                        ui,
                        SettingsOmb.stat(ui, activity.getString(R.string.settings_usage_cost), SettingsData.formatUsd(usageData.totalCostUsd)),
                        SettingsOmb.stat(ui, activity.getString(R.string.settings_usage_turns), usageData.totalTurns.toString()),
                        SettingsOmb.stat(ui, activity.getString(R.string.settings_usage_tokens), SettingsData.formatTokens(usageData.totalTokens)),
                    ),
                ),
            )
            caption(activity.getString(R.string.settings_usage_window, usageData.fromDay, usageData.toDay))
            if (usageData.notBilledUsd > 0) {
                caption(activity.getString(R.string.settings_usage_not_billed, SettingsData.formatUsd(usageData.notBilledUsd), usageData.notBilledTurns))
            }
            if (usageData.totalUnpriced > 0) {
                caption(activity.getString(R.string.settings_usage_unpriced, usageData.totalUnpriced))
            }
            appUsage.data?.let { summary ->
                caption(activity.getString(R.string.settings_usage_week_line, summary.turns, SettingsData.formatTokens(summary.totalTokens)))
            }

            // Budget (the licensed monthly spend limit) — config.budgets.
            val budget = usageData.budget
            if (budget == null) {
                section(
                    activity.getString(R.string.settings_usage_budget),
                    listOf<View>(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_usage_budget_set),
                            activity.getString(R.string.settings_usage_budget_set_hint),
                            activity.getString(R.string.settings_usage_budget_edit),
                        ) { editBudget(null) },
                    ),
                )
            } else {
                val percent = budget.percent.coerceIn(0.0, 1.0).toFloat()
                section(
                    activity.getString(R.string.settings_usage_budget),
                    listOf<View>(
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_usage_budget_spent, budget.month),
                            "${SettingsData.formatUsd(budget.spentUsd)} / ${SettingsData.formatUsd(budget.monthlyUsd)}",
                            mono = true,
                        ),
                        SettingsOmb.progress(
                            ui,
                            percent,
                            activity.getString(
                                if (budget.exceeded) R.string.settings_usage_budget_exceeded
                                else R.string.settings_usage_budget_percent,
                                (budget.percent * 100).toInt(),
                            ),
                        ),
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_usage_budget_edit),
                            activity.getString(R.string.settings_usage_budget_warn, budget.warnAtPercent),
                            activity.getString(R.string.settings_usage_budget_edit),
                        ) { editBudget(budget) },
                    ),
                )
            }
            caption(activity.getString(R.string.settings_usage_budget_note))

            val caps = usageData.caps
            val capRows = ArrayList<View>()
            if (caps == null) {
                capRows.add(SettingsOmb.busyRow(ui, activity.getString(R.string.settings_loading)))
            } else {
                if (caps.caps.isEmpty()) {
                    capRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_usage_caps_empty),
                            activity.getString(R.string.settings_usage_caps_empty_hint),
                            activity.getString(R.string.settings_usage_caps_set),
                        ) { editCaps(caps) },
                    )
                } else {
                    caps.caps.forEach { cap ->
                        capRows.add(
                            ui.baseRow(
                                title = capTitle(cap),
                                subtitle = capLine(cap),
                                trailing = if (cap.reached) {
                                    ui.statusPill(activity.getString(R.string.settings_usage_cap_reached), Tone.DANGER)
                                } else if (cap.warn) {
                                    ui.statusPill(activity.getString(R.string.settings_usage_cap_warn), Tone.WARNING)
                                } else {
                                    null
                                },
                                leading = ui.iconTile(R.drawable.ic_settings_spending),
                            ),
                        )
                    }
                    capRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_usage_caps_server_title),
                            if (caps.envStopsLocked || caps.envServerLocked.isNotEmpty()) {
                                activity.getString(R.string.settings_usage_caps_env)
                            } else {
                                activity.getString(R.string.settings_usage_caps_edit_hint)
                            },
                            activity.getString(R.string.settings_action_open),
                        ) { editCaps(caps) },
                    )
                }
                caption(activity.getString(R.string.settings_usage_caps_note, stopsLabel(caps.stops)))
            }
            section(activity.getString(R.string.settings_usage_caps), capRows)

            if (usageData.groups.isNotEmpty()) {
                val rows = ArrayList<View>(usageData.groups.size)
                usageData.groups.forEach { group ->
                    rows.add(
                        ui.baseRow(
                            title = group.label,
                            subtitle = activity.getString(
                                R.string.settings_usage_group_line,
                                group.turns,
                                SettingsData.formatTokens(group.tokens),
                            ),
                            trailing = ui.text(SettingsData.formatUsd(group.costUsd), ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 1),
                            leading = ui.iconTile(R.drawable.ic_surface_usage),
                        ),
                    )
                }
                section(activity.getString(R.string.settings_usage_by_bot), rows)
            } else {
                section(
                    activity.getString(R.string.settings_usage_by_bot),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.DATA,
                            activity.getString(R.string.settings_usage_empty_title),
                            activity.getString(R.string.settings_usage_empty_body),
                        ),
                    ),
                )
            }
            // Runs, traces, cost insights and the CSV export are a native page
            // now: /api/usage/traces, /api/usage/insights and /api/usage.csv.
            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_traces_open),
                        activity.getString(R.string.settings_w5_traces_open_hint),
                        activity.getString(R.string.settings_action_open),
                    ) {
                        activity.showNativePage(
                            SettingsW5Pages.PAGE_USAGE_TRACES,
                            activity.getString(R.string.settings_w5_traces_title),
                        )
                    },
                ),
            )
        }
    }

    private fun capTitle(cap: SettingsData.UsageCapState): String {
        val scope = when {
            cap.scope == "server" -> activity.getString(R.string.settings_usage_cap_server)
            else -> cap.botId ?: activity.getString(R.string.settings_usage_cap_bot)
        }
        val period = activity.getString(
            if (cap.period == "day") R.string.settings_usage_cap_day else R.string.settings_usage_cap_month,
        )
        val unit = activity.getString(
            if (cap.unit == "usd") R.string.settings_usage_cap_usd else R.string.settings_usage_cap_tokens,
        )
        return "$scope · $period $unit"
    }

    private fun capLine(cap: SettingsData.UsageCapState): String {
        val limit = if (cap.unit == "usd") SettingsData.formatUsd(cap.limit) else SettingsData.formatTokens(cap.limit.toLong())
        val used = if (cap.unit == "usd") SettingsData.formatUsd(cap.used) else SettingsData.formatTokens(cap.used.toLong())
        return activity.getString(R.string.settings_usage_cap_line, used, limit, cap.percent.toInt())
    }

    private fun stopsLabel(stops: String): String = activity.getString(
        if (stops == "everything") R.string.settings_usage_stops_everything else R.string.settings_usage_stops_unattended,
    )

    private fun editBudget(budget: SettingsData.SpendBudget?) {
        val monthly = arrayOf(budget?.monthlyUsd?.takeIf { it > 0 }?.let { formatPlain(it) } ?: "")
        val warn = arrayOf((budget?.warnAtPercent ?: 80).toString())
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_usage_budget_edit), OmbSheetDetent.HALF),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_usage_budget_monthly),
                    value = monthly[0],
                    suffixText = "USD",
                    onChanged = { typed -> monthly[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_usage_budget_warn_label),
                    value = warn[0],
                    suffixText = "%",
                    onChanged = { typed -> warn[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_NUMBER,
                    maxLength = 3,
                ),
            )
            column.addView(card)
            column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_usage_budget_note)))
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_usage_save), SettingsOmb.ButtonStyle.FILLED) {
                    val amount = monthly[0].trim().toDoubleOrNull()
                    val percent = warn[0].trim().toIntOrNull() ?: 80
                    if (amount == null || amount <= 0) {
                        activity.toast(activity.getString(R.string.settings_usage_budget_invalid))
                        return@button
                    }
                    sheet.close()
                    Thread({
                        val result = SettingsData.saveBudget(activity, amount, percent)
                        activity.runOnUiThread {
                            activity.toast(
                                activity.getString(
                                    if (result.ok) R.string.settings_usage_budget_saved else R.string.settings_usage_failed,
                                    result.error ?: "",
                                ),
                            )
                            if (result.ok) {
                                AppState.invalidateUsage()
                                AppState.refreshUsage()
                                refreshStores(SettingsData.usage, SettingsData.configRaw)
                            }
                        }
                    }, "omb-settings-budget").start()
                },
            )
            column
        }
    }

    private fun editCaps(caps: SettingsData.UsageCapsData) {
        val dailyUsd = arrayOf(caps.server.dailyUsd?.let(::formatPlain) ?: "")
        val monthlyUsd = arrayOf(caps.server.monthlyUsd?.let(::formatPlain) ?: "")
        val dailyTokens = arrayOf(caps.server.dailyTokens?.toString() ?: "")
        val monthlyTokens = arrayOf(caps.server.monthlyTokens?.toString() ?: "")
        var stops = caps.savedStops
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_usage_caps_edit), OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            val stopCard = ui.card()
            stopCard.addView(
                ui.optionsRow(
                    title = activity.getString(R.string.settings_usage_caps_stops),
                    subtitle = null,
                    options = listOf(
                        activity.getString(R.string.settings_usage_stops_unattended),
                        activity.getString(R.string.settings_usage_stops_everything),
                    ),
                    selected = if (stops == "everything") 1 else 0,
                    onSelect = { index -> stops = if (index == 1) "everything" else "unattended" },
                    forceFull = true,
                    enabled = !caps.envStopsLocked,
                ),
            )
            column.addView(stopCard)
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_usage_cap_daily_usd),
                    value = dailyUsd[0],
                    suffixText = "USD",
                    onChanged = { typed -> dailyUsd[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_usage_cap_monthly_usd),
                    value = monthlyUsd[0],
                    suffixText = "USD",
                    onChanged = { typed -> monthlyUsd[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_usage_cap_daily_tokens),
                    value = dailyTokens[0],
                    onChanged = { typed -> dailyTokens[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_NUMBER,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_usage_cap_monthly_tokens),
                    value = monthlyTokens[0],
                    onChanged = { typed -> monthlyTokens[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_NUMBER,
                ),
            )
            column.addView(card)
            column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_usage_caps_note, stopsLabel(stops))))
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_usage_save), SettingsOmb.ButtonStyle.FILLED) {
                    val limits = SettingsData.CapsLimits(
                        dailyUsd = dailyUsd[0].trim().toDoubleOrNull()?.takeIf { it > 0 },
                        monthlyUsd = monthlyUsd[0].trim().toDoubleOrNull()?.takeIf { it > 0 },
                        dailyTokens = dailyTokens[0].trim().toLongOrNull()?.takeIf { it > 0 },
                        monthlyTokens = monthlyTokens[0].trim().toLongOrNull()?.takeIf { it > 0 },
                    )
                    if (caps.envServerLocked.isNotEmpty()) {
                        // The environment sets some caps and wins over saved
                        // ones; saving the rest is still allowed.
                    }
                    val patch = SettingsData.capsPatch(stops, limits, caps.bots)
                    sheet.close()
                    Thread({
                        val result = SettingsData.saveCaps(activity, patch)
                        activity.runOnUiThread {
                            activity.toast(
                                activity.getString(
                                    if (result.ok) R.string.settings_usage_caps_saved else R.string.settings_usage_failed,
                                    result.error ?: "",
                                ),
                            )
                            if (result.ok) {
                                AppState.invalidateUsage()
                                refreshStores(SettingsData.usage, SettingsData.usageCaps)
                            }
                        }
                    }, "omb-settings-caps").start()
                },
            )
            column
        }
    }

    private fun formatPlain(value: Double): String =
        if (value % 1.0 == 0.0) value.toLong().toString() else value.toString()

    // ------------------------------------------------------------------ features

    private fun featuresPage(): View {
        val config = SettingsData.configRaw
        activity.need(config, PAGE_FEATURES)
        activity.ensureAppState("config")
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(config)
            AppState.refreshConfig(force = true)
        }
        val resource = config.state.value
        val features = resource.data?.optJSONObject("features")
        return SettingsOmb.page(ui) {
            if (resource.loading && resource.data == null) {
                section(activity.getString(R.string.settings_features_section), listOf<View>(SettingsOmb.skeleton(ui, 3)))
            } else if (resource.error != null && resource.data == null) {
                section(
                    activity.getString(R.string.settings_features_section),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_features_error_title),
                            resource.error ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(config, PAGE_FEATURES, force = true) },
                        ),
                    ),
                )
            } else if (features == null || features.length() == 0) {
                section(
                    activity.getString(R.string.settings_features_section),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.SETTINGS,
                            activity.getString(R.string.settings_features_empty_title),
                            activity.getString(R.string.settings_features_empty_body),
                        ),
                    ),
                )
            } else {
                val rows = ArrayList<View>()
                val keys = features.keys()
                val boolKeys = ArrayList<String>()
                while (keys.hasNext()) {
                    val key = keys.next()
                    if (features.opt(key) is Boolean) boolKeys.add(key)
                }
                boolKeys.sorted().forEach { key ->
                    val enabled = features.optBoolean(key, false)
                    rows.add(
                        ui.toggleRow(
                            title = featureTitle(key),
                            subtitle = featureSubtitle(key),
                            checked = enabled,
                        ) { value -> saveFeature(key, value) },
                    )
                }
                section(activity.getString(R.string.settings_features_section), rows)
                caption(activity.getString(R.string.settings_features_note))
            }
        }
    }

    private fun featureTitle(key: String): String {
        val id = activity.resources.getIdentifier("settings_features_$key", "string", activity.packageName)
        return if (id != 0) activity.getString(id) else key
    }

    private fun featureSubtitle(key: String): String? {
        val id = activity.resources.getIdentifier("settings_features_${key}_line", "string", activity.packageName)
        return if (id != 0) activity.getString(id) else null
    }

    private fun saveFeature(key: String, enabled: Boolean) {
        Thread({
            val result = SettingsApi.patchConfig(
                activity,
                JSONObject().put("features", JSONObject().put(key, enabled)),
            )
            activity.runOnUiThread {
                activity.toast(
                    activity.getString(
                        if (result.ok) R.string.settings_features_saved else R.string.settings_features_failed,
                        result.error ?: "",
                    ),
                )
                if (result.ok) {
                    AppState.invalidateConfig()
                    refreshStores(SettingsData.configRaw)
                }
            }
        }, "omb-settings-features").start()
    }

    // ------------------------------------------------------------------ helpers

    /**
     * Refreshes one or more stores in the background and repaints the open page
     * once they have all settled. This is the single mutation-refresh path: no
     * page keeps its own copy and no page polls.
     */
    private fun refreshStores(vararg stores: StateStore<*>) {
        stores.forEach { it.refresh(force = true) }
        activity.pageScope.launch {
            stores.forEach { it.state.first { !it.loading } }
            activity.redrawCurrentPage()
        }
    }

    companion object {
        const val PAGE_OVERVIEW = "overview"
        const val PAGE_DEVICES = "devices"
        const val PAGE_AI = "ai"
        const val PAGE_PROVIDER = "provider"
        const val PAGE_VAULT = "vault"
        const val PAGE_USAGE = "usage"
        const val PAGE_FEATURES = "features"

    }
}
