package com.openmausbot.android.feature.flutter

/** Keep the wire vocabulary independent of the runtime's historical "bot" role. */
internal object PhoneRelayChatProjection {
    private val id = Regex("[A-Za-z0-9_-]{1,120}")
    fun role(idValue: String, kind: String, sourceRole: String, hasCard: Boolean, hasTool: Boolean): String? {
        if (!id.matches(idValue) || kind != "text" || hasCard || hasTool) return null
        return when (sourceRole) {
            "bot", "assistant" -> "assistant"
            "user" -> "user"
            else -> null
        }
    }
    fun confirmedDecision(decision: String, ok: Any?, outcome: Any?): Boolean =
        ok == true && when (decision) {
            "allow" -> outcome == "allowed-once"
            "deny" -> outcome == "rejected"
            else -> false
        }
}
