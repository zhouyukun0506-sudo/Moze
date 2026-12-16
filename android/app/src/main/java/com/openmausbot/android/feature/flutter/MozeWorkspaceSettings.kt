package com.openmausbot.android.feature.flutter

import android.app.Activity
import android.content.Intent
import android.net.Uri
import androidx.lifecycle.lifecycleScope
import com.openmausbot.android.DiagnosticsExporter
import com.openmausbot.android.HarnessService
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.SettingsActivity
import com.openmausbot.android.SettingsData
import com.openmausbot.android.WorkspaceStore
import com.openmausbot.android.core.state.repositories.UsageRepository
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.IOException

internal class MozeWorkspaceSettings(private val activity: FlutterHomeActivity) {
    private var archivePick: MethodChannel.Result? = null
    private var archive: Uri? = null
    private var exported: SettingsData.BackupExport? = null
    private val preview = MozeBackupPreview()
    private var exportingDocument = false
    @Volatile private var progress: Map<String, Any?>? = null

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        SettingsData.init(activity)
        when (call.method) {
            "account" -> load(result) { account(SettingsData.loadCloudState(activity)) }
            "signIn", "checkSignIn", "signOut" -> load(result) {
                val state = when (call.method) {
                    "signIn" -> SettingsData.startCloudSignIn(activity)
                    "checkSignIn" -> SettingsData.pollCloudSignIn(activity)
                    else -> SettingsData.signOutCloud(activity)
                }
                SettingsData.applyCloudState(state)
                account(state)
            }
            "openSignIn" -> {
                val uri = call.argument<String>("url")?.let(Uri::parse)
                if (uri?.scheme == "https" && uri.host == "cloud.openmausbot.com") open(uri, result)
                else result.error("signin_unavailable", null, null)
            }
            "openBilling" -> open(Uri.parse("https://cloud.openmausbot.com/cloud"), result)
            "openOrganisation", "openTransfer" -> {
                val page = if (call.method == "openOrganisation") "account-org" else "transfer-move"
                activity.startActivity(SettingsActivity.intent(activity, page))
                result.success(null)
            }
            "usage" -> load(result) {
                UsageRepository.loadSettingsProjection(activity)
            }
            "backup" -> load(result) {
                val workspace = WorkspaceStore(activity).active()
                val status = SettingsData.loadBackupStatus(activity)
                mapOf("workspace" to workspace.dir.absolutePath,
                    "busy" to status.busy, "pending" to status.pendingRestore, "safetyCopy" to status.safetyCopyPath)
            }
            "progress" -> result.success(progress)
            "exportDocument501" -> exportDocument(call, result)
            "exportBackup" -> job(result, "export") {
                requireLocal(call)
                exported = null
                val password = password(call)
                val backup = SettingsData.exportWorkspaceBackup(
                    activity, password,
                    onPhase = { phase ->
                        if (phase == SettingsData.BackupPhase.DOWNLOADING) updateProgress("download")
                    },
                    onProgress = { received, total -> updateProgress("download", received, total) },
                )
                requireLocal(call)
                exported = backup
                mapOf("name" to backup.filename, "bytes" to backup.bytes)
            }
            "shareBackup" -> {
                val backup = exported
                if (backup != null && DiagnosticsExporter.share(activity, backup.file, "application/octet-stream", backup.filename)) {
                    result.success(null)
                } else result.error("share_failed", null, null)
            }
            "pickBackup" -> pickBackup(result)
            "previewBackup" -> job(result, "upload") {
                preview.clear()
                val epoch = requireLocal(call)
                val uri = archive ?: throw IOException("Choose a backup archive.")
                val password = password(call)
                val uploaded = SettingsData.uploadBackup(activity, uri) { sent, total ->
                    updateProgress("upload", sent, total)
                }
                updateProgress("preview")
                val checked = SettingsData.previewBackup(activity, uploaded, password)
                check(requireLocal(call) == epoch)
                preview.issue(checked.id, checked.summary.keys().asSequence().associateWith {
                    checked.summary.opt(it)
                }, epoch)
            }
            "restoreBackup" -> job(result, "restore") {
                val epoch = requireLocal(call)
                val staged = preview.consume(call.argument<Boolean>("confirmed") == true,
                    call.argument<String>("previewNonce"), epoch)
                archive = null
                val restored = SettingsData.restoreBackup(activity, staged)
                if (!restored.restored || restored.restoreId != staged) throw IOException("Check restore status.")
                mapOf("verified" to true, "safetyCopy" to restored.safetyCopyPath, "restarting" to restored.restarting)
            }
            "restart" -> {
                HarnessService.restart(activity)
                result.success(null)
            }
            "exportDiagnostics" -> activity.lifecycleScope.launch {
                try {
                    val file = withContext(Dispatchers.IO) { DiagnosticsExporter.build(activity) }
                    if (!DiagnosticsExporter.share(activity, file, "application/zip", "Moze diagnostics")) {
                        throw IOException("The diagnostic archive could not be shared.")
                    }
                    result.success(null)
                } catch (error: Exception) {
                    result.error("diagnostics_failed", error.message, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun requireLocal(call: MethodCall): Long {
        val epoch = requireNotNull(call.argument<Number>("workspaceEpoch")).toLong()
        check(activity.isWorkspaceVisit501(epoch) && RemoteComputerLink.activeComputerId(activity) == null)
        return epoch
    }

    private fun exportDocument(call: MethodCall, result: MethodChannel.Result) {
        if (exportingDocument) {
            result.error("document_busy", null, null)
            return
        }
        exportingDocument = true
        activity.lifecycleScope.launch {
            var staged: MozeDocumentOutput.Document? = null
            try {
                val args = call.arguments as? Map<*, *> ?: error("arguments")
                val source = args["workspace"] as? String ?: error("workspace")
                val epoch = (args["workspaceEpoch"] as? Number)?.toLong() ?: error("epoch")
                fun verify() {
                    val selected = RemoteComputerLink.activeComputerId(activity)?.let { "mac:$it" } ?: "local"
                    check(source == selected && activity.isWorkspaceVisit501(epoch))
                }
                val doc = withContext(Dispatchers.IO) {
                    MozeDocumentOutput.create(activity, args, source, ::verify).also { staged = it }
                }
                verify()
                check(activity.lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED))
                check(DiagnosticsExporter.share(activity, doc.file, doc.mime, doc.file.name))
                staged = null
                result.success(mapOf("ok" to true, "name" to doc.file.name, "bytes" to doc.file.length(), "shared" to true))
            } catch (_: Exception) {
                staged?.file?.delete()
                result.error("document_export_failed", null, null)
            } finally {
                exportingDocument = false
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_BACKUP) return false
        val result = archivePick
        archivePick = null
        val uri = data?.data?.takeIf { resultCode == Activity.RESULT_OK }
        if (uri != null) {
            archive = uri
            preview.clear()
        }
        result?.success(uri != null)
        return true
    }

    private fun pickBackup(result: MethodChannel.Result) {
        if (archivePick != null || progress != null) {
            result.error("backup_busy", null, null)
            return
        }
        archive = null
        preview.clear()
        archivePick = result
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
            }, PICK_BACKUP)
        } catch (error: Exception) {
            archivePick = null
            result.error("file_picker_unavailable", error.message, null)
        }
    }

    private fun password(call: MethodCall): String =
        call.argument<String>("password")?.takeIf { it.length >= 12 }
            ?: throw IOException("Use a password of at least 12 characters.")

    private fun account(state: SettingsData.CloudAccountState): Map<String, Any?> = mapOf(
        "signedIn" to state.signedIn,
        "connecting" to state.connecting,
        "needsAttention" to state.needsAttention,
        "unavailable" to state.unavailable,
        "email" to state.email,
        "plan" to (state.plan ?: state.lastPlanTier ?: state.tier),
        "deviceId" to state.deviceId,
        "code" to state.enrollmentCode,
        "expires" to state.enrollmentExpiresAt,
        "message" to state.message,
        "verificationUrl" to (state.verificationUri ?: SettingsData.lastVerificationUri
            ?: state.enrollmentCode?.let { "https://cloud.openmausbot.com/cloud/desktop?code=${Uri.encode(it)}" }),
    )

    private fun open(uri: Uri, result: MethodChannel.Result) {
        try {
            activity.startActivity(Intent(Intent.ACTION_VIEW, uri))
            result.success(null)
        } catch (error: Exception) {
            result.error("browser_unavailable", error.message, null)
        }
    }

    private fun load(result: MethodChannel.Result, block: () -> Any?) {
        activity.lifecycleScope.launch {
            try {
                result.success(withContext(Dispatchers.IO) { block() })
            } catch (error: Exception) {
                result.error("workspace_settings_failed", error.message, null)
            }
        }
    }

    private fun job(result: MethodChannel.Result, phase: String, block: () -> Any?) {
        if (progress != null || archivePick != null) {
            result.error("backup_busy", null, null)
            return
        }
        updateProgress(phase)
        load(result) {
            try {
                block()
            } finally {
                progress = null
            }
        }
    }

    private fun updateProgress(phase: String, done: Long = 0, total: Long = 0) {
        progress = mapOf("phase" to phase, "done" to done, "total" to total)
    }

    private companion object {
        const val PICK_BACKUP = 7819
    }
}
