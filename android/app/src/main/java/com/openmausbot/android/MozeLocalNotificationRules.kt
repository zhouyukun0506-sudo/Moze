package com.openmausbot.android

/** Pure selection rules: no message text, account identities or output persistence. */
internal object MozeLocalNotificationRules {
    private val activity = setOf("working", "running", "streaming", "busy", "thinking")
    private val kinds = setOf(
        "approval", "question", "done", "routine-failed", "routine-deferred", "turn-failed",
        "incident", "sign-in", "secret", "delegation-settled", "mention", "spend", "brief", "wait", "notice",
    )
    private val idPattern = Regex("[A-Za-z0-9_-]{1,128}")

    /** Upper bound for persisted deduplication ids (oldest entries are evicted first). */
    internal const val MAX_SEEN_IDS = 512
    /** Small overlap so an entry committed just before the previous poll is not missed. */
    private const val LOOKBACK_OVERLAP_MS = 5_000L
    private const val FUTURE_SKEW_MS = 3_000L
    private const val MAX_FRESH_PER_POLL = 256

    fun working(busy: Boolean, activityName: String): Boolean =
        busy || activityName.lowercase() in activity

    data class Alert(val id: String, val at: Long, val read: Boolean, val kind: String)

    /**
     * Polling rule for local alerts. Callers persist [seenSnapshot] and [cursor]
     * in SharedPreferences and pass them back when the service restarts.
     *
     * - First session (persisted cursor <= 0) ignores entries timestamped before
     *   [startedAt] so pre-start history is never pushed.
     * - Every later poll uses the previous poll time as its lower bound (with a
     *   small overlap, deduplicated by seen ids) instead of a rolling 90s window,
     *   so a delayed/dozed poll can still deliver recent unseen entries once.
     */
    class Alerts(
        startedAt: Long,
        persistedSeen: Map<String, Long> = emptyMap(),
        persistedCursor: Long = 0L,
    ) {
        private val floor: Long
        private var lastPollAt: Long
        private val seen: LinkedHashMap<String, Long> = LinkedHashMap()

        val cursor: Long get() = lastPollAt

        init {
            val resumed = persistedCursor > 0L
            floor = if (resumed) persistedCursor else startedAt
            lastPollAt = if (resumed) persistedCursor else startedAt
            persistedSeen.entries
                .filter { it.key.matches(idPattern) && it.value > 0L }
                .sortedBy { it.value }
                .forEach { seen[it.key] = it.value }
            trimSeen()
        }

        fun seenSnapshot(): Map<String, Long> = LinkedHashMap(seen)

        fun take(items: List<Alert>, now: Long, appInForeground: Boolean): Set<String> {
            val cutoff = maxOf(floor, lastPollAt - LOOKBACK_OVERLAP_MS)
            val fresh = items.asSequence()
                .filter { it.at >= cutoff && it.at <= now + FUTURE_SKEW_MS }
                .filter { it.id.matches(idPattern) && it.id !in seen && it.kind in kinds }
                .distinctBy { it.id }
                .sortedByDescending { it.at }
                .take(MAX_FRESH_PER_POLL)
                .toList()
            fresh.forEach { seen[it.id] = it.at }
            trimSeen()
            // Advance only forward: a wall-clock rollback must not replay history.
            lastPollAt = maxOf(lastPollAt, now)
            // Server already filters access. Don't alert for read entries or
            // completion of the turn a person is actively watching.
            return fresh.asSequence()
                .filter { !it.read && !(appInForeground && it.kind == "done") }
                .take(4).map { it.id }.toSet()
        }

        private fun trimSeen() {
            while (seen.size > MAX_SEEN_IDS) {
                val oldest = seen.entries.minByOrNull { it.value }?.key ?: break
                seen.remove(oldest)
            }
        }
    }
}
