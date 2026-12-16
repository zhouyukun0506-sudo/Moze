package com.openmausbot.android.feature.chat

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.openmausbot.android.OmbMotion
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.R
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * The conversation screen: header, transcript, live assistant text and composer.
 *
 * Wave 1 drew text, markdown, compaction and collapsed tool rows. Wave 2 adds
 * the rest of the web transcript natively: Intelligence-UI widgets (both the
 * fenced `intelligence-ui` spec and the server's `kind:"widget"` tree),
 * approval/question cards, inline image attachments and file chips, rich tool
 * renderers (diff, terminal, browser, pretty JSON), room sender names, and the
 * composer's model/goal/steer/mention/slash controls.
 */
internal class ChatThreadPage(
    private val context: Context,
    private val theme: ChatTheme,
    private val onBack: () -> Unit,
    private val onMenu: () -> Unit,
    private val onStop: () -> Unit,
    private val onAttach: () -> Unit,
    private val onSend: (String, ChatController.SendOptions) -> Unit,
    private val onRespond: (ChatDecision) -> Unit,
    private val onCancelTurn: () -> Unit,
    /** Where this row sits among branch versions (null for linear rows). */
    private val onBranchInfo: (String) -> ChatController.BranchInfo?,
    private val onSwitchBranch: (String) -> Unit,
    private val onDismissCard: (ChatMsg) -> Unit,
    private val onQueueSteer: (String) -> Unit,
    private val onQueueCancel: (String) -> Unit,
    private val onPickModel: () -> Unit,
    private val onSlashCommands: () -> Unit,
    private val onMentions: () -> Unit,
    private val onMicToggle: () -> Unit,
    private val onCopy: (String) -> Unit,
    private val onPressWidget: (String, String, Int, JSONObject?) -> Unit,
    private val onPrompt: (String) -> Unit,
    private val onRemoveAttachment: (String) -> Unit,
    /** Long-press on a message row; return true when a menu was shown. */
    private val onMessageLongPress: ((ChatMsg) -> Boolean)? = null,
    /** Overflow menu for secondary composer actions (goal, commands). */
    private val onMore: (() -> Unit)? = null,
) : LinearLayout(context) {

    private var retryCard: LinearLayout? = null
    private var retryDetails: LinearLayout? = null
    private var retryLabel: TextView? = null
    private var retryCount = 0

    private val main = Handler(Looper.getMainLooper())
    private val api = ChatApi(context)
    private val toolIo = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "omb-chat-tool") }
    private val imageIo = Executors.newFixedThreadPool(2) { runnable -> Thread(runnable, "omb-chat-image") }

    private val topBar: LinearLayout
    private val titleView: TextView
    private val statusView: TextView
    private val avatarHost: FrameLayout
    private val messagesColumn: LinearLayout
    private val scroll: ScrollView
    private val streamingBubble: LinearLayout
    private val streamingText: TextView
    private val busyRow: LinearLayout
    private val busyLabel: TextView
    private val banner: TextView
    private val queueBar: LinearLayout
    private val queueLabel: TextView
    private val queueSteer: TextView
    private val queueCancel: TextView
    val composer: ChatComposer

    private var bot: ChatBot? = null
    private var group: ChatGroup? = null
    private var thread: ChatThread? = null
    private var busy = false
    private var streaming = ""
    private var lastDayKey = 0L
    private var streamingShown = false
    private val expandedTools = mutableSetOf<String>()
    private val toolOutputs = mutableMapOf<String, String>()
    private val pendingToolFetch = mutableSetOf<String>()
    private val imageCache = HashMap<String, Bitmap?>()
    private var emptyView: TextView? = null
    private var pendingHighlight: String? = null
    private var pendingMessageId: String? = null

    fun setHighlight(query: String?, messageId: String? = null) {
        pendingHighlight = query?.trim()?.takeIf { it.isNotEmpty() }
        pendingMessageId = messageId?.trim()?.takeIf { it.isNotEmpty() }
    }
    private var busyPulse: Runnable? = null
    private var lastModelLabel: String? = null
    private var lastMentions: List<Pair<String, String>> = emptyList()
    private var lastAttachments: List<ChatController.PendingAttachment> = emptyList()
    private var lastQueued: List<ChatController.QueuedSend> = emptyList()

    init {
        orientation = VERTICAL
        setBackgroundColor(theme.colors.surface)
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )

        topBar = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(4), 0, theme.dp(4), 0)
        }
        val back = OmbM3Components.iconButton(
            context,
            theme.theme,
            R.drawable.ic_chevron_left,
            context.getString(R.string.chat_native_back),
            tone = com.openmausbot.android.OmbButtonTone.TEXT,
            onClick = onBack,
        )
        topBar.addView(back, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
        avatarHost = FrameLayout(context).apply {
            layoutParams = LinearLayout.LayoutParams(theme.dp(34), theme.dp(34)).apply { marginEnd = theme.dp(10) }
        }
        topBar.addView(avatarHost)
        val titleColumn = LinearLayout(context).apply {
            orientation = VERTICAL
            gravity = Gravity.CENTER_VERTICAL
        }
        titleView = theme.textView("", theme.colors.label, theme.type.subheadline).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            theme.singleLine(this)
        }
        statusView = theme.textView("", theme.colors.faint, theme.type.caption).apply {
            theme.singleLine(this)
        }
        titleColumn.addView(titleView)
        titleColumn.addView(statusView)
        topBar.addView(titleColumn, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val menuButton = OmbM3Components.iconButton(
            context,
            theme.theme,
            R.drawable.ic_more,
            context.getString(R.string.chat_thread_menu),
            tone = com.openmausbot.android.OmbButtonTone.TEXT,
            onClick = onMenu,
        )
        topBar.addView(menuButton, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
        addView(topBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(56)))

        banner = theme.textView("", theme.colors.warning, theme.type.footnote).apply {
            visibility = GONE
            setPadding(theme.dp(16), theme.dp(6), theme.dp(16), theme.dp(6))
            background = theme.pill(theme.colors.surfaceInset)
            gravity = Gravity.CENTER
        }
        addView(banner, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            marginStart = theme.dp(10)
            marginEnd = theme.dp(10)
        })

        queueBar = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = GONE
            background = theme.card(theme.colors.surfaceRaised, OmbRadius.TILE)
            setPadding(theme.dp(12), theme.dp(6), theme.dp(8), theme.dp(6))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                marginStart = theme.dp(10)
                marginEnd = theme.dp(10)
                topMargin = theme.dp(6)
            }
        }
        queueLabel = theme.textView("", theme.colors.sublabel, theme.type.caption).apply {
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        }
        queueBar.addView(queueLabel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        queueSteer = theme.textView(context.getString(R.string.chat_queue_steer), theme.colors.accentText, theme.type.caption).apply {
            setPadding(theme.dp(8), theme.dp(6), theme.dp(8), theme.dp(6))
            isClickable = true
        }
        queueBar.addView(queueSteer)
        queueCancel = theme.textView(context.getString(R.string.chat_queue_cancel), theme.colors.faint, theme.type.caption).apply {
            setPadding(theme.dp(8), theme.dp(6), theme.dp(8), theme.dp(6))
            isClickable = true
        }
        queueBar.addView(queueCancel)
        addView(queueBar)

        scroll = ScrollView(context).apply {
            isFillViewport = true
            clipToPadding = false
            setPadding(theme.dp(12), theme.dp(4), theme.dp(12), theme.dp(8))
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        }
        messagesColumn = LinearLayout(context).apply {
            orientation = VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }

        // Live assistant text: a bot bubble that grows as the model writes.
        streamingBubble = LinearLayout(context).apply {
            orientation = VERTICAL
            visibility = GONE
            background = theme.bubbleBot()
            setPadding(theme.dp(14), theme.dp(10), theme.dp(14), theme.dp(10))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = theme.dp(6)
                bottomMargin = theme.dp(6)
            }
        }
        streamingText = theme.textView("", theme.colors.label, theme.type.body).apply {
            setTextSize(15f)
            setLineSpacing(theme.dpFloat(3), 1.08f)
        }
        streamingBubble.addView(streamingText)
        messagesColumn.addView(streamingBubble)

        // The "working" placeholder before the first delta arrives.
        busyRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = GONE
            setPadding(theme.dp(14), theme.dp(10), theme.dp(14), theme.dp(10))
            background = theme.bubbleBot()
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = theme.dp(6)
                bottomMargin = theme.dp(6)
            }
        }
        busyLabel = theme.textView(context.getString(R.string.chat_native_working), theme.colors.sublabel, theme.type.body)
        busyRow.addView(busyLabel)
        messagesColumn.addView(busyRow)

        scroll.addView(messagesColumn, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        addView(scroll)

        composer = ChatComposer(context, theme).apply {
            onSendWithOptions = { text, options -> onSend(text, options) }
            onStop = { onStop() }
            onAttach = { onAttach() }
            onPickModel = { onPickModel() }
            onSlashCommands = { onSlashCommands() }
            onMore = { this@ChatThreadPage.onMore?.invoke() }
            onMentions = { onMentions() }
            onMicToggle = { onMicToggle() }
            onRemoveAttachment = { id -> onRemoveAttachment(id) }
        }
        addView(composer)

        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            topBar.setPadding(theme.dp(4) + bars.left, bars.top, theme.dp(4) + bars.right, 0)
            if ((topBar.layoutParams as LinearLayout.LayoutParams).height != bars.top + theme.dp(56)) {
                (topBar.layoutParams as LinearLayout.LayoutParams).height = bars.top + theme.dp(56)
                topBar.layoutParams = topBar.layoutParams
            }
            composer.setPadding(
                theme.dp(10) + bars.left,
                theme.dp(4),
                theme.dp(10) + bars.right,
                theme.dp(8) + maxOf(bars.bottom, ime.bottom),
            )
            insets
        }
    }

    fun destroy() {
        stopBusyPulse()
        toolIo.shutdownNow()
        imageIo.shutdownNow()
    }

    // ------------------------------------------------------------------ header

    fun setBot(bot: ChatBot) {
        this.bot = bot
        this.group = null
        renderTitle()
        composer.bindTarget(bot.name, isRoom = false)
        renderAvatar(bot.name, bot.color)
        renderStatus()
        applyModelLabel(bot.modelLabel)
    }

    fun setGroup(group: ChatGroup) {
        this.group = group
        this.bot = null
        renderTitle()
        composer.bindTarget(group.name, isRoom = true)
        lastMentions = group.memberIds.zip(group.memberNames)
        composer.setMentionCandidates(lastMentions)
        renderAvatar(group.name, null)
        renderStatus()
    }

    fun setThread(thread: ChatThread?) {
        this.thread = thread
        renderTitle()
        renderStatus()
    }

    /** The conversation title is the header; the owner name moves to the status line. */
    private fun renderTitle() {
        val owner = group?.name ?: bot?.name.orEmpty()
        titleView.text = thread?.title?.takeIf { it.isNotBlank() } ?: owner
    }

    fun setConnection(connected: Boolean, detail: String?) {
        banner.visibility = if (connected) View.GONE else View.VISIBLE
        if (!connected) {
            banner.text = when (detail) {
                ChatApi.CONN_RECONNECTING -> context.getString(R.string.chat_native_reconnecting)
                else -> context.getString(R.string.chat_native_offline)
            }
        }
    }

    fun showError(text: String) {
        banner.visibility = View.VISIBLE
        banner.text = text
        main.removeCallbacks(hideBanner)
        main.postDelayed(hideBanner, 5000)
    }

    private val hideBanner = Runnable {
        if (streaming.isEmpty() && busy) return@Runnable
        banner.visibility = View.GONE
    }

    fun setBusy(running: Boolean) {
        busy = running
        composer.setBusy(running)
        renderBusy()
    }

    fun setModelLabel(label: String?) {
        applyModelLabel(label)
    }

    private fun applyModelLabel(label: String?) {
        lastModelLabel = label
        composer.setModelLabel(label)
    }

    fun setAttachments(items: List<ChatController.PendingAttachment>) {
        lastAttachments = items
        composer.setAttachments(items)
    }

    fun setDictation(text: String, listening: Boolean) {
        composer.setDictation(text, listening)
    }

    fun setMentions(list: List<Pair<String, String>>) {
        lastMentions = list
        composer.setMentionCandidates(list)
    }

    fun availableMentions(): List<Pair<String, String>> = lastMentions

    fun setQueued(items: List<ChatController.QueuedSend>) {
        lastQueued = items
        queueBar.visibility = if (items.isEmpty()) View.GONE else View.VISIBLE
        val first = items.firstOrNull() ?: return
        queueLabel.text = if (items.size == 1) {
            context.getString(R.string.chat_queue_one, first.text.take(90))
        } else {
            context.getString(R.string.chat_queue_many, items.size, first.text.take(60))
        }
        queueSteer.setOnClickListener { onQueueSteer(first.queueId) }
        queueCancel.setOnClickListener { onQueueCancel(first.queueId) }
    }

    // ------------------------------------------------------------- transcript

    fun setMessages(messages: List<ChatMsg>) {
        expandedTools.clear()
        messagesColumn.removeAllViews()
        lastDayKey = 0L
        var highlightedView: View? = null
        val needle = pendingHighlight
        val targetMsgId = pendingMessageId
        var index = 0
        while (index < messages.size) {
            val message = messages[index]
            if (isRetryStatus(message)) {
                var end = index
                while (end < messages.size && isRetryStatus(messages[end])) end += 1
                appendRetryGroup(messages.subList(index, end))
                index = end
                continue
            }
            val added = appendRowAndReturn(message)
            val idMatch = targetMsgId != null && message.id == targetMsgId
            val textMatch = targetMsgId == null && needle != null && message.text.contains(needle, ignoreCase = true)
            if (added != null && highlightedView == null && (idMatch || textMatch)) {
                highlightedView = added
                added.background = com.openmausbot.android.OmbM3Components.surface(
                    context,
                    theme.theme.withAlpha(theme.colors.accent, 0.14f),
                    com.openmausbot.android.OmbRadius.CARD,
                    theme.colors.accent,
                    2,
                )
            }
            index += 1
        }
        messagesColumn.addView(streamingBubble)
        messagesColumn.addView(busyRow)
        streamingShown = false
        applyStreaming()
        renderBusy()
        renderEmptyState(messages)
        if (highlightedView != null) {
            val targetView = highlightedView
            pendingHighlight = null
            pendingMessageId = null
            scroll.post {
                val y = (targetView.top - theme.dp(32)).coerceAtLeast(0)
                scroll.smoothScrollTo(0, y)
            }
        } else {
            scrollToBottom(animated = false)
        }
    }

    fun appendMessage(message: ChatMsg) {
        if (message.isDigest) return
        if (isRetryStatus(message)) {
            appendRetryAttempt(message)
            return
        }
        val atBottom = nearBottom()
        hiddenEmptyState()
        var insertAt = (messagesColumn.indexOfChild(streamingBubble)).coerceAtLeast(0)
        val dayKey = theme.dayKey(message.at)
        if (dayKey != lastDayKey && dayKey != 0L) {
            lastDayKey = dayKey
            messagesColumn.addView(daySeparator(message.at), insertAt)
            insertAt += 1
        }
        messagesColumn.addView(buildRow(message), insertAt)
        if (atBottom) scrollToBottom(animated = true)
    }

    fun setStreaming(text: String) {
        streaming = text
        applyStreaming()
        if (streaming.isNotEmpty()) scrollToBottom(animated = false)
    }

    private fun renderEmptyState(messages: List<ChatMsg>) {
        val empty = emptyView ?: theme.textView(
            context.getString(R.string.chat_thread_empty),
            theme.colors.faint,
            theme.type.body,
        ).apply {
            gravity = Gravity.CENTER
            setPadding(theme.dp(20), theme.dp(60), theme.dp(20), theme.dp(20))
            emptyView = this
        }
        if (messages.isEmpty()) {
            if (empty.parent == null) {
                val index = (messagesColumn.indexOfChild(streamingBubble)).coerceAtLeast(0)
                messagesColumn.addView(empty, index)
            }
            empty.visibility = View.VISIBLE
        } else {
            empty.visibility = View.GONE
        }
    }

    private fun hiddenEmptyState() {
        emptyView?.visibility = View.GONE
    }

    // ------------------------------------------------------------------ rows

    private fun appendRowAndReturn(message: ChatMsg): View? {
        if (message.isDigest) return null
        hiddenEmptyState()
        val dayKey = theme.dayKey(message.at)
        if (dayKey != lastDayKey && dayKey != 0L) {
            lastDayKey = dayKey
            messagesColumn.addView(daySeparator(message.at))
        }
        val row = buildRow(message)
        messagesColumn.addView(row)
        branchBar(message)?.let { messagesColumn.addView(it) }
        return row
    }

    /**
     * Branch arrows for a row that has sibling versions, the web's `‹ n/m ›`
     * control. Hidden in rooms (the server has no group branch endpoint).
     */
    private fun branchBar(message: ChatMsg): View? {
        if (group != null) return null
        val info = onBranchInfo(message.id) ?: return null
        if (info.count <= 1) return null
        val bar = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, theme.dp(1), 0, theme.dp(3))
        }
        fun control(label: CharSequence, description: String, enabled: Boolean, onClick: () -> Unit): TextView {
            val view = theme.textView(label, if (enabled) theme.colors.accentText else theme.colors.faint, theme.type.caption)
            view.setPadding(theme.dp(8), theme.dp(4), theme.dp(8), theme.dp(4))
            view.contentDescription = description
            view.isClickable = enabled
            if (enabled) view.setOnClickListener { onClick() }
            return view
        }
        bar.addView(control("\u2039", context.getString(R.string.chat_branch_prev), info.prevId != null) {
            info.prevId?.let(onSwitchBranch)
        })
        bar.addView(
            theme.textView(
                context.getString(R.string.chat_branch_position, info.index + 1, info.count),
                theme.colors.faint,
                theme.type.caption,
            ),
        )
        bar.addView(control("\u203a", context.getString(R.string.chat_branch_next), info.nextId != null) {
            info.nextId?.let(onSwitchBranch)
        })
        return bar
    }

    private fun daySeparator(at: Long): View {
        val label = theme.textView(theme.daySeparator(at), theme.colors.faint, theme.type.caption)
        label.gravity = Gravity.CENTER
        label.letterSpacing = 0.04f
        label.layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply {
            topMargin = theme.dp(12)
            bottomMargin = theme.dp(8)
        }
        return label
    }

    /** Retry status rows (`retrying — attempt 2/3 …`) merge into one expandable card. */
    private fun isRetryStatus(message: ChatMsg): Boolean {
        if (!message.isActivity) return false
        val tool = message.tool ?: return false
        val name = tool.name.lowercase()
        val summary = (tool.summary ?: message.text).lowercase()
        return name.contains("retry") || summary.startsWith("retrying")
    }

    private fun appendRetryGroup(attempts: List<ChatMsg>) {
        retryCard = null
        retryDetails = null
        retryLabel = null
        retryCount = 0
        for (attempt in attempts) appendRetryAttempt(attempt)
    }

    private fun appendRetryAttempt(message: ChatMsg) {
        var card = retryCard
        if (card == null || card.parent == null) {
            val built = LinearLayout(context).apply {
                orientation = VERTICAL
                background = theme.interactiveSurface(theme.colors.surfaceInset, OmbRadius.MD)
                setPadding(theme.dp(12), theme.dp(10), theme.dp(12), theme.dp(10))
                minimumHeight = theme.dp(48)
                elevation = theme.dp(1).toFloat()
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = theme.dp(6) }
            }
            val header = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val chevron = theme.textView("\u203A", theme.colors.faint, theme.type.caption)
            chevron.setPadding(0, 0, theme.dp(6), 0)
            header.addView(chevron)
            val label = theme.textView("", theme.colors.sublabel, theme.type.footnote)
            retryLabel = label
            header.addView(label, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            built.addView(header)
            val details = LinearLayout(context).apply { orientation = VERTICAL; visibility = View.GONE }
            built.addView(details)
            retryDetails = details
            retryCard = built
            var expanded = false
            built.isClickable = true
            built.isFocusable = true
            OmbM3Components.installFocusRing(built, theme.theme, OmbRadius.MD)
            built.setOnClickListener {
                expanded = !expanded
                details.visibility = if (expanded) View.VISIBLE else View.GONE
                chevron.rotation = if (expanded) 90f else 0f
            }
            messagesColumn.addView(built)
            card = built
        }
        retryCount += 1
        retryLabel?.text = context.getString(R.string.chat_retry_group, retryCount)
        val summary = message.tool?.summary ?: message.text
        if (summary.isNotBlank()) {
            retryDetails?.addView(
                theme.textView(summary, theme.colors.sublabel, theme.type.footnote).apply {
                    setPadding(0, theme.dp(8), 0, 0)
                },
            )
        }
    }

    private fun buildRow(message: ChatMsg): View {
        if (message.isText && message.isUser && isAutoRetryNote(message.text)) {
            return autoRetryNote(message)
        }
        val row = when {
            message.isCompaction -> compactionRow(message)
            message.hasImage -> imageMessageRow(message)
            message.isOptions -> cardRow(message)
            message.isWidget -> widgetRow(message)
            message.isActivity -> ChatToolViews.build(toolHost(message))
            message.isText && message.isUser -> userRow(message)
            message.isText -> botRow(message)
            else -> fallbackRow(message)
        }
        val longPress = onMessageLongPress
        if (longPress != null && message.text.isNotBlank()) {
            row.isLongClickable = true
            row.setOnLongClickListener { longPress(message) }
        }
        return row
    }

    private fun cardRow(message: ChatMsg): View {
        val column = LinearLayout(context).apply { orientation = VERTICAL }
        val host = ChatCardHost(
            context = context,
            theme = theme,
            inRoom = group != null,
            onRespond = { decision -> onRespond(decision) },
            onDismiss = { cardMessage -> onDismissCard(cardMessage) },
            onCancelTurn = onCancelTurn,
        )
        ChatCards.render(column, host, message)
        if (column.childCount == 0) return fallbackRow(message)
        return column
    }

    private fun widgetRow(message: ChatMsg): View {
        val widget = message.widget ?: return fallbackRow(message)
        val column = LinearLayout(context).apply { orientation = VERTICAL }
        ChatIui.renderWidgetTree(column, iuiHost(message, widget.rev), widget)
        if (column.childCount == 0) return fallbackRow(message)
        return column
    }

    private fun iuiHost(message: ChatMsg, rev: Int = 0): ChatIuiHost = ChatIuiHost(
        context = context,
        theme = theme,
        stateKey = "iui-" + message.id,
        onSend = { prompt -> onPrompt(prompt) },
        onPressWidget = { ref, values -> onPressWidget(message.id, ref, rev, values) },
        onCopy = onCopy,
        onOpenHtml = { title, html, split ->
            com.openmausbot.android.IuiHtmlSandbox.open(context, title, html, split)
        },
    )

    private fun toolHost(message: ChatMsg): ChatToolHost = ChatToolHost(
        context = context,
        theme = theme,
        message = message,
        initialOutput = toolOutputs[message.id],
        toolOutput = { toolOutputs[it] ?: "" },
        fetchOutput = { callback -> fetchToolOutput(message, callback) },
        onCopy = onCopy,
    )

    /** The app-generated "auto retry" explanation the web also keeps out of the transcript. */
    private fun isAutoRetryNote(text: String): Boolean =
        text.startsWith("[From OpenMausBot", ignoreCase = true) && text.contains("retry", ignoreCase = true)

    private fun autoRetryNote(message: ChatMsg): View {
        val card = LinearLayout(context).apply {
            orientation = VERTICAL
            background = theme.interactiveSurface(theme.colors.surfaceInset, OmbRadius.MD)
            setPadding(theme.dp(12), theme.dp(10), theme.dp(12), theme.dp(10))
            minimumHeight = theme.dp(48)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(6) }
        }
        val header = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val chevron = theme.textView("\u203A", theme.colors.faint, theme.type.caption)
        chevron.setPadding(0, 0, theme.dp(6), 0)
        header.addView(chevron)
        val label = theme.textView(
            context.getString(R.string.chat_auto_retry_note),
            theme.colors.sublabel,
            theme.type.caption,
        )
        header.addView(label, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(header)
        val body = messageBody(message, stripAttachmentTags(message.text), theme.colors.sublabel, selectable = true)
        body.visibility = View.GONE
        card.addView(body)
        var expanded = false
        card.isClickable = true
        card.isFocusable = true
        OmbM3Components.installFocusRing(card, theme.theme, OmbRadius.MD)
        card.setOnClickListener {
            expanded = !expanded
            body.visibility = if (expanded) View.VISIBLE else View.GONE
            chevron.rotation = if (expanded) 90f else 0f
        }
        return card
    }

    private fun userRow(message: ChatMsg): View {
        val row = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.END
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(6) }
        }
        val bubble = LinearLayout(context).apply {
            orientation = VERTICAL
            background = theme.bubbleUser()
            setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(10))
            elevation = theme.dp(1).toFloat()
        }
        attachmentViews(message, insideBubble = true).forEach { bubble.addView(it) }
        val body = stripAttachmentTags(message.text)
        if (body.isNotEmpty()) {
            bubble.addView(messageBody(message, body, theme.colors.label, selectable = true))
        }
        if (message.fromAppTitle != null) {
            val from = theme.textView(
                context.getString(R.string.chat_native_sent_from, message.fromAppTitle),
                theme.colors.sublabel,
                theme.type.caption,
            )
            from.alpha = 0.8f
            bubble.addView(from)
        }
        row.addView(bubble, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply {
            marginStart = theme.dp(48)
        })
        return row
    }

    private fun botRow(message: ChatMsg): View {
        val row = LinearLayout(context).apply {
            orientation = HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(6) }
        }
        val bubble = LinearLayout(context).apply {
            orientation = VERTICAL
            background = theme.bubbleBot()
            setPadding(theme.dp(14), theme.dp(10), theme.dp(14), theme.dp(12))
            elevation = theme.dp(1).toFloat()
        }
        val sender = message.senderName
        if (group != null && sender != null && sender.isNotBlank()) {
            bubble.addView(theme.textView(sender, theme.colors.accentText, theme.type.caption).apply {
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                setPadding(0, 0, 0, theme.dp(3))
            })
        }
        attachmentViews(message, insideBubble = true).forEach { bubble.addView(it) }
        val (text, specs) = ChatIui.extract(message.text)
        val body = stripAttachmentTags(text)
        if (body.isNotEmpty()) {
            ChatMarkdown.render(bubble, theme, body, theme.colors.label, screenWidthPx())
        }
        for (spec in specs) {
            ChatIui.render(bubble, iuiHost(message), spec, message.id)
        }
        if (message.fromAppTitle != null) {
            bubble.addView(
                theme.textView(
                    context.getString(R.string.chat_native_sent_from, message.fromAppTitle),
                    theme.colors.faint,
                    theme.type.caption,
                ),
            )
        }
        row.addView(bubble, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply {
            marginEnd = theme.dp(18)
        })
        return row
    }

    /** Markdown plus IUI fences for any text a plain bubble carries. */
    private fun messageBody(message: ChatMsg, body: String, color: Int, selectable: Boolean): View {
        val column = LinearLayout(context).apply { orientation = VERTICAL }
        val (text, specs) = ChatIui.extract(body)
        if (text.isNotEmpty()) {
            val view = theme.textView("", color, theme.type.body)
            view.text = ChatMarkdown.inline(text, theme, color)
            view.setTextSize(15f)
            view.setLineSpacing(theme.dpFloat(3), 1.08f)
            val longPress = onMessageLongPress
            if (longPress != null) {
                // Long-press opens the message actions. A selectable TextView
                // starts its own selection gesture and swallows the long press,
                // so selection gives way to the actions here.
                view.setTextIsSelectable(false)
                view.isLongClickable = true
                view.setOnLongClickListener {
                    android.util.Log.i("OMBChatMsgActions", "long-press message=${message.id} kind=${message.kind}")
                    longPress(message)
                }
            } else {
                view.setTextIsSelectable(selectable)
            }
            view.setMaxWidth((context.resources.displayMetrics.widthPixels * 0.74f).toInt())
            column.addView(view)
        }
        for (spec in specs) {
            ChatIui.render(column, iuiHost(message), spec, message.id)
        }
        return column
    }

    private fun fallbackRow(message: ChatMsg): View {
        val text = stripAttachmentTags(message.text)
        if (text.isNotEmpty()) {
            val row = botRow(message.copy(kind = "text"))
            return row
        }
        return systemLine(context.getString(R.string.chat_native_unsupported_card, message.kind))
    }

    private fun systemLine(text: String): View {
        val label = theme.textView(text, theme.colors.faint, theme.type.footnote)
        label.gravity = Gravity.CENTER
        label.setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(8))
        label.layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = theme.dp(4) }
        return label
    }

    // ------------------------------------------------------------- attachments

    private fun attachmentViews(message: ChatMsg, insideBubble: Boolean): List<View> {
        if (message.attachments.isEmpty()) return emptyList()
        val views = mutableListOf<View>()
        for (attachment in message.attachments) {
            if (attachment.isImage) {
                views.add(imageAttachmentView(attachment))
            } else {
                views.add(fileChip(attachment))
            }
        }
        return views
    }

    private fun imageAttachmentView(attachment: ChatAttachment): View {
        val holder = FrameLayout(context).apply {
            background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
            clipToOutline = true
            outlineProvider = android.view.ViewOutlineProvider.BACKGROUND
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                theme.dp(160),
            ).apply {
                topMargin = theme.dp(2)
                bottomMargin = theme.dp(6)
            }
        }
        val image = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            contentDescription = context.getString(R.string.chat_image_description) + " " + attachment.name
            setPadding(theme.dp(1), theme.dp(1), theme.dp(1), theme.dp(1))
        }
        holder.addView(image, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        val placeholder = ImageView(context).apply {
            setImageResource(R.drawable.ic_photo)
            imageTintList = ColorStateList.valueOf(theme.colors.faint)
            setPadding(theme.dp(28), theme.dp(28), theme.dp(28), theme.dp(28))
        }
        holder.addView(placeholder, FrameLayout.LayoutParams(
            theme.dp(72),
            theme.dp(72),
        ).apply { gravity = Gravity.CENTER })
        loadServedImage(attachment.servedName) { bitmap ->
            if (bitmap != null) {
                image.setImageBitmap(bitmap)
                placeholder.visibility = View.GONE
            }
        }
        var enlarged = false
        holder.setOnClickListener {
            enlarged = !enlarged
            holder.layoutParams = (holder.layoutParams as LinearLayout.LayoutParams).apply {
                height = theme.dp(if (enlarged) 300 else 160)
            }
            holder.requestLayout()
        }
        return holder
    }

    private fun fileChip(attachment: ChatAttachment): View {
        return LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = theme.pill(theme.colors.surfaceInset)
            setPadding(theme.dp(10), theme.dp(6), theme.dp(10), theme.dp(6))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = theme.dp(6) }
            addView(ImageView(context).apply {
                setImageResource(R.drawable.ic_file_text)
                imageTintList = ColorStateList.valueOf(theme.colors.sublabel)
            }, LinearLayout.LayoutParams(theme.dp(16), theme.dp(16)).apply { marginEnd = theme.dp(6) })
            addView(
                theme.textView(
                    attachment.name.ifBlank { context.getString(R.string.chat_file_unnamed) },
                    theme.colors.sublabel,
                    theme.type.footnote,
                ),
            )
            if (attachment.size > 0) {
                addView(theme.textView(formatSize(attachment.size), theme.colors.faint, theme.type.caption).apply {
                    setPadding(theme.dp(6), 0, 0, 0)
                })
            }
        }
    }

    private fun formatSize(bytes: Long): String = when {
        bytes < 1024 -> context.getString(R.string.chat_file_bytes, bytes)
        bytes < 1024 * 1024 -> context.getString(R.string.chat_file_kb, bytes / 1024.0)
        else -> context.getString(R.string.chat_file_mb, bytes / (1024.0 * 1024.0))
    }

    private fun imageMessageRow(message: ChatMsg): View {
        val holder = FrameLayout(context).apply {
            background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
            clipToOutline = true
            outlineProvider = android.view.ViewOutlineProvider.BACKGROUND
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                theme.dp(220),
            ).apply { topMargin = theme.dp(6) }
        }
        val image = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            contentDescription = context.getString(R.string.chat_image_description)
        }
        holder.addView(image, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        val placeholder = ImageView(context).apply {
            setImageResource(R.drawable.ic_photo)
            imageTintList = ColorStateList.valueOf(theme.colors.faint)
            setPadding(theme.dp(28), theme.dp(28), theme.dp(28), theme.dp(28))
        }
        holder.addView(placeholder, FrameLayout.LayoutParams(theme.dp(72), theme.dp(72)).apply { gravity = Gravity.CENTER })
        val threadId = thread?.threadId
        if (threadId != null) {
            val cacheKey = "msg:" + message.id
            if (imageCache.containsKey(cacheKey)) {
                imageCache[cacheKey]?.let { image.setImageBitmap(it); placeholder.visibility = View.GONE }
            } else {
                imageIo.execute {
                    val bytes = runCatching { api.messageImage(threadId, message.id) }.getOrNull()
                    val bitmap = bytes?.let { ChatFiles.decode(it, context.resources.displayMetrics.widthPixels) }
                    main.post {
                        imageCache[cacheKey] = bitmap
                        if (bitmap != null) {
                            image.setImageBitmap(bitmap)
                            placeholder.visibility = View.GONE
                        }
                    }
                }
            }
        }
        var enlarged = false
        holder.setOnClickListener {
            enlarged = !enlarged
            holder.layoutParams = (holder.layoutParams as LinearLayout.LayoutParams).apply {
                height = theme.dp(if (enlarged) 360 else 220)
            }
            holder.requestLayout()
        }
        return holder
    }

    private fun loadServedImage(servedName: String, apply: (Bitmap?) -> Unit) {
        if (imageCache.containsKey(servedName)) {
            apply(imageCache[servedName])
            return
        }
        val width = (context.resources.displayMetrics.widthPixels * 0.6f).toInt()
        imageIo.execute {
            val bytes = runCatching { api.attachmentBytes(servedName) }.getOrNull()
            val bitmap = bytes?.let { ChatFiles.decode(it, width) }
            main.post {
                imageCache[servedName] = bitmap
                apply(bitmap)
            }
        }
    }

    // ------------------------------------------------------------- tool details

    private fun fetchToolOutput(message: ChatMsg, callback: (String?) -> Unit) {
        val cached = toolOutputs[message.id] ?: message.tool?.output
        if (!cached.isNullOrBlank()) {
            callback(cached)
            return
        }
        val threadId = thread?.threadId ?: return
        if (!pendingToolFetch.add(message.id)) return
        toolIo.execute {
            val output = runCatching { api.toolOutput(threadId, message.id) }.getOrNull()
            main.post {
                pendingToolFetch.remove(message.id)
                if (!output.isNullOrBlank()) toolOutputs[message.id] = output
                callback(output)
            }
        }
    }

    // ------------------------------------------------------------- compaction

    private fun compactionRow(message: ChatMsg): View {
        val card = LinearLayout(context).apply {
            orientation = VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = theme.pill(theme.colors.surfaceInset)
            setPadding(theme.dp(14), theme.dp(8), theme.dp(14), theme.dp(8))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = theme.dp(10)
                bottomMargin = theme.dp(4)
                gravity = Gravity.CENTER_HORIZONTAL
            }
            isClickable = message.compaction?.summary?.isNotBlank() == true
        }
        val label = theme.textView(
            context.getString(if (message.compaction?.fresh == true) R.string.chat_native_fresh_start else R.string.chat_native_compacted),
            theme.colors.sublabel,
            theme.type.caption,
        )
        label.gravity = Gravity.CENTER
        card.addView(label)
        val detail = theme.textView(message.compaction?.summary.orEmpty(), theme.colors.faint, theme.type.footnote).apply {
            visibility = GONE
            setPadding(0, theme.dp(6), 0, 0)
            setLineSpacing(theme.dpFloat(2), 1f)
        }
        card.addView(detail)
        if (message.compaction?.summary?.isNotBlank() == true) {
            card.setOnClickListener {
                detail.visibility = if (detail.visibility == View.VISIBLE) View.GONE else View.VISIBLE
            }
        }
        val wrapper = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        wrapper.addView(card)
        return wrapper
    }

    // ---------------------------------------------------------------- live bits

    private fun applyStreaming() {
        val running = streaming.isNotEmpty()
        streamingText.text = streaming
        streamingBubble.visibility = if (running) View.VISIBLE else View.GONE
        if (running) {
            streamingShown = true
            if (busyRow.visibility == View.VISIBLE) busyRow.visibility = View.GONE
        } else if (streamingShown) {
            streamingShown = false
        }
        renderBusy()
    }

    private fun renderBusy() {
        val showPlaceholder = busy && streaming.isEmpty()
        busyRow.visibility = if (showPlaceholder) View.VISIBLE else View.GONE
        if (showPlaceholder) startBusyPulse() else stopBusyPulse()
        renderStatus()
    }

    private fun startBusyPulse() {
        if (busyPulse != null) return
        // Reduced motion (the system animator scale set to 0): a still label,
        // no repeating frame changes. Also keeps the UI idle for accessibility.
        if (!theme.motionEnabled()) {
            busyLabel.text = context.getString(R.string.chat_native_working)
            return
        }
        val dots: List<String> = listOf("", ".", "..", "...")
        var index = 0
        val runnable = object : Runnable {
            override fun run() {
                index = (index + 1) % dots.size
                busyLabel.text = context.getString(R.string.chat_native_working) + dots[index]
                main.postDelayed(this, 420L)
            }
        }
        busyPulse = runnable
        main.post(runnable)
    }

    private fun stopBusyPulse() {
        busyPulse?.let { main.removeCallbacks(it) }
        busyPulse = null
        busyLabel.text = context.getString(R.string.chat_native_working)
    }

    private fun renderStatus() {
        val owner = group?.name ?: bot?.name.orEmpty()
        val state = when {
            group != null -> when {
                busy || group?.busy == true -> context.getString(R.string.chat_native_status_working)
                group?.activity == "waiting-on-you" -> context.getString(R.string.chat_native_status_waiting)
                else -> {
                    val names = group?.memberNames.orEmpty()
                    if (names.isEmpty()) {
                        context.getString(R.string.chat_status_room, group?.memberIds?.size ?: 0)
                    } else {
                        context.getString(
                            R.string.chat_status_room_members,
                            names.size,
                            names.take(3).joinToString(", ") + if (names.size > 3) " +" + (names.size - 3) else "",
                        )
                    }
                }
            }
            bot != null -> when {
                busy || bot?.busy == true -> context.getString(R.string.chat_native_status_working)
                bot?.activity == "waiting-on-you" -> context.getString(R.string.chat_native_status_waiting)
                else -> context.getString(R.string.chat_status_idle)
            }
            else -> ""
        }
        val model = if (group == null) lastModelLabel else null
        statusView.text = listOf(owner, state, model).filter { !it.isNullOrBlank() }.joinToString(" \u00b7 ")
        composer.setModelLabel(lastModelLabel)
    }

    private fun renderAvatar(name: String, color: String?) {
        avatarHost.removeAllViews()
        val initial = ChatTheme.initial(context, theme.theme, name)
        avatarHost.addView(initial, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
    }

    private fun scrollToBottom(animated: Boolean) {
        scroll.post {
            val target = (messagesColumn.bottom - scroll.height + theme.dp(8)).coerceAtLeast(0)
            if (animated) scroll.smoothScrollTo(0, target) else scroll.scrollTo(0, target)
        }
    }

    private fun nearBottom(): Boolean {
        val distance = messagesColumn.height - scroll.height - scroll.scrollY
        return distance < theme.dp(220)
    }

    private fun screenWidthPx(): Int {
        val width = context.resources.displayMetrics.widthPixels - theme.dp(24) - theme.dp(18)
        return width.coerceAtLeast(theme.dp(200))
    }
}
