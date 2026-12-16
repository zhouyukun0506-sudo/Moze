package com.openmausbot.android

import android.net.Uri
import android.text.InputType
import android.view.View
import android.widget.LinearLayout
import com.openmausbot.android.core.state.AppState
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The "This app", "Your account" and "Import & export" Settings pages (wave 3).
 *
 * These four surfaces were the last web-backed ones:
 *
 *  - `account` / `plan`: the server's MausBot Cloud account client is served on
 *    loopback (`/api/cloud/account` routes: state, device-code sign-in start, poll,
 *    sign-out), so the native page runs the whole sign-in flow — start, show the
 *    code + verification URL, poll until connected, show the account, sign out —
 *    without a WebView. Billing checkout and any hosted-plan management stay in
 *    the browser by design, one tap away.
 *  - `transfer`: import files, export diagnostics, and the real workspace
 *    backup/restore API (`/api/workspace-backup`) with upload/download
 *    progress and the safety-copy path the server keeps.
 *  - `app`: version + update check, diagnostics export, notification and
 *    accessibility state, and the appearance entry.
 *  - `appearance`: system / light / dark / AMOLED, live switch, Material You
 *    accent opt-in, chat display toggles.
 *
 * Each page uses the shared [SettingsData] stores and [AppState]; no page keeps
 * its own copy of a domain and none polls except the cloud sign-in poll, which
 * is owned by the account page while it is the open page.
 */
class SettingsAppPages(private val activity: SettingsActivity) {

    private val ui: OmbUi get() = activity.ombUi
    private val w5 = SettingsW5Pages(activity)

    // Backup/restore progress state: these long operations run on a worker
    // thread and repaint the page from this state, so a rebuild never loses the
    // progress display.
    private var backupPhase: SettingsData.BackupPhase? = null
    private var backupPercent: Int = -1
    private var backupLabel: String? = null
    private var backupError: String? = null
    private var backupResult: SettingsData.BackupExport? = null
    private var restoreUploading: Boolean = false
    private var restorePassword: String? = null
    private var restorePreview: SettingsData.RestorePreview? = null
    private var restoreResult: SettingsData.RestoreResult? = null

    // Appearance page state: the web localStorage values are read once.
    private var lookValues: Map<String, String>? = null
    private var lookRequested: Boolean = false

    // Cloud sign-in state (the account page owns the poll).
    private var signingIn: Boolean = false
    private var signInError: String? = null

    fun build(page: String): View? = when (page) {
        "transfer" -> transferPage()
        "account" -> accountPage()
        "plan" -> planPage()
        "app" -> appPage()
        "appearance" -> appearancePage()
        "themes" -> w5.build(page)
        "theme-edit" -> w5.build(page)
        "transfer-move" -> w5.build(page)
        "account-org" -> w5.build(page)
        else -> null
    }

    fun onPageChanged(page: String) {
        w5.onPageChanged(page)
        if (page != PAGE_ACCOUNT) activity.stopSignInPoll()
        if (page != PAGE_TRANSFER) {
            // A finished backup result stays visible until the page is left; an
            // in-flight one is not interrupted, only its transient label resets.
            if (backupPhase == null) {
                backupPercent = -1
                backupLabel = null
            }
        }
    }

    // ------------------------------------------------------------------ transfer

    private fun transferPage(): View {
        val backup = SettingsData.backup
        activity.need(backup, PAGE_TRANSFER, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(backup)
        }
        val status = backup.state.value
        val workspace = try {
            WorkspaceStore(activity).active()
        } catch (_: Throwable) {
            null
        }

        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_transfer_bring_in),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_transfer_import_hint)),
                    ui.rowDivider(),
                    SettingsOmb.pathBlock(
                        ui,
                        activity.getString(R.string.settings_overview_workspace),
                        workspace?.dir?.absolutePath ?: "-",
                        null,
                    ),
                    SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_import), SettingsOmb.ButtonStyle.FILLED) {
                        activity.importFilesIntoWorkspace { count, error ->
                            if (error != null) {
                                activity.toast(error)
                            } else if (count > 0) {
                                activity.toast(activity.getString(R.string.settings_transfer_imported, count))
                                activity.redrawCurrentPage()
                            }
                        }
                    },
                ),
            )

            // Workspace backup: the real server API, not the web page. Export
            // writes a password-protected archive and downloads it with progress;
            // restore uploads, previews, then replaces only after a confirmation
            // and reports the safety copy path the server kept.
            val backupRows = buildList<View> {
                if (status.loading && status.data == null) {
                    add(SettingsOmb.busyRow(ui, activity.getString(R.string.settings_loading)))
                } else {
                    add(
                        SettingsOmb.statusHero(
                            ui,
                            activity.getString(R.string.settings_transfer_backup_state),
                            backupStateLine(status),
                            when {
                                status.data?.pendingRestore == true -> Tone.WARNING
                                status.data?.busy == true -> Tone.WARNING
                                else -> Tone.SUCCESS
                            },
                        ),
                    )
                }
                val safety = status.data?.safetyCopyPath
                if (safety != null) {
                    add(
                        SettingsOmb.pathBlock(
                            ui,
                            activity.getString(R.string.settings_transfer_safety_copy),
                            safety,
                            activity.getString(R.string.settings_transfer_copy_path),
                        ) {
                            if (activity.copyText(safety)) {
                                activity.toast(activity.getString(R.string.settings_overview_copied))
                            }
                        },
                    )
                }
            }
            section(activity.getString(R.string.settings_transfer_backup), backupRows)
            backupProgressRows()
            if (backupError != null) {
                caption(backupError ?: "")
            }
            backupResult?.let { result ->
                section(
                    activity.getString(R.string.settings_transfer_backup_done),
                    listOf<View>(
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_transfer_backup_size),
                            formatBytes(result.bytes),
                            mono = true,
                        ),
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_transfer_share_backup),
                            result.filename,
                            activity.getString(R.string.settings_transfer_share),
                        ) {
                            val shared = DiagnosticsExporter.share(
                                activity,
                                result.file,
                                "application/octet-stream",
                                activity.getString(R.string.settings_transfer_backup_share_title),
                            )
                            if (!shared) activity.toast(activity.getString(R.string.settings_transfer_export_failed))
                        },
                    ),
                )
            }
            if (restorePreview != null) {
                val preview = restorePreview
                section(
                    activity.getString(R.string.settings_transfer_restore_preview),
                    listOf<View>(
                        SettingsOmb.pathBlock(
                            ui,
                            activity.getString(R.string.settings_transfer_restore_contents),
                            summaryText(preview?.summary ?: JSONObject()),
                            null,
                        ),
                        SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_restore_commit), SettingsOmb.ButtonStyle.DANGER) {
                            commitRestore(preview)
                        },
                    ),
                )
            }
            restoreResult?.let { result ->
                section(
                    activity.getString(R.string.settings_transfer_restore_done),
                    listOf<View>(
                        SettingsOmb.statusHero(
                            ui,
                            activity.getString(R.string.settings_transfer_restore_done),
                            result.safetyCopyPath?.let {
                                activity.getString(R.string.settings_transfer_restore_safety, it)
                            } ?: activity.getString(R.string.settings_transfer_restore_safety_none),
                            Tone.WARNING,
                        ),
                    ),
                )
            }
            section(
                null,
                listOf<View>(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_export_backup), SettingsOmb.ButtonStyle.FILLED) {
                        startExport()
                    },
                    SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_restore_backup), SettingsOmb.ButtonStyle.OUTLINED) {
                        startRestore()
                    },
                ),
            )
            caption(activity.getString(R.string.settings_transfer_backup_security_note))
            // A restore is installed on the next server start; the harness restart
            // is the supported way to apply it without leaving Settings.
            if (restoreResult != null) {
                raw(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_restore_apply), SettingsOmb.ButtonStyle.FILLED) {
                        activity.confirmRestartServer()
                    },
                )
            }

            section(
                activity.getString(R.string.settings_transfer_take_out),
                listOf<View>(
                    SettingsOmb.bodyText(ui, activity.getString(R.string.settings_transfer_export_hint)),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_transfer_export),
                        activity.getString(R.string.settings_transfer_export_diag_hint),
                        activity.getString(R.string.settings_transfer_export),
                    ) {
                        activity.exportDiagnostics { _ -> activity.redrawCurrentPage() }
                    },
                ),
            )
            // Move from another computer and company backups have no HTTP route
            // in this build; the native page states the exact bridge/route gap
            // and points at the workspace backup that does work here.
            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_transfer_move_open),
                        activity.getString(R.string.settings_w5_transfer_move_hint),
                        activity.getString(R.string.settings_action_open),
                    ) {
                        activity.showNativePage(
                            SettingsW5Pages.PAGE_TRANSFER_MOVE,
                            activity.getString(R.string.settings_w5_transfer_move_open),
                        )
                    },
                ),
            )
        }
    }

    private fun OmbScaffold.PageBuilder.backupProgressRows() {
        if (backupPhase != null) {
            section(
                null,
                listOf<View>(
                    SettingsOmb.progress(
                        ui,
                        if (backupPercent >= 0) backupPercent / 100f else null,
                        backupLabel ?: activity.getString(R.string.settings_transfer_working),
                    ),
                ),
            )
        } else if (restoreUploading) {
            section(
                null,
                listOf<View>(
                    SettingsOmb.progress(
                        ui,
                        if (backupPercent >= 0) backupPercent / 100f else null,
                        activity.getString(R.string.settings_transfer_restore_uploading),
                    ),
                ),
            )
        }
    }

    private fun backupStateLine(resource: com.openmausbot.android.core.state.Resource<SettingsData.BackupStatus>): String {
        val data = resource.data ?: return activity.getString(R.string.settings_loading)
        return when {
            data.pendingRestore -> activity.getString(R.string.settings_transfer_state_pending)
            data.busy -> activity.getString(R.string.settings_transfer_state_busy)
            else -> activity.getString(R.string.settings_transfer_state_ready)
        }
    }

    private fun startExport() {
        val password = arrayOf("")
        activity.presentSheet(
            OmbSheetConfig(activity.getString(R.string.settings_transfer_export_backup), OmbSheetDetent.HALF),
        ) { sheet ->
            val column = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
            }
            val card = ui.card()
            card.addView(
                ui.textFieldRow(
                    title = activity.getString(R.string.settings_transfer_password),
                    value = "",
                    onChanged = { typed -> password[0] = typed },
                    keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                ),
            )
            column.addView(card)
            column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_transfer_password_hint)))
            column.addView(
                SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_export_backup), SettingsOmb.ButtonStyle.FILLED) {
                    val value = password[0]
                    if (value.length < 12) {
                        activity.toast(activity.getString(R.string.settings_transfer_password_short))
                        return@button
                    }
                    sheet.close()
                    runExport(value)
                },
            )
            column
        }
    }

    private fun runExport(password: String) {
        backupPhase = SettingsData.BackupPhase.EXPORTING
        backupPercent = -1
        backupLabel = activity.getString(R.string.settings_transfer_exporting)
        backupError = null
        backupResult = null
        activity.redrawCurrentPage()
        Thread({
            try {
                val result = SettingsData.exportWorkspaceBackup(
                    activity,
                    password,
                    onPhase = { phase ->
                        activity.runOnUiThread {
                            backupPhase = phase
                            backupPercent = -1
                            backupLabel = activity.getString(
                                if (phase == SettingsData.BackupPhase.EXPORTING) {
                                    R.string.settings_transfer_exporting
                                } else {
                                    R.string.settings_transfer_downloading
                                },
                            )
                            activity.redrawCurrentPage()
                        }
                    },
                    onProgress = { written, total ->
                        val percent = if (total > 0) ((written * 100) / total).toInt() else -1
                        if (percent != backupPercent) {
                            activity.runOnUiThread {
                                backupPercent = percent
                                activity.redrawCurrentPage()
                            }
                        }
                    },
                )
                activity.runOnUiThread {
                    backupPhase = null
                    backupPercent = -1
                    backupLabel = null
                    backupResult = result
                    activity.toast(activity.getString(R.string.settings_transfer_backup_ready))
                    refreshStores(SettingsData.backup)
                }
            } catch (t: Throwable) {
                activity.runOnUiThread {
                    backupPhase = null
                    backupPercent = -1
                    backupLabel = null
                    backupError = t.message ?: activity.getString(R.string.settings_error)
                    activity.toast(activity.getString(R.string.settings_transfer_export_failed))
                    activity.redrawCurrentPage()
                }
            }
        }, "omb-settings-backup").start()
    }

    private fun startRestore() {
        activity.pickBackupFile { uri ->
            if (uri == null) return@pickBackupFile
            val password = arrayOf("")
            activity.presentSheet(
                OmbSheetConfig(activity.getString(R.string.settings_transfer_restore_backup), OmbSheetDetent.HALF),
            ) { sheet ->
                val column = LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
                }
                val card = ui.card()
                card.addView(
                    ui.textFieldRow(
                        title = activity.getString(R.string.settings_transfer_password),
                        value = "",
                        onChanged = { typed -> password[0] = typed },
                        keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                    ),
                )
                column.addView(card)
                column.addView(SettingsOmb.caption(ui, activity.getString(R.string.settings_transfer_restore_hint)))
                column.addView(
                    SettingsOmb.button(ui, activity.getString(R.string.settings_transfer_restore_check), SettingsOmb.ButtonStyle.FILLED) {
                        val value = password[0]
                        if (value.length < 12) {
                            activity.toast(activity.getString(R.string.settings_transfer_password_short))
                            return@button
                        }
                        sheet.close()
                        runRestoreUpload(uri, value)
                    },
                )
                column
            }
        }
    }

    private fun runRestoreUpload(uri: Uri, password: String) {
        restoreUploading = true
        restorePassword = password
        restorePreview = null
        restoreResult = null
        backupError = null
        activity.redrawCurrentPage()
        Thread({
            try {
                val uploadId = SettingsData.uploadBackup(activity, uri) { written, total ->
                    val percent = if (total > 0) ((written * 100) / total).toInt() else -1
                    if (percent != backupPercent) {
                        activity.runOnUiThread {
                            backupPercent = percent
                            backupLabel = activity.getString(R.string.settings_transfer_restore_uploading)
                            activity.redrawCurrentPage()
                        }
                    }
                }
                val preview = SettingsData.previewBackup(activity, uploadId, password)
                activity.runOnUiThread {
                    restoreUploading = false
                    backupPercent = -1
                    backupLabel = null
                    restorePreview = preview
                    activity.redrawCurrentPage()
                }
            } catch (t: Throwable) {
                activity.runOnUiThread {
                    restoreUploading = false
                    backupPercent = -1
                    backupLabel = null
                    backupError = t.message ?: activity.getString(R.string.settings_error)
                    activity.toast(activity.getString(R.string.settings_transfer_restore_failed))
                    activity.redrawCurrentPage()
                }
            }
        }, "omb-settings-restore").start()
    }

    private fun commitRestore(preview: SettingsData.RestorePreview?) {
        if (preview == null) return
        activity.confirm(
            activity.getString(R.string.settings_transfer_restore_commit),
            activity.getString(R.string.settings_transfer_restore_confirm),
            activity.getString(R.string.settings_transfer_restore_commit),
            danger = true,
        ) {
            Thread({
                try {
                    val result = SettingsData.restoreBackup(activity, preview.id)
                    activity.runOnUiThread {
                        restorePreview = null
                        restoreResult = result
                        activity.toast(activity.getString(R.string.settings_transfer_restore_done))
                        refreshStores(SettingsData.backup)
                    }
                } catch (t: Throwable) {
                    activity.runOnUiThread {
                        backupError = t.message ?: activity.getString(R.string.settings_error)
                        activity.toast(activity.getString(R.string.settings_transfer_restore_failed))
                        activity.redrawCurrentPage()
                    }
                }
            }, "omb-settings-restore").start()
        }
    }

    private fun formatBytes(bytes: Long): String = when {
        bytes >= 1024L * 1024L * 1024L -> String.format(java.util.Locale.US, "%.1f GB", bytes / (1024.0 * 1024.0 * 1024.0))
        bytes >= 1024L * 1024L -> String.format(java.util.Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
        bytes >= 1024L -> String.format(java.util.Locale.US, "%.0f KB", bytes / 1024.0)
        else -> "$bytes B"
    }

    /** The backup summary as a few readable lines; unknown shapes fall back to the raw JSON. */
    private fun summaryText(summary: JSONObject): String {
        val lines = ArrayList<String>()
        val created = summary.optString("createdAt")
        if (created.isNotBlank()) lines.add(activity.getString(R.string.settings_transfer_summary_created, created))
        val version = summary.optString("appVersion").ifBlank { summary.optString("version") }
        if (version.isNotBlank()) lines.add(activity.getString(R.string.settings_transfer_summary_version, version))
        summary.optJSONObject("counts")?.let { counts ->
            val keys = counts.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                lines.add("$key: ${counts.opt(key)}")
            }
        }
        if (lines.isEmpty()) {
            lines.add(summary.toString(2).take(600))
        }
        return lines.joinToString("\n")
    }

    // ------------------------------------------------------------------- account

    private fun accountPage(): View {
        val cloud = SettingsData.cloud
        // The account signs in/out in the background (device-code poll) and can
        // change while the page is closed, so opening it re-reads the snapshot.
        activity.need(cloud, PAGE_ACCOUNT, force = true)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(cloud)
        }
        val resource = cloud.state.value
        val state = resource.data
        val building = resource.loading && state == null
        if (building) {
            return SettingsOmb.page(ui) {
                section(activity.getString(R.string.settings_account_section), listOf<View>(SettingsOmb.skeleton(ui, 3)))
                caption(activity.getString(R.string.settings_loading))
            }
        }
        if (state == null) {
            return SettingsOmb.page(ui) {
                section(
                    activity.getString(R.string.settings_account_section),
                    listOf<View>(
                        SettingsOmb.empty(
                            ui,
                            OmbIllustration.ERROR,
                            activity.getString(R.string.settings_account_unavailable_title),
                            resource.error ?: activity.getString(R.string.settings_sub_unavailable),
                            activity.getString(R.string.settings_check_again),
                            { activity.need(cloud, PAGE_ACCOUNT, force = true) },
                        ),
                    ),
                )
            }
        }
        val accent = if (state.signedIn) Tone.SUCCESS else if (state.connecting) Tone.WARNING else Tone.NEUTRAL
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_account_section),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        accountTitle(state),
                        accountSubtitle(state),
                        accent,
                    ),
                ),
            )
            if (signInError != null) {
                caption(signInError ?: "")
            }
            when {
                state.signedIn -> {
                    section(
                        activity.getString(R.string.settings_account_details),
                        listOf<View>(
                            SettingsOmb.infoRow(ui, activity.getString(R.string.settings_account_email), state.email ?: "-"),
                            ui.rowDivider(),
                            SettingsOmb.infoRow(ui, activity.getString(R.string.settings_account_plan), planLabel(state)),
                            ui.rowDivider(),
                            SettingsOmb.infoRow(
                                ui,
                                activity.getString(R.string.settings_account_device),
                                state.deviceId ?: "-",
                                mono = true,
                            ),
                        ),
                    )
                    section(
                        null,
                        listOf<View>(
                            SettingsOmb.actionRow(
                                ui,
                                activity.getString(R.string.settings_account_manage_plan),
                                activity.getString(R.string.settings_account_manage_plan_hint),
                                activity.getString(R.string.settings_account_open_plan),
                            ) { activity.showNativePage("plan", activity.str("settings_row_plan")) },
                            SettingsOmb.actionRow(
                                ui,
                                activity.getString(R.string.settings_account_open_billing),
                                activity.getString(R.string.settings_account_billing_hint),
                                activity.getString(R.string.settings_account_open_web),
                            ) { activity.openExternal(CLOUD_PLAN_URL) },
                            SettingsOmb.actionRow(
                                ui,
                                activity.getString(R.string.settings_account_sign_out),
                                activity.getString(R.string.settings_account_sign_out_hint),
                                activity.getString(R.string.settings_account_sign_out),
                                Tone.DANGER,
                            ) { confirmSignOut() },
                        ),
                    )
                }
                state.connecting -> {
                    activity.ensureSignInPoll { _ -> activity.redrawCurrentPage() }
                    val code = state.enrollmentCode
                    section(
                        activity.getString(R.string.settings_account_sign_in),
                        listOf<View>(
                            if (code != null) {
                                LinearLayout(activity).apply {
                                    orientation = LinearLayout.VERTICAL
                                    setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                                    addView(
                                        ui.text(
                                            activity.getString(R.string.settings_account_code_label),
                                            ui.theme.type.caption,
                                            ui.theme.colors.faint,
                                        ),
                                    )
                                    addView(SettingsOmb.codeText(ui, code))
                                }
                            } else {
                                SettingsOmb.busyRow(ui, activity.getString(R.string.settings_account_waiting))
                            },
                            if (state.enrollmentExpiresAt > 0) {
                                SettingsOmb.infoRow(
                                    ui,
                                    activity.getString(R.string.settings_account_code_expires),
                                    SettingsData.formatDay(state.enrollmentExpiresAt),
                                    mono = true,
                                )
                            } else {
                                View(activity).apply { visibility = View.GONE }
                            },
                        ),
                    )
                    section(
                        null,
                        listOf<View>(
                            SettingsOmb.button(
                                ui,
                                activity.getString(R.string.settings_account_open_verify),
                                SettingsOmb.ButtonStyle.FILLED,
                            ) {
                                // The state route does not echo the URL; when the
                                // sign-in was started before this page opened, the
                                // client's own verification-page shape is rebuilt
                                // from the code (same URL the desktop uses).
                                val url = state.verificationUri
                                    ?: SettingsData.lastVerificationUri
                                    ?: code?.let { "https://cloud.openmausbot.com/cloud/desktop?code=$it" }
                                if (url != null) activity.openExternal(url)
                                else activity.toast(activity.getString(R.string.settings_account_no_verify_url))
                            },
                            SettingsOmb.button(
                                ui,
                                activity.getString(R.string.settings_account_check_now),
                                SettingsOmb.ButtonStyle.OUTLINED,
                            ) { pollOnce() },
                            SettingsOmb.button(
                                ui,
                                activity.getString(R.string.settings_account_cancel_sign_in),
                                SettingsOmb.ButtonStyle.TEXT,
                            ) { confirmSignOut() },
                        ),
                    )
                    caption(activity.getString(R.string.settings_account_poll_note))
                }
                else -> {
                    section(
                        null,
                        listOf<View>(
                            SettingsOmb.bodyText(ui, activity.getString(R.string.settings_account_signin_hint)),
                            SettingsOmb.button(
                                ui,
                                activity.getString(R.string.settings_account_sign_in),
                                SettingsOmb.ButtonStyle.FILLED,
                            ) { beginSignIn() },
                        ),
                    )
                    if (state.needsAttention) {
                        caption(activity.getString(R.string.settings_account_reauth))
                    }
                    if (state.message != null) {
                        caption(state.message ?: "")
                    }
                }
            }
            caption(activity.getString(R.string.settings_account_hint))
            // Organization membership: the server has no organization route (the
            // desktop app owns enrollment). The native page shows the real
            // /api/org-library answer and the gap, not a web row.
            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_org_open),
                        activity.getString(R.string.settings_w5_org_open_hint),
                        activity.getString(R.string.settings_action_open),
                    ) {
                        activity.showNativePage(
                            SettingsW5Pages.PAGE_ACCOUNT_ORG,
                            activity.getString(R.string.settings_w5_org_title),
                        )
                    },
                ),
            )
        }
    }

    private fun accountTitle(state: SettingsData.CloudAccountState): String = when {
        state.signedIn -> state.email ?: activity.getString(R.string.settings_sub_signed_in)
        state.connecting -> activity.getString(R.string.settings_sub_connecting)
        state.needsAttention -> activity.getString(R.string.settings_sub_needs_attention)
        state.unavailable -> activity.getString(R.string.settings_sub_unavailable)
        else -> activity.getString(R.string.settings_sub_not_signed_in)
    }

    private fun accountSubtitle(state: SettingsData.CloudAccountState): String = when {
        state.signedIn -> activity.getString(R.string.settings_account_signed_in_line, planLabel(state))
        state.connecting -> activity.getString(R.string.settings_account_connecting_line)
        state.needsAttention -> activity.getString(R.string.settings_account_reauth)
        state.unavailable -> activity.getString(R.string.settings_account_unavailable_line)
        else -> activity.getString(R.string.settings_account_signed_out_line)
    }

    private fun planLabel(state: SettingsData.CloudAccountState): String {
        val plan = state.plan ?: state.lastPlanTier ?: state.tier
        return when {
            plan.isNullOrBlank() -> activity.getString(R.string.settings_plan_local)
            plan == "pro" -> activity.getString(R.string.settings_plan_pro)
            else -> plan
        }
    }

    private fun beginSignIn() {
        signingIn = true
        signInError = null
        activity.redrawCurrentPage()
        Thread({
            try {
                val started = SettingsData.startCloudSignIn(activity)
                SettingsData.applyCloudState(started)
                activity.runOnUiThread {
                    signingIn = false
                    activity.toast(
                        activity.getString(
                            if (started.connecting) R.string.settings_account_code_ready else R.string.settings_account_signin_failed,
                        ),
                    )
                    activity.redrawCurrentPage()
                }
                if (started.connecting) {
                    activity.startSignInPoll { next ->
                        activity.toast(
                            activity.getString(
                                if (next.signedIn) R.string.settings_account_connected else R.string.settings_sub_connecting,
                            ),
                        )
                        activity.redrawCurrentPage()
                    }
                }
            } catch (t: Throwable) {
                activity.runOnUiThread {
                    signingIn = false
                    signInError = t.message ?: activity.getString(R.string.settings_error)
                    activity.toast(activity.getString(R.string.settings_account_signin_failed))
                    activity.redrawCurrentPage()
                }
            }
        }, "omb-settings-cloud").start()
    }

    private fun pollOnce() {
        Thread({
            try {
                val next = SettingsData.pollCloudSignIn(activity)
                SettingsData.applyCloudState(next)
                activity.runOnUiThread { activity.redrawCurrentPage() }
            } catch (t: Throwable) {
                activity.runOnUiThread {
                    signInError = t.message ?: activity.getString(R.string.settings_error)
                    activity.redrawCurrentPage()
                }
            }
        }, "omb-settings-cloud").start()
    }

    private fun confirmSignOut() {
        activity.confirm(
            activity.getString(R.string.settings_account_sign_out),
            activity.getString(R.string.settings_account_sign_out_confirm),
            activity.getString(R.string.settings_account_sign_out),
            danger = true,
        ) {
            activity.stopSignInPoll()
            Thread({
                try {
                    val next = SettingsData.signOutCloud(activity)
                    SettingsData.applyCloudState(next)
                    activity.runOnUiThread {
                        activity.toast(activity.getString(R.string.settings_account_signed_out))
                        refreshStores(SettingsData.cloud)
                    }
                } catch (t: Throwable) {
                    activity.runOnUiThread {
                        signInError = t.message ?: activity.getString(R.string.settings_error)
                        activity.redrawCurrentPage()
                    }
                }
            }, "omb-settings-cloud").start()
        }
    }

    // ---------------------------------------------------------------------- plan

    private fun planPage(): View {
        val cloud = SettingsData.cloud
        activity.need(cloud, PAGE_PLAN, force = true)
        activity.ensureAppState("usage")
        val resource = cloud.state.value
        val state = resource.data
        val usage = AppState.usageFlow.value
        if (usage.loading && usage.data == null) {
            activity.pageScope.launch {
                AppState.usageFlow.first { !it.loading }
                if (activity.currentPageId() == PAGE_PLAN) activity.redrawCurrentPage()
            }
        }
        if (resource.loading && state == null) {
            return SettingsOmb.page(ui) {
                section(activity.getString(R.string.settings_account_plan), listOf<View>(SettingsOmb.skeleton(ui, 2)))
            }
        }
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_account_plan),
                listOf<View>(
                    SettingsOmb.statusHero(
                        ui,
                        if (state?.signedIn == true) planLabel(state) else activity.getString(R.string.settings_plan_local),
                        if (state?.signedIn == true) {
                            activity.getString(R.string.settings_account_signed_in_line, state.email ?: "")
                        } else {
                            activity.getString(R.string.settings_plan_local_line)
                        },
                        if (state?.signedIn == true) Tone.SUCCESS else Tone.NEUTRAL,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_overview_status),
                        when {
                            state == null -> activity.getString(R.string.settings_sub_unavailable)
                            state.signedIn -> activity.getString(R.string.settings_sub_signed_in)
                            state.connecting -> activity.getString(R.string.settings_sub_connecting)
                            state.needsAttention -> activity.getString(R.string.settings_sub_needs_attention)
                            else -> activity.getString(R.string.settings_sub_not_signed_in)
                        },
                    ),
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_plan_source),
                        activity.getString(R.string.settings_plan_source_value),
                    ),
                ),
            )
            // Local token/cost summary: the same AppState snapshot the Home hero
            // shows, so Plan and Home can never disagree about spend.
            usage.data?.let { summary ->
                section(
                    activity.getString(R.string.settings_plan_usage),
                    listOf<View>(
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_usage_cost),
                            SettingsData.formatUsd(summary.costUsd),
                            mono = true,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_usage_turns),
                            summary.turns.toString(),
                            mono = true,
                        ),
                        ui.rowDivider(),
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_usage_tokens),
                            SettingsData.formatTokens(summary.totalTokens),
                            mono = true,
                        ),
                    ),
                )
            }
            section(
                null,
                listOf<View>(
                    SettingsOmb.button(
                        ui,
                        if (state?.signedIn == true) {
                            activity.getString(R.string.settings_account_open_billing)
                        } else {
                            activity.getString(R.string.settings_account_sign_in)
                        },
                        SettingsOmb.ButtonStyle.FILLED,
                    ) {
                        if (state?.signedIn == true) {
                            activity.openExternal(CLOUD_PLAN_URL)
                        } else {
                            activity.showNativePage("account", activity.str("settings_row_account"))
                        }
                    },
                    if (state?.signedIn == true) {
                        SettingsOmb.actionRow(
                            ui,
                            activity.getString(R.string.settings_usage_budget),
                            activity.getString(R.string.settings_usage_budget_set_hint),
                            activity.getString(R.string.settings_usage_budget_edit),
                        ) { activity.showNativePage("usage", activity.str("settings_row_spending")) }
                    } else {
                        View(activity).apply { visibility = View.GONE }
                    },
                ),
            )
            caption(activity.getString(R.string.settings_plan_note))
            // Documented fallback: hosted plan management/checkout is a browser
            // flow by design; the row above opens the real billing console.
            // TODO(wave-4): port subscription details if the hosted API gains one.
        }
    }

    // ----------------------------------------------------------------------- app

    private fun appPage(): View {
        val updates = SettingsData.updates
        val health = SettingsData.health
        activity.need(updates, PAGE_APP)
        activity.need(health, PAGE_APP)
        activity.setToolbarAction(R.drawable.ic_settings_refresh, activity.getString(R.string.settings_check_again)) {
            refreshStores(updates, health)
        }
        val update = updates.state.value
        val healthData = health.state.value
        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_app_versions),
                listOf<View>(
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_app_version),
                        "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                    ),
                    ui.rowDivider(),
                    if (healthData.loading && healthData.data == null) {
                        SettingsOmb.infoRow(ui, activity.getString(R.string.settings_app_server_version), activity.getString(R.string.settings_loading))
                    } else {
                        SettingsOmb.infoRow(
                            ui,
                            activity.getString(R.string.settings_app_server_version),
                            healthData.data?.version?.ifBlank { "-" } ?: activity.getString(R.string.settings_overview_health_down),
                            mono = true,
                        )
                    },
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_app_android),
                        "Android ${android.os.Build.VERSION.RELEASE} (SDK ${android.os.Build.VERSION.SDK_INT}) · ${android.os.Build.MODEL}",
                    ),
                ),
            )

            // Update check: GET /api/updates/check (fresh=1 skips the server cache).
            when {
                update.loading && update.data == null -> {
                    section(activity.getString(R.string.settings_app_updates), listOf<View>(SettingsOmb.skeleton(ui, 1)))
                }
                update.error != null && update.data == null -> {
                    section(
                        activity.getString(R.string.settings_app_updates),
                        listOf<View>(
                            SettingsOmb.empty(
                                ui,
                                OmbIllustration.ERROR,
                                activity.getString(R.string.settings_app_update_error),
                                update.error ?: activity.getString(R.string.settings_error),
                                activity.getString(R.string.settings_check_again),
                                { activity.need(updates, PAGE_APP, force = true) },
                            ),
                        ),
                    )
                }
                else -> {
                    val info = update.data
                    val rows = ArrayList<View>()
                    if (info == null) {
                        rows.add(SettingsOmb.busyRow(ui, activity.getString(R.string.settings_loading)))
                    } else {
                        rows.add(
                            SettingsOmb.statusHero(
                                ui,
                                if (info.available) {
                                    activity.getString(R.string.settings_app_update_available, info.latest ?: "")
                                } else {
                                    activity.getString(R.string.settings_app_update_current)
                                },
                                if (info.install.isBlank() || info.install == "unknown") {
                                    activity.getString(R.string.settings_app_update_installed, info.current.ifBlank { BuildConfig.VERSION_NAME })
                                } else {
                                    activity.getString(
                                        R.string.settings_app_update_line,
                                        info.current.ifBlank { BuildConfig.VERSION_NAME },
                                        info.install,
                                    )
                                },
                                if (info.available) Tone.ACCENT else Tone.SUCCESS,
                            ),
                        )
                        if (info.available) {
                            rows.add(ui.rowDivider())
                            rows.add(
                                SettingsOmb.actionRow(
                                    ui,
                                    activity.getString(R.string.settings_app_update_open),
                                    info.releaseUrl ?: "",
                                    activity.getString(R.string.settings_app_update_open),
                                ) {
                                    info.releaseUrl?.let { activity.openExternal(it) }
                                        ?: activity.toast(activity.getString(R.string.settings_error))
                                },
                            )
                            if (!info.command.isNullOrBlank()) {
                                rows.add(ui.rowDivider())
                                rows.add(SettingsOmb.pathBlock(ui, activity.getString(R.string.settings_app_update_command), info.command, null))
                            }
                        }
                    }
                    section(activity.getString(R.string.settings_app_updates), rows)
                    caption(activity.getString(R.string.settings_app_update_note))
                }
            }

            section(
                activity.getString(R.string.settings_app_diagnostics),
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_app_diagnostics_export),
                        activity.getString(R.string.settings_app_diagnostics_hint),
                        activity.getString(R.string.settings_action_export),
                    ) { activity.exportDiagnostics { _ -> activity.redrawCurrentPage() } },
                    ui.rowDivider(),
                    SettingsOmb.infoRow(
                        ui,
                        activity.getString(R.string.settings_app_contract),
                        activity.getString(
                            R.string.settings_app_contract_value,
                            activity.catalogSnapshot.contractVersion,
                            activity.catalogSnapshot.rows.size,
                        ),
                        mono = true,
                    ),
                    ui.rowDivider(),
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_overview_app_settings),
                        activity.getString(R.string.settings_app_system_hint),
                        activity.getString(R.string.settings_action_open),
                    ) { activity.openSystemAppSettings() },
                ),
            )

            val notificationsOn = activity.notificationsAllowed()
            section(
                activity.getString(R.string.settings_app_notifications),
                listOf<View>(
                    ui.baseRow(
                        title = activity.getString(R.string.settings_app_notifications_title),
                        subtitle = activity.getString(R.string.settings_app_notifications_hint),
                        leading = ui.iconTile(R.drawable.ic_settings_features),
                        trailing = ui.statusPill(
                            activity.getString(
                                if (notificationsOn) R.string.settings_app_notifications_allowed
                                else R.string.settings_app_notifications_blocked,
                            ),
                            if (notificationsOn) Tone.SUCCESS else Tone.WARNING,
                        ),
                        onClick = { activity.openNotificationSettings() },
                    ),
                ),
            )

            val accessibilityOn = activity.accessibilityEnabled()
            section(
                activity.getString(R.string.settings_app_accessibility),
                listOf<View>(
                    ui.baseRow(
                        title = activity.getString(R.string.settings_app_accessibility_title),
                        subtitle = activity.getString(R.string.settings_app_accessibility_hint),
                        leading = ui.iconTile(R.drawable.ic_shield),
                        trailing = ui.statusPill(
                            activity.getString(
                                if (accessibilityOn) R.string.settings_app_accessibility_enabled
                                else R.string.settings_app_accessibility_disabled,
                            ),
                            if (accessibilityOn) Tone.SUCCESS else Tone.WARNING,
                        ),
                        onClick = { activity.openAccessibilitySettings() },
                    ),
                ),
            )

            section(
                null,
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_row_appearance),
                        activity.getString(R.string.settings_app_appearance_hint),
                        activity.getString(R.string.settings_app_appearance_open),
                    ) { activity.showNativePage("appearance", activity.str("settings_row_appearance")) },
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_row_design_system),
                        activity.getString(R.string.settings_row_design_system_sub),
                        activity.getString(R.string.settings_row_design_system_tag),
                    ) {
                        if (!BuildConfig.DEBUG) {
                            activity.toast(activity.getString(R.string.settings_design_system_debug_only))
                        } else {
                            try {
                                activity.startActivity(OmbUiGalleryActivity.intent(activity))
                            } catch (_: Throwable) {
                                activity.toast(activity.getString(R.string.settings_error))
                            }
                        }
                    },
                ),
            )
            raw(
                SettingsOmb.button(ui, activity.getString(R.string.settings_overview_restart), SettingsOmb.ButtonStyle.OUTLINED) {
                    activity.confirmRestartServer()
                },
            )
            caption(activity.getString(R.string.settings_app_note))
        }
    }

    // ------------------------------------------------------------------- appearance

    private fun appearancePage(): View {
        val config = SettingsData.configRaw
        activity.need(config, PAGE_APPEARANCE)
        if (lookValues == null && !lookRequested) {
            lookRequested = true
            activity.prefs.read { values ->
                activity.runOnUiThread {
                    lookValues = values
                    activity.redrawCurrentPage()
                }
            }
        }
        val values = lookValues
        val configData = config.state.value.data
        val mode = activity.currentThemeMode()
        val modes = listOf(
            SettingsActivity.MODE_SYSTEM,
            SettingsActivity.MODE_LIGHT,
            SettingsActivity.MODE_DARK,
            SettingsActivity.MODE_AMOLED,
        )
        val modeLabels = listOf(
            activity.getString(R.string.settings_appearance_follow_system),
            activity.getString(R.string.settings_appearance_light),
            activity.getString(R.string.settings_appearance_dark),
            activity.getString(R.string.settings_appearance_amoled),
        )
        val selected = modes.indexOf(mode).coerceAtLeast(0)
        val bubblesOn = (values?.get(SettingsWebPrefs.KEY_BUBBLES) ?: "1") != "0"
        val toolCallsOn = configData?.optJSONObject("features")?.optBoolean("showToolCalls", false) == true

        return SettingsOmb.page(ui) {
            section(
                activity.getString(R.string.settings_appearance_look),
                listOf<View>(
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_appearance_theme),
                        subtitle = activity.getString(R.string.settings_appearance_theme_hint),
                        options = modeLabels,
                        selected = selected,
                        onSelect = { index ->
                            activity.applyAppearanceMode(modes[index], activity.dynamicAccentEnabled())
                            activity.toast(activity.getString(R.string.settings_appearance_saved))
                        },
                        forceFull = true,
                    ),
                    if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S) {
                        ui.toggleRow(
                            title = activity.getString(R.string.settings_appearance_dynamic_accent),
                            subtitle = activity.getString(R.string.settings_appearance_dynamic_accent_hint),
                            checked = activity.dynamicAccentEnabled(),
                        ) { enabled ->
                            activity.applyAppearanceMode(activity.currentThemeMode(), enabled)
                            activity.toast(activity.getString(R.string.settings_appearance_saved))
                        }
                    } else {
                        View(activity).apply { visibility = View.GONE }
                    },
                ),
            )
            if (values == null) {
                caption(activity.getString(R.string.settings_loading))
            }
            caption(activity.getString(R.string.settings_appearance_theme_hint))

            section(
                activity.getString(R.string.settings_appearance_chat),
                listOf<View>(
                    ui.toggleRow(
                        title = activity.getString(R.string.settings_appearance_bubbles),
                        subtitle = activity.getString(R.string.settings_appearance_bubbles_hint),
                        checked = bubblesOn,
                    ) { enabled -> setBubbles(enabled) },
                    ui.rowDivider(),
                    ui.toggleRow(
                        title = activity.getString(R.string.settings_appearance_tool_calls),
                        subtitle = activity.getString(R.string.settings_appearance_tool_calls_hint),
                        checked = toolCallsOn,
                    ) { enabled -> setToolCalls(enabled) },
                ),
            )

            // Custom themes are managed natively over /api/themes; chat width
            // and the interface font are the same localStorage keys the web
            // appearance page writes, mirrored through SettingsWebPrefs.
            val chatWidths = listOf("standard", "wide", "full")
            val chatWidthLabels = listOf(
                activity.getString(R.string.settings_w5_chat_width_standard),
                activity.getString(R.string.settings_w5_chat_width_wide),
                activity.getString(R.string.settings_w5_chat_width_full),
            )
            val fonts = listOf("skin", "system", "inter", "poppins", "serif")
            val fontLabels = listOf(
                activity.getString(R.string.settings_w5_font_skin),
                activity.getString(R.string.settings_w5_font_system),
                activity.getString(R.string.settings_w5_font_inter),
                activity.getString(R.string.settings_w5_font_poppins),
                activity.getString(R.string.settings_w5_font_serif),
            )
            section(
                activity.getString(R.string.settings_w5_chat_width),
                listOf<View>(
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_w5_chat_width),
                        subtitle = activity.getString(R.string.settings_w5_chat_width_hint),
                        options = chatWidthLabels,
                        selected = chatWidths.indexOf(values?.get(SettingsWebPrefs.KEY_CHAT_WIDTH).orEmpty()).coerceAtLeast(0),
                        onSelect = { index -> setChatWidth(chatWidths[index]) },
                        forceFull = true,
                    ),
                    ui.rowDivider(),
                    ui.optionsRow(
                        title = activity.getString(R.string.settings_w5_font),
                        subtitle = activity.getString(R.string.settings_w5_font_hint),
                        options = fontLabels,
                        selected = fonts.indexOf(values?.get(SettingsWebPrefs.KEY_FONT).orEmpty()).coerceAtLeast(0),
                        onSelect = { index -> setFont(fonts[index]) },
                        forceFull = true,
                    ),
                ),
            )
            section(
                activity.getString(R.string.settings_w5_themes_title),
                listOf<View>(
                    SettingsOmb.actionRow(
                        ui,
                        activity.getString(R.string.settings_w5_themes_open),
                        activity.getString(R.string.settings_w5_themes_open_hint),
                        activity.getString(R.string.settings_action_manage),
                    ) {
                        activity.showNativePage(
                            SettingsW5Pages.PAGE_THEMES,
                            activity.getString(R.string.settings_w5_themes_title),
                        )
                    },
                ),
            )
            caption(activity.getString(R.string.settings_w5_appearance_web_note))
        }
    }

    /** Writes the same `omb-chat-width` key the web appearance page writes. */
    private fun setChatWidth(id: String) {
        activity.prefs.write(SettingsWebPrefs.KEY_CHAT_WIDTH, if (id == "standard") "" else id) { ok ->
            activity.runOnUiThread {
                if (ok) {
                    lookValues = (lookValues ?: emptyMap()).toMutableMap().apply {
                        if (id == "standard") remove(SettingsWebPrefs.KEY_CHAT_WIDTH) else put(SettingsWebPrefs.KEY_CHAT_WIDTH, id)
                    }
                    Thread({
                        SettingsApi.reportWindowPrefs(activity, "appearance.chatWidth", id)
                    }, "omb-settings-prefs").start()
                    activity.toast(activity.getString(R.string.settings_appearance_saved))
                } else {
                    activity.toast(activity.getString(R.string.settings_error))
                }
                activity.redrawCurrentPage()
            }
        }
    }

    /** Writes the same `omb-font` key the web appearance page writes. */
    private fun setFont(id: String) {
        activity.prefs.write(SettingsWebPrefs.KEY_FONT, if (id == "skin") "" else id) { ok ->
            activity.runOnUiThread {
                if (ok) {
                    lookValues = (lookValues ?: emptyMap()).toMutableMap().apply {
                        if (id == "skin") remove(SettingsWebPrefs.KEY_FONT) else put(SettingsWebPrefs.KEY_FONT, id)
                    }
                    Thread({
                        SettingsApi.reportWindowPrefs(activity, "appearance.font", id)
                    }, "omb-settings-prefs").start()
                    activity.toast(activity.getString(R.string.settings_appearance_saved))
                } else {
                    activity.toast(activity.getString(R.string.settings_error))
                }
                activity.redrawCurrentPage()
            }
        }
    }

    private fun setBubbles(enabled: Boolean) {
        activity.prefs.write(SettingsWebPrefs.KEY_BUBBLES, if (enabled) "1" else "0") { ok ->
            activity.runOnUiThread {
                if (ok) {
                    lookValues = (lookValues ?: emptyMap()).toMutableMap().apply {
                        put(SettingsWebPrefs.KEY_BUBBLES, if (enabled) "1" else "0")
                    }
                    Thread({
                        SettingsApi.reportWindowPrefs(activity, "appearance.userBubbles", enabled)
                    }, "omb-settings-prefs").start()
                    activity.toast(activity.getString(R.string.settings_appearance_saved))
                } else {
                    activity.toast(activity.getString(R.string.settings_error))
                }
                activity.redrawCurrentPage()
            }
        }
    }

    private fun setToolCalls(enabled: Boolean) {
        Thread({
            val result = SettingsApi.patchConfig(
                activity,
                JSONObject().put("features", JSONObject().put("showToolCalls", enabled)),
            )
            activity.runOnUiThread {
                activity.toast(
                    activity.getString(
                        if (result.ok) R.string.settings_appearance_saved else R.string.settings_key_failed,
                        result.error ?: "",
                    ),
                )
                if (result.ok) {
                    AppState.invalidateConfig()
                    refreshStores(SettingsData.configRaw)
                }
            }
        }, "omb-settings-prefs").start()
    }

    private fun refreshStores(vararg stores: com.openmausbot.android.core.state.StateStore<*>) {
        stores.forEach { it.refresh(force = true) }
        activity.pageScope.launch {
            stores.forEach { it.state.first { !it.loading } }
            activity.redrawCurrentPage()
        }
    }

    companion object {
        const val PAGE_TRANSFER = "transfer"
        const val PAGE_ACCOUNT = "account"
        const val PAGE_PLAN = "plan"
        const val PAGE_APP = "app"
        const val PAGE_APPEARANCE = "appearance"

        /** Where the hosted billing console lives (the web app's own link). */
        private const val CLOUD_PLAN_URL = "https://cloud.openmausbot.com/cloud"
    }
}
