package com.openmausbot.android.core.state.models

/**
 * The immutable read models the native shell renders.
 *
 * These are deliberately thin views over the JSON the bundled server already
 * returns (`/api/bots`, `/api/config`, `/api/usage`, `/api/cloud/account/state`),
 * not a second database: every field is copied straight from a server response
 * so a native page can never disagree with the web page about the same bot.
 * Parsing lives in `core/state/repositories`, one file per endpoint family.
 */

/** One bot as the home list shows it: identity, presence and its latest thread. */
data class BotSummary(
    val id: String,
    val name: String,
    /** Server colour id (`green`, `blue`, …); drives the identity tile. */
    val colorName: String?,
    val avatarUrl: String?,
    val mascotBody: String?,
    val mascotExpression: String?,
    val mascotFaceColor: String?,
    val mascotBodyColor: String?,
    val mascotMaterial: String?,
    val avatarCrop: String?,
    val avatarZoom: Double?,
    val avatarFocusX: Double?,
    val avatarFocusY: Double?,
    /** One-line role below the name in the web sidebar. */
    val title: String,
    val description: String,
    /** Standing instructions; the bot editor edits this same field. */
    val soul: String,
    /** MausBot, which cannot be deleted or archived but can be hidden. */
    val defaultBot: Boolean,
    /** Settings -> General "Show MausBot in the sidebar" is off. */
    val sidebarHidden: Boolean,
    /** Server activity word (`idle`, `working`, …). */
    val activity: String,
    val busy: Boolean,
    val unread: Boolean,
    val threadId: String?,
    val mainThreadId: String?,
    /** `instanceId/model` for the bot's current model, or null when unset. */
    val modelLabel: String?,
    val taskCount: Int,
    val lastActivityAt: Long,
    val threads: List<ThreadSummary>,
) {
    /** One or two letters for the avatar, derived from the name. */
    val initials: String
        get() {
            val words = name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
            if (words.isEmpty()) return "?"
            if (words.size == 1) return words[0].take(1).uppercase()
            return (words[0].take(1) + words[1].take(1)).uppercase()
        }

    val working: Boolean get() = busy || activity == "working"

    /** The bot's newest thread, which a row tap opens. */
    val latestThread: ThreadSummary?
        get() = threads.maxByOrNull { it.updatedAt }

    /** Newest thread the person started or replied in, ignoring routine runs. */
    val latestConversation: ThreadSummary?
        get() = threads.filter { it.routineRunId == null }.maxByOrNull { it.updatedAt }
}

/** One conversation under a bot (a bot's "task" in the server's vocabulary). */
data class ThreadSummary(
    val threadId: String,
    val botId: String,
    val botName: String,
    val title: String,
    val unread: Boolean,
    val busy: Boolean,
    val updatedAt: Long,
    /** Set when the server created this thread for a routine run, not by the person. */
    val routineRunId: String? = null,
    /** Explicit manual unread always takes precedence over device read receipts. */
    val heldUnread: Boolean = false,
    val originThreadId: String? = null,
    val originMessageId: String? = null,
    val incognito: Map<String, Any?>? = null,
) {
    val exists: Boolean get() = threadId.isNotBlank()
}

/** The home list: every visible bot in server order. */
data class BotsSnapshot(
    val bots: List<BotSummary>,
    /** Thread ids that have a queued message ("needs you"). */
    val queuedThreadIds: Set<String>,
    val loadedAt: Long = System.currentTimeMillis(),
) {
    val unreadCount: Int
        get() = bots.sumOf { bot -> bot.threads.count { it.unread || it.threadId in queuedThreadIds } }

    fun bot(id: String): BotSummary? = bots.firstOrNull { it.id == id }

    companion object {
        val EMPTY = BotsSnapshot(emptyList(), emptySet())
    }
}

/** Every conversation of every bot, flattened for `AppState.threadsFlow`. */
data class ThreadsSnapshot(
    val threads: List<ThreadSummary>,
    val unreadCount: Int,
    val workingCount: Int,
) {
    companion object {
        val EMPTY = ThreadsSnapshot(emptyList(), 0, 0)
    }
}

/** Server + account state for the Home status hero. */
data class AppConfigSummary(
    val version: String = "",
    /** Engine servers the harness reports (0 until the server is up). */
    val engines: Int = 0,
    val edition: String = "",
    val language: String = "",
    val pausedBots: Int = 0,
    /** `signed-in` / `signed-out` / `unavailable` as the server words it. */
    val cloudStatus: String = "unavailable",
    val cloudEmail: String? = null,
    /** The model new bots inherit (`instanceId/model`). */
    val defaultModel: String? = null,
    /** Number of providers currently configured. */
    val configuredProviders: Int = 0,
) {
    /**
     * The bundled server's cloud client reports a live account as `connected`
     * (the desktop's own word); older/other builds may say `signed-in`. Accept
     * both so the hero never calls a connected account unknown.
     */
    val cloudSignedIn: Boolean
        get() = cloudStatus == "connected" ||
            cloudStatus == "signed-in" ||
            cloudStatus == "signed_in"

    /** The server needs the person to finish/redo sign-in. */
    val cloudNeedsAttention: Boolean
        get() = cloudStatus == "reauth-required" || cloudStatus == "reauth_required"
}

/** Token/cost totals for the Home usage line (last seven days). */
data class UsageSummary(
    val fromDay: String = "",
    val toDay: String = "",
    val turns: Int = 0,
    val inputTokens: Long = 0L,
    val outputTokens: Long = 0L,
    val costUsd: Double? = null,
    val unpricedTurns: Int = 0,
    val botCount: Int = 0,
) {
    val totalTokens: Long get() = inputTokens + outputTokens
    val hasActivity: Boolean get() = turns > 0
}

/** The phone's virtual browser: whether a window is open and what it shows. */
data class BrowserSummary(
    val open: Boolean = false,
    val url: String? = null,
    val title: String? = null,
    val tabCount: Int = 0,
    val isolated: Boolean = true,
) {
    fun hostOf(): String? = try {
        url?.let { java.net.URI(it).host }?.removePrefix("www.")
    } catch (_: Throwable) {
        null
    }
}
