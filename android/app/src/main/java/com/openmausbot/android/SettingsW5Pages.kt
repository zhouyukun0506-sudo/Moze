package com.openmausbot.android

import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import com.openmausbot.android.core.state.StateStore
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.File

/**
 * Wave-5 Settings pages: the flows that used to be explicit web fallbacks.
 *
 * Each page drives the same local HTTP API the web settings page drives, with
 * the same payloads, so the native page and the web page stay one feature:
 *
 *  - `devices-add`      pairing codes (`/api/auth/pairing`) + the documented
 *                       Tailscale / other-computer gaps beside them;
 *  - `provider-signin`  provider account sign-in and sign-out
 *                       (`/api/instances/{id}/auth/...`), and the CLI setup probe
 *                       (`/api/cli-candidates`, `/api/cli-test`, `PATCH /api/instances/{id}`);
 *  - `vault-managers`   linked password managers (`/api/logins/...`);
 *  - `usage-traces`     run list, cost insights and CSV export (`/api/usage/traces`,
 *                       `/api/usage/insights`, `/api/usage.csv`);
 *  - `usage-trace`      one run's turns and steps;
 *  - `themes`/`theme-edit` custom themes (`/api/themes/...`) plus chat width and
 *                       interface font in the appearance page;
 *  - `transfer-move`, `account-org`  the two areas with no server API in this
 *                       build: their pages say exactly which bridge/route is
 *                       missing instead of opening a web page.
 *
 * Data still comes from [SettingsData]'s single stores; mutations go through
 * [SettingsData] and then invalidate the affected store once.
 */
class SettingsW5Pages(private val activity: SettingsActivity) {

    private val ui: OmbUi get() = activity.ombUi

    // Traces list state (pagination + the window the first page was loaded for).
    private var tracePageKey: String? = null
    private var traceExtra: MutableList<SettingsData.TraceRootRow> = ArrayList()
    private var traceNext: Int? = null
    private var tracesLoadingMore = false
    private var exportBusy = false

    // One run's detail (loaded when the page opens).
    private var traceId: String? = null
    private var traceAt: Long = 0
    private var traceDetail: SettingsData.TraceDetail? = null
    private var traceDetailLoading = false
    private var traceDetailError: String? = null
    private var traceDetailRequested = false

    // Theme editor state.
    private var themeId: String? = null
    private var themeName = ""
    private var themeCss = ""
    private var themeCanvas = ""
    private var themeAccent = ""
    private var themeLoading = false
    private var themeLoaded = false
    private var themeError: String? = null
    private var themesImporting = false

    // Linked-manager connect/refresh errors are shown on the page after the
    // sheet closes, so a failure is visible where the person started it.
    private var managerError: String? = null

    // Move page: the server's own answer to the retired move route.
    private var moveRefusal: String? = null
    private var moveRefusalRequested = false

    private val main = Handler(Looper.getMainLooper())

    fun build(page: String): View? = when (page) {
        PAGE_DEVICES_ADD -> devicesAddPage()
        PAGE_PROVIDER_SIGNIN -> providerSignInPage()
        PAGE_VAULT_MANAGERS -> vaultManagersPage()
        PAGE_USAGE_TRACES -> usageTracesPage()
        PAGE_USAGE_TRACE -> usageTracePage()
        PAGE_THEMES -> themesPage()
        PAGE_THEME_EDIT -> themeEditPage()
        PAGE_TRANSFER_MOVE -> transferMovePage()
        PAGE_ACCOUNT_ORG -> accountOrgPage()
        else -> null
    }

    fun onPageChanged(page: String) {
        if (page != PAGE_USAGE_TRACE) {
            traceId = null
            traceAt = 0
            traceDetail = null
            traceDetailLoading = false
            traceDetailError = null
            traceDetailRequested = false
        }
        if (page != PAGE_THEME_EDIT) {
            themeId = null
            themeLoaded = false
            themeLoading = false
            themeError = null
        }
        if (page != PAGE_USAGE_TRACES) {
            tracesLoadingMore = false
            exportBusy = false
        }
        if (page != PAGE_TRANSFER_MOVE) moveRefusalRequested = false
        if (page != PAGE_VAULT_MANAGERS) managerError = null
    }

    // ------------------------------------------------------------- entry points

    /** Opens one run's detail page; the id and start time are page state, not a route argument. */
    fun openTrace(root: SettingsData.TraceRootRow) {
        traceId = root.id
        traceAt = root.startedAt
        traceDetail = null
        traceDetailRequested = false
        traceDetailError = null
        traceDetailLoading = false
        activity.showNativePage(PAGE_USAGE_TRACE, activity.getString(R.string.settings_w5_traces_detail))
    }

    /** Opens the theme editor for [id] (null: a theme that was just created). */
    fun openThemeEditor(id: String) {
        themeId = id
        themeLoaded = false
        themeLoading = false
        themeError = null
        activity.showNativePage(PAGE_THEME_EDIT, activity.getString(R.string.settings_w5_themes_edit))
    }

    // --------------------------------------------------------- devices: add device

    private var pairingOffer: SettingsData.PairingOffer? = null
    private var pairingScope = 0
    private var pairingBusy = false
    private var pairingError: String? = null

    private fun devicesAddPage(): View {
        val pairing = SettingsData.pairing
        activity.need(pairing, PAGE_DEVICES_ADD)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(pairing)
        }
        val data = pairing.state.value
        val open = data.data?.offers.orEmpty()
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_w5_devices_pair_title),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_devices_pair_body)),
                    ui.rowDivider(),
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_w5_devices_scope),
                        subtitle = null,
                        options = listOf(
                            activity.getString(R.string.settings_w5_devices_scope_admin),
                            activity.getString(R.string.settings_w5_devices_scope_chat),
                        ),
                        selected = pairingScope,
                        onSelect = { index -> pairingScope = index },
                        forceFull = true,
                    ),
                ),
            )
            val offer = pairingOffer
            if (offer != null) {
                val codeRows = ArrayList<View>()
                codeRows.add(
                    LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        gravity = Gravity.CENTER_HORIZONTAL
                        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                        addView(
                            ui.text(
                                activity.getString(R.string.settings_w5_devices_code_title),
                                ui.theme.type.caption,
                                ui.theme.colors.faint,
                            ),
                        )
                        addView(SettingsOmb.codeText(ui, offer.code))
                        if (offer.expiresAt > 0) {
                            addView(
                                ui.text(
                                    activity.getString(
                                        R.string.settings_w5_devices_code_expires,
                                        SettingsData.formatDay(offer.expiresAt),
                                    ),
                                    ui.theme.type.caption,
                                    ui.theme.colors.faint,
                                ),
                            )
                        }
                    },
                )
                val link = offer.url
                if (!link.isNullOrBlank()) {
                    codeRows.add(ui.rowDivider())
                    codeRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_devices_copy_link),
                            link,
                            activity.getString(R.string.settings_w5_copy),
                        ) { copy(link) },
                    )
                    codeRows.add(ui.rowDivider())
                    codeRows.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_devices_open_link),
                            null,
                            activity.getString(R.string.settings_action_open),
                        ) { activity.openExternal(link) },
                    )
                }
                codeRows.add(ui.rowDivider())
                codeRows.add(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_devices_copy_code),
                        offer.code,
                        activity.getString(R.string.settings_w5_copy),
                    ) { copy(offer.code) },
                )
                if (!offer.hint.isNullOrBlank()) {
                    codeRows.add(ui.rowDivider())
                    codeRows.add(SettingsOmb.bodyText(ui, offer.hint ?: ""))
                }
                codeRows.add(ui.rowDivider())
                codeRows.add(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_devices_cancel_code),
                        null,
                        activity.getString(R.string.settings_w5_cancel),
                        Tone.DANGER,
                    ) { cancelOffer(offer) },
                )
                section(activity.getString(R.string.settings_w5_devices_code_section), codeRows)
                caption(activity.getString(R.string.settings_w5_devices_same_wifi, pairingHostLine()))
            } else {
                section(
                    null,
                    listOf<View>(
                        SettingsOmb.button(
                            ui,
                            if (pairingBusy) activity.getString(R.string.settings_w5_working)
                            else activity.getString(R.string.settings_w5_devices_create),
                            SettingsOmb.ButtonStyle.FILLED,
                            enabled = !pairingBusy,
                        ) { createOffer() },
                    ),
                )
            }
            pairingError?.let { caption(it) }
            if (open.isNotEmpty()) {
                val rows = ArrayList<View>(open.size)
                open.forEach { code ->
                    rows.add(
                        ui.baseRow(
                            title = code.code,
                            subtitle = if (code.expiresAt > 0) {
                                activity.getString(R.string.settings_w5_devices_code_expires, SettingsData.formatDay(code.expiresAt))
                            } else {
                                null
                            },
                            leading = ui.iconTile(R.drawable.ic_settings_devices),
                            trailing = SettingsOmb.button(
                                ui,
                                activity.getString(R.string.settings_w5_devices_revoke_code),
                                SettingsOmb.ButtonStyle.TEXT,
                                fillWidth = false,
                            ) { cancelOffer(code) },
                        ),
                    )
                }
                section(activity.getString(R.string.settings_w5_devices_open_codes), rows)
            } else if (data.data != null) {
                caption(activity.getString(R.string.settings_w5_devices_no_codes))
            }
            if (data.error != null) caption(data.error ?: "")

            // Tailscale: an exact, documented gap rather than a web row.
            section(
                activity.getString(R.string.settings_w5_devices_computer_title),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_devices_computer_body)),
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_devices_computer_get),
                        null,
                        activity.getString(R.string.settings_action_open),
                    ) { activity.openExternal(TAILSCALE_DOWNLOAD) },
                ),
            )

            section(
                activity.getString(R.string.settings_w5_devices_server_title),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_devices_server_body)),
                    ui.rowDivider(),
                    commandBlock(activity.getString(R.string.settings_w5_devices_server_anywhere), SERVER_ANYWHERE),
                    ui.rowDivider(),
                    commandBlock(activity.getString(R.string.settings_w5_devices_server_tailscale), SERVER_TAILSCALE),
                    ui.rowDivider(),
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_devices_server_hint)),
                ),
            )

            section(
                activity.getString(R.string.settings_w5_devices_cloud_title),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_devices_cloud_body)),
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_devices_cloud_open),
                        null,
                        activity.getString(R.string.settings_action_open),
                    ) { activity.showNativePage("plan", activity.str("settings_row_plan")) },
                ),
            )
        }
    }

    private fun pairingHostLine(): String = try {
        val host = java.net.URI(BackendClient.BASE).host
        "$host:${BackendClient.PORT}"
    } catch (_: Throwable) {
        BackendClient.BASE
    }

    private fun createOffer() {
        pairingBusy = true
        pairingError = null
        activity.redrawCurrentPage()
        Thread({
            val result = try {
                SettingsData.createPairing(
                    activity,
                    if (pairingScope == 1) listOf("client") else listOf("admin", "client"),
                )
            } catch (t: Throwable) {
                null
            }
            activity.runOnUiThread {
                pairingBusy = false
                if (result == null) {
                    pairingError = activity.getString(
                        R.string.settings_w5_devices_code_failed,
                        activity.getString(R.string.settings_error),
                    )
                } else {
                    pairingOffer = result
                    activity.toast(activity.getString(R.string.settings_w5_devices_code_created))
                    SettingsData.pairing.refresh(force = true)
                }
                activity.redrawCurrentPage()
            }
        }, "omb-settings-pairing").start()
    }

    private fun cancelOffer(offer: SettingsData.PairingOffer) {
        Thread({
            SettingsData.cancelPairing(activity, offer.id)
            activity.runOnUiThread {
                if (pairingOffer?.id == offer.id) pairingOffer = null
                activity.toast(activity.getString(R.string.settings_w5_devices_code_cancelled))
                SettingsData.pairing.refresh(force = true)
                activity.redrawCurrentPage()
            }
        }, "omb-settings-pairing").start()
    }

    // ------------------------------------------------------- provider sign-in

    private fun providerSignInPage(): View {
        val engines = SettingsData.engines
        activity.need(engines, PAGE_PROVIDER_SIGNIN, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(engines)
        }
        val data = engines.state.value
        return SettingsOmb.page(ui) {
            section(
                null,
                listOf<View>(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_providers_body))),
            )
            if (data.loading && data.data == null) {
                section(activity.getString(R.string.settings_w5_providers_title), listOf<View>(SettingsOmb.skeleton(ui, 3)))
            } else if (data.error != null && data.data == null) {
                section(
                    activity.getString(R.string.settings_w5_providers_title),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_row_ai),
                            data.error ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(engines, PAGE_PROVIDER_SIGNIN, force = true) },
                        ),
                    ),
                )
            } else {
                val all = data.data.orEmpty()
                val toSignIn = all.filter { it.ready && it.authenticated == false && it.hasAuth }
                val signedIn = all.filter { it.ready && it.authenticated == true }
                val missingCli = all.filter { it.needsCli && (it.installCommands.isNotEmpty() || it.cliDefault != null) }
                if (toSignIn.isEmpty() && signedIn.isEmpty() && missingCli.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_w5_providers_title),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.SETTINGS,
                                activity.getString(R.string.settings_w5_providers_empty),
                                activity.getString(R.string.settings_w5_providers_empty_body),
                            ),
                        ),
                    )
                }
                if (toSignIn.isNotEmpty()) {
                    val rows = ArrayList<View>(toSignIn.size)
                    toSignIn.forEach { engine ->
                        rows.add(
                            ui.baseRow(
                                title = engine.displayName,
                                subtitle = engine.reason.ifBlank { activity.getString(R.string.settings_w5_providers_ready) },
                                leading = ui.iconTile(R.drawable.ic_settings_ai),
                                trailing = SettingsOmb.button(
                                    ui,
                                    activity.getString(R.string.settings_w5_providers_signin),
                                    SettingsOmb.ButtonStyle.TEXT,
                                    fillWidth = false,
                                ) { openProviderSignIn(engine) },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_w5_providers_ready_section), rows)
                }
                if (signedIn.isNotEmpty()) {
                    val rows = ArrayList<View>(signedIn.size)
                    signedIn.forEach { engine ->
                        val canSignOut = engine.signOut && engine.hasAuth
                        rows.add(
                            ui.baseRow(
                                title = engine.displayName,
                                subtitle = engine.accountEmail
                                    ?: activity.getString(R.string.settings_ai_ready),
                                leading = ui.iconTile(R.drawable.ic_settings_ai),
                                trailing = if (canSignOut) {
                                    SettingsOmb.button(
                                        ui,
                                        activity.getString(R.string.settings_w5_providers_signout),
                                        SettingsOmb.ButtonStyle.TEXT,
                                        fillWidth = false,
                                    ) { confirmProviderSignOut(engine) }
                                } else {
                                    ui.statusPill(activity.getString(R.string.settings_ai_ready), Tone.SUCCESS)
                                },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_w5_providers_signed), rows)
                }
                if (missingCli.isNotEmpty()) {
                    val rows = ArrayList<View>(missingCli.size)
                    missingCli.forEach { engine ->
                        rows.add(
                            ui.baseRow(
                                title = engine.displayName,
                                subtitle = engine.reason.ifBlank { activity.getString(R.string.settings_w5_providers_missing) },
                                leading = ui.iconTile(R.drawable.ic_settings_transfer),
                                trailing = SettingsOmb.button(
                                    ui,
                                    activity.getString(R.string.settings_w5_providers_setup),
                                    SettingsOmb.ButtonStyle.TEXT,
                                    fillWidth = false,
                                ) { openProviderCli(engine) },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_w5_providers_missing_section), rows)
                }
            }
            caption(activity.getString(R.string.settings_w5_providers_hint))
        }
    }

    fun confirmProviderSignOut(engine: SettingsApi.Engine) {
        activity.confirm(
            activity.getString(R.string.settings_w5_providers_signout),
            activity.getString(R.string.settings_w5_providers_signout_confirm, engine.displayName),
            activity.getString(R.string.settings_w5_providers_signout),
            danger = true,
        ) {
            Thread({
                val result = try {
                    SettingsData.signOutProvider(activity, engine.instanceId)
                } catch (t: Throwable) {
                    SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
                }
                activity.runOnUiThread {
                    if (result.ok) {
                        activity.toast(activity.getString(R.string.settings_w5_providers_signed_out, engine.displayName))
                        refreshStores(SettingsData.engines, SettingsData.configRaw)
                    } else {
                        activity.toast(
                            activity.getString(
                                R.string.settings_w5_providers_signout_failed,
                                result.error ?: activity.getString(R.string.settings_error),
                            ),
                        )
                    }
                }
            }, "omb-settings-auth").start()
        }
    }

    /**
     * The provider's own sign-in as a sheet: start the flow, show its device code
     * (or the paste-code field), poll `auth/status` every 2 s and close on
     * success. Closing the sheet cancels a flow that is still waiting, like
     * leaving the web panel.
     */
    fun openProviderSignIn(engine: SettingsApi.Engine) {
        if (!engine.hasAuth) {
            activity.toast(activity.getString(R.string.settings_w5_providers_no_auth))
            return
        }
        var flow: SettingsData.ProviderAuthFlow? = null
        var error: String? = null
        var starting = true
        var closed = false
        var paste = ""
        lateinit var controller: OmbSheetController
        var poll: Runnable? = null
        var render: () -> Unit = {}

        fun stopPoll() {
            poll?.let { main.removeCallbacks(it) }
            poll = null
        }

        fun cancelIfWaiting() {
            val current = flow ?: return
            val id = current.flowId ?: return
            if (!current.waiting) return
            Thread({ SettingsData.cancelProviderAuth(activity, engine.instanceId, id) }, "omb-settings-auth").start()
        }

        fun finish(ok: Boolean, message: String?) {
            closed = true
            stopPoll()
            if (ok) {
                activity.toast(activity.getString(R.string.settings_w5_providers_succeeded, engine.displayName))
                refreshStores(SettingsData.engines, SettingsData.configRaw)
            } else if (message != null) {
                activity.toast(message)
            }
            controller.close()
        }

        fun schedulePoll() {
            stopPoll()
            if (closed) return
            val current = flow ?: return
            val id = current.flowId ?: return
            if (!current.waiting) return
            val run = object : Runnable {
                override fun run() {
                    if (closed) return
                    Thread({
                        val next = try {
                            SettingsData.providerAuthStatus(activity, engine.instanceId, id)
                        } catch (t: Throwable) {
                            null
                        }
                        activity.runOnUiThread {
                            if (closed) return@runOnUiThread
                            if (next == null) {
                                schedulePoll()
                                return@runOnUiThread
                            }
                            flow = next
                            if (next.succeeded) {
                                finish(true, null)
                                return@runOnUiThread
                            }
                            if (next.finished) {
                                error = activity.getString(
                                    R.string.settings_w5_providers_failed,
                                    next.reason ?: next.phase,
                                )
                                render()
                                return@runOnUiThread
                            }
                            render()
                            schedulePoll()
                        }
                    }, "omb-settings-auth").start()
                }
            }
            poll = run
            main.postDelayed(run, 2_000)
        }

        fun startFlow() {
            if (closed) return
            starting = true
            error = null
            render()
            Thread({
                val next = try {
                    SettingsData.startProviderAuth(activity, engine.instanceId)
                } catch (t: Throwable) {
                    null
                }
                activity.runOnUiThread {
                    if (closed) return@runOnUiThread
                    starting = false
                    if (next == null) {
                        error = activity.getString(R.string.settings_w5_providers_failed, activity.getString(R.string.settings_error))
                        render()
                    } else {
                        flow = next
                        render()
                        if (next.succeeded) {
                            finish(true, null)
                        } else if (next.waiting) {
                            schedulePoll()
                        } else {
                            error = activity.getString(R.string.settings_w5_providers_failed, next.reason ?: next.phase)
                            render()
                        }
                    }
                }
            }, "omb-settings-auth").start()
        }

        fun pasteCode() {
            val current = flow ?: return
            val id = current.flowId ?: return
            val code = paste.trim()
            if (code.isBlank()) return
            starting = true
            error = null
            render()
            Thread({
                val next = try {
                    SettingsData.completeProviderAuth(activity, engine.instanceId, id, code)
                } catch (t: Throwable) {
                    null
                }
                activity.runOnUiThread {
                    if (closed) return@runOnUiThread
                    starting = false
                    if (next == null) {
                        error = activity.getString(R.string.settings_w5_providers_failed, activity.getString(R.string.settings_error))
                        render()
                    } else {
                        flow = next
                        render()
                        if (next.succeeded) finish(true, null) else schedulePoll()
                    }
                }
            }, "omb-settings-auth").start()
        }

        render = {
            if (closed) {
                // Nothing to paint once the sheet is gone.
            } else {
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            val current = flow
            val card = ui.card()
            card.addView(
                SettingsOmb.statusHero(
                    ui,
                    engine.displayName,
                    when {
                        starting -> activity.getString(R.string.settings_w5_providers_signin_starting)
                        current?.userCode != null -> activity.getString(R.string.settings_w5_providers_code_hint)
                        current?.succeeded == true -> activity.getString(R.string.settings_w5_providers_succeeded, engine.displayName)
                        current?.waiting == true -> activity.getString(R.string.settings_w5_providers_paste_hint)
                        else -> activity.getString(R.string.settings_w5_providers_waiting)
                    },
                    when {
                        current?.succeeded == true -> Tone.SUCCESS
                        error != null -> Tone.DANGER
                        else -> Tone.WARNING
                    },
                ),
            )
            if (current?.userCode != null) {
                card.addView(ui.rowDivider())
                card.addView(
                    LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                        addView(
                            ui.text(
                                activity.getString(R.string.settings_w5_providers_code),
                                ui.theme.type.caption,
                                ui.theme.colors.faint,
                            ),
                        )
                        addView(SettingsOmb.codeText(ui, current.userCode ?: ""))
                    },
                )
            }
            val url = current?.authorizationUrl
            if (!url.isNullOrBlank()) {
                card.addView(ui.rowDivider())
                card.addView(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_providers_open_page),
                        url,
                        activity.getString(R.string.settings_action_open),
                    ) { activity.openExternal(url) },
                )
                card.addView(ui.rowDivider())
                card.addView(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_copy_link),
                        null,
                        activity.getString(R.string.settings_w5_copy),
                    ) { copy(url) },
                )
            }
            if (current != null && current.waiting && current.userCode == null) {
                card.addView(ui.rowDivider())
                card.addView(
                    ui.textFieldRow(
                        title = activity.getString(R.string.settings_w5_providers_paste),
                        value = paste,
                        onChanged = { typed -> paste = typed },
                        maxLength = 512,
                    ),
                )
            }
            if (starting) {
                column.addView(card)
                column.addView(
                    LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                        addView(SettingsOmb.progressBar(ui, null))
                    },
                )
            } else {
                column.addView(card)
            }
            error?.let { column.addView(SettingsOmb.caption(ui, it)) }
            if (current != null && current.waiting && current.userCode == null) {
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_providers_continue), SettingsOmb.ButtonStyle.FILLED) {
                        pasteCode()
                    },
                )
            }
            if (current != null && current.waiting) {
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_providers_check_now), SettingsOmb.ButtonStyle.OUTLINED) {
                        val id = current.flowId ?: return@button
                        Thread({
                            val next = try {
                                SettingsData.providerAuthStatus(activity, engine.instanceId, id)
                            } catch (t: Throwable) {
                                null
                            }
                            activity.runOnUiThread {
                                if (closed) return@runOnUiThread
                                if (next != null) {
                                    flow = next
                                    if (next.succeeded) {
                                        finish(true, null)
                                        return@runOnUiThread
                                    }
                                }
                                render()
                            }
                        }, "omb-settings-auth").start()
                    },
                )
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_providers_cancel), SettingsOmb.ButtonStyle.TEXT) {
                        val id = current.flowId
                        closed = true
                        stopPoll()
                        if (id != null) {
                            Thread({ SettingsData.cancelProviderAuth(activity, engine.instanceId, id) }, "omb-settings-auth").start()
                        }
                        activity.toast(activity.getString(R.string.settings_w5_providers_cancelled))
                        controller.close()
                    },
                )
            }
            if (error != null || (current != null && current.finished && !current.succeeded)) {
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_providers_signin), SettingsOmb.ButtonStyle.FILLED) {
                        flow = null
                        startFlow()
                    },
                )
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_close), SettingsOmb.ButtonStyle.TEXT) {
                        closed = true
                        stopPoll()
                        controller.close()
                    },
                )
            }
            controller.setContent(OmbSheet.page(ui) { host -> host.addView(column) })
            }
        }

        val config = OmbSheetConfig(
            "${engine.displayName} · ${activity.getString(R.string.settings_w5_providers_signin)}",
            OmbSheetDetent.FULL,
        )
        controller = activity.presentSheet(config, onDismissed = {
            closed = true
            stopPoll()
            cancelIfWaiting()
        }) {
            // The controller is assigned after this lambda returns: paint and
            // start on the next main-loop turn so setContent has its controller.
            main.post {
                if (!closed) {
                    render()
                    startFlow()
                }
            }
            OmbSheet.page(ui) { }
        }
    }

    /** The CLI setup sheet: install command(s), docs, sign-in command, and the binary probe the web "Set CLI" runs. */
    fun openProviderCli(engine: SettingsApi.Engine) {
        var cli = engine.cli ?: engine.cliDefault.orEmpty()
        var status: String? = null
        var busy = false
        var candidates: List<String>? = engine.cliCandidates
        var candidatesRequested = false
        lateinit var controller: OmbSheetController

        fun render() {
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            column.addView(
                SettingsOmb.bodyText(
                    ui,
                    activity.getString(R.string.settings_w5_cli_body, engine.displayName),
                ),
            )
            val commands = engine.installCommands
            if (commands.isEmpty()) {
                column.addView(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_cli_command_none)))
            } else {
                val card = ui.card()
                var first = true
                for ((platform, command) in commands) {
                    if (!first) card.addView(ui.rowDivider())
                    first = false
                    card.addView(commandBlock(platformLabel(platform), command))
                }
                column.addView(card)
            }
            val docs = engine.docsUrl
            if (!docs.isNullOrBlank()) {
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_cli_docs), SettingsOmb.ButtonStyle.OUTLINED) {
                        activity.openExternal(docs)
                    },
                )
            }
            val signInCommand = engine.signInCommand
            if (!signInCommand.isNullOrBlank()) {
                column.addView(captionLine(activity.getString(R.string.settings_w5_cli_signin_command)))
                column.addView(commandBlock("", signInCommand))
            }
            column.addView(captionLine(activity.getString(R.string.settings_w5_cli_binary_hint)))
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_cli_binary),
                    value = cli,
                    onChanged = { typed -> cli = typed },
                    maxLength = 512,
                    resetValue = engine.cliDefault,
                ),
            )
            val found = candidates
            if (!found.isNullOrEmpty()) {
                card.addView(ui.rowDivider())
                card.addView(
                    ui.selectRow(
                        title = activity.getString(R.string.settings_w5_cli_candidates),
                        options = found,
                        selected = found.indexOf(cli).coerceAtLeast(0),
                        onSelect = { index ->
                            cli = found[index]
                            render()
                        },
                    ),
                )
            }
            column.addView(card)
            status?.let { column.addView(SettingsOmb.caption(ui, it)) }
            column.addView(
                SettingsOmb.button(
                    ui,
                    if (busy) activity.getString(R.string.settings_w5_cli_busy) else activity.getString(R.string.settings_w5_cli_test),
                    SettingsOmb.ButtonStyle.FILLED,
                    enabled = !busy && cli.isNotBlank(),
                ) {
                    if (busy || cli.isBlank()) return@button
                    busy = true
                    status = activity.getString(R.string.settings_w5_cli_testing)
                    render()
                    Thread({
                        val probe = try {
                            SettingsData.cliTest(activity, cli.trim(), engine.driverKind)
                        } catch (t: Throwable) {
                            SettingsData.CliProbe(false, t.message)
                        }
                        var saved = false
                        var message: String? = null
                        if (probe.ok) {
                            val result = SettingsData.setProviderCli(activity, engine.instanceId, cli.trim())
                            saved = result.ok
                            if (!result.ok) message = result.error
                        } else {
                            message = probe.message
                        }
                        activity.runOnUiThread {
                            busy = false
                            if (saved) {
                                controller.close()
                                activity.toast(activity.getString(R.string.settings_w5_cli_saved))
                                refreshStores(SettingsData.engines, SettingsData.configRaw)
                            } else {
                                status = activity.getString(
                                    R.string.settings_w5_cli_test_failed,
                                    message ?: activity.getString(R.string.settings_error),
                                )
                                render()
                            }
                        }
                    }, "omb-settings-cli").start()
                },
            )
            controller.setContent(OmbSheet.page(ui) { host -> host.addView(column) })
        }

        controller = activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_w5_cli_title, engine.displayName), OmbSheetDetent.FULL),
        ) {
            main.post {
                render()
                if (!candidatesRequested) {
                    candidatesRequested = true
                    Thread({
                        val found = try {
                            SettingsData.cliCandidates(activity, engine.cliDefault)
                        } catch (_: Throwable) {
                            emptyList()
                        }
                        activity.runOnUiThread {
                            if (found.isNotEmpty()) {
                                candidates = found
                                render()
                            }
                        }
                    }, "omb-settings-cli").start()
                }
            }
            OmbSheet.page(ui) { }
        }
    }

    private fun platformLabel(platform: String): String = when (platform) {
        "darwin" -> "macOS"
        "win32" -> "Windows"
        "linux" -> "Linux"
        "android" -> "Android"
        else -> platform
    }

    // ------------------------------------------------------- linked managers

    private fun vaultManagersPage(): View {
        val logins = SettingsData.logins
        activity.need(logins, PAGE_VAULT_MANAGERS, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(logins)
        }
        val data = logins.state.value
        return SettingsOmb.page(ui) {
            section(
                null,
                listOf<View>(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_managers_body))),
            )
            if (data.loading && data.data == null) {
                section(activity.getString(R.string.settings_w5_managers_title), listOf<View>(SettingsOmb.skeleton(ui, 3)))
            } else if (data.error != null && data.data == null) {
                section(
                    activity.getString(R.string.settings_w5_managers_title),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_w5_managers_title),
                            activity.getString(R.string.settings_w5_managers_error, data.error ?: ""),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(logins, PAGE_VAULT_MANAGERS, force = true) },
                        ),
                    ),
                )
            } else {
                val managers = data.data ?: SettingsData.LoginsData(
                    SettingsData.VaultManager(false, null, emptyList(), 0, null, null),
                    SettingsData.VaultManager(false, null, emptyList(), 0, null, null),
                    SettingsData.VaultManager(false, null, emptyList(), 0, null, null),
                )
                section(activity.getString(R.string.settings_w5_managers_1p), onePasswordRows(managers.onePassword))
                section(activity.getString(R.string.settings_w5_managers_bw), bitwardenRows(managers.bitwarden))
                section(activity.getString(R.string.settings_w5_managers_bws), bitwardenSecretsRows(managers.bitwardenSecrets))
            }
            managerError?.let { caption(it) }
            caption(activity.getString(R.string.settings_w5_managers_team))
        }
    }

    private fun managerStatusLine(manager: SettingsData.VaultManager): String = when {
        manager.connected -> activity.getString(R.string.settings_w5_managers_connected)
        else -> activity.getString(R.string.settings_w5_managers_not_connected)
    }

    private fun onePasswordRows(manager: SettingsData.VaultManager): List<View> {
        val rows = ArrayList<View>()
        rows.add(
            SettingsOmb.statusHero(
                ui,
                activity.getString(R.string.settings_w5_managers_1p),
                managerStatusLine(manager),
                if (manager.connected) Tone.SUCCESS else Tone.NEUTRAL,
            ),
        )
        if (manager.connected) {
            if (manager.vaults.isNotEmpty()) {
                rows.add(ui.rowDivider())
                rows.add(
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_w5_managers_vaults),
                        manager.vaults.joinToString(", "),
                        maxLines = 4,
                    ),
                )
            }
            if (manager.items > 0) {
                rows.add(ui.rowDivider())
                rows.add(
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_w5_managers_items),
                        manager.items.toString(),
                        mono = true,
                    ),
                )
            }
            if (!manager.message.isNullOrBlank()) {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.bodyText(ui, manager.message ?: ""))
            }
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_refresh),
                    null,
                    activity.getString(R.string.settings_w5_refresh),
                ) {
                    managerAction(
                        R.string.settings_w5_managers_1p,
                        { SettingsData.refreshOnePassword(activity) },
                    )
                },
            )
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_disconnect),
                    null,
                    activity.getString(R.string.settings_w5_managers_disconnect),
                    Tone.DANGER,
                ) { confirmManagerDisconnect(activity.getString(R.string.settings_w5_managers_1p), { SettingsData.disconnectOnePassword(activity) }) },
            )
        } else {
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_connect),
                    activity.getString(R.string.settings_w5_managers_1p_guide),
                    activity.getString(R.string.settings_w5_managers_connect),
                ) { onePasswordConnectSheet() },
            )
        }
        return rows
    }

    private fun bitwardenRows(manager: SettingsData.VaultManager): List<View> {
        val rows = ArrayList<View>()
        rows.add(
            SettingsOmb.statusHero(
                ui,
                activity.getString(R.string.settings_w5_managers_bw),
                managerStatusLine(manager),
                if (manager.connected) Tone.SUCCESS else Tone.NEUTRAL,
            ),
        )
        if (manager.connected) {
            manager.server?.let {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.infoRow(ui, activity.getString(R.string.settings_w5_managers_server), it))
            }
            manager.account?.let {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.infoRow(ui, activity.getString(R.string.settings_w5_managers_account), it))
            }
            if (manager.items > 0) {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.infoRow(ui, activity.getString(R.string.settings_w5_managers_items), manager.items.toString(), mono = true))
            }
            if (!manager.message.isNullOrBlank()) {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.bodyText(ui, manager.message ?: ""))
            }
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_refresh),
                    null,
                    activity.getString(R.string.settings_w5_refresh),
                ) { managerAction(R.string.settings_w5_managers_bw, { SettingsData.refreshBitwarden(activity) }) },
            )
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_disconnect),
                    null,
                    activity.getString(R.string.settings_w5_managers_disconnect),
                    Tone.DANGER,
                ) { confirmManagerDisconnect(activity.getString(R.string.settings_w5_managers_bw), { SettingsData.disconnectBitwarden(activity) }) },
            )
        } else {
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_connect),
                    activity.getString(R.string.settings_w5_managers_bw_guide),
                    activity.getString(R.string.settings_w5_managers_connect),
                ) { bitwardenConnectSheet() },
            )
        }
        return rows
    }

    private fun bitwardenSecretsRows(manager: SettingsData.VaultManager): List<View> {
        val rows = ArrayList<View>()
        rows.add(
            SettingsOmb.statusHero(
                ui,
                activity.getString(R.string.settings_w5_managers_bws),
                managerStatusLine(manager),
                if (manager.connected) Tone.SUCCESS else Tone.NEUTRAL,
            ),
        )
        if (manager.connected) {
            manager.server?.let {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.infoRow(ui, activity.getString(R.string.settings_w5_managers_server), it))
            }
            if (manager.items > 0) {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.infoRow(ui, activity.getString(R.string.settings_w5_managers_items), manager.items.toString(), mono = true))
            }
            if (!manager.message.isNullOrBlank()) {
                rows.add(ui.rowDivider())
                rows.add(SettingsOmb.bodyText(ui, manager.message ?: ""))
            }
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_refresh),
                    null,
                    activity.getString(R.string.settings_w5_refresh),
                ) { managerAction(R.string.settings_w5_managers_bws, { SettingsData.refreshBitwardenSecrets(activity) }) },
            )
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_disconnect),
                    null,
                    activity.getString(R.string.settings_w5_managers_disconnect),
                    Tone.DANGER,
                ) {
                    confirmManagerDisconnect(
                        activity.getString(R.string.settings_w5_managers_bws),
                        { SettingsData.disconnectBitwardenSecrets(activity) },
                    )
                },
            )
        } else {
            rows.add(ui.rowDivider())
            rows.add(
                SettingsOmb.actionRow(
                    ui,
                    activity.getString(R.string.settings_w5_managers_connect),
                    activity.getString(R.string.settings_w5_managers_bws_guide),
                    activity.getString(R.string.settings_w5_managers_connect),
                ) { bitwardenSecretsConnectSheet() },
            )
        }
        return rows
    }

    private fun managerAction(labelRes: Int, action: () -> SettingsApi.Result) {
        val label = activity.getString(labelRes)
        Thread({
            val result = try {
                action()
            } catch (t: Throwable) {
                SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (result.ok) {
                    managerError = null
                    activity.toast(activity.getString(R.string.settings_w5_managers_refreshed, label))
                    refreshStores(SettingsData.logins, SettingsData.vault)
                } else {
                    managerError = activity.getString(
                        R.string.settings_w5_managers_failed,
                        result.error ?: activity.getString(R.string.settings_error),
                    )
                    activity.redrawCurrentPage()
                }
            }
        }, "omb-settings-managers").start()
    }

    private fun confirmManagerDisconnect(label: String, action: () -> SettingsApi.Result) {
        activity.confirm(
            activity.getString(R.string.settings_w5_managers_disconnect),
            activity.getString(R.string.settings_w5_managers_disconnect_confirm, label),
            activity.getString(R.string.settings_w5_managers_disconnect),
            danger = true,
        ) {
            Thread({
                val result = try {
                    action()
                } catch (t: Throwable) {
                    SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
                }
                activity.runOnUiThread {
                    if (result.ok) {
                        activity.toast(activity.getString(R.string.settings_w5_managers_disconnected, label))
                        refreshStores(SettingsData.logins, SettingsData.vault)
                    } else {
                        activity.toast(activity.getString(R.string.settings_w5_managers_failed, result.error ?: ""))
                    }
                }
            }, "omb-settings-managers").start()
        }
    }

    private fun onePasswordConnectSheet() {
        val token = arrayOf("")
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_w5_managers_1p), OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            column.addView(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_managers_1p_guide)))
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_1p_token),
                    value = "",
                    onChanged = { typed -> token[0] = typed },
                    maxLength = 8192,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            column.addView(card)
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_w5_managers_connect), SettingsOmb.ButtonStyle.FILLED) {
                    val value = token[0].trim()
                    if (value.isBlank()) return@button
                    sheet.close()
                    connectManager(
                        activity.getString(R.string.settings_w5_managers_1p),
                        { SettingsData.connectOnePassword(activity, value) },
                    )
                },
            )
            OmbSheet.page(ui) { host -> host.addView(column) }
        }
    }

    private fun bitwardenConnectSheet() {
        val server = arrayOf("")
        val client = arrayOf("")
        val secret = arrayOf("")
        val password = arrayOf("")
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_w5_managers_bw), OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            column.addView(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_managers_bw_guide)))
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_bw_server),
                    value = "",
                    onChanged = { typed -> server[0] = typed },
                    maxLength = 512,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_bw_client),
                    value = "",
                    onChanged = { typed -> client[0] = typed },
                    maxLength = 256,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_bw_secret),
                    value = "",
                    onChanged = { typed -> secret[0] = typed },
                    maxLength = 256,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_bw_password),
                    value = "",
                    onChanged = { typed -> password[0] = typed },
                    maxLength = 1024,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            column.addView(card)
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_w5_managers_connect), SettingsOmb.ButtonStyle.FILLED) {
                    if (server[0].isBlank() || client[0].isBlank() || secret[0].isBlank() || password[0].isBlank()) return@button
                    sheet.close()
                    connectManager(
                        activity.getString(R.string.settings_w5_managers_bw),
                        {
                            SettingsData.connectBitwarden(
                                activity,
                                server[0].trim(),
                                client[0].trim(),
                                secret[0].trim(),
                                password[0],
                            )
                        },
                    )
                },
            )
            OmbSheet.page(ui) { host -> host.addView(column) }
        }
    }

    private fun bitwardenSecretsConnectSheet() {
        val server = arrayOf("")
        val token = arrayOf("")
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_w5_managers_bws), OmbSheetDetent.FULL),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            column.addView(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_managers_bws_guide)))
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_bw_server),
                    value = "",
                    onChanged = { typed -> server[0] = typed },
                    maxLength = 512,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI,
                ),
            )
            card.addView(ui.rowDivider())
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_w5_managers_bws_token),
                    value = "",
                    onChanged = { typed -> token[0] = typed },
                    maxLength = 4096,
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            column.addView(card)
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_w5_managers_connect), SettingsOmb.ButtonStyle.FILLED) {
                    if (server[0].isBlank() || token[0].isBlank()) return@button
                    sheet.close()
                    connectManager(
                        activity.getString(R.string.settings_w5_managers_bws),
                        { SettingsData.connectBitwardenSecrets(activity, server[0].trim(), token[0].trim()) },
                    )
                },
            )
            OmbSheet.page(ui) { host -> host.addView(column) }
        }
    }

    private fun connectManager(label: String, action: () -> SettingsApi.Result) {
        Thread({
            val result = try {
                action()
            } catch (t: Throwable) {
                SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (result.ok) {
                    managerError = null
                    activity.toast(activity.getString(R.string.settings_w5_managers_connected_ok, label))
                } else {
                    managerError = activity.getString(
                        R.string.settings_w5_managers_failed,
                        result.error ?: activity.getString(R.string.settings_error),
                    )
                }
                refreshStores(SettingsData.logins, SettingsData.vault)
            }
        }, "omb-settings-managers").start()
    }

    // ---------------------------------------------------------- usage traces

    private fun usageTracesPage(): View {
        val traces = SettingsData.traces
        val insights = SettingsData.insights
        activity.need(traces, PAGE_USAGE_TRACES, force = true)
        activity.need(insights, PAGE_USAGE_TRACES)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            traces.refresh(force = true)
            insights.refresh(force = true)
        }
        val data = traces.state.value
        val insightData = insights.state.value
        val page = data.data
        val key = page?.let { "${it.fromDay}/${it.toDay}" }
        if (key != null && key != tracePageKey) {
            tracePageKey = key
            traceExtra = ArrayList()
            traceNext = page.next
        }
        val roots = ArrayList<SettingsData.TraceRootRow>()
        roots.addAll(page?.roots.orEmpty())
        roots.addAll(traceExtra)
        val next = traceNext ?: page?.next

        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_w5_traces_period),
                listOf<View>(
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_w5_traces_period),
                        subtitle = page?.let { activity.getString(R.string.settings_w5_traces_window, it.fromDay, it.toDay) },
                        options = listOf(
                            activity.getString(R.string.settings_w5_traces_period_7),
                            activity.getString(R.string.settings_w5_traces_period_30),
                        ),
                        selected = if (SettingsData.traceWindowDays <= 7) 0 else 1,
                        onSelect = { index -> SettingsData.setTraceWindow(if (index == 0) 7 else 30) },
                        forceFull = true,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        if (exportBusy) activity.getString(R.string.settings_w5_working) else activity.getString(R.string.settings_w5_traces_export),
                        activity.getString(R.string.settings_w5_traces_export_hint),
                        activity.getString(R.string.settings_action_export),
                    ) { if (!exportBusy) exportCsv() },
                ),
            )
            if (insightData.loading && insightData.data == null) {
                section(activity.getString(R.string.settings_w5_traces_insights), listOf<View>(SettingsOmb.skeleton(ui, 1)))
            } else if (insightData.data != null) {
                val insight = insightData.data
                section(
                    activity.getString(R.string.settings_w5_traces_insights),
                    listOf<View>(
                        SettingsOmb.statRow(
                            ui,
                            SettingsOmb.stat(ui, activity.getString(R.string.settings_w5_traces_tokens), SettingsData.formatTokens((insight?.input ?: 0L) + (insight?.output ?: 0L))),
                            SettingsOmb.stat(ui, activity.getString(R.string.settings_w5_traces_turns), (insight?.turns ?: 0L).toString()),
                            SettingsOmb.stat(ui, activity.getString(R.string.settings_w5_traces_errors), (insight?.errors ?: 0L).toString()),
                            SettingsOmb.stat(ui, activity.getString(R.string.settings_w5_traces_duration), durationText(insight?.durationMs ?: 0L)),
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_w5_traces_active_days),
                            "${insight?.activeDays ?: 0L}/${insight?.days ?: 0L}",
                            mono = true,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_w5_traces_cost),
                            SettingsData.formatUsd(insight?.costUsd),
                            mono = true,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_w5_traces_unpriced),
                            (insight?.unpriced ?: 0L).toString(),
                            mono = true,
                        ),
                    ),
                )
            } else if (insightData.error != null) {
                caption(insightData.error ?: "")
            }

            when {
                data.loading && page == null -> section(
                    activity.getString(R.string.settings_w5_traces_runs),
                    listOf<View>(SettingsOmb.skeleton(ui, 4)),
                )
                data.error != null && page == null -> section(
                    activity.getString(R.string.settings_w5_traces_runs),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_w5_traces_runs),
                            activity.getString(R.string.settings_w5_traces_error_state, data.error ?: ""),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(traces, PAGE_USAGE_TRACES, force = true) },
                        ),
                    ),
                )
                roots.isEmpty() -> section(
                    activity.getString(R.string.settings_w5_traces_runs),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.DATA,
                            activity.getString(R.string.settings_w5_traces_empty),
                            activity.getString(R.string.settings_w5_traces_empty_body),
                        ),
                    ),
                )
                else -> {
                    val rows = ArrayList<View>(roots.size + 1)
                    roots.forEach { root ->
                        rows.add(traceRow(root))
                    }
                    if (next != null) {
                        rows.add(
                            SettingsOmb.actionRow(
                                ui,
                                if (tracesLoadingMore) activity.getString(R.string.settings_w5_working)
                                else activity.getString(R.string.settings_w5_traces_more),
                                null,
                                activity.getString(R.string.settings_w5_load),
                            ) { if (!tracesLoadingMore) loadMoreTraces(next) },
                        )
                    }
                    section(activity.getString(R.string.settings_w5_traces_runs), rows)
                    if (roots.any { !it.timed }) {
                        caption(activity.getString(R.string.settings_w5_traces_untimed))
                    }
                }
            }
            caption(activity.getString(R.string.settings_w5_traces_hint_line))
        }
    }

    private fun traceRow(root: SettingsData.TraceRootRow): View {
        val title = traceTitle(root)
        val line = buildString {
            append(SettingsData.formatDay(root.startedAt))
            if (root.timed) append(" · ").append(durationText(root.durationMs))
            append(" · ").append(SettingsData.formatTokens(root.tokens)).append(" tokens")
            if (root.errors > 0) append(" · ").append(activity.getString(R.string.settings_w5_traces_errors_count, root.errors))
        }
        return ui.baseRow(
            title = title,
            subtitle = line,
            leading = ui.iconTile(R.drawable.ic_surface_usage),
            trailing = if (root.running) {
                ui.statusPill(activity.getString(R.string.settings_w5_traces_running), Tone.WARNING)
            } else if (root.errors > 0) {
                ui.statusPill(activity.getString(R.string.settings_w5_traces_errors_count, root.errors), Tone.DANGER)
            } else {
                SettingsData.formatUsd(root.costUsd).let { ui.text(it, ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 1) }
            },
            onClick = { openTrace(root) },
        )
    }

    private fun traceTitle(root: SettingsData.TraceRootRow): String {
        if (root.title.isNotBlank()) return root.title
        if (root.botNames.isNotEmpty()) return root.botNames.joinToString(", ")
        return when (root.source) {
            "person" -> activity.getString(R.string.settings_w5_traces_source_person)
            "owner" -> activity.getString(R.string.settings_w5_traces_source_owner)
            "bot" -> activity.getString(R.string.settings_w5_traces_source_bot)
            else -> activity.getString(R.string.settings_w5_traces_detail)
        }
    }

    private fun loadMoreTraces(offset: Int) {
        tracesLoadingMore = true
        activity.redrawCurrentPage()
        Thread({
            val chunk = try {
                SettingsData.moreTraces(activity, offset)
            } catch (_: Throwable) {
                null
            }
            activity.runOnUiThread {
                tracesLoadingMore = false
                if (chunk == null) {
                    activity.toast(activity.getString(R.string.settings_w5_traces_error_state, activity.getString(R.string.settings_error)))
                } else {
                    traceExtra.addAll(chunk.roots)
                    traceNext = chunk.next
                }
                activity.redrawCurrentPage()
            }
        }, "omb-settings-traces").start()
    }

    private fun exportCsv() {
        exportBusy = true
        activity.redrawCurrentPage()
        Thread({
            var shared = false
            var error: String? = null
            var name = ""
            try {
                val file = SettingsData.exportUsageCsv(activity)
                name = file.name
                shared = DiagnosticsExporter.share(activity, file, "text/csv", file.name)
            } catch (t: Throwable) {
                error = t.message ?: t.javaClass.simpleName
            }
            activity.runOnUiThread {
                exportBusy = false
                if (error != null) {
                    activity.toast(activity.getString(R.string.settings_w5_traces_export_failed, error))
                } else {
                    activity.toast(activity.getString(R.string.settings_w5_traces_exported, name))
                }
                activity.redrawCurrentPage()
            }
        }, "omb-settings-csv").start()
    }

    // ---------------------------------------------------------- one run detail

    private fun usageTracePage(): View {
        val id = traceId
        if (id == null) {
            return SettingsOmb.page(ui) {
                section(
                    null,
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.DATA,
                            activity.getString(R.string.settings_w5_traces_empty),
                            activity.getString(R.string.settings_w5_traces_empty_body),
                            activity.getString(R.string.settings_w5_back_to_runs),
                            { activity.showNativePage(PAGE_USAGE_TRACES, activity.getString(R.string.settings_w5_traces_title)) },
                        ),
                    ),
                )
            }
        }
        if (!traceDetailRequested) {
            traceDetailRequested = true
            traceDetailLoading = true
            Thread({
                val detail = try {
                    SettingsData.loadTraceDetail(activity, id, traceAt)
                } catch (t: Throwable) {
                    null
                }
                activity.runOnUiThread {
                    traceDetailLoading = false
                    if (detail == null) {
                        traceDetailError = activity.getString(
                            R.string.settings_w5_traces_load_failed,
                            activity.getString(R.string.settings_error),
                        )
                    } else {
                        traceDetail = detail
                        traceDetailError = null
                    }
                    activity.redrawCurrentPage()
                }
            }, "omb-settings-trace").start()
        }
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            traceDetailRequested = false
            traceDetail = null
            activity.redrawCurrentPage()
        }
        val detail = traceDetail
        return SettingsOmb.page(ui) {
            if (traceDetailLoading && detail == null) {
                section(null, listOf<View>(SettingsOmb.skeleton(ui, 3)))
                caption(activity.getString(R.string.settings_w5_traces_loading))
            } else if (detail == null) {
                section(
                    null,
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_w5_traces_detail),
                            traceDetailError ?: activity.getString(R.string.settings_error),
                            activity.getString(R.string.settings_check_again),
                            {
                                traceDetailRequested = false
                                activity.redrawCurrentPage()
                            },
                        ),
                    ),
                )
            } else {
                val root = detail.root
                section(
                    activity.getString(R.string.settings_w5_traces_detail),
                    listOf<View>(
                        SettingsOmb.statusHero(
                            ui,
                            traceTitle(root),
                            buildString {
                                append(SettingsData.formatDay(root.startedAt))
                                if (root.durationMs > 0) append(" · ").append(durationText(root.durationMs))
                                if (root.botNames.isNotEmpty()) append(" · ").append(root.botNames.joinToString(", "))
                            },
                            if (root.errors > 0) Tone.DANGER else Tone.SUCCESS,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_w5_traces_status),
                            root.usageStatus.ifBlank { if (root.running) activity.getString(R.string.settings_w5_traces_running) else "-" },
                            mono = true,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_w5_traces_tokens),
                            "${root.input} + ${SettingsData.formatTokens((root.tokens - root.input).coerceAtLeast(0L))}",
                            mono = true,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_w5_traces_cost),
                            SettingsData.formatUsd(root.costUsd),
                            mono = true,
                        ),
                    ),
                )
                if (detail.turns.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_w5_traces_turned),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.DATA,
                                activity.getString(R.string.settings_w5_traces_no_turns),
                                activity.getString(R.string.settings_w5_traces_no_turns_body),
                            ),
                        ),
                    )
                } else {
                    val rows = ArrayList<View>(detail.turns.size)
                    detail.turns.forEach { turn ->
                        rows.add(turnRow(turn))
                    }
                    section(activity.getString(R.string.settings_w5_traces_turned), rows)
                }
                val steps = detail.turns.flatMap { it.steps }
                if (steps.isNotEmpty()) {
                    val stepRows = ArrayList<View>(steps.size)
                    steps.forEachIndexed { index, step ->
                        stepRows.add(
                            SettingsOmb.infoRow(
                                ui,
                                activity.getString(R.string.settings_w5_traces_step, index + 1),
                                "${durationText((step.endedAt ?: step.startedAt) - step.startedAt)} · ${SettingsData.formatTokens(step.tokenTotal)} tokens",
                                mono = true,
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_w5_traces_steps), stepRows)
                }
                caption(activity.getString(R.string.settings_w5_traces_hint_line))
            }
        }
    }

    private fun turnRow(turn: SettingsData.TraceTurnRow): View = ui.baseRow(
        title = turn.botName.ifBlank { activity.getString(R.string.settings_w5_traces_source_bot) } + " · " + turn.model,
        subtitle = buildString {
            append(SettingsData.formatDay(turn.startedAt))
            append(" · ").append(durationText(turn.durationMs))
            append(" · ").append(SettingsData.formatTokens(turn.input + turn.output)).append(" tokens")
            if (turn.steps.isNotEmpty()) append(" · ").append(activity.getString(R.string.settings_w5_traces_step_count, turn.steps.size))
        },
        leading = ui.iconTile(R.drawable.ic_settings_ai),
        trailing = if (turn.status.isNotBlank() && turn.status != "ok") {
            ui.statusPill(turn.status, Tone.DANGER)
        } else {
            SettingsData.formatUsd(turn.costUsd).let { ui.text(it, ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 1) }
        },
    )

    // ------------------------------------------------------------- custom themes

    private fun themesPage(): View {
        val themes = SettingsData.themes
        activity.need(themes, PAGE_THEMES, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(themes)
        }
        val data = themes.state.value
        return SettingsOmb.page(ui) {
            section(
                null,
                listOf<View>(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_themes_body))),
            )
            if (data.loading && data.data == null) {
                section(activity.getString(R.string.settings_w5_themes_title), listOf<View>(SettingsOmb.skeleton(ui, 2)))
            } else if (data.error != null && data.data == null) {
                section(
                    activity.getString(R.string.settings_w5_themes_title),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_w5_themes_title),
                            activity.getString(R.string.settings_w5_themes_load_failed, data.error ?: ""),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(themes, PAGE_THEMES, force = true) },
                        ),
                    ),
                )
            } else {
                val themesData = data.data ?: SettingsData.ThemesData(null, emptyList(), emptyList())
                if (themesData.themes.isEmpty()) {
                    section(
                        activity.getString(R.string.settings_w5_themes_title),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.SETTINGS,
                                activity.getString(R.string.settings_w5_themes_empty),
                                activity.getString(R.string.settings_w5_themes_empty_body),
                            ),
                        ),
                    )
                } else {
                    val rows = ArrayList<View>(themesData.themes.size)
                    themesData.themes.forEach { theme ->
                        rows.add(
                            ui.baseRow(
                                title = theme.name,
                                subtitle = if (theme.inUse) {
                                    activity.getString(R.string.settings_w5_themes_in_use)
                                } else if (theme.files > 0) {
                                    activity.getString(R.string.settings_w5_themes_files, theme.files)
                                } else {
                                    null
                                },
                                leading = ui.iconTile(R.drawable.ic_settings_appearance),
                                trailing = SettingsOmb.button(
                                    ui,
                                    if (theme.inUse) activity.getString(R.string.settings_w5_themes_take_off)
                                    else activity.getString(R.string.settings_w5_themes_use),
                                    SettingsOmb.ButtonStyle.TEXT,
                                    fillWidth = false,
                                ) { if (theme.inUse) useTheme(null) else useTheme(theme.id) },
                                onClick = { openThemeEditor(theme.id) },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_w5_themes_title), rows)
                }
                val actions = ArrayList<View>()
                actions.add(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_themes_new),
                        null,
                        activity.getString(R.string.settings_w5_create),
                    ) { createTheme() },
                )
                actions.add(ui.rowDivider())
                actions.add(
                    SettingsOmb.actionRow(
                        ui,
                        if (themesImporting) activity.getString(R.string.settings_w5_working) else activity.getString(R.string.settings_w5_themes_import),
                        activity.getString(R.string.settings_w5_themes_import_hint),
                        activity.getString(R.string.settings_w5_import),
                    ) { if (!themesImporting) importTheme() },
                )
                if (themesData.activeId != null) {
                    actions.add(ui.rowDivider())
                    actions.add(
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_w5_themes_take_off),
                            null,
                            activity.getString(R.string.settings_w5_themes_take_off),
                        ) { useTheme(null) },
                    )
                }
                section(null, actions)
                if (themesData.history.size > 1) {
                    val rows = ArrayList<View>(themesData.history.size)
                    themesData.history.take(8).forEach { item ->
                        rows.add(
                            ui.baseRow(
                                title = historyLine(item),
                                subtitle = if (item.at > 0) SettingsData.formatDay(item.at) else null,
                                trailing = if (item.index == 1) {
                                    activity.getString(R.string.settings_w5_themes_now).let {
                                        ui.text(it, ui.theme.type.footnote, ui.theme.colors.faint, maxLines = 1)
                                    }
                                } else {
                                    SettingsOmb.button(
                                        ui,
                                        activity.getString(R.string.settings_w5_themes_restore),
                                        SettingsOmb.ButtonStyle.TEXT,
                                        fillWidth = false,
                                    ) { restoreHistory(item.index) }
                                },
                            ),
                        )
                    }
                    section(activity.getString(R.string.settings_w5_themes_history), rows)
                }
            }
        }
    }

    private fun historyLine(item: SettingsData.ThemeHistoryRow): String {
        val name = item.name.orEmpty()
        return when (item.kind) {
            "made" -> activity.getString(R.string.settings_w5_themes_history_made, name)
            "edited" -> activity.getString(R.string.settings_w5_themes_history_edited, name)
            "deleted" -> activity.getString(R.string.settings_w5_themes_history_deleted, name)
            "wore" -> activity.getString(R.string.settings_w5_themes_history_wore, name)
            "skin" -> activity.getString(R.string.settings_w5_themes_history_skin, name)
            "undid" -> activity.getString(R.string.settings_w5_themes_history_undid)
            else -> activity.getString(R.string.settings_w5_themes_history_default)
        }
    }

    private fun createTheme() {
        val id = "theme-" + System.currentTimeMillis().toString(36)
        Thread({
            val result = SettingsData.saveTheme(
                activity,
                id,
                activity.getString(R.string.settings_w5_themes_new_name),
                null,
                null,
                null,
            )
            activity.runOnUiThread {
                if (result.ok) {
                    activity.toast(activity.getString(R.string.settings_w5_themes_saved))
                    SettingsData.themes.refresh(force = true)
                    openThemeEditor(id)
                } else {
                    activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, result.error ?: ""))
                }
            }
        }, "omb-settings-themes").start()
    }

    private fun useTheme(id: String?) {
        Thread({
            val result = try {
                SettingsData.useTheme(activity, id)
            } catch (t: Throwable) {
                SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (result.ok) {
                    cacheWornTheme(id)
                    activity.toast(activity.getString(R.string.settings_w5_themes_saved))
                    refreshStores(SettingsData.themes)
                } else {
                    activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, result.error ?: ""))
                }
            }
        }, "omb-settings-themes").start()
    }

    /**
     * Mirrors the worn theme into the web app's `localStorage` cache so the next
     * WebView paint wears it before the server answers — the same key the web
     * runtime writes (`omb-theme`).
     */
    private fun cacheWornTheme(id: String?) {
        if (id == null) {
            activity.prefs.write(SettingsWebPrefs.KEY_THEME, "") { }
            return
        }
        Thread({
            val json = try {
                SettingsData.exportTheme(activity, id)
            } catch (_: Throwable) {
                null
            }
            if (json != null) {
                activity.prefs.write(SettingsWebPrefs.KEY_THEME, json) { }
            }
        }, "omb-settings-themes").start()
    }

    private fun restoreHistory(index: Int) {
        Thread({
            val result = try {
                SettingsData.restoreThemeHistory(activity, index)
            } catch (t: Throwable) {
                SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (result.ok) {
                    activity.toast(activity.getString(R.string.settings_w5_themes_saved))
                    refreshStores(SettingsData.themes)
                } else {
                    activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, result.error ?: ""))
                }
            }
        }, "omb-settings-themes").start()
    }

    private fun importTheme() {
        activity.pickDocument { uri ->
            if (uri == null) {
                activity.toast(activity.getString(R.string.settings_w5_themes_imported_none))
                return@pickDocument
            }
            themesImporting = true
            activity.redrawCurrentPage()
            Thread({
                val text = try {
                    SettingsData.readPickedText(activity, uri)
                } catch (t: Throwable) {
                    null
                }
                var error: String? = null
                if (text == null) {
                    error = activity.getString(R.string.settings_error)
                } else {
                    val result = SettingsData.importTheme(activity, text)
                    if (!result.ok) error = result.error ?: activity.getString(R.string.settings_error)
                }
                activity.runOnUiThread {
                    themesImporting = false
                    if (error == null) {
                        activity.toast(activity.getString(R.string.settings_w5_themes_imported))
                        refreshStores(SettingsData.themes)
                    } else {
                        activity.toast(activity.getString(R.string.settings_w5_themes_import_failed, error))
                        activity.redrawCurrentPage()
                    }
                }
            }, "omb-settings-themes").start()
        }
    }

    private fun themeEditPage(): View {
        val id = themeId
        if (id == null) {
            return SettingsOmb.page(ui) {
                section(
                    null,
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.SETTINGS,
                            activity.getString(R.string.settings_w5_themes_empty),
                            activity.getString(R.string.settings_w5_themes_empty_body),
                            activity.getString(R.string.settings_check_again),
                            { activity.showNativePage(PAGE_THEMES, activity.getString(R.string.settings_w5_themes_title)) },
                        ),
                    ),
                )
            }
        }
        if (!themeLoaded && !themeLoading) {
            themeLoading = true
            Thread({
                val file = try {
                    SettingsData.themeFile(activity, id)
                } catch (t: Throwable) {
                    null
                }
                activity.runOnUiThread {
                    themeLoading = false
                    if (file == null) {
                        themeError = activity.getString(R.string.settings_w5_themes_load_failed, activity.getString(R.string.settings_error))
                    } else {
                        themeLoaded = true
                        themeName = file.optString("name").ifBlank { id }
                        themeCss = file.optString("css")
                        themeCanvas = file.optString("canvas")
                        themeAccent = file.optString("accent")
                        themeError = null
                    }
                    activity.redrawCurrentPage()
                }
            }, "omb-settings-themes").start()
        }
        if (themeLoading) return SettingsOmb.page(ui) {
            section(null, listOf<View>(SettingsOmb.skeleton(ui, 2)))
            caption(activity.getString(R.string.settings_w5_themes_loading))
        }
        if (themeError != null && !themeLoaded) return SettingsOmb.page(ui) {
            section(
                null,
                listOf<View>(
                    SettingsOmb.empty(
                        ui,
                        OmbIllustration.ERROR,
                        activity.getString(R.string.settings_w5_themes_edit),
                        themeError ?: "",
                        activity.getString(R.string.settings_check_again),
                        {
                            themeError = null
                            activity.redrawCurrentPage()
                        },
                    ),
                ),
            )
        }
        val cssField = createMultilineField(themeCss) { typed -> themeCss = typed }
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_w5_themes_edit),
                listOf<View>(
                    ui.textFieldRow(
                        title = activity.getString(R.string.settings_w5_themes_name),
                        value = themeName,
                        onChanged = { typed -> themeName = typed },
                        maxLength = 60,
                    ),
                    ui.rowDivider(),
                    ui.textFieldRow(
                        title = activity.getString(R.string.settings_w5_themes_canvas),
                        value = themeCanvas,
                        onChanged = { typed -> themeCanvas = typed },
                        maxLength = 9,
                    ),
                    ui.rowDivider(),
                    ui.textFieldRow(
                        title = activity.getString(R.string.settings_w5_themes_accent),
                        value = themeAccent,
                        onChanged = { typed -> themeAccent = typed },
                        maxLength = 9,
                    ),
                ),
            )
            section(
                activity.getString(R.string.settings_w5_themes_css),
                listOf<View>(cssField),
            )
            caption(activity.getString(R.string.settings_w5_themes_css_hint))
            section(
                null,
                listOf<View>(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_save), SettingsOmb.ButtonStyle.FILLED) {
                        saveTheme(id)
                    },
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_themes_export), SettingsOmb.ButtonStyle.OUTLINED) {
                        exportTheme(id)
                    },
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_themes_duplicate), SettingsOmb.ButtonStyle.OUTLINED) {
                        duplicateTheme(id)
                    },
                    SettingsOmb.button(ui, activity.getString(R.string.settings_w5_themes_delete), SettingsOmb.ButtonStyle.DANGER) {
                        confirmDeleteTheme(id)
                    },
                ),
            )
        }
    }

    private fun createMultilineField(value: String, onChanged: (String) -> Unit): EditText =
        EditText(activity).apply {
            setText(value)
            setSelection(text.length)
            setTextColor(ui.theme.colors.label)
            setHintTextColor(ui.theme.colors.faint)
            textSize = 12f
            typeface = android.graphics.Typeface.MONOSPACE
            includeFontPadding = false
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            gravity = Gravity.TOP or Gravity.START
            minLines = 8
            maxLines = 16
            setPadding(ui.dp(OmbSpace.M), ui.dp(OmbSpace.M), ui.dp(OmbSpace.M), ui.dp(OmbSpace.M))
            background = ui.rounded(ui.theme.colors.surfaceInset, OmbRadius.CONTROL, ui.theme.colors.hairline)
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: android.text.Editable?) = onChanged(s?.toString().orEmpty())
            })
        }

    private fun saveTheme(id: String) {
        val name = themeName.trim()
        if (name.isBlank()) {
            activity.toast(activity.getString(R.string.settings_w5_themes_name_required))
            return
        }
        Thread({
            val result = try {
                SettingsData.saveTheme(activity, id, name, themeCss, themeCanvas, themeAccent)
            } catch (t: Throwable) {
                SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (result.ok) {
                    activity.toast(activity.getString(R.string.settings_w5_themes_saved))
                    refreshStores(SettingsData.themes)
                } else {
                    activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, result.error ?: ""))
                }
            }
        }, "omb-settings-themes").start()
    }

    private fun exportTheme(id: String) {
        Thread({
            var shared = false
            var error: String? = null
            try {
                val json = SettingsData.exportTheme(activity, id)
                val folder = File(AppEnv(activity).cacheDir, "diagnostics")
                if (!folder.isDirectory) folder.mkdirs()
                val file = File(folder, "$id.mausbot-theme.json")
                file.writeText(json, Charsets.UTF_8)
                shared = DiagnosticsExporter.share(activity, file, "application/json", file.name)
            } catch (t: Throwable) {
                error = t.message ?: t.javaClass.simpleName
            }
            activity.runOnUiThread {
                if (error != null) {
                    activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, error))
                } else if (!shared) {
                    activity.toast(activity.getString(R.string.settings_transfer_export_failed))
                }
            }
        }, "omb-settings-themes").start()
    }

    private fun duplicateTheme(id: String) {
        val name = activity.getString(R.string.settings_w5_themes_copy_name, themeName.ifBlank { id }).take(60)
        Thread({
            val result = try {
                SettingsData.duplicateTheme(activity, id, name)
            } catch (t: Throwable) {
                SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (result.ok) {
                    activity.toast(activity.getString(R.string.settings_w5_themes_saved))
                    refreshStores(SettingsData.themes)
                } else {
                    activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, result.error ?: ""))
                }
            }
        }, "omb-settings-themes").start()
    }

    private fun confirmDeleteTheme(id: String) {
        activity.confirm(
            activity.getString(R.string.settings_w5_themes_delete),
            activity.getString(R.string.settings_w5_themes_delete_confirm, themeName),
            activity.getString(R.string.settings_w5_themes_delete),
            danger = true,
        ) {
            Thread({
                var undo: String? = null
                val result = try {
                    undo = SettingsData.exportTheme(activity, id)
                    SettingsData.deleteTheme(activity, id)
                } catch (t: Throwable) {
                    SettingsApi.Result(false, -1, "", t.message ?: t.javaClass.simpleName)
                }
                activity.runOnUiThread {
                    if (result.ok) {
                        activity.toast(activity.getString(R.string.settings_w5_themes_deleted, themeName))
                        SettingsData.themes.refresh(force = true)
                        activity.showNativePage(PAGE_THEMES, activity.getString(R.string.settings_w5_themes_title))
                    } else {
                        activity.toast(activity.getString(R.string.settings_w5_themes_save_failed, result.error ?: ""))
                    }
                }
            }, "omb-settings-themes").start()
        }
    }

    // ------------------------------------------------------ move / organization

    private fun transferMovePage(): View {
        if (!moveRefusalRequested) {
            moveRefusalRequested = true
            Thread({
                val text = SettingsData.cloudMoveRefusal(activity)
                activity.runOnUiThread {
                    moveRefusal = text
                    activity.redrawCurrentPage()
                }
            }, "omb-settings-move").start()
        }
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_w5_move_title),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        activity.getString(R.string.settings_w5_move_title),
                        activity.getString(R.string.settings_w5_move_body),
                        Tone.WARNING,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_w5_move_server_says),
                        moveRefusal ?: activity.getString(R.string.settings_loading),
                        maxLines = 4,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_move_refresh),
                        null,
                        activity.getString(R.string.settings_check_again),
                    ) {
                        moveRefusal = null
                        activity.redrawCurrentPage()
                    },
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_move_alternative),
                        activity.getString(R.string.settings_w5_move_alternative_hint),
                        activity.getString(R.string.settings_w5_move_open_transfer),
                    ) { activity.showNativePage("transfer", activity.str("settings_row_import_export")) },
                ),
            )
            section(
                activity.getString(R.string.settings_w5_move_company_title),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_move_company_body)),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_w5_move_gap),
                        activity.getString(R.string.settings_w5_move_gap_body),
                        maxLines = 5,
                        mono = true,
                    ),
                ),
            )
        }
    }

    private fun accountOrgPage(): View {
        val cloud = SettingsData.cloud
        val org = SettingsData.org
        activity.need(cloud, PAGE_ACCOUNT_ORG)
        activity.need(org, PAGE_ACCOUNT_ORG, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(cloud, org)
        }
        val cloudData = cloud.state.value
        val orgData = org.state.value
        val state = cloudData.data
        return SettingsOmb.page(ui) {
            section(
                null,
                listOf<View>(SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_org_body))),
            )
            section(
                activity.getString(R.string.settings_w5_org_account),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        when {
                            state?.signedIn == true -> state.email ?: activity.getString(R.string.settings_sub_signed_in)
                            state?.connecting == true -> activity.getString(R.string.settings_sub_connecting)
                            else -> activity.getString(R.string.settings_sub_not_signed_in)
                        },
                        if (state?.signedIn == true) {
                            activity.getString(R.string.settings_w5_org_signed_in)
                        } else {
                            activity.getString(R.string.settings_w5_org_signed_out)
                        },
                        if (state?.signedIn == true) Tone.SUCCESS else Tone.NEUTRAL,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_org_account_open),
                        null,
                        activity.getString(R.string.settings_action_open),
                    ) { activity.showNativePage("account", activity.str("settings_row_account")) },
                ),
            )
            when {
                orgData.loading && orgData.data == null -> section(
                    activity.getString(R.string.settings_w5_org_title),
                    listOf<View>(SettingsOmb.skeleton(ui, 2)),
                )
                orgData.error != null && orgData.data == null -> section(
                    activity.getString(R.string.settings_w5_org_title),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_w5_org_title),
                            activity.getString(R.string.settings_w5_org_error, orgData.error ?: ""),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(org, PAGE_ACCOUNT_ORG, force = true) },
                        ),
                    ),
                )
                else -> {
                    val data = orgData.data
                    if (data?.organization == null) {
                        section(
                            activity.getString(R.string.settings_w5_org_title),
                            listOf<View>(
                                SettingsOmb.empty(
                                    ui,
                                    OmbIllustration.SETTINGS,
                                    activity.getString(R.string.settings_w5_org_none),
                                    activity.getString(R.string.settings_w5_org_none_body),
                                ),
                            ),
                        )
                    } else {
                        section(
                            activity.getString(R.string.settings_w5_org_title),
                            listOf<View>(
                                SettingsOmb.infoRow(ui, activity.getString(R.string.settings_w5_org_name), data?.organization ?: ""),
                                ui.rowDivider(),
                                SettingsOmb.infoRow(
                                    ui,
                                    activity.getString(R.string.settings_w5_org_packages),
                                    (data?.packages ?: 0).toString(),
                                    mono = true,
                                ),
                                ui.rowDivider(),
                                SettingsOmb.bodyText(ui, activity.getString(R.string.settings_w5_org_none_body)),
                            ),
                        )
                    }
                }
            }
            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_org_console),
                        activity.getString(R.string.settings_w5_org_console_hint),
                        activity.getString(R.string.settings_action_open),
                    ) { activity.openExternal(ADMIN_CONSOLE) },
                ),
            )
        }
    }

    // ------------------------------------------------------------------ helpers

    private fun captionLine(text: String): TextView = ui.caption(text).apply {
        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.XS))
    }

    /** A copyable command line, the same content the web pair/add panels show. */
    private fun commandBlock(label: String, command: String): View = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        if (label.isNotBlank()) {
            addView(ui.text(label, ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 1))
        }
        addView(
            LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(
                    ui.text(command, ui.theme.type.mono(12f), ui.theme.colors.label, maxLines = 0).apply {
                        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                        setPadding(0, ui.dp(4), 0, ui.dp(4))
                    },
                )
                addView(
                    SettingsOmb.button(
                        ui,
                        activity.getString(R.string.settings_w5_copy),
                        SettingsOmb.ButtonStyle.TEXT,
                        fillWidth = false,
                    ) { copy(command) },
                )
            },
        )
    }

    private fun copy(value: String) {
        if (activity.copyText(value)) activity.toast(activity.getString(R.string.settings_w5_copied))
    }

    private fun durationText(ms: Long): String {
        if (ms <= 0L) return "-"
        if (ms < 1_000L) return "${ms}ms"
        if (ms < 60_000L) return String.format(java.util.Locale.US, "%.1fs", ms / 1_000.0)
        val seconds = ms / 1_000L
        val minutes = seconds / 60L
        if (minutes < 60L) return "${minutes}m ${seconds % 60L}s"
        val hours = minutes / 60L
        return "${hours}h ${minutes % 60L}m"
    }

    private fun refreshStores(vararg stores: StateStore<*>) {
        stores.forEach { it.refresh(force = true) }
        activity.pageScope.launch {
            stores.forEach { it.state.first { !it.loading } }
            activity.redrawCurrentPage()
        }
    }

    companion object {
        const val PAGE_DEVICES_ADD = "devices-add"
        const val PAGE_PROVIDER_SIGNIN = "provider-signin"
        const val PAGE_VAULT_MANAGERS = "vault-managers"
        const val PAGE_USAGE_TRACES = "usage-traces"
        const val PAGE_USAGE_TRACE = "usage-trace"
        const val PAGE_THEMES = "themes"
        const val PAGE_THEME_EDIT = "theme-edit"
        const val PAGE_TRANSFER_MOVE = "transfer-move"
        const val PAGE_ACCOUNT_ORG = "account-org"

        private const val TAILSCALE_DOWNLOAD = "https://tailscale.com/download"
        private const val ADMIN_CONSOLE = "https://admin.openmausbot.com"
        private const val SERVER_ANYWHERE = "npx openmausbot account login && npx openmausbot serve --tunnel"
        private const val SERVER_TAILSCALE = "npx openmausbot serve --tailscale"
    }
}
