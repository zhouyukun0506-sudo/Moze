package com.openmausbot.android.feature.flutter

import android.content.Context
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.provider.OpenableColumns
import android.util.Base64
import com.openmausbot.android.RemoteComputerFailure
import com.openmausbot.android.RemoteComputerLink
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

internal class DesktopUpload(
    private val storeFactory: (Context) -> HandoffTransferStore = {
        HandoffTransferStore(File(it.filesDir, "handoff/transfer-map.json"))
    },
) {
    private data class Pick(val uri: Uri, val name: String, val size: Long?)

    /** Structured failure: FlutterHomeActivity forwards `kind:detail` as the message. */
    private class UploadFailure(val kind: String, private val detail: String) :
        Exception("$kind:$detail") {
        override val message: String get() = "$kind:$detail"
    }

    /** Remembered across retries of one picked handle. */
    private class AttemptState(
        @Volatile var uploadId: String? = null,
        @Volatile var unknown: Boolean = false,
    )

    /** One send() invocation. Cancellation and progress belong to this upload, not to the store. */
    private class Transfer(val key: String, val mac: String, val appContext: Context) {
        val cancelled = AtomicBoolean(false)
        private val cancelSent = AtomicBoolean(false)
        @Volatile var uploadId: String? = null
        @Volatile var transferred: Long = 0L
        @Volatile var transferId: String? = null
        @Volatile var workspace: String = "local"

        fun claimCancelNotification(): Boolean = cancelSent.compareAndSet(false, true)
        fun checkCancelled() {
            if (cancelled.get()) throw UploadFailure("cancelled", "传输已取消。")
        }
    }

    private val picks = ConcurrentHashMap<String, Pick>()
    private val attempts = ConcurrentHashMap<String, AttemptState>()
    private val activeLock = Any()
    @Volatile private var active: Transfer? = null

    fun select(context: Context, uris: List<Uri>): List<Map<String, Any?>> {
        synchronized(activeLock) {
            check(active == null) { "已有文件正在传输。" }
            picks.clear()
            attempts.clear()
        }
        return uris.distinct().map { uri ->
            require(uri.scheme == "content") { "请从系统文件选择器选择文件。" }
            val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            val file = context.contentResolver.query(uri, columns, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val name = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val size = cursor.getColumnIndex(OpenableColumns.SIZE)
                Pick(uri, (if (name >= 0) cursor.getString(name) else null) ?: "File",
                    if (size >= 0 && !cursor.isNull(size)) cursor.getLong(size).takeIf { it >= 0 } else null)
            } ?: error("无法读取文件信息。")
            val key = UUID.randomUUID().toString()
            picks[key] = file
            mapOf("handle" to key, "name" to file.name, "size" to file.size)
        }
    }

    fun progress(key: String): Long {
        val transfer = active
        return if (transfer != null && transfer.key == key) transfer.transferred else 0L
    }

    /**
     * Idempotent and repeatable. Stops the active transfer and asks the Mac to
     * discard its partial file. Picked handles stay usable for an explicit retry
     * until the next picker selection replaces them.
     */
    fun cancel() {
        val transfer = synchronized(activeLock) {
            val current = active ?: return
            current.cancelled.set(true)
            current
        }
        notifyCancel(transfer)
    }

    /** Best-effort Mac cleanup, sent on its own thread so cancellation never blocks on HTTP. */
    private fun notifyCancel(transfer: Transfer) {
        val id = transfer.uploadId ?: return
        if (!transfer.claimCancelNotification()) return
        val appContext = transfer.appContext
        val mac = transfer.mac
        val offset = transfer.transferred
        Thread({
            runCatching {
                RemoteComputerLink.uploadRequest(
                    appContext, mac,
                    JSONObject().put("action", "cancel").put("id", id).put("offset", offset),
                )
            }
        }, "moze-upload-cancel").apply { isDaemon = true; start() }
    }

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

    private fun verifyMacMapping(
        context: Context,
        mac: String,
        mapping: HandoffTransferStore.Mapping,
    ): Map<String, Any?> {
        val reply = try {
            RemoteComputerLink.handoffVerifyDesktopUpload(
                context, mac, mapping.uploadId, mapping.transferId,
            )
        } catch (error: RemoteComputerFailure) {
            return mapOf("status" to HandoffPolicy.fromFailureState(error.state))
        }
        return HandoffPolicy.verifyFromMac(
            jsonMap(reply), mapping, mapping.requestedName, mapping.size, mapping.sha256,
            mapping.uploadId, mapping.transferId,
        )
    }

    fun send(
        context: Context,
        mac: String,
        key: String,
        clientTransferId: String? = null,
        workspace: String? = null,
    ): Map<String, Any?> {
        val transfer = Transfer(key, mac, context.applicationContext)
        synchronized(activeLock) {
            check(active == null) { throw UploadFailure("busy", "已有文件正在传输。") }
            active = transfer
        }
        val appContext = context.applicationContext
        val wakeLock = runCatching {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "moze:desktop-upload")?.apply {
                setReferenceCounted(false)
                acquire(5 * 60 * 1000L)
            }
        }.getOrNull()
        val wifiLock = runCatching {
            val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            @Suppress("DEPRECATION")
            wm?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "moze:desktop-upload")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        }.getOrNull()
        val store = storeFactory(appContext)
        try {
            val file = picks[key] ?: throw UploadFailure("expired", "请重新选择文件。")
            val declared = file.size
            if (declared != null && declared > MAX_BYTES) {
                throw UploadFailure("too_large", "单个文件不能超过 1 GB。")
            }
            if (!HandoffTransferStore.validMacId(mac)) {
                throw UploadFailure("peer_rejected", "Mac 编号无效。")
            }
            val tx = clientTransferId?.takeIf { HandoffTransferStore.validTransferId(it) }
            if (clientTransferId != null && tx == null) {
                throw UploadFailure("expired", "传输编号无效，请重新选择文件。")
            }
            val ws = workspace ?: "local"
            if (!HandoffTransferStore.validWorkspace(ws)) {
                throw UploadFailure("expired", "工作区无效，请重新选择文件。")
            }
            if (!HandoffTransferStore.safeName(file.name)) {
                throw UploadFailure("peer_rejected", "文件名无效，请重新选择文件。")
            }
            transfer.transferId = tx
            transfer.workspace = ws
            fun post(body: JSONObject, allowRetry: Boolean = false): JSONObject {
                var attemptNum = 0
                while (true) {
                    try {
                        return RemoteComputerLink.uploadRequest(transfer.appContext, mac, body)
                    } catch (error: RemoteComputerFailure) {
                        val transient = error.state == "offline" && (!error.mayHaveReachedServer || allowRetry)
                        if (!transient || attemptNum >= 2 || transfer.cancelled.get()) throw error
                        attemptNum++
                        try {
                            Thread.sleep(600L * attemptNum)
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                            throw error
                        }
                    }
                }
            }
            fun classified(error: RemoteComputerFailure): UploadFailure {
                val kind = when (error.state) {
                    "revoked", "expired" -> "expired"
                    "permission" -> "peer_rejected"
                    "unsupported" -> "failed"
                    "offline" -> if (error.mayHaveReachedServer) "unknown" else "offline"
                    else -> "peer_rejected"
                }
                return UploadFailure(kind, error.message)
            }

            // A previous attempt for the same Dart transfer id is verified
            // against the Mac before any new begin/append request can run.
            if (tx != null) {
                val existing = store.find(tx)
                if (existing != null) {
                    val issue = HandoffPolicy.validateMapping(existing, mac, ws, file.name, declared)
                    if (issue != null) {
                        throw UploadFailure("expired", "传输记录与当前文件、设备或工作区不一致，请重新选择文件。")
                    }
                    if (existing.state == HandoffTransferStore.STATE_RECEIPT &&
                        existing.savedName != null && existing.size != null &&
                        existing.sha256 != null && existing.uploadId != null) {
                        attempts.remove(key)
                        picks.remove(key)
                        return linkedMapOf(
                            "name" to existing.savedName,
                            "size" to existing.size,
                            "sha256" to existing.sha256,
                            "uploadId" to existing.uploadId,
                            "transferId" to tx,
                            "recovered" to true,
                            "verified" to true,
                        )
                    }
                    val verify = verifyMacMapping(transfer.appContext, mac, existing)
                    when (verify["status"]) {
                        "found" -> {
                            val savedName = verify["name"] as? String
                            val savedSize = (verify["size"] as? Number)?.toLong()
                            val savedSha = verify["sha256"] as? String
                            val uploadId = (verify["uploadId"] as? String) ?: existing.uploadId
                            if (savedName == null || savedSize == null || savedSha == null || uploadId == null) {
                                throw UploadFailure("verify_failed", "Mac 返回的核对结果不完整，请重试。")
                            }
                            val completed = store.complete(tx, uploadId, savedName, savedSize, savedSha)
                                ?: throw UploadFailure("verify_failed", "Mac 上的文件与本次传输不一致，请重新选择文件。")
                            attempts.remove(key)
                            picks.remove(key)
                            return linkedMapOf(
                                "name" to completed.savedName,
                                "size" to completed.size,
                                "sha256" to completed.sha256,
                                "uploadId" to completed.uploadId,
                                "transferId" to tx,
                                "recovered" to true,
                                "verified" to true,
                            )
                        }
                        "not_found" -> {
                            // Only a definitive Mac answer allows a fresh begin
                            // with the same original transfer id.
                        }
                        "processing" ->
                            throw UploadFailure("unknown", "Mac 仍在处理上次传输，请稍后再核对。")
                        "offline" ->
                            throw UploadFailure("unknown", "暂时无法核对上次传输，请稍后重试。")
                        "permission", "expired" ->
                            throw UploadFailure("expired", "原传输授权已失效，请重新选择文件。")
                        "unpaired" ->
                            throw UploadFailure("unpaired", "这台 Mac 已解除配对，请重新配对后再上传。")
                        "revoked" ->
                            throw UploadFailure("revoked", "这台 Mac 的配对授权已撤销。")
                        "unsupported" ->
                            throw UploadFailure("verify_failed", "Mac 版本无法核对上次传输，请重新选择文件。")
                        else ->
                            throw UploadFailure("verify_failed", "无法核对上次传输，请稍后重试。")
                    }
                }
            }

            val prior = attempts[key]
            if (tx == null && prior != null && prior.unknown) {
                val priorId = prior.uploadId
                if (priorId.isNullOrBlank()) {
                    throw UploadFailure("verify_failed", "无法核对上次的上传结果，请重新选择文件。")
                }
                // Result was unknown: check the Mac receipt before re-uploading.
                val verify = try {
                    post(JSONObject().put("action", "verify").put("id", priorId))
                } catch (error: RemoteComputerFailure) {
                    throw classified(error)
                }
                if (verify.optBoolean("found", false)) {
                    val savedName = verify.optString("name")
                    val savedSize = verify.optLong("size", -1L)
                    if (savedName.isNotBlank() && savedSize >= 0 &&
                        (declared == null || savedSize == declared)) {
                        attempts.remove(key)
                        picks.remove(key)
                        return linkedMapOf("name" to savedName, "size" to savedSize, "verified" to true)
                    }
                    throw UploadFailure("verify_failed", "Mac 上的文件与本次上传不一致，请核对后再试。")
                }
                // No receipt: safe to upload from scratch. The old Mac partial
                // transfer expires on its own after the receiver timeout.
                prior.unknown = false
                prior.uploadId = null
            }
            transfer.checkCancelled()
            // Persist the Dart tx -> pending mapping before any network request.
            if (tx != null) {
                store.begin(tx, mac, ws, file.name, declared)
                    ?: throw UploadFailure("expired", "传输记录与当前文件不一致，请重新选择文件。")
            }
            val begin = try {
                post(JSONObject().put("action", "begin").put("name", file.name).apply {
                    if (tx != null) put("transferId", tx).put("workspace", ws)
                }, allowRetry = true)
            } catch (error: RemoteComputerFailure) {
                throw classified(error)
            }
            val id = begin.optString("id")
            if (!HandoffTransferStore.validUploadId(id)) {
                throw UploadFailure("receipt", "Mac 没有返回传输编号。")
            }
            transfer.uploadId = id
            if (tx != null) {
                store.attachUpload(tx, id)
                    ?: throw UploadFailure("receipt", "无法保存传输编号关联。")
            }
            val attempt = AttemptState(uploadId = id)
            attempts[key] = attempt
            var completed = false
            try {
                transfer.checkCancelled()
                val hash = MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(256 * 1024)
                val stream = try {
                    context.contentResolver.openInputStream(file.uri)
                } catch (error: Exception) {
                    throw UploadFailure("open_failed", "无法打开所选文件。")
                } ?: throw UploadFailure("open_failed", "无法打开所选文件。")
                stream.use { input ->
                    while (true) {
                        transfer.checkCancelled()
                        val n = try {
                            input.read(buffer)
                        } catch (error: Exception) {
                            throw UploadFailure("failed", "读取所选文件失败。")
                        }
                        if (n < 0) break
                        if (n == 0) continue
                        val offset = transfer.transferred
                        if (offset + n > MAX_BYTES) throw UploadFailure("too_large", "单个文件不能超过 1 GB。")
                        hash.update(buffer, 0, n)
                        val payload = Base64.encodeToString(buffer, 0, n, Base64.NO_WRAP or Base64.URL_SAFE)
                        transfer.checkCancelled()
                        val response = try {
                            post(JSONObject().put("action", "append").put("id", id)
                                .put("offset", offset).put("bytes", payload))
                        } catch (error: RemoteComputerFailure) {
                            attempt.unknown = true
                            throw classified(error)
                        }
                        if (response.optLong("offset", -1L) != offset + n) {
                            attempt.unknown = true
                            throw UploadFailure("failed", "Mac 确认的文件长度不一致。")
                        }
                        transfer.transferred = offset + n
                    }
                }
                if (declared != null && declared != transfer.transferred) {
                    throw UploadFailure("size_changed", "文件大小已变化，请重新选择。")
                }
                transfer.checkCancelled()
                val sha = hash.digest().joinToString("") { "%02x".format(it) }
                // If cancellation wins while finish is in flight, the Mac may
                // still publish the file. Verification/receipt decides.
                attempt.unknown = true
                val finishBody = JSONObject().put("action", "finish").put("id", id)
                    .put("offset", transfer.transferred).put("sha256", sha)
                if (tx != null) finishBody.put("transferId", tx)
                val result = try {
                    post(finishBody)
                } catch (error: RemoteComputerFailure) {
                    throw classified(error)
                }
                if (result.optString("sha256") != sha ||
                    result.optLong("size", -1L) != transfer.transferred) {
                    throw UploadFailure("receipt", "Mac 返回的保存回执不匹配。")
                }
                val savedName = result.optString("name")
                if (!HandoffTransferStore.safeName(savedName)) {
                    throw UploadFailure("receipt", "Mac 没有返回保存文件名。")
                }
                // Persist the mapped receipt before returning to Dart; a saved
                // receipt also wins over a stop that arrived during finish.
                val completedMapping = if (tx != null) {
                    store.complete(tx, id, savedName, transfer.transferred, sha)
                        ?: throw UploadFailure("receipt", "Mac 返回的保存回执与传输记录不一致。")
                } else null
                val receipt = linkedMapOf<String, Any?>(
                    "name" to savedName,
                    "size" to transfer.transferred,
                )
                if (completedMapping != null) {
                    receipt["sha256"] = completedMapping.sha256
                    receipt["uploadId"] = completedMapping.uploadId
                    receipt["transferId"] = completedMapping.transferId
                }
                completed = true
                synchronized(activeLock) {
                    attempts.remove(key)
                    picks.remove(key)
                    if (active === transfer) active = null
                }
                return receipt
            } finally {
                if (!completed) {
                    if (transfer.cancelled.get()) {
                        attempts.remove(key)
                    } else if (attempt.uploadId != null && attempts[key] === attempt) {
                        // Any failure after begin may have left a partial or a
                        // finished file on the Mac: verify before retrying.
                        attempt.unknown = true
                    }
                    notifyCancel(transfer)
                }
            }
        } finally {
            runCatching { if (wifiLock?.isHeld == true) wifiLock.release() }
            runCatching { if (wakeLock?.isHeld == true) wakeLock.release() }
            synchronized(activeLock) {
                if (active === transfer) active = null
            }
        }
    }

    private companion object {
        const val MAX_BYTES = 1024L * 1024 * 1024
    }
}
