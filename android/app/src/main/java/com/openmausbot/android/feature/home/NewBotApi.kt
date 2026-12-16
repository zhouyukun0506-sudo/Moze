package com.openmausbot.android.feature.home

import android.content.Context
import android.util.Log
import com.openmausbot.android.SettingsApi
import org.json.JSONObject

/**
 * One place for the two mutations the New bot sheet (and the deterministic
 * verification route) needs: create with the server's defaults, and delete.
 */
internal object NewBotApi {

    private const val TAG = "OMBNewBot"

    data class Created(val id: String)

    fun create(context: Context, name: String, waitForServerMs: Long = 45_000): Created? {
        val body = JSONObject().put("name", name).put("useDefaults", true).toString()
        var result = SettingsApi.call(context, "POST", "/api/bots", body)
        // The bundled server may still be booting on a cold start; wait for it
        // instead of failing the person's first action.
        val deadline = System.currentTimeMillis() + waitForServerMs
        while (!result.ok && System.currentTimeMillis() < deadline &&
            (result.error?.contains("Failed to connect", ignoreCase = true) == true || result.code == -1)
        ) {
            Thread.sleep(1500)
            result = SettingsApi.call(context, "POST", "/api/bots", body)
        }
        Log.i(TAG, "create name=$name ok=${result.ok} code=${result.code} body=${result.body.take(300)} " +
            "error=${result.error}")
        if (!result.ok) return null
        val json = runCatching { JSONObject(result.body) }.getOrNull() ?: return null
        val bot = json.optJSONObject("bot") ?: json
        val id = bot.optString("id").ifBlank { json.optString("id") }
        return Created(id)
    }

    /** Deletes the first bot whose name matches; returns true when the server accepted. */
    fun deleteByName(context: Context, name: String): Boolean {
        // Wait for the server on a cold start, then list.
        var listed = SettingsApi.call(context, "GET", "/api/bots?messages=0")
        val deadline = System.currentTimeMillis() + 45_000
        while (!listed.ok && System.currentTimeMillis() < deadline && listed.code == -1) {
            Thread.sleep(1500)
            listed = SettingsApi.call(context, "GET", "/api/bots?messages=0")
        }
        Log.i(TAG, "list for delete ok=${listed.ok} code=${listed.code} error=${listed.error}")
        val list = runCatching {
            JSONObject(listed.body)
        }.getOrNull() ?: return false
        val bots = list.optJSONArray("bots") ?: return false
        var deletedAny = false
        for (index in 0 until bots.length()) {
            val bot = bots.optJSONObject(index) ?: continue
            if (bot.optString("name") != name) continue
            val id = bot.optString("id")
            if (id.isBlank()) continue
            val result = SettingsApi.call(context, "DELETE", "/api/bots/$id")
            Log.i(TAG, "delete name=$name id=$id ok=${result.ok} code=${result.code}")
            deletedAny = deletedAny || result.ok
        }
        if (!deletedAny) Log.w(TAG, "delete name=$name not found")
        return deletedAny
    }
}
