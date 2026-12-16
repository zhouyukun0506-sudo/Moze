package com.openmausbot.android.feature.surfaces

import android.content.res.ColorStateList

import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.annotation.StringRes
import com.google.android.material.textfield.TextInputLayout
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbUi
import com.openmausbot.android.OmbUiEmptyState
import com.openmausbot.android.Tone

/**
 * The small view builders the surfaces need on top of OmbUi.
 *
 * The design system intentionally ships only list rows, the scaffold, the sheet
 * and the empty state; it has no button, no multiline text field, no progress
 * bar and no skeleton (reported as missing components in
 * staging-check/surfaces-w3/REPORT.md). Until those exist in OmbUi, these
 * builders draw every control from the same tokens — no literal colours, one
 * 4dp grid, 48dp touch targets — so the surfaces still look like one system.
 */
class SurfacesWidgets(val ui: OmbUi) {

    private val theme get() = ui.theme

    fun dp(value: Int): Int = ui.dp(value)

    fun caption(text: CharSequence): TextView = ui.caption(text)

    fun sectionLabel(text: CharSequence, first: Boolean = false): TextView = ui.sectionLabel(text, first)

    fun divider(): com.google.android.material.divider.MaterialDivider = ui.rowDivider()

    fun card(gapTopDp: Int = 0): OmbM3Components.OmbCardView = ui.card(gapTopDp)

    fun pill(text: CharSequence, tone: Tone): TextView = ui.statusPill(text, tone)

    fun dot(tone: Tone, sizeDp: Int = 8): View = ui.statusDot(tone, sizeDp)

    // ------------------------------------------------------------- page states

    /** A designed skeleton: neutral placeholder rows, no spinner. */
    fun skeletonCard(rows: Int = 3): View {
        val card = ui.card()
        for (index in 0 until rows.coerceAtLeast(1)) {
            if (index > 0) card.addView(ui.rowDivider())
            val row = LinearLayout(ui.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(OmbSpace.L), dp(OmbSpace.L), dp(OmbSpace.L), dp(OmbSpace.L))
                minimumHeight = dp(64)
            }
            row.addView(
                View(ui.context).apply {
                    background = ui.rounded(theme.colors.surfaceInset, OmbRadius.TILE)
                    layoutParams = LinearLayout.LayoutParams(dp(36), dp(36))
                },
            )
            val lines = LinearLayout(ui.context).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                setPadding(dp(OmbSpace.M), 0, 0, 0)
            }
            lines.addView(
                View(ui.context).apply {
                    background = ui.rounded(theme.colors.surfaceInset, 4)
                    layoutParams = LinearLayout.LayoutParams(0, dp(13)).apply {
                        width = (resources.displayMetrics.widthPixels * 0.52f).toInt()
                    }
                },
            )
            lines.addView(
                View(ui.context).apply {
                    background = ui.rounded(theme.colors.surfaceInset, 4)
                    setPadding(0, dp(OmbSpace.S), 0, 0)
                    layoutParams = LinearLayout.LayoutParams(0, dp(10)).apply {
                        width = (resources.displayMetrics.widthPixels * 0.34f).toInt()
                        topMargin = dp(OmbSpace.S)
                    }
                },
            )
            row.addView(lines)
            card.addView(row)
        }
        return card
    }

    /** The skeleton plus the "loading" caption; used while data is in flight. */
    fun loadingPage(loadingLabel: CharSequence, rows: Int = 3): View = LinearLayout(ui.context).apply {
        orientation = LinearLayout.VERTICAL
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        addView(skeletonCard(rows))
        addView(caption(loadingLabel))
    }

    fun errorState(
        title: CharSequence,
        detail: CharSequence,
        actionLabel: CharSequence,
        onAction: () -> Unit,
    ): View = OmbUiEmptyState(ui).build(
        illustration = OmbIllustration.ERROR,
        title = title,
        body = detail,
        actionLabel = actionLabel,
        onAction = onAction,
    )

    fun emptyState(
        illustration: OmbIllustration,
        title: CharSequence,
        body: CharSequence,
        actionLabel: CharSequence? = null,
        onAction: (() -> Unit)? = null,
    ): View = OmbUiEmptyState(ui).build(
        illustration = illustration,
        title = title,
        body = body,
        actionLabel = actionLabel,
        onAction = onAction,
    )

    /** A non-fatal error card shown above fresh data (last refresh failed). */
    fun inlineError(message: CharSequence, retryLabel: CharSequence, onRetry: () -> Unit): View {
        val card = ui.card()
        val column = LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(OmbSpace.L), dp(OmbSpace.M), dp(OmbSpace.L), dp(OmbSpace.M))
        }
        val head = LinearLayout(ui.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        head.addView(ui.icon(com.openmausbot.android.R.drawable.omb_ill_error, theme.colors.danger, 16))
        head.addView(
            ui.text(message, theme.type.footnote, theme.colors.danger, maxLines = 3).apply {
                setPadding(dp(OmbSpace.S), 0, 0, 0)
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            },
        )
        column.addView(head)
        column.addView(
            textButton(retryLabel) { onRetry() }.apply {
                gravity = Gravity.START
                setPadding(0, dp(OmbSpace.S), 0, 0)
            },
        )
        card.addView(column)
        return card
    }

    /** A plain non-retryable error note for forms (danger role, wraps). */
    fun errorNote(message: CharSequence): View {
        val card = ui.card()
        card.addView(
            ui.text(message, theme.type.footnote, theme.colors.danger, maxLines = 4).apply {
                setPadding(dp(OmbSpace.L), dp(OmbSpace.M), dp(OmbSpace.L), dp(OmbSpace.M))
            },
        )
        return card
    }

    /** A multi-select Material 3 filter chip row (weekdays, members). */
    fun multiChips(
        labels: List<CharSequence>,
        selected: Set<Int>,
        onToggle: (Int, Boolean) -> Unit,
    ): View {
        val group = OmbM3Components.chipGroup(ui.context).apply {
            isSingleLine = true
        }
        labels.forEachIndexed { index, label ->
            group.addView(
                OmbM3Components.filterChip(
                    context = ui.context,
                    theme = theme,
                    label = label,
                    checked = index in selected,
                ) { isChecked ->
                    onToggle(index, isChecked)
                },
            )
        }
        return android.widget.HorizontalScrollView(ui.context).apply {
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            addView(group)
        }
    }

    // ---------------------------------------------------------------- controls

    /** Primary filled Material button (48dp tall). */
    fun primaryButton(label: CharSequence, onClick: () -> Unit): TextView = OmbM3Components.button(
        context = ui.context,
        theme = theme,
        label = label,
        tone = OmbButtonTone.FILLED,
        heightDp = 48,
        onClick = onClick,
    ).apply {
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
    }

    /** Outlined Material button (48dp tall). */
    fun outlinedButton(label: CharSequence, onClick: () -> Unit): TextView = OmbM3Components.button(
        context = ui.context,
        theme = theme,
        label = label,
        tone = OmbButtonTone.OUTLINED,
        heightDp = 48,
        onClick = onClick,
    ).apply {
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
    }

    /** A button that takes an equal share of one row (two side by side). */
    fun rowButton(view: TextView): TextView = view.apply {
        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
    }

    fun buttonRow(first: TextView, second: TextView): LinearLayout = LinearLayout(ui.context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        addView(rowButton(first))
        if (second.parent == null) {
            addView(rowButton(second).apply {
                (layoutParams as LinearLayout.LayoutParams).marginStart = dp(OmbSpace.S)
            })
        }
    }

    /** A text-only Material action with a 48dp touch target. */
    fun textButton(label: CharSequence, onClick: () -> Unit): TextView = OmbM3Components.button(
        context = ui.context,
        theme = theme,
        label = label,
        tone = OmbButtonTone.TEXT,
        heightDp = 48,
        onClick = onClick,
    ).apply {
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
    }

    /** Equal-width Material 3 segmented control shared by surface filters. */
    fun filterChips(labels: List<CharSequence>, selected: Int, onSelect: (Int) -> Unit): View {
        val group = com.openmausbot.android.OmbM3Components.segmentedGroup(ui.context, theme)
        val buttons = labels.map { label ->
            com.openmausbot.android.OmbM3Components.segmentButton(ui.context, theme, label, 36)
        }
        buttons.forEach { button ->
            group.addView(
                button,
                LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
            )
        }
        buttons.getOrNull(selected)?.let { group.check(it.id) }
        group.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (!isChecked) return@addOnButtonCheckedListener
            val index = buttons.indexOfFirst { it.id == checkedId }
            if (index >= 0 && index != selected) onSelect(index)
        }
        return group
    }

    /** 40dp Material icon button for sheet/action affordances. */
    fun iconButton(iconRes: Int, description: CharSequence, tint: Int = theme.colors.sublabel, onClick: () -> Unit): View =
        OmbM3Components.iconButton(
            context = ui.context,
            theme = theme,
            iconRes = iconRes,
            contentDescription = description,
            tone = OmbButtonTone.TEXT,
            sizeDp = 40,
            onClick = onClick,
        ).apply { setIconTint(ColorStateList.valueOf(tint)) }

    /** The design-system switch, for a row that opens a page on tap. */
    fun toggle(checked: Boolean, onChange: (Boolean) -> Unit): View =
        OmbM3Components.switch(ui.context, theme, checked, onChange)

    /** A small trailing switch control holder for a [com.openmausbot.android.OmbUi.baseRow]. */
    fun trailingToggle(checked: Boolean, onChange: (Boolean) -> Unit): View = toggle(checked, onChange)

    fun textField(
        hint: CharSequence,
        value: String,
        onChanged: (String) -> Unit,
        keyboardType: Int = InputType.TYPE_CLASS_TEXT,
        maxLength: Int = 0,
        singleLine: Boolean = true,
        lines: Int = 4,
        suffixText: CharSequence? = null,
    ): TextInputLayout = OmbM3Components.textField(
        context = ui.context,
        theme = theme,
        label = hint,
        value = value,
        suffixText = suffixText,
        keyboardType = keyboardType,
        singleLine = singleLine,
        minLines = lines,
        maxLength = maxLength,
        onChanged = onChanged,
    ).layout

    /** A labelled field block: Material floating label plus optional helper text. */
    fun fieldBlock(label: CharSequence, field: View, hint: CharSequence? = null, errorText: CharSequence? = null): LinearLayout =
        LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            setPadding(dp(OmbSpace.L), dp(OmbSpace.M), dp(OmbSpace.L), dp(OmbSpace.M))
            if (field is TextInputLayout) {
                field.hint = label
                if (!hint.isNullOrBlank()) field.helperText = hint
                if (!errorText.isNullOrBlank()) {
                    field.isErrorEnabled = true
                    field.error = errorText
                }
                addView(field)
            } else {
                addView(
                    ui.text(label, theme.type.footnote, theme.colors.sublabel).apply {
                        setPadding(0, 0, 0, dp(6))
                    },
                )
                addView(field)
                if (!hint.isNullOrBlank()) {
                    addView(
                        ui.text(hint, theme.type.caption, theme.colors.faint, maxLines = 3).apply {
                            setPadding(0, dp(6), 0, 0)
                        },
                    )
                }
            }
        }

    /** Material 3 horizontal linear progress indicator (6dp track). */
    fun progressBar(fraction: Float): View =
        OmbM3Components.linearProgress(ui.context, theme, fraction).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(OmbSpace.S) }
        }

    /** A key/value line for detail cards (label left, value right). */
    fun infoRow(label: CharSequence, value: CharSequence, valueTone: Int? = null): LinearLayout =
        LinearLayout(ui.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48)
            setPadding(dp(OmbSpace.L), dp(OmbSpace.S), dp(OmbSpace.L), dp(OmbSpace.S))
            addView(
                ui.text(label, theme.type.body, theme.colors.sublabel).apply {
                    layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                },
            )
            addView(
                ui.text(
                    value,
                    theme.type.body,
                    valueTone ?: theme.colors.label,
                    maxLines = 2,
                ).apply {
                    gravity = Gravity.END
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    )
                },
            )
        }

    /** Material 3 indeterminate progress strip for page-level busy state. */
    fun busyStrip(visible: Boolean): View =
        OmbM3Components.linearProgress(ui.context, theme, fraction = null).apply {
            visibility = if (visible) View.VISIBLE else View.GONE
        }

    fun spacer(heightDp: Int): View = ui.spacer(heightDp)
}
