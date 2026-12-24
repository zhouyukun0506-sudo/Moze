package com.openmausbot.android.feature.flutter

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import com.openmausbot.android.RemoteComputerFailure
import com.openmausbot.android.RemoteComputerLink
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Native handoff verification and file controls for Android.
 *
 * The bridge only trusts identifiers, workspace scope and expected leaf/digest
 * metadata; it never accepts a path or handle from a history record. Queries
 * are read-only. Opening/locating is only triggered by an explicit Dart call
 * from the user tapping a record.
 */
object HandoffTransferBridge {
    private const val MAX_PHONE_TO_MAC = 1024L * 1024L * 1024L
    private const val MAX_MAC_TO_PHONE = 500L * 1024L * 1024L
    private val directions = setOf("phoneToMac", "macToPhone")

    fun handle(
        activity: FlutterHomeActivity,
        call: MethodCall,
        result: MethodChannel.Result,
    ): Boolean {
        val method = call.method
        if (method != "verifyHandoffTransfer" &&
            method != "openHandoffFile" &&
            method != "locateHandoffFile") return false
        val args: Map<*, *> = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
        Thread({
            val reply: Map<String, Any?> = try {
                when (method) {
                    "verifyHandoffTransfer" -> verify(activity, args)
                    "openHandoffFile" -> fileAction(activity, "open", args)
                    else -> fileAction(activity, "locate", args)
                }
            } catch (_: Throwable) {
                mapOf("status" to "failed")
            }
            activity.runOnUiThread {
                runCatching { result.success(reply) }
            }
        }, "moze-handoff-bridge").apply {
            isDaemon = true
            start()
        }
        return true
    }

    private fun stringArg(args: Map<*, *>, key: String): String? =
        (args[key] as? String)?.takeIf { it.isNotEmpty() }

    private fun longArg(args: Map<*, *>, key: String): Long? =
        (args[key] as? Number)?.toLong()

    private fun store(context: Context): HandoffTransferStore =
        HandoffTransferStore(File(context.filesDir, "handoff/transfer-map.json"))

    private fun jsonMap(obj: JSONObject): Map<String, Any?> {
        val out = linkedMapOf<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            out[key] = when (val value = obj.get(key)) {
                null, JSONObject.NULL -> null
                is JSONObject -> jsonMap(value)
                else -> value
            }
        }
        return out
    }

    private fun currentScope(context: Context): String =
        RemoteComputerLink.activeComputerId(context)?.let { "mac:$it" } ?: "local"

    private fun verify(activity: FlutterHomeActivity, args: Map<*, *>): Map<String, Any?> {
        val direction = stringArg(args, "direction") ?: return mapOf("status" to "failed")
        if (direction !in directions) return mapOf("status" to "failed")
        return if (direction == "phoneToMac") verifyPhoneToMac(activity, args)
        else verifyMacToPhone(activity, args)
    }

    private fun verifyPhoneToMac(activity: FlutterHomeActivity, args: Map<*, *>): Map<String, Any?> {
        val deviceId = stringArg(args, "deviceId")
        val workspace = stringArg(args, "workspace")
        val name = stringArg(args, "name")
        val size = longArg(args, "size")
        val sha = stringArg(args, "sha256")
        val rawTransfer = stringArg(args, "transferId")
        val rawUpload = stringArg(args, "uploadId")
        if (!HandoffTransferStore.validMacId(deviceId) ||
            !HandoffTransferStore.validWorkspace(workspace) ||
            name == null || !HandoffTransferStore.safeName(name) ||
            (size != null && size !in 0L..MAX_PHONE_TO_MAC) ||
            (sha != null && !HandoffTransferStore.validSha256(sha)) ||
            (rawTransfer != null && !HandoffTransferStore.validTransferId(rawTransfer)) ||
            (rawUpload != null && !HandoffTransferStore.validUploadId(rawUpload))) {
            return mapOf("status" to "failed")
        }
        val transferId = rawTransfer?.takeIf { HandoffTransferStore.validTransferId(it) }
        val argUploadId = rawUpload?.takeIf { HandoffTransferStore.validUploadId(it) }
        if (transferId == null && argUploadId == null) {
            return mapOf("status" to "unable_to_verify")
        }
        if (!RemoteComputerLink.isComputerPaired(activity, deviceId!!)) {
            return mapOf("status" to "unpaired")
        }
        val mapping = transferId?.let { store(activity).find(it) }
        if (mapping == null && argUploadId == null) {
            // Old records without a native tx -> upload id mapping stay honest;
            // never guess by file name or time.
            return mapOf("status" to "unable_to_verify")
        }
        if (mapping != null) {
            val issue = HandoffPolicy.validateMapping(mapping, deviceId, workspace!!, name, size)
            if (issue != null) return mapOf("status" to issue)
        }
        val uploadId = mapping?.uploadId ?: argUploadId
        if (uploadId != null && !HandoffTransferStore.validUploadId(uploadId)) {
            return mapOf("status" to "failed")
        }
        val reply = try {
            RemoteComputerLink.handoffVerifyDesktopUpload(activity, deviceId, uploadId, transferId)
        } catch (error: RemoteComputerFailure) {
            return mapOf("status" to HandoffPolicy.fromFailureState(error.state))
        }
        return HandoffPolicy.verifyFromMac(
            jsonMap(reply), mapping, name, size, sha, uploadId, transferId,
        )
    }

    private fun verifyMacToPhone(activity: FlutterHomeActivity, args: Map<*, *>): Map<String, Any?> {
        val workspace = stringArg(args, "workspace")
        val deviceId = stringArg(args, "deviceId")
        val requestedName = stringArg(args, "name")
        val size = longArg(args, "size")
        val savedName = stringArg(args, "savedName")
        val sha = stringArg(args, "sha256")
        if (!HandoffTransferStore.validMacId(deviceId) ||
            !HandoffTransferStore.validWorkspace(workspace) ||
            (requestedName != null && !HandoffTransferStore.safeName(requestedName)) ||
            (size != null && size !in 0L..MAX_MAC_TO_PHONE)) {
            return mapOf("status" to "failed")
        }
        if (currentScope(activity) != workspace) {
            return mapOf("status" to "workspace_changed")
        }
        // A mac -> phone pending entry has only the requested name; without
        // the receiver's saved name + digest there is no stable file identity.
        if (savedName == null || size == null || sha == null) {
            return mapOf("status" to "unable_to_verify")
        }
        if (!HandoffTransferStore.safeName(savedName) ||
            !HandoffTransferStore.validSha256(sha)) {
            return mapOf("status" to "failed")
        }
        val root = File(activity.filesDir, "workspaces")
        val imports = HandoffLocalFiles.localImports(root)
        if (imports.status == "workspace_changed") return mapOf("status" to "workspace_changed")
        val dir = imports.dir ?: return mapOf("status" to "not_found", "reason" to "missing")
        val match = HandoffLocalFiles.verifyImportsFile(dir, savedName, size, sha)
        val result = HandoffPolicy.localVerifyResult("macToPhone", match, savedName, requestedName)
        if (result["status"] == "found" && workspace != null) {
            return result + mapOf("workspace" to workspace, "folder" to "imports")
        }
        return result
    }

    private fun fileAction(
        activity: FlutterHomeActivity,
        action: String,
        args: Map<*, *>,
    ): Map<String, Any?> {
        val direction = stringArg(args, "direction") ?: return mapOf("status" to "failed")
        val deviceId = stringArg(args, "deviceId")
        val workspace = stringArg(args, "workspace")
        val folder = stringArg(args, "folder")
        val name = stringArg(args, "name")
        val size = longArg(args, "size")
        val sha = stringArg(args, "sha256")
        val transferId = stringArg(args, "transferId")
        val uploadId = stringArg(args, "uploadId")
        if (direction !in directions ||
            !HandoffTransferStore.validMacId(deviceId) ||
            !HandoffTransferStore.validWorkspace(workspace) ||
            !HandoffTransferStore.safeName(name) ||
            size == null || size < 0 ||
            (sha != null && !HandoffTransferStore.validSha256(sha)) ||
            (transferId != null && !HandoffTransferStore.validTransferId(transferId)) ||
            (uploadId != null && !HandoffTransferStore.validUploadId(uploadId))) {
            return mapOf("status" to "failed")
        }
        val expectedFolder = if (direction == "phoneToMac") "Downloads/Moze" else "imports"
        if (folder != expectedFolder) return mapOf("status" to "replaced")
        if (size > if (direction == "phoneToMac") MAX_PHONE_TO_MAC else MAX_MAC_TO_PHONE) {
            return mapOf("status" to "replaced")
        }
        return if (direction == "phoneToMac") {
            phoneToMacFileAction(activity, action, deviceId!!, workspace!!, name!!, size, sha, transferId, uploadId)
        } else {
            macToPhoneFileAction(activity, action, workspace!!, name!!, size, sha)
        }
    }

    private fun phoneToMacFileAction(
        activity: FlutterHomeActivity,
        action: String,
        deviceId: String,
        workspace: String,
        name: String,
        size: Long,
        sha: String?,
        transferId: String?,
        argUploadId: String?,
    ): Map<String, Any?> {
        if (!RemoteComputerLink.isComputerPaired(activity, deviceId)) {
            return mapOf("status" to "unpaired")
        }
        val mapping = transferId?.let { store(activity).find(it) }
        if (mapping == null && argUploadId == null) {
            return mapOf("status" to "unable_to_verify")
        }
        var uploadId = argUploadId
        var expectedSha = sha
        if (mapping != null) {
            if (mapping.state != HandoffTransferStore.STATE_RECEIPT) {
                return mapOf("status" to "unable_to_verify")
            }
            val issue = HandoffPolicy.validateSavedIdentity(
                mapping, deviceId, workspace, name, size, sha,
            )
            if (issue != null) return mapOf("status" to issue)
            uploadId = mapping.uploadId
            expectedSha = sha ?: mapping.sha256
        }
        if (uploadId == null) return mapOf("status" to "unable_to_verify")
        val reply = try {
            RemoteComputerLink.handoffFileAction(
                activity, deviceId, action, uploadId, transferId, name, size, expectedSha,
            )
        } catch (error: RemoteComputerFailure) {
            val mapped = HandoffPolicy.fromFailureState(error.state)
            return mapOf(
                "status" to when (mapped) {
                    "permission", "expired", "revoked" -> "revoked"
                    else -> mapped
                },
            )
        }
        return HandoffPolicy.fileActionFromMac(jsonMap(reply), name, size, expectedSha)
    }

    private fun macToPhoneFileAction(
        activity: FlutterHomeActivity,
        action: String,
        workspace: String,
        name: String,
        size: Long,
        sha: String?,
    ): Map<String, Any?> {
        if (sha == null) return mapOf("status" to "unable_to_verify")
        if (currentScope(activity) != workspace) {
            return mapOf("status" to "workspace_changed")
        }
        val root = File(activity.filesDir, "workspaces")
        val imports = HandoffLocalFiles.localImports(root)
        if (imports.status == "workspace_changed") return mapOf("status" to "workspace_changed")
        val dir = imports.dir ?: return mapOf("status" to "missing")
        val match = HandoffLocalFiles.verifyImportsFile(dir, name, size, sha)
        if (match.status != "found" || match.file == null) {
            return mapOf("status" to match.status)
        }
        val file = match.file
        val status = if (action == "open") {
            onMain(activity) { launchOpen(activity, file, name) } ?: "failed"
        } else {
            onMain(activity) { launchLocate(activity) } ?: "failed"
        }
        val identity = linkedMapOf<String, Any?>(
            "name" to name,
            "size" to size,
            "sha256" to sha,
            "folder" to "imports",
            "workspace" to workspace,
        )
        return when (status) {
            "opened" -> linkedMapOf<String, Any?>("status" to "opened") + identity + mapOf("mode" to "view")
            "opened_send" -> linkedMapOf<String, Any?>("status" to "opened") + identity + mapOf("mode" to "send")
            "located_parent" -> linkedMapOf<String, Any?>("status" to "located_parent") + identity
            "no_app" -> mapOf("status" to "no_app")
            else -> mapOf("status" to "failed")
        }
    }

    private fun <T> onMain(activity: FlutterHomeActivity, block: () -> T): T? {
        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
            return runCatching { block() }.getOrNull()
        }
        val latch = CountDownLatch(1)
        var value: T? = null
        activity.runOnUiThread {
            try {
                value = block()
            } catch (_: Throwable) {
            } finally {
                latch.countDown()
            }
        }
        if (!latch.await(4, TimeUnit.SECONDS)) return null
        return value
    }

    private fun launchOpen(activity: FlutterHomeActivity, file: File, name: String): String {
        if (activity.isFinishing || activity.isDestroyed) return "failed"
        val uri = runCatching {
            FileProvider.getUriForFile(activity, activity.packageName + ".files", file)
        }.getOrNull() ?: return "failed"
        val mime = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
        fun chooser(intent: Intent): Intent {
            intent.clipData = ClipData.newUri(activity.contentResolver, name, uri)
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            return Intent.createChooser(intent, name)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
        val resolved = activity.packageManager.queryIntentActivities(view, PackageManager.MATCH_DEFAULT_ONLY)
        return try {
            if (resolved.isNotEmpty()) {
                activity.startActivity(chooser(view))
                "opened"
            } else {
                val send = Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, uri)
                val sendResolved = activity.packageManager
                    .queryIntentActivities(send, PackageManager.MATCH_DEFAULT_ONLY)
                if (sendResolved.isEmpty()) return "no_app"
                activity.startActivity(chooser(send))
                "opened_send"
            }
        } catch (_: ActivityNotFoundException) {
            "no_app"
        } catch (_: SecurityException) {
            "failed"
        }
    }

    /**
     * App-private workspace folders are not visible to Android's DocumentsUI,
     * so the system file manager can only show its own root. State that
     * honestly instead of opening the picker as if it were the folder.
     */
    private fun launchLocate(activity: FlutterHomeActivity): String {
        if (activity.isFinishing || activity.isDestroyed) return "failed"
        val filesApp = Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_FILES)
        return try {
            if (filesApp.resolveActivity(activity.packageManager) != null) {
                activity.startActivity(filesApp)
                "located_parent"
            } else {
                val picker = Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("*/*")
                if (picker.resolveActivity(activity.packageManager) != null) {
                    activity.startActivity(picker)
                    "located_parent"
                } else "no_app"
            }
        } catch (_: ActivityNotFoundException) {
            "no_app"
        } catch (_: SecurityException) {
            "failed"
        }
    }
}
