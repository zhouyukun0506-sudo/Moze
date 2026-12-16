package com.openmausbot.android.feature.flutter

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Base64
import com.openmausbot.android.RemoteComputerLink
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

internal class DesktopUpload {
    private data class Pick(val uri: Uri, val name: String, val size: Long?)

    /** One send() invocation. Cancellation and progress belong to this upload, not to the store. */
    private class Transfer(val key: String, val mac: String, val appContext: Context) {
        val cancelled = AtomicBoolean(false)
        private val cancelSent = AtomicBoolean(false)
        @Volatile var uploadId: String? = null
        @Volatile var transferred: Long = 0L

        fun claimCancelNotification(): Boolean = cancelSent.compareAndSet(false, true)
    }

    private val picks = ConcurrentHashMap<String, Pick>()
    private val activeLock = Any()
    @Volatile private var active: Transfer? = null

    fun select(context: Context, uris: List<Uri>): List<Map<String, Any?>> {
        synchronized(activeLock) {
            check(active == null) { "已有文件正在传输。" }
            picks.clear()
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

    fun cancel() {
        picks.clear()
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

    fun send(context: Context, mac: String, key: String): Map<String, Any?> {
        val transfer = Transfer(key, mac, context.applicationContext)
        synchronized(activeLock) {
            check(active == null) { "已有文件正在传输。" }
            active = transfer
        }
        try {
            val file = picks.remove(key) ?: error("请重新选择文件。")
            require((file.size ?: 0) <= MAX_BYTES) { "单个文件不能超过 1 GB。" }
            fun post(body: JSONObject) = RemoteComputerLink.uploadRequest(transfer.appContext, mac, body)
            fun part(action: String, offset: Long = transfer.transferred) = JSONObject()
                .put("action", action).put("id", transfer.uploadId.orEmpty()).put("offset", offset)
            check(!transfer.cancelled.get()) { "传输已取消。" }
            val id = post(JSONObject().put("action", "begin").put("name", file.name)).getString("id")
            transfer.uploadId = id
            var completed = false
            try {
                check(!transfer.cancelled.get()) { "传输已取消。" }
                val hash = MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(256 * 1024)
                val stream = context.contentResolver.openInputStream(file.uri) ?: error("无法打开所选文件。")
                stream.use { input ->
                    while (true) {
                        check(!transfer.cancelled.get()) { "传输已取消。" }
                        val n = input.read(buffer)
                        if (n < 0) break
                        if (n == 0) continue
                        val offset = transfer.transferred
                        require(offset + n <= MAX_BYTES) { "单个文件不能超过 1 GB。" }
                        hash.update(buffer, 0, n)
                        val payload = Base64.encodeToString(buffer, 0, n, Base64.NO_WRAP or Base64.URL_SAFE)
                        check(!transfer.cancelled.get()) { "传输已取消。" }
                        val response = post(part("append", offset).put("bytes", payload))
                        check(response.getLong("offset") == offset + n) { "Mac 确认的文件长度不一致。" }
                        transfer.transferred = offset + n
                    }
                }
                check(file.size == null || file.size == transfer.transferred) { "文件大小已变化，请重新选择。" }
                check(!transfer.cancelled.get()) { "传输已取消。" }
                val sha = hash.digest().joinToString("") { "%02x".format(it) }
                val result = post(part("finish").put("sha256", sha))
                check(result.getString("sha256") == sha && result.getLong("size") == transfer.transferred) { "文件校验失败。" }
                val receipt = mapOf("name" to result.getString("name"), "size" to transfer.transferred)
                // Commit only if cancellation did not win; then release the single-flight slot.
                synchronized(activeLock) {
                    check(!transfer.cancelled.get()) { "传输已取消。" }
                    completed = true
                    if (active === transfer) active = null
                }
                return receipt
            } finally {
                if (!completed) notifyCancel(transfer)
            }
        } finally {
            synchronized(activeLock) {
                if (active === transfer) active = null
            }
        }
    }

    private companion object {
        const val MAX_BYTES = 1024L * 1024 * 1024
    }
}
