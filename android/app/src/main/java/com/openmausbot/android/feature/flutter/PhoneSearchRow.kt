package com.openmausbot.android.feature.flutter

/** Explicit wire vocabulary. Keep common credentials, control characters,
 * private host paths and truncated UTF-16 surrogates out of shared previews. */
internal object PhoneSearchRow {
    private val controls = Regex("[\\p{Cc}\\p{Cf}\\p{Cs}\\p{Zl}\\p{Zp}]+")
    private val privateText = Regex(
        """(?i)(?:\b(?:authorization|bearer|keychain|credential|api[_ -]?key|password|passphrase|token|secret|cookie|private[_ -]?key)\b|密码|私钥|密钥|口令|令牌|(?:sk|ghp|gho|ghs|xox[abprs])[-_][A-Za-z0-9_-]{6,}|[A-Za-z0-9_+/=-]{40,}|/(?:Users|home|data|storage|sdcard|private|var|tmp)/|-----BEGIN\s|(?:^|\s)~[/\\]|(?:^|\s)[a-z]:\\|^(?:\.|id_(?:rsa|ed25519))|\.(?:pem|jks|p12|key|env|kdbx)$)"""
    )
    private val safeId = Regex("[A-Za-z0-9_-]{1,120}")

    private fun display(value: String, max: Int): String =
        controls.replace(value, " ").trim().take(max).dropLastWhile { it.isHighSurrogate() }.trimEnd()

    fun make(kind: String, title: String, snippet: String,
             botId: String = "", threadId: String = "", messageId: String = ""): Map<String, String>? {
        val ids = listOf(botId, threadId, messageId)
        if (when (kind) {
                "message" -> !ids.all(safeId::matches)
                "file", "task" -> ids.any { it.isNotEmpty() }
                else -> true
            }) return null
        if (privateText.containsMatchIn(title) || privateText.containsMatchIn(snippet)) return null
        if (kind == "message" && com.openmausbot.android.PhoneSnapshotRows.label(snippet) == "已隐藏标题") return null
        val heading = display(title, 120)
        val excerpt = display(snippet, 240)
        if (heading.isBlank() || (kind == "message" && excerpt.isBlank())) return null
        return mapOf("kind" to kind, "title" to heading, "snippet" to excerpt,
            "botId" to botId, "threadId" to threadId, "messageId" to messageId)
    }
}
