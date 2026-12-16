package com.openmausbot.android

import java.net.InetAddress
import java.net.URI
import java.security.MessageDigest
import java.util.UUID

/**
 * One outbound, foreground share. A successful pairing is NOT consent to export.
 * The ticket is local only; its random ID and the public snapshot ID are distinct.
 * Neither raw tokens nor preview text are held after the caller releases the preview.
 */
internal class PhoneSnapshotConsent(private val elapsedMs: () -> Long) {
    private class Pending(val scope: ByteArray, val content: ByteArray, val issued: Long) {
        val ticket = UUID.randomUUID().toString()
        var claimed = false
    }

    private var pending: Pending? = null

    @Synchronized fun prepare(scope: ByteArray, content: ByteArray): String {
        val proposal = Pending(scope.copyOf(), hash(content), elapsedMs())
        pending = proposal
        return proposal.ticket
    }

    @Synchronized fun cancel(ticket: String): Boolean {
        if (pending?.ticket != ticket) return false
        pending = null
        return true
    }

    @Synchronized fun claim(ticket: String, scope: ByteArray) {
        val item = requireCurrent(ticket, scope)
        check(!item.claimed) { "该预览已确认，请勿重复发送。" }
        item.claimed = true
    }

    @Synchronized fun verify(ticket: String, scope: ByteArray, content: ByteArray) {
        val item = requireCurrent(ticket, scope)
        check(item.claimed) { "请在手机上确认本次共享。" }
        if (!MessageDigest.isEqual(item.content, hash(content))) {
            pending = null
            error("手机列表已变化，请重新预览。")
        }
    }

    private fun requireCurrent(ticket: String, scope: ByteArray): Pending {
        val item = pending?.takeIf { it.ticket == ticket } ?: error("共享预览已失效，请重新打开。")
        if (elapsedMs() - item.issued !in 0L until 90_000L || !MessageDigest.isEqual(item.scope, scope)) {
            pending = null
            error("预览已过期或设备已切换，请重新确认。")
        }
        return item
    }

    companion object {
        private fun hash(data: ByteArray) = MessageDigest.getInstance("SHA-256").digest(data)

        /** Length-prefix all fields. This binding is never sent or persisted. */
        fun scope(vararg values: String): ByteArray {
            val digest = MessageDigest.getInstance("SHA-256")
            for (value in values) {
                val bytes = value.toByteArray()
                digest.update(bytes.size.toString().toByteArray())
                digest.update(':'.code.toByte())
                digest.update(bytes)
            }
            return digest.digest()
        }
    }
}

/** Strict wire projection. The input is only local bot/task metadata, never a remote query. */
internal class PhoneSnapshotRows {
    private val seen = mutableSetOf<String>()
    private val items = mutableListOf<Map<String, Any>>()
    val rows: List<Map<String, Any>> get() = items.toList()
    var truncated = false
        private set

    fun bot(data: Map<String, Any?>): String? {
        if (excluded(data) || data["private"] != null || data["movedTo"] != null) return null
        val id = identifier(data["id"]) ?: return null
        if (!add("bot", id, id, data["name"], data)) return null
        return id
    }

    fun thread(botId: String, data: Map<String, Any?>) {
        if ("bot:$botId" !in seen || excluded(data) || data["archivedAt"] != null ||
            data["private"] != null || data["outside"] != null || data["shared"] != null ||
            data["botApi"] != null || data["sharedChat"] != null || data["closedBy"] != null) return
        val id = identifier(data["threadId"]) ?: return
        add("thread", id, botId, data["title"], data)
    }

    private fun excluded(data: Map<String, Any?>) =
        listOf("hidden", "sidebarHidden", "archived").any { data[it] != null && data[it] != false }

    private fun add(kind: String, id: String, bot: String, raw: Any?, data: Map<String, Any?>): Boolean {
        if (items.size >= 100) {
            truncated = true
            return false
        }
        val title = label(raw) ?: if (kind == "bot") "助手" else "未命名会话"
        if (!seen.add("$kind:$id")) return false
        val updated = when (val n = data["updatedAt"]) {
            is Long -> n
            is Int -> n.toLong()
            else -> 0L
        }
        items += linkedMapOf(
            "kind" to kind, "id" to id, "botId" to bot, "title" to title,
            "busy" to (data["busy"] == true || data["activity"] == "working"),
            "unread" to (data["unread"] == true),
            "updatedAt" to if (updated in 0L..8_640_000_000_000_000L) updated else 0L,
        )
        return true
    }

    companion object {
        private val idPattern = Regex("[a-zA-Z0-9_-]{1,80}")
        private val controls = Regex("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]+")
        private val sensitive = Regex(
            """(?i)(?:\b(?:bearer|authorization|password|api[_-]?key|secret|token|密码|令牌)\b|(?:sk-|omb_|ghp_|github_pat_|xox[baprs]-|eyJ)[a-z0-9_-]{8,}|(?:https?|file|content)://|(?:^|[\s:=：])(?:~?/|[a-z]:\\)|/(?:users|home|data|sdcard|storage|private|var|tmp)/)"""
        )
        fun identifier(value: Any?) = (value as? String)?.takeIf { idPattern.matches(it) && !sensitive.containsMatchIn(it) }
        fun label(raw: Any?): String? {
            val text = (raw as? String)?.replace(controls, " ")?.trim()?.takeIf(String::isNotEmpty) ?: return null
            if (sensitive.containsMatchIn(text)) return "已隐藏标题"
            val capped = text.take(100).dropLastWhile { it.isHighSurrogate() }
            return capped.toByteArray().toString(Charsets.UTF_8)
        }
    }
}

/**
 * Restrict this new feature to the saved, explicitly selected private LAN host.
 * No DNS re-resolution between validation and use, discovery, tunnel or relay fallback.
 */
internal object PhoneSnapshotLan {
    const val PATH = "/api/companion/phone/snapshot"
    private val ipv4 = Regex("""[0-9]+(?:\.[0-9]+){3}""")
    private val localName = Regex("""(?i)[a-z0-9-]+(?:\.[a-z0-9-]+)*\.local""")
    fun target(saved: String, resolve: (String) -> List<InetAddress> = { InetAddress.getAllByName(it).toList() }): String {
        val uri = URI(saved)
        val host = uri.host ?: error("缺少 Mac 地址。")
        require(uri.scheme == "https" && uri.rawUserInfo == null &&
            uri.rawPath in setOf("", "/") && uri.rawFragment == null && uri.rawQuery == null &&
            (uri.port == -1 || uri.port in 1..65535))
        val address = if (ipv4.matches(host)) {
            val bytes = host.split('.').map { part ->
                val n = part.toInt()
                require(n in 0..255 && n.toString() == part)
                n.toByte()
            }.toByteArray()
            InetAddress.getByAddress(bytes)
        } else {
            require(localName.matches(host))
            resolve(host).firstOrNull { it.address.size == 4 && it.isSiteLocalAddress } ?: error("找不到局域网中的 Mac。")
        }
        require(address.address.size == 4 && address.isSiteLocalAddress)
        return URI("https", null, address.hostAddress, uri.port, PATH, null, null).toASCIIString()
    }
}

/** A legacy, anonymous or different device must never receive even the metadata body. */
internal object PhoneSnapshotReceipt {
    fun ready(phoneId: String, reply: Map<String, Any?>): Boolean =
        reply.keys == setOf("v", "deviceId", "available") &&
            reply["v"] == 1 && reply["deviceId"] == phoneId && reply["available"] == true

    fun accepted(phoneId: String, snapshotId: String, reply: Map<String, Any?>): Boolean =
        reply.keys == setOf("v", "deviceId", "snapshotId", "accepted") &&
            reply["v"] == 1 && reply["deviceId"] == phoneId && reply["snapshotId"] == snapshotId &&
            reply["accepted"] == true
}
