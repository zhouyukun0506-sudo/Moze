package com.openmausbot.android.feature.chat

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import com.google.android.material.button.MaterialButton
import com.google.android.material.button.MaterialButtonToggleGroup
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.R

/**
 * The message composer: the field, attachments, and the extras the web
 * composer carries — model picker, goal mode, steer/queue while a turn runs,
 * room @mentions, slash commands and voice dictation.
 *
 * The field grows to five lines then scrolls. Enter inserts a newline; the send
 * button sends (Ctrl+Enter and the IME action also send). The chips row above
 * the field is state, not chrome: every chip maps to a field the send body
 * carries (`mode:"goal"`, `followUp:"steer"|"queue"`, `mentions:[...]`, an
 * attachment tag, or the model selection patched on the thread).
 */
internal class ChatComposer(context: Context, private val theme: ChatTheme) : LinearLayout(context) {

    var onSend: ((String) -> Unit)? = null
    var onSendWithOptions: ((String, ChatController.SendOptions) -> Unit)? = null
    var onStop: (() -> Unit)? = null
    var onAttach: (() -> Unit)? = null
    var onPickModel: (() -> Unit)? = null
    var onSlashCommands: (() -> Unit)? = null

    /** One overflow entry for the secondary composer actions (goal, commands). */
    var onMore: (() -> Unit)? = null
    var onMentions: (() -> Unit)? = null
    var onMicToggle: (() -> Unit)? = null
    var onRemoveAttachment: ((String) -> Unit)? = null

    private val buttonRow: LinearLayout
    private val fieldRow: LinearLayout
    private val field: EditText
    private val sendButton: MaterialButton
    private val micButton: MaterialButton
    private val chipsRow: HorizontalScrollView
    private val chipsContent: LinearLayout
    private val followUpGroup: MaterialButtonToggleGroup
    private val attachmentsRow: LinearLayout
    private val modelChip: TextView
    private val goalChip: TextView
    private val steerChip: MaterialButton
    private val queueChip: MaterialButton
    private val mentionChip: TextView
    private val slashChip: TextView
    private val moreChip: TextView
    private val mentionRow: LinearLayout

    private var busy = false
    private var goal = false
    private var followUp: String = ChatController.FollowUp.QUEUE.wire
    private var mentionCandidates: List<Pair<String, String>> = emptyList()
    private var selectedModel: String? = null
    private var room = false
    private var listening = false
    private var dictationBase = ""
    private var attachments: List<ChatController.PendingAttachment> = emptyList()

    init {
        orientation = VERTICAL
        setPadding(theme.dp(12), theme.dp(6), theme.dp(12), theme.dp(10))
        background = OmbM3Components.surface(
            context,
            theme.colors.surfaceRaised,
            OmbRadius.XL,
            theme.colors.hairline,
        )
        elevation = theme.dp(2).toFloat()
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )

        chipsRow = HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            clipToPadding = false
            setPadding(0, 0, 0, theme.dp(6))
            visibility = GONE
        }
        chipsContent = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(2), theme.dp(2), theme.dp(2), theme.dp(2))
        }
        chipsRow.addView(
            chipsContent,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT),
        )
        modelChip = chip("", theme.colors.sublabel).apply {
            contentDescription = context.getString(R.string.chat_model_title)
            setOnClickListener { onPickModel?.invoke() }
        }
        goalChip = chip(context.getString(R.string.chat_goal_off), theme.colors.sublabel).apply {
            setOnClickListener { toggleGoal() }
        }
        steerChip = OmbM3Components.segmentButton(context, theme.theme, context.getString(R.string.chat_steer)).apply {
            setOnClickListener { setFollowUp(ChatController.FollowUp.STEER.wire) }
        }
        queueChip = OmbM3Components.segmentButton(context, theme.theme, context.getString(R.string.chat_queue)).apply {
            setOnClickListener { setFollowUp(ChatController.FollowUp.QUEUE.wire) }
        }
        followUpGroup = OmbM3Components.segmentedGroup(context, theme.theme).apply {
            addView(steerChip, LinearLayout.LayoutParams(theme.dp(82), theme.dp(36)))
            addView(queueChip, LinearLayout.LayoutParams(theme.dp(82), theme.dp(36)))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                theme.dp(44),
            ).apply { marginEnd = theme.dp(6) }
            visibility = GONE
        }
        mentionChip = chip(context.getString(R.string.chat_mentions), theme.colors.sublabel).apply {
            setOnClickListener { onMentions?.invoke() }
        }
        slashChip = chip("/", theme.colors.sublabel).apply {
            contentDescription = context.getString(R.string.chat_slash_title)
            setOnClickListener { onSlashCommands?.invoke() }
        }
        moreChip = chip("\u22EF", theme.colors.sublabel).apply {
            contentDescription = context.getString(R.string.chat_more)
            setOnClickListener { onMore?.invoke() }
        }
        // FlClash-style calm composer: only the model stays always-on; goal and
        // slash commands live one tap deeper under the overflow chip.
        chipsContent.addView(modelChip)
        chipsContent.addView(followUpGroup)
        chipsContent.addView(mentionChip)
        chipsContent.addView(moreChip)
        addView(chipsRow)

        // @mentions while typing in a room: the same member data the web picker
        // uses, shown as suggestions and inserted as the text the server parses.
        mentionRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(2), 0, theme.dp(2), theme.dp(4))
            visibility = GONE
        }
        addView(mentionRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        mentionRow.visibility = GONE

        attachmentsRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(2), 0, theme.dp(2), theme.dp(6))
            visibility = GONE
        }
        addView(attachmentsRow)

        buttonRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.BOTTOM
        }
        addView(buttonRow)

        val attach = OmbM3Components.iconButton(
            context,
            theme.theme,
            R.drawable.ic_add,
            context.getString(R.string.chat_native_attach),
        ).apply { setOnClickListener { onAttach?.invoke() } }
        buttonRow.addView(attach, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)).apply {
            bottomMargin = theme.dp(1)
        })

        fieldRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = theme.pill(theme.colors.surfaceInset)
            setPadding(theme.dp(14), theme.dp(2), theme.dp(4), theme.dp(2))
        }
        field = EditText(context).apply {
            background = null
            hint = context.getString(R.string.chat_native_composer_hint)
            setHintTextColor(theme.colors.faint)
            setTextColor(theme.colors.label)
            textSize = 16f
            typeface = Typeface.create("sans-serif", Typeface.NORMAL)
            setInputType(InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_MULTI_LINE)
            setTextIsSelectable(true)
            includeFontPadding = false
            maxLines = 5
            minLines = 1
            imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            setOnEditorActionListener { _, actionId, event ->
                val send = actionId == EditorInfo.IME_ACTION_SEND ||
                    (event != null && event.keyCode == android.view.KeyEvent.KEYCODE_ENTER &&
                        (event.isCtrlPressed || event.isMetaPressed))
                if (send) {
                    submit()
                    true
                } else {
                    false
                }
            }
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        fieldRow.addView(field)
        micButton = OmbM3Components.iconButton(
            context,
            theme.theme,
            R.drawable.ic_mic,
            context.getString(R.string.chat_voice_start),
        ).apply {
            visibility = GONE
            setOnClickListener { onMicToggle?.invoke() }
        }
        fieldRow.addView(micButton, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
        buttonRow.addView(fieldRow, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = theme.dp(8)
            marginEnd = theme.dp(8)
        })

        sendButton = OmbM3Components.iconButton(
            context,
            theme.theme,
            R.drawable.ic_chat_send,
            context.getString(R.string.chat_native_send),
            tone = OmbButtonTone.FILLED,
        ).apply {
            isEnabled = false
            alpha = 0.45f
            setOnClickListener {
                if (busy) onStop?.invoke() else submit()
            }
        }
        buttonRow.addView(sendButton, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)).apply {
            bottomMargin = theme.dp(1)
        })

        field.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                refreshSendButton()
                refreshSlashHint()
                refreshMentionSuggestions()
                onTextChanged?.invoke(s?.toString().orEmpty())
            }

            override fun afterTextChanged(s: Editable?) = Unit
        })
        refreshSendButton()
    }

    // ------------------------------------------------------------------ setup

    fun bindTarget(name: String, isRoom: Boolean) {
        room = isRoom
        field.hint = context.getString(R.string.chat_native_composer_hint_named, name)
        fieldRow.visibility = View.VISIBLE
        micButton.visibility = View.VISIBLE
        modelChip.visibility = if (isRoom) View.GONE else View.VISIBLE
        slashChip.visibility = if (isRoom) View.GONE else View.VISIBLE
        mentionChip.visibility = if (isRoom) View.VISIBLE else View.GONE
        followUpGroup.visibility = if (busy) View.VISIBLE else View.GONE
        chipsRow.visibility = View.VISIBLE
    }

    fun setModelLabel(label: String?) {
        selectedModel = label
        modelChip.text = label?.takeIf { it.isNotBlank() }?.let {
            context.getString(R.string.chat_model_chip, it)
        } ?: context.getString(R.string.chat_model_chip_empty)
        chipPaint(modelChip, theme.colors.sublabel)
        refreshChipsVisibility()
    }

    fun setBusy(running: Boolean) {
        if (busy == running) return
        busy = running
        sendButton.setIconResource(if (running) R.drawable.ic_chat_stop else R.drawable.ic_chat_send)
        sendButton.contentDescription = context.getString(
            if (running) R.string.chat_native_stop else R.string.chat_native_send,
        )
        sendButton.backgroundTintList = ColorStateList.valueOf(
            if (running) theme.colors.surfaceInset else theme.colors.accent,
        )
        sendButton.iconTint = ColorStateList.valueOf(
            if (running) theme.colors.label else theme.colors.accentInk,
        )
        followUpGroup.visibility = if (running) View.VISIBLE else View.GONE
        refreshFollowUpPaint()
        refreshSendButton()
        refreshChipsVisibility()
    }

    fun setAttachments(items: List<ChatController.PendingAttachment>) {
        attachments = items
        attachmentsRow.removeAllViews()
        if (items.isEmpty()) {
            attachmentsRow.visibility = View.GONE
            refreshChipsVisibility()
            return
        }
        attachmentsRow.visibility = View.VISIBLE
        for (item in items) {
            val chip = LinearLayout(context).apply {
                orientation = if (item.image && item.preview != null) VERTICAL else HORIZONTAL
                gravity = Gravity.CENTER
                background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
                setPadding(theme.dp(6), theme.dp(6), theme.dp(6), theme.dp(6))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { marginEnd = theme.dp(6) }
            }
            if (item.image && item.preview != null) {
                val bitmap = ChatFiles.decode(item.preview, theme.dp(96))
                if (bitmap != null) {
                    chip.addView(ImageView(context).apply {
                        setImageBitmap(bitmap)
                        scaleType = ImageView.ScaleType.CENTER_CROP
                        contentDescription = item.name
                    }, LinearLayout.LayoutParams(theme.dp(56), theme.dp(56)))
                } else {
                    chip.addView(imageFallbackIcon())
                }
            } else {
                chip.addView(ImageView(context).apply {
                    setImageResource(R.drawable.ic_file_text)
                    imageTintList = ColorStateList.valueOf(theme.colors.sublabel)
                }, LinearLayout.LayoutParams(theme.dp(16), theme.dp(16)).apply { marginEnd = theme.dp(4) })
                chip.addView(theme.textView(shortName(item.name), theme.colors.sublabel, theme.type.caption))
            }
            val status = when {
                item.error != null -> context.getString(R.string.chat_attach_failed)
                item.ready -> null
                else -> context.getString(R.string.chat_attach_uploading)
            }
            if (status != null) {
                chip.addView(
                    theme.textView(status, if (item.error != null) theme.colors.danger else theme.colors.faint, theme.type.caption).apply {
                        setPadding(0, theme.dp(2), 0, 0)
                    },
                )
            }
            val remove = ImageButton(context).apply {
                setImageResource(R.drawable.ic_close)
                imageTintList = ColorStateList.valueOf(theme.colors.faint)
                background = theme.rippleCircle()
                setPadding(theme.dp(2), theme.dp(2), theme.dp(2), theme.dp(2))
                contentDescription = context.getString(R.string.chat_attach_remove, item.name)
                setOnClickListener { onRemoveAttachment?.invoke(item.localId) }
            }
            chip.addView(remove, LinearLayout.LayoutParams(theme.dp(18), theme.dp(18)).apply {
                marginStart = theme.dp(2)
            })
            attachmentsRow.addView(chip)
        }
        refreshChipsVisibility()
    }

    /**
     * The room's members, the same ids/names the web's @ picker lists. Typing
     * `@` filters them; a tap inserts `@Name ` and the send body derives
     * `mentions:[botIds]` from the text, exactly like the web composer.
     */
    fun setMentionCandidates(list: List<Pair<String, String>>) {
        mentionCandidates = list
        mentionChip.visibility = if (list.isEmpty()) View.GONE else View.VISIBLE
        refreshMentionSuggestions()
    }

    /** Inserts `@Name ` at the typed `@` (or at the caret when there is none). */
    fun insertMention(name: String) {
        val text = field.text.toString()
        val caret = field.selectionStart.coerceIn(0, text.length)
        val at = text.lastIndexOf('@', (caret - 1).coerceAtLeast(0))
        val replacing = at >= 0 && at < caret && text.substring(at + 1, caret).none { it.isWhitespace() }
        val inserted = "@" + name + " "
        val next = if (replacing) {
            text.substring(0, at) + inserted + text.substring(caret)
        } else {
            text.substring(0, caret) + inserted + text.substring(caret)
        }
        setText(next)
        mentionRow.visibility = View.GONE
    }

    /** The query after the `@` before the caret, or null when no mention is being typed. */
    private fun mentionQuery(): Pair<Int, String>? {
        val text = field.text.toString()
        val caret = field.selectionStart
        if (caret < 0 || caret > text.length) return null
        val before = text.substring(0, caret)
        val at = before.lastIndexOf('@')
        if (at < 0) return null
        val query = before.substring(at + 1)
        if (query.length > 24 || query.contains('@') || query.any { it.isWhitespace() }) return null
        return at to query
    }

    private fun refreshMentionSuggestions() {
        val typed = mentionQuery()
        if (!room || mentionCandidates.isEmpty() || typed == null) {
            mentionRow.visibility = View.GONE
            updateMentionChip()
            return
        }
        val query = typed.second.trim().lowercase()
        val matches = mentionCandidates
            .filter { (_, name) -> query.isEmpty() || name.lowercase().contains(query) }
            .take(6)
        mentionRow.removeAllViews()
        if (matches.isEmpty()) {
            mentionRow.visibility = View.GONE
            updateMentionChip()
            return
        }
        for ((_, name) in matches) {
            val suggestion = chip("@" + name, theme.colors.accentText).apply {
                contentDescription = context.getString(R.string.chat_mention_insert, name)
                setOnClickListener { insertMention(name) }
            }
            mentionRow.addView(suggestion)
        }
        mentionRow.visibility = View.VISIBLE
        updateMentionChip()
    }

    /** Member ids whose `@Name` token is present in the composer text, like the web's `mentions.H.ids(text)`. */
    private fun detectedMentionIds(): List<String> {
        val text = field.text.toString()
        if (text.isEmpty() || mentionCandidates.isEmpty()) return emptyList()
        val ids = mutableListOf<String>()
        // Longest names first so "@Ann Lee" is not shadowed by "@Ann".
        for ((id, name) in mentionCandidates.sortedByDescending { it.second.length }) {
            if (name.isBlank()) continue
            val pattern = Regex(
                "(^|\\s)@" + Regex.escape(name) + "(?=\\s|$|[.,!?;:])",
                RegexOption.IGNORE_CASE,
            )
            if (pattern.containsMatchIn(text)) ids.add(id)
        }
        return ids
    }

    private fun updateMentionChip() {
        val count = detectedMentionIds().size
        mentionChip.text = if (count == 0) {
            context.getString(R.string.chat_mentions)
        } else {
            context.getString(R.string.chat_mentions_count, count)
        }
        chipPaint(mentionChip, if (count == 0) theme.colors.sublabel else theme.colors.accentText)
    }

    fun setDictation(text: String, isListening: Boolean) {
        listening = isListening
        micButton.iconTint = ColorStateList.valueOf(
            if (isListening) theme.colors.accentText else theme.colors.sublabel,
        )
        micButton.backgroundTintList = ColorStateList.valueOf(
            if (isListening) theme.theme.accentSoft() else theme.colors.surfaceInset,
        )
        micButton.contentDescription = context.getString(
            if (isListening) R.string.chat_voice_stop else R.string.chat_voice_start,
        )
        if (isListening || text.isNotEmpty()) {
            if (dictationBase.isEmpty()) dictationBase = field.text.toString().trimEnd()
            val combined = listOf(dictationBase, text.trim()).filter { it.isNotBlank() }.joinToString(" ")
            field.setText(combined)
            field.setSelection(field.text.length)
        }
        if (!isListening) dictationBase = ""
    }

    fun showMic(visible: Boolean) {
        micButton.visibility = if (visible) View.VISIBLE else View.GONE
    }

    fun setText(value: String) {
        field.setText(value)
        field.setSelection(field.text.length)
    }

    /** The current composer text; the owner persists it as the conversation draft. */
    fun text(): String = field.text.toString()

    /** Called on every composer edit so the owner can persist the draft. */
    var onTextChanged: ((String) -> Unit)? = null

    fun appendText(value: String) {
        val current = field.text.toString()
        setText(if (current.isBlank()) value else "$current $value")
    }

    fun clear() {
        field.setText("")
        dictationBase = ""
        goal = false
        refreshGoalChip()
    }

    fun focus() {
        field.requestFocus()
    }

    fun isListening(): Boolean = listening

    // ------------------------------------------------------------------ submit

    private fun submit() {
        if (busy && followUp.isBlank()) return
        val text = field.text.toString().trim()
        val ready = attachments.filter { it.ready }
        if (text.isEmpty() && ready.isEmpty()) return
        val options = ChatController.SendOptions(
            goal = goal,
            followUp = if (busy) followUp else null,
            mentions = detectedMentionIds(),
        )
        if (ready.isNotEmpty()) {
            // Attachments make the text the message body; the controller appends
            // the web composer's <attached-image/file> tags before sending.
        }
        onSendWithOptions?.invoke(text, options) ?: onSend?.invoke(text)
        clear()
    }

    private fun refreshSendButton() {
        val ready = busy || field.text.toString().trim().isNotEmpty() || attachments.any { it.ready }
        sendButton.isEnabled = ready
        sendButton.alpha = if (ready) 1f else 0.45f
    }

    // -------------------------------------------------------------------- chips

    internal fun toggleGoal() {
        goal = !goal
        refreshGoalChip()
    }

    private fun refreshGoalChip() {
        goalChip.text = context.getString(if (goal) R.string.chat_goal_on else R.string.chat_goal_off)
        chipPaint(goalChip, if (goal) theme.colors.accentText else theme.colors.sublabel)
    }

    private fun setFollowUp(value: String) {
        followUp = value
        refreshFollowUpPaint()
    }

    private fun refreshFollowUpPaint() {
        val selected = if (followUp == ChatController.FollowUp.STEER.wire) steerChip else queueChip
        if (!selected.isChecked) selected.isChecked = true
    }

    private fun refreshChipsVisibility() {
        chipsRow.visibility = View.VISIBLE
    }

    private fun refreshSlashHint() {
        val text = field.text.toString()
        if (text == "/" && !busy) onSlashCommands?.invoke()
    }

    private fun chip(label: CharSequence, tint: Int): MaterialButton =
        OmbM3Components.button(
            context = context,
            theme = theme.theme,
            label = label,
            tone = OmbButtonTone.TONAL,
            heightDp = 36,
            cornerRadiusDp = OmbRadius.PILL,
        ).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                theme.dp(36),
            ).apply { marginEnd = theme.dp(6) }
            setTextColor(tint)
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 13f)
        }

    private fun chipPaint(view: TextView, color: Int) {
        view.setTextColor(color)
        if (view is MaterialButton) {
            val active = color == theme.colors.accentText
            view.backgroundTintList = ColorStateList.valueOf(
                if (active) theme.theme.accentSoft() else theme.colors.surfaceInset,
            )
            view.setStrokeColor(
                ColorStateList.valueOf(
                    if (active) theme.theme.withAlpha(theme.colors.accentText, 0.24f)
                    else theme.colors.hairline,
                ),
            )
            view.setStrokeWidth(theme.dp(1))
        }
    }

    private fun imageFallbackIcon(): ImageView = ImageView(context).apply {
        setImageResource(R.drawable.ic_photo)
        imageTintList = ColorStateList.valueOf(theme.colors.faint)
    }

    private fun shortName(name: String): String =
        if (name.length > 18) name.take(16) + "\u2026" else name
}
