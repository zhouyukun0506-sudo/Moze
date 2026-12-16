package com.openmausbot.android

import android.animation.ValueAnimator
import android.content.Context
import android.content.ContextWrapper
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.checkbox.MaterialCheckBox
import com.google.android.material.divider.MaterialDivider
import com.google.android.material.shape.MaterialShapeDrawable

/** Leading/title alignment inside a row (FlClash's `ListRowAlignment`). */
enum class RowAlignment { CENTER, START }

/** Inset of one list row; every step comes from the 4dp grid. */
data class OmbRowPadding(
    val startDp: Int = OmbSpace.L,
    val endDp: Int = OmbSpace.L,
    val topDp: Int = OmbSpace.M,
    val bottomDp: Int = OmbSpace.M,
) {
    companion object {
        val DEFAULT = OmbRowPadding()
    }
}

/** Unwraps a context to its Activity; null for application contexts. */
internal fun Context.ombActivity(): android.app.Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is android.app.Activity) return current
        current = current.baseContext
    }
    return null
}

/**
 * The component factory for the OmbUi design system — the Android-View
 * counterpart of FlClash's `lib/ui/list_item.dart` plus the shared primitives
 * the rest of the design system draws with.
 *
 * One row family, built on [baseRow]: every row is `leading + title/subtitle +
 * trailing`, minimum 56dp tall, 16dp horizontal padding, an optional hairline
 * opened by the list owner (see [rowDivider]). Rows never change size when
 * pressed or when a trailing control changes state: ripple and colour only.
 *
 * Use one instance per Activity/page, created with the screen's resolved
 * [OmbTheme]:
 *
 *     val ui = OmbUi(activity, theme)
 *     val row = ui.navigationRow(R.drawable.ic_settings_ai, "AI", "Models and keys") {
 *         openPage("ai")
 *     }
 *
 * The legacy [SettingsUi] stays for pages that have not migrated; both read the
 * same colour values, so the two layers render side by side without a seam.
 */
class OmbUi(
    val context: Context,
    theme: OmbTheme = context.ombTheme,
) {
    var theme: OmbTheme = theme

    private val density: Float = context.resources.displayMetrics.density
    private val hairlinePx: Int = context.ombHairlinePx

    fun dp(value: Int): Int = (value * density).toInt()

    fun animationsEnabled(): Boolean = try {
        ValueAnimator.areAnimatorsEnabled()
    } catch (_: Throwable) {
        true
    }

    // ------------------------------------------------------------- typography

    fun text(
        value: CharSequence,
        style: OmbTextStyle = theme.type.body,
        color: Int = theme.colors.label,
        maxLines: Int = 1,
    ): TextView = TextView(context).apply {
        text = value
        style.apply(this)
        setTextColor(color)
        if (maxLines > 0) {
            this.maxLines = maxLines
            ellipsize = TextUtils.TruncateAt.END
        }
    }

    /** Uppercase section label that sits above a grouped card. */
    fun sectionLabel(value: CharSequence, firstSection: Boolean = false): TextView =
        text(value.toString().uppercase(java.util.Locale.getDefault()), theme.type.caption, theme.colors.faint).apply {
            letterSpacing = 0.08f
            setPadding(
                dp(OmbSpace.XS),
                dp(if (firstSection) OmbSpace.S else OmbSpace.XXL),
                dp(OmbSpace.XS),
                dp(OmbSpace.S),
            )
        }

    /** Small helper copy under a card (wraps; never ellipsised). */
    fun caption(value: CharSequence): TextView = text(value, theme.type.caption, theme.colors.faint, maxLines = 0).apply {
        letterSpacing = 0f
        setLineSpacing(dp(2).toFloat(), 1f)
        setPadding(dp(OmbSpace.XS), dp(OmbSpace.S), dp(OmbSpace.XS), 0)
    }

    fun spacer(heightDp: Int): View = View(context).apply {
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(heightDp))
    }

    // ------------------------------------------------------------------ shapes

    fun rounded(fill: Int, radiusDp: Int, stroke: Int = 0): MaterialShapeDrawable =
        OmbM3Components.surface(
            context = context,
            color = fill,
            radiusDp = radiusDp,
            strokeColor = if (stroke == 0) Color.TRANSPARENT else stroke,
            strokeWidthDp = 1,
        )

    /** Ripple-only pressed state: no size/translation change, so no layout shift. */
    fun ripple(radiusDp: Int, content: android.graphics.drawable.Drawable? = null): RippleDrawable {
        val mask = GradientDrawable().apply {
            cornerRadius = dp(radiusDp).toFloat()
            setColor(Color.WHITE)
        }
        return RippleDrawable(ColorStateList.valueOf(theme.colors.pressRipple), content, mask)
    }

    /** Circular ripple for 40dp icon buttons in a scaffold bar. */
    fun rippleCircle(): RippleDrawable = ripple(40)

    /** A grouped Material 3 card: 16dp radius, hairline edge; rows own their own padding. */
    fun card(gapTopDp: Int = 0): OmbM3Components.OmbCardView =
        OmbM3Components.card(context, theme, gapTopDp)

    /** Material hairline separator between two rows of one card, inset to the text column. */
    fun rowDivider(
        insetStartDp: Int = OmbSpace.L,
        insetEndDp: Int = OmbSpace.L,
    ): MaterialDivider = OmbM3Components.divider(context, theme, insetStartDp, insetEndDp)

    // ------------------------------------------------------------------- glyphs

    fun icon(drawableRes: Int, tint: Int = theme.colors.sublabel, sizeDp: Int = 20): ImageView =
        ImageView(context).apply {
            setImageResource(drawableRes)
            imageTintList = ColorStateList.valueOf(tint)
            scaleType = ImageView.ScaleType.FIT_CENTER
            layoutParams = LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp))
        }

    /** A 36dp rounded tile that holds one 20dp line icon (leading of a row). */
    fun iconTile(drawableRes: Int, tint: Int = theme.colors.sublabel): FrameLayout = FrameLayout(context).apply {
        background = rounded(theme.colors.iconTile, OmbRadius.TILE)
        layoutParams = LinearLayout.LayoutParams(dp(36), dp(36))
        addView(
            icon(drawableRes, tint).apply {
                layoutParams = FrameLayout.LayoutParams(
                    dp(20),
                    dp(20),
                    Gravity.CENTER,
                )
            },
        )
    }

    /** Coloured workspace square with initials, same 36dp box as [iconTile]. */
    fun identityTile(initials: String, colorName: String?): TextView = TextView(context).apply {
        text = initials
        setTextColor(Color.WHITE)
        textSize = 13f
        typeface = theme.type.caption.typeface()
        includeFontPadding = false
        gravity = Gravity.CENTER
        background = GradientDrawable().apply {
            cornerRadius = dp(OmbRadius.TILE).toFloat()
            setColor(identityColors[colorName] ?: Color.rgb(55, 127, 230))
        }
        layoutParams = LinearLayout.LayoutParams(dp(36), dp(36))
    }

    /** Circular account avatar placeholder. */
    fun personTile(glyph: String = "?"): TextView = TextView(context).apply {
        text = glyph
        setTextColor(theme.colors.sublabel)
        textSize = 14f
        typeface = theme.type.subheadline.typeface()
        includeFontPadding = false
        gravity = Gravity.CENTER
        background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(theme.colors.iconTile)
        }
        layoutParams = LinearLayout.LayoutParams(dp(36), dp(36))
    }

    /** The app's own launcher icon as a row leading. */
    fun appTile(): ImageView = ImageView(context).apply {
        runCatching { setImageResource(R.mipmap.ic_launcher) }
        scaleType = ImageView.ScaleType.FIT_CENTER
        layoutParams = LinearLayout.LayoutParams(dp(36), dp(36))
    }

    fun chevron(): ImageView = icon(R.drawable.ic_settings_chevron, theme.colors.chevron, 20)

    /** Tinted status pill ("Ready", "Needs setup"). */
    fun statusPill(value: CharSequence, tone: Tone): TextView = TextView(context).apply {
        text = value
        setTextColor(theme.toneColor(tone))
        textSize = 11.5f
        typeface = theme.type.caption.typeface()
        includeFontPadding = false
        background = rounded(theme.withAlpha(theme.toneColor(tone), if (theme.dark) 0.16f else 0.12f), OmbRadius.PILL)
        setPadding(dp(OmbSpace.S), dp(3), dp(OmbSpace.S), dp(3))
        gravity = Gravity.CENTER
    }

    /** Small round status dot. */
    fun statusDot(tone: Tone, sizeDp: Int = 8): View = View(context).apply {
        background = rounded(theme.toneColor(tone), sizeDp / 2 + 1)
        layoutParams = LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp)).apply {
            gravity = Gravity.CENTER_VERTICAL
            marginEnd = dp(OmbSpace.S)
        }
    }

    private val identityColors = mapOf(
        "blue" to Color.rgb(55, 127, 230),
        "green" to Color.rgb(0, 153, 87),
        "amber" to Color.rgb(217, 148, 43),
        "rose" to Color.rgb(214, 96, 132),
        "violet" to Color.rgb(141, 105, 206),
        "slate" to Color.rgb(100, 116, 139),
    )

    // ------------------------------------------------------------ the row base

    /**
     * The single row primitive every specialised row builds on (FlClash's
     * `ListItem<T>`): `leading + (title / subtitle) + trailing`.
     *
     * Geometry is fixed by tokens: 56dp minimum tile height, 16dp horizontal
     * padding, 12dp vertical minimum padding, 12dp gap after the leading. The
     * pressed state is a ripple on a 12dp control-radius mask — the row itself
     * never moves or resizes.
     *
     * The resulting view's child order is preserved deliberately:
     * `0 = leading`, `1 = title column`, `2 = trailing`, so a page can patch a
     * live subtitle without rebuilding (see SettingsActivity.updateRootSubtitle).
     */
    fun baseRow(
        title: CharSequence,
        subtitle: CharSequence? = null,
        leading: View? = null,
        trailing: View? = null,
        onClick: (() -> Unit)? = null,
        alignment: RowAlignment = RowAlignment.CENTER,
        padding: OmbRowPadding = OmbRowPadding.DEFAULT,
        minTileHeightDp: Int = 56,
        horizontalTitleGapDp: Int = OmbSpace.M,
        trailingWeight: Float = 0f,
        titleStyle: OmbTextStyle = theme.type.subheadline,
        titleColor: Int = theme.colors.label,
        subtitleColor: Int = theme.colors.sublabel,
    ): LinearLayout {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = if (alignment == RowAlignment.CENTER) Gravity.CENTER_VERTICAL else Gravity.TOP
            setPadding(dp(padding.startDp), dp(padding.topDp), dp(padding.endDp), dp(padding.bottomDp))
            minimumHeight = dp(minTileHeightDp)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        if (leading != null) row.addView(leading)

        val titleColumn = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = if (alignment == RowAlignment.CENTER) Gravity.CENTER_VERTICAL else Gravity.TOP
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                if (leading != null) marginStart = dp(horizontalTitleGapDp)
            }
        }
        titleColumn.addView(
            text(title, titleStyle, titleColor, maxLines = 1).apply {
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            },
        )
        if (!subtitle.isNullOrBlank()) {
            titleColumn.addView(
                text(subtitle, theme.type.footnote, subtitleColor, maxLines = 2).apply {
                    setPadding(0, dp(2), 0, 0)
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    )
                },
            )
        }
        row.addView(titleColumn)

        if (trailing != null) {
            val lp = LinearLayout.LayoutParams(
                if (trailingWeight > 0f) 0 else ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                trailingWeight,
            )
            lp.gravity = Gravity.CENTER_VERTICAL
            lp.marginStart = dp(OmbSpace.M)
            row.addView(trailing, lp)
        }

        if (onClick != null) {
            row.background = ripple(OmbRadius.CONTROL)
            row.isClickable = true
            row.isFocusable = true
            OmbM3Components.installFocusRing(row, theme, OmbRadius.CONTROL)
            row.setOnClickListener { onClick() }
        }
        return row
    }

    // --------------------------------------------------------- specialised rows

    /**
     * A navigable row with a leading 36dp icon tile and a chevron
     * (the FlClash `ListItem` used for every "go deeper" entry).
     */
    fun navigationRow(
        icon: Int,
        title: CharSequence,
        subtitle: CharSequence? = null,
        trailing: View? = null,
        minTileHeightDp: Int = 56,
        onClick: (() -> Unit)? = null,
    ): LinearLayout = navigationRowLeading(
        leading = iconTile(icon),
        title = title,
        subtitle = subtitle,
        trailing = trailing,
        minTileHeightDp = minTileHeightDp,
        onClick = onClick,
    )

    /** [navigationRow] with a caller-built leading (identity tile, avatar, app icon). */
    fun navigationRowLeading(
        leading: View?,
        title: CharSequence,
        subtitle: CharSequence? = null,
        trailing: View? = null,
        minTileHeightDp: Int = 56,
        onClick: (() -> Unit)? = null,
    ): LinearLayout = baseRow(
        title = title,
        subtitle = subtitle,
        leading = leading,
        trailing = trailing ?: chevron(),
        minTileHeightDp = minTileHeightDp,
        onClick = onClick,
    )

    /**
     * A pure navigation row with no trailing chevron: the row itself is the
     * action. Used by the scaffold's "section link" rows and the gallery.
     */
    fun linkRow(
        title: CharSequence,
        subtitle: CharSequence? = null,
        leading: View? = null,
        trailing: View? = null,
        onClick: (() -> Unit)? = null,
    ): LinearLayout = baseRow(
        title = title,
        subtitle = subtitle,
        leading = leading,
        trailing = trailing,
        onClick = onClick,
    )

    /** A row whose trailing control is a switch; tapping anywhere on the row toggles it. */
    fun toggleRow(
        title: CharSequence,
        subtitle: CharSequence? = null,
        leading: View? = null,
        checked: Boolean,
        onCheckedChange: (Boolean) -> Unit,
    ): LinearLayout {
        val toggle = OmbM3Components.switch(context, theme, checked, onCheckedChange)
        return baseRow(
            title = title,
            subtitle = subtitle,
            leading = leading,
            trailing = toggle,
            onClick = { toggle.toggle() },
        )
    }

    /** A row whose trailing control is a checkbox; tapping anywhere toggles it. */
    fun checkboxRow(
        title: CharSequence,
        subtitle: CharSequence? = null,
        leading: View? = null,
        checked: Boolean,
        onCheckedChange: (Boolean) -> Unit,
    ): LinearLayout {
        val box = OmbCheckboxView(this, checked, onCheckedChange)
        return baseRow(
            title = title,
            subtitle = subtitle,
            leading = leading,
            trailing = box,
            onClick = { box.toggle() },
        )
    }

    /** A row of mutually exclusive M3 segments; [forceFull] stacks them below the title. */
    fun optionsRow(
        title: CharSequence,
        subtitle: CharSequence? = null,
        options: List<String>,
        selected: Int,
        onSelect: (Int) -> Unit,
        forceFull: Boolean = false,
        enabled: Boolean = true,
    ): View {
        var current = selected.coerceIn(0, (options.size - 1).coerceAtLeast(0))
        val chips = ArrayList<com.google.android.material.button.MaterialButton>()
        val chipRow = OmbM3Components.segmentedGroup(context, theme).apply {
            alpha = if (enabled) 1f else 0.45f
            isEnabled = enabled
        }
        options.forEachIndexed { index, option ->
            val chip = OmbM3Components.segmentButton(context, theme, option, heightDp = 36).apply {
                isEnabled = enabled
                contentDescription = option
            }
            chipRow.addView(chip, LinearLayout.LayoutParams(
                if (forceFull || options.size > 2) 0 else ViewGroup.LayoutParams.WRAP_CONTENT,
                dp(36),
                if (forceFull || options.size > 2) 1f else 0f,
            ))
            chips.add(chip)
        }
        chips.getOrNull(current)?.let { chipRow.check(it.id) }
        chipRow.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (!isChecked) return@addOnButtonCheckedListener
            val index = chips.indexOfFirst { it.id == checkedId }
            if (index >= 0 && current != index) {
                current = index
                onSelect(index)
            }
        }
        val stacked = forceFull || options.size > 2
        return if (!stacked) {
            baseRow(title, subtitle, trailing = chipRow, minTileHeightDp = 56)
        } else {
            LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
                addView(baseRow(title, subtitle, minTileHeightDp = 48, padding = OmbRowPadding(bottomDp = 0)))
                chipRow.setPadding(dp(OmbSpace.L), dp(OmbSpace.XS), dp(OmbSpace.L), dp(OmbSpace.M))
                chipRow.layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    dp(44),
                )
                addView(chipRow)
            }
        }
    }

    /**
     * A single-choice row (FlClash's select item): the current value plus a
     * chevron; tapping opens a bottom-sheet list. `sectionStarts` marks indexes
     * that should start a new visual section in that list (a hairline above).
     */
    fun selectRow(
        title: CharSequence,
        subtitle: CharSequence? = null,
        leading: View? = null,
        options: List<String>,
        selected: Int,
        onSelect: (Int) -> Unit,
        sectionStarts: List<Int> = emptyList(),
    ): LinearLayout {
        var current = selected.coerceIn(0, (options.size - 1).coerceAtLeast(0))
        val valueView = text(
            options.getOrElse(current) { "" },
            theme.type.footnote,
            theme.colors.sublabel,
            maxLines = 1,
        )
        val trailing = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(valueView)
            addView(chevron().apply {
                layoutParams = (layoutParams as LinearLayout.LayoutParams).apply {
                    marginStart = dp(OmbSpace.S)
                }
            })
        }
        val row = baseRow(title, subtitle, leading, trailing)
        row.isClickable = true
        row.isFocusable = true
        row.background = ripple(OmbRadius.CONTROL)
        row.setOnClickListener {
            val activity = context.ombActivity() ?: return@setOnClickListener
            OmbSheet.show(
                activity,
                theme,
                OmbSheetConfig(title = title.toString(), detent = OmbSheetDetent.FULL),
            ) { controller ->
                val column = LinearLayout(context).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(OmbSpace.S), dp(OmbSpace.XS), dp(OmbSpace.S), dp(OmbSpace.XXL))
                }
                val card = card()
                options.forEachIndexed { index, option ->
                    if (index > 0) {
                        if (sectionStarts.contains(index)) {
                            card.addView(rowDivider(insetStartDp = 0, insetEndDp = 0))
                        } else {
                            card.addView(rowDivider())
                        }
                    }
                    val check = if (index == current) {
                        icon(R.drawable.ic_check, theme.colors.accentText, 18)
                    } else {
                        null
                    }
                    card.addView(
                        baseRow(
                            title = option,
                            subtitle = null,
                            trailing = check,
                            onClick = {
                                current = index
                                valueView.text = option
                                onSelect(index)
                                controller.close()
                            },
                        ),
                    )
                }
                column.addView(card)
                column
            }
        }
        return row
    }

    /**
     * A labelled text field row (FlClash's textfield item): title on the left,
     * an inset field on the right, optional suffix, clear/reset affordance and
     * inline validation in the danger role.
     */
    /**
     * A labelled text field row (FlClash's textfield item): Material 3
     * TextInputLayout + TextInputEditText owning floating label, focus,
     * suffix, reset/clear action and inline error in one widget.
     */
    fun textFieldRow(
        title: CharSequence,
        value: String,
        suffixText: CharSequence? = null,
        onChanged: (String) -> Unit,
        validator: ((String) -> String?)? = null,
        maxLength: Int = 0,
        keyboardType: Int = InputType.TYPE_CLASS_TEXT,
        resetValue: String? = null,
    ): LinearLayout {
        val tf = OmbM3Components.textField(
            context = context,
            theme = theme,
            label = title,
            value = value,
            suffixText = suffixText,
            keyboardType = keyboardType,
            singleLine = true,
            maxLength = maxLength,
            clearable = resetValue == null,
            validator = validator,
            onChanged = onChanged,
        )
        val container = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            setPadding(dp(OmbSpace.L), dp(OmbSpace.M), dp(OmbSpace.L), dp(OmbSpace.M))
        }
        tf.layout.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        container.addView(tf.layout)
        if (resetValue != null) {
            container.addView(
                OmbM3Components.button(
                    context = context,
                    theme = theme,
                    label = "Reset",
                    tone = OmbButtonTone.TEXT,
                    heightDp = 40,
                ) {
                    tf.editText.setText(resetValue)
                    tf.editText.setSelection(resetValue.length)
                }.apply {
                    layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply { marginStart = dp(OmbSpace.XS) }
                },
            )
        }
        return container
    }
}

// ------------------------------------------------------------- checkbox control

/** The design-system checkbox: a 22dp rounded box that fills with the accent. */
internal class OmbCheckboxView(
    private val ui: OmbUi,
    checked: Boolean,
    onChange: (Boolean) -> Unit,
) : MaterialCheckBox(ui.context) {

    init {
        setUseMaterialThemeColors(false)
        val checkedState = intArrayOf(android.R.attr.state_checked)
        val uncheckedState = intArrayOf(-android.R.attr.state_checked)
        buttonTintList = ColorStateList(
            arrayOf(checkedState, uncheckedState),
            intArrayOf(ui.theme.colors.accent, ui.theme.colors.chevron),
        )
        layoutParams = LinearLayout.LayoutParams(ui.dp(48), ui.dp(48))
        minimumWidth = ui.dp(48)
        minimumHeight = ui.dp(48)
        isFocusable = true
        contentDescription = if (checked) "Checked" else "Not checked"
        isChecked = checked
        setOnCheckedChangeListener { _, value ->
            contentDescription = if (value) "Checked" else "Not checked"
            onChange(value)
        }
    }
}
