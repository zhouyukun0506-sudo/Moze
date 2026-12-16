package com.openmausbot.android
fun main() {
    val rules = MozeLocalNotificationRules
    check(!rules.working(false, "available"))
    check(!rules.working(false, "paused"))
    check(rules.working(true, "idle"))
    check(rules.working(false, "working"))
    fun alert(id: String, at: Long, kind: String = "approval", read: Boolean = false) =
        MozeLocalNotificationRules.Alert(id, at, read, kind)
    val n = MozeLocalNotificationRules.Alerts(100_000L)
    check(n.cursor == 100_000L)
    val list = listOf(
        alert("old", 99_999L), alert("done", 100_003L, "done"), alert("needs-you", 100_002L),
        alert("seen", 100_004L, read = true), alert("unknown", 100_005L, "bogus"),
        alert("x/y", 100_007L), alert("future", 150_000L),
    )
    check(n.take(list, 100_008L, true) == setOf("needs-you"))
    check(n.take(list, 100_009L, false).isEmpty())
    check(n.cursor == 100_009L)
    check(n.take(listOf(alert("background", 100_010L, "done")), 100_011L, false) == setOf("background"))
    check(n.take(listOf(alert("background", 100_010L, "done")), 100_012L, false).isEmpty())
    // First session ignores pre-start history even on a much later poll.
    check(n.take(listOf(alert("ancient", 99_999L)), 200_000L, false).isEmpty())

    // A poll delayed by doze more than 90s still delivers recent unseen entries
    // once, because the gap starts at the previous poll time, not now - 90s.
    val gap = MozeLocalNotificationRules.Alerts(1_000_000L)
    check(gap.take(emptyList(), 1_010_000L, false).isEmpty())
    check(gap.cursor == 1_010_000L)
    val delayed = alert("after-doze", 1_500_000L)
    check(gap.take(listOf(delayed), 1_900_000L, false) == setOf("after-doze"))
    check(gap.take(listOf(delayed), 1_904_000L, false).isEmpty())
    check(gap.cursor == 1_904_000L)

    // Persisted seen ids + cursor survive a service restart and do not replay.
    val restarted = MozeLocalNotificationRules.Alerts(2_000_000L, gap.seenSnapshot(), gap.cursor)
    check(restarted.cursor == 1_904_000L)
    check(restarted.take(listOf(delayed, alert("between-runs", 1_950_000L)), 2_003_000L, false) == setOf("between-runs"))
    check(restarted.take(listOf(alert("between-runs", 1_950_000L)), 2_007_000L, false).isEmpty())

    // A brand-new service with no saved cursor starts at its own start time.
    val fresh = MozeLocalNotificationRules.Alerts(2_000_000L, emptyMap(), 0L)
    check(fresh.cursor == 2_000_000L)
    check(fresh.take(listOf(alert("pre-start", 1_999_999L)), 2_001_000L, false).isEmpty())

    // Burst dedupe and alert cap.
    val burst = (1..64).map { alert("burst-$it", 200_000L + it) }
    val burstAlerts = MozeLocalNotificationRules.Alerts(100_000L)
    check(burstAlerts.take(burst, 200_100L, false) == setOf("burst-64", "burst-63", "burst-62", "burst-61"))
    check(burstAlerts.take(burst, 200_100L, false).isEmpty())

    // Seen ids stay bounded (512), keeping the newest timestamps, and a
    // rehydrated snapshot is trimmed to the same bound.
    val bounded = MozeLocalNotificationRules.Alerts(0L)
    var now = 10_000L
    var nextId = 1
    while (nextId <= 600) {
        val count = minOf(64, 601 - nextId)
        val chunk = (0 until count).map { offset -> alert("id-${nextId + offset}", now + offset + 1L) }
        bounded.take(chunk, now + 2_000L, false)
        now += 1_000L
        nextId += count
    }
    check(bounded.seenSnapshot().size == MozeLocalNotificationRules.MAX_SEEN_IDS)
    check(bounded.seenSnapshot().containsKey("id-600"))
    check(!bounded.seenSnapshot().containsKey("id-1"))
    val rehydrated = MozeLocalNotificationRules.Alerts(0L, bounded.seenSnapshot() + mapOf("bad/id" to 1L), 100_000L)
    check(rehydrated.seenSnapshot().size == MozeLocalNotificationRules.MAX_SEEN_IDS)
    check(!rehydrated.seenSnapshot().containsKey("bad/id"))
    println("Native alert filters/deduplication, persisted cursor/gap handling and bot activity passed")
}
