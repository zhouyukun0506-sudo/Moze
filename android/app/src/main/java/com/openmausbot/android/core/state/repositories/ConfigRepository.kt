package com.openmausbot.android.core.state.repositories

import android.content.Context
import com.openmausbot.android.core.state.models.AppConfigSummary
import org.json.JSONArray
import org.json.JSONObject

/**
 * Server, model and cloud-account summary for the Home status hero.
 *
 * `GET /api/health` is the load-bearing call: if the local server is down the
 * whole snapshot fails and the store surfaces an error, exactly like the web
 * page's "server unavailable" state. The remaining calls are optional and only
 * decorate the hero, so a server build that does not expose one of them (or a
 * signed-out cloud) still renders a useful summary.
 */
object ConfigRepository {

    fun load(context: Context): AppConfigSummary {
        val health = Loopback.get(context, "/api/health", timeoutMs = 5_000)
        val config = Loopback.getOrNull(context, "/api/config", timeoutMs = 8_000)
        val defaults = Loopback.getOrNull(context, "/api/bot-defaults", timeoutMs = 6_000)
        val cloud = Loopback.getOrNull(context, "/api/cloud/account/state", timeoutMs = 6_000)
        var engines = Loopback.getOrNull(context, "/api/health/engines", timeoutMs = 5_000)
            ?.optInt("engines", 0) ?: 0
        if (engines == 0) {
            val instances = Loopback.getOrNull(context, "/api/instances", timeoutMs = 6_000)?.optJSONArray("instances")
            if (instances != null) {
                var count = 0
                for (i in 0 until instances.length()) {
                    val st = instances.optJSONObject(i)?.optJSONObject("snapshot")?.optString("state").orEmpty()
                    if (st == "available" || st == "ready") count++
                }
                engines = count
            }
        }

        val edition = config?.optJSONObject("edition")?.optString("edition").orEmpty()
        val paused = config?.optJSONArray("pausedBots")?.length() ?: 0
        val language = config?.optString("language").orEmpty()
        val providers = config?.let(::configuredProviders) ?: 0
        val defaultModel = BotsRepository.modelLabel(defaults?.optJSONObject("modelSelection"))
        val cloudStatus = cloud?.optString("status")?.takeIf { it.isNotBlank() } ?: "unavailable"
        val cloudEmail = cloud?.optJSONObject("account")?.optString("email")?.takeIf { it.isNotBlank() }
            ?: cloud?.optJSONObject("state")?.optJSONObject("account")?.optString("email")
                ?.takeIf { it.isNotBlank() }

        return AppConfigSummary(
            version = health.optString("version"),
            engines = engines,
            edition = edition,
            language = language,
            pausedBots = paused,
            cloudStatus = cloudStatus,
            cloudEmail = cloudEmail,
            defaultModel = defaultModel,
            configuredProviders = providers,
        )
    }

    /**
     * Counts the provider blocks whose `configured` flag is true. The config
     * object carries one block per provider plus non-provider keys, so the flag
     * is the only reliable discriminator (the same one the web settings rows
     * read).
     */
    private fun configuredProviders(config: JSONObject): Int {
        var count = 0
        val keys = config.keys()
        while (keys.hasNext()) {
            val value = config.opt(keys.next())
            if (value is JSONObject && value.optBoolean("configured", false)) count += 1
            if (value is JSONObject && value.optBoolean("ready", false)) count += 1
        }
        return count
    }

    /** Model rows of a bot-defaults payload; kept for the future model picker wave. */
    fun defaultModelList(defaults: JSONObject?): List<String> {
        val models = defaults?.optJSONArray("models") ?: JSONArray()
        val out = ArrayList<String>(models.length())
        for (index in 0 until models.length()) {
            val row = models.optJSONObject(index) ?: continue
            BotsRepository.modelLabel(row)?.let(out::add)
        }
        return out
    }
}
