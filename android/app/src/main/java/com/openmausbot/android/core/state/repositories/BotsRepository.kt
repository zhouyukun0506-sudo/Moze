package com.openmausbot.android.core.state.repositories

import android.content.Context
import com.openmausbot.android.R
import com.openmausbot.android.core.state.models.BotSummary
import com.openmausbot.android.core.state.models.BotsSnapshot
import com.openmausbot.android.core.state.models.ThreadSummary
import org.json.JSONArray
import org.json.JSONObject

/**
 * `GET /api/bots` — the same snapshot the web sidebar renders.
 *
 * One request per refresh feeds the bot list, every thread row and the
 * unread/working counters; nothing else in the shell fetches this data, so the
 * Home page and any future page read the same objects from [AppState].
 */
object BotsRepository {

    /** The page size the web sidebar asks for; we only need the latest message. */
    private const val MESSAGES = "1"

    fun load(context: Context): BotsSnapshot {
        val root = Loopback.get(context, "/api/bots?messages=$MESSAGES")
        val queued = parseQueued(root.opt("botQueuedMessages"))
        val array = root.optJSONArray("bots") ?: JSONArray()
        val bots = ArrayList<BotSummary>(array.length())
        for (index in 0 until array.length()) {
            val bot = array.optJSONObject(index) ?: continue
            if (bot.optBoolean("hidden", false) || bot.optBoolean("sidebarHidden", false)) continue
            parseBot(context, bot)?.let(bots::add)
        }
        return BotsSnapshot(bots = bots, queuedThreadIds = queued)
    }

    /** One bot object; also used by the chat placeholder when a single bot is read. */
    fun parseBot(context: Context, bot: JSONObject): BotSummary? {
        val id = bot.optString("id")
        if (id.isBlank()) return null
        val name = bot.optString("name").ifBlank { context.getString(R.string.shell_unknown_bot) }
        val botModel = modelLabel(bot.optJSONObject("modelSelection"))
        val tasks = bot.optJSONArray("tasks") ?: JSONArray()
        val threads = ArrayList<ThreadSummary>(tasks.length())
        var lastActivity = 0L
        var anyUnread = bot.optBoolean("unread", false)
        var anyBusy = bot.optBoolean("busy", false) || bot.optString("activity") == "working"
        for (taskIndex in 0 until tasks.length()) {
            val task = tasks.optJSONObject(taskIndex) ?: continue
            val threadId = task.optString("threadId")
            if (threadId.isBlank()) continue
            val updatedAt = maxOf(task.optLong("lastThreadOrderAt", 0L), task.optLong("updatedAt", 0L))
            val unread = task.optBoolean("unread", false)
            val busy = task.optBoolean("busy", false) || task.optString("activity") == "working"
            anyUnread = anyUnread || unread
            anyBusy = anyBusy || busy
            if (updatedAt > lastActivity) lastActivity = updatedAt
            val origin = task.optJSONObject("origin")
            val incObj = task.optJSONObject("incognito")
            val incognitoMap = incObj?.let { inc ->
                buildMap<String, Any?> {
                    if (inc.has("startedAt")) put("startedAt", inc.optLong("startedAt"))
                    if (inc.has("ttlMs")) put("ttlMs", inc.optLong("ttlMs"))
                    if (inc.has("expiresAt")) put("expiresAt", inc.optLong("expiresAt"))
                    if (inc.has("localOnly")) put("localOnly", inc.optBoolean("localOnly"))
                }
            }
            threads.add(
                ThreadSummary(
                    threadId = threadId,
                    botId = id,
                    botName = name,
                    title = task.optString("title").ifBlank {
                        context.getString(R.string.shell_thread_untitled)
                    },
                    unread = unread,
                    busy = busy,
                    updatedAt = updatedAt,
                    routineRunId = task.optString("routineRunId").takeIf { it.isNotBlank() },
                    heldUnread = !task.isNull("heldUnread"),
                    originThreadId = origin?.optString("threadId")?.takeIf { it.isNotBlank() },
                    originMessageId = origin?.optString("messageId")?.takeIf { it.isNotBlank() },
                    incognito = incognitoMap,
                ),
            )
        }
        threads.sortByDescending { it.updatedAt }
        val mainThreadId = bot.optString("mainThreadId").ifBlank {
            bot.optString("threadId").ifBlank { null }
        }
        return BotSummary(
            id = id,
            name = name,
            colorName = bot.optString("color").ifBlank { null },
            avatarUrl = bot.optString("avatarUrl").ifBlank { null },
            mascotBody = bot.optString("mascotBody").ifBlank { null },
            mascotExpression = bot.optString("mascotExpression").ifBlank { null },
            mascotFaceColor = bot.optString("mascotFaceColor").ifBlank { null },
            mascotBodyColor = bot.optString("mascotBodyColor").ifBlank { null },
            mascotMaterial = bot.optString("mascotMaterial").ifBlank { null },
            avatarCrop = bot.optString("avatarCrop").ifBlank { null },
            avatarZoom = bot.takeIf { it.has("avatarZoom") }?.optDouble("avatarZoom"),
            avatarFocusX = bot.takeIf { it.has("avatarFocusX") }?.optDouble("avatarFocusX"),
            avatarFocusY = bot.takeIf { it.has("avatarFocusY") }?.optDouble("avatarFocusY"),
            title = bot.optString("title"),
            description = bot.optString("description"),
            soul = bot.optString("soul"),
            defaultBot = defaultBot(bot),
            sidebarHidden = bot.optBoolean("sidebarHidden", false),
            activity = bot.optString("activity", "idle"),
            busy = anyBusy,
            unread = anyUnread,
            threadId = bot.optString("threadId").ifBlank { null },
            mainThreadId = mainThreadId,
            modelLabel = botModel,
            taskCount = threads.size,
            lastActivityAt = lastActivity,
            threads = threads,
        )
    }

    /** `defaultBot` is a mark object (`{}` or `{person}`); older builds may send a boolean. */
    private fun defaultBot(bot: JSONObject): Boolean = when (val mark = bot.opt("defaultBot")) {
        null, JSONObject.NULL -> false
        is Boolean -> mark
        is JSONObject -> true
        else -> false
    }

    /** `{instanceId, model}` -> `instanceId/model`, or null when the bot has no model. */
    fun modelLabel(selection: JSONObject?): String? {
        if (selection == null) return null
        val model = selection.optString("model").ifBlank { return null }
        val instance = selection.optString("instanceId")
        return if (instance.isBlank()) model else "$instance/$model"
    }

    /**
     * `botQueuedMessages` is a map of threadId to queued messages on `/api/bots`
     * and an array of `{threadId}` rows on `/api/inbox`; accept both shapes.
     */
    private fun parseQueued(raw: Any?): Set<String> {
        val out = HashSet<String>()
        when (raw) {
            is JSONObject -> {
                val keys = raw.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    if (key.isNotBlank()) out.add(key)
                }
            }
            is JSONArray -> {
                for (index in 0 until raw.length()) {
                    val entry = raw.opt(index)
                    when (entry) {
                        is JSONObject -> entry.optString("threadId").takeIf { it.isNotBlank() }?.let(out::add)
                        is String -> entry.takeIf { it.isNotBlank() }?.let(out::add)
                    }
                }
            }
        }
        return out
    }
}
