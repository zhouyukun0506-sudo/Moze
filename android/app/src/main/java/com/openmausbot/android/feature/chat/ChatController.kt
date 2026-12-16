package com.openmausbot.android.feature.chat

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.Executors

/**
 * One open conversation's state, shared by the thread list and the thread page.
 *
 * The controller now serves both owners the chat can have: a bot (a direct
 * thread) and a room ("group" in the wire, several bots in one transcript).
 * Both use the same transcript route (`/api/threads/<id>/messages`) and the
 * same live stream; only sends, reads and interrupts change endpoint.
 *
 * All server calls run on one background executor and every callback is posted
 * to the main thread, so the views never touch the network or a lock. Live
 * updates come from `/api/events`; while the stream is down the controller
 * falls back to polling the thread every second, like the WebView does.
 */
internal class ChatController(private val context: Context) {

    /** How the composer wants a new message to meet a running turn (web `followUp`). */
    enum class FollowUp(val wire: String) {
        QUEUE("queue"),
        STEER("steer"),
        RESTART("restart"),
    }

    /** Options the composer can attach to a send, all matching the web bodies. */
    data class SendOptions(
        val goal: Boolean = false,
        val followUp: String? = null,
        val mentions: List<String> = emptyList(),
        val widgetAction: JSONObject? = null,
        val replyToId: String? = null,
    )

    /** One attachment picked in the composer, uploading or uploaded. */
    data class PendingAttachment(
        val localId: String,
        val name: String,
        val mime: String,
        val size: Long,
        val image: Boolean,
        val uploaded: ChatApi.Uploaded? = null,
        val progress: Float = 0f,
        val error: String? = null,
        /** Original bytes kept for the composer's image thumbnail only. */
        val preview: ByteArray? = null,
    ) {
        val ready: Boolean get() = uploaded != null
    }

    /** A message the server queued because the bot is mid-turn. */
    data class QueuedSend(val queueId: String, val text: String, val reason: String?)

    interface Listener {
        /** Bots, rooms, or either one's conversations changed. */
        fun onFleetChanged(bot: ChatBot?, group: ChatGroup?, threads: List<ChatThread>, groups: List<ChatGroup>)

        /** The whole visible transcript was (re)loaded. */
        fun onMessagesReplaced(bot: ChatBot?, group: ChatGroup?, thread: ChatThread?, messages: List<ChatMsg>, hasMore: Boolean)

        fun onMessageAppended(message: ChatMsg)

        fun onMessagePatched(message: ChatMsg)

        /** Assistant text still being written; empty between turns. */
        fun onStreamingChanged(text: String)

        /** Assistant reasoning/thinking text still streaming; empty between turns. */
        fun onReasoningChanged(text: String) {}

        fun onBusyChanged(busy: Boolean, turnId: String?)

        fun onConnectionChanged(connected: Boolean, detail: String?)

        /** A request the person may need to retry, already in plain words. */
        fun onOperationFailed(message: String)

        /** The composer's pending attachments changed (upload finished/failed/removed). */
        fun onAttachmentsChanged(attachments: List<PendingAttachment>)

        /** A queued send was accepted/consumed, so the composer can offer Steer/Cancel. */
        fun onQueueChanged(queued: List<QueuedSend>)

        /** The model list arrived (null when it could not be read). */
        fun onModelsLoaded(catalog: ChatModelCatalog?)

        /** A thread menu action produced a shareable transcript. */
        fun onExported(threadId: String, title: String, markdown: String)

        /** The current thread disappeared (deleted, or the room was closed). */
        fun onThreadGone(threadId: String)
    }

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "omb-chat-api") }
    private val api = ChatApi(context)
    private var events: ChatApi.Events? = null

    @Volatile private var closed = false
    @Volatile private var visible = true

    var listener: Listener? = null

    var bot: ChatBot? = null
        private set
    var group: ChatGroup? = null
        private set
    var groups: List<ChatGroup> = emptyList()
        private set
    var bots: List<ChatBot> = emptyList()
        private set
    var threads: List<ChatThread> = emptyList()
        private set
    var currentThread: ChatThread? = null
        private set
    var messages: MutableList<ChatMsg> = mutableListOf()
        private set
    var streamingText: String = ""
        private set
    var streamingReasoning: String = ""
        private set
    var hasMore: Boolean = false
        private set
    var busy: Boolean = false
        private set
    var turnId: String? = null
        private set
    var connected: Boolean = true
        private set
    var pendingAttachments: List<PendingAttachment> = emptyList()
        private set
    var queued: List<QueuedSend> = emptyList()
        private set
    var modelCatalog: ChatModelCatalog? = null
        private set

    val isGroup: Boolean get() = group != null
    val ownerId: String get() = group?.id ?: bot?.id.orEmpty()
    val ownerName: String get() = group?.name ?: bot?.name.orEmpty()

    private var startBotId: String? = null
    private var startGroupId: String? = null
    private var startAttempts = 0
    private var activeLeafId: String? = null
    /** Everything the server returned, including messages on inactive branches. */
    private var allMessages: List<ChatMsg> = emptyList()
    private var renderedThreadId: String? = null
    private var lastPollAt = 0L
    private var lastBotRefreshAt = 0L
    private var requestedThreadId: String? = null

    private data class PendingSend(val sendId: String, val text: String)

    /** One row's position among the conversation's branch variants (web's branch arrows). */
    data class BranchInfo(val index: Int, val count: Int, val prevId: String?, val nextId: String?)

    private val pendingSends = mutableListOf<PendingSend>()

    private val poll = object : Runnable {
        override fun run() {
            if (closed) return
            if (visible && !connected) {
                val now = System.currentTimeMillis()
                if (now - lastPollAt >= POLL_MS) {
                    lastPollAt = now
                    pollThread()
                }
                if (now - lastBotRefreshAt >= BOT_REFRESH_MS) {
                    lastBotRefreshAt = now
                    reloadFleet()
                }
            }
            main.postDelayed(this, POLL_MS)
        }
    }

    // ------------------------------------------------------------------ lifecycle

    /**
     * Loads the bot/room and its conversations, then either the requested thread
     * or the owner's current one. Returns immediately; state arrives via [Listener].
     */
    fun start(botId: String?, groupId: String?, threadId: String?) {
        closed = false
        connected = true
        requestedThreadId = threadId
        this.startBotId = botId
        this.startGroupId = groupId
        startAttempts = 0
        listener?.onConnectionChanged(true, null)
        connectEvents()
        main.postDelayed(poll, POLL_MS)
        loadFleetInitial()
    }

    /**
     * Loads the owner and its conversations. The app's loopback server may still
     * be starting when the native window opens (cold launch, restart after an
     * update), so a failed first read is retried instead of leaving the page
     * permanently empty; the live stream reconnecting also retries it.
     */
    private fun loadFleetInitial() {
        if (closed) return
        val botId = startBotId
        val groupId = startGroupId
        val threadId = requestedThreadId
        val attempt = ++startAttempts
        io.execute {
            val fleet = runCatching { api.fleet() }
                .getOrElse { error ->
                    if (closed) return@execute
                    main.post {
                        if (closed) return@post
                        if (attempt >= MAX_START_ATTEMPTS) {
                            fail(context.getString(com.openmausbot.android.R.string.chat_native_error_load_bot, error.message ?: "?"))
                        } else {
                            main.postDelayed({ loadFleetInitial() }, START_RETRY_MS)
                        }
                    }
                    null
                }
            if (closed || fleet == null) return@execute
            val loadedBot = botId?.let { id -> fleet.bots.firstOrNull { it.id == id } ?: runCatching { api.bot(id) }.getOrNull() }
            val loadedGroup = groupId?.let { id -> fleet.groups.firstOrNull { it.id == id } }
            if (groupId != null && loadedGroup == null) {
                if (attempt < MAX_START_ATTEMPTS) {
                    main.postDelayed({ loadFleetInitial() }, START_RETRY_MS)
                } else {
                    main.post { fail(context.getString(com.openmausbot.android.R.string.chat_native_error_load_room)) }
                }
                return@execute
            }
            if (botId != null && loadedBot == null) {
                if (attempt < MAX_START_ATTEMPTS) {
                    main.postDelayed({ loadFleetInitial() }, START_RETRY_MS)
                } else {
                    main.post { fail(context.getString(com.openmausbot.android.R.string.chat_native_error_load_bot, botId)) }
                }
                return@execute
            }
            startAttempts = 0
            postFleet(loadedBot, loadedGroup, fleet)
            val target = threadId
                ?: loadedGroup?.threadId
                ?: loadedBot?.threadId
            if (!target.isNullOrBlank() && currentThread?.threadId != target) openThreadOnIo(target)
        }
    }

    fun attach(listener: Listener) {
        this.listener = listener
        emitFleet()
        listener.onAttachmentsChanged(pendingAttachments)
        listener.onQueueChanged(queued)
        modelCatalog?.let { listener.onModelsLoaded(it) }
    }

    fun detach(listener: Listener) {
        if (this.listener === listener) this.listener = null
    }

    fun onVisibilityChanged(isVisible: Boolean) {
        visible = isVisible
    }

    fun close() {
        closed = true
        main.removeCallbacksAndMessages(null)
        events?.stop()
        events = null
        io.shutdownNow()
    }

    // --------------------------------------------------------------------- reads

    fun openThread(threadId: String) {
        if (threadId.isBlank()) return
        renderedThreadId = null
        requestedThreadId = threadId
        io.execute { openThreadOnIo(threadId) }
    }

    private fun openThreadOnIo(threadId: String) {
        if (closed) return
        val page = runCatching { api.threadPage(threadId, limit = FIRST_PAGE) }
            .getOrElse { error ->
                main.post { fail(context.getString(com.openmausbot.android.R.string.chat_native_error_open_thread, error.message ?: "?")) }
                return
            }
        main.post {
            if (closed) return@post
            // Resolve the thread from the state the main thread currently holds: the
            // task list can still be filling in when this fetch finishes.
            val resolvedThread = threads.firstOrNull { it.threadId == threadId }
                ?: currentThread?.takeIf { it.threadId == threadId }
                ?: ChatThread(
                    threadId = threadId,
                    title = "",
                    createdAt = 0L,
                    updatedAt = 0L,
                    unread = false,
                    busy = false,
                    activity = null,
                    lastReadMessageId = null,
                )
            currentThread = resolvedThread
            applyPage(page)
            hasMore = page.hasMore
            streamingText = ""
            busy = resolvedThread.busy
            if (bot != null || group != null) {
                renderedThreadId = threadId
                listener?.onMessagesReplaced(bot, group, resolvedThread, messages.toList(), page.hasMore)
                listener?.onBusyChanged(busy, turnId)
            }
        }
        markRead(threadId)
        // The newest row may be missing from an event that raced the open: one read settles it.
        refreshThreadQuietly(threadId)
    }

    fun refresh() {
        if (bot == null && group == null) {
            // The first read never landed (server still starting): retry it now
            // that the live stream is connected.
            startAttempts = 0
            loadFleetInitial()
            return
        }
        reloadFleet()
        currentThread?.let { thread -> io.execute { refreshThreadQuietly(thread.threadId) } }
    }

    private fun pollThread() {
        val thread = currentThread ?: return
        io.execute { refreshThreadQuietly(thread.threadId) }
    }

    private fun reloadFleet() {
        if (closed) return
        val botId = bot?.id
        val groupId = group?.id
        if (botId == null && groupId == null) return
        io.execute {
            val fleet = runCatching { api.fleet() }.getOrNull() ?: return@execute
            if (closed) return@execute
            main.post {
                val freshBot = botId?.let { id -> fleet.bots.firstOrNull { it.id == id } }
                val freshGroup = groupId?.let { id -> fleet.groups.firstOrNull { it.id == id } }
                if (freshBot != null || freshGroup != null) postFleet(freshBot, freshGroup, fleet)
            }
        }
    }

    /** Merges a freshly read page without clearing the streaming text. */
    private fun refreshThreadQuietly(threadId: String) {
        if (closed) return
        val page = runCatching { api.threadPage(threadId, limit = FIRST_PAGE) }.getOrNull() ?: return
        if (closed || currentThread?.threadId != threadId) return
        main.post {
            if (closed || currentThread?.threadId != threadId) return@post
            if (page.messages.isEmpty() && messages.isEmpty() && renderedThreadId == threadId) return@post
            val before = messages.map { it.id + ":" + it.text.hashCode() + ":" + it.kind + ":" + it.card?.answered }
            val nextPath = activePathOf(page.messages, page.activeLeafId)
            val after = nextPath.map { it.id + ":" + it.text.hashCode() + ":" + it.kind + ":" + it.card?.answered }
            if (renderedThreadId != threadId || before != after) {
                applyPage(page)
                hasMore = page.hasMore
                renderedThreadId = threadId
                listener?.onMessagesReplaced(bot, group, currentThread, messages.toList(), page.hasMore)
            }
        }
    }

    private fun postFleet(freshBot: ChatBot?, freshGroup: ChatGroup?, fleet: ChatApi.Fleet) {
        main.post {
            if (closed) return@post
            if (freshBot != null) bot = freshBot
            if (freshGroup != null) group = freshGroup
            bots = fleet.bots
            groups = fleet.groups
            threads = freshGroup?.threads ?: freshBot?.threads ?: emptyList()
            currentThread?.let { thread ->
                threads.firstOrNull { it.threadId == thread.threadId }?.let { currentThread = it }
            }
            if (currentThread == null) {
                currentThread = threads.firstOrNull { it.threadId == requestedThreadId }
                    ?: threads.firstOrNull { it.threadId == (freshGroup?.threadId ?: freshBot?.threadId) }
            }
            if (freshGroup != null) busy = freshGroup.busy || (currentThread?.busy == true) else busy = freshBot?.busy == true || (currentThread?.busy == true)
            emitFleet()
        }
    }

    private fun emitFleet() {
        listener?.onFleetChanged(bot, group, threads, groups)
    }

    // -------------------------------------------------------------------- writes

    fun send(text: String, options: SendOptions = SendOptions()) {
        val thread = currentThread ?: return
        val trimmed = text.trim()
        val attachments = pendingAttachments.filter { it.ready && it.uploaded != null }
        if (trimmed.isEmpty() && attachments.isEmpty() && options.widgetAction == null) return
        val ownerBot = bot
        val ownerGroup = group
        if (options.widgetAction == null && ownerBot == null && ownerGroup == null) return
        val sendId = UUID.randomUUID().toString().replace("-", "")
        val body = buildSendText(trimmed, attachments)
        val optimistic = ChatMsg(
            id = "local-$sendId",
            role = "user",
            kind = if (options.widgetAction != null) "activity" else "text",
            text = body,
            at = System.currentTimeMillis(),
            parentId = null,
            sendId = sendId,
            tool = null,
            compaction = null,
            attachments = attachments.mapNotNull { draft ->
                draft.uploaded?.let {
                    ChatAttachment(
                        kind = if (draft.image) "image" else "file",
                        name = it.name,
                        mime = it.mime,
                        path = it.path,
                        size = it.bytes,
                    )
                }
            },
            fromAppTitle = null,
            senderName = null,
            local = true,
        )
        synchronized(pendingSends) { pendingSends.add(PendingSend(sendId, body)) }
        messages = messages.toMutableList().apply { add(optimistic) }
        busy = true
        listener?.onMessageAppended(optimistic)
        listener?.onBusyChanged(true, turnId)
        pendingAttachments = emptyList()
        listener?.onAttachmentsChanged(pendingAttachments)
        android.util.Log.i(
            "OMBChatSend",
            "send goal=${options.goal} followUp=${options.followUp} mentions=${options.mentions} " +
                "attachments=${attachments.size} text=${trimmed.take(60)}",
        )
        io.execute {
            val result = runCatching {
                when {
                    options.widgetAction != null -> api.pressWidget(
                        botId = ownerBot?.id,
                        groupId = ownerGroup?.id,
                        threadId = thread.threadId,
                        messageId = options.widgetAction.optString("messageId"),
                        ref = options.widgetAction.optString("ref"),
                        rev = options.widgetAction.optInt("rev", 0),
                        sendId = sendId,
                        values = options.widgetAction.optJSONObject("values"),
                    )
                    ownerGroup != null -> api.sendGroup(
                        groupId = ownerGroup.id,
                        threadId = thread.threadId,
                        text = body,
                        sendId = sendId,
                        replyToId = options.replyToId,
                        followUp = options.followUp,
                        mentions = options.mentions,
                        goal = options.goal,
                    )
                    else -> api.send(
                        botId = ownerBot.botOrEmpty().id,
                        threadId = thread.threadId,
                        text = body,
                        sendId = sendId,
                        replyToId = options.replyToId,
                        followUp = options.followUp,
                        mentions = options.mentions,
                        goal = options.goal,
                    )
                }
            }
            main.post {
                result.fold(
                    onSuccess = { receipt ->
                        receipt.optJSONObject("message")?.let { json ->
                            val server = ChatMsg.from(json)
                            messages = messages.toMutableList().apply {
                                val index = indexOfFirst { it.id == optimistic.id || it.sendId == sendId }
                                if (index >= 0) this[index] = server
                            }
                            listener?.onMessagePatched(server)
                        }
                        if (receipt.optBoolean("queued", false)) {
                            val queueId = receipt.optString("queueId")
                            if (queueId.isNotBlank()) {
                                queued = queued + QueuedSend(
                                    queueId = queueId,
                                    text = body,
                                    reason = receipt.optString("reason").takeIf { it.isNotBlank() },
                                )
                                listener?.onQueueChanged(queued)
                            }
                        }
                    },
                    onFailure = { error ->
                        messages = messages.toMutableList().apply { removeAll { it.id == optimistic.id } }
                        busy = false
                        listener?.onMessagesReplaced(bot, group, currentThread, messages.toList(), hasMore)
                        listener?.onBusyChanged(false, turnId)
                        fail(error.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_send))
                    },
                )
                synchronized(pendingSends) { pendingSends.removeAll { it.sendId == sendId } }
            }
        }
    }

    /** Presses a server widget's action; the send receipt settles the widget. */
    fun pressWidget(messageId: String, ref: String, rev: Int, values: org.json.JSONObject?) {
        val action = org.json.JSONObject()
            .put("messageId", messageId)
            .put("ref", ref)
            .put("rev", rev)
        send("", SendOptions(widgetAction = action))
    }

    /** The tags the web composer writes into the message text for its chips. */
    private fun buildSendText(text: String, attachments: List<PendingAttachment>): String {
        if (attachments.isEmpty()) return text
        val tag = attachments.mapNotNull { draft ->
            val uploaded = draft.uploaded ?: return@mapNotNull null
            val tagName = if (draft.image) "attached-image" else "attached-file"
            "<$tagName path=\"${escapeTag(uploaded.path)}\" name=\"${escapeTag(uploaded.name)}\" />"
        }
        return (listOf(text) + tag).filter { it.isNotBlank() }.joinToString("\n\n")
    }

    private fun escapeTag(value: String): String = value
        .replace("&", "&amp;")
        .replace("\"", "&quot;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")

    fun stop() {
        val thread = currentThread ?: return
        val namedTurn = turnId
        val ownerBot = bot
        val ownerGroup = group
        io.execute {
            val result = runCatching {
                if (ownerGroup != null) api.interruptGroup(ownerGroup.id, thread.threadId)
                else api.interrupt(ownerBot.botOrEmpty().id, thread.threadId, namedTurn)
            }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_stop)) }
                // A stop that raced the turn's own end answers "already-stopped" and
                // may never send a turn.completed frame: read the state back.
                reloadFleet()
                currentThread?.let { thread -> io.execute { refreshThreadQuietly(thread.threadId) } }
            }
        }
    }

    fun newThread() {
        val ownerBot = bot
        val ownerGroup = group
        io.execute {
            val result = runCatching {
                if (ownerGroup != null) api.newGroupThread(ownerGroup.id) else api.newThread(ownerBot.botOrEmpty().id)
            }
            result.fold(
                onSuccess = { response ->
                    val task = response.optJSONObject("task")
                    val threadId = task?.optString("threadId").orEmpty()
                    val thread = task?.let { ChatThread.from(it) }
                    main.post {
                        if (thread != null) {
                            threads = (listOf(thread) + threads).sortedWith(threadOrder)
                            emitFleet()
                        }
                    }
                    if (threadId.isNotBlank()) openThreadOnIo(threadId)
                },
                onFailure = { error -> main.post { fail(error.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_new_chat)) } },
            )
        }
    }

    private fun markRead(threadId: String) {
        val ownerBot = bot
        val ownerGroup = group
        io.execute {
            runCatching {
                if (ownerGroup != null) api.markGroupRead(ownerGroup.id) else api.markRead(ownerBot.botOrEmpty().id, threadId)
            }
        }
    }

    // ------------------------------------------------------------- thread menu

    fun renameThread(title: String) {
        val thread = currentThread ?: return
        val ownerBot = bot
        val ownerGroup = group
        if (ownerBot == null && ownerGroup == null) return
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return
        io.execute {
            val patch = JSONObject().put("title", trimmed)
            val result = runCatching {
                if (ownerGroup != null) api.patchGroupThread(ownerGroup.id, thread.threadId, patch)
                else api.patchThread(ownerBot.botOrEmpty().id, thread.threadId, patch)
            }
            result.fold(
                onSuccess = {
                    threads = threads.map { if (it.threadId == thread.threadId) it.copy(title = trimmed) else it }
                    currentThread = currentThread?.copy(title = trimmed)
                    main.post { emitFleet() }
                },
                onFailure = { error -> main.post { fail(error.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_rename)) } },
            )
        }
    }

    fun setPinned(pinned: Boolean) {
        val thread = currentThread ?: return
        val ownerBot = bot
        val ownerGroup = group
        if (ownerBot == null && ownerGroup == null) return
        io.execute {
            val patch = JSONObject().put("pinned", pinned)
            val result = runCatching {
                if (ownerGroup != null) api.patchGroupThread(ownerGroup.id, thread.threadId, patch)
                else api.patchThread(ownerBot.botOrEmpty().id, thread.threadId, patch)
            }
            result.fold(
                onSuccess = {
                    threads = threads
                        .map { if (it.threadId == thread.threadId) it.copy(pinned = pinned) else it }
                        .sortedWith(threadOrder)
                    currentThread = currentThread?.copy(pinned = pinned)
                    main.post { emitFleet() }
                },
                onFailure = { error -> main.post { fail(error.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_pin)) } },
            )
        }
    }

    fun deleteThread() {
        val thread = currentThread ?: return
        val ownerBot = bot
        val ownerGroup = group
        if (ownerBot == null && ownerGroup == null) return
        io.execute {
            val result = runCatching {
                if (ownerGroup != null) api.deleteGroupThread(ownerGroup.id, thread.threadId)
                else api.deleteThread(ownerBot.botOrEmpty().id, thread.threadId)
            }
            result.fold(
                onSuccess = {
                    main.post {
                        threads = threads.filterNot { it.threadId == thread.threadId }
                        currentThread = null
                        messages = mutableListOf()
                        listener?.onThreadGone(thread.threadId)
                        emitFleet()
                    }
                },
                onFailure = { error -> main.post { fail(error.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_delete)) } },
            )
        }
    }

    fun compactThread() {
        val thread = currentThread ?: return
        val ownerBot = bot ?: return
        io.execute {
            val result = runCatching { api.compact(ownerBot.id, thread.threadId) }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_compact)) }
                currentThread?.let { t -> io.execute { refreshThreadQuietly(t.threadId) } }
            }
        }
    }

    fun startFresh() {
        val thread = currentThread ?: return
        val ownerBot = bot ?: return
        io.execute {
            val result = runCatching { api.startFresh(ownerBot.id, thread.threadId) }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_compact)) }
                currentThread?.let { t -> io.execute { refreshThreadQuietly(t.threadId) } }
            }
        }
    }

    fun forkThread(onOpened: (String) -> Unit) {
        val thread = currentThread ?: return
        val ownerBot = bot
        val ownerGroup = group
        if (ownerBot == null && ownerGroup == null) return
        io.execute {
            val result = runCatching {
                if (ownerGroup != null) api.forkGroup(ownerGroup.id, thread.threadId)
                else api.fork(ownerBot.botOrEmpty().id, thread.threadId)
            }
            result.fold(
                onSuccess = { response ->
                    val task = response.optJSONObject("task")
                    val newThreadId = task?.optString("threadId").orEmpty()
                    val forked = task?.let { ChatThread.from(it) }
                    main.post {
                        if (forked != null && newThreadId.isNotBlank()) {
                            threads = (listOf(forked) + threads).sortedWith(threadOrder)
                            emitFleet()
                            onOpened(newThreadId)
                        } else {
                            fail(context.getString(com.openmausbot.android.R.string.chat_native_error_fork))
                        }
                    }
                },
                onFailure = { error -> main.post { fail(error.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_fork)) } },
            )
        }
    }

    fun exportThread(titleFallback: String) {
        val thread = currentThread ?: return
        io.execute {
            val markdown = runCatching { api.exportThread(thread.threadId) }.getOrNull()
            main.post {
                if (markdown.isNullOrBlank()) {
                    fail(context.getString(com.openmausbot.android.R.string.chat_native_error_export))
                } else {
                    listener?.onExported(thread.threadId, thread.title.ifBlank { titleFallback }, markdown)
                }
            }
        }
    }

    // ------------------------------------------------------------ cards/models

    /**
     * Answers an approval/question card the way the web's `decideRequest` does:
     * a grant key ("Always allow this tool") is persisted through the bot's
     * always-allow endpoint first, then the decision goes to the thread's
     * respond endpoint with the same body fields.
     */
    fun respondCard(decision: ChatDecision, onDone: (Boolean) -> Unit = {}) {
        val thread = currentThread ?: return
        val ownerBot = bot
        val requestId = decision.requestId
        val behavior = decision.behavior
        io.execute {
            var failure: Throwable? = null
            if (behavior == "allow" && decision.allowKey != null) {
                if (ownerBot == null) {
                    failure = IllegalStateException(context.getString(com.openmausbot.android.R.string.chat_native_error_approval))
                } else {
                    runCatching { api.alwaysAllow(ownerBot.id, thread.threadId, decision.allowKey) }
                        .onFailure { failure = it }
                }
            }
            val result = if (failure != null) {
                Result.failure(failure!!)
            } else {
                runCatching {
                    api.respond(
                        threadId = thread.threadId,
                        requestId = requestId,
                        behavior = behavior,
                        message = decision.message,
                        always = decision.always,
                        rememberCommand = decision.rememberCommand,
                    )
                }
            }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_approval)) }
                onDone(result.isSuccess)
                if (result.isSuccess) currentThread?.let { t -> io.execute { refreshThreadQuietly(t.threadId) } }
            }
        }
    }

    fun dismissCard(message: ChatMsg) {
        val thread = currentThread ?: return
        val ownerBot = bot ?: return
        io.execute {
            val result = runCatching { api.dismissCard(ownerBot.id, message.id, thread.threadId) }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_approval)) }
                if (result.isSuccess) currentThread?.let { t -> io.execute { refreshThreadQuietly(t.threadId) } }
            }
        }
    }

    fun loadModels() {
        if (modelCatalog != null) {
            listener?.onModelsLoaded(modelCatalog)
            return
        }
        io.execute {
            val catalog = runCatching { api.modelCatalog() }.getOrNull()
            if (closed) return@execute
            main.post {
                modelCatalog = catalog
                listener?.onModelsLoaded(catalog)
            }
        }
    }

    fun setModel(instanceId: String, model: String) {
        val thread = currentThread ?: return
        val ownerBot = bot ?: return
        val selection = JSONObject().put("instanceId", instanceId).put("model", model)
        io.execute {
            val result = runCatching {
                api.patchThread(
                    ownerBot.id,
                    thread.threadId,
                    JSONObject().put("modelSelection", selection),
                )
            }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_model)) }
                if (result.isSuccess) reloadFleet()
            }
        }
    }

    // ----------------------------------------------------------- queued sends

    fun steerQueued(queueId: String) {
        val thread = currentThread ?: return
        val ownerBot = bot
        val ownerGroup = group
        io.execute {
            val result = runCatching { api.steerQueued(ownerBot?.id, ownerGroup?.id, thread.threadId, queueId) }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_steer)) }
                queued = queued.filterNot { it.queueId == queueId }
                listener?.onQueueChanged(queued)
            }
        }
    }

    fun cancelQueued(queueId: String) {
        val thread = currentThread ?: return
        val ownerBot = bot
        val ownerGroup = group
        io.execute {
            val result = runCatching { api.cancelQueued(ownerBot?.id, ownerGroup?.id, thread.threadId, queueId) }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_queue)) }
                queued = queued.filterNot { it.queueId == queueId }
                listener?.onQueueChanged(queued)
            }
        }
    }

    // ------------------------------------------------------------- attachments

    fun addAttachment(uri: Uri): PendingAttachment? {
        val picked = ChatFiles.read(context, uri) ?: run {
            fail(context.getString(com.openmausbot.android.R.string.chat_native_error_attachment_read))
            return null
        }
        if (picked.bytes.size > MAX_ATTACHMENT_BYTES) {
            fail(context.getString(com.openmausbot.android.R.string.chat_native_error_attachment_size, picked.name))
            return null
        }
        val draft = PendingAttachment(
            localId = UUID.randomUUID().toString(),
            name = picked.name,
            mime = picked.mime,
            size = picked.bytes.size.toLong(),
            image = picked.image,
            progress = 0.1f,
            preview = if (picked.image) picked.bytes else null,
        )
        pendingAttachments = pendingAttachments + draft
        listener?.onAttachmentsChanged(pendingAttachments)
        io.execute {
            var uploaded = runCatching {
                if (picked.image) api.uploadImage(picked.bytes, picked.mime, picked.name)
                else api.uploadFile(picked.bytes, picked.mime, picked.name)
            }
            // A cold start can attach before the bundled server answers: wait for
            // it instead of dropping the person's attachment as "Failed".
            val uploadDeadline = System.currentTimeMillis() + 45_000
            while (uploaded.isFailure && System.currentTimeMillis() < uploadDeadline) {
                val failure = uploaded.exceptionOrNull()
                val unreachable = failure is java.io.IOException ||
                    generateSequence<Throwable>(failure) { it.cause }
                        .any { it is java.io.IOException || it is java.net.ConnectException }
                if (!unreachable) break
                Thread.sleep(1500)
                uploaded = runCatching {
                    if (picked.image) api.uploadImage(picked.bytes, picked.mime, picked.name)
                    else api.uploadFile(picked.bytes, picked.mime, picked.name)
                }
            }
            uploaded.onSuccess {
                android.util.Log.i("OMBChatAttach", "uploaded name=${it.name} path=${it.path} bytes=${it.bytes} mime=${it.mime}")
            }.onFailure {
                android.util.Log.w("OMBChatAttach", "upload failed name=${picked.name}: ${it.message}")
            }
            main.post {
                pendingAttachments = pendingAttachments.map { item ->
                    if (item.localId != draft.localId) item
                    else uploaded.fold(
                        onSuccess = { item.copy(uploaded = it, progress = 1f) },
                        onFailure = { item.copy(error = it.message) },
                    )
                }
                listener?.onAttachmentsChanged(pendingAttachments)
                val current = pendingAttachments.firstOrNull { it.localId == draft.localId }
                if (current?.error != null) {
                    fail(context.getString(com.openmausbot.android.R.string.chat_native_error_attachment_upload, current.name))
                }
            }
        }
        return draft
    }

    fun removeAttachment(localId: String) {
        pendingAttachments = pendingAttachments.filterNot { it.localId == localId }
        listener?.onAttachmentsChanged(pendingAttachments)
    }

    // ---------------------------------------------------------------------- live

    private fun connectEvents() {
        events?.stop()
        val stream = ChatApi.Events(
            context = context,
            onFrame = { frame -> dispatchFrame(frame) },
            onConnection = { isConnected, detail ->
                main.post {
                    if (closed) return@post
                    connected = isConnected
                    listener?.onConnectionChanged(isConnected, detail)
                    if (isConnected) refresh()
                }
            },
        )
        events = stream
        stream.start()
    }

    private fun dispatchFrame(frame: JSONObject) {
        if (closed) return
        when (frame.optString("kind")) {
            "message", "message.patch" -> {
                val threadId = frame.optString("threadId")
                if (threadId != currentThread?.threadId) return
                val message = frame.optJSONObject("message")?.let { ChatMsg.from(it) } ?: return
                main.post { applyMessage(message) }
            }
            "runtime" -> {
                val event = frame.optJSONObject("event") ?: return
                main.post { applyRuntime(event) }
            }
            "thread" -> {
                val threadId = frame.optString("threadId")
                if (threadId != currentThread?.threadId) return
                val leaf = frame.optString("activeLeafId").takeIf { it.isNotBlank() }
                if (leaf != null && leaf != activeLeafId) {
                    io.execute { refreshThreadQuietly(threadId) }
                }
            }
            "bot" -> {
                val payload = frame.optJSONObject("bot") ?: return
                val fresh = ChatBot.from(payload)
                val partial = frame.optBoolean("tasksPartial", false)
                if (fresh.id != bot?.id) return
                main.post {
                    if (closed) return@post
                    // `?frames=thread` sends only the changed threads: keep every other one.
                    val mergedThreads = if (partial) {
                        val changed = fresh.threads.associateBy { it.threadId }
                        val kept = threads.map { changed[it.threadId] ?: it }
                        kept + changed.values.filter { thread -> kept.none { it.threadId == thread.threadId } }
                    } else {
                        fresh.threads
                    }.sortedWith(threadOrder)
                    val merged = fresh.copy(threads = mergedThreads)
                    bot = merged
                    threads = mergedThreads
                    currentThread?.let { current ->
                        threads.firstOrNull { it.threadId == current.threadId }?.let { currentThread = it }
                    }
                    busy = currentThread?.busy ?: busy
                    emitFleet()
                    listener?.onBusyChanged(busy, turnId)
                }
            }
            "group" -> {
                val payload = frame.optJSONObject("group") ?: return
                if (payload.optString("id") != group?.id) return
                io.execute { reloadFleet() }
            }
            else -> Unit
        }
    }

    // ---------------------------------------------------------------- branches

    /** Replaces the transcript with the server page's active branch (web does the same walk). */
    private fun applyPage(page: ChatMessagePage) {
        allMessages = page.messages
        activeLeafId = page.activeLeafId
        messages = activePathOf(page.messages, page.activeLeafId).toMutableList()
    }

    private fun activePathOf(all: List<ChatMsg>, leafId: String?): List<ChatMsg> {
        if (leafId == null) return all
        val byId = all.associateBy { it.id }
        if (!byId.containsKey(leafId)) return all
        val path = ArrayList<ChatMsg>(all.size)
        val seen = HashSet<String>()
        var cursor: ChatMsg? = byId[leafId]
        while (cursor != null && seen.add(cursor.id)) {
            path.add(cursor)
            cursor = cursor.parentId?.let(byId::get)
        }
        path.reverse()
        if (path.size < 2) return all
        // Rows that arrived after the branch leaf (a live append not yet linked)
        // stay visible instead of vanishing under the path filter.
        val pathIds = path.mapTo(HashSet()) { it.id }
        val leafAt = path.last().at
        val trailing = all.filter { it.id !in pathIds && it.at > leafAt }
        return path + trailing
    }

    /**
     * Position among the sibling versions sharing a parent, for the branch
     * arrows. Root rows are skipped on purpose: legacy imports and injected
     * rows carry no parent chain, and the first line of a conversation having
     * an edit is the one branch shape this view does not draw (the web does).
     */
    fun branchInfo(messageId: String): BranchInfo? {
        val target = allMessages.firstOrNull { it.id == messageId } ?: return null
        if (target.parentId == null) return null
        val siblings = allMessages
            .filter { it.parentId != null && it.parentId == target.parentId }
            .sortedWith(compareBy({ it.at }, { it.id }))
        if (siblings.size <= 1) return null
        val index = siblings.indexOfFirst { it.id == messageId }
        if (index < 0) return null
        return BranchInfo(
            index = index,
            count = siblings.size,
            prevId = siblings.getOrNull(index - 1)?.id,
            nextId = siblings.getOrNull(index + 1)?.id,
        )
    }

    /**
     * Switches the thread's active branch, the web's `switchBranch` dispatch
     * (`POST /api/bots/<b>/active-branch {threadId, messageId}`). Rooms let the
     * web pick a branch per member; the server has no group variant, so the
     * arrows are only offered in bot conversations.
     */
    fun switchBranch(messageId: String) {
        val thread = currentThread ?: return
        val ownerBot = bot ?: return
        if (groupId() != null) return
        io.execute {
            val result = runCatching { api.switchBranch(ownerBot.id, thread.threadId, messageId) }
            main.post {
                result.onFailure { fail(it.message ?: context.getString(com.openmausbot.android.R.string.chat_native_error_branch)) }
            }
            if (result.isSuccess) {
                runCatching { api.threadPage(thread.threadId, limit = FIRST_PAGE) }.getOrNull()?.let { page ->
                    main.post {
                        if (closed || currentThread?.threadId != thread.threadId) return@post
                        applyPage(page)
                        hasMore = page.hasMore
                        renderedThreadId = thread.threadId
                        listener?.onMessagesReplaced(bot, group, currentThread, messages.toList(), page.hasMore)
                        if (page.activeLeafId != null) activeLeafId = page.activeLeafId
                    }
                }
            }
        }
    }

    private fun groupId(): String? = group?.id

    private fun applyMessage(message: ChatMsg) {
        if (closed) return
        allMessages = if (allMessages.any { it.id == message.id }) {
            allMessages.map { if (it.id == message.id) message else it }
        } else {
            allMessages + message
        }
        // A server echo of an optimistic line replaces it by sendId, not by id.
        val sendMatch = message.sendId?.let { sendId -> messages.indexOfFirst { it.sendId == sendId && it.local } } ?: -1
        if (sendMatch >= 0) {
            messages = messages.toMutableList().apply { this[sendMatch] = message }
            listener?.onMessagePatched(message)
            return
        }
        val existing = messages.indexOfFirst { it.id == message.id }
        if (existing >= 0) {
            messages = messages.toMutableList().apply { this[existing] = message }
            listener?.onMessagePatched(message)
        } else {
            messages = messages.toMutableList().apply { add(message) }
            listener?.onMessageAppended(message)
        }
        if (message.isBot) {
            streamingText = ""
            streamingReasoning = ""
            listener?.onStreamingChanged("")
            listener?.onReasoningChanged("")
        }
    }

    private fun applyRuntime(event: JSONObject) {
        if (closed) return
        if (event.optString("threadId") != currentThread?.threadId) return
        when (event.optString("type")) {
            "content.delta" -> {
                val delta = event.optString("delta")
                if (delta.isEmpty()) return
                when (event.optString("streamKind")) {
                    "assistant_text" -> {
                        streamingText += delta
                        listener?.onStreamingChanged(streamingText)
                    }
                    "reasoning_text" -> {
                        streamingReasoning = (streamingReasoning + delta).takeLast(12_000)
                        listener?.onReasoningChanged(streamingReasoning)
                    }
                }
            }
            "turn.started" -> {
                busy = true
                turnId = event.optString("turnId").takeIf { it.isNotBlank() }
                streamingReasoning = ""
                listener?.onReasoningChanged("")
                listener?.onBusyChanged(true, turnId)
            }
            "turn.completed", "session.exited" -> {
                busy = false
                turnId = null
                if (streamingText.isNotEmpty()) {
                    streamingText = ""
                    listener?.onStreamingChanged("")
                }
                if (streamingReasoning.isNotEmpty()) {
                    streamingReasoning = ""
                    listener?.onReasoningChanged("")
                }
                listener?.onBusyChanged(false, null)
            }
            "thread.token-usage.updated" -> Unit
            else -> Unit
        }
    }

    private fun fail(message: String) {
        if (closed) return
        listener?.onOperationFailed(message)
    }

    private companion object {
        const val FIRST_PAGE = 40
        const val POLL_MS = 1_000L
        const val BOT_REFRESH_MS = 5_000L
        const val MAX_ATTACHMENT_BYTES = 25 * 1024 * 1024
        const val MAX_START_ATTEMPTS = 20
        const val START_RETRY_MS = 1_500L
    }
}

private fun ChatBot?.botOrEmpty(): ChatBot =
    this ?: ChatBot("", "", "", null, false, null, false, null, null, null, threads = emptyList())
