package com.openmausbot.android.feature.chat

import android.content.Context
import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.R
import java.util.concurrent.Executors

/**
 * The conversations page: the bot's threads and the rooms the person is in,
 * newest first, with the last line, the time, unread dots and pin order, plus
 * the Inbox hand-off and the "New chat" action.
 *
 * The Inbox reuses the app's existing native Inbox screen (`SurfacesActivity`
 * with the "inbox" surface) instead of a second implementation. Preview lines
 * are read lazily (one `limit=6` page per thread) because the fleet feed only
 * carries the selected thread's newest message.
 */
internal class ChatThreadListPage(
    private val context: Context,
    private val theme: ChatTheme,
    private val onBack: () -> Unit,
    private val onThread: (String) -> Unit,
    private val onRoom: (String) -> Unit,
    private val onInbox: () -> Unit,
    private val onNewThread: () -> Unit,
) : LinearLayout(context) {

    private val main = Handler(Looper.getMainLooper())
    private val previewIo = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "omb-chat-previews") }
    private val api = ChatApi(context)

    private val topBar: LinearLayout
    private val titleView: TextView
    private val scroll: ScrollView
    private val column: LinearLayout
    private val roomsSection: LinearLayout
    private val roomsHost: LinearLayout
    private val threadsSection: LinearLayout
    private val rowsHost: LinearLayout
    private val avatarHost: FrameLayout
    private val botName: TextView
    private val botStatus: TextView
    private val connection: TextView
    private val emptyView: TextView
    private val newChat: TextView
    private val identityCard: LinearLayout

    private val previews = mutableMapOf<String, ChatPreview>()
    private val requestedPreviews = mutableSetOf<String>()
    private val renderedRows = mutableMapOf<String, ThreadRow>()

    private data class ChatPreview(val text: String, val role: String)
    private class ThreadRow(val root: LinearLayout, val preview: TextView, val unread: View, val time: TextView, val status: TextView)

    private var bot: ChatBot? = null
    private var group: ChatGroup? = null
    private var threads: List<ChatThread> = emptyList()
    private var rooms: List<ChatGroup> = emptyList()
    private var connected = true
    private var activeThreadId: String? = null
    private var activeOwnerId: String? = null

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
            setPadding(theme.dp(4), 0, theme.dp(6), 0)
        }
        val back = ImageButton(context).apply {
            setImageResource(R.drawable.ic_chevron_left)
            imageTintList = android.content.res.ColorStateList.valueOf(theme.colors.label)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            background = theme.rippleCircle()
            setPadding(theme.dp(10), theme.dp(10), theme.dp(10), theme.dp(10))
            contentDescription = context.getString(R.string.chat_native_back)
            setOnClickListener { onBack() }
        }
        topBar.addView(back, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
        titleView = theme.textView(context.getString(R.string.chat_native_threads_title), theme.colors.label, theme.type.title)
        titleView.setPadding(theme.dp(4), 0, 0, 0)
        topBar.addView(titleView, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val inbox = ImageButton(context).apply {
            setImageResource(R.drawable.ic_surface_inbox)
            imageTintList = android.content.res.ColorStateList.valueOf(theme.colors.sublabel)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            background = theme.rippleCircle()
            setPadding(theme.dp(11), theme.dp(11), theme.dp(11), theme.dp(11))
            contentDescription = context.getString(R.string.chat_inbox_open)
            setOnClickListener { onInbox() }
        }
        topBar.addView(inbox, LinearLayout.LayoutParams(theme.dp(44), theme.dp(44)))
        addView(topBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, theme.dp(56)))

        scroll = ScrollView(context).apply {
            isFillViewport = true
            clipToPadding = false
            setPadding(theme.dp(14), 0, theme.dp(14), theme.dp(24))
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        }
        column = LinearLayout(context).apply {
            orientation = VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        scroll.addView(column)

        // Identity card with the New chat action (bot or room).
        identityCard = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = theme.card()
            setPadding(theme.dp(14), theme.dp(14), theme.dp(14), theme.dp(14))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(6) }
        }
        avatarHost = FrameLayout(context)
        identityCard.addView(avatarHost, LinearLayout.LayoutParams(theme.dp(44), theme.dp(44)).apply {
            marginEnd = theme.dp(12)
        })
        val identity = LinearLayout(context).apply { orientation = VERTICAL }
        botName = theme.textView("", theme.colors.label, theme.type.subheadline).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }
        botStatus = theme.textView("", theme.colors.faint, theme.type.caption)
        identity.addView(botName)
        identity.addView(botStatus)
        identityCard.addView(identity, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        newChat = theme.textView(context.getString(R.string.chat_native_new_chat), theme.colors.accentInk, theme.type.footnote).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER
            background = theme.pill(theme.colors.accent)
            setPadding(theme.dp(14), theme.dp(9), theme.dp(14), theme.dp(9))
            isClickable = true
            setOnClickListener { onNewThread() }
        }
        identityCard.addView(newChat, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ))
        column.addView(identityCard)

        roomsSection = LinearLayout(context).apply { orientation = VERTICAL; visibility = GONE }
        roomsSection.addView(sectionLabel(context.getString(R.string.chat_rooms_section)))
        roomsHost = LinearLayout(context).apply { orientation = VERTICAL }
        roomsSection.addView(roomsHost)
        column.addView(roomsSection)

        threadsSection = LinearLayout(context).apply { orientation = VERTICAL }
        threadsSection.addView(sectionLabel(context.getString(R.string.chat_threads_section)))
        rowsHost = LinearLayout(context).apply { orientation = VERTICAL }
        threadsSection.addView(rowsHost)
        column.addView(threadsSection)

        emptyView = theme.textView(context.getString(R.string.chat_native_no_threads), theme.colors.faint, theme.type.body).apply {
            gravity = Gravity.CENTER
            setPadding(theme.dp(16), theme.dp(48), theme.dp(16), theme.dp(24))
            visibility = View.GONE
        }
        column.addView(emptyView)

        connection = theme.textView("", theme.colors.warning, theme.type.footnote).apply {
            visibility = View.GONE
            gravity = Gravity.CENTER
            setPadding(0, theme.dp(10), 0, theme.dp(4))
        }
        column.addView(connection)
        addView(scroll)

        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            topBar.setPadding(theme.dp(4) + bars.left, bars.top, theme.dp(6) + bars.right, 0)
            val params = topBar.layoutParams as LinearLayout.LayoutParams
            if (params.height != bars.top + theme.dp(56)) {
                params.height = bars.top + theme.dp(56)
                topBar.layoutParams = params
            }
            scroll.setPadding(
                theme.dp(14) + bars.left,
                0,
                theme.dp(14) + bars.right,
                theme.dp(24) + bars.bottom,
            )
            insets
        }
    }

    fun destroy() {
        previewIo.shutdownNow()
    }

    fun setConnection(connected: Boolean, detail: String?) {
        this.connected = connected
        connection.visibility = if (connected) View.GONE else View.VISIBLE
        connection.text = connectionText(detail)
    }

    private fun connectionText(detail: String?): String = when (detail) {
        ChatApi.CONN_RECONNECTING -> context.getString(R.string.chat_native_reconnecting)
        else -> context.getString(R.string.chat_native_offline)
    }

    fun setActiveThread(ownerId: String?, threadId: String?) {
        activeOwnerId = ownerId
        activeThreadId = threadId
        for ((id, row) in renderedRows) {
            row.root.background = if (id == threadId) theme.pill(
                theme.theme.withAlpha(theme.colors.accent, 0.12f),
            ) else theme.ripple(OmbRadius.CARD)
        }
    }

    fun render(bot: ChatBot?, group: ChatGroup?, threads: List<ChatThread>, groups: List<ChatGroup>) {
        // Rows are rebuilt from scratch on every fleet update, which can clamp the
        // ScrollView back to the top mid-pass; the list keeps its position the way
        // a page beneath another page keeps its own.
        val previousScroll = scroll.scrollY
        this.bot = bot
        this.group = group
        this.threads = threads
        this.rooms = groups
        renderIdentity()
        renderRooms()
        emptyView.visibility = if (threads.isEmpty()) View.VISIBLE else View.GONE
        rebuildRows()
        requestMissingPreviews()
        if (previousScroll > 0) scroll.post { scroll.scrollTo(0, previousScroll) }
    }

    private fun renderIdentity() {
        val name = group?.name ?: bot?.name ?: context.getString(R.string.chat_native_threads_title)
        botName.text = name
        titleView.text = name
        val status = when {
            group != null -> context.getString(
                R.string.chat_status_room,
                group?.memberNames?.size ?: 0,
            )
            bot != null -> listOf(statusLabel(bot), bot?.modelLabel.orEmpty())
                .filter { it.isNotBlank() }
                .joinToString(" \u00b7 ")
            else -> ""
        }
        botStatus.text = status
        avatarHost.removeAllViews()
        avatarHost.addView(
            if (group != null) {
                ImageView(context).apply {
                    setImageResource(R.drawable.ic_surface_rooms)
                    imageTintList = android.content.res.ColorStateList.valueOf(theme.colors.accentInk)
                    background = theme.circle(theme.colors.accent)
                    setPadding(theme.dp(10), theme.dp(10), theme.dp(10), theme.dp(10))
                }
            } else {
                ChatTheme.initial(context, theme.theme, name)
            },
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        identityCard.visibility = if (bot == null && group == null) View.GONE else View.VISIBLE
    }

    private fun statusLabel(bot: ChatBot?): String = when {
        bot == null -> ""
        bot.busy || bot.activity == "working" -> context.getString(R.string.chat_native_status_working)
        bot.activity == "waiting-on-you" -> context.getString(R.string.chat_native_status_waiting)
        bot.activity == "no-signal" || bot.activity == "dead" -> context.getString(R.string.chat_status_offline)
        else -> context.getString(R.string.chat_status_idle)
    }

    private fun renderRooms() {
        roomsHost.removeAllViews()
        if (rooms.isEmpty()) {
            roomsSection.visibility = View.GONE
            return
        }
        roomsSection.visibility = View.VISIBLE
        for (room in rooms) {
            val row = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = theme.ripple(OmbRadius.CARD)
                setPadding(theme.dp(12), theme.dp(12), theme.dp(12), theme.dp(12))
                isClickable = true
                setOnClickListener { onRoom(room.id) }
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = theme.dp(8) }
            }
            row.addView(ImageView(context).apply {
                setImageResource(R.drawable.ic_surface_rooms)
                imageTintList = android.content.res.ColorStateList.valueOf(theme.colors.sublabel)
                background = theme.circle(theme.colors.surfaceInset)
                setPadding(theme.dp(9), theme.dp(9), theme.dp(9), theme.dp(9))
            }, LinearLayout.LayoutParams(theme.dp(38), theme.dp(38)).apply { marginEnd = theme.dp(12) })
            val body = LinearLayout(context).apply { orientation = VERTICAL }
            val titleRow = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val roomTitle = room.name.ifBlank { context.getString(R.string.chat_room_unnamed) }
            titleRow.addView(theme.textView(roomTitle, theme.colors.label, theme.type.subheadline).apply {
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                theme.singleLine(this)
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val unread = View(context).apply {
                background = theme.circle(theme.colors.accent)
                visibility = if (room.unread) View.VISIBLE else View.GONE
            }
            titleRow.addView(unread, LinearLayout.LayoutParams(theme.dp(8), theme.dp(8)).apply {
                marginStart = theme.dp(8)
            })
            body.addView(titleRow)
            body.addView(theme.textView(
                context.getString(R.string.chat_room_members, room.memberNames.size),
                theme.colors.sublabel,
                theme.type.footnote,
            ))
            row.addView(body, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            roomsHost.addView(row)
        }
    }

    private fun rebuildRows() {
        rowsHost.removeAllViews()
        renderedRows.clear()
        for (thread in threads) {
            val preview = previews[thread.threadId]
            val row = buildThreadRow(thread, preview)
            renderedRows[thread.threadId] = row
            rowsHost.addView(row.root)
        }
        setActiveThread(activeOwnerId, activeThreadId)
    }

    private fun buildThreadRow(thread: ChatThread, preview: ChatPreview?): ThreadRow {
        val selected = thread.threadId == activeThreadId
        val root = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = if (selected) {
                theme.pill(theme.theme.withAlpha(theme.colors.accent, 0.12f))
            } else {
                theme.ripple(OmbRadius.CARD)
            }
            setPadding(theme.dp(12), theme.dp(12), theme.dp(12), theme.dp(12))
            isClickable = true
            setOnClickListener { onThread(thread.threadId) }
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(8) }
        }
        val body = LinearLayout(context).apply { orientation = VERTICAL }
        val titleRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        if (thread.pinned) {
            titleRow.addView(ImageView(context).apply {
                setImageResource(R.drawable.ic_thread_pin)
                imageTintList = android.content.res.ColorStateList.valueOf(theme.colors.accentText)
                setPadding(theme.dp(1), theme.dp(1), theme.dp(1), theme.dp(1))
            }, LinearLayout.LayoutParams(theme.dp(14), theme.dp(14)).apply { marginEnd = theme.dp(6) })
        }
        val title = theme.textView(
            thread.title.ifBlank { context.getString(R.string.chat_native_new_chat) },
            theme.colors.label,
            theme.type.subheadline,
        ).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            theme.singleLine(this)
        }
        titleRow.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val time = theme.textView(theme.threadTime(thread.updatedAt), theme.colors.faint, theme.type.caption)
        titleRow.addView(time)
        val unread = View(context).apply {
            background = theme.circle(theme.colors.accent)
            visibility = if (thread.unread) View.VISIBLE else View.GONE
        }
        titleRow.addView(unread, LinearLayout.LayoutParams(theme.dp(8), theme.dp(8)).apply {
            marginStart = theme.dp(8)
        })
        body.addView(titleRow)
        val previewView = theme.textView(
            preview?.text ?: context.getString(R.string.chat_native_thread_no_preview),
            theme.colors.sublabel,
            theme.type.footnote,
        )
        theme.singleLine(previewView)
        previewView.setPadding(0, theme.dp(2), 0, 0)
        body.addView(previewView)
        val status = theme.textView("", theme.colors.faint, theme.type.caption)
        status.setPadding(0, theme.dp(2), 0, 0)
        body.addView(status)
        root.addView(body, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        updateStatus(status, thread)
        return ThreadRow(root, previewView, unread, time, status)
    }

    private fun updateStatus(status: TextView, thread: ChatThread) {
        val text = when {
            thread.busy || thread.activity == "working" -> context.getString(R.string.chat_native_status_working)
            thread.activity == "waiting-on-you" -> context.getString(R.string.chat_native_status_waiting)
            else -> ""
        }
        status.text = text
        status.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
        status.setTextColor(if (text == context.getString(R.string.chat_native_status_waiting)) theme.colors.warning else theme.colors.success)
    }

    private fun requestMissingPreviews() {
        for (thread in threads) {
            if (previews.containsKey(thread.threadId) || !requestedPreviews.add(thread.threadId)) continue
            previewIo.execute {
                val preview = runCatching {
                    val message = api.threadPreview(thread.threadId)
                    message?.let {
                        ChatPreview(
                            messagePreview(it, context.getString(R.string.chat_native_compacted)),
                            it.role,
                        )
                    }
                }.getOrNull()
                main.post {
                    if (preview != null) {
                        previews[thread.threadId] = preview
                        renderedRows[thread.threadId]?.let { row ->
                            row.preview.text = preview.text
                            row.preview.setTextColor(
                                if (preview.role == "user") theme.colors.faint else theme.colors.sublabel,
                            )
                        }
                    } else {
                        requestedPreviews.remove(thread.threadId)
                    }
                }
            }
        }
    }

    private fun sectionLabel(label: String): TextView =
        theme.textView(label.uppercase(), theme.colors.faint, theme.type.caption).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = 0.02f
            setPadding(theme.dp(4), theme.dp(18), 0, theme.dp(2))
        }

}
