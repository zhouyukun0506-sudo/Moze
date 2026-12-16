package com.openmausbot.android

import java.io.ByteArrayOutputStream
import java.net.Proxy
import java.net.URI
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

/**
 * The saved fingerprint authenticates the entire self-signed Companion leaf. This private
 * trust manager is used for exactly one request; never change the system socket factory.
 */
internal class PhoneRelayTrust(fingerprint: String) : X509TrustManager {
    private val pin = fingerprint.also { require(Regex("[a-f0-9]{64}").matches(it)) }
        .chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        val leaf = chain?.firstOrNull() ?: throw CertificateException()
        leaf.checkValidity()
        if (!MessageDigest.isEqual(pin, MessageDigest.getInstance("SHA-256").digest(leaf.encoded))) {
            throw CertificateException()
        }
    }

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        throw CertificateException()
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

/** Outbound only. Never call the general Companion/BackendClient proxy or discover another host. */
internal class PhoneRelayUnauthorized : IllegalStateException()
internal class PhoneRelayPaused : IllegalStateException()
internal class PhoneRelayLegacy : IllegalStateException()

/** Per-grant, per-WLAN request registry. Close is synchronous as a validity
 * barrier and hands the actual socket disconnects off to IO. No global client
 * state, no closing the next generation's sockets, no work under our lock. */
internal class PhoneRelayCalls {
    private val pending = mutableSetOf<HttpsURLConnection>()
    private var retired = false

    @Synchronized fun attach(connection: HttpsURLConnection) {
        check(!retired && pending.add(connection))
    }
    @Synchronized fun detach(connection: HttpsURLConnection) {
        pending.remove(connection)
    }
    @Synchronized fun retire(): () -> Unit {
        retired = true
        val calls = pending.toList()
        pending.clear()
        return { calls.forEach { runCatching { it.disconnect() } } }
    }
}

internal object PhoneRelayNetwork {
    enum class Operation(val route: String) {
        POLL("poll"), CHECK("check"), FINISH("finish"), DISCONNECT("disconnect")
    }

    // Resolve mDNS once per poll through the existing RFC1918 IPv4 gate. Keep the exact numeric
    // host through grant and finish. A saved address cannot provide userinfo, a path or a query.
    fun target(address: String): String = PhoneSnapshotLan.target(address).removeSuffix(PhoneSnapshotLan.PATH)

    fun endpoint(target: String, operation: Operation): URI {
        require(URI(target).host?.matches(Regex("[0-9.]+")) == true && target(target) == target)
        return URI("$target/api/companion/phone/relay/" + operation.route)
    }

    fun post(
        target: String, operation: Operation, pin: String, bearer: String, payload: ByteArray,
        open: ((java.net.URL) -> HttpsURLConnection)? = null,
        calls: PhoneRelayCalls? = null,
        pollWindow: Int? = null,
        current: () -> Unit,
    ): String {
        require(bearer.matches(Regex("omb_[a-zA-Z0-9_-]{43}")))
        require(payload.size <= if (operation == Operation.FINISH) PhoneRelayRequest.MAX_WIRE else 1024)
        require(pollWindow == null || (operation == Operation.POLL && pollWindow in 0..10_000))
        val url = endpoint(target, operation).toURL()
        val trust = PhoneRelayTrust(pin)
        val connection = open?.invoke(url) ?: url.openConnection(Proxy.NO_PROXY) as HttpsURLConnection
        try {
            calls?.attach(connection)
            connection.sslSocketFactory = SSLContext.getInstance("TLS").apply {
                init(null, arrayOf(trust), null)
            }.socketFactory
            connection.setHostnameVerifier { host, session ->
                host == url.host && runCatching {
                    val leaf = session.peerCertificates.first() as X509Certificate
                    trust.checkServerTrusted(arrayOf(leaf), null)
                    true
                }.getOrDefault(false)
            }
            connection.requestMethod = "POST"
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.connectTimeout = 3000
            connection.readTimeout = if (pollWindow != null && pollWindow > 0) pollWindow + 5_000 else 7_000
            connection.doOutput = true
            connection.setRequestProperty("Authorization", "Bearer $bearer")
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Accept-Encoding", "identity")
            connection.setFixedLengthStreamingMode(payload.size)
            current()
            connection.connect()
            connection.outputStream.use { out ->
                current()
                out.write(payload)
            }
            val limit = if (operation == Operation.POLL) PhoneRelayRequest.MAX_WIRE else 4096
            val code = connection.responseCode
            if (code != 200) {
                // A stale network callback must not retire a replacement grant.
                current()
                if (operation == Operation.POLL && code == 409) throw PhoneRelayPaused()
                if (code == 401 || code == 403) throw PhoneRelayUnauthorized()
                if (pollWindow == 0 && code == 400) throw PhoneRelayLegacy()
            }
            check(code == 200 && connection.contentLengthLong <= limit)
            check(connection.contentType?.substringBefore(';')?.trim().equals("application/json", true))
            check(connection.contentEncoding == null || connection.contentEncoding.equals("identity", true))
            val bytes = ByteArrayOutputStream()
            connection.inputStream.use { input ->
                val chunk = ByteArray(8192)
                while (true) {
                    val n = input.read(chunk)
                    if (n == -1) break
                    check(n > 0 && n <= limit - bytes.size())
                    bytes.write(chunk, 0, n)
                }
            }
            current()
            return bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
        } finally {
            calls?.detach(connection)
            connection.disconnect()
        }
    }
}
