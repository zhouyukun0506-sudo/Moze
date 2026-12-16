package com.openmausbot.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.text.InputFilter
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.google.android.material.button.MaterialButton
import com.google.android.material.button.MaterialButtonToggleGroup
import com.google.android.material.card.MaterialCardView
import com.google.android.material.chip.Chip
import com.google.android.material.chip.ChipGroup
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.divider.MaterialDivider
import com.google.android.material.materialswitch.MaterialSwitch
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.google.android.material.shape.CornerFamily
import com.google.android.material.shape.MaterialShapeDrawable
import com.google.android.material.shape.ShapeAppearanceModel
import com.google.android.material.snackbar.Snackbar
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout

/** Semantic variants shared by chat, Home and native Settings actions. */
enum class OmbButtonTone { FILLED, TONAL, OUTLINED, TEXT, DANGER }

data class OmbTextField(val layout: TextInputLayout, val editText: TextInputEditText)

/**
 * Small Android-View facade over Material 3 components. Screen code supplies
 * OmbTheme roles; these factories provide real MDC buttons, shape drawables,
 * selected states, minimum touch sizes and ripple feedback consistently.
 */
object OmbM3Components {

    fun surface(
        context: Context,
        color: Int,
        radiusDp: Int = OmbRadius.CARD,
        strokeColor: Int = Color.TRANSPARENT,
        strokeWidthDp: Int = 1,
    ): MaterialShapeDrawable {
        val radiusPx = context.ombDp(radiusDp).toFloat()
        val shape = ShapeAppearanceModel.builder()
            .setAllCorners(CornerFamily.ROUNDED, radiusPx)
            .build()
        return MaterialShapeDrawable(shape).apply {
            fillColor = ColorStateList.valueOf(color)
            if (strokeColor != Color.TRANSPARENT && strokeWidthDp > 0) {
                setStroke(
                    context.ombDp(strokeWidthDp).toFloat().coerceAtLeast(1f),
                    ColorStateList.valueOf(strokeColor),
                )
            }
        }
    }

    fun sheetSurface(
        context: Context,
        color: Int,
        radiusDp: Int = OmbRadius.XXL,
        strokeColor: Int = Color.TRANSPARENT,
    ): MaterialShapeDrawable {
        val radiusPx = context.ombDp(radiusDp).toFloat()
        val shape = ShapeAppearanceModel.builder()
            .setTopLeftCorner(CornerFamily.ROUNDED, radiusPx)
            .setTopRightCorner(CornerFamily.ROUNDED, radiusPx)
            .setBottomRightCorner(CornerFamily.ROUNDED, 0f)
            .setBottomLeftCorner(CornerFamily.ROUNDED, 0f)
            .build()
        return MaterialShapeDrawable(shape).apply {
            fillColor = ColorStateList.valueOf(color)
            if (strokeColor != Color.TRANSPARENT) {
                setStroke(context.resources.displayMetrics.density, ColorStateList.valueOf(strokeColor))
            }
        }
    }

    fun shapeBackground(
        view: View,
        context: Context,
        color: Int,
        radiusDp: Int,
        strokeColor: Int = Color.TRANSPARENT,
        strokeWidthDp: Int = 1,
        elevationDp: Float = 0f,
    ): Drawable = surface(context, color, radiusDp, strokeColor, strokeWidthDp).also {
        view.background = it
        view.elevation = context.resources.displayMetrics.density * elevationDp
    }

    /** Material focus outline for composite click targets that are not buttons. */
    fun installFocusRing(view: View, theme: OmbTheme, radiusDp: Int = OmbRadius.CONTROL) {
        view.onFocusChangeListener = View.OnFocusChangeListener { target, focused ->
            target.foreground = if (focused) {
                surface(
                    target.context,
                    Color.TRANSPARENT,
                    radiusDp,
                    theme.colors.accentText,
                    strokeWidthDp = 2,
                )
            } else {
                null
            }
        }
    }

    fun button(
        context: Context,
        theme: OmbTheme,
        label: CharSequence,
        tone: OmbButtonTone = OmbButtonTone.FILLED,
        iconRes: Int? = null,
        contentDescription: CharSequence? = null,
        heightDp: Int = 40,
        cornerRadiusDp: Int = OmbRadius.CONTROL,
        onClick: (() -> Unit)? = null,
    ): MaterialButton {
        val colors = theme.colors
        val fill = when (tone) {
            OmbButtonTone.FILLED -> colors.accent
            OmbButtonTone.TONAL -> colors.surfaceInset
            OmbButtonTone.OUTLINED, OmbButtonTone.TEXT -> Color.TRANSPARENT
            OmbButtonTone.DANGER -> colors.danger
        }
        val foreground = when (tone) {
            OmbButtonTone.FILLED -> colors.accentInk
            OmbButtonTone.TONAL, OmbButtonTone.OUTLINED, OmbButtonTone.TEXT -> colors.label
            OmbButtonTone.DANGER -> Color.WHITE
        }
        val disabledFill = when (tone) {
            OmbButtonTone.FILLED, OmbButtonTone.DANGER -> theme.withAlpha(colors.label, 0.12f)
            OmbButtonTone.TONAL -> theme.withAlpha(colors.label, 0.08f)
            OmbButtonTone.OUTLINED, OmbButtonTone.TEXT -> Color.TRANSPARENT
        }
        val disabledForeground = theme.withAlpha(colors.label, 0.38f)
        val fillStates = ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(disabledFill, fill),
        )
        val foregroundStates = ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(disabledForeground, foreground),
        )
        val stroke = when (tone) {
            OmbButtonTone.OUTLINED -> colors.hairline
            OmbButtonTone.DANGER -> theme.withAlpha(colors.danger, 0.42f)
            else -> Color.TRANSPARENT
        }
        return MaterialButton(context).apply {
            text = label
            isAllCaps = false
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextColor(foregroundStates)
            backgroundTintList = fillStates
            setRippleColor(ColorStateList.valueOf(colors.pressRipple))
            setCornerRadius(context.ombDp(cornerRadiusDp))
            setStrokeColor(ColorStateList.valueOf(stroke))
            setStrokeWidth(if (stroke == Color.TRANSPARENT) 0 else context.ombDp(1))
            setInsetTop(0)
            setInsetBottom(0)
            minHeight = context.ombDp(heightDp)
            minimumHeight = context.ombDp(heightDp)
            minWidth = context.ombDp(if (iconRes == null) 64 else heightDp)
            minimumWidth = minWidth
            setPaddingRelative(context.ombDp(14), 0, context.ombDp(14), 0)
            iconRes?.let {
                setIconResource(it)
                setIconTint(foregroundStates)
                setIconSize(context.ombDp(18))
                setIconPadding(context.ombDp(8))
                iconGravity = MaterialButton.ICON_GRAVITY_TEXT_START
            }
            if (contentDescription != null) this.contentDescription = contentDescription
            elevation = 0f
            if (onClick != null) setOnClickListener { onClick() }
        }
    }

    fun iconButton(
        context: Context,
        theme: OmbTheme,
        iconRes: Int,
        contentDescription: CharSequence,
        tone: OmbButtonTone = OmbButtonTone.TONAL,
        sizeDp: Int = 48,
        onClick: (() -> Unit)? = null,
    ): MaterialButton = button(
        context = context,
        theme = theme,
        label = "",
        tone = tone,
        iconRes = iconRes,
        contentDescription = contentDescription,
        heightDp = sizeDp,
        // A square M3 icon button resolves to a circular shape; matching the
        // shared pill token keeps it round as its touch target grows.
        cornerRadiusDp = OmbRadius.PILL,
        onClick = onClick,
    ).apply {
        minWidth = context.ombDp(sizeDp)
        minimumWidth = minWidth
        setPadding(0, 0, 0, 0)
        setIconPadding(0)
        iconGravity = MaterialButton.ICON_GRAVITY_TEXT_START
    }

    fun textField(
        context: Context,
        theme: OmbTheme,
        label: CharSequence,
        value: String = "",
        helperText: CharSequence? = null,
        errorText: CharSequence? = null,
        suffixText: CharSequence? = null,
        keyboardType: Int = InputType.TYPE_CLASS_TEXT,
        singleLine: Boolean = true,
        minLines: Int = 1,
        maxLength: Int = 0,
        startIconRes: Int? = null,
        clearable: Boolean = false,
        validator: ((String) -> String?)? = null,
        onChanged: ((String) -> Unit)? = null,
    ): OmbTextField {
        val colors = theme.colors
        val layout = TextInputLayout(context).apply {
            this.hint = label
            if (helperText != null) this.helperText = helperText
            if (suffixText != null) this.suffixText = suffixText
            boxBackgroundMode = TextInputLayout.BOX_BACKGROUND_FILLED
            boxBackgroundColor = colors.surfaceInset
            setBoxCornerRadii(
                context.ombDp(OmbRadius.CONTROL).toFloat(),
                context.ombDp(OmbRadius.CONTROL).toFloat(),
                context.ombDp(OmbRadius.CONTROL).toFloat(),
                context.ombDp(OmbRadius.CONTROL).toFloat(),
            )
            setBoxStrokeColorStateList(
                ColorStateList(
                    arrayOf(
                        intArrayOf(android.R.attr.state_focused),
                        intArrayOf(android.R.attr.state_enabled),
                        intArrayOf(-android.R.attr.state_enabled),
                    ),
                    intArrayOf(colors.accent, colors.hairline, theme.withAlpha(colors.label, 0.12f)),
                ),
            )
            defaultHintTextColor = ColorStateList.valueOf(colors.accentText)
            setHelperTextColor(ColorStateList.valueOf(colors.sublabel))
            setErrorTextColor(ColorStateList.valueOf(colors.danger))
            setBoxStrokeErrorColor(ColorStateList.valueOf(colors.danger))
            setSuffixTextColor(ColorStateList.valueOf(colors.sublabel))
            if (startIconRes != null) {
                setStartIconDrawable(startIconRes)
                setStartIconTintList(ColorStateList.valueOf(colors.faint))
            }
            if (clearable) {
                endIconMode = TextInputLayout.END_ICON_CLEAR_TEXT
                setEndIconTintList(ColorStateList.valueOf(colors.sublabel))
            }
            if (!errorText.isNullOrBlank()) {
                isErrorEnabled = true
                error = errorText
            }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        val edit = TextInputEditText(context).apply {
            setText(value)
            setSelection(value.length)
            setTextColor(colors.label)
            setHintTextColor(colors.faint)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            includeFontPadding = false
            minHeight = context.ombDp(48)
            setPadding(
                context.ombDp(14),
                context.ombDp(12),
                context.ombDp(14),
                context.ombDp(12),
            )
            gravity = if (singleLine) Gravity.CENTER_VERTICAL else Gravity.TOP or Gravity.START
            inputType = keyboardType or if (!singleLine) InputType.TYPE_TEXT_FLAG_MULTI_LINE else 0
            isSingleLine = singleLine
            if (!singleLine) {
                this.minLines = minLines
                maxLines = (minLines + 8).coerceAtLeast(minLines)
            }
            if (maxLength > 0) filters = arrayOf(InputFilter.LengthFilter(maxLength))
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: android.text.Editable?) {
                    val current = s?.toString().orEmpty()
                    if (validator != null) {
                        val msg = try { validator(current) } catch (_: Throwable) { null }
                        layout.isErrorEnabled = !msg.isNullOrBlank()
                        layout.error = msg
                    }
                    onChanged?.invoke(current)
                }
            })
        }
        layout.addView(edit)
        if (validator != null && errorText.isNullOrBlank()) {
            val initialMsg = try { validator(value) } catch (_: Throwable) { null }
            if (!initialMsg.isNullOrBlank()) {
                layout.isErrorEnabled = true
                layout.error = initialMsg
            }
        }
        return OmbTextField(layout, edit)
    }

    fun switch(
        context: Context,
        theme: OmbTheme,
        checked: Boolean,
        onCheckedChange: ((Boolean) -> Unit)? = null,
    ): MaterialSwitch = MaterialSwitch(context).apply {
        val colors = theme.colors
        val checkedState = intArrayOf(android.R.attr.state_checked)
        val uncheckedState = intArrayOf(-android.R.attr.state_checked)
        thumbTintList = ColorStateList(
            arrayOf(checkedState, uncheckedState),
            intArrayOf(colors.accentInk, colors.switchThumbOff),
        )
        trackTintList = ColorStateList(
            arrayOf(checkedState, uncheckedState),
            intArrayOf(colors.accent, colors.switchTrackOff),
        )
        layoutParams = LinearLayout.LayoutParams(context.ombDp(52), context.ombDp(40))
        minimumHeight = context.ombDp(40)
        isFocusable = true
        contentDescription = if (checked) "On" else "Off"
        // Bind the initial state before the listener so rebuilding a row never
        // reports a synthetic toggle back into the page.
        isChecked = checked
        setOnCheckedChangeListener { _, value ->
            contentDescription = if (value) "On" else "Off"
            onCheckedChange?.invoke(value)
        }
    }

    private class PillToggleGroup(context: Context) : MaterialButtonToggleGroup(context) {
        override fun onViewAdded(child: View?) {
            super.onViewAdded(child)
            roundChildren()
        }

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            super.onLayout(changed, left, top, right, bottom)
            // ToggleGroup reapplies its first/last-child shape during layout.
            // Restore a true pill per segment after that pass, including checked.
            roundChildren()
        }

        private fun roundChildren() {
            for (index in 0 until childCount) {
                (getChildAt(index) as? MaterialButton)?.shapeAppearanceModel = ShapeAppearanceModel.builder()
                    .setAllCorners(CornerFamily.ROUNDED, context.ombDp(OmbRadius.PILL).toFloat())
                    .build()
            }
        }
    }

    /** A true single-selection Material button group with M3 tonal surfaces. */
    fun segmentedGroup(context: Context, theme: OmbTheme): MaterialButtonToggleGroup =
        PillToggleGroup(context).apply {
            orientation = LinearLayout.HORIZONTAL
            setSingleSelection(true)
            setSelectionRequired(true)
            background = surface(
                context,
                theme.colors.surfaceInset,
                OmbRadius.PILL,
                theme.colors.hairline,
            )
            setPadding(context.ombDp(4), context.ombDp(4), context.ombDp(4), context.ombDp(4))
            clipToOutline = true
            elevation = 0f
        }

    fun segmentButton(
        context: Context,
        theme: OmbTheme,
        label: CharSequence,
        heightDp: Int = 32,
    ): MaterialButton {
        val checkedFill = theme.colors.accent
        val uncheckedFill = Color.TRANSPARENT
        val checkedText = theme.colors.accentInk
        val uncheckedText = theme.colors.sublabel
        return MaterialButton(context).apply {
            id = View.generateViewId()
            text = label
            isAllCaps = false
            isCheckable = true
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            backgroundTintList = ColorStateList(
                arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
                intArrayOf(checkedFill, uncheckedFill),
            )
            setTextColor(
                ColorStateList(
                    arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
                    intArrayOf(checkedText, uncheckedText),
                ),
            )
            setRippleColor(ColorStateList.valueOf(theme.colors.pressRipple))
            setCornerRadius(context.ombDp(OmbRadius.PILL))
            setStrokeWidth(0)
            setInsetTop(0)
            setInsetBottom(0)
            minHeight = context.ombDp(heightDp)
            minimumHeight = context.ombDp(heightDp)
            minWidth = 0
            minimumWidth = 0
            setPaddingRelative(context.ombDp(10), 0, context.ombDp(10), 0)
            elevation = 0f
        }
    }

    /**
     * Vertical MaterialCardView wrapper whose [addView] delegates to an internal
     * vertical LinearLayout so existing card builders get a real MaterialCardView
     * in the runtime hierarchy without changing row stacking semantics.
     */
    class OmbCardView(context: Context) : MaterialCardView(context) {
        val body: LinearLayout = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }

        init {
            super.addView(body, LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ))
        }

        override fun addView(child: View?) {
            if (child === body) super.addView(child) else body.addView(child)
        }

        override fun addView(child: View?, index: Int) {
            if (child === body) super.addView(child, index) else body.addView(child, index)
        }

        override fun addView(child: View?, params: ViewGroup.LayoutParams?) {
            if (child === body) super.addView(child, params) else body.addView(child, params)
        }

        override fun addView(child: View?, index: Int, params: ViewGroup.LayoutParams?) {
            if (child === body) super.addView(child, index, params) else body.addView(child, index, params)
        }

        override fun removeAllViews() {
            body.removeAllViews()
        }
    }

    fun card(
        context: Context,
        theme: OmbTheme,
        gapTopDp: Int = 0,
        cornerRadiusDp: Int = OmbRadius.CARD,
        elevationDp: Float = 1f,
    ): OmbCardView = OmbCardView(context).apply {
        setCardBackgroundColor(theme.colors.surfaceRaised)
        strokeColor = theme.colors.hairline
        strokeWidth = context.ombHairlinePx
        radius = context.ombDp(cornerRadiusDp).toFloat()
        cardElevation = context.resources.displayMetrics.density * elevationDp
        useCompatPadding = false
        preventCornerOverlap = false
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = context.ombDp(gapTopDp) }
    }

    fun divider(
        context: Context,
        theme: OmbTheme,
        insetStartDp: Int = OmbSpace.L,
        insetEndDp: Int = OmbSpace.L,
    ): MaterialDivider = MaterialDivider(context).apply {
        dividerColor = theme.colors.divider
        dividerThickness = context.ombHairlinePx
        dividerInsetStart = context.ombDp(insetStartDp)
        dividerInsetEnd = context.ombDp(insetEndDp)
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    fun linearProgress(
        context: Context,
        theme: OmbTheme,
        fraction: Float? = null,
    ): LinearProgressIndicator = LinearProgressIndicator(context).apply {
        trackColor = theme.colors.surfaceInset
        trackCornerRadius = context.ombDp(3)
        trackThickness = context.ombDp(if (fraction == null) 3 else 6)
        if (fraction == null) {
            isIndeterminate = true
            setIndicatorColor(theme.colors.accent)
        } else {
            isIndeterminate = false
            max = 1000
            val clamped = fraction.coerceIn(0.02f, 1f)
            setIndicatorColor(if (clamped >= 0.9f) theme.colors.danger else theme.colors.accent)
            progress = (clamped * 1000f).toInt()
        }
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    fun chipGroup(context: Context): ChipGroup = ChipGroup(context).apply {
        chipSpacingHorizontal = context.ombDp(OmbSpace.XS)
        chipSpacingVertical = context.ombDp(OmbSpace.XS)
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    fun filterChip(
        context: Context,
        theme: OmbTheme,
        label: CharSequence,
        checked: Boolean,
        onCheckedChange: (Boolean) -> Unit,
    ): Chip {
        val colors = theme.colors
        val checkedState = intArrayOf(android.R.attr.state_checked)
        val uncheckedState = intArrayOf(-android.R.attr.state_checked)
        return Chip(context).apply {
            text = label
            isCheckable = true
            isCheckedIconVisible = false
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            shapeAppearanceModel = ShapeAppearanceModel.builder()
                .setAllCorners(CornerFamily.ROUNDED, context.ombDp(OmbRadius.PILL).toFloat())
                .build()
            chipMinHeight = context.ombDp(36).toFloat()
            setEnsureMinTouchTargetSize(true)
            chipStrokeWidth = context.ombHairlinePx.toFloat()
            chipStrokeColor = ColorStateList(
                arrayOf(checkedState, uncheckedState),
                intArrayOf(colors.accent, colors.hairline),
            )
            chipBackgroundColor = ColorStateList(
                arrayOf(checkedState, uncheckedState),
                intArrayOf(theme.accentSoft(), colors.surfaceInset),
            )
            setTextColor(
                ColorStateList(
                    arrayOf(checkedState, uncheckedState),
                    intArrayOf(colors.accentText, colors.sublabel),
                ),
            )
            rippleColor = ColorStateList.valueOf(colors.pressRipple)
            isChecked = checked
            setOnCheckedChangeListener { _, isChecked -> onCheckedChange(isChecked) }
        }
    }

    fun snackbar(
        anchor: View,
        theme: OmbTheme,
        message: CharSequence,
        actionLabel: CharSequence? = null,
        onAction: (() -> Unit)? = null,
    ): Snackbar = Snackbar.make(anchor, message, Snackbar.LENGTH_SHORT).apply {
        setBackgroundTint(theme.colors.surfaceRaised)
        setTextColor(theme.colors.label)
        if (!actionLabel.isNullOrBlank() && onAction != null) {
            setActionTextColor(theme.colors.accentText)
            setAction(actionLabel) { onAction() }
        }
    }

    fun dialogBuilder(context: Context, theme: OmbTheme): MaterialAlertDialogBuilder =
        MaterialAlertDialogBuilder(context).apply {
            background = surface(context, theme.colors.surfaceRaised, OmbRadius.CARD, theme.colors.hairline)
        }
}
