package com.openmausbot.android.core.state.repositories

internal object SettingsUsageProjection {
    private const val MAX_EXACT = 9007199254740991L
    private fun amount(value: Any?) = (value as? Number)?.toDouble()
        ?.takeIf { it.isFinite() && it >= 0 }
    private fun count(value: Any?) = amount(value)
        ?.takeIf { it <= MAX_EXACT && it % 1.0 == 0.0 }?.toLong()

    fun surface(value: (String) -> Any?): Map<String, Any?> {
        val input = count(value("input"))
        val output = count(value("output"))
        return mapOf(
            "turns" to count(value("turns")), "input" to input, "output" to output,
            "cachedInput" to count(value("cachedInput")),
            "totalTokens" to if (input == null || output == null || input > MAX_EXACT - output) null else input + output,
            "unpriced" to count(value("unpriced")), "barTokens" to count(value("barTokens")),
            "costUsd" to amount(value("costUsd")), "estimatedUsd" to amount(value("estimatedUsd")),
            "billableUsd" to amount(value("billableUsd"))
        )
    }

    fun budget(value: (String) -> Any?): Map<String, Any?> = mapOf(
        "month" to (value("month") as? String), "monthlyUsd" to amount(value("monthlyUsd")),
        "spentUsd" to amount(value("spentUsd")), "percent" to count(value("percent")),
        "warnAtPercent" to count(value("warnAtPercent")), "warn" to (value("warn") as? Boolean),
        "exceeded" to (value("exceeded") as? Boolean)
    )

    fun read(value: (String) -> Any?): Map<String, Any?> {
        val data = surface(value)
        return mapOf("cost" to data["costUsd"], "turns" to data["turns"],
            "tokens" to data["totalTokens"], "unpricedTurns" to data["unpriced"],
            "estimatedCost" to data["estimatedUsd"], "billableCost" to data["billableUsd"])
    }
}
