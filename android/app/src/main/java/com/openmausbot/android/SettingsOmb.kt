package com.openmausbot.android

import android.content.res.ColorStateList
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView

/**
 * Shared OmbUi composites for the native Settings pages (wave 3).
 *
 * The problem this solves: OmbUi ships rows, cards, scaffolds, sheets and empty
 * states, but a real settings page also needs an inline action button, an
 * information row with a right-aligned value, a progress bar, a skeleton and a
 * status hero. Those are page-level compositions of the design-system
 * primitives ([OmbUi.text], [OmbUi.rounded] / [OmbUi.ripple],
 * `theme.type.*`, `theme.colors.*`), so they live here — once — instead of
 * being rebuilt differently on every page. Nothing here introduces a colour,
 * size or motion value that is not a token.
 */
object SettingsOmb {

    enum class ButtonStyle { FILLED, OUTLINED, TEXT, DANGER }

    /** One labelled field a [formSheet] asks for. */
    data class FormField(
        val key: String,
        val label: String,
        val hint: String = "",
        val value: String = "",
        val password: Boolean = false,
        val numeric: Boolean = false,
        val maxLength: Int = 0,
    )

    // ------------------------------------------------------------------ page

    /** A page body with the design system's gutters, sections, cards and motion host. */
    fun page(ui: OmbUi, block: OmbScaffold.PageBuilder.() -> Unit): View = OmbScaffold.page(ui, block)

    // --------------------------------------------------------------- buttons

    /**
     * An inline action. [ButtonStyle.FILLED] is the primary action, [OUTLINED]
     * the secondary, [TEXT] an in-card quiet action and [DANGER] a destructive
     * one; all are 44dp tall with a ripple, never a layout shift on press.
     */
    fun button(
        ui: OmbUi,
        label: CharSequence,
        style: ButtonStyle = ButtonStyle.FILLED,
        enabled: Boolean = true,
        fillWidth: Boolean = true,
        onClick: () -> Unit,
    ): TextView {
        val tone = when (style) {
            ButtonStyle.FILLED -> OmbButtonTone.FILLED
            ButtonStyle.OUTLINED -> OmbButtonTone.OUTLINED
            ButtonStyle.TEXT -> OmbButtonTone.TEXT
            ButtonStyle.DANGER -> OmbButtonTone.DANGER
        }
        return OmbM3Components.button(
            context = ui.context,
            theme = ui.theme,
            label = label,
            tone = tone,
            heightDp = 44,
            onClick = onClick,
        ).apply {
            isEnabled = enabled
            setPaddingRelative(ui.dp(OmbSpace.XL), 0, ui.dp(OmbSpace.XL), 0)
            layoutParams = LinearLayout.LayoutParams(
                if (fillWidth) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = ui.dp(OmbSpace.S) }
        }
    }

    /** A row that acts as a button: label on the left, action word in the accent on the right. */
    fun actionRow(
        ui: OmbUi,
        title: CharSequence,
        subtitle: CharSequence? = null,
        action: CharSequence,
        actionTone: Tone = Tone.ACCENT,
        onClick: () -> Unit,
    ): LinearLayout = ui.baseRow(
        title = title,
        subtitle = subtitle,
        trailing = ui.text(action, ui.theme.type.footnote, ui.theme.toneColor(actionTone), maxLines = 1),
        onClick = onClick,
    )

    // ------------------------------------------------------------ information

    /** Label / value row: the label keeps a single line, the value wraps up to [maxLines]. */
    fun infoRow(ui: OmbUi, label: CharSequence, value: CharSequence, maxLines: Int = 3, mono: Boolean = false): LinearLayout {
        val valueView = ui.text(
            value,
            if (mono) ui.theme.type.mono(12f) else ui.theme.type.footnote,
            ui.theme.colors.sublabel,
            maxLines = maxLines,
        ).apply {
            gravity = Gravity.END
            setLineSpacing(ui.dp(2).toFloat(), 1f)
        }
        return ui.baseRow(
            title = label,
            trailing = valueView,
            trailingWeight = 1.1f,
            minTileHeightDp = 52,
        )
    }

    /**
     * A path/value block: the label above a selectable mono value and an optional
     * copy action, for workspace and data directories that are too long for a row.
     */
    fun pathBlock(ui: OmbUi, label: CharSequence, value: CharSequence, copyLabel: CharSequence?, onCopy: (() -> Unit)? = null): LinearLayout {
        val column = LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        }
        column.addView(ui.text(label, ui.theme.type.caption, ui.theme.colors.faint, maxLines = 1))
        column.addView(
            ui.text(value, ui.theme.type.mono(12f), ui.theme.colors.label, maxLines = 0).apply {
                setPadding(0, ui.dp(4), 0, 0)
                setLineSpacing(ui.dp(2).toFloat(), 1f)
            },
        )
        if (copyLabel != null && onCopy != null) {
            column.addView(
                ui.text(copyLabel, ui.theme.type.footnote, ui.theme.colors.accentText).apply {
                    setPadding(0, ui.dp(6), 0, 0)
                    background = ui.ripple(OmbRadius.CONTROL)
                    isClickable = true
                    isFocusable = true
                    setOnClickListener { onCopy() }
                },
            )
        }
        return column
    }

    /** A status header row: dot, title, subtitle and an optional trailing pill. */
    fun statusHero(
        ui: OmbUi,
        title: CharSequence,
        subtitle: CharSequence?,
        tone: Tone,
        trailing: View? = null,
    ): LinearLayout {
        val dot = ui.statusDot(tone, 10).apply {
            (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(6)
        }
        val column = LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            addView(ui.text(title, ui.theme.type.subheadline, ui.theme.colors.label, maxLines = 2))
            if (!subtitle.isNullOrBlank()) {
                addView(
                    ui.text(subtitle, ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 3).apply {
                        setPadding(0, ui.dp(2), 0, 0)
                    },
                )
            }
        }
        val row = LinearLayout(ui.context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L))
            gravity = Gravity.TOP
            addView(dot)
            addView(column)
        }
        if (trailing != null) {
            row.addView(trailing, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                gravity = Gravity.CENTER_VERTICAL
                marginStart = ui.dp(OmbSpace.M)
            })
        }
        return row
    }

    /** A compact label/value pair stacked vertically (used inside hero cards). */
    fun stat(ui: OmbUi, label: CharSequence, value: CharSequence): LinearLayout = LinearLayout(ui.context).apply {
        orientation = LinearLayout.VERTICAL
        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        addView(ui.text(value, ui.theme.type.titleSmall, ui.theme.colors.label, maxLines = 1))
        addView(
            ui.text(label, ui.theme.type.caption, ui.theme.colors.faint, maxLines = 1).apply {
                setPadding(0, ui.dp(2), 0, 0)
            },
        )
    }

    /** A row of up to four [stat] columns, separated by a hairline under them. */
    fun statRow(ui: OmbUi, vararg stats: LinearLayout): LinearLayout = LinearLayout(ui.context).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        stats.forEachIndexed { index, view ->
            if (index > 0) {
                addView(View(ui.context).apply {
                    setBackgroundColor(ui.theme.colors.divider)
                    layoutParams = LinearLayout.LayoutParams(ui.dp(1), ui.dp(28)).apply {
                        marginStart = ui.dp(OmbSpace.M)
                        marginEnd = ui.dp(OmbSpace.M)
                        gravity = Gravity.CENTER_VERTICAL
                    }
                })
            }
            addView(view)
        }
    }

    // -------------------------------------------------------------- progress

    /** A determinate bar when [fraction] is known, an indeterminate one otherwise, with an optional label. */
    fun progress(ui: OmbUi, fraction: Float?, label: CharSequence?): LinearLayout {
        val column = LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        }
        if (!label.isNullOrBlank()) {
            column.addView(ui.text(label, ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 2))
        }
        column.addView(progressBar(ui, fraction))
        return column
    }

    fun progressBar(ui: OmbUi, fraction: Float?, heightDp: Int = 6): ProgressBar =
        ProgressBar(ui.context, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 1000
            progress = ((fraction ?: 0f).coerceIn(0f, 1f) * 1000).toInt()
            isIndeterminate = fraction == null
            progressTintList = ColorStateList.valueOf(ui.theme.colors.accent)
            progressBackgroundTintList = ColorStateList.valueOf(ui.theme.colors.surfaceInset)
            indeterminateTintList = ColorStateList.valueOf(ui.theme.colors.accent)
            minimumHeight = ui.dp(heightDp)
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ui.dp(heightDp))
        }

    /** The one busy line a page shows while a background operation runs. */
    fun busyRow(ui: OmbUi, label: CharSequence): LinearLayout = LinearLayout(ui.context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        addView(ProgressBar(ui.context).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(ui.theme.colors.accent)
            layoutParams = LinearLayout.LayoutParams(ui.dp(18), ui.dp(18))
        })
        addView(
            ui.text(label, ui.theme.type.footnote, ui.theme.colors.sublabel, maxLines = 2).apply {
                setPadding(ui.dp(OmbSpace.M), 0, 0, 0)
            },
        )
    }

    // -------------------------------------------------------------- skeleton

    /**
     * A loading skeleton card: icon-tile placeholders and text bars on the
     * raised surface, pulsing softly with the fast token. Reduced motion gets a
     * static skeleton rather than no feedback.
     */
    fun skeleton(ui: OmbUi, rows: Int = 3): View {
        val card = ui.card()
        val pulses = ArrayList<View>()
        repeat(rows.coerceAtLeast(1)) { index ->
            if (index > 0) card.addView(ui.rowDivider())
            val row = LinearLayout(ui.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                minimumHeight = ui.dp(56)
                addView(bar(ui, 36, 36, OmbRadius.TILE))
                addView(
                    LinearLayout(ui.context).apply {
                        orientation = LinearLayout.VERTICAL
                        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                            marginStart = ui.dp(OmbSpace.M)
                        }
                        addView(bar(ui, 160, 12, 6))
                        addView(bar(ui, 96, 10, 5).apply {
                            (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(8)
                        })
                    },
                )
            }
            pulses.add(row)
            card.addView(row)
        }
        if (ui.animationsEnabled()) {
            val pulse = android.animation.ValueAnimator.ofFloat(0.45f, 0.9f).apply {
                duration = 900
                repeatCount = android.animation.ValueAnimator.INFINITE
                repeatMode = android.animation.ValueAnimator.REVERSE
                addUpdateListener { anim ->
                    val alpha = anim.animatedValue as Float
                    pulses.forEach { it.alpha = alpha }
                }
                start()
            }
            card.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: View) = Unit

                override fun onViewDetachedFromWindow(v: View) {
                    pulse.cancel()
                    card.removeOnAttachStateChangeListener(this)
                }
            })
        }
        return card
    }

    private fun bar(ui: OmbUi, widthDp: Int, heightDp: Int, radiusDp: Int): View = View(ui.context).apply {
        background = ui.rounded(ui.theme.colors.surfaceInset, radiusDp)
        layoutParams = LinearLayout.LayoutParams(ui.dp(widthDp), ui.dp(heightDp))
    }

    // ----------------------------------------------------------- empty/error

    fun empty(
        ui: OmbUi,
        illustration: OmbIllustration,
        title: CharSequence,
        body: CharSequence,
        actionLabel: CharSequence? = null,
        onAction: (() -> Unit)? = null,
    ): View = OmbUiEmptyState(ui).build(illustration, title, body, actionLabel, onAction)

    /**
     * The error state every page uses: the danger illustration, the server's
     * message, and one retry that re-runs the page's loader.
     */
    fun error(ui: OmbUi, title: CharSequence, body: CharSequence, retryLabel: CharSequence, onRetry: () -> Unit): View =
        OmbUiEmptyState(ui).build(OmbIllustration.ERROR, title, body, retryLabel, onRetry)

    // ------------------------------------------------------------- formatting

    /** A named tinted chip used for "ready"/"needs key"/"missing" provider groups. */
    fun chip(ui: OmbUi, label: CharSequence, tone: Tone): TextView = ui.statusPill(label, tone)

    /**
     * A section header with a count or status on the right, drawn as an uppercase
     * label; used where a section has a summary value too.
     */
    fun sectionWithValue(ui: OmbUi, label: CharSequence, value: CharSequence, first: Boolean): LinearLayout =
        LinearLayout(ui.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.XS), ui.dp(if (first) OmbSpace.S else OmbSpace.XXL), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.S))
            addView(ui.sectionLabel(label, firstSection = true).apply { setPadding(0, 0, 0, 0) })
            addView(
                ui.text(value, ui.theme.type.caption, ui.theme.colors.faint).apply {
                    letterSpacing = 0f
                    setPadding(ui.dp(OmbSpace.S), 0, 0, 0)
                },
                LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
            )
        }

    /** A hairline used by page-level compositions outside a card. */
    fun hairline(ui: OmbUi): View = View(ui.context).apply {
        setBackgroundColor(ui.theme.colors.divider)
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ui.context.ombHairlinePx,
        )
    }

    /** A rounded inset surface used for inline explanations. */
    fun insetBox(ui: OmbUi, content: View): FrameLayout = FrameLayout(ui.context).apply {
        background = ui.rounded(ui.theme.colors.surfaceInset, OmbRadius.CONTROL)
        setPadding(ui.dp(OmbSpace.M), ui.dp(OmbSpace.M), ui.dp(OmbSpace.M), ui.dp(OmbSpace.M))
        addView(content)
    }

    /** The one-line explanation under a page-level switch block. */
    fun caption(ui: OmbUi, text: CharSequence): TextView = ui.caption(text)

    /** Wrapping body copy with the card's own 16dp insets (a caption placed inside a card). */
    fun bodyText(ui: OmbUi, text: CharSequence): TextView = ui.text(
        text,
        ui.theme.type.footnote,
        ui.theme.colors.sublabel,
        maxLines = 0,
    ).apply {
        setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        setLineSpacing(ui.dp(2).toFloat(), 1f)
    }

    /** A small monospace token, e.g. the device code the sign-in page shows. */
    fun codeText(ui: OmbUi, value: CharSequence): TextView = ui.text(
        value,
        OmbTextStyle(26f, 600, 0.14f, 2),
        ui.theme.colors.label,
        maxLines = 1,
    ).apply {
        gravity = Gravity.CENTER
        letterSpacing = 0.14f
        setPadding(0, ui.dp(OmbSpace.S), 0, ui.dp(OmbSpace.S))
    }

    /** A switch row without a leading tile, matching the root advanced-mode block. */
    fun toggleRow(ui: OmbUi, title: CharSequence, subtitle: CharSequence?, checked: Boolean, onChange: (Boolean) -> Unit): LinearLayout =
        ui.toggleRow(title, subtitle, leading = null, checked = checked, onCheckedChange = onChange)

    /** Selection chips (segmented control) in the design-system style. */
    fun optionsRow(
        ui: OmbUi,
        title: CharSequence,
        options: List<String>,
        selected: Int,
        onSelect: (Int) -> Unit,
    ): View = ui.optionsRow(title, options = options, selected = selected, onSelect = onSelect, forceFull = false)
}
