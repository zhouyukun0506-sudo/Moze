package com.openmausbot.android.feature.chat

import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.LinearLayout
import com.google.android.material.button.MaterialButton
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.R

/**
 * Renders the bot's ask-card messages natively.
 *
 * Two wire families share the `card` field on a `kind:"options"` message:
 *  - approval / permission requests (`card.tool`, `card.requestId`): the person
 *    allows or denies the action the bot is about to take;
 *  - question / option cards (`card.options`, `card.requestId`): the person taps
 *    one answer or types their own.
 *
 * Both answer `POST /api/threads/<thread>/respond` with the body the WebView's
 * answerCard dispatch sends (`requestId`, `behavior` = allow|deny|answer,
 * `message`, `always`), so an answer given here is the same answer given there.
 */
/** One card decision, shaped like the web's `decideRequest` dispatch. */
internal data class ChatDecision(
    val requestId: String,
    val behavior: String,
    val message: String? = null,
    /** "Allow this session": the web's `always` for a card without an allow key. */
    val always: Boolean = false,
    /** "Always allow this command": the web's `rememberCommand`. */
    val rememberCommand: Boolean = false,
    /** "Always allow this tool": the web's `alwaysAllow.key` (persisted bot grant). */
    val allowKey: String? = null,
)

internal class ChatCardHost(
    val context: android.content.Context,
    val theme: ChatTheme,
    val inRoom: Boolean,
    val onRespond: (ChatDecision) -> Unit,
    val onDismiss: ((ChatMsg) -> Unit)?,
    /** Cancels the running turn, like the web approval card's "Cancel turn". */
    val onCancelTurn: (() -> Unit)? = null,
)

internal object ChatCards {

    /** The refusal text the web sends with a Deny decision (verbatim, for the model). */
    const val DENY_MESSAGE = "Denied by the user."

    fun render(container: LinearLayout, host: ChatCardHost, message: ChatMsg) {
        val card = message.card ?: return
        val theme = host.theme
        val shell = LinearLayout(host.context).apply {
            orientation = LinearLayout.VERTICAL
            background = if (card.isPending) {
                OmbM3Components.surface(
                    host.context,
                    theme.theme.accentSoft(),
                    OmbRadius.CARD,
                    theme.theme.withAlpha(theme.colors.accentText, 0.18f),
                )
            } else {
                theme.card(theme.colors.surfaceRaised, OmbRadius.CARD)
            }
            elevation = theme.dp(1).toFloat()
            setPadding(theme.dp(14), theme.dp(12), theme.dp(14), theme.dp(12))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = theme.dp(8)
                bottomMargin = theme.dp(4)
            }
        }
        shell.addView(header(host, message, card))
        val subtitle = card.subtitle?.takeIf { it.isNotBlank() }
        if (subtitle != null) {
            shell.addView(theme.textView(subtitle, theme.colors.sublabel, theme.type.footnote).apply {
                setLineSpacing(theme.dpFloat(2), 1f)
                setPadding(0, theme.dp(2), 0, 0)
            })
        }
        val detail = card.detail?.takeIf { it.isNotBlank() && !isTrivialDetail(card) }
        if (detail != null) {
            shell.addView(theme.textView(detail, theme.colors.label, theme.type.mono(11.5f)).apply {
                typeface = theme.monoTypeface()
                setTextIsSelectable(true)
                background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
                setPadding(theme.dp(10), theme.dp(8), theme.dp(10), theme.dp(8))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = theme.dp(8) }
            })
        }
        val questions = card.questions
        if (questions != null && questions.length() > 0) {
            renderQuestions(shell, host, message, card, questions)
        } else if (card.isPending && card.requestId != null) {
            if (card.isApproval) renderApprovalButtons(shell, host, message, card)
            else renderOptions(shell, host, message, card)
        } else {
            shell.addView(statusLine(host, card))
        }
        if (card.isPending && card.requestId == null) {
            // A card the server cannot resolve (legacy payload) stays readable text.
            shell.addView(
                theme.textView(host.context.getString(R.string.chat_card_no_request), theme.colors.faint, theme.type.caption),
            )
        }
        container.addView(shell)
    }

    private fun header(host: ChatCardHost, message: ChatMsg, card: ChatCard): View {
        val theme = host.theme
        val row = LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val icon = android.widget.ImageView(host.context).apply {
            setImageResource(R.drawable.ic_shield)
            imageTintList = android.content.res.ColorStateList.valueOf(
                when {
                    card.answered == "deny" || card.expired || card.stopped -> theme.colors.faint
                    card.answered != null -> theme.colors.success
                    else -> theme.colors.accentText
                },
            )
            setPadding(theme.dp(2), theme.dp(2), theme.dp(2), theme.dp(2))
        }
        row.addView(icon, LinearLayout.LayoutParams(theme.dp(18), theme.dp(18)).apply {
            marginEnd = theme.dp(8)
        })
        val title = card.title?.takeIf { it.isNotBlank() }
            ?: if (card.isApproval) {
                host.context.getString(R.string.chat_card_wants_to_use, card.tool ?: message.senderName ?: "")
            } else {
                host.context.getString(R.string.chat_card_question_title)
            }
        val view = theme.textView(title, theme.colors.label, theme.type.body).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setLineSpacing(theme.dpFloat(2), 1f)
        }
        row.addView(view, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        return row
    }

    private fun renderApprovalButtons(shell: LinearLayout, host: ChatCardHost, message: ChatMsg, card: ChatCard) {
        val theme = host.theme
        val requestId = card.requestId ?: return
        val row = LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, theme.dp(10), 0, 0)
        }
        val allow = pill(host, host.context.getString(R.string.chat_card_allow), primary = true)
        allow.setOnClickListener { host.onRespond(ChatDecision(requestId, "allow")) }
        row.addView(allow, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val deny = pill(host, host.context.getString(R.string.chat_card_deny), primary = false, danger = true)
        // The web sends this exact refusal text to the model on Deny.
        deny.setOnClickListener { host.onRespond(ChatDecision(requestId, "deny", DENY_MESSAGE)) }
        row.addView(deny, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = theme.dp(8)
        })
        shell.addView(row)
        if (!host.inRoom && card.canAlwaysAllow) {
            // Three web shapes: a saved tool grant, a command-allowlist entry, or
            // "for this session". The card carries at most one of them.
            val label = when {
                card.allowKey != null -> host.context.getString(R.string.chat_card_always_allow)
                card.commandAllowlistCommand != null -> host.context.getString(R.string.chat_card_always_allow_command)
                else -> host.context.getString(R.string.chat_card_allow_session)
            }
            val always = OmbM3Components.button(
                host.context,
                theme.theme,
                label,
                tone = OmbButtonTone.TEXT,
                heightDp = 40,
            ).apply { contentDescription = label }
            always.setOnClickListener {
                host.onRespond(
                    ChatDecision(
                        requestId = requestId,
                        behavior = "allow",
                        always = card.allowKey == null && card.commandAllowlistCommand == null && card.allowSession,
                        rememberCommand = card.commandAllowlistCommand != null,
                        allowKey = card.allowKey,
                    ),
                )
            }
            shell.addView(always)
        }
        val cancelTurn = host.onCancelTurn
        if (cancelTurn != null && !host.inRoom) {
            // The web's permission card offers cancelling the turn ("Not now"
            // on a question card is the dismiss path instead).
            val cancel = OmbM3Components.button(
                host.context,
                theme.theme,
                host.context.getString(R.string.chat_card_cancel_turn),
                tone = OmbButtonTone.TEXT,
                heightDp = 40,
            )
            cancel.setOnClickListener { cancelTurn.invoke() }
            shell.addView(cancel)
        } else {
            val dismiss = host.onDismiss
            if (dismiss != null && !host.inRoom) {
                val close = OmbM3Components.button(
                    host.context,
                    theme.theme,
                    host.context.getString(R.string.chat_card_dismiss),
                    tone = OmbButtonTone.TEXT,
                    heightDp = 40,
                )
                close.setOnClickListener { dismiss.invoke(message) }
                shell.addView(close)
            }
        }
    }

    private fun renderOptions(shell: LinearLayout, host: ChatCardHost, message: ChatMsg, card: ChatCard) {
        val theme = host.theme
        val requestId = card.requestId ?: return
        for (option in card.options) {
            val button = optionButton(host, option) {
                host.onRespond(ChatDecision(requestId, "answer", option))
            }
            shell.addView(button, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(6) })
        }
        if (!card.fixedOptions) {
            val row = LinearLayout(host.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, theme.dp(10), 0, 0)
            }
            val field = EditText(host.context).apply {
                hint = host.context.getString(R.string.chat_card_custom_answer)
                setHintTextColor(theme.colors.faint)
                setTextColor(theme.colors.label)
                textSize = 14f
                background = theme.pill(theme.colors.surfaceInset)
                setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(8))
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            val send = pill(host, host.context.getString(R.string.chat_card_answer), primary = true)
            send.setOnClickListener {
                val text = field.text.toString().trim()
                if (text.isNotEmpty()) host.onRespond(ChatDecision(requestId, "answer", text))
            }
            row.addView(field)
            row.addView(send, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { marginStart = theme.dp(8) })
            shell.addView(row)
        }
        if (!host.inRoom && card.requestType == "question") {
            val dismiss = host.onDismiss ?: return
            val close = OmbM3Components.button(
                host.context,
                theme.theme,
                host.context.getString(R.string.chat_card_dismiss),
                tone = OmbButtonTone.TEXT,
                heightDp = 40,
            )
            close.setOnClickListener { dismiss.invoke(message) }
            shell.addView(close)
        }
    }

    private fun renderQuestions(
        shell: LinearLayout,
        host: ChatCardHost,
        message: ChatMsg,
        card: ChatCard,
        questions: org.json.JSONArray,
    ) {
        val theme = host.theme
        val requestId = card.requestId ?: return
        for (index in 0 until questions.length()) {
            val question = questions.optJSONObject(index) ?: continue
            val prompt = question.optString("question").ifBlank { question.optString("header") }
            if (prompt.isNotBlank()) {
                shell.addView(theme.textView(prompt, theme.colors.label, theme.type.body).apply {
                    setPadding(0, theme.dp(4), 0, theme.dp(2))
                })
            }
            val options = question.optJSONArray("options") ?: continue
            for (optionIndex in 0 until options.length()) {
                val option = options.optJSONObject(optionIndex) ?: continue
                val label = option.optString("label").ifBlank { option.optString("text") }
                if (label.isBlank()) continue
                val button = optionButton(host, label) {
                    host.onRespond(ChatDecision(requestId, "answer", label))
                }
                shell.addView(button, LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = theme.dp(6) })
            }
        }
        val row = LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, theme.dp(10), 0, 0)
        }
        val field = EditText(host.context).apply {
            hint = host.context.getString(R.string.chat_card_custom_answer)
            setHintTextColor(theme.colors.faint)
            setTextColor(theme.colors.label)
            textSize = 14f
            background = theme.pill(theme.colors.surfaceInset)
            setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(8))
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val send = pill(host, host.context.getString(R.string.chat_card_answer), primary = true)
        send.setOnClickListener {
            val text = field.text.toString().trim()
            if (text.isNotEmpty()) host.onRespond(ChatDecision(requestId, "answer", text))
        }
        row.addView(field)
        row.addView(send, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { marginStart = theme.dp(8) })
        shell.addView(row)
    }

    private fun statusLine(host: ChatCardHost, card: ChatCard): View {
        val theme = host.theme
        val text = when {
            card.stopped -> host.context.getString(R.string.chat_card_stopped)
            card.expired -> host.context.getString(R.string.chat_card_expired)
            card.answered == "deny" -> host.context.getString(R.string.chat_card_denied)
            card.answered == "allow" -> host.context.getString(R.string.chat_card_allowed)
            card.dismissed -> host.context.getString(R.string.chat_card_dismissed)
            card.answeredText != null -> host.context.getString(R.string.chat_card_answered, card.answeredText)
            card.answered != null -> host.context.getString(R.string.chat_card_answered, card.answered)
            else -> host.context.getString(R.string.chat_card_closed)
        }
        val color = when {
            card.stopped || card.expired || card.dismissed -> theme.colors.faint
            card.answered == "deny" -> theme.colors.danger
            else -> theme.colors.success
        }
        return theme.textView(text, color, theme.type.footnote).apply {
            setPadding(0, theme.dp(8), 0, 0)
        }
    }

    private fun optionButton(host: ChatCardHost, label: String, onClick: () -> Unit): MaterialButton =
        OmbM3Components.button(
            context = host.context,
            theme = host.theme.theme,
            label = label,
            tone = OmbButtonTone.TONAL,
            heightDp = 48,
            cornerRadiusDp = OmbRadius.MD,
            onClick = onClick,
        ).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(host.theme.dp(16), 0, host.theme.dp(16), 0)
            maxLines = 3
        }

    private fun pill(host: ChatCardHost, label: String, primary: Boolean, danger: Boolean = false): MaterialButton {
        val theme = host.theme
        return OmbM3Components.button(
            host.context,
            theme.theme,
            label,
            tone = if (primary) OmbButtonTone.FILLED else OmbButtonTone.TONAL,
            heightDp = 44,
            cornerRadiusDp = OmbRadius.PILL,
        ).apply {
            if (danger && !primary) {
                backgroundTintList = android.content.res.ColorStateList.valueOf(
                    theme.theme.withAlpha(theme.colors.danger, if (theme.theme.dark) 0.22f else 0.14f),
                )
                setTextColor(theme.colors.danger)
            }
        }
    }

    private fun isTrivialDetail(card: ChatCard): Boolean {
        val detail = card.detail ?: return true
        return detail.length < 3
    }
}
