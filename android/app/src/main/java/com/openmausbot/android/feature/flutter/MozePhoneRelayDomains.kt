package com.openmausbot.android.feature.flutter

import android.app.AlertDialog
import android.content.Context
import com.openmausbot.android.BackendClient
import com.openmausbot.android.PhoneWorkspaceShare
import com.openmausbot.android.core.state.models.BotSummary
import com.openmausbot.android.core.state.models.ThreadSummary
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.PhoneSnapshotRows
import com.openmausbot.android.PhoneReadReceipt
import com.openmausbot.android.PhoneRelayRequest
import com.openmausbot.android.feature.chat.ChatApi
import com.openmausbot.android.feature.chat.ChatBot
import com.openmausbot.android.feature.chat.ChatCard
import com.openmausbot.android.feature.chat.ChatThread
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume
import org.json.JSONArray
import org.json.JSONObject
import java.util.Base64

/** Purpose-built relay operations against the local runtime. The peer cannot
 * choose the workspace, authorize an operation, or supply a backend route. */
internal class MozePhoneRelayDomains(
    private val activity: Context,
    grantId: String? = null,
    epoch: (() -> Long)? = null,
) {
    // The foreground one-shot dispatcher and legacy 502 connections never get
    // a feed. A durable service session closes it on network/scope changes.
    private val progress = grantId?.let {
        PhoneProgressFeed(it, BackendClient.BASE,
            { requireNotNull(BackendClient.storedToken(activity)) }, requireNotNull(epoch), { raw ->
                val frame = JSONObject(raw)
                val kind = frame.opt("kind") as? String ?: ""
                val source = when (kind) {
                    "runtime" -> frame.optJSONObject("event")
                    "message", "message.patch" -> frame.optJSONObject("message")
                    else -> null
                }
                PhoneRuntimeFrame(kind, (frame.opt("seq") as? Number)?.toLong() ?: 0L,
                    frame.opt("cursor") as? String ?: "", frame.opt("resumed") == true,
                    (if (kind == "runtime") source?.opt("threadId") else frame.opt("threadId")) as? String ?: "",
                    { name -> source?.opt(name)?.takeUnless { value -> value === JSONObject.NULL } })
            })
    }

    fun close() { progress?.close() }

    // Called before fetching the fresh visibleRows used for this response.
    // A waiting cursor has no read authority; grant + row are verified after it.
    fun awaitProgressChange(body: Map<String, Any?>) {
        requireNotNull(progress).awaitChange(
            body.getValue("botId") as String, body.getValue("threadId") as String,
            body.getValue("cursor") as String,
        )
    }

    private val id = Regex("[A-Za-z0-9_-]{1,120}")
    private val digest = Regex("[a-f0-9]{64}")
    private val api get() = ChatApi(activity, "local")
    private val prefs get() = activity.getSharedPreferences("flutter-chat-drafts-v2", Context.MODE_PRIVATE)
    private val legacyPrefs get() = activity.getSharedPreferences("flutter-chat-drafts", Context.MODE_PRIVATE)
    private fun key(bot: String, thread: String) =
        listOf("local", bot, "", thread).joinToString("") { "${it.length}#$it" }
    private fun draft(bot: String, thread: String) = prefs.getString(key(bot,thread), null)
        ?: legacyPrefs.getString("$bot::$thread", null).orEmpty()

    companion object {
        private val anchorId = Regex("[A-Za-z0-9_-]{1,120}")
        private fun anchorKey(bot: String, thread: String) = "$bot:$thread"
        // The frozen phone server's /read would clear a newer concurrent reply. Use
        // a local, exact-version presentation receipt instead of mutating its cursor.
        private fun readMarks(context: Context) = context.getSharedPreferences(
            "moze_phone_exact_read_v1", Context.MODE_PRIVATE)

        private fun markShown(context: Context, bot: String, thread: String, stamp: Long, mark: String) {
            if (stamp <= 0) return
            val prefs = readMarks(context)
            val edit = prefs.edit()
            prefs.all.entries.sortedByDescending {
                (it.value as? String)?.substringAfterLast(':')?.toLongOrNull() ?: 0L
            }.drop(127).forEach { edit.remove(it.key) }
            edit.putString(anchorKey(bot,thread), "$stamp:$mark:" + System.currentTimeMillis()).apply()
        }

        fun effectiveUnread(context: Context, bot: String, thread: String, stamp: Long,
                            unread: Boolean, busy: Boolean, held: Boolean): Boolean {
            if (!unread && !held) return false
            return PhoneReadReceipt.unread(unread, held, busy, stamp,
                readMarks(context).getString(anchorKey(bot,thread), null),
                readAnchor(context, bot, thread), System.currentTimeMillis())
        }

        fun effectiveUnread(context: Context, thread: ThreadSummary) = effectiveUnread(
            context, thread.botId, thread.threadId, thread.updatedAt, thread.unread, thread.busy, thread.heldUnread)

        fun effectiveBotUnread(context: Context, bot: BotSummary): Boolean {
            if (!bot.unread || bot.threads.none { it.unread }) return bot.unread
            return bot.threads.any { effectiveUnread(context, it) }
        }

        fun readAnchor(context: Context, bot: String, thread: String): String? {
            if (!anchorId.matches(bot) || !anchorId.matches(thread)) return null
            val now = System.currentTimeMillis()
            val data = context.getSharedPreferences("moze_phone_read_anchor", Context.MODE_PRIVATE)
                .getString(anchorKey(bot, thread), null)?.split(':', limit = 2) ?: return null
            if (data.size != 2 || !anchorId.matches(data[0])) return null
            val at = data[1].toLongOrNull() ?: return null
            return data[0].takeIf { now - at in 0L..86_400_000L }
        }
        fun saveAnchor(context: Context, bot: String, thread: String, messageId: String) {
            require(anchorId.matches(bot) && anchorId.matches(thread) && anchorId.matches(messageId))
            val prefs = context.getSharedPreferences("moze_phone_read_anchor", Context.MODE_PRIVATE)
            val key = anchorKey(bot, thread)
            val now = System.currentTimeMillis()
            val editor = prefs.edit()
            val retained = prefs.all.entries.sortedByDescending {
                (it.value as? String)?.substringAfterLast(':')?.toLongOrNull() ?: Long.MIN_VALUE
            }
            retained.drop(127).forEach { editor.remove(it.key) }
            editor.putString(key, "$messageId:$now").apply()
        }
    }

    private fun attachmentRefs(bot: String, thread: String) =
        prefs.getString("attachments:" + key(bot, thread), null)
            ?: legacyPrefs.getString("attachments:$bot::$thread", "[]").orEmpty()

    private fun projection(
        selected: Map<String, Any>, bot: String, thread: String, beforeSend: Boolean = false,
    ): PhoneChatProgress {
        require(id.matches(bot) && id.matches(thread) && selected["kind"] == "thread" &&
            selected["botId"] == bot && selected["id"] == thread)
        return requireNotNull(progress).track(bot, thread, selected["busy"] == true, beforeSend,
            (selected["turnStartedAt"] as? Number)?.toLong())
    }

    private fun revision(
        state: PhoneChatProgress, selected: Map<String, Any>, draft: String, refs: String,
        anchor: String? = readAnchor(activity, state.bot, state.thread),
    ): String {
        require(draft.toByteArray().size <= 8192 && refs.length <= 262_144)
        return state.revision(selected["updatedAt"] as Long, selected["title"] as String, draft, refs, anchor)
    }

    private fun stream(
        kind: String, body: Map<String, Any?>, selected: Map<String, Any>, gate: () -> Unit,
    ): Map<String, Any?> {
        val bot = body.getValue("botId") as String
        val thread = body.getValue("threadId") as String
        val state = projection(selected, bot, thread)
        gate()
        if (kind == "chat.stop") {
            check(selected["busy"] == true)
            val turn = state.interruptId(body.getValue("runId") as String)
            // Never call interrupt(thread, null). The runtime atomically checks
            // the served turn, so a late second click cannot target the next one.
            gate()
            val result = api.interrupt(bot, thread, turn)
            gate()
            check(result.opt("ok") == true && result.isNull("error") &&
                (result.isNull("outcome") || result.opt("outcome") == "already-stopped"))
            return mapOf("accepted" to true)
        }
        val cursor = body.getValue("cursor") as String
        val revision = revision(state, selected, draft(bot, thread), attachmentRefs(bot, thread))
        val response = state.snapshot(cursor, revision, selected["busy"] == true)
        gate()
        return response
    }

    private fun verifyThread(botId: String, threadId: String): Pair<ChatBot, ChatThread> {
        require(id.matches(botId) && id.matches(threadId))
        val bot = requireNotNull(api.bot(botId)).also { check(it.id == botId) }
        val thread = requireNotNull(bot.threads.singleOrNull { it.threadId == threadId && !it.archived })
        return bot to thread
    }

    private fun validText(body: Map<String, Any?>, key: String): String =
        (body[key] as? String ?: error("missing $key")).also {
            require(it.toByteArray(Charsets.UTF_8).size <= 8192 && '\u0000' !in it)
        }

    private fun sharedTitle(value: String?, alternative: String = "Notification"): String =
        PhoneSnapshotRows.label(value) ?: alternative

    private fun plain(value: String?, limit: Int) = value.orEmpty().take(limit)
        .replace(Regex("[\\p{Cc}\\p{Cf}&&[^\\r\\n\\t]]"), "")

    private suspend fun confirmApproval(card: ChatCard, decision: String, gate: () -> Unit): Boolean =
        withContext(Dispatchers.Main.immediate) {
            gate()
            val detail = listOfNotNull(card.tool, card.subtitle, card.detail, card.commandAllowlistCommand)
                .filter(String::isNotBlank).distinct().joinToString("\n\n")
            // Approval must be based on the server's full action, not a remote label.
            val reviewText = card.title.orEmpty() + "\n\n" + detail
            if (decision == "allow" && (detail.isBlank() || reviewText.length > 4600)) return@withContext false
            val activity = this@MozePhoneRelayDomains.activity as? FlutterHomeActivity ?: return@withContext false
            check(activity.hasWindowFocus())
            kotlinx.coroutines.withTimeoutOrNull(52_000L) {
              suspendCancellableCoroutine<Boolean> { continuation ->
                val dialog = AlertDialog.Builder(activity)
                    .setTitle(if (decision == "allow") "Approve this action once?" else "Deny this action?")
                    .setMessage(reviewText.take(4600))
                    .setPositiveButton(if (decision == "allow") "Approve once" else "Deny") { window, _ ->
                        val focused = (window as? AlertDialog)?.window?.decorView?.hasWindowFocus() == true
                        if (continuation.isActive) continuation.resume(focused && runCatching(gate).isSuccess)
                    }
                    .setNegativeButton(android.R.string.cancel) { _, _ ->
                        if (continuation.isActive) continuation.resume(false)
                    }
                    .create()
                val life = androidx.lifecycle.LifecycleEventObserver { _, signal ->
                    if (signal == androidx.lifecycle.Lifecycle.Event.ON_PAUSE && dialog.isShowing) dialog.dismiss()
                }
                activity.lifecycle.addObserver(life)
                dialog.setOnDismissListener {
                    activity.lifecycle.removeObserver(life)
                    if (continuation.isActive) continuation.resume(false)
                }
                dialog.show()
                var acquiredFocus = false
                dialog.window?.decorView?.viewTreeObserver?.addOnWindowFocusChangeListener { focused ->
                    if (focused) acquiredFocus = true
                    else if (acquiredFocus && dialog.isShowing) dialog.dismiss()
                }
                continuation.invokeOnCancellation { activity.runOnUiThread { dialog.dismiss() } }
              }
            } ?: false
        }

    suspend fun execute(
        kind: String, body: Map<String, Any?>, relayId: String, gate: () -> Unit,
        selected: Map<String, Any>? = null,
    ): Map<String, Any?> =
        withContext(Dispatchers.IO) {
            gate()
            when (kind) {
                "chat.progress", "chat.stop" -> stream(kind, body, requireNotNull(selected), gate)
                "search.read" -> PhoneContentSearch.execute(activity, body.getValue("query") as String, gate)
                "chat.read", "chat.draft", "chat.send", "chat.anchor", "chat.attach", "notice.decide" -> {
                    val botId = body["botId"] as? String ?: error("bot")
                    val threadId = body["threadId"] as? String ?: error("thread")
                    val (_, thread) = verifyThread(botId, threadId)
                    gate()
                    when (kind) {
                        "chat.read" -> {
                            val rawDraft = draft(botId, threadId)
                            require(rawDraft.toByteArray().size <= 8192)
                            val refsText = attachmentRefs(botId, threadId)
                            val stream = if (progress != null) projection(requireNotNull(selected), botId, threadId) else null
                            val attachmentNames = JSONArray(refsText).let { refs ->
                                (0 until minOf(32, refs.length())).map { index ->
                                    val name = refs.optJSONObject(index)?.optString("name").orEmpty()
                                    name.takeIf { it.length in 1..180 && it == it.trim() &&
                                        it != "." && it != ".." && !Regex("[\\\\/\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]").containsMatchIn(it)
                                    } ?: "Attachment"
                                }
                            }
                            // Keep the same authorized recent window and filtering. Prefer
                            // whole recent replies over older rows if the wire budget fills.
                            val rows = api.threadPage(threadId, limit = 32).messages.asReversed().asSequence().mapNotNull { item ->
                                val role = PhoneRelayChatProjection.role(item.id, item.kind, item.role,
                                    item.card != null, item.tool != null) ?: return@mapNotNull null
                                if (item.text.isBlank()) return@mapNotNull null
                                val text = if (stream != null && role == "assistant")
                                    PhoneChatProgress.publicPrefix(item.text)
                                else plain(item.text, 8192).dropLastWhile { it.isHighSurrogate() }
                                if (text.isBlank()) return@mapNotNull null
                                mapOf("id" to item.id, "role" to role, "text" to text)
                            }.let { recent ->
                                // Android transmits JSON, not just payload bytes: include
                                // escaping and leave room for the rest of the envelope.
                                var remaining = PhoneRelayRequest.MAX_WIRE - 192 * 1024
                                recent.takeWhile { row ->
                                    remaining -= JSONObject(row).toString().toByteArray().size + 1
                                    remaining >= 0
                                }.toList().asReversed()
                            }
                            gate()
                            val bookmark = readAnchor(activity, botId, threadId)
                            val result = mutableMapOf<String, Any?>(
                                  "title" to sharedTitle(thread.title, "Conversation"), "messages" to rows, "draft" to rawDraft,
                                  "attachmentNames" to attachmentNames,
                                  "anchor" to (bookmark ?: thread.lastReadMessageId)
                                      ?.takeIf { anchor -> rows.any { it["id"] == anchor } })
                            if (stream != null) result["revision"] =
                                revision(stream, requireNotNull(selected), rawDraft, refsText, bookmark)
                            result
                        }
                        "chat.draft" -> {
                            val text = validText(body, "text")
                            val expected = validText(body, "expectedDraft")
                            withContext(Dispatchers.Main.immediate) {
                                gate()
                                val actual = draft(botId, threadId)
                                check(actual == text || expected == actual) { "Draft changed" }
                                if (actual != text) prefs.edit().putString(key(botId,threadId), text).apply()
                            }
                            mapOf("saved" to true)
                        }
                        "chat.anchor" -> {
                            val mark = body["messageId"] as? String ?: error("message")
                            require(id.matches(mark))
                            val messages = api.threadPage(threadId, limit = 80).messages
                            check(messages.any {
                                it.id == mark && PhoneRelayChatProjection.role(it.id, it.kind, it.role,
                                    it.card != null, it.tool != null) != null
                            })
                            // Historic anchors retain their reader position but cannot mark
                            // a newer reply (or an unseen tool card) as read.
                            val newest = messages.lastOrNull()
                            val observedLatest = newest != null && newest.id == mark && newest.text.isNotBlank() &&
                                !thread.busy && thread.unread && thread.updatedAt > 0L &&
                                PhoneRelayChatProjection.role(newest.id, newest.kind, newest.role,
                                    newest.card != null, newest.tool != null) == "assistant"
                            val confirmed = observedLatest && verifyThread(botId, threadId).second.let {
                                !it.busy && it.unread && it.updatedAt == thread.updatedAt
                            }
                            withContext(Dispatchers.Main.immediate) {
                                gate()
                                saveAnchor(activity, botId, threadId, mark)
                                if (confirmed) markShown(activity, botId, threadId, thread.updatedAt, mark)
                            }
                            mapOf("saved" to true)
                        }
                        "chat.attach" -> {
                            val name = body["name"] as? String ?: error("name")
                            val data = body["data"] as? String ?: error("data")
                            require(name.isNotBlank() && name == name.trim() && !name.startsWith(".") &&
                                name.length <= 180 && name.toByteArray().size <= 220 &&
                                name.none { it == '/' || it == '\\' || it.isISOControl() })
                            require(data.length <= 349528)
                            val bytes = Base64.getDecoder().decode(data)
                            require(bytes.size <= 262144 && Base64.getEncoder().encodeToString(bytes) == data)
                            val attachmentKey = "attachments:" + key(botId, threadId)
                            val migrationKey = "attachments:$botId::$threadId"
                            fun readAttachments(): JSONArray = JSONArray(
                                prefs.getString(attachmentKey, null) ?: legacyPrefs.getString(migrationKey, "[]"))
                            check(readAttachments().length() < 32)
                            gate()
                            val imageMime = PhoneRelayImages.mime(name, bytes)
                            val uploaded = if (imageMime != null) api.uploadImage(bytes, imageMime, name)
                                else api.uploadFile(bytes, "application/octet-stream", name)
                            require(uploaded.path.isNotBlank() && uploaded.bytes == bytes.size.toLong())
                            withContext(Dispatchers.Main.immediate) {
                                gate()
                                val existing = readAttachments()
                                check(existing.length() < 32 && (0 until existing.length()).none {
                                    existing.optJSONObject(it)?.optString("id") == relayId
                                })
                                existing.put(JSONObject().put("id", relayId)
                                    .put("kind", if (imageMime != null) "image" else "file")
                                    .put("name", uploaded.name).put("mime", uploaded.mime)
                                    .put("path", uploaded.path).put("size", uploaded.bytes))
                                prefs.edit().putString(attachmentKey, existing.toString()).apply()
                            }
                            mapOf("saved" to true)
                        }
                        "chat.send" -> {
                            val text = validText(body, "text")
                            require(text.isNotBlank())
                            if (progress != null) projection(requireNotNull(selected), botId, threadId, beforeSend = true)
                            gate()
                            val receipt = api.sendFlutterChat(mapOf(
                                "sendWorkspace" to "local", "botId" to botId, "threadId" to threadId,
                                "sendId" to (body["clientId"] as? String ?: relayId), "text" to text))
                            check(receipt["ok"] == true && receipt["threadId"] == threadId)
                            mapOf("accepted" to true)
                        }
                        else -> {
                            val request = body["requestId"] as? String ?: error("request")
                            val decision = body["decision"] as? String ?: error("decision")
                            require(id.matches(request) && decision in setOf("allow","deny"))
                            fun currentCard(): ChatCard = requireNotNull(api.threadPage(threadId, limit = 40).messages
                                .mapNotNull { it.card }.singleOrNull { it.requestId == request && it.isPending && it.requestType == "permission" && it.tool != null })
                            val card = currentCard()
                            val review = body["reviewedSha256"] as? String
                            require(review == card.reviewedSha256 && (review == null || digest.matches(review)))
                            check(confirmApproval(card, decision, gate))
                            gate()
                            val fresh = currentCard()
                            check(fresh.requestId == card.requestId && fresh.tool == card.tool &&
                                fresh.title == card.title && fresh.subtitle == card.subtitle && fresh.detail == card.detail &&
                                fresh.commandAllowlistCommand == card.commandAllowlistCommand &&
                                fresh.reviewedSha256 == card.reviewedSha256)
                            gate()
                            val answer = api.respond(threadId, request, decision,
                                always = false, rememberCommand = false, reviewedSha256 = review)
                            check(PhoneRelayChatProjection.confirmedDecision(decision, answer.opt("ok"), answer.opt("outcome")))
                            mapOf("accepted" to true)
                        }
                    }
                }
                "task.list" -> {
                    val rows = api.fleet().bots.flatMap { bot -> bot.threads.filterNot { it.archived }.map { bot to it } }
                        .filter { (_, t) -> id.matches(t.threadId) }.sortedByDescending { it.second.updatedAt }.take(40)
                        .map { (_, t) -> mapOf("id" to t.threadId, "title" to sharedTitle(t.title, "Task"),
                            "state" to if (t.busy) "running" else "idle") }
                    gate()
                    val schedule = SurfacesApi.routines(activity)
                    val runs = schedule.runs.sortedByDescending { it.stamp }.take(30)
                        .filter { id.matches(it.id) }
                        .map { run -> mapOf(
                            "id" to "run-${run.id}",
                            "title" to sharedTitle(schedule.routine(run.routineId)?.name, "Automation"),
                            "state" to plain(run.status, 80),
                        ) }
                    gate()
                    mapOf("items" to (rows + runs).distinctBy { it["id"] })
                }
                "notice.list" -> {
                    val inbox = SurfacesApi.inboxRows(activity)
                    // Look up only recent, exact, accessible pending approval threads.
                    val approvals = inbox.needsYou.filter { id.matches(it.botId) && id.matches(it.threadId) }
                        .distinctBy { it.botId to it.threadId }.take(8).flatMap { row ->
                            gate()
                            runCatching { verifyThread(row.botId, row.threadId) }.getOrNull()?.let {
                                api.threadPage(row.threadId, limit = 28).messages.mapNotNull { item ->
                                    val card = item.card ?: return@mapNotNull null
                                    val requestId = card.requestId ?: return@mapNotNull null
                                    if (!card.isPending || card.requestType != "permission" || card.tool == null || !id.matches(requestId)) return@mapNotNull null
                                    mapOf("id" to requestId, "botId" to row.botId, "threadId" to row.threadId,
                                        "title" to sharedTitle(card.title ?: card.tool, "Approval"), "state" to "approval",
                                        "reviewedSha256" to card.reviewedSha256)
                                }
                            }.orEmpty()
                        }.distinctBy { Triple(it["botId"], it["threadId"], it["id"]) }.take(20)
                    val activity = inbox.activity.filter { id.matches(it.id) && it.kind != "approval" }.take(20).map {
                        mapOf("id" to it.id, "botId" to it.botId, "threadId" to it.threadId,
                            // SurfacesApi falls back to the first 80 characters of the
                            // notification body when origin.title is absent. Keep the
                            // user's title-only grant even in that representation.
                            "title" to sharedTitle(it.title.takeUnless { title -> title.trim() == it.text.take(80).trim() }),
                            "state" to if (it.unread) "new" else "read")
                    }
                    gate()
                    mapOf("items" to (approvals + activity))
                }
                else -> error("Unsupported phone operation")
            }
        }
}
