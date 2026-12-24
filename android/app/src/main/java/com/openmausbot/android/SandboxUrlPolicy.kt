package com.openmausbot.android

import java.net.URI
import java.util.Locale

/**
 * Pure URL/origin policy for the sandboxed surfaces (HTML cards, Moze app
 * frames, virtual browser, downloads and loopback backend cookies).
 */
internal object SandboxUrlPolicy {

    private val METADATA_HOSTS = setOf("169.254.169.254", "100.100.100.200", "metadata.google.internal")

    private fun parse(raw: String?): URI? = try {
        val value = raw?.trim().orEmpty()
        if (value.isEmpty()) null else URI(value)
    } catch (_: Throwable) {
        null
    }

    fun schemeOf(url: String?): String = parse(url)?.scheme?.lowercase(Locale.ROOT).orEmpty()

    fun isHttpUrl(url: String?): Boolean {
        val scheme = schemeOf(url)
        return scheme == "http" || scheme == "https"
    }

    fun isLoopbackHost(host: String?): Boolean {
        val value = host?.trim()?.lowercase(Locale.ROOT)?.removePrefix("[")?.removeSuffix("]").orEmpty()
        if (value.isEmpty()) return false
        if (value == "localhost" || value == "localhost." || value == "::1" || value == "0:0:0:0:0:0:0:1") return true
        if (value == "0.0.0.0" || value == "::") return true
        if (value.startsWith("127.")) return true
        if (value.startsWith("::ffff:127.")) return true
        return false
    }

    private fun effectivePort(uri: URI): Int {
        if (uri.port > 0) return uri.port
        return when (uri.scheme?.lowercase(Locale.ROOT)) {
            "https" -> 443
            "http" -> 80
            else -> -1
        }
    }

    fun isLoopbackBackendOrigin(url: String?, backendPort: Int): Boolean {
        val uri = parse(url) ?: return false
        if (uri.userInfo != null) return false
        val scheme = uri.scheme?.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return false
        val host = uri.host?.lowercase(Locale.ROOT)?.removePrefix("[")?.removeSuffix("]") ?: return false
        if (host != "127.0.0.1" && host != "localhost") return false
        return effectivePort(uri) == backendPort
    }

    /** Exact match against the configured backend origins (scheme + host + port). */
    fun isExactBackendOrigin(url: String?, backendOrigins: Set<String>): Boolean {
        val uri = parse(url) ?: return false
        if (uri.userInfo != null) return false
        val scheme = uri.scheme?.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return false
        val host = uri.host?.lowercase(Locale.ROOT)?.removePrefix("[")?.removeSuffix("]") ?: return false
        val port = effectivePort(uri)
        if (port <= 0) return false
        val origin = "$scheme://$host:$port"
        return backendOrigins.any { it.trim().trimEnd('/').lowercase(Locale.ROOT) == origin }
    }

    /** Runtime navigation allowed inside the offline HTML sandbox (loadDataWithBaseURL only). */
    fun isSandboxNavigation(url: String?): Boolean {
        val scheme = schemeOf(url)
        return scheme == "about" || scheme == "data"
    }

    /** Whether a subresource request is allowed inside the offline HTML sandbox. */
    fun isSandboxSubresourceAllowed(url: String?): Boolean {
        val scheme = schemeOf(url)
        return scheme == "data" || scheme == "about" || scheme == "blob"
    }

    /**
     * Refuses URLs for the isolated virtual browser: only http(s), never
     * loopback, link-local/metadata hosts, embedded credentials, or ports of
     * OpenMausBot's own loopback services.
     */
    fun virtualWebRefusal(url: String?, ownPorts: Set<Int>): String? {
        val uri = parse(url) ?: return "That address is not valid."
        val scheme = uri.scheme?.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") {
            return "Only http and https pages can open in the virtual browser."
        }
        if (uri.userInfo != null) return "Addresses with embedded credentials are not allowed."
        val host = uri.host?.lowercase(Locale.ROOT)?.removePrefix("[")?.removeSuffix("]").orEmpty()
        if (host.isEmpty()) return "That address has no host."
        if (isLoopbackHost(host)) return "Loopback addresses are not reachable from the virtual browser."
        if (host in METADATA_HOSTS) return "That address is not reachable from the virtual browser."
        if (host.startsWith("169.254.")) return "That address is not reachable from the virtual browser."
        if (host.startsWith("fe80:") || host == "::") return "That address is not reachable from the virtual browser."
        val port = effectivePort(uri)
        if (port in ownPorts) return "OpenMausBot's own local services are kept out of the virtual browser."
        return null
    }

    /** The only case a download may carry the app's loopback owner cookie. */
    fun downloadCookieAllowed(url: String?, backendOrigins: Set<String>): Boolean = isExactBackendOrigin(url, backendOrigins)
}
