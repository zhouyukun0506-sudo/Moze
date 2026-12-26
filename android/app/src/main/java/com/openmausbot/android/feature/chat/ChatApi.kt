package com.openmausbot.android.feature.chat

import android.content.Context
import com.openmausbot.android.BackendClient
import com.openmausbot.android.RemoteComputerLink
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/**
 * The loopback client the native chat uses.
 *
 * Every request rides the app's existing pairing: [BackendClient.authorized]
 * mints/refreshes the bearer session, so the chat sees exactly the payloads the
 * WebView's own page sees. User-initiated writes use the same bodies the web
 * composer, approval cards, thread menu and model picker send; the attachment
 * upload paths mirror the web's `/api/attachments` and `/api/files` raw-body
 * POSTs (no multipart anywhere upstream).
 *
 * The live stream is the same `/api/events` the WebView opens, with the phone
 * client's frame options: `frames=thread` (bot frames carry only the changed
 * threads) and `screens=off` (no screen captures).
 */
internal class ChatApi(
    private val context: Context,
    private val expectedChatWorkspace: String? = null,
) {

    /** Bots and rooms in one read: `GET /api/bots` carries both arrays. */
    data class Fleet(val bots: List<ChatBot>, val groups: List<ChatGroup>)

    // ------------------------------------------------------------------ reads

    fun fleet(): Fleet {
        val response = get("/api/bots?messages=0")
        val botsArray = response.optJSONArray("bots") ?: JSONArray()
        val names = HashMap<String, String>()
        for (index in 0 until botsArray.length()) {
            val bot = botsArray.optJSONObject(index) ?: continue
            names[bot.optString("id")] = bot.optString("name").ifBlank { bot.optString("id") }
        }
        val bots = buildList {
            for (index in 0 until botsArray.length()) {
                botsArray.optJSONObject(index)?.let { add(ChatBot.from(it)) }
            }
        }
        val groupsArray = response.optJSONArray("groups") ?: JSONArray()
        val groups = buildList {
            for (index in 0 until groupsArray.length()) {
                val group = groupsArray.optJSONObject(index) ?: continue
                if (group.optBoolean("dm", false)) continue
                add(ChatGroup.from(group, names))
            }
        }
        return Fleet(bots = bots, groups = groups)
    }

    fun bots(messages: Int = 0): List<ChatBot> = fleet().bots

    fun bot(botId: String, messages: Int = 0): ChatBot? {
        val response = get("/api/bots/${encode(botId)}?messages=$messages")
        return response.optJSONObject("bot")?.let { ChatBot.from(it) }
    }

    fun group(groupId: String): ChatGroup? =
        fleet().groups.firstOrNull { it.id == groupId }

    fun threads(botId: String): List<ChatThread> = bot(botId, messages = 0)?.threads ?: emptyList()

    fun threadPage(threadId: String, limit: Int = 40, before: String? = null, around: String? = null): ChatMessagePage {
        val suffix = (if (before != null) "&before=${encode(before)}" else "") +
            (if (around != null) "&around=${encode(around)}" else "")
        val response = get("/api/threads/${encode(threadId)}/messages?limit=$limit$suffix")
        val array = response.optJSONArray("messages") ?: JSONArray()
        val messages = buildList {
            for (index in 0 until array.length()) {
                array.optJSONObject(index)?.let { add(ChatMsg.from(it)) }
            }
        }
        return ChatMessagePage(
            messages = messages,
            hasMore = response.optBoolean("hasMore", false),
            activeLeafId = response.optString("activeLeafId").takeIf { it.isNotBlank() },
        )
    }

    /** The tail of a conversation as one line, for a thread list preview; digest rows are skipped. */
    fun threadPreview(threadId: String): ChatMsg? {
        val messages = threadPage(threadId, limit = 6).messages
        return messages.lastOrNull { !it.isDigest } ?: messages.lastOrNull()
    }

    fun toolOutput(threadId: String, messageId: String): String? {
        val response = get("/api/threads/${encode(threadId)}/messages/${encode(messageId)}/tool")
        return response.optString("output").takeIf { it.isNotBlank() }
    }

    /** The server-built transcript (`GET /api/threads/<id>/export?format=markdown`). */
    fun exportThread(threadId: String): String =
        callRaw("GET", "/api/threads/${encode(threadId)}/export?format=markdown", null, null)?.text.orEmpty()

    /** Engine instances and their models, for the composer's model picker. */
    fun modelCatalog(): ChatModelCatalog {
        val response = get("/api/instances")
        return ChatModelCatalog.from(response)
    }

    // ----------------------------------------------------------------- writes

    /** Bound Flutter delivery. A queue steer only references the first receipt;
     * it can never create a second message, even during a network failure. */
    fun sendFlutterChat(args: Map<*, *>, steerQueued: Boolean = false): Map<String, Any?> {
        val idPattern = Regex("[A-Za-z0-9_-]{1,120}")
        fun value(name: String) = (args[name] as? String).orEmpty()
        val workspace = value("sendWorkspace")
        val group = value("groupId")
        val bot = value("botId")
        val thread = value("threadId")
        require(workspace == "local" || (workspace.startsWith("mac:") && workspace.length > 4))
        require(idPattern.matches(thread) && (bot.isEmpty() xor group.isEmpty()))
        require(idPattern.matches(group.ifEmpty { bot }))
        val api = ChatApi(context, workspace)
        val response = try {
            if (steerQueued) {
                val queue = value("queueId")
                require(group.isNotEmpty() && idPattern.matches(queue) && !args.containsKey("text"))
                api.post("/api/groups/$group/queue/$queue/steer", JSONObject().put("threadId", thread))
            } else {
                val sendId = value("sendId")
                val text = value("text")
                val followUp = args["followUp"] as? String
                val goal = args["goal"] == true
                val reply = args["replyToId"] as? String
                require(Regex("[A-Za-z0-9_-]{16,80}").matches(sendId) && text.isNotBlank())
                require(args["followUp"] == null || (group.isEmpty() && !goal && followUp in setOf("queue", "steer")))
                if (group.isNotEmpty()) api.sendGroup(group, thread, text, sendId, replyToId = reply, goal = goal)
                else api.send(bot, thread, text, sendId, replyToId = reply, followUp = followUp, goal = goal)
            }
        } catch (error: ChatApiException) {
            if (error.status in setOf(400, 401, 403, 404, 409, 422, 429)) return mapOf("ok" to false)
            throw error
        }
        require(response.opt("ok") == true && response.opt("threadId") == thread && response.isNull("error"))
        val message = response.optJSONObject("message")
        if (!steerQueued && message != null) {
            require(message.isNull("threadId") || message.opt("threadId") == thread)
            require(message.isNull("sendId") || message.opt("sendId") == value("sendId"))
        }
        val queues = response.optJSONArray("queueIds")
        return mapOf(
            "ok" to true, "threadId" to thread,
            "messageId" to (message?.opt("id") as? String),
            "queued" to (response.opt("queued") == true),
            "queueId" to (response.opt("queueId") as? String),
            "steered" to (response.opt("steered") == true || message?.opt("steered") == true),
            "queueIds" to queues?.let { rows -> (0 until rows.length()).mapNotNull { i -> rows.opt(i) as? String } },
        )
    }

    /**
     * Reconciles an unconfirmed send against the server's sendId ledger before
     * any retry. An older server without the route returns unsupported; the
     * phone keeps the item pending instead of resending blindly.
     */
    fun verifySendStatus(args: Map<*, *>): Map<String, Any?> {
        val idPattern = Regex("[A-Za-z0-9_-]{1,120}")
        fun value(name: String) = (args[name] as? String).orEmpty()
        val workspace = value("sendWorkspace")
        val group = value("groupId")
        val bot = value("botId")
        val thread = value("threadId")
        val sendId = value("sendId")
        val text = value("text")
        require(workspace == "local" || (workspace.startsWith("mac:") && workspace.length > 4))
        require(idPattern.matches(thread) && (bot.isEmpty() xor group.isEmpty()))
        require(idPattern.matches(group.ifEmpty { bot }))
        require(Regex("[A-Za-z0-9_-]{16,80}").matches(sendId) && text.isNotBlank())
        val body = JSONObject().put("sendId", sendId).put("text", text)
        (args["replyToId"] as? String)?.takeIf { it.isNotBlank() }?.let { body.put("replyToId", it) }
        if (args["mode"] == "goal") body.put("mode", "goal")
        val api = ChatApi(context, workspace)
        val response = try {
            api.post("/api/threads/${encode(thread)}/send-status", body)
        } catch (error: ChatApiException) {
            if (error.status in setOf(404, 405, 501)) {
                return mapOf("ok" to false, "unsupported" to true)
            }
            if (error.status in setOf(400, 401, 403, 409, 410, 422, 429)) {
                return mapOf("ok" to false)
            }
            throw error
        }
        val state = response.optString("state")
        if (response.opt("ok") == false || state !in setOf("confirmed", "absent", "conflict", "cancelled")) {
            return mapOf("ok" to false)
        }
        return mapOf(
            "ok" to true,
            "threadId" to thread,
            "state" to state,
            "messageId" to (response.opt("messageId") as? String),
            "queued" to (response.opt("queued") == true),
        )
    }

    private fun jsonObjectMap(value: JSONObject): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        val keys = value.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            out[key] = when (val item = value.opt(key)) {
                null, JSONObject.NULL -> null
                is JSONObject -> jsonObjectMap(item)
                is JSONArray -> (0 until item.length()).map { index ->
                    when (val child = item.opt(index)) {
                        null, JSONObject.NULL -> null
                        is JSONObject -> jsonObjectMap(child)
                        else -> child
                    }
                }
                else -> item
            }
        }
        return out
    }

    private fun answerArgs(args: Map<*, *>): Triple<String, String, JSONObject> {
        val idPattern = Regex("[A-Za-z0-9_-]{1,120}")
        fun value(name: String) = (args[name] as? String).orEmpty()
        val workspace = value("sendWorkspace")
        val thread = value("threadId")
        require(workspace == "local" || (workspace.startsWith("mac:") && workspace.length > 4))
        require(idPattern.matches(thread))
        val body = JSONObject()
        for (name in listOf("sendId", "messageId", "turnId")) {
            val v = value(name)
            require(v.isEmpty() || idPattern.matches(v))
            if (v.isNotEmpty()) body.put(name, v)
        }
        return Triple(workspace, thread, body)
    }

    /** Read-only answer recovery: authoritative snapshot + turn status; never starts inference. */
    fun recoverAnswer(args: Map<*, *>): Map<String, Any?> {
        val (workspace, thread, body) = answerArgs(args)
        val api = ChatApi(context, workspace)
        val query = StringBuilder("includeSnapshot=").append(if (args["includeSnapshot"] == false) "0" else "1")
        for (name in listOf("sendId", "messageId", "turnId")) {
            val v = body.optString(name)
            if (v.isNotEmpty()) query.append("&").append(name).append("=").append(encode(v))
        }
        val route = if (args["includeSnapshot"] == false) "answer-status" else "answer-recovery"
        return try {
            val response = api.call("GET", "/api/threads/${encode(thread)}/$route?$query", null)
            jsonObjectMap(response) + mapOf("ok" to true, "threadId" to thread)
        } catch (error: ChatApiException) {
            if (error.status in setOf(404, 405, 501)) {
                mapOf("ok" to false, "unsupported" to true, "code" to "answer_recovery_unavailable", "threadId" to thread)
            } else {
                val parsed = runCatching { JSONObject(error.body.orEmpty()) }.getOrNull()?.let(::jsonObjectMap) ?: emptyMap()
                parsed + mapOf("ok" to false, "threadId" to thread)
            }
        }
    }

    /** Explicit user-confirmed continuation; one confirmCost request maps to one server ledger entry. */
    fun continueAnswer(args: Map<*, *>): Map<String, Any?> {
        val (workspace, thread, body) = answerArgs(args)
        val continueId = (args["continueId"] as? String).orEmpty()
        require(Regex("[A-Za-z0-9_-]{8,120}").matches(continueId))
        require(args["confirmCost"] == true) { "confirmCost required" }
        body.put("continueId", continueId).put("confirmCost", true)
        val api = ChatApi(context, workspace)
        return try {
            val response = api.call("POST", "/api/threads/${encode(thread)}/continue-answer", body.toString())
            jsonObjectMap(response) + mapOf("ok" to true, "threadId" to thread)
        } catch (error: ChatApiException) {
            val parsed = runCatching { JSONObject(error.body.orEmpty()) }.getOrNull()?.let(::jsonObjectMap) ?: emptyMap()
            val base = if (parsed.isEmpty() && error.status in setOf(404, 405, 501))
                mapOf("unsupported" to true, "code" to "continue_unsupported") else parsed
            base + mapOf("ok" to false, "threadId" to thread)
        }
    }

    /**
     * Checks whether a served draft attachment still exists on the current
     * workspace without downloading more than the first byte.
     */
    fun probeAttachment(rawPath: String): String {
        val path = when {
            rawPath.startsWith("/api/") -> rawPath
            rawPath.startsWith("attachments/") -> "/api/$rawPath"
            else -> return "missing"
        }
        val raw = callRaw("GET", path, null, mapOf("Range" to "bytes=0-0"))
            ?: return "unreadable"
        return when {
            raw.code in 200..299 -> "ok"
            raw.code == 404 || raw.code == 410 -> "missing"
            raw.code == 401 || raw.code == 403 -> "permission"
            else -> "unreadable"
        }
    }

    /** Same body as the web composer. */
    fun send(
        botId: String,
        threadId: String,
        text: String,
        sendId: String,
        replyToId: String? = null,
        followUp: String? = null,
        mentions: List<String> = emptyList(),
        goal: Boolean = false,
        widgetAction: JSONObject? = null,
    ): JSONObject {
        val body = JSONObject()
            .put("threadId", threadId)
            .put("sendId", sendId)
        if (widgetAction != null) {
            body.put("widgetAction", widgetAction)
        } else {
            body.put("text", text)
        }
        if (replyToId != null) body.put("replyToId", replyToId)
        if (followUp != null) body.put("followUp", followUp)
        if (mentions.isNotEmpty()) body.put("mentions", JSONArray(mentions))
        if (goal) body.put("mode", "goal")
        return post("/api/bots/${encode(botId)}/messages", body)
    }

    /** `POST /api/groups/<group>/messages`, the room's own composer endpoint. */
    fun sendGroup(
        groupId: String,
        threadId: String,
        text: String,
        sendId: String,
        replyToId: String? = null,
        followUp: String? = null,
        mentions: List<String> = emptyList(),
        goal: Boolean = false,
        widgetAction: JSONObject? = null,
    ): JSONObject {
        val body = JSONObject()
            .put("threadId", threadId)
            .put("sendId", sendId)
            .put("mode", "chat")
        if (widgetAction != null) {
            body.put("widgetAction", widgetAction)
        } else {
            body.put("text", text)
        }
        if (replyToId != null) body.put("replyToId", replyToId)
        if (followUp != null) body.put("followUp", followUp)
        if (mentions.isNotEmpty()) body.put("mentions", JSONArray(mentions))
        if (goal) body.put("mode", "goal")
        return post("/api/groups/${encode(groupId)}/messages", body)
    }

    /** The Stop button: the served turn is named so a fast second tap cannot stop the next one. */
    fun interrupt(botId: String, threadId: String, turnId: String?): JSONObject {
        val body = JSONObject().put("threadId", threadId)
        if (turnId != null) body.put("turnId", turnId)
        return post("/api/bots/${encode(botId)}/interrupt", body)
    }

    fun interruptGroup(groupId: String, threadId: String): JSONObject =
        post("/api/groups/${encode(groupId)}/interrupt", JSONObject().put("threadId", threadId))

    fun markRead(botId: String, threadId: String): JSONObject =
        post("/api/bots/${encode(botId)}/read", JSONObject().put("threadId", threadId))

    fun markGroupRead(groupId: String): JSONObject =
        post("/api/groups/${encode(groupId)}/read", JSONObject())

    fun newThread(botId: String, incognito: JSONObject? = null): JSONObject {
        val body = JSONObject()
        if (incognito != null) body.put("incognito", incognito)
        return post("/api/bots/${encode(botId)}/tasks", body)
    }

    fun newGroupThread(groupId: String): JSONObject = post("/api/groups/${encode(groupId)}/tasks", JSONObject())

    /**
     * Approval / question card answer: the same `POST /api/threads/<t>/respond`
     * body the web's `decideRequest` dispatch sends (`behavior`, `message`,
     * `always`, `rememberCommand`, `reviewedSha256`).
     */
    fun respond(
        threadId: String,
        requestId: String,
        behavior: String,
        message: String? = null,
        always: Boolean = false,
        rememberCommand: Boolean = false,
        reviewedSha256: String? = null,
    ): JSONObject {
        val body = JSONObject()
            .put("requestId", requestId)
            .put("behavior", behavior)
        if (message != null) body.put("message", message)
        if (always) body.put("always", true)
        if (rememberCommand) body.put("rememberCommand", true)
        if (reviewedSha256 != null) body.put("reviewedSha256", reviewedSha256)
        return post("/api/threads/${encode(threadId)}/respond", body)
    }

    /**
     * Persists the web's "Always allow this tool" grant. The web decides the
     * entry as `POST /api/bots/<bot>/always-allow {threadId, allowKey}` while the
     * thread is known and as a bot `alwaysAllow` patch otherwise; the thread is
     * always known here, so the narrow endpoint is the match.
     */
    fun alwaysAllow(botId: String, threadId: String, allowKey: String): JSONObject =
        post(
            "/api/bots/${encode(botId)}/always-allow",
            JSONObject().put("threadId", threadId).put("allowKey", allowKey),
        )

    /** Dismiss a question card without answering (`PATCH /api/bots/<bot>/cards/<message>`). */
    fun dismissCard(botId: String, messageId: String, threadId: String): JSONObject =
        call("PATCH", "/api/bots/${encode(botId)}/cards/${encode(messageId)}", JSONObject()
            .put("threadId", threadId).put("dismissed", true).toString())

    // ----------------------------------------------------------- thread menu

    fun patchGroupThread(groupId: String, threadId: String, patch: JSONObject): JSONObject =
        call("PATCH", "/api/groups/${encode(groupId)}/tasks/${encode(threadId)}", patch.toString())

    fun deleteGroupThread(groupId: String, threadId: String): JSONObject =
        call("DELETE", "/api/groups/${encode(groupId)}/tasks/${encode(threadId)}", null)

    fun forkGroup(
        groupId: String,
        threadId: String,
        messageId: String? = null,
        title: String? = null,
        clientRequestId: String? = null,
    ): JSONObject {
        val body = JSONObject()
        if (!messageId.isNullOrBlank()) body.put("messageId", messageId) else body.put("latest", true)
        if (!title.isNullOrBlank()) body.put("title", title)
        if (!clientRequestId.isNullOrBlank()) body.put("clientRequestId", clientRequestId)
        return post("/api/groups/${encode(groupId)}/tasks/${encode(threadId)}/forks", body)
    }

    fun patchThread(botId: String, threadId: String, patch: JSONObject): JSONObject =
        call("PATCH", "/api/bots/${encode(botId)}/tasks/${encode(threadId)}", patch.toString())

    fun deleteThread(botId: String, threadId: String): JSONObject =
        call("DELETE", "/api/bots/${encode(botId)}/tasks/${encode(threadId)}", null)

    fun regenerateTitle(botId: String, threadId: String): JSONObject =
        post("/api/bots/${encode(botId)}/tasks/${encode(threadId)}/title", JSONObject())

    fun compact(botId: String, threadId: String): JSONObject =
        post("/api/bots/${encode(botId)}/compact", JSONObject().put("threadId", threadId))

    fun startFresh(botId: String, threadId: String): JSONObject =
        post("/api/bots/${encode(botId)}/start-fresh", JSONObject().put("threadId", threadId))

    /** Fork the conversation at a specific settled message or latest (`.../tasks/<id>/forks`). */
    fun fork(
        botId: String,
        threadId: String,
        latest: Boolean = true,
        messageId: String? = null,
        branchLeafId: String? = null,
        title: String? = null,
        clientRequestId: String? = null,
    ): JSONObject {
        val body = JSONObject()
        if (!messageId.isNullOrBlank()) body.put("messageId", messageId) else body.put("latest", latest)
        if (!branchLeafId.isNullOrBlank()) body.put("branchLeafId", branchLeafId)
        if (!title.isNullOrBlank()) body.put("title", title)
        if (!clientRequestId.isNullOrBlank()) body.put("clientRequestId", clientRequestId)
        return post("/api/bots/${encode(botId)}/tasks/${encode(threadId)}/forks", body)
    }

    fun switchBranch(botId: String, threadId: String, messageId: String): JSONObject =
        post("/api/bots/${encode(botId)}/active-branch", JSONObject()
            .put("threadId", threadId).put("messageId", messageId))

    // --------------------------------------------------------- queued sends

    fun steerQueued(botId: String?, groupId: String?, threadId: String, queueId: String): JSONObject {
        val base = if (groupId != null) "/api/groups/${encode(groupId)}" else "/api/bots/${encode(botId.orEmpty())}"
        return post("$base/queue/${encode(queueId)}/steer", JSONObject().put("threadId", threadId))
    }

    fun cancelQueued(botId: String?, groupId: String?, threadId: String, queueId: String): JSONObject {
        val base = if (groupId != null) "/api/groups/${encode(groupId)}" else "/api/bots/${encode(botId.orEmpty())}"
        return call("DELETE", "$base/queue/${encode(queueId)}", JSONObject().put("threadId", threadId).toString())
    }

    // ---------------------------------------------------------- attachments

    data class Uploaded(val path: String, val name: String, val mime: String, val bytes: Long)

    /**
     * `POST /api/attachments?uploadId=...` with the raw image bytes, exactly the
     * web composer's image path. The response's `path` goes into the
     * `<attached-image path="..." name="..." />` tag the server parses.
     */
    fun uploadImage(bytes: ByteArray, mime: String, name: String): Uploaded {
        val raw = callRaw("POST", "/api/attachments?uploadId=${encode(uploadId())}", null, null, bytes, mime)
        if (raw == null) throw java.io.IOException("upload failed: no response (server unreachable)")
        android.util.Log.i("OMBChatAttach", "uploadImage code=${raw.code}")
        if (raw.code !in 200..299) throw java.io.IOException("upload rejected: HTTP ${raw.code}")
        val json = JSONObject(raw.text)
        val path = json.optString("path").ifBlank { name }
        val servedMime = json.optString("mime").ifBlank { mime }
        return Uploaded(
            path = path,
            name = nameForServedImage(name, path, servedMime),
            mime = servedMime,
            bytes = json.optLong("bytes", bytes.size.toLong()),
        )
    }

    /** `POST /api/files?name=...&uploadId=...` with the raw bytes. */
    fun uploadFile(bytes: ByteArray, mime: String, name: String): Uploaded {
        val raw = callRaw(
            "POST",
            "/api/files?name=${encode(name)}&uploadId=${encode(uploadId())}",
            null,
            null,
            bytes,
            mime,
        )
        if (raw == null) throw java.io.IOException("upload failed: no response (server unreachable)")
        android.util.Log.i("OMBChatAttach", "uploadFile code=${raw.code}")
        if (raw.code !in 200..299) throw java.io.IOException("upload rejected: HTTP ${raw.code}")
        val json = JSONObject(raw?.text.orEmpty())
        return Uploaded(
            path = json.optString("path"),
            name = json.optString("name").ifBlank { name },
            mime = mime,
            bytes = json.optLong("bytes", bytes.size.toLong()),
        )
    }

    /** Fetches a served attachment (`/api/attachments/<file>`) with the paired session. */
    fun attachmentBytes(servedName: String): ByteArray? =
        callRaw("GET", "/api/attachments/${encode(servedName)}", null, null)?.bytes

    /**
     * A bot's page (`kind:"app"`): the iframe document the web app renders, with
     * its CSP. `rev` reads an earlier version.
     */
    fun appDocument(threadId: String, messageId: String, rev: Int? = null): JSONObject {
        val suffix = if (rev != null) "?rev=$rev" else ""
        return get("/api/threads/${encode(threadId)}/messages/${encode(messageId)}/app$suffix")
    }

    /** Fetches a message's own picture (`/api/threads/<t>/messages/<m>/image`). */
    fun messageImage(threadId: String, messageId: String): ByteArray? =
        callRaw("GET", "/api/threads/${encode(threadId)}/messages/${encode(messageId)}/image", null, null)?.bytes

    /**
     * Sends a message with no text but a widget press: the shape the server's
     * `prepareWidgetPress` accepts (`{messageId, ref, values?, other?, rev?}`).
     */
    fun pressWidget(
        botId: String?,
        groupId: String?,
        threadId: String,
        messageId: String,
        ref: String,
        rev: Int,
        sendId: String,
        values: JSONObject? = null,
    ): JSONObject {
        val action = JSONObject()
            .put("messageId", messageId)
            .put("ref", ref)
            .put("rev", rev)
        if (values != null && values.length() > 0) action.put("values", values)
        return if (groupId != null) sendGroup(groupId, threadId, "", sendId, widgetAction = action)
        else send(botId.orEmpty(), threadId, "", sendId, widgetAction = action)
    }

    // ------------------------------------------------------------- transport

    private fun get(path: String): JSONObject = call("GET", path, null)

    private fun post(path: String, body: JSONObject): JSONObject = call("POST", path, body.toString())

    private fun call(method: String, path: String, body: String?): JSONObject {
        val response = BackendClient.authorized(context, method, path, body, timeoutMs = READ_TIMEOUT_MS,
            expectedChatWorkspace = expectedChatWorkspace)
        if (response.code !in 200..299) {
            throw ChatApiException(errorMessage(response.body, response.code), response.code, response.body)
        }
        if (response.body.isBlank()) return JSONObject()
        return try {
            JSONObject(response.body)
        } catch (_: Throwable) {
            throw ChatApiException("The server sent an answer this app could not read.", response.code)
        }
    }

    private fun errorMessage(body: String, code: Int): String = try {
        JSONObject(body).optString("error").ifBlank { "Request failed ($code)" }
    } catch (_: Throwable) {
        body.take(200).ifBlank { "Request failed ($code)" }
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8")

    private fun uploadId(): String = java.util.UUID.randomUUID().toString()

    /** Keep the served extension so the server's tag parser accepts the path. */
    private fun nameForServedImage(given: String, path: String, mime: String): String {
        val extension = when (mime) {
            "image/png" -> ".png"
            "image/jpeg" -> ".jpg"
            "image/gif" -> ".gif"
            "image/webp" -> ".webp"
            else -> null
        } ?: return given
        val base = given.substringBeforeLast('.', given).trim().ifBlank { "pasted image" }
        return base + extension
    }

    private class RawResponse(val code: Int, val text: String, val bytes: ByteArray?)

    /**
     * A direct loopback call that keeps the response as text or bytes. Needed
     * for the two upload endpoints (raw body) and for image downloads, which
     * are not JSON. Requests carry the same bearer session as [BackendClient].
     */
    private fun callRaw(
        method: String,
        path: String,
        body: String? = null,
        extraHeaders: Map<String, String>? = null,
        rawBody: ByteArray? = null,
        contentType: String? = null,
    ): RawResponse? {
        fun selectedRoute(): String? = RemoteComputerLink.shouldRouteToActiveBrain(context, method, path)
        fun requireExpectedRoute(id: String?) {
            check(expectedChatWorkspace == null || expectedChatWorkspace == (id?.let { "mac:$it" } ?: "local")) {
                "Workspace changed. Reopen the attachment picker."
            }
        }
        val route = selectedRoute()
        requireExpectedRoute(route)
        route?.let { activeId ->
            return try {
                val payload = rawBody ?: body?.toByteArray(Charsets.UTF_8)
                val reply = RemoteComputerLink.proxyRawBytes(
                    context = context,
                    id = activeId,
                    method = method,
                    path = path,
                    rawBody = payload,
                    contentType = contentType ?: if (payload != null) "application/json" else null,
                    accept = "*/*",
                    timeoutMs = READ_TIMEOUT_MS,
                )
                RawResponse(reply.code, reply.text, reply.bytes)
            } catch (t: Throwable) {
                android.util.Log.w("OMBChatAttach", "proxy callRaw $method failed: ${t.javaClass.simpleName}")
                null
            }
        }
        var token = try {
            BackendClient.ensureToken(context)
        } catch (t: Throwable) {
            android.util.Log.w("OMBChatAttach", "ensureToken failed: ${t.javaClass.simpleName}")
            return null
        }
        repeat(2) { attempt ->
            if (expectedChatWorkspace != null) requireExpectedRoute(selectedRoute())
            val open = (URL(BackendClient.BASE + path).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 8_000
                readTimeout = READ_TIMEOUT_MS
                useCaches = false
                setRequestProperty("authorization", "Bearer $token")
                if (contentType != null) setRequestProperty("content-type", contentType)
                extraHeaders?.forEach { (key, value) -> setRequestProperty(key, value) }
            }
            try {
                if (rawBody != null || body != null) {
                    open.doOutput = true
                    val payload = rawBody ?: body.orEmpty().toByteArray(Charsets.UTF_8)
                    open.setFixedLengthStreamingMode(payload.size)
                    open.outputStream.use { it.write(payload) }
                }
                val code = open.responseCode
                if ((code == 401 || code == 403) && attempt == 0) {
                    android.util.Log.w("OMBChatAttach", "callRaw $method -> $code, refreshing token")
                    token = try {
                        BackendClient.ensureToken(context, force = true)
                    } catch (t: Throwable) {
                        android.util.Log.w("OMBChatAttach", "token refresh failed: ${t.javaClass.simpleName}")
                        return null
                    }
                    // Retry once with the refreshed session.
                } else {
                    val stream: InputStream = if (code in 200..299) open.inputStream else open.errorStream ?: open.inputStream
                    val bytes = stream?.use { readFully(it) } ?: ByteArray(0)
                    val text = bytes.toString(Charsets.UTF_8)
                    return RawResponse(code, text, bytes)
                }
            } catch (t: Throwable) {
                android.util.Log.w("OMBChatAttach", "callRaw $method failed: ${t.javaClass.simpleName}")
                return null
            } finally {
                try {
                    open.disconnect()
                } catch (_: Throwable) {
                }
            }
        }
        return null
    }

    private fun readFully(stream: InputStream): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (true) {
            val read = stream.read(buffer)
            if (read < 0) break
            out.write(buffer, 0, read)
        }
        return out.toByteArray()
    }

    /**
     * The live event stream, read on its own thread. Frames are plain
     * `data: <json>` blocks; the hello frame's `cursor` is replayed as `since`
     * on reconnect so the server sends the frames missed while offline.
     */
    class Events(
        private val context: Context,
        private val onFrame: (JSONObject) -> Unit,
        private val onConnection: (connected: Boolean, detail: String?) -> Unit,
    ) {
        @Volatile private var closed = false
        @Volatile private var connection: HttpURLConnection? = null
        private val cursorPreferences =
            context.getSharedPreferences("omb_chat_events", Context.MODE_PRIVATE)
        @Volatile private var currentBrainId: String? = RemoteComputerLink.activeComputerId(context)
        private var since: String? = loadCursor(currentBrainId)
        private var thread: Thread? = null

        private fun cursorKey(brainId: String?): String =
            if (brainId.isNullOrBlank()) "cursor" else "cursor_mac_$brainId"

        private fun loadCursor(brainId: String?): String? =
            cursorPreferences.getString(cursorKey(brainId), null)

        private fun saveCursor(brainId: String?, value: String) {
            since = value
            cursorPreferences.edit().putString(cursorKey(brainId), value).apply()
        }

        fun start() {
            if (thread != null) return
            RemoteComputerLink.setActiveBrainListener { nextId ->
                currentBrainId = nextId
                since = loadCursor(nextId)
                try {
                    connection?.disconnect()
                } catch (_: Throwable) {
                }
            }
            thread = Thread({ runLoop() }, "omb-chat-events").apply {
                isDaemon = true
                start()
            }
        }

        fun stop() {
            closed = true
            RemoteComputerLink.setActiveBrainListener(null)
            // readLine() blocks on the live socket; disconnecting is what unblocks it.
            try {
                connection?.disconnect()
            } catch (_: Throwable) {
            }
            connection = null
            thread?.interrupt()
            thread = null
        }

        private fun runLoop() {
            var attempt = 0
            while (!closed) {
                val connected = try {
                    readStream()
                } catch (_: InterruptedException) {
                    break
                } catch (_: Throwable) {
                    false
                }
                if (closed) break
                attempt += 1
                onConnection(false, if (attempt <= 2) CONN_RECONNECTING else CONN_OFFLINE)
                try {
                    Thread.sleep(minOf(4000L, 500L * attempt))
                } catch (_: InterruptedException) {
                    break
                }
            }
            if (!closed) onConnection(false, CONN_OFFLINE)
        }

        /** @return true when the server accepted the stream (even if it then ended). */
        private fun readStream(): Boolean {
            val brainId = RemoteComputerLink.activeComputerId(context)
            currentBrainId = brainId
            since = loadCursor(brainId)
            val query = StringBuilder("/api/events?frames=thread&screens=off&window=1")
            since?.let { query.append("&since=").append(URLEncoder.encode(it, "UTF-8")) }
            val open: HttpURLConnection
            if (brainId != null) {
                open = RemoteComputerLink.openActiveEventConnection(context, brainId, query.toString()) ?: return false
                connection = open
            } else {
                val token = BackendClient.ensureToken(context)
                open = (URL(BackendClient.BASE + query).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 8_000
                    readTimeout = 0
                    useCaches = false
                    setRequestProperty("accept", "text/event-stream")
                    setRequestProperty("authorization", "Bearer $token")
                }
                connection = open
            }
            try {
                val code = open.responseCode
                if (code == 401 || code == 403) {
                    // The session was revoked from Settings -> Devices; pair again.
                    if (brainId == null) BackendClient.ensureToken(context, force = true)
                    return false
                }
                if (code !in 200..299) return false
                onConnection(true, if (brainId != null) "mac:$brainId" else null)
                val reader = BufferedReader(InputStreamReader(open.inputStream, Charsets.UTF_8))
                val data = StringBuilder()
                while (!closed) {
                    val line = reader.readLine() ?: break
                    when {
                        line.startsWith("data:") -> {
                            if (data.isNotEmpty()) data.append('\n')
                            data.append(line.removePrefix("data:").trimStart())
                        }
                        line.isBlank() -> {
                            if (data.isNotEmpty()) {
                                dispatch(data.toString())
                                data.setLength(0)
                            }
                        }
                        else -> Unit // comments (`: keepalive`) and retry lines
                    }
                }
                return true
            } finally {
                if (connection === open) connection = null
                try {
                    open.disconnect()
                } catch (_: Throwable) {
                }
            }
        }

        private fun dispatch(raw: String) {
            val frame = try {
                JSONObject(raw)
            } catch (_: Throwable) {
                return
            }
            when (frame.optString("kind")) {
                "hello" -> {
                    frame.optString("cursor").takeIf { it.isNotBlank() }?.let {
                        saveCursor(currentBrainId, it)
                    }
                }
                "ping" -> return
                else -> {
                    val sequence = frame.optLong("seq", 0L)
                    val server = since?.substringBeforeLast(':')
                    if (sequence > 0 && !server.isNullOrBlank()) {
                        saveCursor(currentBrainId, "$server:$sequence")
                    }
                }
            }
            try {
                onFrame(frame)
            } catch (_: Throwable) {
                // One malformed frame must not tear the live connection down.
            }
        }
    }

    companion object {
        private const val READ_TIMEOUT_MS = 20_000

        /** Connection tokens the pages map to localized strings. */
        const val CONN_RECONNECTING = "reconnecting"
        const val CONN_OFFLINE = "offline"
    }
}
