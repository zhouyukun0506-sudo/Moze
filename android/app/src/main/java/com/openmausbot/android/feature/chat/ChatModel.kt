package com.openmausbot.android.feature.chat

import org.json.JSONArray
import org.json.JSONObject

/**
 * The wire shapes the native chat reads.
 *
 * They mirror the server's `packages/phone-protocol/src/wire.ts` (`WireBot`,
 * `WireTask`, `WireMessage`, `WireTool`, `WireCard`, `WireWidget` and the
 * compaction record). Unknown fields are deliberately ignored: the server adds
 * fields without bumping a version, and a chat screen must not fail on a card
 * or widget kind it does not know yet — it falls back to readable text.
 */

internal data class ChatAttachment(
    val kind: String,
    val name: String,
    val mime: String,
    val path: String,
    val size: Long,
) {
    /** Images are inlined as thumbnails; everything else is a chip. */
    val isImage: Boolean
        get() = kind == "image" || mime.startsWith("image/")

    /** The served file name (`<uuid>.<ext>`) used by `/api/attachments/<file>`. */
    val servedName: String
        get() = path.substringAfterLast('/').ifBlank { name }
}

internal data class ChatSuperBrainTerminal(
    val id: String,
    val role: String,
    val modelLabel: String,
    val ok: Boolean,
    val output: String,
    val elapsedMs: Long,
) {
    companion object {
        fun from(json: JSONObject): ChatSuperBrainTerminal = ChatSuperBrainTerminal(
            id = json.optString("id"),
            role = json.optString("role"),
            modelLabel = json.optString("modelLabel").ifBlank { json.optString("model") },
            ok = json.optBoolean("ok", false),
            output = json.optString("output"),
            elapsedMs = json.optLong("elapsedMs", 0L),
        )
    }
}

/** The full `tool.superBrain` payload, kept intact for the Flutter chat renderer. */
internal data class ChatSuperBrain(
    val phase: String,
    val triggeredBy: String,
    val mode: String,
    val roundsUsed: Int,
    val elapsedMs: Long,
    val terminals: List<ChatSuperBrainTerminal>,
    val decision: String,
    val fastPass: Boolean?,
    val antiPatternNote: String?,
    val startedAt: Long?,
    val checkpoint: String? = null,
    val delivery: String? = null,
) {
    val isRunning: Boolean get() = phase == "running"

    companion object {
        fun from(json: JSONObject): ChatSuperBrain {
            val terminals = mutableListOf<ChatSuperBrainTerminal>()
            json.optJSONArray("terminals")?.let { array ->
                for (index in 0 until array.length()) {
                    array.optJSONObject(index)?.let { terminals.add(ChatSuperBrainTerminal.from(it)) }
                }
            }
            return ChatSuperBrain(
                phase = json.optString("phase").ifBlank { "done" },
                checkpoint = json.optString("checkpoint").takeIf { it.isNotBlank() },
                delivery = json.optString("delivery").takeIf { it.isNotBlank() },
                triggeredBy = json.optString("triggeredBy").ifBlank { "on_demand" },
                mode = json.optString("mode").ifBlank { "multi_terminal" },
                roundsUsed = json.optInt("roundsUsed", 0),
                elapsedMs = json.optLong("elapsedMs", 0L),
                terminals = terminals,
                decision = json.optString("decision"),
                fastPass = if (json.has("fastPass")) json.optBoolean("fastPass") else null,
                antiPatternNote = json.optString("antiPatternNote").takeIf { it.isNotBlank() },
                startedAt = if (json.has("startedAt")) json.optLong("startedAt") else null,
            )
        }
    }
}

internal data class ChatTool(
    val name: String,
    val label: String?,
    val summary: String?,
    val input: String?,
    val output: String?,
    val stepTitle: String?,
    val ok: Boolean?,
    val partial: Boolean?,
    val clipped: Boolean?,
    val terminal: Boolean?,
    val superBrain: ChatSuperBrain?,
) {
    /** Error rows carry the reason in `name` ("error: ..."), `ok == false`, or JSON `{"error":true}` output. */
    val isError: Boolean
        get() = ok == false || name.startsWith("error") || outputIndicatesError(output)

    private fun outputIndicatesError(raw: String?): Boolean {
        val text = raw?.trim() ?: return false
        if (!text.startsWith("{")) return false
        return runCatching {
            val json = JSONObject(text)
            json.optBoolean("error", false) || (json.has("ok") && !json.optBoolean("ok", true))
        }.getOrDefault(false)
    }

    /** Tool names whose output is a diff-like change. */
    val looksLikeDiff: Boolean
        get() {
            val n = name.lowercase()
            return n.contains("edit") || n.contains("write") || n.contains("str_replace") ||
                n.contains("patch") || n.contains("apply") || n.contains("notebook")
        }

    /** Shell / terminal renderers. */
    val looksLikeTerminal: Boolean
        get() {
            if (terminal == true) return true
            val n = name.lowercase()
            return n == "bash" || n.contains("shell") || n.contains("terminal") ||
                n == "run_command" || n == "execute" || n.contains("computer_exec")
        }

    /** Browser action renderers. */
    val looksLikeBrowser: Boolean
        get() {
            val n = name.lowercase()
            return n.contains("browser") || n == "navigate" || n == "open_url" || n == "web_open"
        }
}

/** A bot's page row (`kind:"app"`): the wire `app` payload, kept whole. */
internal data class ChatApp(
    val v: Int,
    val source: String,
    val title: String,
    val doc: String,
    val rev: Int,
    val bytes: Long,
    val height: Int?,
    val border: Boolean,
    val format: String?,
    val live: Boolean,
    val blocked: String?,
    val mcp: Boolean,
) {
    companion object {
        fun from(json: JSONObject): ChatApp = ChatApp(
            v = json.optInt("v", 1),
            source = json.optString("source"),
            title = json.optString("title"),
            doc = json.optString("doc"),
            rev = json.optInt("rev", 0),
            bytes = json.optLong("bytes", 0L),
            height = if (json.has("height")) json.optInt("height") else null,
            border = json.optBoolean("border", true),
            format = json.optString("format").takeIf { it.isNotBlank() },
            live = json.optBoolean("live", false),
            blocked = json.optString("blocked").takeIf { it.isNotBlank() },
            mcp = json.has("mcp"),
        )
    }
}

internal data class ChatCompaction(
    val summary: String,
    val fresh: Boolean,
    val tokensBefore: Long,
    val by: String?,
)

/**
 * The card attached to a message the bot sent to ask something. The web's
 * approval cards and question cards share this shape: `requestId` identifies
 * the pending request, `tool` names the action being approved, `options` are
 * the tappable answers.
 */
internal data class ChatCard(
    val requestId: String?,
    val title: String?,
    val subtitle: String?,
    val tool: String?,
    val answered: String?,
    val answeredText: String?,
    val dismissed: Boolean,
    val expired: Boolean,
    val stopped: Boolean,
    val options: List<String>,
    val fixedOptions: Boolean,
    val requestType: String?,
    val questions: JSONArray?,
    val detail: String?,
    /** The grant key "Always allow this tool" saves (`allowKey` in the web's card). */
    val allowKey: String? = null,
    /** Whether this approval can be settled for the rest of the turn (`allowSession`). */
    val allowSession: Boolean = false,
    /** A shell command the approval would remember in the bot's command allowlist. */
    val commandAllowlistCommand: String? = null,
    /** Reviewed-diff digest the web echoes back when it trusts a skill change. */
    val reviewedSha256: String? = null,
) {
    val isPending: Boolean get() = !answered.isNullOrBlank().not() && !dismissed && !expired && !stopped

    val hasOptions: Boolean get() = options.isNotEmpty()

    /** Approval wording: allow/deny rather than an answer. */
    val isApproval: Boolean get() = tool != null || requestType == null && options.isEmpty()

    /** "Always allow" is offered only when one of the web's three grant shapes exists. */
    val canAlwaysAllow: Boolean get() = allowKey != null || commandAllowlistCommand != null || allowSession

    companion object {
        fun from(json: JSONObject): ChatCard? {
            if (json.length() == 0) return null
            val answers = mutableListOf<String>()
            json.optJSONArray("options")?.let { array ->
                for (index in 0 until array.length()) {
                    when (val item = array.opt(index)) {
                        is String -> item.takeIf { it.isNotBlank() }?.let(answers::add)
                        is JSONObject -> item.optString("label").ifBlank { item.optString("value") }
                            .takeIf { it.isNotBlank() }?.let(answers::add)
                    }
                }
            }
            return ChatCard(
                requestId = json.optString("requestId").takeIf { it.isNotBlank() },
                title = json.optString("title").takeIf { it.isNotBlank() },
                subtitle = json.optString("subtitle").takeIf { it.isNotBlank() },
                tool = json.optString("tool").takeIf { it.isNotBlank() },
                answered = json.optString("answered").takeIf { it.isNotBlank() },
                answeredText = json.optString("answeredText").takeIf { it.isNotBlank() },
                dismissed = json.optBoolean("dismissed", false),
                expired = json.optBoolean("expired", false),
                stopped = json.optBoolean("stopped", false),
                options = answers,
                fixedOptions = json.optBoolean("fixedOptions", false),
                requestType = json.optString("requestType").takeIf { it.isNotBlank() },
                questions = json.optJSONObject("questionRequest")?.optJSONArray("questions"),
                detail = approvalDetail(json),
                allowKey = json.optString("allowKey").takeIf { it.isNotBlank() },
                allowSession = json.optBoolean("allowSession", false),
                commandAllowlistCommand = json.optJSONObject("commandAllowlist")?.let { allowlist ->
                    allowlist.optString("candidate").ifBlank { allowlist.optString("command") }
                        .takeIf { it.isNotBlank() }
                },
                reviewedSha256 = json.optString("reviewedSha256").takeIf { it.isNotBlank() },
            )
        }

        /**
         * A readable body for an approval card, from the wire fields. Never the
         * raw card JSON: the wire keeps request ids and grant keys in there, and
         * the web only ever shows the call being approved.
         */
        private fun approvalDetail(json: JSONObject): String? {
            json.optString("detail").takeIf { it.isNotBlank() }?.let { return it }
            val lines = mutableListOf<String>()
            val preview = json.optJSONObject("preview") ?: json.optJSONObject("input")
            if (preview != null) {
                val command = preview.optString("command")
                if (command.isNotBlank()) lines.add(command)
                preview.optJSONArray("paths")?.let { paths ->
                    for (index in 0 until paths.length()) {
                        paths.optString(index).takeIf { it.isNotBlank() }?.let(lines::add)
                    }
                }
                val path = preview.optString("path").ifBlank { preview.optString("file") }
                if (path.isNotBlank() && path !in lines) lines.add(path)
                val url = preview.optString("url")
                if (url.isNotBlank()) lines.add(url)
                val query = preview.optString("query")
                if (query.isNotBlank()) lines.add(query)
                val description = preview.optString("description").ifBlank { preview.optString("summary") }
                if (description.isNotBlank()) lines.add(description)
                if (lines.isEmpty() && preview.length() > 0) lines.add(compactJson(preview))
            }
            json.optJSONArray("reads")?.let { reads ->
                for (index in 0 until reads.length()) {
                    reads.optString(index).takeIf { it.isNotBlank() }?.let(lines::add)
                }
            }
            if (lines.isEmpty()) {
                json.optString("summary").takeIf { it.isNotBlank() }?.let(lines::add)
            }
            return lines.filter { it.isNotBlank() }.distinct().joinToString("\n").takeIf { it.isNotBlank() }
        }

        /** One-line JSON for a short argument object (never the whole card). */
        private fun compactJson(json: JSONObject): String = try {
            json.toString().let { if (it.length > 400) it.take(400) + "…" else it }
        } catch (_: Throwable) {
            ""
        }
    }
}

/** The server-side widget tree (`kind:"widget"` messages) rendered natively. */
internal data class ChatWidget(
    val root: JSONObject?,
    val rev: Int,
    val settledText: String?,
) {
    companion object {
        fun from(json: JSONObject): ChatWidget? {
            if (json.length() == 0) return null
            return ChatWidget(
                root = json.optJSONObject("root"),
                rev = json.optInt("rev", 0),
                settledText = json.optJSONObject("settled")?.optString("label")?.takeIf { it.isNotBlank() },
            )
        }
    }
}

internal data class ChatMsg(
    val id: String,
    val role: String,
    val kind: String,
    val text: String,
    val at: Long,
    val parentId: String?,
    val sendId: String?,
    val tool: ChatTool?,
    val compaction: ChatCompaction?,
    val attachments: List<ChatAttachment>,
    val fromAppTitle: String?,
    val senderName: String?,
    val card: ChatCard? = null,
    val widget: ChatWidget? = null,
    val app: ChatApp? = null,
    val queueId: String? = null,
    val reacted: Boolean = false,
    val hasImage: Boolean = false,
    val local: Boolean = false,
    val reasoning: String? = null,
    val humanized: JSONObject? = null,
    val reasoningMs: Long? = null,
    val mozeExecution: JSONObject? = null,
) {
    val isUser: Boolean get() = role == "user"
    val isBot: Boolean get() = role == "bot"
    val isDigest: Boolean get() = kind == "digest"
    val isCompaction: Boolean get() = kind == "compaction"
    val isActivity: Boolean get() = kind == "activity" || tool != null
    val isText: Boolean get() = kind == "text"
    val isOptions: Boolean get() = kind == "options"
    val isWidget: Boolean get() = kind == "widget"

    /** Rows this wave understands; everything else falls back to readable text. */
    val isSupported: Boolean
        get() = kind == "text" || kind == "activity" || kind == "compaction" || kind == "digest" ||
            kind == "options" || kind == "widget"

    /** Messages that carry an IUI fence inside their markdown text. */
    val hasIui: Boolean get() = text.contains("```intelligence-ui") || text.contains("~~~intelligence-ui")

    companion object {
        fun from(json: JSONObject): ChatMsg {
            val at = json.optLong("at", 0L)
            val toolJson = json.optJSONObject("tool")
            val compactionJson = json.optJSONObject("compaction")
            return ChatMsg(
                humanized = json.optJSONObject("humanized"),
                mozeExecution = json.optJSONObject("mozeExecution"),
                id = json.optString("id"),
                role = json.optString("role", "bot"),
                kind = json.optString("kind", "text"),
                text = json.optString("text"),
                at = at,
                parentId = json.optString("parentId").takeIf { it.isNotBlank() },
                sendId = json.optString("sendId").takeIf { it.isNotBlank() },
                tool = toolJson?.let { parseTool(it) },
                compaction = compactionJson?.let { parseCompaction(it, json) },
                attachments = parseAttachments(json.optJSONArray("attachments"))
                    .ifEmpty { parseAttachmentTags(json.optString("text")) },
                fromAppTitle = json.optJSONObject("fromApp")?.optString("title")?.takeIf { it.isNotBlank() },
                senderName = json.optJSONObject("sender")?.optString("name")?.takeIf { it.isNotBlank() }
                    ?: json.optJSONObject("from")?.optString("name")?.takeIf { it.isNotBlank() },
                card = json.optJSONObject("card")?.let { ChatCard.from(it) },
                widget = json.optJSONObject("widget")?.let { ChatWidget.from(it) },
                app = json.optJSONObject("app")?.let { ChatApp.from(it) },
                queueId = json.optString("queueId").takeIf { it.isNotBlank() },
                reacted = json.has("reaction"),
                hasImage = json.optBoolean("hasImage", false) || json.optString("kind") == "screen",
                reasoning = json.optString("reasoning").takeIf { it.isNotBlank() },
                reasoningMs = if (json.has("reasoningMs")) json.optLong("reasoningMs") else null,
            )
        }

        private fun parseTool(json: JSONObject): ChatTool = ChatTool(
            name = json.optString("name"),
            label = json.optString("label").takeIf { it.isNotBlank() },
            summary = json.optString("summary").takeIf { it.isNotBlank() },
            input = json.optString("input").takeIf { it.isNotBlank() },
            output = json.optString("output").takeIf { it.isNotBlank() },
            stepTitle = json.optJSONObject("step")?.optString("title")?.takeIf { it.isNotBlank() },
            ok = if (json.has("ok")) json.optBoolean("ok") else null,
            partial = if (json.has("partial")) json.optBoolean("partial") else null,
            clipped = if (json.has("clipped")) json.optBoolean("clipped") else null,
            terminal = if (json.has("terminal")) json.optBoolean("terminal") else null,
            superBrain = json.optJSONObject("superBrain")?.let { ChatSuperBrain.from(it) },
        )

        private fun parseCompaction(json: JSONObject, message: JSONObject): ChatCompaction =
            ChatCompaction(
                summary = json.optString("summary"),
                fresh = json.optBoolean("fresh", false) || message.optBoolean("engineCompaction", false),
                tokensBefore = json.optLong("tokensBefore", 0L),
                by = json.optString("by").takeIf { it.isNotBlank() },
            )

        private fun parseAttachments(array: JSONArray?): List<ChatAttachment> {
            if (array == null || array.length() == 0) return emptyList()
            return buildList {
                for (index in 0 until array.length()) {
                    val item = array.optJSONObject(index) ?: continue
                    val mime = item.optString("mime")
                    val path = item.optString("path")
                    val name = item.optString("name").takeIf { it.isNotBlank() }
                        ?: path.substringAfterLast('/')
                    add(
                        ChatAttachment(
                            kind = item.optString("kind", "file"),
                            name = name,
                            mime = mime,
                            path = path,
                            size = item.optLong("size", 0L),
                        ),
                    )
                }
            }
        }
    }
}

internal data class ChatThread(
    val threadId: String,
    val title: String,
    val createdAt: Long,
    val updatedAt: Long,
    val unread: Boolean,
    val busy: Boolean,
    val activity: String?,
    val lastReadMessageId: String?,
    val preview: String? = null,
    val previewRole: String? = null,
    val pinned: Boolean = false,
    val archived: Boolean = false,
    val instanceId: String? = null,
    val model: String? = null,
    val variant: String? = null,
    val effort: String? = null,
    val fusion: Map<String, Any>? = null,
    val contextTokens: Int? = null,
    val contextWindow: Int? = null,
    val originThreadId: String? = null,
    val originMessageId: String? = null,
    val incognito: Map<String, Any?>? = null,
) {
    companion object {
        fun from(json: JSONObject): ChatThread {
            val selection = json.optJSONObject("modelSelection")
            val context = json.optJSONObject("usage")?.optJSONObject("context")
            val origin = json.optJSONObject("origin")
            val incObj = json.optJSONObject("incognito")
            val incognitoMap = incObj?.let { inc ->
                buildMap<String, Any?> {
                    if (inc.has("startedAt")) put("startedAt", inc.optLong("startedAt"))
                    if (inc.has("ttlMs")) put("ttlMs", inc.optLong("ttlMs"))
                    if (inc.has("expiresAt")) put("expiresAt", inc.optLong("expiresAt"))
                    if (inc.has("localOnly")) put("localOnly", inc.optBoolean("localOnly"))
                }
            }
            return ChatThread(
                fusion = json.optJSONObject("fusion")?.let {
                    mapOf("enabled" to it.optBoolean("enabled"), "note" to it.optString("note"),
                        "revision" to it.optInt("revision"), "pending" to it.optBoolean("pending"))
                },
                contextTokens = context?.optInt("tokens"),
                contextWindow = context?.optInt("window")?.takeIf { it > 0 },
                threadId = json.optString("threadId"),
                title = json.optString("title"),
                createdAt = json.optLong("createdAt", 0L),
                updatedAt = json.optLong("updatedAt", json.optLong("createdAt", 0L)),
                unread = json.optBoolean("unread", false),
                busy = json.optBoolean("busy", false),
                activity = json.optString("activity").takeIf { it.isNotBlank() },
                lastReadMessageId = json.optString("lastReadMessageId").takeIf { it.isNotBlank() },
                pinned = json.optBoolean("pinned", false),
                archived = json.optLong("archivedAt", 0L) > 0L,
                instanceId = selection?.optString("instanceId")?.takeIf { it.isNotBlank() },
                model = selection?.optString("model")?.takeIf { it.isNotBlank() },
                variant = selection?.optString("variant")?.takeIf { it.isNotBlank() },
                effort = selection?.optString("effort")?.takeIf { it.isNotBlank() },
                originThreadId = origin?.optString("threadId")?.takeIf { it.isNotBlank() },
                originMessageId = origin?.optString("messageId")?.takeIf { it.isNotBlank() },
                incognito = incognitoMap,
            )
        }
    }
}

internal data class ChatBot(
    val id: String,
    val name: String,
    val threadId: String,
    val mainThreadId: String?,
    val busy: Boolean,
    val activity: String?,
    val unread: Boolean,
    val color: String?,
    val instanceId: String?,
    val model: String?,
    val variant: String? = null,
    val effort: String? = null,
    val threads: List<ChatThread>,
) {
    val modelLabel: String
        get() = model?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: instanceId.orEmpty()

    companion object {
        fun from(json: JSONObject): ChatBot {
            val tasks = json.optJSONArray("tasks")
            val threads = buildList {
                if (tasks != null) {
                    for (index in 0 until tasks.length()) {
                        tasks.optJSONObject(index)?.let { add(ChatThread.from(it)) }
                    }
                }
            }.sortedWith(threadOrder)
            val selection = json.optJSONObject("modelSelection")
            return ChatBot(
                id = json.optString("id"),
                name = json.optString("name").ifBlank { "MausBot" },
                threadId = json.optString("threadId"),
                mainThreadId = json.optString("mainThreadId").takeIf { it.isNotBlank() },
                busy = json.optBoolean("busy", false),
                activity = json.optString("activity").takeIf { it.isNotBlank() },
                unread = json.optBoolean("unread", false),
                color = json.optString("color").takeIf { it.isNotBlank() },
                instanceId = selection?.optString("instanceId")?.takeIf { it.isNotBlank() },
                model = selection?.optString("model")?.takeIf { it.isNotBlank() },
                variant = selection?.optString("variant")?.takeIf { it.isNotBlank() },
                effort = selection?.optString("effort")?.takeIf { it.isNotBlank() },
                threads = threads,
            )
        }
    }
}

/**
 * A room ("group" in the wire): a conversation with several bots. Rooms are
 * listed in the same `GET /api/bots` snapshot as the bots (the web and the
 * native Inbox already read them from there).
 */
internal data class ChatGroup(
    val id: String,
    val name: String,
    val threadId: String,
    val memberIds: List<String>,
    val memberNames: List<String>,
    val unread: Boolean,
    val busy: Boolean,
    val activity: String?,
    val dm: Boolean,
    val threads: List<ChatThread>,
) {
    companion object {
        fun from(json: JSONObject, botNames: Map<String, String>): ChatGroup {
            val memberIds = mutableListOf<String>()
            json.optJSONArray("memberIds")?.let { array ->
                for (index in 0 until array.length()) {
                    array.optString(index).takeIf { it.isNotBlank() }?.let(memberIds::add)
                }
            }
            val tasks = json.optJSONArray("tasks")
            val threads = buildList {
                if (tasks != null) {
                    for (index in 0 until tasks.length()) {
                        tasks.optJSONObject(index)?.let { add(ChatThread.from(it)) }
                    }
                }
            }.sortedWith(threadOrder)
            return ChatGroup(
                id = json.optString("id"),
                name = json.optString("name"),
                threadId = json.optString("threadId"),
                memberIds = memberIds,
                memberNames = memberIds.map { botNames[it] ?: it },
                unread = json.optBoolean("unread", false),
                busy = json.optBoolean("busy", false),
                activity = json.optString("activity").takeIf { it.isNotBlank() },
                dm = json.optBoolean("dm", false),
                threads = threads,
            )
        }
    }
}

/** Pinned threads first, then the most recently used (the server's own order). */
internal val threadOrder: Comparator<ChatThread> =
    compareByDescending<ChatThread> { it.pinned }.thenByDescending { it.updatedAt }

internal data class ChatMessagePage(
    val messages: List<ChatMsg>,
    val hasMore: Boolean,
    val activeLeafId: String?,
)

internal data class ChatModelVariant(
    val id: String,
    val label: String,
)

/** One engine instance and the models it offers, for the composer's model picker. */
internal data class ChatModelOption(
    val instanceId: String,
    val instanceLabel: String,
    val modelId: String,
    val modelLabel: String,
    val variants: List<ChatModelVariant> = emptyList(),
    val effortLevels: List<String> = emptyList(),
    val driverKind: String = "",
)

internal data class ChatModelCatalog(val options: List<ChatModelOption>) {
    companion object {
        fun from(json: JSONObject): ChatModelCatalog {
            val out = mutableListOf<ChatModelOption>()
            val instances = json.optJSONArray("instances") ?: JSONArray()
            for (index in 0 until instances.length()) {
                val instance = instances.optJSONObject(index) ?: continue
                if (instance.optBoolean("hidden", false)) continue
                val state = instance.optJSONObject("snapshot")?.optString("state").orEmpty()
                if (state.isNotEmpty() && state != "available") continue
                val instanceId = instance.optString("instanceId").ifBlank { instance.optString("id") }
                if (instanceId.isBlank()) continue
                val instanceLabel = instance.optString("label").ifBlank {
                    instance.optString("driverKind").ifBlank { instanceId }
                }
                val effortLevels = mutableListOf<String>()
                instance.optJSONObject("capabilities")?.optJSONArray("effortLevels")?.let { arr ->
                    for (eIdx in 0 until arr.length()) {
                        arr.optString(eIdx).takeIf { it.isNotBlank() }?.let(effortLevels::add)
                    }
                }
                val models = instance.optJSONObject("models")?.optJSONArray("options") ?: JSONArray()
                for (modelIndex in 0 until models.length()) {
                    val model = models.optJSONObject(modelIndex) ?: continue
                    val modelId = model.optString("id")
                    if (modelId.isBlank()) continue
                    val variants = mutableListOf<ChatModelVariant>()
                    model.optJSONArray("variants")?.let { arr ->
                        for (vIdx in 0 until arr.length()) {
                            val v = arr.optJSONObject(vIdx) ?: continue
                            val vId = v.optString("id").ifBlank { continue }
                            val vLabel = v.optString("label").ifBlank { vId }
                            variants.add(ChatModelVariant(vId, vLabel))
                        }
                    }
                    out.add(
                        ChatModelOption(
                            driverKind = instance.optString("driverKind"),
                            instanceId = instanceId,
                            instanceLabel = instanceLabel,
                            modelId = modelId,
                            modelLabel = model.optString("label").ifBlank { modelId.substringAfterLast('/') },
                            variants = variants,
                            // A model can explicitly opt out of provider-level efforts.
                            effortLevels = if (!model.has("effortLevels")) effortLevels else {
                                val levels = model.optJSONArray("effortLevels")
                                (0 until (levels?.length() ?: 0)).mapNotNull { i ->
                                    (levels?.opt(i) as? String)?.takeIf { it.isNotBlank() }
                                }.distinct()
                            },
                        ),
                    )
                }
            }
            return ChatModelCatalog(out)
        }
    }
}

internal class ChatApiException(message: String, val status: Int = 0, val body: String? = null) : Exception(message)

/** The `attached-file` tags the web composer embeds for its attachment chips. */
internal val ATTACHED_TAG = Regex("<attached-(?:file|image)\\b[^>]*?/?>")

/** Per-line form the server parses: `<attached-image path="..." name="..." />`. */
private val ATTACHED_TAG_LINE =
    Regex("^<attached-(image|file)[\\t ]+path=\"([^\"\\r\\n]*)\"(?:[\\t ]+name=\"([^\"\\r\\n]*)\")?[\\t ]*/>[\\t ]*$")

/**
 * Person messages carry their attachments as tags inside `text` (the server
 * derives files from them); this turns those tags back into chips so the native
 * bubble shows the same attachment the bot and web do.
 */
internal fun parseAttachmentTags(text: String): List<ChatAttachment> {
    if (!text.contains("<attached-")) return emptyList()
    val out = mutableListOf<ChatAttachment>()
    for (rawLine in text.replace("\r\n", "\n").split('\n')) {
        val match = ATTACHED_TAG_LINE.matchEntire(rawLine.trim()) ?: continue
        val path = match.groupValues[2]
        if (path.isBlank()) continue
        val image = match.groupValues[1] == "image"
        val name = match.groupValues[3].takeIf { it.isNotBlank() }
            ?: path.substringAfterLast('/')
        val extension = name.substringAfterLast('.', "").lowercase()
        out.add(
            ChatAttachment(
                kind = if (image) "image" else "file",
                name = name,
                mime = when (extension) {
                    "png" -> "image/png"
                    "jpg", "jpeg" -> "image/jpeg"
                    "gif" -> "image/gif"
                    "webp" -> "image/webp"
                    else -> ""
                },
                path = path,
                size = 0L,
            ),
        )
    }
    return out
}

/** Strips the attachment tags the web embeds so a chip's text stays readable. */
internal fun stripAttachmentTags(text: String): String = text.replace(ATTACHED_TAG, "").trim()

/**
 * The one-line preview for a thread row. Data-only: the caller passes the
 * localized compaction line so no user-facing English lives in the model.
 */
internal fun messagePreview(message: ChatMsg, compactionText: String = ""): String {
    val text = stripAttachmentTags(message.text)
    return when {
        text.isNotBlank() -> text
        message.attachments.isNotEmpty() -> message.attachments.first().name
        message.tool != null -> message.tool.label ?: message.tool.name
        message.compaction != null -> compactionText
        else -> ""
    }.replace(Regex("\\s+"), " ").take(160)
}
