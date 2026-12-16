package com.openmausbot.android

import com.openmausbot.android.core.state.repositories.SettingsUsageProjection
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The data layer behind the native surfaces (Inbox, Rooms, Routines, Files and
 * Usage).
 *
 * It talks to exactly the interfaces the web app itself uses: the bundled
 * server's loopback HTTP API through [SettingsApi] (`/api/inbox`, `/api/bots`,
 * `/api/groups`, `/api/routines`, `/api/usage`, `/api/config`) plus the
 * on-device workspace directories the bots write (`omb-data/workspaces`,
 * `omb-data/task-workspaces`, `files/workspaces`). Nothing here invents a
 * second data source, so a screen can never disagree with the web app.
 *
 * Reads throw [SurfacesError] with the server's own message so the state layer
 * ([com.openmausbot.android.feature.surfaces.SurfacesState]) can carry it into
 * the designed error state. Writes return [ApiResult].
 *
 * The page bodies never call this object directly: mutations go through
 * `feature/surfaces/SurfacesActions.kt` and reads through `SurfacesState`.
 */
object SurfacesApi {

    /** A failed read, carrying the server's message (or the HTTP code). */
    class SurfacesError(message: String) : Exception(message)

    data class ApiResult(
        val ok: Boolean,
        val code: Int = 0,
        val error: String? = null,
        val body: JSONObject? = null,
    )

    // ------------------------------------------------------------------ helpers

    private fun errorText(raw: String): String = try {
        JSONObject(raw).optString("error").ifBlank { raw.take(240) }
    } catch (_: Throwable) {
        raw.take(240)
    }

    private fun call(context: Context, method: String, path: String, body: JSONObject? = null): ApiResult {
        val result = SettingsApi.call(context, method, path, body?.toString())
        return ApiResult(
            ok = result.ok,
            code = result.code,
            error = if (result.ok) null else (result.error ?: errorText(result.body)),
            body = if (result.ok) {
                try {
                    JSONObject(result.body)
                } catch (_: Throwable) {
                    null
                }
            } else {
                null
            },
        )
    }

    private fun json(context: Context, path: String): JSONObject {
        val result = call(context, "GET", path)
        if (!result.ok) throw SurfacesError(result.error ?: result.code.toString())
        return result.body ?: throw SurfacesError("The server sent an answer this screen cannot read.")
    }

    private fun JSONObject.optLongOr(key: String, fallback: Long = 0L): Long =
        if (has(key) && !isNull(key)) optLong(key, fallback) else fallback

    private fun JSONObject.optStringOrNull(key: String): String? =
        if (!has(key) || isNull(key)) null else optString(key).ifBlank { null }

    private fun JSONObject.stringList(key: String): List<String> {
        val array = optJSONArray(key) ?: return emptyList()
        val out = ArrayList<String>(array.length())
        for (index in 0 until array.length()) {
            array.optString(index).takeIf { it.isNotBlank() }?.let(out::add)
        }
        return out
    }

    private fun JSONObject.intList(key: String): List<Int> {
        val array = optJSONArray(key) ?: return emptyList()
        val out = ArrayList<Int>(array.length())
        for (index in 0 until array.length()) {
            if (!array.isNull(index)) out.add(array.optInt(index))
        }
        return out
    }

    private fun JSONObject.doubleOrNull(key: String): Double? {
        if (!has(key) || isNull(key)) return null
        val value = optDouble(key, Double.NaN)
        return if (value.isNaN()) null else value
    }

    // -------------------------------------------------------------------- inbox

    /**
     * One row of the server's Inbox (`GET /api/inbox`): a question, approval,
     * notice or finished report a bot or room left for the person. This is the
     * same list the web app's Inbox panel renders.
     */
    data class InboxRow(
        val id: String,
        val kind: String,
        val tab: String,
        val fromName: String,
        val botId: String,
        val threadId: String,
        val title: String,
        val text: String,
        val at: Long,
        val unread: Boolean,
    )

    data class InboxData(
        val rows: List<InboxRow>,
        val unreadCount: Int,
    ) {
        /** Rows the web app groups under "Needs you". */
        val needsYou: List<InboxRow> get() = rows.filter { it.tab == "needs-you" || it.kind == "ask" || it.kind == "approval" }

        /** Everything else: notices, replies and finished work. */
        val activity: List<InboxRow> get() = rows - needsYou.toSet()
    }

    /**
     * The richer Inbox the native Inbox screen renders: the server's needs-you
     * rows with their origin conversation. Throws on failure so the state layer
     * can show the designed error state.
     */
    fun inboxRows(context: Context): InboxData {
        val root = json(context, "/api/inbox")
        val rows = ArrayList<InboxRow>()
        root.optJSONArray("rows")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                val id = row.optString("id").ifBlank { continue }
                val from = row.optJSONObject("from") ?: JSONObject()
                val origin = row.optJSONObject("origin") ?: JSONObject()
                rows.add(
                    InboxRow(
                        id = id,
                        kind = row.optString("kind", "notice"),
                        tab = row.optString("tab", ""),
                        fromName = from.optString("name").ifBlank { context.getString(R.string.surfaces_unknown_bot) },
                        botId = from.optString("botId").ifBlank { origin.optString("botId") },
                        threadId = origin.optString("threadId"),
                        title = origin.optString("title").ifBlank {
                            row.optString("text").take(80).ifBlank { context.getString(R.string.surfaces_inbox_untitled_thread) }
                        },
                        text = row.optString("text"),
                        at = row.optLongOr("at"),
                        unread = row.optBoolean("unread", false),
                    ),
                )
            }
        }
        return InboxData(rows.sortedByDescending { it.at }, rows.count { it.unread })
    }

    /** Marks one Inbox row read; the server keeps the row but clears its unread flag. */
    fun markInboxRowRead(context: Context, rowId: String): Boolean {
        if (rowId.isBlank()) return false
        return call(context, "POST", "/api/inbox/$rowId/read").ok
    }

    /**
     * Marks the whole Inbox read through the server's own read-all endpoint
     * (`POST /api/inbox/read-all`). Falls back to per-row reads on server
     * builds without that endpoint; returns how many rows were marked.
     */
    fun markAllInboxRead(context: Context): Int {
        val current = try {
            inboxRows(context)
        } catch (_: Throwable) {
            null
        }
        val unreadRows = current?.rows?.filter { it.unread }.orEmpty()
        val all = call(context, "POST", "/api/inbox/read-all")
        if (all.ok) return unreadRows.size
        var marked = 0
        for (row in unreadRows) {
            if (markInboxRowRead(context, row.id)) marked++
        }
        return marked
    }

    /**
     * Marks a bot thread read (`POST /api/bots/{botId}/read {threadId}`) — the
     * same call the web page makes when a conversation is opened.
     */
    fun markThreadRead(context: Context, botId: String, threadId: String): Boolean {
        if (botId.isBlank() || threadId.isBlank()) return false
        return call(context, "POST", "/api/bots/$botId/read", JSONObject().put("threadId", threadId)).ok
    }

    /**
     * Legacy per-thread shape kept for the workspace panel
     * ([com.openmausbot.android.WorkspacePanelContents]), which still draws its
     * own Inbox window against this API. It is a thin view over [inboxRows]:
     * one row per Inbox entry, with the origin conversation alongside it, so the
     * panel and the native Inbox never disagree.
     */
    data class InboxThread(
        val botId: String,
        val botName: String,
        val threadId: String,
        val title: String,
        val unread: Boolean,
        val busy: Boolean,
        val updatedAt: Long,
    )

    data class InboxView(val threads: List<InboxThread>) {
        val unreadCount: Int get() = threads.count { it.unread }
    }

    /** Legacy nullable read for the workspace panel; never throws. */
    fun inbox(context: Context): InboxView? = try {
        InboxView(
            inboxRows(context).rows.map { row ->
                InboxThread(
                    botId = row.botId,
                    botName = row.fromName,
                    threadId = row.threadId,
                    title = row.title,
                    unread = row.unread,
                    busy = false,
                    updatedAt = row.at,
                )
            }.filter { it.threadId.isNotBlank() },
        )
    } catch (_: Throwable) {
        null
    }

    /** Legacy no-context relative time kept for the workspace panel. */
    fun relativeTime(at: Long): String {
        if (at <= 0L) return ""
        val delta = System.currentTimeMillis() - at
        if (delta < 60_000L) return "now"
        if (delta < 3_600_000L) return "${delta / 60_000L}m"
        if (delta < 86_400_000L) return "${delta / 3_600_000L}h"
        if (delta < 7 * 86_400_000L) return "${delta / 86_400_000L}d"
        return SimpleDateFormat("d MMM", Locale.getDefault()).format(Date(at))
    }

    // -------------------------------------------------------------------- rooms

    /** One thread inside a room (the server calls them tasks). */
    data class RoomThread(
        val threadId: String,
        val title: String,
        val unread: Boolean,
        val working: Boolean,
        val updatedAt: Long,
    )

    /** A room: the web app's group chat, with its members and threads. */
    data class Room(
        val id: String,
        val name: String,
        val threadId: String,
        val memberIds: List<String>,
        val memberNames: List<String>,
        val unread: Boolean,
        val working: Boolean,
        val createdAt: Long,
        val lastActivity: Long,
        val bulletin: String,
        val description: String,
        val setupCompleted: Boolean,
        val threads: List<RoomThread>,
    ) {
        val threadCount: Int get() = threads.size
        val lastThread: RoomThread? get() = threads.maxByOrNull { it.updatedAt }
    }

    /**
     * Every room, resolved from the same `GET /api/bots` snapshot the home list
     * reads (`groups` with their member bots and threads). Direct-message
     * channels are skipped: they are bot-to-bot channels, not rooms.
     */
    fun rooms(context: Context): List<Room> {
        val root = json(context, "/api/bots")
        val bots = root.optJSONArray("bots") ?: JSONArray()
        val names = HashMap<String, String>()
        for (index in 0 until bots.length()) {
            val bot = bots.optJSONObject(index) ?: continue
            names[bot.optString("id")] = bot.optString("name").ifBlank { bot.optString("id") }
        }
        val groups = root.optJSONArray("groups") ?: JSONArray()
        val out = ArrayList<Room>(groups.length())
        for (index in 0 until groups.length()) {
            val group = groups.optJSONObject(index) ?: continue
            if (group.optBoolean("dm", false)) continue
            val id = group.optString("id").ifBlank { continue }
            val memberIds = group.stringList("memberIds")
            val threads = ArrayList<RoomThread>()
            var lastActivity = group.optLongOr("createdAt")
            var unread = group.optBoolean("unread", false)
            group.optJSONArray("tasks")?.let { tasks ->
                for (taskIndex in 0 until tasks.length()) {
                    val task = tasks.optJSONObject(taskIndex) ?: continue
                    val threadId = task.optString("threadId").ifBlank { continue }
                    val updatedAt = maxOf(task.optLongOr("updatedAt"), task.optLongOr("lastThreadOrderAt"))
                    lastActivity = maxOf(lastActivity, updatedAt)
                    unread = unread || task.optBoolean("unread", false)
                    threads.add(
                        RoomThread(
                            threadId = threadId,
                            title = task.optString("title").ifBlank { context.getString(R.string.surfaces_inbox_untitled_thread) },
                            unread = task.optBoolean("unread", false),
                            working = task.optBoolean("working", false) ||
                                task.optBoolean("busy", false) ||
                                task.optString("activity") == "working",
                            updatedAt = updatedAt,
                        ),
                    )
                }
            }
            threads.sortByDescending { it.updatedAt }
            out.add(
                Room(
                    id = id,
                    name = group.optString("name").ifBlank { context.getString(R.string.surfaces_rooms_untitled) },
                    threadId = group.optString("threadId"),
                    memberIds = memberIds,
                    memberNames = memberIds.map { names[it] ?: it },
                    unread = unread,
                    working = group.optBoolean("working", false) ||
                        group.optBoolean("busy", false) ||
                        !group.optStringOrNull("busyBotId").isNullOrBlank(),
                    createdAt = group.optLongOr("createdAt"),
                    lastActivity = lastActivity,
                    bulletin = group.optString("bulletin"),
                    description = group.optString("description"),
                    setupCompleted = group.has("setupCompletedAt") && !group.isNull("setupCompletedAt"),
                    threads = threads,
                ),
            )
        }
        return out.sortedByDescending { it.lastActivity }
    }

    /**
     * Creates a room with the same payload the web app's New group chat dialog
     * sends: name, member bot ids and the optional setup bulletin (the room's
     * description). With a description the server also needs a default
     * responder; the first member is the same default the OSS server picks.
     */
    fun createRoom(
        context: Context,
        name: String,
        memberIds: List<String>,
        description: String,
        section: String? = null,
    ): ApiResult {
        val payload = JSONObject().apply {
            put("name", name.trim())
            put("memberIds", JSONArray(memberIds))
            if (!section.isNullOrBlank()) put("section", section.trim())
            if (description.isNotBlank()) {
                put(
                    "setup",
                    JSONObject()
                        .put("bulletin", description.trim())
                        .put(
                            "defaultResponder",
                            JSONObject().put("kind", "member").put("botId", memberIds.first()),
                        ),
                )
            }
        }
        return call(context, "POST", "/api/groups", payload)
    }

    data class RoomGoal(
        val runId: String,
        val threadId: String,
        val goal: String,
        val status: String,
        val coordinatorName: String,
        val turnCount: Int,
        val maxTurns: Int,
        val detail: String,
        val startedAt: Long,
    )

    /**
     * Goal cards are messages, not a second room resource. Read the same thread
     * history as chat and expose only cards that the server actually emitted.
     */
    fun roomGoals(context: Context, room: Room): List<RoomGoal> {
        val out = ArrayList<RoomGoal>()
        val threadIds = buildList {
            add(room.threadId)
            room.threads.forEach { if (!contains(it.threadId)) add(it.threadId) }
        }.filter { it.isNotBlank() }
        threadIds.forEach { threadId ->
            val root = try {
                json(context, "/api/threads/$threadId/messages?limit=200")
            } catch (_: Throwable) {
                return@forEach
            }
            val messages = root.optJSONArray("messages") ?: JSONArray()
            for (index in 0 until messages.length()) {
                val message = messages.optJSONObject(index) ?: continue
                val goal = message.optJSONObject("goalRun") ?: continue
                out.add(
                    RoomGoal(
                        runId = goal.optString("runId"),
                        threadId = threadId,
                        goal = goal.optString("goal").ifBlank { message.optString("text") },
                        status = goal.optString("status", "working"),
                        coordinatorName = goal.optString("coordinatorName"),
                        turnCount = goal.optInt("turnCount", 0),
                        maxTurns = goal.optInt("maxTurns", 0),
                        detail = goal.optString("detail"),
                        startedAt = goal.optLong("startedAt", message.optLong("at", 0L)),
                    ),
                )
            }
        }
        return out.sortedByDescending { it.startedAt }
    }

    fun createRoomThread(context: Context, roomId: String): ApiResult =
        call(context, "POST", "/api/groups/$roomId/tasks", JSONObject())

    fun updateRoom(context: Context, roomId: String, fields: JSONObject): ApiResult =
        call(context, "PATCH", "/api/groups/$roomId", fields)

    fun deleteRoom(context: Context, roomId: String): ApiResult =
        call(context, "DELETE", "/api/groups/$roomId")

    /** Marks a room thread read (`POST /api/groups/{roomId}/read {threadId}`). */
    fun markRoomThreadRead(context: Context, roomId: String, threadId: String?): Boolean {
        if (roomId.isBlank()) return false
        val payload = JSONObject()
        if (!threadId.isNullOrBlank()) payload.put("threadId", threadId)
        return call(context, "POST", "/api/groups/$roomId/read", payload).ok
    }

    // ----------------------------------------------------------------- routines

    /** One recorded run of a routine. */
    data class RoutineRun(
        val id: String,
        val routineId: String,
        val routineName: String,
        val status: String,
        val manual: Boolean,
        val scheduledFor: Long,
        val startedAt: Long,
        val finishedAt: Long,
        val error: String?,
        val attention: String?,
        val seenAt: Long,
        val output: String?,
        val threadId: String?,
        val deferredAt: Long,
        val goalStatus: String?,
    ) {
        val stamp: Long get() = maxOf(scheduledFor, startedAt, finishedAt)
        val needsYou: Boolean get() = status in setOf("failed", "missed", "waiting")
    }

    /** A routine (the web app's Automations): prompt + schedule + target. */
    data class Routine(
        val id: String,
        val name: String,
        val prompt: String,
        val enabled: Boolean,
        val target: String,
        val botId: String?,
        val botName: String?,
        val groupId: String?,
        val runOn: String,
        val durationMinutes: Int,
        val timeoutMinutes: Int?,
        val scheduleType: String,
        val scheduleTime: String?,
        val weekdays: List<Int>,
        val everyMinutes: Int,
        val scheduleAt: Long,
        val cronExpression: String?,
        val limitEngine: String?,
        val limitRepeat: String,
        val cronTimeZone: String,
        val runOnStartup: Boolean,
        val overlap: String,
        val sameConversation: Boolean,
        val continuity: Boolean,
        val attachments: JSONArray,
        val resultsThreadId: String?,
        val nextAt: Long,
        val lastStatus: String?,
        val lastAt: Long,
        val lastError: String?,
        val needsYou: Boolean,
    )

    data class RoutinesData(val routines: List<Routine>, val runs: List<RoutineRun>) {
        fun routine(id: String): Routine? = routines.firstOrNull { it.id == id }
        fun runsFor(routineId: String): List<RoutineRun> =
            runs.filter { it.routineId == routineId }.sortedByDescending { it.stamp }
        fun latestRun(routineId: String): RoutineRun? = runsFor(routineId).firstOrNull()
    }

    fun routines(context: Context): RoutinesData {
        val root = json(context, "/api/routines")
        val botNames = HashMap<String, String>()
        try {
            val bots = json(context, "/api/bots").optJSONArray("bots") ?: JSONArray()
            for (index in 0 until bots.length()) {
                val bot = bots.optJSONObject(index) ?: continue
                botNames[bot.optString("id")] = bot.optString("name")
            }
        } catch (_: SurfacesError) {
            // Names are cosmetic: a routine still lists when the bot list fails.
        }
        val runs = ArrayList<RoutineRun>()
        root.optJSONArray("runs")?.let { array ->
            for (index in 0 until array.length()) {
                val run = array.optJSONObject(index) ?: continue
                runs.add(
                    RoutineRun(
                        id = run.optString("id"),
                        routineId = run.optString("routineId"),
                        routineName = run.optString("routineName"),
                        status = run.optString("status", "unknown"),
                        manual = run.optBoolean("manual", false),
                        scheduledFor = run.optLongOr("scheduledFor"),
                        startedAt = run.optLongOr("startedAt"),
                        finishedAt = run.optLongOr("finishedAt"),
                        error = run.optStringOrNull("error"),
                        attention = run.optStringOrNull("attention"),
                        seenAt = run.optLongOr("seenAt"),
                        output = run.optStringOrNull("output"),
                        threadId = run.optStringOrNull("threadId"),
                        deferredAt = run.optLongOr("deferredAt"),
                        goalStatus = run.optStringOrNull("goalStatus"),
                    ),
                )
            }
        }
        val latest = HashMap<String, RoutineRun>()
        for (run in runs) {
            val known = latest[run.routineId]
            if (known == null || run.stamp >= known.stamp) latest[run.routineId] = run
        }
        val out = ArrayList<Routine>()
        root.optJSONArray("routines")?.let { array ->
            for (index in 0 until array.length()) {
                val routine = array.optJSONObject(index) ?: continue
                val id = routine.optString("id").ifBlank { continue }
                val schedule = routine.optJSONObject("schedule") ?: JSONObject()
                val run = latest[id]
                val botId = routine.optStringOrNull("botId")
                out.add(
                    Routine(
                        id = id,
                        name = routine.optString("name").ifBlank { context.getString(R.string.surfaces_routines_untitled) },
                        prompt = routine.optString("prompt"),
                        enabled = routine.optBoolean("enabled", true),
                        target = routine.optString("target", "bot"),
                        botId = botId,
                        botName = botId?.let { botNames[it] },
                        groupId = routine.optStringOrNull("groupId"),
                        runOn = routine.optString("runOn", "maus"),
                        durationMinutes = routine.optInt("durationMinutes", 30),
                        timeoutMinutes = if (routine.has("timeoutMinutes") && !routine.isNull("timeoutMinutes")) {
                            routine.optInt("timeoutMinutes")
                        } else {
                            null
                        },
                        scheduleType = schedule.optString("type", "once"),
                        scheduleTime = schedule.optStringOrNull("time"),
                        weekdays = schedule.intList("weekdays"),
                        everyMinutes = schedule.optInt("everyMinutes", 0),
                        scheduleAt = schedule.optLongOr("at"),
                        cronExpression = schedule.optStringOrNull("expression"),
                        limitEngine = schedule.optStringOrNull("engine"),
                        limitRepeat = schedule.optString("repeat", "once"),
                        cronTimeZone = schedule.optString("timeZone", java.util.TimeZone.getDefault().id),
                        runOnStartup = routine.optBoolean("runOnStartup", false),
                        overlap = routine.optString("overlap", "skip"),
                        sameConversation = routine.optBoolean("sameConversation", false),
                        continuity = routine.optBoolean("continuity", false),
                        attachments = routine.optJSONArray("attachments") ?: JSONArray(),
                        resultsThreadId = routine.optStringOrNull("resultsThreadId"),
                        nextAt = routine.optLongOr("nextRunAt"),
                        lastStatus = run?.status,
                        lastAt = run?.stamp ?: 0L,
                        lastError = run?.error ?: run?.attention,
                        needsYou = run?.needsYou == true,
                    ),
                )
            }
        }
        return RoutinesData(out.sortedBy { it.name.lowercase(Locale.ROOT) }, runs)
    }

    fun setRoutineEnabled(context: Context, id: String, enabled: Boolean): ApiResult =
        call(context, "PATCH", "/api/routines/$id", JSONObject().put("enabled", enabled))

    fun runRoutine(context: Context, id: String): ApiResult =
        call(context, "POST", "/api/routines/$id/run", JSONObject())

    fun cancelRoutineRun(context: Context, id: String): ApiResult =
        call(context, "POST", "/api/routine-runs/$id/cancel", JSONObject())

    fun webhooks(context: Context): JSONObject = json(context, "/api/webhooks")

    fun createWebhook(context: Context, payload: JSONObject): ApiResult =
        call(context, "POST", "/api/webhooks", payload)

    fun updateWebhook(context: Context, id: String, payload: JSONObject): ApiResult =
        call(context, "PATCH", "/api/webhooks/$id", payload)

    fun deleteWebhook(context: Context, id: String): ApiResult =
        call(context, "DELETE", "/api/webhooks/$id")

    fun webhookAddress(context: Context, id: String): ApiResult =
        call(context, "GET", "/api/webhooks/$id/address")

    fun testWebhook(context: Context, id: String, payload: JSONObject): ApiResult =
        call(context, "POST", "/api/webhooks/$id/test", payload)

    /** Creates a routine with the same body the web editor sends. */
    fun createRoutine(context: Context, payload: JSONObject): ApiResult =
        call(context, "POST", "/api/routines", payload)

    fun updateRoutine(context: Context, id: String, payload: JSONObject): ApiResult =
        call(context, "PATCH", "/api/routines/$id", payload)

    fun deleteRoutine(context: Context, id: String): ApiResult =
        call(context, "DELETE", "/api/routines/$id")

    // -------------------------------------------------------------------- files

    /**
     * One file the person can see on the phone: a file in one of their
     * workspaces, in a bot's own workspace, or an artifact a chat thread left in
     * its task workspace.
     */
    data class FileEntry(
        val name: String,
        val path: String,
        /** Display origin: workspace name, bot name or "bot · thread title". */
        val origin: String,
        /** `workspace`, `bot` or `thread` — the section a list groups it under. */
        val originKind: String,
        val botId: String?,
        val threadId: String?,
        val size: Long,
        val modified: Long,
        val mime: String,
    ) {
        val extension: String get() = name.substringAfterLast('.', "").lowercase(Locale.ROOT)

        val isImage: Boolean get() = mime.startsWith("image/")

        val isText: Boolean
            get() = mime.startsWith("text/") ||
                extension in setOf("md", "json", "csv", "log", "yml", "yaml", "xml", "html", "txt", "js", "ts", "kt", "py", "sh")

        /** A preview this screen can render itself (image or plain text). */
        val hasInlinePreview: Boolean get() = isImage || isText
    }

    private const val FILE_LIMIT = 300
    private const val SCAN_LIMIT = 6000

    /**
     * The files on this phone for the Files screen.
     *
     * [botNames] and [threadTitles] come from the shared bot snapshot
     * ([com.openmausbot.android.core.state.AppState.botsFlow]) so the origin
     * column reads like the bot's name and thread title the person knows, and
     * the state layer stays the single owner of that data.
     */
    fun files(
        context: Context,
        botNames: Map<String, String> = emptyMap(),
        threadTitles: Map<String, String> = emptyMap(),
    ): List<FileEntry> {
        val out = ArrayList<FileEntry>()
        var visited = 0
        fun tooMany(): Boolean = out.size >= FILE_LIMIT || visited > SCAN_LIMIT

        // 1. The person's own workspaces (WorkspaceStore) — imports, captures.
        val workspaces = try {
            WorkspaceStore(context).list()
        } catch (_: Throwable) {
            emptyList()
        }
        for (workspace in workspaces) {
            if (tooMany()) break
            if (!workspace.dir.isDirectory) continue
            scan(workspace.dir, workspace.name, "workspace", null, null, 2, botNames, threadTitles, out) { visited++ }
        }

        // 2/3. The bots' own workspaces and each task's workspace, directly under
        // the data dir the server reads (`omb-data/workspaces/<bot>`,
        // `omb-data/task-workspaces/<bot>/<thread>`).
        val dataDir = try {
            AppEnv(context).dataDir
        } catch (_: Throwable) {
            null
        }
        if (dataDir != null && !tooMany()) {
            val botsRoot = File(dataDir, "workspaces")
            val botDirs = try {
                botsRoot.listFiles()?.filter { it.isDirectory && !it.name.startsWith(".") }.orEmpty()
            } catch (_: Throwable) {
                emptyList()
            }
            for (dir in botDirs) {
                if (tooMany()) break
                val botName = botNames[dir.name] ?: dir.name
                scan(dir, "$botName workspace", "bot", dir.name, null, 2, botNames, threadTitles, out) { visited++ }
            }
            val tasksRoot = File(dataDir, "task-workspaces")
            val taskBotDirs = try {
                tasksRoot.listFiles()?.filter { it.isDirectory && !it.name.startsWith(".") }.orEmpty()
            } catch (_: Throwable) {
                emptyList()
            }
            for (botDir in taskBotDirs) {
                if (tooMany()) break
                val botName = botNames[botDir.name] ?: botDir.name
                val threadDirs = try {
                    botDir.listFiles()?.filter { it.isDirectory && !it.name.startsWith(".") }.orEmpty()
                } catch (_: Throwable) {
                    emptyList()
                }
                for (threadDir in threadDirs) {
                    if (tooMany()) break
                    val title = threadTitles[threadDir.name]
                    val origin = if (title.isNullOrBlank()) "$botName · ${context.getString(R.string.surfaces_files_thread)}" else "$botName · $title"
                    scan(threadDir, origin, "thread", botDir.name, threadDir.name, 2, botNames, threadTitles, out) { visited++ }
                }
            }
        }
        return out.sortedByDescending { it.modified }.take(FILE_LIMIT)
    }

    private fun scan(
        dir: File,
        origin: String,
        originKind: String,
        botId: String?,
        threadId: String?,
        depth: Int,
        botNames: Map<String, String>,
        threadTitles: Map<String, String>,
        out: MutableList<FileEntry>,
        visit: () -> Unit,
    ) {
        if (depth < 0 || out.size >= FILE_LIMIT) return
        val children = try {
            dir.listFiles()
        } catch (_: Throwable) {
            null
        } ?: return
        for (child in children) {
            if (out.size >= FILE_LIMIT) return
            visit()
            if (child.name.startsWith(".")) continue
            if (child.isDirectory) {
                if (depth > 0) {
                    // A task workspace one level down keeps its own thread name.
                    scan(child, origin, originKind, botId, threadId, depth - 1, botNames, threadTitles, out, visit)
                }
                continue
            }
            if (!child.isFile || child.length() == 0L) continue
            val extension = child.name.substringAfterLast('.', "").lowercase(Locale.ROOT)
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream"
            out.add(
                FileEntry(
                    name = child.name,
                    path = child.absolutePath,
                    origin = origin,
                    originKind = originKind,
                    botId = botId,
                    threadId = threadId,
                    size = child.length(),
                    modified = child.lastModified(),
                    mime = mime,
                ),
            )
            if (out.size >= FILE_LIMIT) return
        }
    }

    /** Reads the first [maxChars] of a text file for the in-app preview. */
    fun readPreviewText(entry: FileEntry, maxChars: Int = 20_000): String? = try {
        val file = File(entry.path)
        if (!file.isFile) {
            null
        } else {
            file.inputStream().bufferedReader().use { reader ->
                val buffer = CharArray(maxChars)
                var total = 0
                while (total < maxChars) {
                    val read = reader.read(buffer, total, maxChars - total)
                    if (read <= 0) break
                    total += read
                }
                String(buffer, 0, total)
            }
        }
    } catch (_: Throwable) {
        null
    }

    /** Opens with the system viewer; falls back to the share sheet. */
    fun openFile(context: Context, entry: FileEntry): Boolean =
        launchFile(context, entry, shareOnly = false)

    fun shareFile(context: Context, entry: FileEntry): Boolean =
        launchFile(context, entry, shareOnly = true)

    private fun launchFile(context: Context, entry: FileEntry, shareOnly: Boolean): Boolean {
        val source = File(entry.path)
        if (!source.isFile) return false
        val shareable = prepareShareable(context, source) ?: return false
        val uri = try {
            FileProvider.getUriForFile(context, DiagnosticsExporter.AUTHORITY, shareable)
        } catch (_: Throwable) {
            return false
        }
        val intent = if (shareOnly) {
            Intent(Intent.ACTION_SEND).apply {
                type = entry.mime
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, entry.name)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } else {
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, entry.mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        return try {
            context.startActivity(if (context is android.app.Activity) intent else intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: ActivityNotFoundException) {
            if (shareOnly) return false
            shareFile(context, entry)
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * FileProvider only maps `workspaces/` and `cache/`. A task workspace lives
     * under `omb-data/`, so copy the artifact into the cache first; that keeps
     * the provider whitelist untouched.
     */
    private fun prepareShareable(context: Context, source: File): File? = try {
        val filesDir = context.filesDir
        if (source.absolutePath.startsWith(filesDir.absolutePath + File.separator)) {
            val relative = source.absolutePath.removePrefix(filesDir.absolutePath + File.separator)
            if (relative.startsWith("workspaces" + File.separator) || relative.startsWith("logs" + File.separator)) {
                source
            } else {
                copyToCache(context, source)
            }
        } else {
            copyToCache(context, source)
        }
    } catch (_: Throwable) {
        null
    }

    private fun copyToCache(context: Context, source: File): File? = try {
        val dir = File(context.cacheDir, "captures/artifacts").apply { mkdirs() }
        source.inputStream().use { stream ->
            WorkspacePublication.save(dir, WorkspacePublication.leaf(source.name), stream, source.length())
        }
    } catch (_: Throwable) {
        null
    }

    // -------------------------------------------------------------------- usage

    data class UsageGroup(
        val key: String,
        val label: String,
        val turns: Int,
        val input: Long,
        val output: Long,
        val cachedInput: Long,
        val costUsd: Double?,
        val estimatedUsd: Double?,
        val unpriced: Int,
        val barTokens: Long,
        val ledgerFields: Map<String, Any?> = emptyMap(),
    ) {
        val totalTokens: Long get() = input + output
    }

    /** The server's monthly spending budget state (`budget` in `/api/usage`). */
    data class Budget(
        val month: String,
        val monthlyUsd: Double,
        val spentUsd: Double,
        val percent: Int,
        val warnAtPercent: Int,
        val warn: Boolean,
        val exceeded: Boolean,
        val ledgerFields: Map<String, Any?> = emptyMap(),
    )

    data class UsageData(
        val groups: List<UsageGroup>,
        val turns: Int,
        val input: Long,
        val output: Long,
        val cachedInput: Long,
        val costUsd: Double?,
        val estimatedUsd: Double?,
        val unpriced: Int,
        val budget: Budget?,
        val currency: String,
        val ledgerFields: Map<String, Any?> = emptyMap(),
    ) {
        val totalTokens: Long get() = input + output
        val hasActivity: Boolean get() = turns > 0
    }

    /** The stored budget the person can edit (Settings -> Spending). */
    data class BudgetConfig(val monthlyUsd: Double?, val warnAtPercent: Int?) {
        val configured: Boolean get() = monthlyUsd != null && monthlyUsd > 0
    }

    fun usage(context: Context, days: Int): UsageData {
        val to = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        val fromDate = Date(System.currentTimeMillis() - (days - 1).coerceAtLeast(0) * 86_400_000L)
        val from = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(fromDate)
        val root = json(context, "/api/usage?from=$from&to=$to&groupBy=bot")
        val groups = ArrayList<UsageGroup>()
        root.optJSONArray("groups")?.let { array ->
            for (index in 0 until array.length()) {
                val group = array.optJSONObject(index) ?: continue
                groups.add(
                    UsageGroup(
                        key = group.optString("key"),
                        label = group.optString("label").ifBlank { context.getString(R.string.surfaces_unknown_bot) },
                        turns = group.optInt("turns", 0),
                        input = group.optLongOr("input"),
                        output = group.optLongOr("output"),
                        cachedInput = group.optLongOr("cachedInput"),
                        costUsd = group.doubleOrNull("costUsd"),
                        estimatedUsd = group.doubleOrNull("estimatedUsd"),
                        unpriced = group.optInt("unpriced", 0),
                        barTokens = group.optLongOr("barTokens"),
                        ledgerFields = SettingsUsageProjection.surface(group::opt),
                    ),
                )
            }
        }
        val total = root.optJSONObject("total") ?: JSONObject()
        val budgetJson = root.optJSONObject("budget")
        val budget = if (budgetJson == null) {
            null
        } else {
            Budget(
                month = budgetJson.optString("month"),
                monthlyUsd = budgetJson.optDouble("monthlyUsd", 0.0),
                spentUsd = budgetJson.optDouble("spentUsd", 0.0),
                percent = budgetJson.optInt("percent", 0),
                warnAtPercent = budgetJson.optInt("warnAtPercent", 80),
                warn = budgetJson.optBoolean("warn", false),
                exceeded = budgetJson.optBoolean("exceeded", false),
                ledgerFields = SettingsUsageProjection.budget(budgetJson::opt),
            )
        }
        return UsageData(
            groups = groups.sortedByDescending { it.barTokens },
            turns = total.optInt("turns", 0),
            input = total.optLongOr("input"),
            output = total.optLongOr("output"),
            cachedInput = total.optLongOr("cachedInput"),
            costUsd = total.doubleOrNull("costUsd"),
            estimatedUsd = total.doubleOrNull("estimatedUsd"),
            unpriced = total.optInt("unpriced", 0),
            budget = budget,
            ledgerFields = SettingsUsageProjection.surface(total::opt),
            currency = root.optJSONObject("billing")?.optString("currency").orEmpty().ifBlank { "USD" },
        )
    }

    /** `budgets` from `GET /api/config` (the Settings -> Spending budget). */
    fun budgetConfig(context: Context): BudgetConfig {
        val config = json(context, "/api/config")
        val budgets = config.optJSONObject("budgets") ?: JSONObject()
        return BudgetConfig(
            monthlyUsd = budgets.doubleOrNull("monthlyUsd")?.takeIf { it > 0 },
            warnAtPercent = if (budgets.has("warnAtPercent") && !budgets.isNull("warnAtPercent")) {
                budgets.optInt("warnAtPercent")
            } else {
                null
            },
        )
    }

    /**
     * Writes the monthly budget the same way the web settings page does
     * (`PUT /api/config {budgets:{monthlyUsd,warnAtPercent}}`). A budget of 0
     * clears it, matching the server's own "no budget when not positive" rule.
     */
    fun saveBudgetConfig(context: Context, monthlyUsd: Double, warnAtPercent: Int?): ApiResult {
        val budgets = JSONObject().put("monthlyUsd", monthlyUsd.coerceIn(0.0, 1_000_000.0))
        if (warnAtPercent != null) budgets.put("warnAtPercent", warnAtPercent.coerceIn(1, 100))
        return call(context, "PUT", "/api/config", JSONObject().put("budgets", budgets))
    }

    // ---------------------------------------------------------------- formatting

    fun relativeTime(context: Context, at: Long): String {
        if (at <= 0L) return ""
        val delta = System.currentTimeMillis() - at
        if (delta < 60_000L) return context.getString(R.string.surfaces_time_now)
        if (delta < 3_600_000L) return context.getString(R.string.surfaces_time_minutes, delta / 60_000L)
        if (delta < 86_400_000L) return context.getString(R.string.surfaces_time_hours, delta / 3_600_000L)
        if (delta < 7 * 86_400_000L) return context.getString(R.string.surfaces_time_days, delta / 86_400_000L)
        return SimpleDateFormat("d MMM", Locale.getDefault()).format(Date(at))
    }

    fun fileSize(bytes: Long): String {
        if (bytes < 1024) return "$bytes B"
        val kb = bytes / 1024.0
        if (kb < 1024) return String.format(Locale.US, "%.0f KB", kb)
        val mb = kb / 1024.0
        if (mb < 1024) return String.format(Locale.US, "%.1f MB", mb)
        return String.format(Locale.US, "%.1f GB", mb / 1024.0)
    }

    fun tokenCount(tokens: Long): String = when {
        tokens < 1_000L -> tokens.toString()
        tokens < 1_000_000L -> String.format(Locale.US, "%.1fk", tokens / 1_000.0)
        else -> String.format(Locale.US, "%.1fM", tokens / 1_000_000.0)
    }

    fun money(usd: Double?, currency: String = "USD"): String =
        if (usd == null) {
            ""
        } else if (currency.equals("USD", ignoreCase = true)) {
            String.format(Locale.US, "$%.2f", usd)
        } else {
            String.format(Locale.US, "%.2f %s", usd, currency)
        }
}
