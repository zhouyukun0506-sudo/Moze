package com.openmausbot.android

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.Proxy
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * A failure with a machine-readable state so the Flutter page can show the exact
 * reason next to the device: revoked pairing, offline Mac, a Mac-side permission
 * refusal, an unsupported Companion build, or a failed operation.
 */
internal class RemoteComputerFailure(
    val state: String,
    override val message: String,
    val mayHaveReachedServer: Boolean = false,
) : IllegalStateException(message)

/** Structured pairing refusals; callers never infer a cause from prose. */
internal class PairingFailureException(
    val kind: String,
    override val message: String,
) : IllegalArgumentException(message)

/** Client for the official OpenMausBot Companion pairing protocol and for the
 *  allowlisted workspace calls a paired phone may make through it. */
internal object RemoteComputerLink {
    private const val PREFS = "moze_remote_computers"
    private const val RECORDS = "records"
    private const val ACTIVE_BRAIN_KEY = "active_brain_id"
    private const val TOKEN_PREFIX = "remote.computer."
    private val pairingTokenPattern = Regex("^omb_pair_[A-Za-z0-9_-]{43}$")
    private val idPattern = Regex("^[A-Za-z0-9_-]{1,80}$")
    private val rustDeskIdPattern = Regex("^\\d{5,12}$")
    private val fpPattern = Regex("^[0-9a-f]{64}$")
    private val offlineUntilMs = ConcurrentHashMap<String, Long>()
    private const val OFFLINE_COOLDOWN_MS = 4_000L
    // Confirms fine-grained per-device desktop grants to the Mac companion. Sent on
    // both pairing and every authenticated request so older Macs ignore it harmlessly.
    private const val CLIENT_CAPABILITIES_VERSION = 2
    private const val CLIENT_CAPABILITIES_HEADER = "x-moze-client-capabilities"

    private enum class NetMode { OFFLINE, CELLULAR_ONLY, LAN_CAPABLE }

    @Volatile
    private var activeBrainListener: ((String?) -> Unit)? = null

    /**
     * Active remote brain is intentionally session-scoped so every app cold start
     * prioritizes loading the local phone workspace immediately without stalling
     * on an unreachable Mac.
     */
    @Volatile
    private var sessionBrainId: String? = null

    fun setActiveBrainListener(listener: ((String?) -> Unit)?) {
        activeBrainListener = listener
    }

    fun activeComputerId(context: Context): String? {
        val id = sessionBrainId?.trim()?.takeIf { idPattern.matches(it) } ?: return null
        val stored = records(context)
        val exists = (0 until stored.length()).any { stored.optJSONObject(it)?.optString("id") == id }
        val hasToken = !SecureCredentialStore(context).get(TOKEN_PREFIX + id).isNullOrBlank()
        if (!exists || !hasToken) {
            sessionBrainId = null
            return null
        }
        return id
    }

    fun activeWorkspaceState(context: Context): Map<String, Any?> {
        val activeId = activeComputerId(context) ?: return mapOf(
            "id" to null,
            "mode" to "local",
            "label" to "This device",
            "connected" to true,
        )
        val stored = records(context)
        val row = (0 until stored.length())
            .asSequence()
            .mapNotNull { stored.optJSONObject(it) }
            .firstOrNull { it.optString("id") == activeId }
            ?: return mapOf("id" to null, "mode" to "local", "label" to "This device", "connected" to true)
        return mapOf(
            "id" to activeId,
            "mode" to "mac",
            "label" to row.optString("label", row.optString("serverName", "Mac")),
            "address" to row.optString("address"),
            "tls" to (row.optString("fp").length == 64 || row.optString("address").startsWith("https://")),
            "connected" to true,
        )
    }

    fun setActiveWorkspace(context: Context, rawId: String?): Map<String, Any?> {
        val normalized = rawId?.trim()?.takeIf { it.isNotEmpty() }
        if (normalized == null) {
            sessionBrainId = null
            activeBrainListener?.invoke(null)
            return activeWorkspaceState(context)
        }
        offlineUntilMs.remove(normalized)
        requireRecord(context, normalized)
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + normalized)
        if (token.isNullOrBlank()) {
            throw RemoteComputerFailure("expired", "这台 Mac 的配对凭据已失效，请重新配对。")
        }
        sessionBrainId = normalized
        activeBrainListener?.invoke(normalized)
        return activeWorkspaceState(context)
    }

    @Synchronized
    fun updateRemoteEndpoint(context: Context, id: String, rawUrl: String): Map<String, Any?> {
        offlineUntilMs.remove(id)
        val record = requireRecord(context, id)
        val validated = validateAddress(rawUrl, defaultScheme = "https")
        val endpoints = record.optJSONArray("endpoints") ?: JSONArray()
        val updated = JSONArray().put(JSONObject().put("url", validated).put("kind", "tunnel"))
        for (i in 0 until endpoints.length()) {
            val row = endpoints.optJSONObject(i) ?: continue
            if (row.optString("url") != validated) updated.put(row)
        }
        record.put("endpoints", updated)
        record.put("remoteEndpoint", validated)
        record.put("address", validated)
        val stored = records(context)
        for (i in 0 until stored.length()) {
            if (stored.optJSONObject(i)?.optString("id") == id) {
                stored.put(i, record)
                saveRecords(context, stored)
                break
            }
        }
        return recordMap(record, "connected")
    }

    fun shouldRouteToActiveBrain(context: Context, method: String, path: String): String? {
        val activeId = activeComputerId(context) ?: return null
        val clean = path.substringBefore('?')
        val m = method.uppercase()
        // Never proxy device pairing admin, host/local /api/config settings, local keys, or backup routes.
        // Keeping all /api/config methods (GET and PUT/PATCH) local guarantees reads and writes target the same device.
        if (clean == "/api/config" ||
            clean.startsWith("/api/auth") ||
            clean.startsWith("/.well-known") ||
            clean.startsWith("/api/keys") ||
            clean.startsWith("/api/vault") ||
            clean.startsWith("/api/logins") ||
            clean.startsWith("/api/themes") ||
            clean.startsWith("/api/window-prefs") ||
            clean.startsWith("/api/workspace-backup") ||
            clean.startsWith("/api/companion") ||
            clean.startsWith("/api/devices") ||
            clean == "/api/pair" ||
            clean.startsWith("/api/webhooks") ||
            clean.startsWith("/api/shared-computers") ||
            clean.startsWith("/api/phones") ||
            clean.startsWith("/api/cloud") ||
            clean.startsWith("/api/updates") ||
            (clean.startsWith("/api/cli-") && clean != "/api/cli-test" && clean != "/api/cli-candidates")
        ) {
            return null
        }
        if (clean == "/api/bots" || clean.startsWith("/api/bots/") ||
            clean == "/api/groups" || clean.startsWith("/api/groups/") ||
            clean.startsWith("/api/threads/") ||
            clean.startsWith("/api/moze/") ||
            clean == "/api/inbox" || clean.startsWith("/api/inbox/") ||
            clean == "/api/routines" || clean.startsWith("/api/routines/") ||
            clean.startsWith("/api/routine-runs/") ||
            clean == "/api/search" ||
            clean == "/api/instances" || clean.startsWith("/api/instances/") ||
            clean == "/api/usage" || clean.startsWith("/api/usage/") ||
            clean == "/api/attachments" || clean.startsWith("/api/attachments/") ||
            clean == "/api/files" ||
            clean == "/api/events" ||
            clean == "/api/team-memory" || clean.startsWith("/api/team-memory/") ||
            clean == "/api/team-map" ||
            clean.startsWith("/api/connectors") ||
            clean.startsWith("/api/sidebar-sections") ||
            clean.startsWith("/api/tts/") ||
            clean.startsWith("/api/live/") ||
            clean == "/api/health"
        ) {
            return activeId
        }
        return null
    }

    fun proxyHttp(
        context: Context,
        id: String,
        method: String,
        path: String,
        body: String? = null,
        timeoutMs: Int = 15_000,
    ): BackendClient.Http {
        val record = requireRecord(context, id)
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)
            ?: throw RemoteComputerFailure("expired", "Mac 配对凭据已失效。")
        val rawBytes = body?.toByteArray(Charsets.UTF_8)
        val reply = rawBytesWithFailover(
            context = context,
            record = record,
            method = method,
            path = path,
            rawBody = rawBytes,
            contentType = if (rawBytes != null) "application/json" else null,
            accept = "application/json",
            token = token,
            readTimeoutMs = timeoutMs,
        )
        return BackendClient.Http(reply.code, String(reply.bytes, Charsets.UTF_8))
    }

    data class RawProxyReply(val code: Int, val bytes: ByteArray, val headers: Map<String, String>, val text: String)

    /** Read only a freshly confirmed, visible Mac message attachment. No URL,
     * method, local path or authorization material comes from the caller. */
    internal fun <T> streamMessageAttachment(
        context: Context, id: String, thread: String, message: String,
        ordinal: Int, name: String, attachmentPath: String,
        receive: (java.io.InputStream, Long, String?, () -> Unit) -> T,
    ): T {
        require(idPattern.matches(id) && idPattern.matches(thread) && idPattern.matches(message) &&
            ordinal in 0..255 && name.length in 1..255 && attachmentPath.length in 1..4096)
        val pin = recordFingerprint(requireRecord(context, id))
            ?: throw RemoteComputerFailure("expired", "请使用安全配对重新连接 Mac。")
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)?.takeIf { it.isNotBlank() }
            ?: throw RemoteComputerFailure("expired", "Mac 配对凭据已失效。")
        fun verifyPeer() {
            if (recordFingerprint(requireRecord(context, id)) != pin ||
                SecureCredentialStore(context).get(TOKEN_PREFIX + id) != token) {
                throw RemoteComputerFailure("expired", "Mac 配对已变更。")
            }
        }
        fun selected(): Map<*, *> {
            verifyPeer()
            val rows = threadMessages(context, id, thread, 60)["messages"] as? List<*>
            val row = rows?.filterIsInstance<Map<*, *>>()?.singleOrNull { it["id"] == message && it["role"] == "bot" }
            val entry = (row?.get("attachments") as? List<*>)?.getOrNull(ordinal) as? Map<*, *>
            if (entry == null || entry["kind"] != "file" || entry["name"] != name || entry["path"] != attachmentPath) {
                throw RemoteComputerFailure("changed", "原消息或附件已变化，请刷新会话。")
            }
            return entry
        }
        val entry = selected()
        val record = requireRecord(context, id)
        verifyPeer()
        // Keep the paired record and TLS pin. Never replay
        // this POST or fall back to a different peer during a partial response.
        val base = record.getString("address")
        val body = JSONObject().put("path", attachmentPath).toString().toByteArray(Charsets.UTF_8)
        val conn = openConnection(base, "/api/threads/$thread/messages/$message/file", pin,
            "POST", 20_000, "*/*", token, hasBody = true, allowPinnedRemoteHost = isPinnedRemoteHost(record, base))
        try {
            conn.setRequestProperty("Accept-Encoding", "identity")
            conn.setFixedLengthStreamingMode(body.size)
            conn.outputStream.use { it.write(body) }
            when (conn.responseCode) {
                200 -> Unit
                401, 403 -> throw RemoteComputerFailure("permission", "Mac 拒绝了这次读取。")
                404 -> throw RemoteComputerFailure("changed", "文件或会话已失效。")
                413 -> throw RemoteComputerFailure("size", "文件太大。")
                else -> throw RemoteComputerFailure("failed", "Mac 未返回文件。")
            }
            val size = conn.contentLengthLong
            val declared = (entry["bytes"] as? Number ?: entry["size"] as? Number)?.toLong()
            if (conn.getHeaderField("Content-Disposition")?.substringBefore(';')?.trim()?.equals("attachment", ignoreCase = true) != true ||
                size !in 0L..(500L * 1024 * 1024) || (declared != null && declared != size)) {
                throw RemoteComputerFailure("size", "文件长度或类型不符。")
            }
            return conn.inputStream.use { stream ->
                receive(stream, size, entry["sha256"] as? String) {
                    if (selected() != entry) throw RemoteComputerFailure("changed", "附件已变化。")
                    verifyPeer()
                }
            }
        } finally {
            conn.disconnect()
        }
    }


    fun proxyRawBytes(
        context: Context,
        id: String,
        method: String,
        path: String,
        rawBody: ByteArray? = null,
        contentType: String? = null,
        accept: String = "*/*",
        timeoutMs: Int = 20_000,
    ): RawProxyReply {
        val record = requireRecord(context, id)
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)
            ?: throw RemoteComputerFailure("expired", "Mac 配对凭据已失效。")
        val reply = rawBytesWithFailover(
            context = context,
            record = record,
            method = method,
            path = path,
            rawBody = rawBody,
            contentType = contentType,
            accept = accept,
            token = token,
            readTimeoutMs = timeoutMs,
        )
        return RawProxyReply(reply.code, reply.bytes, reply.headers, reply.text)
    }

    fun openActiveEventConnection(context: Context, id: String, query: String): HttpURLConnection? {
        val record = runCatching { requireRecord(context, id) }.getOrNull() ?: return null
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id) ?: return null
        val fp = recordFingerprint(record)
        for (candidate in candidateBases(context, record)) {
            val allowPinnedRemote = isPinnedRemoteHost(record, candidate)
            val conn = runCatching {
                openConnection(
                    base = candidate,
                    path = query,
                    fingerprint = fp,
                    method = "GET",
                    readTimeoutMs = 0,
                    accept = "text/event-stream",
                    token = token,
                    allowStreamingZeroTimeout = true,
                    allowPinnedRemoteHost = allowPinnedRemote,
                )
            }.getOrNull() ?: continue
            val code = runCatching { conn.responseCode }.getOrElse {
                conn.disconnect()
                -1
            }
            if (code in 200..299) {
                rememberAddress(context, record, candidate)
                return conn
            }
            conn.disconnect()
            if (code == 401 || code == 403) return null
        }
        return null
    }

    /**
     * Streams MJPEG multipart frames from Companion `/api/companion/desktop/stream`.
     * Returns `false` when the endpoint is unsupported (HTTP 404), so the caller
     * can seamlessly fall back to adaptive `/frame` polling.
     */
    fun streamDesktopFrames(
        context: Context,
        id: String,
        maxWidth: Int,
        isStopped: () -> Boolean,
        onFrame: (Map<String, Any?>) -> Unit,
    ): Boolean {
        val record = requireRecord(context, id)
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)
            ?: throw RemoteComputerFailure("expired", "本机保存的配对凭据不可读，请重新扫码配对。")
        val bounded = maxWidth.coerceIn(320, 3_840)
        val fp = recordFingerprint(record)
        for (candidate in candidateBases(context, record)) {
            val allowPinnedRemote = isPinnedRemoteHost(record, candidate)
            val conn = runCatching {
                openConnection(
                    base = candidate,
                    path = "/api/companion/desktop/stream?maxWidth=$bounded",
                    fingerprint = fp,
                    method = "GET",
                    readTimeoutMs = 0,
                    accept = "multipart/x-mixed-replace",
                    token = token,
                    allowStreamingZeroTimeout = true,
                    allowPinnedRemoteHost = allowPinnedRemote,
                )
            }.getOrNull() ?: continue
            try {
                val code = conn.responseCode
                if (code == 404) {
                    conn.disconnect()
                    return false
                }
                if (code !in 200..299) {
                    val err = runCatching { conn.errorStream?.bufferedReader()?.use { it.readText() }.orEmpty() }.getOrDefault("")
                    throw failureFor(code, parse(err))
                }
                rememberAddress(context, record, candidate)
                val input = java.io.BufferedInputStream(conn.inputStream, 64 * 1024)
                while (!isStopped()) {
                    var line = readAsciiLine(input) ?: break
                    while (line.isEmpty()) {
                        line = readAsciiLine(input) ?: return true
                    }
                    if (!line.startsWith("--")) continue
                    var contentLength = -1
                    var width = 0
                    var height = 0
                    var hostAgeMs: Long? = null
                    var seq = 0L
                    while (true) {
                        val h = readAsciiLine(input) ?: return true
                        if (h.isEmpty()) break
                        val colon = h.indexOf(':')
                        if (colon > 0) {
                            val name = h.substring(0, colon).trim().lowercase()
                            val value = h.substring(colon + 1).trim()
                            when (name) {
                                "content-length" -> contentLength = value.toIntOrNull() ?: -1
                                "x-frame-width" -> width = value.toIntOrNull() ?: 0
                                "x-frame-height" -> height = value.toIntOrNull() ?: 0
                                "x-frame-age-ms" -> hostAgeMs = value.toLongOrNull() ?: -1L
                                "x-frame-seq" -> seq = value.toLongOrNull() ?: 0L
                            }
                        }
                    }
                    if (contentLength <= 0 || contentLength > 16 * 1024 * 1024) break
                    val jpeg = ByteArray(contentLength)
                    var read = 0
                    while (read < contentLength) {
                        val n = input.read(jpeg, read, contentLength - read)
                        if (n < 0) return true
                        read += n
                    }
                    if (!isStopped()) {
                        onFrame(
                            mapOf(
                                "bytes" to jpeg,
                                "width" to width,
                                "height" to height,
                                "sequence" to seq,
                                "hostAgeMs" to hostAgeMs,
                                "at" to System.currentTimeMillis(),
                            ),
                        )
                    }
                }
                return true
            } catch (ssl: SSLException) {
                if (isFingerprintMismatch(ssl)) {
                    throw RemoteComputerFailure("failed", "Mac 安全证书已变更，请在 Mac 刷新二维码后重新扫码配对。")
                }
            } catch (_: IOException) {
                if (isStopped()) return true
            } finally {
                runCatching { conn.disconnect() }
            }
        }
        throw RemoteComputerFailure("offline", "连不上这台 Mac。")
    }

    /** Lists open user windows on the paired Mac so the phone can cast a single app. */
    fun desktopWindows(context: Context, id: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        val reply = authorizedJson(context, record, "GET", "/api/companion/desktop/windows")
        val raw = reply.optJSONArray("windows") ?: JSONArray()
        val windows = mutableListOf<Map<String, Any?>>()
        for (i in 0 until raw.length()) {
            val row = raw.optJSONObject(i) ?: continue
            windows.add(jsonObjectToMap(row))
        }
        return mapOf(
            "ok" to reply.optBoolean("ok", true),
            "activeWindowId" to reply.optInt("activeWindowId", 0),
            "windows" to windows,
        )
    }

    /** Focuses (and optionally resizes to fit phone aspect) a single Mac window, or 0 for full desktop. */
    fun focusDesktopWindow(
        context: Context,
        id: String,
        windowId: Int,
        pid: Int? = null,
        fitAspect: Double? = null,
        restore: Boolean = true,
    ): Map<String, Any?> {
        val record = requireRecord(context, id)
        val body = JSONObject().put("windowId", windowId).put("restore", restore)
        if (pid != null && pid > 0) body.put("pid", pid)
        if (fitAspect != null && fitAspect.isFinite() && fitAspect > 0) body.put("fitAspect", fitAspect)
        val reply = authorizedJson(context, record, "POST", "/api/companion/desktop/window/focus", body)
        return jsonObjectToMap(reply)
    }

    /** Opens a long-lived hardware-encoded Annex-B H.264 stream from the Mac. */
    fun openDesktopH264Stream(
        context: Context,
        id: String,
        maxWidth: Int,
        fps: Int = 60,
        bitrate: Int = 10_000_000,
    ): HttpURLConnection? {
        val record = requireRecord(context, id)
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)
            ?: throw RemoteComputerFailure("expired", "本机保存的配对凭据不可读，请重新扫码配对。")
        val boundedW = maxWidth.coerceIn(640, 3_840)
        val boundedFps = fps.coerceIn(15, 60)
        val boundedBitrate = bitrate.coerceIn(1_000_000, 45_000_000)
        val fp = recordFingerprint(record)
        for (candidate in candidateBases(context, record)) {
            val allowPinnedRemote = isPinnedRemoteHost(record, candidate)
            val conn = runCatching {
                openConnection(
                    base = candidate,
                    path = "/api/companion/desktop/h264?width=$boundedW&fps=$boundedFps&bitrate=$boundedBitrate",
                    fingerprint = fp,
                    method = "GET",
                    readTimeoutMs = 0,
                    accept = "application/octet-stream",
                    token = token,
                    allowStreamingZeroTimeout = true,
                    allowPinnedRemoteHost = allowPinnedRemote,
                )
            }.getOrNull() ?: continue
            val code = runCatching { conn.responseCode }.getOrElse {
                runCatching { conn.disconnect() }
                -1
            }
            if (code == 404) {
                conn.disconnect()
                return null
            }
            if (code !in 200..299) {
                val err = runCatching { conn.errorStream?.bufferedReader()?.use { it.readText() }.orEmpty() }.getOrDefault("")
                conn.disconnect()
                throw failureFor(code, parse(err))
            }
            rememberAddress(context, record, candidate)
            return conn
        }
        throw RemoteComputerFailure("offline", "连不上这台 Mac。")
    }

    private fun readAsciiLine(input: java.io.InputStream): String? {
        val out = java.io.ByteArrayOutputStream(128)
        while (true) {
            val b = input.read()
            if (b < 0) return if (out.size() == 0) null else out.toString("UTF-8")
            if (b == '\n'.code) {
                val bytes = out.toByteArray()
                val end = if (bytes.isNotEmpty() && bytes.last() == '\r'.code.toByte()) bytes.size - 1 else bytes.size
                return String(bytes, 0, end, Charsets.UTF_8)
            }
            out.write(b)
            if (out.size() > 8192) return out.toString("UTF-8")
        }
    }

    fun connect(
        context: Context,
        rawAddress: String,
        rawCode: String,
        rawFingerprint: String? = null,
        allowInsecureHttp: Boolean = false,
    ): Map<String, Any?> {
        val explicitFp = rawFingerprint?.trim()?.lowercase()?.takeIf { fpPattern.matches(it) }
        val hostGuess = runCatching {
            val s = rawAddress.trim()
            URI(if (s.contains("://")) s else "https://$s").host.orEmpty()
        }.getOrDefault("")
        val resolvedFp = explicitFp ?: MacLanDiscovery.findFingerprint(hostGuess)
        val defaultScheme = if (resolvedFp != null || !allowInsecureHttp) "https" else "http"
        val base = validateAddress(rawAddress, defaultScheme)
        return connectCredential(
            context,
            base,
            normalizeCredential(rawCode),
            macName = "Mac",
            fingerprint = resolvedFp,
            allowInsecureHttp = allowInsecureHttp,
        )
    }

    fun connectInvite(
        context: Context,
        rawLink: String,
        allowInsecureHttp: Boolean = false,
    ): Map<String, Any?> {
        val invite = try {
            parsePairingInvite(rawLink)
        } catch (error: IllegalArgumentException) {
            throw PairingFailureException("bad_qr", error.message ?: "配对二维码无效或已失效。")
        }
        if (invite.scheme == "http" && !allowInsecureHttp) {
            throw PairingFailureException(
                "insecure_http_blocked",
                "默认禁止无证书指纹的明文 HTTP 配对；请使用 HTTPS 二维码或显式确认允许明文连接。",
            )
        }
        val scheme = invite.scheme ?: if (invite.fp != null || !allowInsecureHttp) "https" else "http"
        val rawCandidates = listOfNotNull(invite.address, invite.bonjour)
        var lastError: Throwable? = null
        for (rawHost in rawCandidates) {
            val base = runCatching { validateAddress(rawHost, scheme) }.getOrElse {
                throw PairingFailureException("bad_qr", it.message ?: "配对二维码里的电脑地址无效。")
            }
            try {
                return connectCredential(
                    context = context,
                    rawAddress = base,
                    credential = invite.credential,
                    macName = invite.macName,
                    rustDeskId = invite.rustDeskId,
                    fingerprint = invite.fp,
                    allowInsecureHttp = allowInsecureHttp,
                )
            } catch (failure: RemoteComputerFailure) {
                if (failure.state != "offline") throw failure
                lastError = failure
            }
        }
        throw lastError ?: RemoteComputerFailure("offline", "无法连接到 Mac 伴侣服务；请确认与电脑在同一 Wi-Fi。")
    }

    private data class PairingInvite(
        val address: String,
        val credential: String,
        val macName: String,
        val rustDeskId: String?,
        val scheme: String?,
        val fp: String?,
        val bonjour: String?,
    )

    private fun parsePairingInvite(raw: String): PairingInvite {
        val uri = runCatching { URI(raw.trim()) }.getOrNull()
            ?: throw IllegalArgumentException("二维码不是有效的 Moze 配对链接。")
        if (uri.scheme != "openmausbot" || uri.host != "pair" || uri.rawUserInfo != null ||
            uri.rawPath.orEmpty().isNotEmpty() || uri.rawFragment != null
        ) throw IllegalArgumentException("二维码链接类型不受支持；请扫描 Mac Moze 的设备配对二维码。")
        val fields = linkedMapOf<String, String>()
        val query = uri.rawQuery ?: throw IllegalArgumentException("配对二维码缺少连接信息。")
        for (part in query.split('&')) {
            if (part.isEmpty()) continue
            val split = part.split('=', limit = 2)
            val key = URLDecoder.decode(split[0], StandardCharsets.UTF_8.name())
            val value = URLDecoder.decode(split.getOrElse(1) { "" }, StandardCharsets.UTF_8.name())
            if (fields.put(key, value) != null) throw IllegalArgumentException("配对二维码包含重复字段。")
        }
        val allowed = setOf("address", "token", "code", "name", "desktop", "scheme", "fp", "bonjour")
        if (fields.keys.any { it !in allowed }) throw IllegalArgumentException("配对二维码包含未知字段。")
        val address = fields["address"]?.trim().orEmpty()
        if (address.isEmpty()) throw IllegalArgumentException("配对二维码缺少电脑地址。")
        val token = fields["token"]?.trim().orEmpty()
        val code = fields["code"]?.trim().orEmpty()
        if (!pairingTokenPattern.matches(token)) {
            throw IllegalArgumentException("配对二维码没有有效的一次性凭据。请在 Mac 上刷新二维码后重试。")
        }
        if (code.isNotEmpty() && !code.matches(Regex("^\\d{6}$"))) {
            throw IllegalArgumentException("配对二维码中的确认码无效。请在 Mac 上刷新二维码后重试。")
        }
        val rawScheme = fields["scheme"]?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        if (rawScheme != null && rawScheme != "https" && rawScheme != "http") {
            throw IllegalArgumentException("配对二维码包含不受支持的协议。")
        }
        val rawFp = fields["fp"]?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        if (rawFp != null && !fpPattern.matches(rawFp)) {
            throw IllegalArgumentException("配对二维码中的证书指纹格式无效。")
        }
        val bonjour = fields["bonjour"]?.trim()?.takeIf { it.isNotEmpty() }
        val name = pairingLabel(fields["name"], "Moze Mac")
        val rustDeskId = fields["desktop"]?.trim()?.takeIf { rustDeskIdPattern.matches(it) }
        return PairingInvite(address, token, name, rustDeskId, rawScheme, rawFp, bonjour)
    }

    // The QR name describes the Mac, not the phone. Share the public model
    // only; a user-assigned Bluetooth name can contain personal information.
    private fun pairingLabel(value: String?, fallback: String): String =
        value.orEmpty().filterNot { it.isISOControl() || it.category == CharCategory.FORMAT }
            .trim().take(60).dropLastWhile { it.isHighSurrogate() }
            .takeUnless { it.isBlank() || it.equals("unknown", ignoreCase = true) } ?: fallback

    fun createNoiseInitiator(
        remoteStaticKey: ByteArray,
        psk: ByteArray,
        transport: Byte = NoiseNkPsk0Client.TRANSPORT_DIRECT,
        appName: String = "moze-android",
    ): Pair<String, NoiseNkPsk0Client.PhoneHello> {
        val conn = NoiseNkPsk0Client.newConn()
        val connB64u = NoiseNkPsk0Client.b64u(conn)
        val payload1 = NoiseNkPsk0Client.encodePayload1(conn, appName)
        val hello = NoiseNkPsk0Client.phoneHello(
            remoteStatic = remoteStaticKey,
            psk = psk,
            transport = transport,
            payload1 = payload1,
            expectedConnB64u = connB64u,
        )
        return connB64u to hello
    }

    private fun connectCredential(
        context: Context,
        rawAddress: String,
        credential: String,
        macName: String,
        rustDeskId: String? = null,
        fingerprint: String? = null,
        allowInsecureHttp: Boolean = false,
    ): Map<String, Any?> {
        val defaultScheme = if (fingerprint != null || !allowInsecureHttp) "https" else "http"
        val base = validateAddress(rawAddress, defaultScheme)
        if (base.startsWith("http://") && !allowInsecureHttp) {
            throw PairingFailureException(
                "insecure_http_blocked",
                "默认禁止无证书指纹的明文 HTTP 配对；请使用 HTTPS 二维码或显式确认允许明文连接。",
            )
        }
        require(fingerprint == null || (base.startsWith("https://") && fpPattern.matches(fingerprint))) {
            "有证书指纹的 Mac 必须通过 HTTPS 配对，请刷新二维码。"
        }
        val requestId = UUID.randomUUID().toString()
        val pairBody = JSONObject()
            .put("deviceName", pairingLabel(android.os.Build.MODEL, "Android"))
            .put("pairRequestId", requestId)
            .put("capabilitiesVersion", CLIENT_CAPABILITIES_VERSION)
        if (pairingTokenPattern.matches(credential)) pairBody.put("credential", credential)
        else pairBody.put("code", credential)
        val reply = try {
            rawRequest(base, "POST", "/api/pair", pairBody, fingerprint = fingerprint)
        } catch (failure: RemoteComputerFailure) {
            throw PairingFailureException(pairingKindFor(failure), failure.message)
        }
        if (reply.code !in 200..299) {
            val refusal = parse(reply.body)
            val kind = pairingKindForReply(reply.code, refusal.optString("code"))
            throw PairingFailureException(kind, pairError(reply.code, reply.body))
        }
        val paired = parse(reply.body)
        val token = paired.optString("token")
        val device = paired.optJSONObject("device") ?: JSONObject()
        val deviceId = device.optString("id")
        if (token.isBlank() || deviceId.isBlank()) {
            throw PairingFailureException("host_rejected", "电脑没有返回有效的伴侣设备凭据，请在电脑端重新开启配对。")
        }

        // The official protocol intentionally has no token-read endpoint. This private,
        // bearer-authenticated route proves the new credential is usable before storing it,
        // and carries the Mac's current desktop (RustDesk) metadata when the host provides it.
        val verified = try {
            rawRequest(base, "GET", "/api/companion/endpoints", token = token, fingerprint = fingerprint)
        } catch (failure: RemoteComputerFailure) {
            throw PairingFailureException(pairingKindFor(failure), failure.message)
        }
        val verifiedJson = parse(verified.body)
        if (verified.code != 200 || verifiedJson.optJSONArray("endpoints") == null) {
            throw PairingFailureException("host_rejected", "配对请求已兑换，但设备凭据验证失败。请在电脑端移除此设备后重试。")
        }
        val id = UUID.randomUUID().toString()
        SecureCredentialStore(context).put(TOKEN_PREFIX + id, token)
        val macLabel = pairingLabel(paired.optString("serverName"), macName)
        val record = JSONObject()
            .put("id", id)
            .put("address", base)
            .put("deviceId", deviceId)
            .put("label", macLabel)
            .put("serverName", macLabel)
            .put("pairedAt", System.currentTimeMillis())
        if (fingerprint != null) record.put("fp", fingerprint)
        paired.optJSONArray("hosts")?.let { record.put("hosts", it) }
        (verifiedJson.optJSONArray("endpoints") ?: paired.optJSONArray("endpoints"))?.let { record.put("endpoints", it) }
        val desktop = desktopFrom(endpointDesktop = verifiedJson.optJSONObject("desktop"), record = null, fallbackId = rustDeskId)
        if (desktop != null) record.put("desktop", JSONObject(desktop))
        // Both pairing and credential verification used the same mandatory TLS pin.
        val verifiedFp = fingerprint
        synchronized(this) {
            val stored = records(context)
            val replaced = mutableListOf<String>()
            for (i in stored.length() - 1 downTo 0) {
                val old = stored.optJSONObject(i) ?: continue
                if (!AssistantMacGrant.matchesHost(verifiedFp, recordFingerprint(old))) continue
                replaced.add(old.getString("id"))
                stored.remove(i)
            }
            saveRecords(context, stored.put(record))
            for (old in replaced) {
                // A replacement TLS pairing must never inherit collaboration.
                PhoneCollaboration.revoke(context, old)
                if (assistantGrant(context)?.macId == old) setAssistantMac(context, null)
                if (sessionBrainId == old) setActiveWorkspace(context, null)
                SecureCredentialStore(context).remove(TOKEN_PREFIX + old)
            }
        }
        return recordMap(record, "connected")
    }

    fun list(context: Context): List<Map<String, Any?>> = records(context).let { stored ->
        buildList {
            for (index in 0 until stored.length()) {
                val row = stored.optJSONObject(index) ?: continue
                val id = row.optString("id")
                val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)
                val selected = assistantGrant(context)?.takeIf { it.macId == id }
                val outcome: Pair<Reply?, String?>? = if (token.isNullOrBlank()) null else try {
                    rawRequestWithFailover(context, row, "GET", "/api/companion/endpoints", token = token) to null
                } catch (failure: RemoteComputerFailure) {
                    if (failure.state == "certificate_changed") {
                        if (selected != null) revokeIfCurrent(context, selected)
                        PhoneCollaboration.pause(context, id)
                        null to "certificate_changed"
                    } else {
                        null to "offline"
                    }
                } catch (_: Throwable) {
                    null to "offline"
                }
                val response = outcome?.first
                val state = when {
                    token.isNullOrBlank() -> "expired"
                    outcome?.second == "certificate_changed" -> "certificate_changed"
                    response?.code == 200 -> "connected"
                    response?.code == 401 || response?.code == 403 -> "revoked"
                    else -> "offline"
                }
                if (selected != null && state == "revoked") revokeIfCurrent(context, selected)
                add(
                    recordMap(row, state) +
                        ("assistantEnabled" to (state != "certificate_changed" && assistantGrant(context)?.macId == id)) +
                        ("continuationHandoffAccess" to (state != "certificate_changed" &&
                            com.openmausbot.android.feature.flutter.MozeV060Bridge.isComputerContinuationHandoffEnabled(context, id))),
                )
            }
        }
    }

    /**
     * The real Mac workspace, read through the Companion's allowlisted proxy:
     * live harness health/version, bots with their conversation lists, provider
     * engines, and the host's desktop (RustDesk) metadata. Nothing is copied to
     * or stored on the phone.
     */
    fun snapshot(context: Context, id: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        val started = System.currentTimeMillis()
        val endpoints = authorizedJson(context, record, "GET", "/api/companion/endpoints")
        val botsJson = authorizedJson(context, record, "GET", "/api/bots")
        val instances = runCatching { authorizedJson(context, record, "GET", "/api/instances") }.getOrNull()
        val health = runCatching { authorizedJson(context, record, "GET", "/api/health") }.getOrNull()

        val bots = botsJson.optJSONArray("bots") ?: JSONArray()
        val botRows = mutableListOf<Map<String, Any?>>()
        val threadRows = mutableListOf<Map<String, Any?>>()
        var unread = 0
        var busy = false
        for (i in 0 until bots.length()) {
            val bot = bots.optJSONObject(i) ?: continue
            val tasks = bot.optJSONArray("tasks") ?: JSONArray()
            if (bot.optBoolean("unread")) unread++
            if (bot.optBoolean("busy")) busy = true
            for (t in 0 until tasks.length()) {
                val task = tasks.optJSONObject(t) ?: continue
                if (task.optBoolean("unread")) unread++
                if (task.optBoolean("busy")) busy = true
                threadRows.add(
                    mapOf(
                        "botId" to bot.optString("id"),
                        "botName" to bot.optString("name"),
                        "threadId" to task.optString("threadId"),
                        "title" to task.optString("title", "New conversation"),
                        "unread" to task.optBoolean("unread"),
                        "busy" to task.optBoolean("busy"),
                        "updatedAt" to task.optLong("updatedAt"),
                    ),
                )
            }
            val firstTask = if (tasks.length() > 0) tasks.optJSONObject(0) else null
            botRows.add(
                mapOf(
                    "id" to bot.optString("id"),
                    "name" to bot.optString("name", "Bot"),
                    "section" to bot.optString("section"),
                    "color" to bot.optString("color"),
                    "unread" to bot.optBoolean("unread"),
                    "busy" to bot.optBoolean("busy"),
                    "threadCount" to tasks.length(),
                    "lastThreadId" to (firstTask?.optString("threadId") ?: ""),
                    "lastThreadTitle" to (firstTask?.optString("title") ?: ""),
                    "lastActivityAt" to (firstTask?.optLong("updatedAt") ?: 0L),
                ),
            )
        }
        threadRows.sortByDescending { (it["updatedAt"] as? Long) ?: 0L }
        val engineRows = mutableListOf<Map<String, Any?>>()
        val instanceArray = instances?.optJSONArray("instances") ?: JSONArray()
        for (i in 0 until instanceArray.length()) {
            val instance = instanceArray.optJSONObject(i) ?: continue
            val state = instance.optJSONObject("snapshot")?.optString("state", "unknown") ?: "unknown"
            val models = instance.optJSONObject("models")?.optJSONArray("options")?.length() ?: 0
            engineRows.add(
                mapOf(
                    "instanceId" to instance.optString("instanceId"),
                    "name" to instance.optString("displayName", instance.optString("label", "Engine")),
                    "state" to state,
                    "ready" to (state == "ready" || state == "available"),
                    "models" to models,
                ),
            )
        }
        val readyEngines = engineRows.count { it["ready"] == true }
        // The embedded desktop lives in the Mac app, not in a separate remote-control
        // app. Its status comes from the same authenticated Companion connection.
        val desktop = runCatching { desktopJson(context, record) }.getOrNull()
        val version = endpoints.optString("version").takeIf { it.isNotBlank() }
            ?: health?.optString("version").takeIf { !it.isNullOrBlank() }
        return mapOf(
            "state" to "connected",
            "id" to record.optString("id"),
            "label" to record.optString("label", "Mac"),
            "address" to record.optString("address"),
            "serverName" to endpoints.optString("serverName", record.optString("serverName", "Mac")),
            "version" to (version ?: ""),
            "harness" to mapOf(
                "pid" to (health?.optLong("pid") ?: 0L),
                "version" to (health?.optString("version") ?: ""),
                "box" to (health?.optString("box") ?: ""),
            ),
            "bots" to botRows,
            "threads" to threadRows.take(40),
            "engines" to engineRows,
            "engineCount" to engineRows.size,
            "readyEngines" to readyEngines,
            "botCount" to botRows.size,
            "threadCount" to threadRows.size,
            "unreadCount" to unread,
            "busy" to busy,
            "desktop" to (desktop ?: mapOf("available" to false, "running" to false)),
            "latencyMs" to (System.currentTimeMillis() - started),
            "readAt" to System.currentTimeMillis(),
        )
    }

    /** The Mac app's embedded desktop status: permissions, screen size and server state. */
    fun desktopState(context: Context, id: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        return desktopJson(context, record)
    }

    /**
     * Read-only preflight for one paired Mac. It never writes files, sends chat,
     * synthesizes input, saves an address, touches the offline cooldown or
     * clears a pairing. Only fixed phase/capability codes and timings leave this
     * function; messages, addresses, fingerprints and identifiers do not.
     */
    fun checkConnection(context: Context, id: String): Map<String, Any?> {
        val started = System.currentTimeMillis()
        val record = runCatching { requireRecord(context, id) }.getOrNull()
        if (record == null) {
            val steps = listOf(
                step("host", "unavailable", "offline", started, 0),
                step("identity", "unverified", "not_checked", started, 0),
                step("pairing", "unavailable", "pairing_unavailable", started, 0),
                step("capabilities", "unverified", "not_checked", started, 0),
            )
            return mapOf(
                "checkedAt" to started,
                "durationMs" to 0,
                "steps" to steps,
                "capabilities" to mapOf(
                    "workspace" to capability("not_allowed", "unverified", "permission_denied"),
                    "files" to capability("not_allowed", "unverified", "permission_denied"),
                    "desktop" to capability("not_allowed", "unverified", "permission_denied"),
                ),
            )
        }
        val fp = recordFingerprint(record)
        val netMode = currentNetMode(context)
        val bases = if (netMode == NetMode.OFFLINE) emptyList() else candidateBases(context, record, netMode)
        var usedBase: String? = null
        var hostState = "unavailable"
        var hostCode = if (netMode == NetMode.OFFLINE) "network_unavailable" else "offline"
        var identityState = "unverified"
        var identityCode = "not_checked"
        var identityMismatch = false
        var clientTooOld = false
        val hostStarted = System.currentTimeMillis()
        if (netMode == NetMode.OFFLINE) {
            hostCode = "network_unavailable"
        } else if (bases.isEmpty()) {
            hostCode = "offline"
        } else {
            for (base in bases) {
                try {
                    val reply = rawRequest(
                        base, "GET", "/api/health", token = null, readTimeoutMs = 4_000,
                        fingerprint = fp, allowPinnedRemoteHost = isPinnedRemoteHost(record, base),
                    )
                    val parsed = parse(reply.body)
                    if (reply.code == 200 && parsed.optString("app") == "openmausbot") {
                        usedBase = base
                        hostState = "confirmed"
                        hostCode = "reachable"
                        identityMismatch = false
                        if (fp != null) {
                            identityState = "confirmed"
                            identityCode = "certificate_pinned"
                        } else {
                            identityState = "unverified"
                            identityCode = "unencrypted"
                        }
                        break
                    }
                    if (reply.code == 426) {
                        usedBase = base
                        hostState = "confirmed"
                        hostCode = "reachable"
                        identityMismatch = false
                        identityState = if (fp != null) "confirmed" else "unverified"
                        identityCode = if (fp != null) "certificate_pinned" else "unencrypted"
                        clientTooOld = true
                        break
                    }
                } catch (failure: RemoteComputerFailure) {
                    if (failure.state == "certificate_changed" || failure.message.contains("安全证书")) {
                        hostState = "confirmed"
                        hostCode = "reachable"
                        identityState = "notAllowed"
                        identityCode = "certificate_changed"
                        identityMismatch = true
                        continue
                    }
                    if (failure.message.contains("超时")) {
                        hostCode = "timeout"
                    } else if (failure.message.contains("无网络") || failure.message.contains("移动流量")) {
                        hostCode = "network_unavailable"
                    } else {
                        hostCode = "offline"
                    }
                } catch (_: Throwable) {
                    hostCode = "offline"
                }
            }
        }
        val hostDuration = (System.currentTimeMillis() - hostStarted).toInt()
        val steps = mutableListOf<Map<String, Any?>>()
        steps.add(step("host", hostState, hostCode, hostStarted, hostDuration))
        steps.add(step("identity", identityState, identityCode, hostStarted, hostDuration))

        var pairingState = "unverified"
        var pairingCode = "not_checked"
        var pairingStarted = System.currentTimeMillis()
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + record.optString("id"))
        var caps = mapOf(
            "workspace" to capability("unknown", "unverified", "not_checked"),
            "files" to capability("unknown", "unverified", "not_checked"),
            "desktop" to capability("unknown", "unverified", "not_checked"),
        )
        if (clientTooOld) {
            pairingState = "notAllowed"
            pairingCode = "client_too_old"
            caps = mapOf(
                "workspace" to capability("unknown", "unavailable", "client_too_old"),
                "files" to capability("unknown", "unavailable", "client_too_old"),
                "desktop" to capability("unknown", "unavailable", "client_too_old"),
            )
        } else if (identityMismatch) {
            pairingState = "notAllowed"
            pairingCode = "certificate_changed"
            caps = mapOf(
                "workspace" to capability("not_allowed", "unverified", "permission_denied"),
                "files" to capability("not_allowed", "unverified", "permission_denied"),
                "desktop" to capability("not_allowed", "unverified", "permission_denied"),
            )
        } else if (usedBase != null) {
            if (token.isNullOrBlank()) {
                pairingState = "notAllowed"
                pairingCode = "pairing_expired"
                caps = mapOf(
                    "workspace" to capability("not_allowed", "unverified", "permission_denied"),
                    "files" to capability("not_allowed", "unverified", "permission_denied"),
                    "desktop" to capability("not_allowed", "unverified", "permission_denied"),
                )
            } else {
                try {
                    val allowRemote = isPinnedRemoteHost(record, usedBase)
                    val endpoints = rawRequest(
                        usedBase, "GET", "/api/companion/endpoints", token = token, readTimeoutMs = 5_000,
                        fingerprint = fp, allowPinnedRemoteHost = allowRemote,
                    )
                    val endpointsJson = parse(endpoints.body)
                    val refusalCode = endpointsJson.optString("code")
                    if (endpoints.code == 200 && endpointsJson.optJSONArray("endpoints") != null) {
                        pairingState = "confirmed"
                        pairingCode = "pairing_valid"
                        // Read-only workspace probe. /api/instances is small and
                        // consistently present on the Companion allowlist.
                        val workspaceReply = runCatching {
                            rawRequest(
                                usedBase, "GET", "/api/instances", token = token, readTimeoutMs = 5_000,
                                fingerprint = fp, allowPinnedRemoteHost = allowRemote,
                            )
                        }.getOrNull()
                        val workspaceCap = when (workspaceReply?.code) {
                            200 -> capability("allowed", "available", null)
                            401 -> capability("not_allowed", "unverified", "permission_denied")
                            else -> capability("allowed", "unavailable", null)
                        }
                        val (desktopCap, filesCap) = checkDesktopAndFileCapabilities(
                            usedBase, token, fp, allowRemote,
                        )
                        caps = mapOf(
                            "workspace" to workspaceCap,
                            "files" to if (workspaceReply?.code == 401) {
                                capability("not_allowed", "unverified", "permission_denied")
                            } else {
                                filesCap
                            },
                            "desktop" to desktopCap,
                        )
                        if (workspaceReply?.code == 401) {
                            pairingState = "notAllowed"
                            pairingCode = "pairing_revoked"
                        }
                    } else if (endpoints.code == 401) {
                        pairingState = "notAllowed"
                        pairingCode = "pairing_revoked"
                        caps = mapOf(
                            "workspace" to capability("not_allowed", "unverified", "permission_denied"),
                            "files" to capability("not_allowed", "unverified", "permission_denied"),
                            "desktop" to capability("not_allowed", "unverified", "permission_denied"),
                        )
                    } else if (endpoints.code == 426 || refusalCode == "client_upgrade_required") {
                        pairingState = "notAllowed"
                        pairingCode = "client_too_old"
                        caps = mapOf(
                            "workspace" to capability("unknown", "unavailable", "client_too_old"),
                            "files" to capability("unknown", "unavailable", "client_too_old"),
                            "desktop" to capability("unknown", "unavailable", "client_too_old"),
                        )
                    } else if (endpoints.code == 404) {
                        pairingState = "unavailable"
                        pairingCode = "unsupported"
                    } else {
                        pairingState = "unavailable"
                        pairingCode = "pairing_unavailable"
                    }
                } catch (failure: RemoteComputerFailure) {
                    if (failure.message.contains("安全证书")) {
                        pairingState = "notAllowed"
                        pairingCode = "certificate_changed"
                    } else if (failure.message.contains("超时")) {
                        pairingState = "unavailable"
                        pairingCode = "timeout"
                    } else {
                        pairingState = "unavailable"
                        pairingCode = "pairing_unavailable"
                    }
                } catch (_: Throwable) {
                    pairingState = "unavailable"
                    pairingCode = "pairing_unavailable"
                }
            }
        }
        val pairingDuration = (System.currentTimeMillis() - pairingStarted).toInt()
        steps.add(step("pairing", pairingState, pairingCode, pairingStarted, pairingDuration))

        val capStarted = System.currentTimeMillis()
        val capState: String
        val capCode: String
        if (pairingState != "confirmed") {
            capState = if (pairingState == "notAllowed") "notAllowed" else "unverified"
            capCode = if (pairingState == "notAllowed") "not_checked" else "not_checked"
        } else {
            val allChecked = caps.values.all { row ->
                row["available"] != "unverified" && row["grant"] != "unknown"
            }
            capState = "confirmed"
            capCode = if (allChecked) "capabilities_checked" else "capabilities_partial"
        }
        steps.add(step("capabilities", capState, capCode, capStarted, (System.currentTimeMillis() - capStarted).toInt()))
        return mapOf(
            "checkedAt" to started,
            "durationMs" to (System.currentTimeMillis() - started).toInt(),
            "steps" to steps,
            "capabilities" to caps,
        )
    }

    private fun checkDesktopAndFileCapabilities(
        base: String,
        token: String,
        fp: String?,
        allowRemote: Boolean,
    ): Pair<Map<String, Any?>, Map<String, Any?>> {
        return try {
            val reply = rawRequest(
                base, "GET", "/api/companion/desktop/info", token = token, readTimeoutMs = 4_000,
                fingerprint = fp, allowPinnedRemoteHost = allowRemote,
            )
            val json = parse(reply.body)
            when (reply.code) {
                200 -> {
                    val screen = json.optBoolean("screenRecording", false)
                    val accessibility = json.optBoolean("accessibility", false)
                    val capsObj = json.optJSONObject("capabilities")
                    val control = when {
                        json.has("controlAvailable") -> json.optBoolean("controlAvailable")
                        capsObj?.has("control") == true -> capsObj.optBoolean("control")
                        else -> accessibility
                    }
                    val desktopCap = when {
                        !screen -> capability("allowed", "unavailable", "screen_recording_missing")
                        !accessibility || !control -> capability("allowed", "unavailable", "accessibility_missing")
                        else -> capability("allowed", "available", null)
                    }
                    val filesCap = if (capsObj != null && capsObj.has("upload")) {
                        if (capsObj.optBoolean("upload", false)) {
                            capability("allowed", "available", null)
                        } else {
                            capability("not_allowed", "unverified", "permission_denied")
                        }
                    } else {
                        capability("unknown", "unverified", "not_checked")
                    }
                    desktopCap to filesCap
                }
                403 -> {
                    val code = json.optString("code")
                    when (code) {
                        "client_upgrade_required" -> {
                            val cap = capability("unknown", "unavailable", "client_too_old")
                            cap to cap
                        }
                        "file_revoked" -> capability("unknown", "unverified", "not_checked") to
                            capability("not_allowed", "unverified", "permission_denied")
                        "view_revoked", "control_revoked", "exec_revoked" ->
                            capability("not_allowed", "unverified", "permission_denied") to
                                capability("unknown", "unverified", "not_checked")
                        else -> {
                            val cap = capability("not_allowed", "unverified", "permission_denied")
                            cap to cap
                        }
                    }
                }
                426 -> {
                    val cap = capability("unknown", "unavailable", "client_too_old")
                    cap to cap
                }
                503 -> capability("allowed", "unavailable", "desktop_service_unavailable") to
                    capability("allowed", "unavailable", "desktop_service_unavailable")
                404 -> {
                    val cap = capability("unknown", "unverified", "not_checked")
                    cap to cap
                }
                else -> {
                    val cap = capability("unknown", "unverified", "not_checked")
                    cap to cap
                }
            }
        } catch (failure: RemoteComputerFailure) {
            if (failure.state == "certificate_changed" || failure.message.contains("安全证书")) {
                val cap = capability("not_allowed", "unavailable", "permission_denied")
                cap to cap
            } else {
                val cap = capability("unknown", "unverified", "not_checked")
                cap to cap
            }
        } catch (_: Throwable) {
            val cap = capability("unknown", "unverified", "not_checked")
            cap to cap
        }
    }

    private fun capability(grant: String, available: String, reason: String?): Map<String, Any?> =
        buildMap {
            put("grant", grant)
            put("available", available)
            if (reason != null) put("reason", reason)
        }

    private fun step(
        phase: String,
        state: String,
        code: String,
        at: Long,
        durationMs: Int,
    ): Map<String, Any?> = mapOf(
        "phase" to phase,
        "state" to state,
        "code" to code,
        "at" to at,
        "durationMs" to durationMs.coerceAtLeast(0),
    )

    @Synchronized
    fun assistantGrant(context: Context): AssistantMacGrant? {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val id = prefs.getString("assistantMac", null) ?: return null
        val registration = prefs.getString("assistantRegistration", null) ?: return null
        // Old selections did not bind a host pin; the user must opt in again.
        val pin = prefs.getString("assistantHostFingerprint", null) ?: return null
        return AssistantMacGrant(id, registration, pin)
    }

    @Synchronized
    fun setAssistantMac(context: Context, id: String?) {
        val old = assistantGrant(context)
        if (id == old?.macId) return
        val next = id?.let {
            val record = requireRecord(context, it)
            require(!SecureCredentialStore(context).get(TOKEN_PREFIX + it).isNullOrBlank()) { "请重新配对这台 Mac。" }
            AssistantMacGrant.issue(it, recordFingerprint(record))
        }
        check(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("assistantMac", next?.macId)
            .putString("assistantHostFingerprint", next?.hostFingerprint)
            .putString("assistantRegistration", next?.registration).commit()) { "无法保存助手授权。" }
        MacSharedComputerBridge.changed(context, old)
    }

    @Synchronized
    private fun revokeIfCurrent(context: Context, grant: AssistantMacGrant) {
        // A delayed 401 from the old pairing must not disconnect a newly selected Mac.
        if (assistantGrant(context) == grant) setAssistantMac(context, null)
    }

    @Synchronized
    fun assistantLabel(context: Context, grant: AssistantMacGrant): String? {
        val row = runCatching { requireRecord(context, grant.macId) }.getOrNull() ?: return null
        if (!grant.permits(assistantGrant(context), row.optString("id"), recordFingerprint(row))) return null
        return row.optString("serverName").ifBlank { row.optString("label", "Mac") }
    }

    private fun checkDispatch(context: Context, record: JSONObject, dispatch: AssistantMacDispatch) {
        if (!dispatch.permits(assistantGrant(context), record.optString("id"), recordFingerprint(record))) {
            throw RemoteComputerFailure("revoked", "目标 Mac 已断开、授权已变更或任务已取消。")
        }
    }

    /** The Mac user's home folder, for the shared-computer folder grant. */
    fun desktopHome(context: Context, id: String): String? {
        val record = requireRecord(context, id)
        val info = authorizedJson(context, record, "GET", "/api/companion/desktop/info")
        return info.optString("home").takeIf { it.startsWith("/") }
    }

    /** Runs one shell command on the Mac through the paired Companion, for the
     * shared-computer bridge. The request can outlive the normal 10s read timeout. */
    fun runCommand(context: Context, dispatch: AssistantMacDispatch, command: String, timeoutSeconds: Int): MacCommandReceipt {
        val record = requireRecord(context, dispatch.grant.macId)
        val seconds = timeoutSeconds.coerceIn(1, 900)
        val reply = authorizedJson(
            context,
            record,
            "POST",
            "/api/companion/desktop/exec",
            JSONObject().put("command", command).put("timeout_seconds", seconds),
            readTimeoutMs = (seconds + 30) * 1_000,
            dispatch = dispatch,
        )
        return MacCommandReceipt.parse(reply.keys().asSequence().associateWith { reply.opt(it) })
    }

    /** One JPEG frame from the Mac's own capture server, proxied for this paired device. */
    fun desktopFrame(context: Context, id: String, maxWidth: Int, dispatch: AssistantMacDispatch? = null): Map<String, Any?> {
        val record = requireRecord(context, id)
        val bounded = maxWidth.coerceIn(320, 3_840)
        val reply = rawBytesRequest(context, record, "GET", "/api/companion/desktop/frame?maxWidth=$bounded", dispatch)
        if (reply.code == 401 && dispatch != null) revokeIfCurrent(context, dispatch.grant)
        if (reply.code !in 200..299) throw failureFor(reply.code, parse(reply.text))
        if (reply.bytes.isEmpty()) throw RemoteComputerFailure("failed", "Mac 返回了空画面。")
        return mapOf(
            "bytes" to reply.bytes,
            "width" to (reply.headers["x-frame-width"]?.toIntOrNull() ?: 0),
            "height" to (reply.headers["x-frame-height"]?.toIntOrNull() ?: 0),
            "sequence" to (reply.headers["x-frame-seq"]?.toLongOrNull() ?: 0L),
            "hostAgeMs" to reply.headers["x-frame-age-ms"]?.let { it.toLongOrNull() ?: -1L },
            "at" to System.currentTimeMillis(),
        )
    }

    fun uploadRequest(context: Context, id: String, body: JSONObject): JSONObject {
        val record = requireRecord(context, id)
        return authorizedJson(context, record, "POST", "/api/companion/desktop/upload", body, 30_000)
    }

    /** F6 0.7.0 structured delegation to the paired Mac's desktop service. */
    fun v070Delegate(context: Context, id: String, body: JSONObject, timeoutMs: Int = 15_000): JSONObject {
        val record = handoffRecord(context, id) ?: throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
        return authorizedJson(context, record, "POST", "/api/companion/desktop/delegate", body, timeoutMs, updateAddress = false)
    }

    /** Per-device grants confirmed by the paired Mac Companion. Read-only. */
    fun v070Capabilities(context: Context, id: String): JSONObject {
        val record = handoffRecord(context, id) ?: throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
        return authorizedJson(
            context,
            record,
            "GET",
            "/api/companion/capabilities",
            null,
            8_000,
            updateAddress = false,
        )
    }

    /** Read-only saved-transfer verification through the companion's file route. */
    fun handoffVerifyDesktopUpload(
        context: Context,
        id: String,
        uploadId: String?,
        transferId: String?,
    ): JSONObject {
        val body = JSONObject().put("action", "verify")
        if (uploadId != null) body.put("id", uploadId)
        if (transferId != null) body.put("transferId", transferId)
        val record = handoffRecord(context, id) ?: throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
        return authorizedJson(context, record, "POST", "/api/companion/desktop/upload", body, 8_000, updateAddress = false)
    }

    /** Bidirectional F5 continuation handoff request over the paired Companion TLS link. */
    fun continuationHandoffJson(
        context: Context,
        id: String,
        method: String,
        path: String,
        body: JSONObject? = null,
        timeoutMs: Int = 10_000,
    ): JSONObject {
        val record = handoffRecord(context, id) ?: throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
        return authorizedJson(context, record, method, path, body, timeoutMs, updateAddress = false)
    }

    /** User-triggered open/locate on the Mac; the Mac re-verifies its own receipt. */
    fun handoffFileAction(
        context: Context,
        id: String,
        action: String,
        uploadId: String?,
        transferId: String?,
        name: String,
        size: Long,
        sha256: String?,
    ): JSONObject {
        require(action == "open" || action == "locate")
        val body = JSONObject().put("action", action)
            .put("name", name).put("size", size)
        if (sha256 != null) body.put("sha256", sha256)
        if (uploadId != null) body.put("id", uploadId)
        if (transferId != null) body.put("transferId", transferId)
        val record = handoffRecord(context, id) ?: throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
        return authorizedJson(context, record, "POST", "/api/companion/desktop/upload", body, 15_000)
    }

    fun isComputerPaired(context: Context, id: String): Boolean {
        if (!idPattern.matches(id)) return false
        val stored = records(context)
        for (i in 0 until stored.length()) {
            if (stored.optJSONObject(i)?.optString("id") == id) return true
        }
        return false
    }

    private fun handoffRecord(context: Context, id: String): JSONObject? {
        if (!idPattern.matches(id)) return null
        val stored = records(context)
        for (i in 0 until stored.length()) {
            val row = stored.optJSONObject(i) ?: continue
            if (row.optString("id") == id) return row
        }
        return null
    }

    /** Mouse, wheel, text and key events, applied by the Mac app's own desktop server. */
    fun sendDesktopInput(context: Context, id: String, events: List<Map<String, Any?>>, dispatch: AssistantMacDispatch? = null): Map<String, Any?> {
        val record = requireRecord(context, id)
        if (events.isEmpty()) return mapOf("ok" to true, "applied" to 0)
        val body = JSONObject().put("events", JSONArray(events))
        val reply = authorizedJson(context, record, "POST", "/api/companion/desktop/input", body, dispatch = dispatch)
        if (!reply.optBoolean("ok", false)) {
            val message = reply.optString("error").ifBlank { "Mac 没有应用这次输入。" }
            throw when (reply.optString("code")) {
                "accessibility_denied" -> RemoteComputerFailure("accessibility", message)
                "control_revoked", "control_disabled", "control_unavailable" ->
                    RemoteComputerFailure("control_revoked", message)
                else -> RemoteComputerFailure("permission", message)
            }
        }
        val out = linkedMapOf<String, Any?>(
            "ok" to true,
            "applied" to reply.optInt("applied"),
        )
        reply.optJSONObject("editor")?.let { out["editor"] = jsonObjectToMap(it) }
        val cursor = reply.optString("cursor").trim()
        if (cursor.isNotEmpty()) out["cursor"] = cursor
        return out
    }

    /** One native screen-action call from the phone assistant's shared-computer
     * tools. Returns an MCP-shaped result (content blocks) for the harness. */
    fun desktopTool(context: Context, dispatch: AssistantMacDispatch, name: String, arguments: JSONObject): JSONObject {
        val id = dispatch.grant.macId
        val info = desktopJson(context, requireRecord(context, id), dispatch)
        fun input(events: List<Map<String, Any?>>) = sendDesktopInput(context, id, events, dispatch)
        val width = (info["width"] as? Int ?: 0).coerceAtLeast(1)
        val height = (info["height"] as? Int ?: 0).coerceAtLeast(1)
        fun textResult(text: String): JSONObject = JSONObject().put(
            "content",
            JSONArray().put(JSONObject().put("type", "text").put("text", text)),
        )
        fun commandTextResult(receipt: MacCommandReceipt): JSONObject =
            textResult(receipt.output).put("isError", receipt.isError)
        fun imageResult(): JSONObject {
            // Match the screenshot to the screen points the model clicks in.
            val frame = desktopFrame(context, id, width, dispatch)
            val bytes = frame["bytes"] as? ByteArray ?: ByteArray(0)
            if (bytes.isEmpty()) return textResult("Mac 没有返回画面。")
            val encoded = Base64.encodeToString(bytes, Base64.NO_WRAP)
            return JSONObject().put(
                "content",
                JSONArray()
                    .put(JSONObject().put("type", "image").put("data", encoded).put("mimeType", "image/jpeg"))
                    .put(JSONObject().put("type", "text")
                        .put("text", "Mac screen ${frame["width"]}x${frame["height"]}")),
            )
        }
        fun pixel(name: String): Double = arguments.optDouble(name, Double.NaN)
        fun point(): Pair<Double, Double>? {
            val x = pixel("x"); val y = pixel("y")
            if (x.isNaN() || y.isNaN()) return null
            return (x / width).coerceIn(0.0, 1.0) to (y / height).coerceIn(0.0, 1.0)
        }
        fun mouse(action: String, button: String = "left", count: Int = 1): JSONObject? {
            val p = point() ?: return null
            val events = ArrayList<Map<String, Any?>>()
            repeat(count) { events.add(mapOf("type" to "mouse", "action" to action, "button" to button, "x" to p.first, "y" to p.second)) }
            input(events)
            return textResult("$name applied")
        }
        fun keys(): List<Map<String, Any?>> {
            val raw = arguments.optJSONArray("keys")
            val modifierNames = setOf("cmd", "command", "ctrl", "control", "alt", "option", "shift")
            val modifiers = ArrayList<String>()
            val key = StringBuilder()
            val explicitModifiers = arguments.optJSONArray("modifiers")
            if (explicitModifiers != null) for (i in 0 until explicitModifiers.length()) {
                val value = explicitModifiers.optString(i).lowercase()
                modifiers.add(if (value == "command") "cmd" else if (value == "option") "alt" else if (value == "control") "ctrl" else value)
            }
            if (raw != null) for (i in 0 until raw.length()) {
                val value = raw.optString(i).lowercase()
                if (value in modifierNames) modifiers.add(if (value == "command") "cmd" else if (value == "option") "alt" else if (value == "control") "ctrl" else value)
                else key.append(value)
            }
            val single = arguments.optString("key").ifBlank { key.toString() }
            if (single.isBlank()) return emptyList()
            return listOf(mapOf("type" to "key", "key" to single, "modifiers" to modifiers))
        }
        return when (name) {
            "get_window_state", "get_desktop_state", "get_browser_state" -> imageResult()
            "get_screen_size" -> textResult(JSONObject().put("width", width).put("height", height).toString())
            "get_accessibility_tree" -> textResult("Mac 画面已经通过 get_window_state 提供；辅助树在此构建中不可用。")
            "click", "double_click", "right_click" -> mouse(
                "click",
                if (name == "right_click") "right" else "left",
                if (name == "double_click") 2 else (arguments.optInt("count", 1).coerceIn(1, 3)),
            ) ?: textResult("$name 需要 x/y 像素坐标；element_token 这个构建不支持。")
            "move_cursor" -> {
                val p = point()
                if (p == null) textResult("move_cursor 需要 x/y 像素坐标。")
                else { input(listOf(mapOf("type" to "mouse", "action" to "move", "x" to p.first, "y" to p.second))); textResult("cursor moved") }
            }
            "type_text" -> {
                val text = arguments.optString("text")
                if (text.isBlank()) textResult("type_text 需要 text。")
                else { input(listOf(mapOf("type" to "paste", "text" to text))); textResult("text pasted") }
            }
            "press_key", "hotkey" -> {
                val events = keys()
                if (events.isEmpty()) textResult("$name 需要 key 或 keys。")
                else { input(events); textResult("key applied") }
            }
            "scroll" -> {
                val amount = arguments.optInt("amount", 3).coerceIn(1, 50)
                val direction = arguments.optString("direction", "down")
                val dy = if (direction == "up") -amount * 40.0 else amount * 40.0
                val dx = if (direction == "left") -amount * 40.0 else if (direction == "right") amount * 40.0 else 0.0
                input(listOf(mapOf("type" to "scroll", "dx" to dx, "dy" to dy)))
                textResult("scrolled")
            }
            "list_apps" -> commandTextResult(runCommand(context, dispatch,
                """osascript -e 'tell application "System Events" to get name of every process whose background only is false'""", 15))
            "list_windows" -> commandTextResult(runCommand(context, dispatch,
                """osascript -e 'tell application "System Events" to get name of every window of every process whose background only is false'""", 15))
            else -> JSONObject().put("isError", true).put("content", JSONArray().put(JSONObject().put("type", "text").put("text", "$name 这个构建还没有接。")))
        }
    }

    /** Asks macOS to show its normal Screen Recording / Accessibility prompts. */
    fun requestDesktopPermissions(context: Context, id: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        val reply = authorizedJson(context, record, "POST", "/api/companion/desktop/request-permissions", JSONObject())
        return mapOf(
            "screenRecording" to reply.optBoolean("screenRecording"),
            "accessibility" to reply.optBoolean("accessibility"),
            "restartRequired" to reply.optBoolean("restartRequired", true),
            "hint" to reply.optString("hint"),
        )
    }

    private fun desktopJson(context: Context, record: JSONObject, dispatch: AssistantMacDispatch? = null): Map<String, Any?> {
        val info = authorizedJson(context, record, "GET", "/api/companion/desktop/info", dispatch = dispatch)
        val accessibility = info.optBoolean("accessibility")
        val capabilities = info.optJSONObject("capabilities")
        val controlAvailable = when {
            info.has("controlAvailable") -> info.optBoolean("controlAvailable")
            capabilities != null && capabilities.has("control") -> capabilities.optBoolean("control")
            else -> accessibility
        }
        return mapOf(
            "available" to info.optBoolean("ok", true),
            "running" to info.optBoolean("running"),
            "screenRecording" to info.optBoolean("screenRecording"),
            "accessibility" to accessibility,
            "controlAvailable" to controlAvailable,
            "width" to info.optInt("width"),
            "height" to info.optInt("height"),
            "pixelWidth" to info.optInt("pixelWidth"),
            "pixelHeight" to info.optInt("pixelHeight"),
            "server" to info.optString("server"),
        )
    }

    /**
     * A deliberately reversible operation that does not run a model turn and
     * does not touch any existing conversation: make a new, empty conversation
     * in one bot's workspace, read it back from the Mac, and let the phone delete
     * it again. The Mac's own SSE `bot` frame refreshes its home list.
     */
    fun createCheckThread(context: Context, id: String, botId: String, rawTitle: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        val bot = botId.takeIf { idPattern.matches(it) }
            ?: throw RemoteComputerFailure("failed", "没有可用的 Mac 机器人。")
        val title = rawTitle.trim().take(60).ifEmpty {
            "Moze 手机验收 · " + java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.getDefault())
                .format(java.util.Date())
        }
        val created = authorizedJson(
            context,
            record,
            "POST",
            "/api/bots/$bot/tasks",
            JSONObject().put("title", title).put("select", false),
        )
        val task = created.optJSONObject("task")
            ?: throw RemoteComputerFailure("failed", "Mac 没有返回新会话信息。")
        val threadId = task.optString("threadId")
        if (!idPattern.matches(threadId)) throw RemoteComputerFailure("failed", "Mac 返回的会话编号无效。")
        val verified = readBackThread(context, record, bot, threadId)
        return mapOf(
            "ok" to verified,
            "botId" to bot,
            "botName" to (created.optJSONObject("bot")?.optString("name") ?: ""),
            "threadId" to threadId,
            "title" to (task.optString("title").ifBlank { title }),
            "createdAt" to task.optLong("createdAt"),
            "verified" to verified,
            "macReadBackAt" to System.currentTimeMillis(),
        )
    }

    /** Deletes exactly the conversation created above and confirms it is gone. */
    fun undoCheckThread(context: Context, id: String, botId: String, threadId: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        val bot = botId.takeIf { idPattern.matches(it) }
            ?: throw RemoteComputerFailure("failed", "会话所属的机器人无效。")
        val thread = threadId.takeIf { idPattern.matches(it) }
            ?: throw RemoteComputerFailure("failed", "待撤销的会话编号无效。")
        authorizedJson(context, record, "DELETE", "/api/bots/$bot/tasks/$thread")
        val gone = !readBackThread(context, record, bot, thread)
        return mapOf(
            "ok" to gone,
            "deleted" to true,
            "verifiedGone" to gone,
            "botId" to bot,
            "threadId" to thread,
            "macReadBackAt" to System.currentTimeMillis(),
        )
    }

    /** Reads recent messages from a Mac conversation through the Companion proxy, keeping IUI & attachments intact. */
    fun threadFusion(context: Context, id: String, botId: String, threadId: String, change: JSONObject?): Map<String, Any?> {
        val record = requireRecord(context, id)
        if (!idPattern.matches(botId) || !idPattern.matches(threadId)) throw RemoteComputerFailure("failed", "无效的 Mac 会话")
        if (change != null) {
            authorizedJson(context, record, "PATCH", "/api/bots/$botId/tasks/$threadId", JSONObject().put("fusion", change))
            return mapOf("ok" to true)
        }
        val bots = authorizedJson(context, record, "GET", "/api/bots").optJSONArray("bots") ?: JSONArray()
        val bot = (0 until bots.length()).mapNotNull { bots.optJSONObject(it) }.firstOrNull { it.optString("id") == botId }
        val tasks = bot?.optJSONArray("tasks") ?: JSONArray()
        val task = (0 until tasks.length()).mapNotNull { tasks.optJSONObject(it) }.firstOrNull { it.optString("threadId") == threadId }
            ?: throw RemoteComputerFailure("failed", "Mac 会话已不可用")
        val instance = task.optJSONObject("modelSelection")?.optString("instanceId")
        val catalog = authorizedJson(context, record, "GET", "/api/instances").optJSONArray("instances") ?: JSONArray()
        val supported = (0 until catalog.length()).any {
            val entry = catalog.optJSONObject(it)
            entry?.optString("instanceId") == instance && entry?.optString("driverKind") == "opencodeGo"
        }
        return mapOf("supported" to supported, "busy" to task.optBoolean("busy"),
            "fusion" to task.optJSONObject("fusion")?.let(::jsonObjectToMap))
    }

    fun threadMessages(context: Context, id: String, threadId: String, limit: Int = 60): Map<String, Any?> {
        val record = requireRecord(context, id)
        val thread = threadId.takeIf { idPattern.matches(it) }
            ?: throw RemoteComputerFailure("failed", "Mac 会话编号无效。")
        val safeLimit = limit.coerceIn(1, 120)
        val page = authorizedJson(context, record, "GET", "/api/threads/$thread/messages?limit=$safeLimit")
        val raw = page.optJSONArray("messages") ?: JSONArray()
        val messages = mutableListOf<Map<String, Any?>>()
        for (i in 0 until raw.length()) {
            val row = raw.optJSONObject(i) ?: continue
            messages.add(jsonObjectToMap(row))
        }
        return mapOf(
            "threadId" to thread,
            "hasMore" to page.optBoolean("hasMore"),
            "activeLeafId" to page.optString("activeLeafId").takeIf { it.isNotBlank() },
            "messages" to messages,
        )
    }

    private fun jsonObjectToMap(obj: JSONObject): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            out[k] = jsonAny(obj.get(k))
        }
        return out
    }

    private fun jsonAny(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> jsonObjectToMap(value)
        is JSONArray -> (0 until value.length()).map { jsonAny(value.get(it)) }
        else -> value
    }

    /** Sends a prompt from the phone directly into a paired Mac conversation. */
    fun sendThreadMessage(context: Context, id: String, botId: String, threadId: String, rawText: String): Map<String, Any?> {
        val record = requireRecord(context, id)
        val bot = botId.takeIf { idPattern.matches(it) }
            ?: throw RemoteComputerFailure("failed", "Mac 机器人编号无效。")
        val thread = threadId.takeIf { idPattern.matches(it) }
            ?: throw RemoteComputerFailure("failed", "Mac 会话编号无效。")
        val text = rawText.trim()
        if (text.isEmpty()) throw RemoteComputerFailure("failed", "请输入要发送到 Mac 的内容。")
        val body = JSONObject()
            .put("threadId", thread)
            .put("text", text)
            .put("sendId", UUID.randomUUID().toString().replace("-", ""))
        val sent = authorizedJson(context, record, "POST", "/api/bots/$bot/messages", body, readTimeoutMs = 20_000)
        return mapOf(
            "ok" to true,
            "messageId" to (sent.optJSONObject("message")?.optString("id") ?: ""),
            "queued" to sent.optBoolean("queued"),
        )
    }

    private fun readBackThread(context: Context, record: JSONObject, botId: String, threadId: String): Boolean {
        val bots = authorizedJson(context, record, "GET", "/api/bots").optJSONArray("bots") ?: return false
        for (i in 0 until bots.length()) {
            val bot = bots.optJSONObject(i) ?: continue
            if (bot.optString("id") != botId) continue
            val tasks = bot.optJSONArray("tasks") ?: return false
            for (t in 0 until tasks.length()) {
                if (tasks.optJSONObject(t)?.optString("threadId") == threadId) return true
            }
        }
        return false
    }

    /** Local disconnect removes the credential on this phone. Host-side revoke remains in Mac Devices. */
    @Synchronized
    fun disconnect(context: Context, id: String): Map<String, Any?> {
        require(id.matches(Regex("^[A-Za-z0-9-]{1,80}$")))
        PhoneCollaboration.revoke(context, id)
        if (assistantGrant(context)?.macId == id) setAssistantMac(context, null)
        if (activeComputerId(context) == id) {
            setActiveWorkspace(context, null)
        }
        val stored = records(context)
        val index = (0 until stored.length()).firstOrNull { stored.optJSONObject(it)?.optString("id") == id }
            ?: return mapOf("removed" to true, "state" to "disconnected")
        SecureCredentialStore(context).remove(TOKEN_PREFIX + id)
        stored.remove(index)
        saveRecords(context, stored)
        return mapOf("removed" to true, "state" to "disconnected", "hostRevokeRequired" to true)
    }

    private fun requireRecord(context: Context, id: String): JSONObject {
        require(id.matches(Regex("^[A-Za-z0-9-]{1,80}$"))) { "无效的电脑编号。" }
        val stored = records(context)
        for (i in 0 until stored.length()) {
            val row = stored.optJSONObject(i) ?: continue
            if (row.optString("id") == id) return row
        }
        throw RemoteComputerFailure("expired", "这台电脑已不在本机配对列表中，请重新扫码配对。")
    }

    private fun authorizedJson(
        context: Context,
        record: JSONObject,
        method: String,
        path: String,
        body: JSONObject? = null,
        readTimeoutMs: Int = 10_000,
        dispatch: AssistantMacDispatch? = null,
        updateAddress: Boolean = true,
    ): JSONObject {
        val id = record.optString("id")
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + id)
            ?: throw RemoteComputerFailure("expired", "本机保存的配对凭据不可读，请重新扫码配对。")
        val reply = rawRequestWithFailover(context, record, method, path, body = body, token = token,
            readTimeoutMs = readTimeoutMs, dispatch = dispatch, updateAddress = updateAddress)
        if (reply.code == 401 && dispatch != null) revokeIfCurrent(context, dispatch.grant)
        val json = parse(reply.body)
        if (reply.code in 200..299) {
            if (path.startsWith("/api/companion/endpoints")) rememberEndpoints(context, record, json)
            return json
        }
        val serverMessage = json.optString("error").ifBlank { json.optString("message") }.ifBlank { null }
        throw when (reply.code) {
            401 -> RemoteComputerFailure("revoked", serverMessage ?: "配对已在 Mac 上撤销，请在 Mac 设备页移除后重新扫码。")
            403 -> when (json.optString("code")) {
                "accessibility_denied" -> RemoteComputerFailure("accessibility",
                    serverMessage ?: "Mac 还没有授予辅助功能权限；请在 Mac 的「系统设置 → 隐私与安全性 → 辅助功能」打开 Moze。")
                "control_revoked", "control_disabled", "control_unavailable" -> RemoteComputerFailure("control_revoked",
                    serverMessage ?: "控制权限已在 Mac 上撤销；请在 Mac 的「远程访问」设置中重新允许本机控制。")
                "client_upgrade_required" -> RemoteComputerFailure("unsupported",
                    serverMessage ?: "请在手机上更新 Moze 后再使用这台 Mac 的桌面权限。")
                "view_revoked", "file_revoked", "exec_revoked" -> RemoteComputerFailure("permission",
                    serverMessage ?: "Mac 的远程访问设置尚未允许这项操作。")
                else -> RemoteComputerFailure("permission", serverMessage ?: "Mac 拒绝了此操作；请在 Mac 的远程访问设置中允许。")
            }
            404 -> RemoteComputerFailure("unsupported", serverMessage ?: "Mac 上的 Companion 版本不支持此操作（HTTP 404）。")
            426 -> RemoteComputerFailure("unsupported", "Mac 要求先更新 Moze 客户端才能继续。")
            in 500..599 -> RemoteComputerFailure("failed", serverMessage ?: "Mac 工作区暂不可用（HTTP ${reply.code}）。")
            else -> RemoteComputerFailure("failed", serverMessage ?: "Mac 拒绝了请求（HTTP ${reply.code}）。")
        }
    }

    private data class Reply(val code: Int, val body: String)
    private data class ReplyBytes(val code: Int, val bytes: ByteArray, val headers: Map<String, String>, val text: String)

    private fun rawBytesRequest(
        context: Context,
        record: JSONObject,
        method: String,
        path: String,
        dispatch: AssistantMacDispatch?,
    ): ReplyBytes {
        val token = SecureCredentialStore(context).get(TOKEN_PREFIX + record.optString("id"))
            ?: throw RemoteComputerFailure("expired", "本机保存的配对凭据不可读，请重新扫码配对。")
        val fp = recordFingerprint(record)
        var lastFailure: RemoteComputerFailure? = null
        var certFailure: RemoteComputerFailure? = null
        for (candidate in candidateBases(context, record)) {
            val allowPinnedRemote = isPinnedRemoteHost(record, candidate)
            val connection = try {
                openConnection(
                    base = candidate,
                    path = path,
                    fingerprint = fp,
                    method = method,
                    readTimeoutMs = 15_000,
                    accept = "image/jpeg",
                    token = token,
                    allowPinnedRemoteHost = allowPinnedRemote,
                )
            } catch (_: Throwable) {
                lastFailure = RemoteComputerFailure("failed", "电脑地址无效。")
                continue
            }
            try {
                if (dispatch != null) checkDispatch(context, record, dispatch)
                val code = connection.responseCode
                val headers = mutableMapOf<String, String>()
                for ((name, values) in connection.headerFields) {
                    if (name.isNullOrBlank() || values.isNullOrEmpty()) continue
                    headers[name.lowercase()] = values.first()
                }
                val stream = if (code in 200..299) connection.inputStream else connection.errorStream
                val bytes = stream?.readBytes() ?: ByteArray(0)
                val text = if (code in 200..299) "" else String(bytes, Charsets.UTF_8)
                if (code in 200..299) rememberAddress(context, record, candidate)
                return ReplyBytes(code, bytes, headers, text)
            } catch (ssl: SSLException) {
                if (isFingerprintMismatch(ssl)) {
                    certFailure = RemoteComputerFailure("certificate_changed", "Mac 安全证书已变更，请先在 Mac 核实身份后重新扫码配对。")
                    continue
                }
                lastFailure = RemoteComputerFailure("offline", "Mac 安全连接建立失败；请确认同一 Wi-Fi 且 Mac 在线。")
            } catch (_: SocketTimeoutException) {
                lastFailure = RemoteComputerFailure("offline", "读取 Mac 画面超时；请确认电脑在线且同一 Wi-Fi。")
            } catch (_: IOException) {
                lastFailure = RemoteComputerFailure("offline", "无法连接 Mac 伴侣服务；请确认电脑在线且 Companion 已开启。")
            } finally {
                connection.disconnect()
            }
        }
        throw certFailure ?: lastFailure ?: RemoteComputerFailure("offline", "连不上这台 Mac。")
    }

    private fun failureFor(code: Int, json: JSONObject): RemoteComputerFailure {
        val serverMessage = json.optString("error").ifBlank { json.optString("message") }.ifBlank { null }
        return when (code) {
            401 -> RemoteComputerFailure("revoked", serverMessage ?: "配对已在 Mac 上撤销，请重新扫码配对。")
            403 -> when (json.optString("code")) {
                "client_upgrade_required" -> RemoteComputerFailure("unsupported",
                    serverMessage ?: "请在手机上更新 Moze 后再使用这台 Mac 的桌面权限。")
                else -> RemoteComputerFailure("permission", serverMessage ?: "Mac 拒绝了这项操作。")
            }
            404 -> RemoteComputerFailure("unsupported", serverMessage ?: "Mac 上的 Companion 版本不支持这个操作。")
            426 -> RemoteComputerFailure("unsupported", "Mac 要求先更新 Moze 客户端。")
            in 500..599 -> RemoteComputerFailure("failed", serverMessage ?: "Mac 工作区暂不可用（HTTP ${code}）。")
            else -> RemoteComputerFailure("failed", serverMessage ?: "Mac 拒绝了请求（HTTP ${code}）。")
        }
    }

    private fun isIdempotentMethod(method: String): Boolean =
        method.uppercase() in setOf("GET", "HEAD", "OPTIONS")

    private fun rawRequest(
        base: String,
        method: String,
        path: String,
        body: JSONObject? = null,
        token: String? = null,
        readTimeoutMs: Int = 10_000,
        fingerprint: String? = null,
        allowPinnedRemoteHost: Boolean = false,
        beforeSend: (() -> Unit)? = null,
    ): Reply {
        val connection = try {
            openConnection(
                base = base,
                path = path,
                fingerprint = fingerprint,
                method = method,
                readTimeoutMs = readTimeoutMs,
                accept = "application/json",
                token = token,
                hasBody = body != null,
                allowPinnedRemoteHost = allowPinnedRemoteHost,
            )
        } catch (_: Throwable) {
            throw RemoteComputerFailure("failed", "电脑地址无效。")
        }
        var requestSent = false
        val idempotent = isIdempotentMethod(method)
        return try {
            beforeSend?.invoke()
            connection.connect()
            // A slow TLS handshake may outlive the grant or job lease.
            if (body != null) beforeSend?.invoke()
            requestSent = true
            if (body != null) connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            Reply(code, stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty())
        } catch (ssl: SSLException) {
            Log.w("RemoteComputerLink", "candidate $base failed for $path: SSLException ${ssl.message}")
            if (isFingerprintMismatch(ssl)) {
                throw RemoteComputerFailure("certificate_changed", "Mac 安全证书已变更，请先在 Mac 核实身份后重新扫码配对。")
            }
            if (requestSent && !idempotent) {
                throw RemoteComputerFailure("offline", "请求已发送到 Mac，但网络中断或超时，未自动重试以避免重复执行。", mayHaveReachedServer = true)
            }
            throw RemoteComputerFailure("offline", "Mac 安全连接建立失败；请确认同一 Wi-Fi 且 Mac 在线。", mayHaveReachedServer = requestSent)
        } catch (t: SocketTimeoutException) {
            Log.w("RemoteComputerLink", "candidate $base failed for $path: SocketTimeoutException ${t.message}")
            if (requestSent && !idempotent) {
                throw RemoteComputerFailure("offline", "请求已发送到 Mac，但网络中断或超时，未自动重试以避免重复执行。", mayHaveReachedServer = true)
            }
            throw RemoteComputerFailure("offline", "Mac 伴侣服务响应超时；请确认电脑在线、Companion 正在运行且与本机在同一 Wi-Fi。", mayHaveReachedServer = requestSent)
        } catch (t: IOException) {
            Log.w("RemoteComputerLink", "candidate $base failed for $path: ${t.javaClass.simpleName} ${t.message}")
            if (requestSent && !idempotent) {
                throw RemoteComputerFailure("offline", "请求已发送到 Mac，但网络中断或超时，未自动重试以避免重复执行。", mayHaveReachedServer = true)
            }
            throw RemoteComputerFailure("offline", "无法连接 Mac 伴侣服务；请确认电脑在线、Companion 已开启，且手机与电脑在同一 Wi-Fi。", mayHaveReachedServer = requestSent)
        } finally {
            connection.disconnect()
        }
    }

    private fun rawBytesWithFailover(
        context: Context,
        record: JSONObject,
        method: String,
        path: String,
        rawBody: ByteArray? = null,
        contentType: String? = null,
        accept: String = "application/json",
        token: String,
        readTimeoutMs: Int = 15_000,
    ): ReplyBytes {
        val fp = recordFingerprint(record)
        val idempotent = isIdempotentMethod(method)
        var lastFailure: RemoteComputerFailure? = null
        var certFailure: RemoteComputerFailure? = null
        for (candidate in candidateBases(context, record)) {
            val allowPinnedRemote = isPinnedRemoteHost(record, candidate)
            val connection = try {
                openConnection(
                    base = candidate,
                    path = path,
                    fingerprint = fp,
                    method = method,
                    readTimeoutMs = readTimeoutMs,
                    accept = accept,
                    token = token,
                    hasBody = rawBody != null,
                    contentType = contentType ?: "application/json",
                    allowPinnedRemoteHost = allowPinnedRemote,
                )
            } catch (_: Throwable) {
                lastFailure = RemoteComputerFailure("failed", "电脑地址无效。")
                continue
            }
            var requestSent = false
            try {
                if (rawBody != null) {
                    connection.setFixedLengthStreamingMode(rawBody.size)
                }
                connection.connect()
                requestSent = true
                if (rawBody != null) {
                    connection.outputStream.use { it.write(rawBody) }
                }
                val code = connection.responseCode
                val headers = mutableMapOf<String, String>()
                for ((name, values) in connection.headerFields) {
                    if (name.isNullOrBlank() || values.isNullOrEmpty()) continue
                    headers[name.lowercase()] = values.first()
                }
                val stream = if (code in 200..299) connection.inputStream else connection.errorStream
                val bytes = stream?.readBytes() ?: ByteArray(0)
                val text = if (code in 200..299 || accept != "application/json") {
                    runCatching { String(bytes, Charsets.UTF_8) }.getOrDefault("")
                } else {
                    String(bytes, Charsets.UTF_8)
                }
                if (code in 200..299) rememberAddress(context, record, candidate)
                return ReplyBytes(code, bytes, headers, text)
            } catch (ssl: SSLException) {
                if (isFingerprintMismatch(ssl)) {
                    certFailure = RemoteComputerFailure("certificate_changed", "Mac 安全证书已变更，请先在 Mac 核实身份后重新扫码配对。")
                    continue
                }
                if (requestSent && !idempotent) {
                    throw RemoteComputerFailure("offline", "请求已发送到 Mac，但网络中断或超时，未自动重试以避免重复执行。", mayHaveReachedServer = true)
                }
                lastFailure = RemoteComputerFailure("offline", "Mac 安全连接建立失败；请确认网络通畅且 Mac 在线。")
            } catch (_: SocketTimeoutException) {
                if (requestSent && !idempotent) {
                    throw RemoteComputerFailure("offline", "请求已发送到 Mac，但网络中断或超时，未自动重试以避免重复执行。", mayHaveReachedServer = true)
                }
                lastFailure = RemoteComputerFailure("offline", "连接 Mac 超时；请确认电脑在线且网络通畅。")
            } catch (_: IOException) {
                if (requestSent && !idempotent) {
                    throw RemoteComputerFailure("offline", "请求已发送到 Mac，但网络中断或超时，未自动重试以避免重复执行。", mayHaveReachedServer = true)
                }
                lastFailure = RemoteComputerFailure("offline", "无法连接 Mac 伴侣服务；请确认电脑在线且 Companion 已开启。")
            } finally {
                connection.disconnect()
            }
        }
        throw certFailure ?: lastFailure ?: RemoteComputerFailure("offline", "连不上这台 Mac。")
    }

    private fun openConnection(
        base: String,
        path: String,
        fingerprint: String?,
        method: String,
        readTimeoutMs: Int,
        accept: String,
        token: String?,
        hasBody: Boolean = false,
        contentType: String = "application/json",
        allowStreamingZeroTimeout: Boolean = false,
        allowPinnedRemoteHost: Boolean = false,
    ): HttpURLConnection {
        val url = URL(base + path)
        val conn = (if (isPrivateLanUrl(base)) url.openConnection(Proxy.NO_PROXY) else url.openConnection()) as HttpURLConnection
        val host = url.host
        if (fingerprint != null) {
            // Every candidate must present the same leaf certificate. Never silently
            // downgrade a pinned record to HTTP or to ordinary CA-only validation.
            require(conn is HttpsURLConnection && fpPattern.matches(fingerprint))
            val expectedBytes = hexToBytes(fingerprint)
            val trustManager = object : X509TrustManager {
                override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
                override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                    val leaf = chain?.firstOrNull() ?: throw CertificateException("Mac 未提供安全证书")
                    leaf.checkValidity()
                    val digest = MessageDigest.getInstance("SHA-256").digest(leaf.encoded)
                    if (!MessageDigest.isEqual(digest, expectedBytes)) {
                        throw CertificateException("Mac 证书指纹不匹配")
                    }
                }
                override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
            }
            val sslContext = SSLContext.getInstance("TLS")
            sslContext.init(null, arrayOf<TrustManager>(trustManager), SecureRandom())
            conn.sslSocketFactory = sslContext.socketFactory
            conn.hostnameVerifier = HostnameVerifier { hostname, _ ->
                hostname.equals(host, ignoreCase = true)
            }
        }
        return conn.apply {
            requestMethod = method
            connectTimeout = if (allowPinnedRemoteHost) 3_000 else 2_000
            readTimeout = if (allowStreamingZeroTimeout && readTimeoutMs == 0) 0 else readTimeoutMs.coerceAtLeast(3_000)
            instanceFollowRedirects = false
            setRequestProperty("accept", accept)
            setRequestProperty(CLIENT_CAPABILITIES_HEADER, CLIENT_CAPABILITIES_VERSION.toString())
            if (token != null) setRequestProperty("authorization", "Bearer $token")
            if (hasBody) {
                doOutput = true
                setRequestProperty("content-type", contentType)
            }
        }
    }

    private fun isFingerprintMismatch(error: Throwable): Boolean {
        var cur: Throwable? = error
        while (cur != null) {
            if (cur.message?.contains("指纹不匹配") == true) return true
            cur = cur.cause
        }
        return false
    }

    private fun hexToBytes(hex: String): ByteArray {
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            out[i] = hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        return out
    }

    private fun recordFingerprint(record: JSONObject): String? =
        record.optString("fp").trim().lowercase().takeIf { fpPattern.matches(it) }

    /** Tries the saved address, every endpoint the Mac advertised, and the usual
     * companion ports on those hosts, so a DHCP move or a restarted sidecar does
     * not force the person to scan a new QR. The first working one is remembered. */
    private fun isPinnedRemoteHost(record: JSONObject, candidateBase: String): Boolean {
        val candidateHost = runCatching { URI(candidateBase).host?.lowercase() }.getOrNull()?.takeIf { it.isNotBlank() }
            ?: return false
        val savedRemote = record.optString("remoteEndpoint").trim()
        if (savedRemote.isNotBlank()) {
            val remoteHost = runCatching { URI(savedRemote).host?.lowercase() }.getOrNull()
            if (remoteHost == candidateHost) return true
        }
        val endpoints = record.optJSONArray("endpoints") ?: return false
        for (i in 0 until endpoints.length()) {
            val row = endpoints.optJSONObject(i) ?: continue
            if (row.optString("kind") != "tunnel") continue
            val tunnelHost = runCatching { URI(row.optString("url")).host?.lowercase() }.getOrNull()
            if (tunnelHost == candidateHost) return true
        }
        return false
    }

    private fun currentNetMode(context: Context): NetMode {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return NetMode.LAN_CAPABLE
        val active = cm.activeNetwork ?: return NetMode.OFFLINE
        val caps = cm.getNetworkCapabilities(active) ?: return NetMode.OFFLINE
        val hasLanTransport = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        if (hasLanTransport) return NetMode.LAN_CAPABLE
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        ) {
            return NetMode.CELLULAR_ONLY
        }
        return NetMode.OFFLINE
    }

    private fun isPrivateLanUrl(url: String): Boolean {
        val host = runCatching { URI(url).host?.lowercase() }.getOrNull()?.trim().orEmpty()
        if (host.isEmpty()) return true
        if (host == "localhost" || host == "127.0.0.1" || host == "::1" || host.endsWith(".local")) {
            return true
        }
        val parts = host.split('.')
        if (parts.size == 4) {
            val a = parts[0].toIntOrNull()
            val b = parts[1].toIntOrNull()
            if (a != null && b != null) {
                if (a == 10 || a == 127) return true
                if (a == 192 && b == 168) return true
                if (a == 172 && b in 16..31) return true
                if (a == 100 && b in 64..127) return false
            }
        }
        return false
    }

    private fun rawRequestWithFailover(
        context: Context,
        record: JSONObject,
        method: String,
        path: String,
        body: JSONObject? = null,
        token: String,
        readTimeoutMs: Int = 10_000,
        dispatch: AssistantMacDispatch? = null,
        updateAddress: Boolean = true,
    ): Reply {
        val computerId = record.optString("id")
        val netMode = currentNetMode(context)
        if (netMode == NetMode.OFFLINE) {
            throw RemoteComputerFailure("offline", "当前无网络连接。")
        }
        val bypassBreaker = path == "/api/companion/endpoints" || path.startsWith("/api/companion/desktop")
        if (computerId.isNotEmpty() && !bypassBreaker) {
            val blockedUntil = offlineUntilMs[computerId] ?: 0L
            if (System.currentTimeMillis() < blockedUntil) {
                throw RemoteComputerFailure("offline", "Mac 暂时不可达，请检查网络或中继设置。")
            }
        }
        if (bypassBreaker && computerId.isNotEmpty()) {
            offlineUntilMs.remove(computerId)
        }
        val bases = candidateBases(context, record, netMode)
        if (bases.isEmpty()) {
            throw RemoteComputerFailure(
                "offline",
                if (netMode == NetMode.CELLULAR_ONLY) "当前使用移动流量且未配置公网中继，无法连接局域网 Mac。" else "没有可用的 Mac 连接地址。",
            )
        }
        val fp = recordFingerprint(record)
        var lastFailure: RemoteComputerFailure? = null
        var certFailure: RemoteComputerFailure? = null
        for (candidate in bases) {
            val allowPinnedRemote = isPinnedRemoteHost(record, candidate)
            try {
                val reply = rawRequest(
                    candidate,
                    method,
                    path,
                    body,
                    token,
                    readTimeoutMs,
                    fingerprint = fp,
                    allowPinnedRemoteHost = allowPinnedRemote,
                    beforeSend = dispatch?.let { { checkDispatch(context, record, it) } },
                )
                if (computerId.isNotEmpty()) offlineUntilMs.remove(computerId)
                if (updateAddress && reply.code in 200..299) rememberAddress(context, record, candidate)
                return reply
            } catch (failure: RemoteComputerFailure) {
                if (failure.state == "certificate_changed") {
                    certFailure = failure
                    continue
                }
                if (failure.state != "offline" || (failure.mayHaveReachedServer && !isIdempotentMethod(method))) {
                    if (computerId.isNotEmpty() && failure.state != "offline") offlineUntilMs.remove(computerId)
                    throw failure
                }
                lastFailure = failure
            }
        }
        if (certFailure != null) {
            if (computerId.isNotEmpty()) {
                assistantGrant(context)?.takeIf { it.macId == computerId }?.let { revokeIfCurrent(context, it) }
                PhoneCollaboration.pause(context, computerId)
            }
            throw certFailure
        }
        if (computerId.isNotEmpty()) {
            offlineUntilMs[computerId] = System.currentTimeMillis() + OFFLINE_COOLDOWN_MS
        }
        throw lastFailure ?: RemoteComputerFailure("offline", "连不上这台 Mac。")
    }

    private fun candidateBases(
        context: Context,
        record: JSONObject,
        netMode: NetMode = currentNetMode(context),
    ): List<String> {
        if (netMode == NetMode.OFFLINE) return emptyList()
        val lanOut = linkedSetOf<String>()
        val remoteOut = linkedSetOf<String>()
        val saved = record.optString("address").trim()
        val fp = recordFingerprint(record)
        val preferHttps = fp != null || saved.startsWith("https://")
        val scheme = if (preferHttps) "https" else "http"
        if (saved.isNotEmpty()) {
            if (isPrivateLanUrl(saved)) lanOut.add(saved) else remoteOut.add(saved)
        }
        val endpoints = record.optJSONArray("endpoints")
        if (endpoints != null) {
            for (i in 0 until endpoints.length()) {
                val url = endpoints.optJSONObject(i)?.optString("url").orEmpty()
                if (url.isBlank()) continue
                runCatching { validateAddress(url, scheme) }.getOrNull()?.let { valid ->
                    if (isPrivateLanUrl(valid)) lanOut.add(valid) else remoteOut.add(valid)
                }
            }
        }
        if (netMode == NetMode.CELLULAR_ONLY) {
            return remoteOut.filter { fp == null || it.startsWith("https://") }
        }
        val lanHosts = linkedSetOf<String>()
        runCatching { URI(saved).host }.getOrNull()
            ?.takeIf { it.isNotBlank() && isPrivateLanUrl(saved) }
            ?.let { lanHosts.add(it) }
        record.optJSONArray("hosts")?.let { rows ->
            for (i in 0 until rows.length()) {
                val host = rows.optString(i).trim()
                if (host.isNotEmpty() && isPrivateLanUrl("$scheme://$host")) lanHosts.add(host)
            }
        }
        // A restarted companion may pick a neighbouring loopback port. Only probe
        // private LAN hosts, never a public tunnel/VPS endpoint.
        for (host in lanHosts) {
            for (port in 19_010..19_012) {
                runCatching { lanOut.add(validateAddress("$scheme://$host:$port", scheme)) }
            }
        }
        // Fallback to live NsdManager LAN discovery when the saved IP changed.
        // An unpinned pairing cannot authenticate unrelated Bonjour results.
        val discoveredUrls = if (fp != null) MacLanDiscovery.candidateUrls(preferHttps = true) else emptyList()
        for (discovered in discoveredUrls) {
            runCatching {
                val valid = validateAddress(discovered, scheme)
                // Discovery is a hint, never an authority. TLS still verifies the leaf.
                val advertised = MacLanDiscovery.findFingerprint(URI(valid).host)
                if (AssistantMacGrant.matchesHost(fp, advertised)) lanOut.add(valid)
            }
        }
        return (lanOut + remoteOut).filter { fp == null || it.startsWith("https://") }
    }

    @Synchronized
    private fun rememberAddress(context: Context, record: JSONObject, base: String) {
        if (record.optString("address") == base) return
        record.put("address", base)
        val stored = records(context)
        for (i in 0 until stored.length()) {
            if (stored.optJSONObject(i)?.optString("id") == record.optString("id")) {
                stored.put(i, record)
                saveRecords(context, stored)
                return
            }
        }
    }

    /** Keeps the complete endpoint list the Mac advertises, so later restarts can
     * try the Bonjour name or a different loopback port without a new QR scan. */
    @Synchronized
    private fun rememberEndpoints(context: Context, record: JSONObject, json: JSONObject) {
        val endpoints = json.optJSONArray("endpoints") ?: return
        val stored = JSONArray()
        val seen = hashSetOf<String>()
        val existing = record.optJSONArray("endpoints")
        if (existing != null) {
            for (i in 0 until existing.length()) {
                val row = existing.optJSONObject(i) ?: continue
                if (row.optString("kind") != "tunnel") continue
                val url = row.optString("url")
                if (url.isNotBlank() && seen.add(url)) {
                    stored.put(JSONObject().put("url", url).put("kind", "tunnel"))
                }
            }
        }
        for (i in 0 until endpoints.length()) {
            val url = endpoints.optJSONObject(i)?.optString("url").orEmpty()
            if (url.isBlank()) continue
            runCatching {
                val base = validateAddress(url)
                if (seen.add(base)) {
                    stored.put(JSONObject().put("url", base).put("kind", endpoints.optJSONObject(i)?.optString("kind") ?: "lan"))
                }
            }
        }
        if (stored.length() == 0) return
        record.put("endpoints", stored)
        val recordsArray = records(context)
        for (i in 0 until recordsArray.length()) {
            if (recordsArray.optJSONObject(i)?.optString("id") == record.optString("id")) {
                recordsArray.put(i, record)
                saveRecords(context, recordsArray)
                return
            }
        }
    }

    private fun validateAddress(value: String, defaultScheme: String = "https"): String {
        val raw = value.trim()
        val normalized = if (!raw.contains("://")) "$defaultScheme://$raw" else raw
        val parsed = try { URI(normalized) } catch (_: Throwable) {
            throw IllegalArgumentException("请输入电脑伴侣地址，例如 https://192.168.x.x:19010 或 https://mac.tailnet.ts.net。")
        }
        if (parsed.scheme !in setOf("https", "http") || parsed.host.isNullOrBlank() || parsed.rawUserInfo != null ||
            (!parsed.rawPath.isNullOrEmpty() && parsed.rawPath != "/") || parsed.rawQuery != null || parsed.rawFragment != null
        ) throw IllegalArgumentException("地址只可包含 http(s)://主机和端口，不要附加路径或配对码。")
        val host = parsed.host.lowercase()
        val resolved = runCatching { InetAddress.getByName(host) }.getOrNull()
        val loopback = host == "localhost" || resolved?.isLoopbackAddress == true
        val privateAddress = host.endsWith(".local") ||
            resolved?.let { it.isSiteLocalAddress || it.isLinkLocalAddress } == true
        val local = loopback || privateAddress
        if (!local && parsed.scheme == "http") {
            throw IllegalArgumentException("非局域网地址必须使用 HTTPS 加密连接（如 Tailscale MagicDNS 或 Cloudflare Tunnel）。")
        }
        return "${parsed.scheme}://${parsed.rawAuthority}"
    }

    private fun normalizeCredential(raw: String): String {
        val value = raw.trim()
        if (pairingTokenPattern.matches(value)) return value
        return normalizeCode(value)
    }

    private fun normalizeCode(raw: String): String {
        val code = raw.trim().replace("-", "").replace(" ", "")
        if (code.length != 6 || !code.all(Char::isDigit)) {
            throw IllegalArgumentException("请输入电脑显示的 6 位一次性配对码。")
        }
        return code
    }

    private fun pairError(status: Int, body: String): String {
        val reason = parse(body).optString("code")
        return when (reason) {
            "pairing_not_open" -> "电脑尚未开启手机配对。请在电脑端设置 → 设备 → 手机和平板中开启手机链接。"
            "pairing_code_wrong" -> "配对码无效、已过期或已被使用，请在电脑端重新生成。"
            "pairing_too_many" -> "尝试次数过多，电脑已关闭本次配对，请生成新码。"
            "pairing_device_limit" -> "电脑的已配对设备数量已满，请先在电脑设备页移除旧设备。"
            else -> "电脑拒绝了配对请求（HTTP $status）。请确认配对仍有效并检查电脑端状态。"
        }
    }

    private fun pairingKindForReply(status: Int, code: String): String = when (code) {
        "pairing_expired", "pairing_code_expired" -> "code_expired"
        "pairing_code_used", "pairing_already_used", "pairing_replayed" -> "code_used"
        "pairing_code_wrong", "pairing_code_invalid" -> "code_wrong"
        "pairing_not_open", "pairing_too_many", "pairing_device_limit",
        "pairing_bad_request", "pairing_failed" -> "host_rejected"
        "client_upgrade_required" -> "client_too_old"
        else -> if (status == 426) "client_too_old" else "host_rejected"
    }

    private fun pairingKindFor(failure: RemoteComputerFailure): String = when {
        failure.state == "certificate_changed" || failure.message.contains("安全证书") -> "certificate_changed"
        failure.state == "offline" &&
            (failure.message.contains("无网络") || failure.message.contains("移动流量")) ->
            "network_unavailable"
        failure.state == "offline" -> "host_not_found"
        failure.state == "unsupported" -> "client_too_old"
        else -> "host_rejected"
    }

    fun pairingFailureCode(error: Throwable): String {
        val kind = when (error) {
            is PairingFailureException -> error.kind
            is RemoteComputerFailure -> pairingKindFor(error)
            else -> if (error.message?.contains("安全证书") == true) "certificate_changed" else "unknown"
        }
        return "pairing_$kind"
    }

    /** Reads the optional desktop object from `GET /api/companion/endpoints`. */
    private fun desktopFrom(endpointDesktop: JSONObject?, record: JSONObject?, fallbackId: String? = null): Map<String, Any?>? {
        val rust = endpointDesktop?.optJSONObject("rustdesk")
        if (rust != null) {
            val id = rust.optString("id").takeIf { rustDeskIdPattern.matches(it) }
            return mapOf(
                "available" to true,
                "installed" to rust.optBoolean("installed"),
                "running" to rust.optBoolean("running"),
                "ready" to rust.optBoolean("ready"),
                "id" to (id ?: ""),
                "version" to rust.optString("version"),
                "hint" to rust.optString("hint"),
            )
        }
        val saved = record?.optJSONObject("desktop")
        if (saved != null) {
            val id = saved.optString("id").takeIf { rustDeskIdPattern.matches(it) }
            if (id != null) {
                return mapOf(
                    "available" to true,
                    "installed" to saved.optBoolean("installed", true),
                    "running" to saved.optBoolean("running", true),
                    "ready" to saved.optBoolean("ready", true),
                    "id" to id,
                    "version" to saved.optString("version"),
                    "hint" to saved.optString("hint"),
                )
            }
        }
        val id = fallbackId?.takeIf { rustDeskIdPattern.matches(it) } ?: return null
        return mapOf(
            "available" to true,
            "installed" to true,
            "running" to true,
            "ready" to true,
            "id" to id,
            "version" to "",
            "hint" to "",
        )
    }

    private fun parse(text: String): JSONObject = runCatching { JSONObject(text) }.getOrDefault(JSONObject())
    private fun records(context: Context): JSONArray = runCatching {
        JSONArray(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(RECORDS, "[]"))
    }.getOrDefault(JSONArray())
    private fun saveRecords(context: Context, value: JSONArray) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(RECORDS, value.toString()).commit()
    }
    private fun recordMap(row: JSONObject, state: String): Map<String, Any?> = buildMap {
        put("id", row.optString("id"))
        put("address", row.optString("address"))
        put("deviceId", row.optString("deviceId"))
        put("label", row.optString("label", "Mac"))
        put("serverName", row.optString("serverName", "Mac"))
        put("pairedAt", row.optLong("pairedAt"))
        put("state", state)
        put("online", state == "connected")
        put("tls", row.optString("fp").length == 64 || row.optString("address").startsWith("https://"))
        val desktop = row.optJSONObject("desktop")
        if (desktop != null) {
            put("desktop", mapOf(
                "available" to true,
                "id" to desktop.optString("id"),
                "installed" to desktop.optBoolean("installed", true),
                "running" to desktop.optBoolean("running", true),
                "ready" to desktop.optBoolean("ready", true),
                "version" to desktop.optString("version"),
            ))
        }
    }
}
