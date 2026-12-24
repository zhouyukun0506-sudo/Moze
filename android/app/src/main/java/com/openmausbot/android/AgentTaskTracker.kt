package com.openmausbot.android

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.SystemClock
import org.json.JSONObject

/**
 * Tracks the active agent/automation task and renders it as the Android
 * Live Update notification (API 36+: `Notification.ProgressStyle` +
 * `setShortCriticalText` + `FLAG_PROMOTED_ONGOING`; API 26-35: a plain
 * ongoing progress notification).
 *
 * State lives in the `:harness` process (the MCP bridge updates it), and the
 * latest snapshot is mirrored into [AgentTaskStore] so `:app`'s Control
 * Center and the accessibility service can read it too.
 */
object AgentTaskTracker {

    enum class State(val wire: String) {
        IDLE("idle"),
        THINKING("thinking"),
        OPERATING_PHONE("operating_phone"),
        ORGANIZING_FILES("organizing_files"),
        PAUSED("paused"),
        DONE("done"),
        ERROR("error");

        fun active(): Boolean = this == THINKING || this == OPERATING_PHONE || this == ORGANIZING_FILES
    }

    data class Task(
        val state: State = State.IDLE,
        val title: String = "",
        val detail: String = "",
        val progress: Int = -1,          // 0..100, -1 = indeterminate
        val startedAt: Long = 0L,        // elapsedRealtime()
        val target: String = "",         // app / bot name
        val botId: String = "",          // active server bot, for notification Stop
        val threadId: String = "",       // active server thread, for notification Stop
    ) {
        val active: Boolean get() = state.active()
    }

    @Volatile private var current = Task()
    @Volatile private var pausedFrom: State? = null
    @Volatile private var stopPending = false
    @Volatile private var stopSeq = 0
    @Volatile private var stopAcceptedElapsed = 0L
    private var lastPushAt = 0L
    private var lastPushState: Task? = null

    @Synchronized
    fun update(
        state: State? = null,
        title: String? = null,
        detail: String? = null,
        progress: Int? = null,
        target: String? = null,
        botId: String? = null,
        threadId: String? = null,
    ): Task {
        val previous = current
        val nextState = state ?: previous.state
        val startedAt = when {
            nextState == State.IDLE || nextState == State.DONE || nextState == State.ERROR -> 0L
            previous.startedAt == 0L || previous.state == State.IDLE -> SystemClock.elapsedRealtime()
            else -> previous.startedAt
        }
        val terminal = nextState == State.IDLE || nextState == State.DONE || nextState == State.ERROR
        current = Task(
            state = nextState,
            title = title ?: previous.title,
            detail = detail ?: previous.detail,
            progress = progress ?: previous.progress,
            startedAt = startedAt,
            target = target ?: previous.target,
            botId = botId ?: if (terminal) "" else previous.botId,
            threadId = threadId ?: if (terminal) "" else previous.threadId,
        )
        if (nextState != State.PAUSED) pausedFrom = null
        push(current)
        return current
    }

    fun current(): Task = current

    /**
     * Refreshes the server Stop target without changing the visible state or
     * re-posting the notification (used while locally paused, when the turn
     * may finish and another one start server-side).
     */
    @Synchronized
    fun syncTarget(botId: String, threadId: String) {
        val previous = current
        if (previous.botId == botId && previous.threadId == threadId) return
        current = previous.copy(botId = botId, threadId = threadId)
        AgentTaskStore.write(current)
    }

    /**
     * Local-only pause: the server has no pause API, so the turn keeps running
     * server-side while accessibility gestures are refused. Remember which
     * active state was showing so resume restores it instead of guessing
     * OPERATING_PHONE.
     */
    @Synchronized
    fun pause(): Task {
        val previous = current.state
        if (previous == State.PAUSED) return current
        pausedFrom = if (previous.active()) previous else State.IDLE
        return update(state = State.PAUSED)
    }

    /** Restores the state remembered by [pause]; falls back to IDLE after a process loss. */
    @Synchronized
    fun resume(): Task {
        val restore = pausedFrom?.takeIf { it.active() } ?: State.IDLE
        pausedFrom = null
        return update(state = restore)
    }

    /**
     * Marks a server-side Stop request in flight. While pending, the status loop
     * must neither clear nor resurrect the task until the server answers.
     */
    @Synchronized
    fun beginStop(): Int {
        stopSeq += 1
        stopPending = true
        stopAcceptedElapsed = 0L
        return stopSeq
    }

    /**
     * Completes the Stop request identified by [token]. Returns false when a
     * newer Stop request superseded it (that newer one owns the outcome).
     */
    @Synchronized
    fun finishStop(token: Int, accepted: Boolean): Boolean {
        if (token != stopSeq) return false
        stopPending = false
        stopAcceptedElapsed = if (accepted) SystemClock.elapsedRealtime() else 0L
        return true
    }

    /** The server reported no active turn; end any post-Stop suppression early. */
    @Synchronized
    fun noteServerIdle() {
        if (!stopPending) stopAcceptedElapsed = 0L
    }

    fun isStopPending(): Boolean = stopPending

    /** True briefly after an accepted Stop so stale polling cannot resurrect THINKING. */
    fun stopSettling(): Boolean {
        if (stopPending) return true
        val acceptedAt = stopAcceptedElapsed
        return acceptedAt > 0L && SystemClock.elapsedRealtime() - acceptedAt < STOP_SETTLE_MS
    }

    @Synchronized
    fun push(task: Task = current) {
        val now = SystemClock.elapsedRealtime()
        val last = lastPushState
        val changed = last == null ||
            last.state != task.state || last.title != task.title ||
            last.detail != task.detail || last.progress != task.progress
        // Notifications are throttled: at most one per 400 ms unless state changed.
        if (!changed && now - lastPushAt < 400) return
        lastPushAt = now
        lastPushState = task
        AgentTaskStore.write(task)
        val context = HarnessContextHolder.get() ?: return
        try {
            TaskNotifications.post(context, task)
        } catch (_: SecurityException) {
        }
    }

    @Synchronized
    fun clear() {
        current = Task()
        pausedFrom = null
        push(current)
        val context = HarnessContextHolder.get() ?: return
        try {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? android.app.NotificationManager
            manager?.cancel(TaskNotifications.NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
    }

    fun fromArgs(args: JSONObject): Task {
        val stateText = args.optString("state", "").trim()
        val state = State.entries.firstOrNull { it.wire == stateText } ?: current().state
        val progress = if (args.has("progress")) args.optInt("progress", -1).coerceIn(-1, 100) else current().progress
        return Task(
            state = state,
            title = args.optString("title", current().title),
            detail = args.optString("detail", current().detail),
            progress = progress,
            startedAt = current().startedAt,
            target = args.optString("target", current().target),
            botId = if (args.has("botId")) args.optString("botId") else current().botId,
            threadId = if (args.has("threadId")) args.optString("threadId") else current().threadId,
        )
    }

    private const val STOP_SETTLE_MS = 20_000L
}

/** Application context holder for the `:harness` process (set by HarnessService). */
object HarnessContextHolder {
    @Volatile private var appContext: Context? = null

    fun set(context: Context) {
        appContext = context.applicationContext
    }

    fun get(): Context? = appContext
}

/** Durable copy of the task snapshot for cross-process readers. */
object AgentTaskStore {
    fun file(context: Context) = java.io.File(context.filesDir, "logs/agent-task.json")

    fun write(task: AgentTaskTracker.Task) {
        val context = HarnessContextHolder.get() ?: return
        try {
            file(context).writeText(toJson(task).toString())
        } catch (_: Throwable) {
        }
    }

    fun read(context: Context): AgentTaskTracker.Task {
        val target = file(context)
        if (!target.isFile) return AgentTaskTracker.Task()
        return try {
            fromJson(JSONObject(target.readText()))
        } catch (_: Throwable) {
            AgentTaskTracker.Task()
        }
    }

    fun toJson(task: AgentTaskTracker.Task): JSONObject = JSONObject().apply {
        put("state", task.state.wire)
        put("title", task.title)
        put("detail", task.detail)
        put("progress", task.progress)
        put("startedAt", task.startedAt)
        put("target", task.target)
        put("botId", task.botId)
        put("threadId", task.threadId)
        put("active", task.active)
    }

    fun fromJson(json: JSONObject): AgentTaskTracker.Task {
        val state = AgentTaskTracker.State.entries.firstOrNull { it.wire == json.optString("state") }
            ?: AgentTaskTracker.State.IDLE
        return AgentTaskTracker.Task(
            state = state,
            title = json.optString("title"),
            detail = json.optString("detail"),
            progress = json.optInt("progress", -1),
            startedAt = json.optLong("startedAt", 0L),
            target = json.optString("target"),
            botId = json.optString("botId"),
            threadId = json.optString("threadId"),
        )
    }
}

/**
 * Notification rendering. Kept separate from [NotificationHelper] so the
 * page-facing helpers stay untouched.
 */
object TaskNotifications {
    const val NOTIFICATION_ID = 4102
    const val ACTION_TOGGLE_PAUSE = "com.openmausbot.android.action.TOGGLE_PAUSE"
    const val ACTION_STOP_TASK = "com.openmausbot.android.action.STOP_TASK"
    const val LIVE_UPDATE_CHANNEL = "live-updates"

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? android.app.NotificationManager ?: return
        if (manager.getNotificationChannel(LIVE_UPDATE_CHANNEL) != null) return
        val channel = android.app.NotificationChannel(
            LIVE_UPDATE_CHANNEL,
            context.getString(R.string.live_update_channel_name),
            android.app.NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = context.getString(R.string.live_update_channel_description)
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        try {
            manager.createNotificationChannel(channel)
        } catch (_: Throwable) {
        }
    }

    fun post(context: Context, task: AgentTaskTracker.Task) {
        if (!NotificationHelper.notificationsAllowed(context)) return
        ensureChannel(context)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? android.app.NotificationManager ?: return
        if (task.active || task.state == AgentTaskTracker.State.PAUSED) {
            val notification = if (Build.VERSION.SDK_INT >= 36) {
                runCatching { buildLiveUpdate(context, task, manager.canPostPromotedNotifications()) }
                    .getOrElse { buildFallback(context, task) }
            } else {
                buildFallback(context, task)
            }
            manager.notify(LIVE_UPDATE_TAG, NOTIFICATION_ID, notification)
        } else {
            manager.cancel(LIVE_UPDATE_TAG, NOTIFICATION_ID)
        }
    }

    // A display-only snapshot from the existing local index. Never use it
    // for routing, control, or persistent task state.
    private data class Summary(
        val botId: String, val threadId: String, val count: Int,
        val name: String, val activity: String, val sampledAt: Long,
    )
    @Volatile private var summary: Summary? = null

    fun observeIndex(bots: org.json.JSONArray, turns: List<Pair<String, String>>, truncated: Boolean) {
        if (truncated || turns.isEmpty()) {
            summary = null
            return
        }
        val (botId, threadId) = turns.singleOrNull() ?: ("" to "")
        val bot = if (botId.isEmpty()) null else (0 until bots.length())
            .asSequence().mapNotNull(bots::optJSONObject).firstOrNull { it.optString("id") == botId }
        val tasks = bot?.optJSONArray("tasks")
        val row = tasks?.let { list ->
            (0 until list.length()).asSequence().mapNotNull(list::optJSONObject)
                .firstOrNull { it.optString("threadId") == threadId &&
                    MozeLocalNotificationRules.working(it.optBoolean("busy"), it.optString("activity")) }
        } ?: bot
        val hidden = listOfNotNull(bot, row).any {
            it.optBoolean("private") || it.optBoolean("hidden") || it.optBoolean("sidebarHidden")
        }
        val name = if (hidden) "" else bot?.optString("name").orEmpty()
            .filterNot { it.isISOControl() || Character.getType(it) == Character.FORMAT.toInt() }
            .trim().take(28)
        summary = Summary(botId, threadId, turns.size, name, row?.optString("activity").orEmpty(),
            SystemClock.elapsedRealtime())
    }

    private data class Copy(val short: String, val title: String, val line: String, val sub: String)

    private fun display(context: Context, task: AgentTaskTracker.Task): Copy {
        val zh = context.resources.configuration.locales[0].language == "zh"
        fun t(en: String, cn: String) = if (zh) cn else en
        val chat = summary?.takeIf {
            task.state == AgentTaskTracker.State.THINKING && it.botId == task.botId &&
                it.threadId == task.threadId && SystemClock.elapsedRealtime() - it.sampledAt in 0..20_000L
        }
        val count = chat?.count ?: 0
        val paused = task.state == AgentTaskTracker.State.PAUSED
        val percent = task.progress.takeIf { it in 0..100 }?.let { "$it%" }
        val stage = when {
            paused -> t("Phone actions paused", "手机操作已暂停")
            task.state == AgentTaskTracker.State.OPERATING_PHONE -> t("Controlling phone", "正在操作手机")
            task.state == AgentTaskTracker.State.ORGANIZING_FILES -> t("Organizing files", "正在整理文件")
            count > 1 -> t("$count active sessions", "$count 个会话进行中")
            chat?.activity == "streaming" -> t("Writing a reply", "正在回复")
            chat?.activity == "thinking" -> t("Thinking", "正在思考")
            else -> t("Working", "正在处理")
        }
        val short = when {
            paused -> t("Pause", "已暂停")
            percent != null -> percent
            count > 1 -> t("$count live", "$count 个会话")
            task.state == AgentTaskTracker.State.OPERATING_PHONE -> t("Phone", "操作中")
            task.state == AgentTaskTracker.State.ORGANIZING_FILES -> t("Files", "整理中")
            chat?.activity == "streaming" -> t("Reply", "回复中")
            chat?.activity == "thinking" -> t("Think", "思考中")
            else -> t("Busy", "处理中")
        }
        val title = task.title.trim().takeUnless { it in setOf("Operating the phone", "Organizing files", "AI task") }
            .orEmpty().take(60).ifBlank { chat?.name.orEmpty() }.ifBlank { stage }
        val line = listOfNotNull(
            stage.takeIf { it != title },
            percent,
            if (paused) t("Server work may continue", "服务端任务可能仍在运行")
            else task.detail.trim().take(80).takeIf { it.isNotBlank() && it != title && it != task.state.wire },
        ).distinct().joinToString(" · ").ifBlank {
            t("On this phone · Tap to open Moze", "本机任务 · 点按查看")
        }
        return Copy(short, title, line, if (paused) t("Paused", "本机已暂停") else t("On device", "本机任务"))
    }

    private fun base(context: Context, task: AgentTaskTracker.Task, copy: Copy): Notification.Builder {
        val paused = task.state == AgentTaskTracker.State.PAUSED
        val builder = Notification.Builder(context, LIVE_UPDATE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setColor(if (paused) 0xFFD48A22.toInt() else 0xFF1676D9.toInt())
            .setContentTitle(copy.title)
            .setContentText(copy.line)
            .setSubText(copy.sub)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(NotificationHelper.openIntent(context, 77, null, null))
        if (task.startedAt > 0L) {
            builder.setWhen(System.currentTimeMillis() - (SystemClock.elapsedRealtime() - task.startedAt))
                .setShowWhen(true).setUsesChronometer(!paused)
        }
        addActions(context, task, builder)
        return builder
    }

    /** API 36+: the real Live Update (流体云) card. */
    private fun buildLiveUpdate(context: Context, task: AgentTaskTracker.Task, promote: Boolean): android.app.Notification {
        val copy = display(context, task)
        val style = android.app.Notification.ProgressStyle()
            .setProgressTrackerIcon(Icon.createWithResource(context, R.drawable.ic_stat_harness))
        if (task.progress in 0..100) {
            style.setProgress(task.progress)
            if (task.progress > 0) {
                style.addProgressSegment(android.app.Notification.ProgressStyle.Segment(task.progress).setColor(0xFF278CFF.toInt()))
            }
            if (task.progress < 100) {
                style.addProgressSegment(
                    android.app.Notification.ProgressStyle.Segment(100 - task.progress).setColor(0x405B96CB),
                )
            }
            style.setProgressIndeterminate(false)
        } else {
            style.setProgressIndeterminate(true)
        }
        val builder = base(context, task, copy)
            .setStyle(style)
            .setShortCriticalText(copy.short)
        // Android 36's installed SDK doesn't expose the newer Builder method.
        // Use the documented extras request before build, never set the OS result flag.
        if (promote) builder.extras.putBoolean("android.requestPromotedOngoing", true)
        return builder.build()
    }

    private fun buildFallback(context: Context, task: AgentTaskTracker.Task): android.app.Notification {
        val builder = base(context, task, display(context, task))
        if (task.progress in 0..100) builder.setProgress(100, task.progress, false)
        else builder.setProgress(0, 0, task.active)
        return builder.build()
    }

    private fun addActions(context: Context, task: AgentTaskTracker.Task, builder: android.app.Notification.Builder) {
        if (!task.active && task.state != AgentTaskTracker.State.PAUSED) return
        val pauseLabel = context.getString(
            if (task.state == AgentTaskTracker.State.PAUSED) R.string.task_action_resume else R.string.task_action_pause,
        )
        val toggle = PendingIntent.getService(
            context,
            51,
            Intent(context, HarnessService::class.java).setAction(ACTION_TOGGLE_PAUSE),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            context,
            52,
            Intent(context, HarnessService::class.java).setAction(ACTION_STOP_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        builder.addAction(
            android.app.Notification.Action.Builder(
                Icon.createWithResource(context, if (task.state == AgentTaskTracker.State.PAUSED) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause),
                pauseLabel,
                toggle,
            ).build(),
        )
        builder.addAction(
            android.app.Notification.Action.Builder(
                Icon.createWithResource(context, R.drawable.ic_close),
                context.getString(R.string.task_action_stop),
                stop,
            ).build(),
        )
    }

    private const val LIVE_UPDATE_TAG = "agent-task"
}
