package com.openmausbot.android.feature.flutter

/**
 * Pure (no Android imports) launch-event bookkeeping for the singleTask
 * FlutterHomeActivity. Kept standalone so android/scripts/tests can compile
 * and assert it with kotlinc without the Android SDK.
 */
data class MozeLaunchEvent(
    val eventId: String,
    val payload: Map<String, Any?>,
)

/**
 * Single-slot launch queue.
 *
 * - The latest valid tap replaces any older unacknowledged event.
 * - An acknowledged event id can never be replayed by a duplicate delivery.
 * - Re-offering the currently staged event returns that same event.
 * - A stale acknowledgement for an older event cannot clear a newer event.
 */
class MozeLaunchQueue(private val memory: Int = 64) {
    private var current: MozeLaunchEvent? = null
    private val consumed = LinkedHashSet<String>()

    val pending: MozeLaunchEvent? get() = current
    val pendingId: String? get() = current?.eventId

    fun offer(
        eventId: String,
        payload: Map<String, Any?>,
        nowMs: Long = System.currentTimeMillis(),
    ): MozeLaunchEvent? {
        val id = eventId.trim()
        if (id.isEmpty() || id.length > 120 || id in consumed) return null
        current?.let { if (it.eventId == id) return it }
        val event = MozeLaunchEvent(
            id,
            payload + mapOf(
                "eventId" to id,
                "launchAtMs" to (payload["launchAtMs"] ?: nowMs),
            ),
        )
        current = event
        return event
    }

    fun consume(eventId: String): Boolean {
        val event = current ?: return false
        val id = eventId.trim()
        if (id.isEmpty() || event.eventId != id) return false
        current = null
        if (consumed.add(id) && consumed.size > memory) {
            val iterator = consumed.iterator()
            while (consumed.size > memory && iterator.hasNext()) {
                iterator.next()
                iterator.remove()
            }
        }
        return true
    }

    fun wasConsumed(eventId: String): Boolean = eventId.trim() in consumed
}

/** Pure identifier sanitizers shared by the host adapter and standalone tests. */
object MozeLaunchFields {
    private val control = Regex("[\\u0000-\\u001f\\u007f]")
    private val macId = Regex("^[A-Za-z0-9_-]{1,80}$")

    fun cleanId(value: Any?, max: Int = 200): String? {
        val text = (value as? String)?.trim() ?: return null
        if (text.isEmpty() || text.length > max || control.containsMatchIn(text)) return null
        return text
    }

    /** Optional event/run/notice identifiers share the same sanity limits as other launch ids. */
    fun cleanRef(value: Any?): String? = cleanId(value, 200)

    fun cleanMode(value: Any?): String? = when ((value as? String)?.trim()?.lowercase()) {
        "local" -> "local"
        "mac" -> "mac"
        else -> null
    }

    /** Canonical workspace scope shared with Dart: "local" or "mac:<id>". */
    fun workspaceScope(workspaceId: Any?, workspaceMode: Any?): String? {
        val id = cleanId(workspaceId, 120) ?: return null
        val mode = cleanMode(workspaceMode)
        return when {
            id == "local" -> if (mode == "mac") null else "local"
            mode == "local" -> null
            macId.matches(id) -> "mac:$id"
            else -> null
        }
    }
}

/**
 * Pure notification identity rules shared by NotificationHelper and the
 * standalone Kotlin tests. Two banners for the same bot must never share a
 * storage tag or PendingIntent identity unless they describe the same event.
 */
object MozeNotificationIdentity {
    private val safeId = Regex("^[A-Za-z0-9_.:-]{1,200}$")

    fun clean(value: String?): String? {
        val text = value?.trim().orEmpty()
        return text.takeIf { it.isNotEmpty() && it.length <= 200 && safeId.matches(it) }
    }

    /** Same deterministic 64-bit FNV-1a digest in Java/Kotlin; only used for ids. */
    fun digest(value: String): String {
        var hash = -0x340d631b7bdddcdbL // 0xcbf29ce484222325 as signed Long
        for (ch in value) {
            hash = hash xor ch.code.toLong()
            hash *= 0x100000001b3L
        }
        return java.lang.Long.toUnsignedString(hash, 16).padStart(16, '0')
    }

    /**
     * Stable identity for a notification that names an exact notice/run/turn/
     * message, or null when the payload has none (the caller then creates a
     * fresh per-post identity so older banners are never overwritten).
     */
    fun derivedIdentity(
        baseTag: String,
        botId: String?,
        threadId: String?,
        noticeId: String?,
        turnId: String?,
        runId: String?,
        messageId: String?,
    ): String? {
        // A notice id already names one notification: re-posting the same
        // notice (even with refreshed run/message metadata) updates that banner.
        clean(noticeId)?.let { return "notice:$it" }
        val exact = listOf(turnId, runId, messageId).mapNotNull(::clean)
        if (exact.isEmpty()) return null
        val material = listOf(baseTag.trim(), botId.orEmpty().trim(), threadId.orEmpty().trim()) + exact
        return "n:" + digest(material.joinToString("\u0000"))
    }

    /** Per-notification storage tag; one event updates its own banner only. */
    fun storageTag(baseTag: String, identity: String): String =
        baseTag.trim().ifEmpty { "openmausbot" } + "#" + identity.trim().take(120)

    /** Distinct requestCode per notification identity, never colliding with 0. */
    fun requestCode(storageTag: String): Int {
        // Last 32 bits of the unsigned digest; parse as unsigned to avoid sign overflow.
        val mixed = digest(storageTag).takeLast(8).toLong(16).toInt()
        return if (mixed == 0) 1 else mixed
    }
}
