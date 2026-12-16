package com.openmausbot.android.feature.surfaces

import android.content.Context
import com.openmausbot.android.R
import com.openmausbot.android.SurfacesApi
import java.text.DateFormat
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * Human labels for the surfaces' domain values (schedule, run status, weekday,
 * Inbox row kind). All copy comes from `strings.xml`; no user-facing literal
 * lives in the page code.
 */
object SurfacesFormat {

    fun scheduleLabel(context: Context, routine: SurfacesApi.Routine): String {
        val weekdays = routine.weekdays
        val allDays = weekdays.isEmpty() || weekdays.size >= 7
        return when (routine.scheduleType) {
            "daily" -> if (allDays) {
                dailyLabel(context, routine.scheduleTime)
            } else {
                weeklyLabel(context, routine.scheduleTime, weekdays)
            }
            "weekly" -> weeklyLabel(context, routine.scheduleTime, weekdays)
            "interval" -> context.getString(R.string.surfaces_routines_every, routine.everyMinutes)
            "once" -> context.getString(R.string.surfaces_routines_once_at, dateTime(context, routine.scheduleAt))
            "cron" -> context.getString(R.string.surfaces_routines_cron)
            "limit_reset" -> context.getString(R.string.surfaces_routines_limit_reset)
            else -> context.getString(R.string.surfaces_routines_schedule)
        }
    }

    private fun dailyLabel(context: Context, time: String?): String {
        val value = time?.trim().orEmpty()
        return if (value.isBlank()) {
            context.getString(R.string.surfaces_routines_daily)
        } else {
            context.getString(R.string.surfaces_routines_daily_at, value)
        }
    }

    private fun weeklyLabel(context: Context, time: String?, days: List<Int>): String {
        val value = time?.trim().orEmpty()
        return if (value.isBlank()) {
            context.getString(R.string.surfaces_routines_weekly_days, weekdayList(context, days))
        } else {
            context.getString(R.string.surfaces_routines_weekly_at, value, weekdayList(context, days))
        }
    }

    fun weekdayList(context: Context, days: List<Int>): String =
        days.sorted().mapNotNull { weekdayName(context, it) }.joinToString(", ")

    /** Server weekday numbers: 0 = Sunday … 6 = Saturday (JavaScript getDay). */
    fun weekdayName(context: Context, day: Int): String? = when (day) {
        0 -> context.getString(R.string.surfaces_weekday_sun)
        1 -> context.getString(R.string.surfaces_weekday_mon)
        2 -> context.getString(R.string.surfaces_weekday_tue)
        3 -> context.getString(R.string.surfaces_weekday_wed)
        4 -> context.getString(R.string.surfaces_weekday_thu)
        5 -> context.getString(R.string.surfaces_weekday_fri)
        6 -> context.getString(R.string.surfaces_weekday_sat)
        else -> null
    }

    /** Weekday chips in display order: Monday first, Sunday last. */
    fun weekdayOrder(): List<Int> = listOf(1, 2, 3, 4, 5, 6, 0)

    fun weekdayShort(context: Context, day: Int): String = weekdayName(context, day)?.take(3) ?: day.toString()

    private fun dateTime(context: Context, at: Long): String = if (at <= 0L) {
        "—"
    } else {
        try {
            DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT, Locale.getDefault()).format(Date(at))
        } catch (_: Throwable) {
            SimpleDateFormat("d MMM HH:mm", Locale.getDefault()).format(Date(at))
        }
    }

    fun runStatusLabel(context: Context, status: String?): String = when (status) {
        "completed" -> context.getString(R.string.surfaces_run_completed)
        "running" -> context.getString(R.string.surfaces_run_running)
        "queued" -> context.getString(R.string.surfaces_run_queued)
        "failed" -> context.getString(R.string.surfaces_run_failed)
        "missed" -> context.getString(R.string.surfaces_run_missed)
        "waiting" -> context.getString(R.string.surfaces_run_waiting)
        "cancelled", "canceled" -> context.getString(R.string.surfaces_run_cancelled)
        "skipped" -> context.getString(R.string.surfaces_run_skipped)
        null -> context.getString(R.string.surfaces_routines_never)
        else -> status
    }

    fun lastRunLabel(context: Context, run: SurfacesApi.RoutineRun?): String {
        if (run == null) return context.getString(R.string.surfaces_routines_never)
        val status = runStatusLabel(context, run.status)
        val whenText = SurfacesApi.relativeTime(context, run.stamp)
        return if (whenText.isBlank()) status else context.getString(R.string.surfaces_routines_last_run, status, whenText)
    }

    /** Inbox row kind -> the pill copy the web Inbox uses. */
    fun inboxKindLabel(context: Context, kind: String): String = when (kind) {
        "ask", "question" -> context.getString(R.string.surfaces_inbox_kind_question)
        "approval" -> context.getString(R.string.surfaces_inbox_kind_approval)
        "result" -> context.getString(R.string.surfaces_inbox_kind_result)
        "notice" -> context.getString(R.string.surfaces_inbox_kind_notice)
        else -> context.getString(R.string.surfaces_inbox_kind_update)
    }

    /** Status word for a conversation row. */
    fun conversationState(context: Context, unread: Boolean, working: Boolean): String = when {
        working -> context.getString(R.string.surfaces_inbox_state_working)
        unread -> context.getString(R.string.surfaces_inbox_state_unread)
        else -> context.getString(R.string.surfaces_inbox_state_read)
    }

    /** Short local date stamp used by the files list and usage summary. */
    fun dayStamp(at: Long): String = if (at <= 0L) {
        ""
    } else {
        SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).format(Date(at))
    }

    /** "Mon 3 Dec 09:30" — used by the once trigger in the routine editor. */
    fun onceLabel(context: Context, at: Long): String = if (at <= 0L) {
        context.getString(R.string.surfaces_routines_once)
    } else {
        SimpleDateFormat("d MMM HH:mm", Locale.getDefault()).format(Date(at))
    }
}

/** Date/time helpers the routine editor uses to build a `once` schedule. */
object SurfaceTime {

    fun millisAt(dateText: String, timeText: String): Long? = try {
        val parsed = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.US).apply { isLenient = false }
            .parse("${dateText.trim()} ${timeText.trim()}")
        parsed?.time
    } catch (_: Throwable) {
        null
    }

    fun dayText(at: Long): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(if (at > 0) at else System.currentTimeMillis()))

    fun clockText(at: Long): String = SimpleDateFormat("HH:mm", Locale.US).format(Date(if (at > 0) at else System.currentTimeMillis()))

    fun todayText(): String = dayText(System.currentTimeMillis())

    fun defaultWeekdays(): Set<Int> = setOf(1, 2, 3, 4, 5)

    /** Next hour on the hour, a friendly default for "once". */
    fun nextHourClock(): String {
        val calendar = Calendar.getInstance()
        calendar.add(Calendar.HOUR_OF_DAY, 1)
        calendar.set(Calendar.MINUTE, 0)
        return SimpleDateFormat("HH:mm", Locale.US).format(calendar.time)
    }
}
