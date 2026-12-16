package com.openmausbot.android

import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView

/**
 * The illustration set of an empty state, the Android-View port of FlClash's
 * `NullStatusIllustration` enum.
 *
 * Each value maps to one vector glyph (res/drawable/omb_ill_*.xml); the enum is
 * the stable contract a page passes around, exactly like the FlClash enum, so a
 * new glyph never changes a call site.
 */
enum class OmbIllustration(val drawableRes: Int) {
    DATA(R.drawable.omb_ill_data),
    FILES(R.drawable.omb_ill_files),
    LOGS(R.drawable.omb_ill_logs),
    BROWSER(R.drawable.omb_ill_browser),
    SETTINGS(R.drawable.omb_ill_settings),
    SEARCH(R.drawable.omb_ill_search),
    ERROR(R.drawable.omb_ill_error),
    NETWORK(R.drawable.omb_ill_network);

    /** The error state is the only one drawn in the danger role. */
    val isError: Boolean get() = this == ERROR
}

/**
 * The one empty state: illustration + headline + body + optional action.
 *
 * This is FlClash's `null_status_illustration.dart` + the empty-state branch of
 * every list page, reduced to a single component so eight screens cannot invent
 * eight different "nothing here" layouts. The error variant tints the glyph,
 * the headline and the action with the danger role.
 */
class OmbUiEmptyState(private val ui: OmbUi) {

    private val theme get() = ui.theme

    fun build(
        illustration: OmbIllustration,
        title: CharSequence,
        body: CharSequence,
        actionLabel: CharSequence? = null,
        onAction: (() -> Unit)? = null,
        compact: Boolean = false,
    ): LinearLayout {
        val tone = if (illustration.isError) theme.colors.danger else theme.colors.faint
        val container = LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(
                ui.dp(if (compact) OmbSpace.L else OmbSpace.XXL),
                ui.dp(if (compact) OmbSpace.L else OmbSpace.XXL),
                ui.dp(if (compact) OmbSpace.L else OmbSpace.XXL),
                ui.dp(if (compact) OmbSpace.L else OmbSpace.XXL),
            )
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        container.addView(illustrationGlyph(illustration, tone, if (compact) 56 else 88, if (compact) 30 else 44))
        container.addView(
            ui.text(
                title,
                if (compact) theme.type.subheadline else theme.type.titleSmall,
                if (illustration.isError) theme.colors.danger else theme.colors.label,
                maxLines = 2,
            ).apply {
                gravity = Gravity.CENTER
                setPadding(0, ui.dp(if (compact) OmbSpace.S else OmbSpace.L), 0, 0)
            },
        )
        container.addView(
            ui.text(body, theme.type.footnote, theme.colors.sublabel, maxLines = 4).apply {
                gravity = Gravity.CENTER
                setPadding(0, ui.dp(6), 0, 0)
                setLineSpacing(ui.dp(2).toFloat(), 1f)
            },
        )
        if (!actionLabel.isNullOrBlank()) {
            val action = OmbM3Components.button(
                ui.context,
                theme,
                actionLabel,
                tone = if (illustration.isError) OmbButtonTone.TONAL else OmbButtonTone.FILLED,
                heightDp = 48,
                cornerRadiusDp = OmbRadius.PILL,
                onClick = onAction,
            ).apply {
                if (illustration.isError) {
                    backgroundTintList = android.content.res.ColorStateList.valueOf(
                        theme.withAlpha(theme.colors.danger, if (theme.dark) 0.22f else 0.14f),
                    )
                    setTextColor(theme.colors.danger)
                }
                isEnabled = onAction != null
            }
            container.addView(action, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ui.dp(48),
            ).apply { topMargin = ui.dp(OmbSpace.S) })
        }
        return container
    }

    /** Compact icon + label tile for a gallery grid (still tappable via the caller). */
    fun tile(illustration: OmbIllustration, label: CharSequence, onClick: (() -> Unit)? = null): LinearLayout {
        val tone = if (illustration.isError) theme.colors.danger else theme.colors.faint
        return LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(ui.dp(OmbSpace.S), ui.dp(OmbSpace.M), ui.dp(OmbSpace.S), ui.dp(OmbSpace.M))
            addView(illustrationGlyph(illustration, tone, 56, 28))
            addView(
                ui.text(label, theme.type.caption, theme.colors.sublabel).apply {
                    letterSpacing = 0.02f
                    gravity = Gravity.CENTER
                    setPadding(0, ui.dp(6), 0, 0)
                },
            )
            if (onClick != null) {
                background = ui.ripple(OmbRadius.CONTROL)
                isClickable = true
                isFocusable = true
                setOnClickListener { onClick() }
            }
        }
    }

    private fun illustrationGlyph(
        illustration: OmbIllustration,
        tone: Int,
        circleDp: Int,
        glyphDp: Int,
    ): FrameLayout = FrameLayout(ui.context).apply {
        background = ui.rounded(theme.withAlpha(tone, if (theme.dark) 0.16f else 0.10f), circleDp / 2)
        layoutParams = LinearLayout.LayoutParams(ui.dp(circleDp), ui.dp(circleDp))
        addView(
            ImageView(ui.context).apply {
                setImageResource(illustration.drawableRes)
                imageTintList = android.content.res.ColorStateList.valueOf(tone)
                scaleType = ImageView.ScaleType.FIT_CENTER
                layoutParams = FrameLayout.LayoutParams(ui.dp(glyphDp), ui.dp(glyphDp), Gravity.CENTER)
            },
        )
    }
}
