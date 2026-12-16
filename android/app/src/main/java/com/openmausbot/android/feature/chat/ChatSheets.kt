package com.openmausbot.android.feature.chat

import android.app.Activity
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.openmausbot.android.OmbMotion
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.PredictiveSheetDialog
import com.openmausbot.android.R

/**
 * The chat surface's own bottom sheets: the thread menu, rename prompt, delete
 * confirmation, model picker, slash-command palette and mention picker.
 *
 * They use the app's existing [PredictiveSheetDialog] so the system back
 * gesture previews the sheet exactly like the attachment sheet does, and they
 * paint from the same [ChatTheme] tokens as the transcript, so dark, light and
 * AMOLED follow the chat skin.
 */
private class CappedScrollView(context: android.content.Context, private val cap: Int) : ScrollView(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val limited = View.MeasureSpec.makeMeasureSpec(cap, View.MeasureSpec.AT_MOST)
        super.onMeasure(widthMeasureSpec, limited)
    }
}

internal class ChatSheetDialog(
    activity: Activity,
    private val theme: ChatTheme,
    private val title: CharSequence?,
    private val maximumFractionOfScreen: Float = 0.72f,
    private val build: (ChatSheetDialog, LinearLayout) -> Unit,
) : PredictiveSheetDialog(activity) {

    private lateinit var card: LinearLayout
    private lateinit var scrim: View
    private var answered = false

    val content: LinearLayout get() = card

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        requestWindowFeature(Window.FEATURE_NO_TITLE)
        window?.apply {
            setBackgroundDrawableResource(android.R.color.transparent)
            setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            setGravity(Gravity.BOTTOM)
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(0.12f)
            if (android.os.Build.VERSION.SDK_INT >= 29) {
                isNavigationBarContrastEnforced = false
            }
        }
        WindowCompat.setDecorFitsSystemWindows(window!!, false)

        val root = FrameLayout(context)
        scrim = View(context).apply {
            setBackgroundColor(theme.colors.scrim)
            alpha = 0f
            setOnClickListener { close() }
        }
        root.addView(scrim, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

        card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            background = OmbM3Components.sheetSurface(
                context,
                theme.colors.surfaceRaised,
                OmbRadius.SHEET,
                theme.colors.hairline,
            )
            setPadding(theme.dp(16), theme.dp(10), theme.dp(16), theme.dp(20))
            elevation = theme.dp(8).toFloat()
        }
        root.addView(card, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { gravity = Gravity.BOTTOM })
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            root.setPadding(0, bars.top, 0, bars.bottom + theme.dp(4))
            insets
        }

        card.addView(View(context).apply {
            background = GradientDrawable().apply {
                setColor(theme.colors.faint)
                setAlpha(128)
                cornerRadius = theme.dpFloat(2)
            }
        }, LinearLayout.LayoutParams(theme.dp(38), theme.dp(4)).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = theme.dp(10)
        })

        if (!title.isNullOrBlank()) {
            card.addView(theme.textView(title, theme.colors.label, theme.type.titleSmall).apply {
                setPadding(theme.dp(2), 0, theme.dp(2), theme.dp(10))
            })
        }

        val contentColumn = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        build(this, contentColumn)
        if (contentColumn.childCount > 0) {
            val cap = (context.resources.displayMetrics.heightPixels * maximumFractionOfScreen).toInt()
            val scroll = CappedScrollView(context, cap).apply {
                isFillViewport = false
                clipToPadding = false
                addView(contentColumn)
            }
            card.addView(scroll, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ))
        }
        setContentView(root)
        animateSheetIn(card, scrim, theme.dp(420).toFloat(), ::close)
    }

    fun close() {
        if (answered) return
        answered = true
        try {
            dismiss()
        } catch (_: Throwable) {
        }
    }

    fun row(
        label: CharSequence,
        subtitle: CharSequence? = null,
        destructive: Boolean = false,
        iconRes: Int? = null,
        onClick: () -> Unit,
    ): View {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = theme.ripple(OmbRadius.MD)
            setPadding(theme.dp(16), theme.dp(14), theme.dp(16), theme.dp(14))
            minimumHeight = theme.dp(52)
            isClickable = true
            isFocusable = true
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            setOnClickListener {
                close()
                onClick()
            }
        }
        OmbM3Components.installFocusRing(row, theme.theme, OmbRadius.MD)
        if (iconRes != null) {
            row.addView(ImageView(context).apply {
                setImageResource(iconRes)
                imageTintList = ColorStateList.valueOf(if (destructive) theme.colors.danger else theme.colors.sublabel)
                setPadding(theme.dp(2), theme.dp(2), theme.dp(2), theme.dp(2))
            }, LinearLayout.LayoutParams(theme.dp(20), theme.dp(20)).apply { marginEnd = theme.dp(12) })
        }
        val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        column.addView(theme.textView(label, if (destructive) theme.colors.danger else theme.colors.label, theme.type.subheadline))
        if (subtitle != null) column.addView(theme.textView(subtitle, theme.colors.faint, theme.type.caption))
        row.addView(column, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        return row
    }

    fun divider(): View = View(context).apply {
        setBackgroundColor(theme.colors.hairline)
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1).apply {
            topMargin = theme.dp(4)
            bottomMargin = theme.dp(4)
        }
    }

    fun label(text: CharSequence, color: Int = theme.colors.faint): TextView =
        theme.textView(text, color, theme.type.caption).apply {
            setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(2))
        }
}

internal object ChatSheets {

    /**
     * Every chat sheet currently on screen, oldest first.
     *
     * A sheet is a navigation level above the conversation page: back closes the
     * top-most one before the page stack moves. The dialog windows already take
     * the system gesture themselves, but the top-bar back button and any future
     * in-window sheet must go through the same order, so the owner asks
     * [dismissTop] first (see ChatNativeActivity.navigateBack).
     */
    private val showing = ArrayList<ChatSheetDialog>()

    private fun track(sheet: ChatSheetDialog): ChatSheetDialog {
        showing.add(sheet)
        sheet.setOnDismissListener { showing.remove(sheet) }
        sheet.show()
        return sheet
    }

    /** Closes the top-most chat sheet; false when none is showing. */
    fun dismissTop(): Boolean {
        val sheet = showing.lastOrNull { it.isShowing } ?: return false
        sheet.close()
        showing.remove(sheet)
        return true
    }

    fun menu(
        activity: Activity,
        theme: ChatTheme,
        title: CharSequence?,
        items: List<MenuItem>,
    ): ChatSheetDialog {
        val sheet = ChatSheetDialog(activity, theme, title) { dialog, column ->
            for ((index, item) in items.withIndex()) {
                if (item.separatorBefore && index > 0) column.addView(dialog.divider())
                column.addView(
                    dialog.row(item.label, item.subtitle, item.destructive, item.iconRes) { item.onClick() },
                )
            }
        }
        return track(sheet)
    }

    fun confirm(
        activity: Activity,
        theme: ChatTheme,
        title: CharSequence,
        body: CharSequence,
        confirmLabel: CharSequence,
        destructive: Boolean = true,
        onConfirm: () -> Unit,
    ) {
        val sheet = ChatSheetDialog(activity, theme, title) { dialog, column ->
            column.addView(theme.textView(body, theme.colors.sublabel, theme.type.footnote).apply {
                setPadding(theme.dp(12), 0, theme.dp(12), theme.dp(14))
                setLineSpacing(theme.dpFloat(2), 1f)
            })
            val row = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(theme.dp(2), 0, theme.dp(2), 0)
            }
            val cancel = OmbM3Components.button(
                activity,
                theme.theme,
                activity.getString(R.string.chat_sheet_cancel),
                tone = OmbButtonTone.TONAL,
                heightDp = 48,
                cornerRadiusDp = OmbRadius.PILL,
            ).apply {
                setOnClickListener { dialog.close() }
            }
            row.addView(cancel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val confirm = OmbM3Components.button(
                activity,
                theme.theme,
                confirmLabel,
                tone = if (destructive) OmbButtonTone.DANGER else OmbButtonTone.FILLED,
                heightDp = 48,
                cornerRadiusDp = OmbRadius.PILL,
            ).apply {
                setOnClickListener {
                    dialog.close()
                    onConfirm()
                }
            }
            row.addView(confirm, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = theme.dp(8)
            })
            column.addView(row)
        }
        track(sheet)
    }

    fun prompt(
        activity: Activity,
        theme: ChatTheme,
        title: CharSequence,
        hint: CharSequence,
        initial: CharSequence,
        submitLabel: CharSequence,
        maxLines: Int = 1,
        onSubmit: (String) -> Unit,
    ) {
        val sheet = ChatSheetDialog(activity, theme, title) { dialog, column ->
            val input = OmbM3Components.textField(
                context = activity,
                theme = theme.theme,
                label = hint,
                value = initial.toString(),
                singleLine = maxLines <= 1,
                minLines = maxLines.coerceAtLeast(1),
                clearable = maxLines <= 1,
            )
            val field = input.editText
            column.addView(input.layout)
            val row = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, theme.dp(12), 0, 0)
            }
            val cancel = OmbM3Components.button(
                activity,
                theme.theme,
                activity.getString(R.string.chat_sheet_cancel),
                tone = OmbButtonTone.TONAL,
                heightDp = 48,
                cornerRadiusDp = OmbRadius.PILL,
            ).apply {
                setOnClickListener { dialog.close() }
            }
            row.addView(cancel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val submit = OmbM3Components.button(
                activity,
                theme.theme,
                submitLabel,
                tone = OmbButtonTone.FILLED,
                heightDp = 48,
                cornerRadiusDp = OmbRadius.PILL,
            ).apply {
                setOnClickListener {
                    val value = field.text.toString().trim()
                    if (value.isNotEmpty()) {
                        dialog.close()
                        onSubmit(value)
                    }
                }
            }
            row.addView(submit, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = theme.dp(8)
            })
            column.addView(row)
            field.requestFocus()
            dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
        }
        track(sheet)
    }

    fun choices(
        activity: Activity,
        theme: ChatTheme,
        title: CharSequence,
        choices: List<Choice>,
    ) {
        val sheet = ChatSheetDialog(activity, theme, title) { dialog, column ->
            for ((index, choice) in choices.withIndex()) {
                if (choice.separatorBefore && index > 0) column.addView(dialog.divider())
                column.addView(
                    dialog.row(choice.label, choice.subtitle, false, choice.iconRes) { choice.onClick() },
                )
            }
        }
        track(sheet)
    }

    fun models(
        activity: Activity,
        theme: ChatTheme,
        catalog: ChatModelCatalog,
        currentInstanceId: String?,
        currentModel: String?,
        onPick: (ChatModelOption) -> Unit,
    ): ChatSheetDialog {
        val sheet = ChatSheetDialog(activity, theme, activity.getString(R.string.chat_model_title)) { dialog, column ->
            if (catalog.options.isEmpty()) {
                column.addView(
                    theme.textView(activity.getString(R.string.chat_model_empty), theme.colors.faint, theme.type.body).apply {
                        setPadding(theme.dp(12), theme.dp(10), theme.dp(12), theme.dp(16))
                    },
                )
            } else {
                var lastInstance: String? = null
                for (option in catalog.options) {
                    if (option.instanceId != lastInstance) {
                        lastInstance = option.instanceId
                        column.addView(dialog.label(option.instanceLabel))
                    }
                    val selected = option.instanceId == currentInstanceId && option.modelId == currentModel
                    val row = dialog.row(
                        option.modelLabel,
                        if (selected) activity.getString(R.string.chat_model_current) else null,
                        false,
                        if (selected) R.drawable.ic_check else null,
                    ) { onPick(option) }
                    column.addView(row)
                }
            }
        }
        return track(sheet)
    }

    fun commands(
        activity: Activity,
        theme: ChatTheme,
        commands: List<SlashCommand>,
        onPick: (SlashCommand) -> Unit,
    ) {
        val sheet = ChatSheetDialog(activity, theme, activity.getString(R.string.chat_slash_title)) { dialog, column ->
            for (command in commands) {
                column.addView(dialog.row(command.label, command.description) { onPick(command) })
            }
        }
        track(sheet)
    }

    data class MenuItem(
        val label: CharSequence,
        val subtitle: CharSequence? = null,
        val destructive: Boolean = false,
        val iconRes: Int? = null,
        val separatorBefore: Boolean = false,
        val onClick: () -> Unit,
    )

    data class Choice(
        val label: CharSequence,
        val subtitle: CharSequence? = null,
        val iconRes: Int? = null,
        val separatorBefore: Boolean = false,
        val onClick: () -> Unit,
    )

    data class SlashCommand(
        val name: String,
        val label: String,
        val description: String,
        val insert: String,
    )
}
