package com.openmausbot.android.feature.flutter

import java.util.UUID

/**
 * Do not pass the server's staged id to Flutter. Bind its single-use reference
 * to one verified inventory, one foreground workspace epoch and a short lease.
 */
internal class MozeBackupPreview(private val clock: () -> Long = System::nanoTime) {
    private data class Lease(val id: String, val nonce: String, val issued: Long, val epoch: Long)
    private var lease: Lease? = null

    @Synchronized fun clear() { lease = null }

    @Synchronized fun issue(id: String, summary: Map<String, Any?>, epoch: Long): Map<String, Any> {
        lease = null
        require(UUID.fromString(id).toString().equals(id, ignoreCase = true))
        require(epoch >= 0 && summary["format"] == "openmaus.workspace-backup")
        require(summary["version"] == 1 || summary["version"] == 1L)
        val nonce = UUID.randomUUID().toString()
        val result = buildMap<String, Any> {
            for (field in listOf("files", "directories", "bytes", "bots", "groups", "threads", "messages")) {
                val value = summary[field]
                require(value is Int || value is Long)
                put(field, (value as Number).toLong().also { require(it >= 0) })
            }
            put("previewNonce", nonce)
        }
        lease = Lease(id, nonce, clock(), epoch)
        return result
    }

    @Synchronized fun consume(confirmed: Boolean, nonce: String?, epoch: Long): String {
        val staged = requireNotNull(lease)
        check(confirmed && staged.epoch == epoch && staged.nonce == nonce &&
            clock() - staged.issued in 0L until 300_000_000_000L)
        lease = null
        return staged.id
    }
}
