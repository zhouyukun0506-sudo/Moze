package com.openmausbot.android.core.state.repositories

import android.content.Context
import com.openmausbot.android.core.state.models.UsageSummary
import java.time.LocalDate

/**
 * `GET /api/usage` for the last seven days — the same endpoint the web usage
 * page and the native Usage surface read, so no totals are invented locally.
 *
 * The window is inclusive (`from` .. `to` as calendar days in the phone's
 * timezone), which is how the server's date filters are documented and how the
 * web page builds its query string.
 */
object UsageRepository {

    private const val DAYS = 7

    fun load(context: Context): UsageSummary = load(context, DAYS)

    /** The same server ledger restricted to the phone's current calendar day. */
    fun loadToday(context: Context): UsageSummary = load(context, 1)

    fun loadSettingsProjection(context: Context): Map<String, Any?> {
        val to = LocalDate.now()
        val from = to.minusDays((DAYS - 1).toLong())
        val total = Loopback.get(context, "/api/usage?from=$from&to=$to&groupBy=bot",
            timeoutMs = 20_000).optJSONObject("total")
        return SettingsUsageProjection.read { total?.opt(it) }
    }

    private fun load(context: Context, days: Int): UsageSummary {
        val to = LocalDate.now()
        val from = to.minusDays((days - 1).toLong())
        val root = Loopback.get(
            context,
            "/api/usage?from=$from&to=$to&groupBy=bot",
            timeoutMs = 20_000,
        )
        val total = root.optJSONObject("total")
        val groups = root.optJSONArray("groups")
        return UsageSummary(
            fromDay = root.optString("from", from.toString()).take(10),
            toDay = root.optString("to", to.toString()).take(10),
            turns = total?.optInt("turns", 0) ?: 0,
            inputTokens = total?.optLong("input", 0L) ?: 0L,
            outputTokens = total?.optLong("output", 0L) ?: 0L,
            costUsd = doubleOrNull(total, "costUsd"),
            unpricedTurns = total?.optInt("unpriced", 0) ?: 0,
            botCount = groups?.length() ?: 0,
        )
    }

    /** `optDouble` returns NaN for null; the API uses null for "unpriced". */
    private fun doubleOrNull(json: org.json.JSONObject?, key: String): Double? {
        if (json == null || !json.has(key) || json.isNull(key)) return null
        val value = json.optDouble(key, Double.NaN)
        return if (value.isNaN()) null else value
    }
}
