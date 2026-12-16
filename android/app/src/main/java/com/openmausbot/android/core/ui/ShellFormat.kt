package com.openmausbot.android.core.ui

import android.content.Context
import com.openmausbot.android.R
import java.util.Locale

/** The few text-formatting rules the shell shares, so no page invents its own. */
object ShellFormat {

    /** "just now" / "3 min ago" / "2 h ago" / "4 d ago" for a server timestamp. */
    fun relativeTime(context: Context, at: Long): String {
        if (at <= 0L) return ""
        val diff = (System.currentTimeMillis() - at).coerceAtLeast(0L)
        val minutes = diff / 60_000L
        val hours = diff / 3_600_000L
        val days = diff / 86_400_000L
        return when {
            minutes < 1L -> context.getString(R.string.shell_time_just_now)
            minutes < 60L -> context.getString(R.string.shell_time_minutes, minutes.toInt())
            hours < 24L -> context.getString(R.string.shell_time_hours, hours.toInt())
            days < 30L -> context.getString(R.string.shell_time_days, days.toInt())
            else -> context.getString(R.string.shell_time_long_ago)
        }
    }

    /** Compact token counts for the usage line: 822 / 2.2k / 1.4M. */
    fun tokens(value: Long): String = when {
        value < 1_000L -> value.toString()
        value < 1_000_000L -> String.format(Locale.US, "%.1fk", value / 1_000.0)
        else -> String.format(Locale.US, "%.1fM", value / 1_000_000.0)
    }

    /** `opencode-beam-free` -> `beam-free`; the provider is already on screen. */
    fun modelName(label: String?): String? {
        val raw = label?.trim().orEmpty()
        if (raw.isEmpty()) return null
        val slash = raw.lastIndexOf('/')
        return if (slash >= 0 && slash < raw.length - 1) raw.substring(slash + 1) else raw
    }

    /** `https://www.example.com/path` -> `example.com`, for the browser row. */
    fun hostLabel(url: String?): String? = try {
        url?.let { java.net.URI(it).host }?.removePrefix("www.")?.takeIf { it.isNotBlank() }
    } catch (_: Throwable) {
        null
    }
}
