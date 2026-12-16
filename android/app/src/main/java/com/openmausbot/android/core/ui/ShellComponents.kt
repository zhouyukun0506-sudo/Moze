package com.openmausbot.android.core.ui

import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbTheme
import com.openmausbot.android.OmbUi
import com.openmausbot.android.Tone

/**
 * The two small compound views the Home list needs on top of the design-system
 * rows: an unread count badge and a "working / idle" presence line.
 *
 * Both are built only from [OmbUi] primitives and semantic colours, so they
 * follow light/dark/AMOLED and any dynamic accent without a new token.
 */

/** Accent pill with a count, used as the trailing view of an unread bot row. */
fun OmbUi.countBadge(count: Int): TextView {
    val label = if (count > 99) "99+" else count.toString()
    return text(label, theme.type.caption, theme.colors.accentInk, maxLines = 1).apply {
        gravity = Gravity.CENTER
        letterSpacing = 0f
        includeFontPadding = false
        minWidth = dp(OmbSpace.XL)
        setPadding(dp(OmbSpace.S), dp(3), dp(OmbSpace.S), dp(3))
        background = rounded(theme.colors.accent, OmbRadius.PILL)
        contentDescription = "$count unread"
    }
}

/**
 * Presence line for a bot row: a status dot plus "Working · 3 min ago" /
 * "Idle · 2 h ago". The dot is [OmbUi.statusDot] so it reuses the tone mapping.
 */
fun OmbUi.presenceLine(working: Boolean, lastActivityAt: Long, context: android.content.Context): LinearLayout {
    val line = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }
    line.addView(
        statusDot(if (working) Tone.ACCENT else Tone.SUCCESS, sizeDp = 6).apply {
            (layoutParams as? LinearLayout.LayoutParams)?.marginEnd = dp(OmbSpace.XS + 2)
        },
    )
    val relative = ShellFormat.relativeTime(context, lastActivityAt)
    val text = when {
        working -> context.getString(com.openmausbot.android.R.string.shell_bot_working)
        else -> context.getString(com.openmausbot.android.R.string.shell_bot_idle)
    }
    line.addView(
        text(if (relative.isBlank()) text else "$text · $relative", theme.type.footnote, theme.colors.sublabel, maxLines = 1),
    )
    return line
}

/** One line of the Home hero: a label on the left, a value on the right. */
fun OmbUi.heroLine(label: CharSequence, value: CharSequence, valueColor: Int = theme.colors.label): LinearLayout {
    val row = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(OmbSpace.L), dp(10), dp(OmbSpace.L), dp(10))
    }
    val labelView = text(label, theme.type.footnote, theme.colors.sublabel, maxLines = 1).apply {
        layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
    }
    val valueView = text(value, theme.type.footnote, valueColor, maxLines = 1).apply {
        gravity = Gravity.END
        ellipsize = android.text.TextUtils.TruncateAt.END
    }
    row.addView(labelView)
    row.addView(valueView)
    return row
}

/** A filled Material 3 action button used by the Home and chat entry surfaces. */
fun OmbUi.accentButton(label: CharSequence, onClick: () -> Unit): TextView =
    OmbM3Components.button(context, theme, label, OmbButtonTone.FILLED, heightDp = 48, onClick = onClick)

/** An outlined Material 3 secondary action, with the same touch target as [accentButton]. */
fun OmbUi.outlineButton(label: CharSequence, onClick: () -> Unit): TextView =
    OmbM3Components.button(context, theme, label, OmbButtonTone.OUTLINED, heightDp = 48, onClick = onClick)
