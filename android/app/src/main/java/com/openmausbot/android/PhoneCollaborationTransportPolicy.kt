package com.openmausbot.android

/**
 * A successful idle step waits at Companion, never on a phone-side timer. 10s
 * renews the 15s live grant in time, even if there is no traffic. First contact
 * negotiates features and publishes the sidebar before any deferred response.
 */
internal object PhoneCollaborationTransportPolicy {
    const val WINDOW_MS = 10_000
    const val SIDEBAR_REFRESH_MS = 8_000L // independent of the 10s idle poll; index TTL is 15s
    const val NO_LINK_RECHECK_MS = 8_000L // fallback for a failed/lost OS callback
    fun pollMs(remainingMs: Long, joined: Boolean, legacy: Boolean): Int =
        if (!joined || legacy || remainingMs <= 500) 0
        else minOf(WINDOW_MS.toLong(), remainingMs - 500).toInt()

    fun idleMs(waitMs: Int, elapsedMs: Long, hadRequest: Boolean, legacy: Boolean): Long = when {
        hadRequest -> 0L
        legacy -> 750L
        waitMs == 0 -> 0L
        // A broken server that accepts but silently ignores waitMs must not
        // turn our foreground service into a battery-draining hot loop.
        elapsedMs < minOf(500L, waitMs / 2L) -> 500L
        else -> 0L
    }

    fun retryMs(failures: Int): Long =
        if (failures <= 0) 0L else 250L shl (failures - 1).coerceAtMost(5)
}

/**
 * Radio-only bursts, not a CPU WakeLock. An empty poll never extends a burst.
 * Older Android can keep Wi-Fi responsive briefly with the screen off.
 * API 34+ maps HIGH_PERF to LOW_LATENCY, which is ineffective in background:
 * do not acquire a pretend screen-off lock there. Respect idle / power saver.
 */
internal object PhoneRadioPolicy {
    enum class Mode { NONE, NORMAL, LOW_LATENCY, HIGH_PERF }
    data class Lease(val mode: Mode, val ttlMs: Long)
    private val none = Lease(Mode.NONE, 0L)
    private const val ACTIVE_MS = 20_000L
    private const val SCREEN_OFF_MS = 12_000L

    fun lease(
        sdk: Int, now: Long, lastWork: Long?, darkSince: Long?, remaining: Long,
        allowed: Boolean, saving: Boolean,
    ): Lease {
        if (!allowed || saving || remaining <= 0L || lastWork == null ||
            lastWork !in 0L..now || now - lastWork >= ACTIVE_MS) return none
        var ttl = minOf(ACTIVE_MS - (now - lastWork), remaining)
        if (darkSince != null) {
            if (sdk >= 34 || darkSince !in 0L..now || now - darkSince >= SCREEN_OFF_MS) return none
            ttl = minOf(ttl, SCREEN_OFF_MS - (now - darkSince))
        }
        val mode = when {
            sdk < 29 -> Mode.NORMAL
            darkSince == null -> Mode.LOW_LATENCY
            else -> Mode.HIGH_PERF
        }
        return Lease(mode, ttl)
    }
}
