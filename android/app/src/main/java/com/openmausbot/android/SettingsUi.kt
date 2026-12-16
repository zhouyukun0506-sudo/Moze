package com.openmausbot.android

import android.animation.ValueAnimator
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.google.android.material.shape.MaterialShapeDrawable
import com.google.android.material.switchmaterial.SwitchMaterial
import java.util.Locale

/** Semantic colour used by a status dot or pill. */
enum class Tone { NEUTRAL, ACCENT, SUCCESS, WARNING, DANGER }

/** Visual weight of a button. */
enum class ButtonStyle { FILLED, OUTLINED, TEXT }

/**
 * The native Settings component layer.
 *
 * Pages never set a colour, text size or radius directly: they ask this class
 * for a component and it draws with [SettingsTheme] tokens. That keeps every
 * page on the same 4dp grid, the same 16dp card radius, the same 56dp row, the
 * same 20dp line-icon size and the same press/enter motion.
 *
 * The theme is mutable so the shell can switch the whole surface between the
 * ink and daylight palettes when the web skin changes, without recreating the
 * activity (and losing the open page).
 */
class SettingsUi(val context: Context) {

    var theme: SettingsTheme = SettingsTheme.dark()
        private set

    /** The density-independent pixel size of one dp. */
    fun dp(value: Int): Int = (value * context.resources.displayMetrics.density).toInt()

    private val hairlinePx: Int = (context.resources.displayMetrics.density * 0.5f).toInt().coerceAtLeast(1)

    fun setTheme(next: SettingsTheme) {
        theme = next
    }

    /** True unless the OS/user disabled animations (reduced-motion). */
    fun animationsEnabled(): Boolean = try {
        ValueAnimator.areAnimatorsEnabled()
    } catch (_: Throwable) {
        true
    }

    // ---------------------------------------------------------------- typography

    private fun face(weight: Int): Typeface = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        Typeface.create(Typeface.SANS_SERIF, weight, false)
    } else {
        Typeface.create(Typeface.SANS_SERIF, if (weight >= 600) Typeface.BOLD else Typeface.NORMAL)
    }

    fun text(value: String, sizeSp: Float, color: Int, weight: Int = 400, letterSpacing: Float = 0f): TextView =
        TextView(context).apply {
            text = value
            setTextColor(color)
            textSize = sizeSp
            typeface = face(weight)
            this.letterSpacing = letterSpacing
            includeFontPadding = false
        }

    /** Top-bar screen title: 22sp semibold. */
    fun title(value: String): TextView = text(value, SettingsTheme.Type.title, theme.label, 600).apply {
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        gravity = Gravity.CENTER_VERTICAL
    }

    /** Uppercase 11sp letterspaced section label above a card. */
    fun section(value: String): TextView = text(
        value.uppercase(Locale.getDefault()),
        SettingsTheme.Type.section,
        theme.faint,
        600,
        SettingsTheme.Type.sectionTracking,
    ).apply {
        setPadding(dp(SettingsTheme.Space.xs), dp(SettingsTheme.Space.sectionTop), dp(SettingsTheme.Space.xs), dp(SettingsTheme.Space.s))
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
    }

    /** A section label that sits as the first thing on a page (no extra top gap). */
    fun firstSection(value: String): TextView = section(value).apply {
        setPadding(dp(SettingsTheme.Space.xs), dp(SettingsTheme.Space.s), dp(SettingsTheme.Space.xs), dp(SettingsTheme.Space.s))
    }

    /** Row title: 16sp medium. */
    fun rowTitle(value: String): TextView = text(value, SettingsTheme.Type.rowTitle, theme.label, 500).apply {
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
    }

    /** Row subtitle / caption: 13sp regular. */
    fun rowSubtitle(value: String): TextView = text(value, SettingsTheme.Type.subtitle, theme.sublabel, 400).apply {
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        setPadding(0, dp(2), 0, 0)
    }

    /** Body copy inside a card: 14sp regular, wrapping. */
    fun body(value: String): TextView = text(value, SettingsTheme.Type.body, theme.sublabel, 400).apply {
        setLineSpacing(dp(2).toFloat(), 1f)
    }

    /** Helper copy below a card: 12.5sp faint. */
    fun caption(value: String): TextView = text(value, SettingsTheme.Type.caption, theme.faint, 400).apply {
        setLineSpacing(dp(2).toFloat(), 1f)
        setPadding(dp(SettingsTheme.Space.xs), dp(SettingsTheme.Space.s), dp(SettingsTheme.Space.xs), 0)
    }

    /** Raw diagnostics / masked values: 12sp mono, selectable. */
    fun mono(value: String): TextView = text(value, SettingsTheme.Type.mono, theme.sublabel, 400).apply {
        typeface = Typeface.MONOSPACE
        setLineSpacing(dp(2).toFloat(), 1f)
        setTextIsSelectable(true)
    }

    /** Inline error text: 12.5sp in the danger role. */
    fun error(value: String): TextView = text(value, SettingsTheme.Type.caption, theme.danger, 400)

    fun spacer(heightDp: Int): View = View(context).apply {
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(heightDp))
    }

    // ------------------------------------------------------------------- colours

    fun toneColor(tone: Tone): Int = when (tone) {
        Tone.SUCCESS -> theme.success
        Tone.WARNING -> theme.warning
        Tone.DANGER -> theme.danger
        Tone.ACCENT -> theme.accentText
        Tone.NEUTRAL -> theme.sublabel
    }

    private fun toneSoft(tone: Tone): Int = withAlpha(toneColor(tone), if (theme.dark) 0.16f else 0.12f)

    private fun withAlpha(color: Int, alpha: Float): Int = Color.argb(
        (alpha.coerceIn(0f, 1f) * 255).toInt(),
        Color.red(color),
        Color.green(color),
        Color.blue(color),
    )

    // -------------------------------------------------------------------- shapes

    fun rounded(fill: Int, radiusDp: Int, stroke: Int = 0): MaterialShapeDrawable =
        OmbM3Components.surface(
            context = context,
            color = fill,
            radiusDp = radiusDp,
            strokeColor = if (stroke == 0) Color.TRANSPARENT else stroke,
        )

    private fun ripple(radiusDp: Int, content: Drawable? = null): RippleDrawable {
        val mask = GradientDrawable().apply {
            cornerRadius = dp(radiusDp).toFloat()
            setColor(Color.WHITE)
        }
        val host = content ?: GradientDrawable().apply {
            cornerRadius = dp(radiusDp).toFloat()
            setColor(Color.TRANSPARENT)
        }
        return RippleDrawable(ColorStateList.valueOf(theme.pressRipple), host, mask)
    }

    /** Same as [ripple] but the pressed state is clipped by the card outline. */
    private fun rowPress(radiusDp: Int = 0): RippleDrawable = ripple(radiusDp)

    /** Circular pressed state for the 40dp top-bar icon buttons. */
    fun rippleCircle(): RippleDrawable = ripple(SettingsTheme.Dimen.touch)

    /** A grouped settings card: 16dp radius, hairline edge, rows own their padding. */
    fun card(gapTopDp: Int = 0): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        background = rounded(theme.surface, SettingsTheme.Radius.card, theme.hairline)
        clipToOutline = true
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = dp(gapTopDp) }
    }

    /** Hairline row separator, inset to the row text column. */
    fun divider(insetStartDp: Int = SettingsTheme.Space.l, insetEndDp: Int = SettingsTheme.Space.l): View =
        View(context).apply {
            setBackgroundColor(theme.divider)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                hairlinePx,
            ).apply {
                marginStart = dp(insetStartDp)
                marginEnd = dp(insetEndDp)
            }
        }

    // --------------------------------------------------------------- row pieces

    /** A 20dp line icon, tinted for a row. */
    fun icon(drawable: Int, tint: Int = theme.sublabel): ImageView = ImageView(context).apply {
        setImageResource(drawable)
        imageTintList = ColorStateList.valueOf(tint)
        scaleType = ImageView.ScaleType.FIT_CENTER
        layoutParams = LinearLayout.LayoutParams(dp(SettingsTheme.Dimen.icon), dp(SettingsTheme.Dimen.icon))
    }

    /** A 36dp rounded tile that holds one 20dp line icon. */
    fun iconTile(drawable: Int, tint: Int = theme.sublabel): FrameLayout = FrameLayout(context).apply {
        background = rounded(theme.iconTile, SettingsTheme.Radius.tile)
        layoutParams = LinearLayout.LayoutParams(
            dp(SettingsTheme.Dimen.tile),
            dp(SettingsTheme.Dimen.tile),
        ).apply { marginEnd = dp(SettingsTheme.Space.m) }
        addView(
            icon(drawable, tint).apply {
                layoutParams = FrameLayout.LayoutParams(
                    dp(SettingsTheme.Dimen.icon),
                    dp(SettingsTheme.Dimen.icon),
                    Gravity.CENTER,
                )
            },
        )
    }

    fun chevron(): ImageView = ImageView(context).apply {
        setImageResource(R.drawable.ic_settings_chevron)
        imageTintList = ColorStateList.valueOf(theme.chevron)
        scaleType = ImageView.ScaleType.FIT_CENTER
        layoutParams = LinearLayout.LayoutParams(
            dp(SettingsTheme.Dimen.icon),
            dp(SettingsTheme.Dimen.icon),
        ).apply { marginStart = dp(SettingsTheme.Space.s) }
    }

    /** Small round status dot. */
    fun statusDot(tone: Tone, sizeDp: Int = 8): View = TextView(context).apply {
        text = ""
        includeFontPadding = false
        background = rounded(toneColor(tone), sizeDp / 2 + 1)
        layoutParams = LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp)).apply {
            gravity = Gravity.CENTER_VERTICAL
            marginEnd = dp(SettingsTheme.Space.s)
        }
    }

    /** Tinted status pill ("Ready", "Needs API key"). */
    fun statusPill(value: String, tone: Tone): TextView = TextView(context).apply {
        text = value
        setTextColor(toneColor(tone))
        textSize = 11.5f
        typeface = face(600)
        includeFontPadding = false
        background = rounded(toneSoft(tone), SettingsTheme.Radius.pill)
        setPadding(dp(SettingsTheme.Space.s), dp(3), dp(SettingsTheme.Space.s), dp(3))
        gravity = Gravity.CENTER
    }

    /** Coloured workspace square with initials, the same 36dp box as [iconTile]. */
    fun identityTile(initials: String, colorName: String?): TextView = TextView(context).apply {
        text = initials
        setTextColor(Color.WHITE)
        textSize = 13f
        typeface = face(600)
        includeFontPadding = false
        gravity = Gravity.CENTER
        background = GradientDrawable().apply {
            cornerRadius = dp(SettingsTheme.Radius.tile).toFloat()
            setColor(identityColors[colorName] ?: Color.rgb(55, 127, 230))
        }
        layoutParams = LinearLayout.LayoutParams(
            dp(SettingsTheme.Dimen.tile),
            dp(SettingsTheme.Dimen.tile),
        ).apply { marginEnd = dp(SettingsTheme.Space.m) }
    }

    /** The circular "?" avatar the signed-out account row shows. */
    fun personTile(glyph: String = "?"): TextView = TextView(context).apply {
        text = glyph
        setTextColor(theme.sublabel)
        textSize = 14f
        typeface = face(600)
        includeFontPadding = false
        gravity = Gravity.CENTER
        background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(theme.iconTile)
        }
        layoutParams = LinearLayout.LayoutParams(
            dp(SettingsTheme.Dimen.tile),
            dp(SettingsTheme.Dimen.tile),
        ).apply { marginEnd = dp(SettingsTheme.Space.m) }
    }

    fun appTile(): ImageView = ImageView(context).apply {
        runCatching { setImageResource(R.mipmap.ic_launcher) }
        scaleType = ImageView.ScaleType.FIT_CENTER
        layoutParams = LinearLayout.LayoutParams(
            dp(SettingsTheme.Dimen.tile),
            dp(SettingsTheme.Dimen.tile),
        ).apply { marginEnd = dp(SettingsTheme.Space.m) }
    }

    /** A row title + optional subtitle column, weighted to fill the middle. */
    private fun titleColumn(title: String, subtitle: String?, subtitleView: TextView? = null): LinearLayout =
        LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            addView(rowTitle(title))
            if (!subtitle.isNullOrBlank()) {
                addView(subtitleView ?: rowSubtitle(subtitle))
            }
        }

    /** One navigable row: leading tile, 16sp title, optional 13sp subtitle, chevron. */
    fun navRow(
        leading: View?,
        title: String,
        subtitle: String?,
        minHeightDp: Int = SettingsTheme.Dimen.rowMin,
        onClick: (() -> Unit)?,
    ): LinearLayout = rowShell(minHeightDp, onClick).apply {
        if (leading != null) addView(leading)
        addView(titleColumn(title, subtitle))
        addView(chevron())
    }

    /**
     * A navigable row whose second line is a status: coloured dot + human text.
     * This is the provider row shape on the AI page (no raw error strings here).
     */
    fun statusNavRow(
        leading: View?,
        title: String,
        status: String,
        tone: Tone,
        minHeightDp: Int = SettingsTheme.Dimen.rowMin,
        onClick: (() -> Unit)?,
    ): LinearLayout = rowShell(minHeightDp, onClick).apply {
        if (leading != null) addView(leading)
        addView(
            LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                addView(rowTitle(title))
                addView(
                    LinearLayout(context).apply {
                        orientation = LinearLayout.HORIZONTAL
                        gravity = Gravity.CENTER_VERTICAL
                        setPadding(0, dp(2), 0, 0)
                        addView(statusDot(tone, 7))
                        addView(rowSubtitle(status).apply { setPadding(0, 0, 0, 0) })
                    },
                )
            },
        )
        addView(chevron())
    }

    /** A plain row without chevron: leading tile, title, optional subtitle, trailing view. */
    fun plainRow(
        leading: View?,
        title: String,
        subtitle: String?,
        trailing: View?,
        onClick: (() -> Unit)?,
        minHeightDp: Int = SettingsTheme.Dimen.rowMin,
    ): LinearLayout = rowShell(minHeightDp, onClick).apply {
        if (leading != null) addView(leading)
        addView(titleColumn(title, subtitle))
        if (trailing != null) addView(trailing)
    }

    private fun rowShell(minHeightDp: Int, onClick: (() -> Unit)?): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.m),
            dp(SettingsTheme.Space.m),
            dp(SettingsTheme.Space.m),
        )
        minimumHeight = dp(minHeightDp)
        if (onClick != null) {
            background = rowPress()
            isClickable = true
            isFocusable = true
            setOnClickListener { onClick() }
        }
    }

    /** Label + switch row. */
    fun switchRow(title: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit): LinearLayout {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(
                dp(SettingsTheme.Space.l),
                dp(SettingsTheme.Space.m),
                dp(SettingsTheme.Space.l),
                dp(SettingsTheme.Space.m),
            )
            minimumHeight = dp(SettingsTheme.Dimen.rowMin)
            isClickable = true
            background = rowPress()
        }
        row.addView(
            LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                addView(rowTitle(title))
                if (!subtitle.isNullOrBlank()) {
                    addView(
                        text(subtitle, SettingsTheme.Type.subtitle, theme.sublabel, 400).apply {
                            setLineSpacing(dp(2).toFloat(), 1f)
                            maxLines = 3
                            setPadding(0, dp(2), dp(SettingsTheme.Space.s), 0)
                        },
                    )
                }
            },
        )
        val toggle = ToggleView(this, checked) { value -> onChange(value) }
        row.addView(toggle)
        row.setOnClickListener { toggle.toggle() }
        return row
    }

    /** A row whose trailing affordance is a small accent text button ("Add", "Replace"). */
    fun actionRow(
        leading: View?,
        title: String,
        subtitle: String?,
        action: String,
        onClick: () -> Unit,
    ): LinearLayout = plainRow(leading, title, subtitle, rowAction(action, onClick), onClick)

    /** Small accent text affordance used inside rows. */
    fun rowAction(label: String, onClick: (() -> Unit)? = null): TextView = TextView(context).apply {
        text = label
        setTextColor(theme.accentText)
        textSize = SettingsTheme.Type.subtitle
        typeface = face(600)
        includeFontPadding = false
        gravity = Gravity.CENTER
        setPadding(dp(SettingsTheme.Space.s), dp(SettingsTheme.Space.xs), dp(SettingsTheme.Space.s), dp(SettingsTheme.Space.xs))
        minimumHeight = dp(32)
        background = ripple(SettingsTheme.Radius.control)
        isClickable = onClick != null
        if (onClick != null) setOnClickListener { onClick() }
    }

    // ------------------------------------------------------------------ controls

    /** Responsive single-selection Material 3 segments. */
    fun segmented(options: List<String>, selected: Int, onSelect: (Int) -> Unit): View {
        val m3Theme = OmbTheme.forDark(theme.dark)
        return OmbM3Components.segmentedGroup(context, m3Theme).apply {
            val segments = options.map { option ->
                OmbM3Components.segmentButton(context, m3Theme, option, heightDp = 44).also { segment ->
                    addView(segment, LinearLayout.LayoutParams(0, dp(44), 1f))
                }
            }
            segments.getOrNull(selected.coerceIn(0, (segments.size - 1).coerceAtLeast(0)))?.let { check(it.id) }
            addOnButtonCheckedListener { group, checkedId, isChecked ->
                if (isChecked) onSelect(group.indexOfChild(group.findViewById(checkedId)))
            }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
    }

    /** Full-width Material 3 filled, outlined or text button. */
    fun button(
        label: String,
        style: ButtonStyle = ButtonStyle.FILLED,
        onClick: () -> Unit,
    ): TextView {
        val ombTheme = OmbTheme.forDark(theme.dark)
        val tone = when (style) {
            ButtonStyle.FILLED -> OmbButtonTone.FILLED
            ButtonStyle.OUTLINED -> OmbButtonTone.OUTLINED
            ButtonStyle.TEXT -> OmbButtonTone.TEXT
        }
        return OmbM3Components.button(
            context = context,
            theme = ombTheme,
            label = label,
            tone = tone,
            heightDp = SettingsTheme.Dimen.buttonMin,
            onClick = onClick,
        ).apply {
            setPaddingRelative(dp(SettingsTheme.Space.l), 0, dp(SettingsTheme.Space.l), 0)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(SettingsTheme.Space.s) }
        }
    }

    /** A button that only takes the width it needs, for a row of two. */
    fun buttonInRow(label: String, style: ButtonStyle = ButtonStyle.OUTLINED, onClick: () -> Unit): TextView =
        button(label, style, onClick).apply {
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }

    fun textField(hint: String, password: Boolean = false, value: String = ""): EditText = EditText(context).apply {
        this.hint = hint
        setText(value)
        setTextColor(theme.label)
        setHintTextColor(theme.faint)
        textSize = SettingsTheme.Type.body
        setSingleLine(true)
        includeFontPadding = false
        setPadding(dp(SettingsTheme.Space.m), dp(SettingsTheme.Space.m), dp(SettingsTheme.Space.m), dp(SettingsTheme.Space.m))
        minimumHeight = dp(46)
        background = rounded(theme.surfaceRaised, SettingsTheme.Radius.field, theme.hairline)
        inputType = if (password) {
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        } else {
            InputType.TYPE_CLASS_TEXT
        }
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    /** Multi-line field for prompts/steps; same field chrome as [textField]. */
    fun multilineField(hint: String, value: String = "", minLines: Int = 4): EditText = EditText(context).apply {
        this.hint = hint
        setText(value)
        setTextColor(theme.label)
        setHintTextColor(theme.faint)
        textSize = SettingsTheme.Type.body
        includeFontPadding = false
        setSingleLine(false)
        setMinLines(minLines)
        gravity = Gravity.TOP or Gravity.START
        setPadding(dp(SettingsTheme.Space.m), dp(SettingsTheme.Space.m), dp(SettingsTheme.Space.m), dp(SettingsTheme.Space.m))
        background = rounded(theme.surfaceRaised, SettingsTheme.Radius.field, theme.hairline)
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
            InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    /** Small caption above a form field. */
    fun fieldLabel(value: String): TextView = text(value, SettingsTheme.Type.caption, theme.sublabel, 500).apply {
        setPadding(dp(SettingsTheme.Space.s), 0, dp(SettingsTheme.Space.s), dp(SettingsTheme.Space.xs))
    }

    /** Search field: 44dp pill-ish field with a leading search glyph. */
    fun searchField(hint: String, onQuery: (String) -> Unit): EditText = EditText(context).apply {
        this.hint = hint
        setTextColor(theme.label)
        setHintTextColor(theme.faint)
        textSize = SettingsTheme.Type.body
        setSingleLine(true)
        includeFontPadding = false
        setPadding(dp(SettingsTheme.Space.m), 0, dp(SettingsTheme.Space.m), 0)
        minimumHeight = dp(44)
        background = rounded(theme.surfaceRaised, SettingsTheme.Radius.field, theme.hairline)
        val glyph = context.getDrawable(R.drawable.ic_settings_search)?.mutate()
        glyph?.setTint(theme.faint)
        glyph?.setBounds(0, 0, dp(SettingsTheme.Dimen.icon), dp(SettingsTheme.Dimen.icon))
        setCompoundDrawables(glyph, null, null, null)
        compoundDrawablePadding = dp(SettingsTheme.Space.s)
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
        addTextChangedListener(
            object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: android.text.Editable?) = onQuery(s?.toString().orEmpty())
            },
        )
    }

    // --------------------------------------------------------------- info pieces

    /** Label/value line for the overview/app pages. */
    fun infoRow(label: String, value: String, monoValue: Boolean = false): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
        setPadding(
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.m),
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.m),
        )
        minimumHeight = dp(SettingsTheme.Dimen.rowMin)
        addView(
            text(label, SettingsTheme.Type.subtitle, theme.sublabel, 400).apply {
                layoutParams = LinearLayout.LayoutParams(dp(104), ViewGroup.LayoutParams.WRAP_CONTENT)
            },
        )
        val valueView = text(
            value,
            SettingsTheme.Type.subtitle,
            if (monoValue) theme.sublabel else theme.label,
            400,
        ).apply {
            setLineSpacing(dp(2).toFloat(), 1f)
            setTextIsSelectable(true)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        if (monoValue) valueView.typeface = Typeface.MONOSPACE
        addView(valueView)
    }

    /** A plain wrapping paragraph inset like a row, for card copy. */
    fun cardBody(value: String): TextView = body(value).apply {
        setPadding(
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.s),
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.m),
        )
    }

    /** A full-width action inside a card, inset like a row. */
    fun cardButton(label: String, style: ButtonStyle = ButtonStyle.FILLED, onClick: () -> Unit): TextView =
        button(label, style, onClick).apply {
            val lp = layoutParams as LinearLayout.LayoutParams
            lp.marginStart = dp(SettingsTheme.Space.l)
            lp.marginEnd = dp(SettingsTheme.Space.l)
            lp.topMargin = dp(SettingsTheme.Space.xs)
            lp.bottomMargin = dp(SettingsTheme.Space.m)
            layoutParams = lp
        }

    // ------------------------------------------------------------ states / motion

    /** Loading placeholder card: three rows of soft bars that pulse. */
    fun skeletonCard(rows: Int = 3): View {
        val card = card()
        repeat(rows) { index ->
            if (index > 0) card.addView(divider())
            card.addView(
                LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(
                        dp(SettingsTheme.Space.l),
                        dp(SettingsTheme.Space.m),
                        dp(SettingsTheme.Space.l),
                        dp(SettingsTheme.Space.m),
                    )
                    minimumHeight = dp(SettingsTheme.Dimen.rowMin)
                    addView(
                        View(context).apply {
                            background = GradientDrawable().apply {
                                shape = GradientDrawable.OVAL
                                setColor(theme.surfaceRaised)
                            }
                            layoutParams = LinearLayout.LayoutParams(
                                dp(SettingsTheme.Dimen.tile),
                                dp(SettingsTheme.Dimen.tile),
                            ).apply { marginEnd = dp(SettingsTheme.Space.m) }
                        },
                    )
                    addView(
                        LinearLayout(context).apply {
                            orientation = LinearLayout.VERTICAL
                            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                            addView(bar(if (index == 0) 0.52f else 0.66f))
                            addView(
                                bar(0.34f).apply {
                                    layoutParams = (layoutParams as LinearLayout.LayoutParams).apply {
                                        topMargin = dp(SettingsTheme.Space.s)
                                    }
                                },
                            )
                        },
                    )
                },
            )
        }
        if (animationsEnabled()) {
            val pulse = ValueAnimator.ofFloat(0.45f, 1f).apply {
                duration = 780
                repeatMode = ValueAnimator.REVERSE
                repeatCount = ValueAnimator.INFINITE
                addUpdateListener { anim -> card.alpha = anim.animatedValue as Float }
                start()
            }
            card.tag = pulse
        }
        return card
    }

    private fun bar(widthFraction: Float): View = View(context).apply {
        background = rounded(theme.surfaceRaised, 6)
        layoutParams = LinearLayout.LayoutParams(0, dp(10), widthFraction)
    }

    /** Friendly empty state used by search results and data-less pages. */
    fun emptyState(title: String, detail: String): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        setPadding(
            dp(SettingsTheme.Space.xxl),
            dp(SettingsTheme.Space.xxl),
            dp(SettingsTheme.Space.xxl),
            dp(SettingsTheme.Space.xxl),
        )
        background = rounded(theme.surface, SettingsTheme.Radius.card, theme.hairline)
        addView(
            text(title, SettingsTheme.Type.rowTitle, theme.label, 500).apply {
                gravity = Gravity.CENTER
            },
        )
        addView(
            text(detail, SettingsTheme.Type.subtitle, theme.faint, 400).apply {
                gravity = Gravity.CENTER
                setPadding(0, dp(SettingsTheme.Space.s), 0, 0)
            },
        )
    }

    /** Enter transition: fade + 8dp rise, 180ms, skipped for reduced motion. */
    fun animateIn(view: View) {
        if (!animationsEnabled()) return
        view.alpha = 0f
        view.translationY = dp(SettingsTheme.Motion.pageOffsetDp).toFloat()
        view.animate()
            .alpha(1f)
            .translationY(0f)
            .setDuration(SettingsTheme.Motion.pageMs)
            .setInterpolator(SettingsTheme.Motion.standard())
            .start()
    }

    /**
     * Cross-fades [view] in over whatever [host] currently shows.
     *
     * Removing the old page first and fading the new one in from alpha 0 left a
     * frame of empty background on every Back/forward step, which read as a
     * flash. The new page is attached on top while it fades in and the previous
     * children are only removed when it is fully painted; reduced motion swaps
     * instantly.
     */
    fun crossFadeIn(host: FrameLayout, view: View) {
        val previous = (0 until host.childCount).map { host.getChildAt(it) }
        host.addView(view)
        if (!animationsEnabled()) {
            previous.forEach { host.removeView(it) }
            return
        }
        view.alpha = 0f
        view.translationY = dp(SettingsTheme.Motion.pageOffsetDp).toFloat()
        view.animate()
            .alpha(1f)
            .translationY(0f)
            .setDuration(SettingsTheme.Motion.pageMs)
            .setInterpolator(SettingsTheme.Motion.standard())
            .withEndAction { previous.forEach { host.removeView(it) } }
            .start()
    }

    /** Overlay enter motion: the same fade + 8dp rise as a page (dialogs, sheets). */
    fun animateOverlayIn(view: View) {
        if (!animationsEnabled()) return
        view.alpha = 0f
        view.translationY = dp(SettingsTheme.Motion.overlayOffsetDp).toFloat()
        view.animate()
            .alpha(1f)
            .translationY(0f)
            .setDuration(SettingsTheme.Motion.overlayMs)
            .setInterpolator(SettingsTheme.Motion.standard())
            .start()
    }

    // ------------------------------------------------------------------ layout

    fun scrollable(content: View): ScrollView = ScrollView(context).apply {
        isFillViewport = true
        setBackgroundColor(theme.background)
        isVerticalScrollBarEnabled = false
        overScrollMode = View.OVER_SCROLL_NEVER
        addView(content)
    }

    /** The shared page column: 16dp gutters, 8dp top, 32dp bottom. */
    fun column(): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.s),
            dp(SettingsTheme.Space.l),
            dp(SettingsTheme.Space.pageBottom),
        )
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    /** Horizontal pair of buttons with the shared 8dp gap. */
    fun buttonRow(first: TextView, second: TextView): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        addView(first)
        addView(View(context).apply { layoutParams = LinearLayout.LayoutParams(dp(SettingsTheme.Space.s), 1) })
        addView(second)
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    private val identityColors = mapOf(
        "blue" to Color.rgb(55, 127, 230),
        "green" to Color.rgb(0, 153, 87),
        "amber" to Color.rgb(217, 148, 43),
        "rose" to Color.rgb(214, 96, 132),
        "violet" to Color.rgb(141, 105, 206),
        "slate" to Color.rgb(100, 116, 139),
    )

    // ------------------------------------------------------------ toggle switch

    /** A native Material 3 switch, themed with the app's semantic roles. */
    private class ToggleView(
        private val ui: SettingsUi,
        checked: Boolean,
        private val onChange: (Boolean) -> Unit,
    ) : SwitchMaterial(ui.context) {

        init {
            setUseMaterialThemeColors(false)
            val checkedState = intArrayOf(android.R.attr.state_checked)
            val uncheckedState = intArrayOf(-android.R.attr.state_checked)
            thumbTintList = ColorStateList(
                arrayOf(checkedState, uncheckedState),
                intArrayOf(ui.theme.accentInk, ui.theme.switchThumbOff),
            )
            trackTintList = ColorStateList(
                arrayOf(checkedState, uncheckedState),
                intArrayOf(ui.theme.accent, ui.theme.switchTrackOff),
            )
            layoutParams = LinearLayout.LayoutParams(ui.dp(56), ui.dp(48))
            minimumHeight = ui.dp(48)
            isFocusable = true
            contentDescription = if (checked) "On" else "Off"
            setOnCheckedChangeListener { _, value ->
                contentDescription = if (value) "On" else "Off"
                onChange(value)
            }
            isChecked = checked
        }
    }

}
