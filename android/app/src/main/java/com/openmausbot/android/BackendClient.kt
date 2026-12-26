package com.openmausbot.android

import android.content.Context
import android.webkit.CookieManager
import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * The tiny loopback client the Android shell needs before the WebView can be
 * trusted as a browser.
 *
 * Upstream refuses loopback requests that look like a browser unless they come
 * from its desktop app or carry a session, so the shell signs itself in once:
 * mint a pairing code over a plain (non-browser) loopback request, exchange it
 * for a session token, and hand that token to the WebView's cookie jar. The
 * server sees the page as a paired browser from then on, exactly like the
 * sign-in link `openmausbot serve` prints.
 */
object BackendClient {
    const val PORT = BuildConfig.LOOPBACK_PORT
    const val BASE = "http://127.0.0.1:$PORT"
    val origins = setOf(BASE, "http://localhost:$PORT")
    private const val LABEL = "Moze Android"

    private const val TOKEN_KEY = "session.token"
    private const val ENVIRONMENT_KEY = "session.environmentId"
    private const val PREFS = "omb_backend"

    data class Http(val code: Int, val body: String)

    @Synchronized
    fun ensureToken(context: Context, force: Boolean = false): String {
        val store = SecureCredentialStore(context)
        if (!force) {
            store.get(TOKEN_KEY)?.let { token ->
                if (sessionWorks(token)) return token
            }
        }
        // A wiped/reinstalled server gets a new environmentId, and the cookie
        // name embeds it: read it fresh before minting.
        environmentId(context, refresh = true)
        val ownerToken = hostOwnerToken(context)
        val opened = request(
            "POST",
            "/api/auth/pairing",
            JSONObject().put("label", LABEL).toString(),
            hostOwner = ownerToken,
            timeoutMs = 10_000,
        )
        if (opened.code !in 200..299) throw IOException("pairing code refused (${opened.code}): ${messageOf(opened.body)}")
        val code = JSONObject(opened.body).optString("code")
        if (code.isBlank()) throw IOException("pairing response carried no code")
        val paired = request(
            "POST",
            "/api/auth/pair",
            JSONObject().put("code", code).put("label", LABEL).toString(),
            timeoutMs = 15_000,
        )
        if (paired.code !in 200..299) throw IOException("pairing refused (${paired.code}): ${messageOf(paired.body)}")
        val token = JSONObject(paired.body).optString("token")
        if (token.isBlank()) throw IOException("pairing response carried no session token")
        store.put(TOKEN_KEY, token)
        return token
    }

    /** The session cookie the WebView keeps for the loopback origin. */
    fun applyWebCookie(context: Context, token: String) {
        val name = cookieName(context)
        val value = "$name=$token; Path=/; Max-Age=${30 * 24 * 60 * 60}; SameSite=Lax"
        val manager = CookieManager.getInstance()
        manager.setCookie(BASE, value)
        manager.setCookie("http://localhost:$PORT", value)
        manager.flush()
    }

    fun cookieHeader(context: Context): String? {
        val token = SecureCredentialStore(context).get(TOKEN_KEY) ?: return null
        return "${cookieName(context)}=$token"
    }

    fun storedToken(context: Context): String? = SecureCredentialStore(context).get(TOKEN_KEY)

    fun cookieName(context: Context): String {
        val environmentId = environmentId(context)
        val cleaned = environmentId.replace(Regex("[^A-Za-z0-9]"), "").take(12)
        return "omb_session_${PORT}_$cleaned"
    }

    fun environmentId(context: Context, refresh: Boolean = false): String {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!refresh) prefs.getString(ENVIRONMENT_KEY, null)?.takeIf { it.isNotBlank() }?.let { return it }
        val response = request("GET", "/.well-known/openmausbot/environment", timeoutMs = 5_000)
        if (response.code !in 200..299) throw IOException("environment descriptor refused (${response.code})")
        val id = JSONObject(response.body).optString("environmentId")
        if (id.isBlank()) throw IOException("environment descriptor carried no environmentId")
        prefs.edit().putString(ENVIRONMENT_KEY, id).apply()
        return id
    }

    /** Per-boot loopback host owner token written with 0600 permissions by HarnessService. */
    fun hostOwnerToken(context: Context?): String? {
        if (context == null) return null
        return try {
            val file = java.io.File(context.filesDir, "host-owner.token")
            if (!file.isFile) return null
            file.readText(Charsets.UTF_8).trim().takeIf { it.isNotBlank() }
        } catch (_: Throwable) {
            null
        }
    }

    /** The authenticated health answer (the public one omits pid/version). */
    fun health(token: String? = null, context: Context? = null): JSONObject? = try {
        val owner = if (token == null) hostOwnerToken(context) else null
        val response = request("GET", "/api/health", bearer = token, hostOwner = owner)
        if (response.code == 200) JSONObject(response.body) else null
    } catch (_: Throwable) {
        null
    }

    fun authorized(
        context: Context, method: String, path: String, body: String? = null,
        timeoutMs: Int = 15_000, expectedChatWorkspace: String? = null,
    ): Http {
        val route = RemoteComputerLink.shouldRouteToActiveBrain(context, method, path)
        // Compare the actual selected route, not a second read of the active Mac.
        // A disappearing/changed device must not redirect an in-flight chat locally.
        if (expectedChatWorkspace != null && expectedChatWorkspace != (route?.let { "mac:$it" } ?: "local")) {
            throw IOException("Conversation workspace changed")
        }
        route?.let { activeId ->
            return RemoteComputerLink.proxyHttp(context, activeId, method, path, body, timeoutMs)
        }
        val token = ensureToken(context)
        val response = request(method, path, body, bearer = token, timeoutMs = timeoutMs)
        if (response.code == 401 || response.code == 403) {
            // The server may have revoked the session (Settings → Devices).
            val refreshed = ensureToken(context, force = true)
            return request(method, path, body, bearer = refreshed, timeoutMs = timeoutMs)
        }
        return response
    }

    fun request(
        method: String,
        path: String,
        body: String? = null,
        bearer: String? = null,
        hostOwner: String? = null,
        timeoutMs: Int = 5_000,
    ): Http {
        val connection = (URL(BASE + path).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = timeoutMs
            readTimeout = timeoutMs
            instanceFollowRedirects = false
            useCaches = false
            setRequestProperty("accept", "application/json")
            if (bearer != null) setRequestProperty("authorization", "Bearer $bearer")
            if (hostOwner != null) setRequestProperty("x-openmausbot-host-owner", hostOwner)
            if (body != null) {
                doOutput = true
                setRequestProperty("content-type", "application/json")
            }
        }
        try {
            if (body != null) connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream: InputStream? = if (code in 200..299) connection.inputStream else connection.errorStream
            val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
            return Http(code, text)
        } finally {
            connection.disconnect()
        }
    }

    private fun sessionWorks(token: String): Boolean = try {
        val response = request("GET", "/api/health", bearer = token, timeoutMs = 3_000)
        response.code == 200 && JSONObject(response.body).has("pid")
    } catch (_: Throwable) {
        false
    }

    private fun messageOf(body: String): String = try {
        JSONObject(body).optString("error").ifBlank { body.take(200) }
    } catch (_: Throwable) {
        body.take(200)
    }
}
