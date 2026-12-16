package com.openmausbot.android

import android.content.Context
import com.openmausbot.android.feature.flutter.MozePhoneRelayDomains
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.UUID
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

/**
 * Read-only phone metadata export, explicitly confirmed in Flutter. No new listener,
 * remote method dispatch or raw channel payload. A separate device grant may publish titles.
 * Never use BackendClient.authorized here: that follows the currently selected Mac.
 */
internal object PhoneWorkspaceShare {
    private val consent = PhoneSnapshotConsent { SystemClock.elapsedRealtime() }
    private val pinPattern = Regex("[0-9a-f]{64}")
    private val tokenPattern = Regex("omb_[a-zA-Z0-9_-]{43}")

    private class Scope(
        val localId: String, val phoneId: String, val name: String, val savedAddress: String,
        val fingerprint: String, val pairing: String, val session: String, epoch: Long,
    ) {
        val binding = PhoneSnapshotConsent.scope(
            localId, phoneId, name, savedAddress, fingerprint, pairing, session, epoch.toString(),
        )
    }

    private fun selected(context: Context, macId: String, epoch: () -> Long): Scope {
        val generation = epoch()
        require(generation >= 0 && PhoneSnapshotRows.identifier(macId) != null)
        check(RemoteComputerLink.activeComputerId(context) == null)
        // Read within this process only. No pairing material crosses the Flutter channel.
        val records = JSONArray(
            context.getSharedPreferences("moze_remote_computers", Context.MODE_PRIVATE)
                .getString("records", "[]") ?: "[]"
        )
        val record = (0 until records.length()).asSequence()
            .mapNotNull { records.optJSONObject(it) }.single { it.opt("id") == macId }
        val phoneId = requireNotNull(PhoneSnapshotRows.identifier(record.opt("deviceId")))
        val pin = requireNotNull((record.opt("fp") as? String)?.takeIf { pinPattern.matches(it) })
        val bearer = requireNotNull(SecureCredentialStore(context).get("remote.computer.$macId")
            ?.takeIf { tokenPattern.matches(it) })
        val session = requireNotNull(BackendClient.storedToken(context)?.takeIf { it.isNotBlank() })
        check(generation == epoch())
        return Scope(macId, phoneId, PhoneSnapshotRows.label(record.opt("serverName")) ?: "Mac",
            record.getString("address"), pin, bearer, session, generation)
    }

    fun preview(context: Context, macId: String, scopeEpoch: () -> Long): Map<String, Any?> = safe {
        val scope = selected(context, macId, scopeEpoch)
        PhoneSnapshotLan.target(scope.savedAddress)
        val projection = readLocal(scope.session)
        val rows = projection.rows
        val bytes = checkedProjection(scope, JSONArray(rows))
        // Include envelope overhead so a preview cannot exceed the receiver's limit.
        require(bytes.size <= 64 * 1024 - 256)
        check(MessageDigest.isEqual(scope.binding, selected(context, macId, scopeEpoch).binding))
        mapOf(
            "macId" to macId, "peerId" to scope.phoneId, "macName" to scope.name,
            "rows" to rows, "truncated" to projection.truncated,
            "ticket" to consent.prepare(scope.binding, bytes),
        )
    }

    fun cancel(ticket: String): Boolean = consent.cancel(ticket)

    fun publish(context: Context, macId: String, ticket: String, scopeEpoch: () -> Long): Map<String, Any?> = safe {
        val scope = selected(context, macId, scopeEpoch)
        consent.claim(ticket, scope.binding)
        try {
            val items = JSONArray(readLocal(scope.session).rows)
            val content = checkedProjection(scope, items)
            fun revalidate() = consent.verify(ticket, selected(context, macId, scopeEpoch).binding, content)
            revalidate()
            val snapshotId = UUID.randomUUID().toString()
            val body = JSONObject().put("v", 1).put("deviceId", scope.phoneId)
                .put("snapshotId", snapshotId).put("rows", items).toString().toByteArray()
            require(body.size <= 64 * 1024)
            val result = post(scope, body, ::revalidate)
            revalidate()
            check(PhoneSnapshotReceipt.accepted(scope.phoneId, snapshotId, result.receiptFields()))
            mapOf("accepted" to true, "macId" to macId, "snapshotId" to snapshotId)
        } finally {
            consent.cancel(ticket) // POST is never repeated, including on uncertain delivery.
        }
    }

    /** Fresh, filtered metadata only. Enabled exclusively by the phone-local chat grant.
     * The server checks the exact live generation before accepting or replacing rows. */
    fun publishGranted(context: Context, grant: PhoneCollaborationGrant, network: android.net.Network,
                       epoch: () -> Long) = safe {
        check(grant.permits("chat.read"))
        val scope = selected(context, grant.mac, epoch)
        check(scope.phoneId == grant.phone)
        fun revalidate() {
            check(MessageDigest.isEqual(scope.binding, selected(context, grant.mac, epoch).binding))
            check(grant.boundTo(grant.mac, scope.phoneId, grant.pairedAt,
                PhoneWorkspaceRelay.grantBinding(context, grant.mac, scope.phoneId, grant.pairedAt)))
            check(epoch() >= 0)
        }
        revalidate()
        val held = mutableSetOf<Pair<String,String>>()
        val rows = readLocal(scope.session, held).rows
        val effective = rows.map { row ->
            if (row["kind"] != "thread" || row["unread"] != true) row
            else row + ("unread" to MozePhoneRelayDomains.effectiveUnread(
                context, row["botId"] as String, row["id"] as String, row["updatedAt"] as Long,
                true, row["busy"] == true, (row["botId"] as String to row["id"] as String) in held))
        }
        val items = JSONArray(effective.map { row ->
            if (row["kind"] != "bot" || row["unread"] != true) row
            else {
                val threads = rows.filter { it["kind"] == "thread" && it["botId"] == row["id"] }
                if (threads.none { it["unread"] == true }) row
                else row + ("unread" to effective.any {
                    it["kind"] == "thread" && it["botId"] == row["id"] && it["unread"] == true
                })
            }
        })
        checkedProjection(scope, items)
        val snapshotId = UUID.randomUUID().toString()
        val body = JSONObject().put("v", 1).put("deviceId", scope.phoneId).put("grantId", grant.id)
            .put("snapshotId", snapshotId).put("rows", items).toString().toByteArray()
        require(body.size <= 64 * 1024)
        val result = post(scope, body, ::revalidate, network)
        revalidate()
        check(PhoneSnapshotReceipt.accepted(scope.phoneId, snapshotId, result.receiptFields()))
    }

    fun visibleRows(context: Context, grant: PhoneCollaborationGrant,
                       epoch: () -> Long): List<Map<String, Any>> = safe {
        val scope = selected(context, grant.mac, epoch)
        require(scope.phoneId == grant.phone)
        // This generation bound is local only. No extra fields are published
        // in a shared snapshot, grant, task, or chat response.
        val starts = mutableMapOf<Pair<String, String>, Long>()
        val rows = readLocal(scope.session, starts = starts).rows
        check(MessageDigest.isEqual(scope.binding, selected(context, grant.mac, epoch).binding))
        rows.map { row ->
            if (row["kind"] != "thread" || row["busy"] != true) row
            else starts[row["botId"] as String to row["id"] as String]
                ?.let { row + ("turnStartedAt" to it) } ?: row
        }
    }

    private fun checkedProjection(scope: Scope, rows: JSONArray): ByteArray {
        val wire = rows.toString()
        check(!wire.contains(scope.session) && !wire.contains(scope.pairing))
        return wire.toByteArray()
    }

    fun localRows(context: Context, gate: () -> Unit): List<Map<String, Any>> = safe {
        gate()
        check(RemoteComputerLink.activeComputerId(context) == null)
        val session = requireNotNull(BackendClient.storedToken(context)?.takeIf { it.isNotBlank() })
        val rows = readLocal(session).rows
        gate()
        check(RemoteComputerLink.activeComputerId(context) == null && session == BackendClient.storedToken(context))
        rows
    }

    private fun readLocal(
        session: String, held: MutableSet<Pair<String,String>>? = null,
        starts: MutableMap<Pair<String, String>, Long>? = null,
    ): PhoneSnapshotRows {
        // Progress needs a fresh visibility decision, not a cached grant.
        // Read a bounded metadata prefix. If hidden rows consume it, re-read
        // once from scratch; never join data from two revisions.
        val compact = starts != null
        val page = readPage(session, compact)
        val rows = projectPage(page, held, starts)
        if (!compact || rows.truncated || page.opt("phoneIndexMore") != true) return rows
        starts.clear()
        held?.clear()
        return projectPage(readPage(session, false), held, starts)
    }

    private fun readPage(session: String, compact: Boolean): JSONObject {
        val url = URL(BackendClient.BASE + "/api/bots?messages=0" + if (compact) "&phoneIndex=1" else "")
        val local = url.openConnection(Proxy.NO_PROXY) as HttpURLConnection
        return try {
            local.configure("GET", session)
            response(local, 8 * 1024 * 1024)
        } finally {
            local.disconnect()
        }
    }

    private fun projectPage(
        page: JSONObject, held: MutableSet<Pair<String,String>>?,
        starts: MutableMap<Pair<String, String>, Long>?,
    ): PhoneSnapshotRows {
        val bots = page.getJSONArray("bots")
        val rows = PhoneSnapshotRows()
        for (i in 0 until bots.length()) {
            val bot = bots.optJSONObject(i) ?: continue
            val id = rows.bot(fields(bot)) ?: continue
            val tasks = bot.optJSONArray("tasks") ?: continue
            for (j in 0 until tasks.length()) {
                val task = tasks.optJSONObject(j) ?: continue
                if (!task.isNull("heldUnread")) held?.add(id to task.optString("threadId"))
                rows.thread(id, fields(task))
                if (starts != null) {
                    val since = (task.opt("turnStartedAt") as? Number)?.toLong()
                    if (since != null && since in 1L..8_640_000_000_000_000L) {
                        starts[id to task.optString("threadId")] = since
                    }
                }
                if (rows.truncated) break
            }
            if (rows.truncated) break
        }
        return rows
    }

    private val names = listOf(
        "id", "name", "threadId", "title", "hidden", "sidebarHidden", "archived", "archivedAt",
        "private", "movedTo", "outside", "shared", "botApi", "sharedChat", "closedBy", "busy", "activity", "unread", "updatedAt",
    )
    private fun fields(row: JSONObject): Map<String, Any?> =
        names.associateWith { key -> row.opt(key).takeUnless { it === JSONObject.NULL } }

    // RemoteComputerLink.proxyHttp also tries cached remote endpoints after LAN failure.
    // This new, more restrictive route never changes address and rechecks after the TLS handshake.
    private fun post(scope: Scope, body: ByteArray, revalidate: () -> Unit, network: android.net.Network? = null): JSONObject {
        val url = URL(PhoneSnapshotLan.target(scope.savedAddress))
        val pin = scope.fingerprint.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val trust = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException()
            }
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw CertificateException()
                leaf.checkValidity()
                if (!MessageDigest.isEqual(pin, MessageDigest.getInstance("SHA-256").digest(leaf.encoded))) {
                    throw CertificateException()
                }
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val sockets = SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(trust), null)
        }.socketFactory
        fun pinned(verb: String): HttpsURLConnection {
            val conn = (network?.openConnection(url, Proxy.NO_PROXY) ?: url.openConnection(Proxy.NO_PROXY)) as HttpsURLConnection
            conn.sslSocketFactory = sockets
            // Companion uses a self-signed, address-independent leaf. Verify the same
            // pinned certificate on the actual session as well as in checkServerTrusted.
            conn.setHostnameVerifier { host, session ->
                host == url.host && runCatching {
                    val leaf = session.peerCertificates.first() as X509Certificate
                    trust.checkServerTrusted(arrayOf(leaf), null)
                    true
                }.getOrDefault(false)
            }
            conn.configure(verb, scope.pairing)
            return conn
        }
        // Do not include even a title until the exact selected companion acknowledges
        // this credential and this protocol over the same pinned, LAN-only destination.
        val challenge = pinned("GET")
        try {
            revalidate()
            check(PhoneSnapshotReceipt.ready(scope.phoneId, response(challenge, 4096).receiptFields()))
        } finally {
            challenge.disconnect()
        }
        val conn = pinned("POST")
        try {
            conn.setRequestProperty("Content-Type", "application/json")
            conn.doOutput = true
            conn.setFixedLengthStreamingMode(body.size)
            revalidate()
            conn.connect()
            conn.outputStream.use { out -> revalidate(); out.write(body) }
            return response(conn, 4096)
        } finally {
            conn.disconnect()
        }
    }

    private fun JSONObject.receiptFields(): Map<String, Any?> =
        keys().asSequence().associateWith { opt(it) }

    private fun HttpURLConnection.configure(verb: String, bearer: String) {
        requestMethod = verb
        connectTimeout = 3_000
        readTimeout = 7_000
        useCaches = false
        instanceFollowRedirects = false
        setRequestProperty("Accept", "application/json")
        setRequestProperty("Accept-Encoding", "identity")
        setRequestProperty("Authorization", "Bearer $bearer")
    }

    private fun response(conn: HttpURLConnection, max: Int): JSONObject {
        check(conn.responseCode == 200 && conn.contentLengthLong <= max)
        val buf = ByteArray(8192)
        val result = ByteArrayOutputStream()
        conn.inputStream.use { input ->
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                check(n > 0 && result.size() + n <= max)
                result.write(buf, 0, n)
            }
        }
        return JSONObject(result.toByteArray().toString(Charsets.UTF_8))
    }

    private inline fun <T> safe(action: () -> T): T = try {
        action()
    } catch (_: Exception) {
        // Network, JSON and credential errors must not disclose any raw data via platform exceptions.
        throw IllegalStateException("无法确认本次共享，请核对局域网连接和配对后重新预览。")
    }
}
