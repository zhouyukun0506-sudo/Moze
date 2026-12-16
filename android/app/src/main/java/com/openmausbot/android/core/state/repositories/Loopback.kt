package com.openmausbot.android.core.state.repositories

import android.content.Context
import com.openmausbot.android.SettingsApi
import org.json.JSONObject
import java.io.IOException

/**
 * The one loopback call helper the repositories share.
 *
 * It deliberately reuses [SettingsApi.call], which is the existing owner-trust
 * client the native Settings pages already use (plain loopback request first,
 * paired-session fallback when the server is strict). Requesting through the
 * same client means the state layer sees exactly the trust level the WebView
 * page gets, and there is no second HTTP stack to keep in sync.
 */
internal object Loopback {

    /** GETs [path] and returns the parsed object; throws a readable error otherwise. */
    fun get(context: Context, path: String, timeoutMs: Int = 8_000): JSONObject {
        val result = SettingsApi.call(context, "GET", path, timeoutMs = timeoutMs)
        if (!result.ok) {
            throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        }
        return try {
            JSONObject(result.body)
        } catch (t: Throwable) {
            throw IOException("Invalid JSON from $path: ${t.message}", t)
        }
    }

    /** GETs [path] but treats any failure as "not available", for optional endpoints. */
    fun getOrNull(context: Context, path: String, timeoutMs: Int = 8_000): JSONObject? = try {
        val result = SettingsApi.call(context, "GET", path, timeoutMs = timeoutMs)
        if (result.ok) JSONObject(result.body) else null
    } catch (_: Throwable) {
        null
    }
}
