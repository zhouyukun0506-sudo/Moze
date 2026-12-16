package com.openmausbot.android.feature.flutter

import com.openmausbot.android.PhoneSnapshotConsent
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * One short-lived, grant-bound projection, never a raw SSE event cache.
 * Public assistant text, closed activity labels, and only a driver-marked
 * Codex summary. Unmarked/private reasoning and tool arguments never enter
 * the projection; their arrival can advance a phase label, not its contents.
 */
internal class PhoneChatProgress(
    private val scope: String,
    val bot: String,
    val thread: String,
    private val clock: () -> Long = { TimeUnit.NANOSECONDS.toMillis(System.nanoTime()) },
) {
    companion object {
        private const val MAX_TEXT = 131_072
        private const val MAX_SUMMARY = 8_192
        private const val MAX_TOOLS = 8
        private const val MAX_LINES = 24
        private const val HEX = "0123456789abcdef"
        private val messageIdPattern = Regex("[a-zA-Z0-9_-]{1,120}")
        private val summaryPrivate = Regex(
            """(?i)(?:\b(?:https?|file|content)://|(?:^|[\s(\u0022=:])(?:~?/|[a-z]:\\)|/(?:users|home|data|sdcard|storage|private|var|tmp)/|[{}]|\\u00|[a-z0-9_-]{32,})"""
        )
        private val controls = Regex("[\\p{Cc}\\p{Cf}&&[^\\r\\n\\t]]")
        private val secret = Regex(
            """(?i)(?:\b(?:authorization|bearer|password|api[_-]?key|access[_-]?token|refresh[_-]?token|cookie|secret)\s*[:= ]+\s*["']?|(?:\bsk-|omb_|ghp_|github_pat_|xox[baprs]-|-----BEGIN [A-Z ]*PRIVATE KEY-----))"""
        )
        private val internal = Regex("""(?i)<\s*(?:think|thinking|analysis|reasoning|openmaus-goal|private)(?:\s|>|$)""")
        internal fun digest(vararg fields: String): String {
            val bytes = PhoneSnapshotConsent.scope(*fields)
            return buildString(64) {
                for (byte in bytes) {
                    val n = byte.toInt() and 255
                    append(HEX[n ushr 4])
                    append(HEX[n and 15])
                }
            }
        }

        // A prefix, never a suffix: dropping the opening fence could expose an
        // incomplete ITUI payload as prose. Never cut across a surrogate pair.
        internal fun publicPrefix(value: String, max: Int = MAX_TEXT): String {
            val text = controls.replace(if (value.length <= max) value else value.take(max), "")
            var end = minOf(
                text.length,
                internal.find(text)?.range?.first ?: text.length,
                secret.find(text)?.range?.first ?: text.length,
            )
            if (end > 0 && text[end - 1].isHighSurrogate()) end--
            val clean = text.substring(0, end)
            if (clean.length <= max / 3) return clean
            val bytes = clean.toByteArray()
            if (bytes.size <= max) return clean
            var count = max
            while (count > 0 && bytes[count].toInt() and 0xc0 == 0x80) count--
            return String(bytes, 0, count, Charsets.UTF_8)
        }

        // A "title" may be a complete shell command or a private path.
        // Do not transport an unrecognized title, argument, target or tool output.
        private fun toolLabel(raw: String?): String = when (raw?.take(80)?.lowercase()) {
            "web", "search_web", "web_search", "websearch", "search", "search_query", "query", "grep", "glob" -> "检索"
            "fetch", "web_fetch", "webfetch", "browse", "browser", "open_url" -> "浏览网页"
            "read", "read_file", "readfile", "cat", "file_read", "list_files", "ls" -> "读取文件"
            "command", "exec", "terminal", "bash", "zsh", "powershell", "execute", "exec_command", "shell", "run_command", "shell_command" -> "执行命令"
            "edit", "apply_patch", "replace", "edit_file", "file_edit" -> "编辑文件"
            "write", "write_file", "file_write" -> "写入文件"
            "image_gen", "generate_image", "image_generation" -> "生成图片"
            "calculator", "calculate" -> "计算"
            else -> "调用工具"
        }
    }

    private data class Step(val name: String, val status: String)
    private data class Last(
        val cursor: String, val run: String, val message: String,
        val text: String, val thinking: String,
    )

    private val lock = ReentrantLock()
    private val wake = lock.newCondition()
    private val tools = linkedMapOf<String, Step>()
    private val lines = ArrayDeque<String>()
    private val seen = linkedSetOf<String>()
    private val retired = linkedSetOf<String>()
    private val output = StringBuilder()
    private val summary = StringBuilder()
    private var summaryIndex = 0
    private var activeTurn = ""
    private var observedBeforeLookup: String? = null
    private var run = ""
    private var message = ""
    private var item = ""
    private var started: Long? = null
    private var knowsPrefix = false
    private var settled = false
    private var version = 0L
    private var last: Last? = null
    private var lastVersion = -1L
    private var closed = false
    private var dirty = true
    private var visible = ""

    init {
        require(scope.isNotBlank() && messageIdPattern.matches(bot) && messageIdPattern.matches(thread))
    }

    fun revision(stamp: Long, title: String, draft: String, attachments: String, anchor: String? = null) =
        digest("revision", scope, bot, thread, stamp.toString(), title, draft, attachments, anchor.orEmpty())

    internal fun hasVerifiedPrefix() = lock.withLock { !closed && knowsPrefix && activeTurn.isNotEmpty() }

    private fun advance() { version++; wake.signalAll() }
    private fun phase(label: String) {
        if (label != lines.lastOrNull()) {
            if (lines.size >= MAX_LINES) {
                lines.removeFirst()
                summaryIndex = (summaryIndex - 1).coerceAtLeast(0)
            }
            lines.addLast(label)
            advance()
        }
    }

    private fun clear() {
        if (activeTurn.isNotEmpty()) {
            if (retired.size >= 32) retired.remove(retired.first())
            retired.add(activeTurn)
        }
        tools.clear(); lines.clear(); output.clear(); summary.clear()
        started = null; activeTurn = ""; run = ""; message = ""; item = ""
        visible = ""; dirty = false; knowsPrefix = false; settled = false
        last = null
        advance()
    }

    fun close() = lock.withLock {
        closed = true
        clear()
        seen.clear(); retired.clear()
    }

    /** Called on a replay gap; never join the tail of an answer onto an unverified prefix. */
    fun gap() = lock.withLock {
        if (!closed) {
            clear(); seen.clear(); retired.clear()
        }
    }

    private fun begin(turn: String, fromStart: Boolean) {
        if (turn != activeTurn) {
            clear()
            activeTurn = turn
            run = digest("turn", scope, bot, thread, turn)
            started = clock()
            phase("手机正在处理")
        }
        if (fromStart) knowsPrefix = true
    }

    private fun step(key: String, name: String, state: String) {
        val prior = tools[key]
        if (prior != null && prior.status != "running") return
        val label = if (name == "调用工具" && prior != null) prior.name else name
        val step = Step(label, state)
        if (prior == step) return
        if (prior == null && tools.size >= MAX_TOOLS) {
            tools.remove(tools.entries.firstOrNull { it.value.status != "running" }?.key ?: tools.keys.first())
        }
        tools[key] = step
        advance()
        phase(when (state) {
            "running" -> "正在" + label
            "done" -> label + "完成"
            else -> label + "失败"
        })
    }

    /** Ignore late events, other bots and duplicate SSE replay frames. */
    fun runtime(read: (String) -> Any?) = lock.withLock {
        if (closed || read("threadId") != thread || (read("botId") != null && read("botId") != bot)) return@withLock
        val type = read("type") as? String ?: return@withLock
        val turn = (read("turnId") as? String).orEmpty()
        if (turn.length > 200 || turn.any { it.isISOControl() } || turn in retired) return@withLock
        val eventId = read("eventId") as? String
        if (!eventId.isNullOrBlank() && eventId.length <= 192) {
            if (!seen.add(eventId)) return@withLock
            if (seen.size > 1024) seen.remove(seen.first())
        }
        if (type == "turn.started" && turn.isNotBlank()) {
            begin(turn, true)
            return@withLock
        }
        if (activeTurn.isNotEmpty() && turn.isNotEmpty() && turn != activeTurn) return@withLock
        if (type == "turn.completed" || type == "session.exited") {
            if (turn == activeTurn || type == "session.exited") clear()
            return@withLock
        }
        if (type !in setOf("content.delta", "item.started", "item.completed", "item.updated",
                "turn.progress", "turn.wait_started", "turn.wait_ended", "request.opened", "request.resolved", "turn.retrying")) return@withLock
        if (activeTurn.isEmpty() && turn.isNotBlank()) begin(turn, false)
        if (activeTurn.isEmpty() || turn != activeTurn) return@withLock
        val itemId = (read("itemId") as? String).orEmpty().take(200)
        when (type) {
            "turn.wait_started" -> phase("正在等待可用资源")
            "request.opened" -> phase("等待手机确认")
            "turn.retrying" -> phase("正在重试")
            "request.resolved", "turn.wait_ended" -> phase("继续处理")
            "content.delta" -> when (read("streamKind")) {
                "reasoning_text" -> {
                    phase("正在思考")
                    // The adapter stamps only item/reasoning/summaryTextDelta.
                    // The event bus also forbids merging across this boundary.
                    if (read("provider") == "codex" && read("publicSummary") == true &&
                        knowsPrefix && summary.length < MAX_SUMMARY) {
                        val delta = read("delta") as? String ?: return@withLock
                        if (delta.isNotEmpty()) {
                            if (summary.isEmpty()) summaryIndex = lines.size
                            summary.append(delta, 0, minOf(MAX_SUMMARY - summary.length, delta.length))
                            advance()
                        }
                    }
                }
                "assistant_text" -> {
                    if (!knowsPrefix) return@withLock
                    val delta = read("delta") as? String ?: return@withLock
                    if (delta.isEmpty()) return@withLock
                    if (settled || (item.isNotEmpty() && itemId.isNotEmpty() && itemId != item)) {
                        output.clear(); message = ""; settled = false
                    }
                    if (itemId.isNotEmpty()) item = itemId
                    if (output.length < MAX_TEXT) {
                        output.append(delta, 0, minOf(delta.length, MAX_TEXT - output.length))
                        dirty = true
                        advance()
                    }
                    phase("正在生成回复")
                }
            }
            "item.started", "item.completed", "item.updated", "turn.progress" -> {
                val itemType = read("itemType")
                if (itemType == "assistant_text" && type == "item.completed") {
                    val answer = read("text") as? String ?: return@withLock
                    output.clear(); output.append(answer, 0, minOf(answer.length, MAX_TEXT))
                    item = itemId; knowsPrefix = true; settled = true; dirty = true
                    advance()
                } else if (itemType == "reasoning") {
                    phase("正在思考")
                } else if (type == "turn.progress" || itemType == "tool") {
                    val source = when (type) {
                        "turn.progress" -> (read("activity") as? String)?.takeUnless { it == "tool" } ?: read("tool") as? String
                        else -> read("title") as? String
                    }
                    val label = toolLabel(source)
                    if (itemId.isEmpty()) {
                        if (type != "item.completed" && label != "调用工具") phase("正在" + label)
                        return@withLock
                    }
                    val key = digest("tool", run, itemId)
                    val status = if (type != "item.completed") "running" else if (read("ok") == true) "done" else "error"
                    step(key, label, status)
                }
            }
        }
        Unit
    }

    fun saved(owner: String, turn: String, itemId: String, id: String, role: String, kind: String) = lock.withLock {
        if (!closed && owner == thread && activeTurn.isNotEmpty() && turn == activeTurn &&
            (itemId.isEmpty() || itemId == item) && (role == "assistant" || role == "bot") &&
            kind == "text" && messageIdPattern.matches(id) && settled && id != message) {
            message = id; advance()
        }
    }

    /** Return the local runtime id only to a fresh, matching stop inside this session. */
    fun interruptId(handle: String): String = lock.withLock {
        check(!closed && run.isNotEmpty() && run == handle && activeTurn.isNotEmpty())
        activeTurn
    }

    private fun summaryText(): String {
        val phases = lines.joinToString("\n")
        if (summary.isEmpty()) return phases
        // Redact the cumulative prefix, not each delta independently: a split
        // token, secret, or local path must never reveal its suffix.
        val safe = publicPrefix(summary.toString(), MAX_SUMMARY - phases.toByteArray().size - 1)
        val end = summaryPrivate.find(safe)?.range?.first ?: safe.length
        if (end == 0) return phases
        // Keep later tool/body phases after the public summary so the first
        // assistant delta is still an append, not a complete replacement.
        return lines.toMutableList().apply { add(summaryIndex, safe.substring(0, end)) }.joinToString("\n")
    }

    private fun waitForEvent(waitMs: Long) {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(minOf(220L, waitMs))
        val at = version
        while (!closed && at == version) {
            val left = deadline - System.nanoTime()
            if (left <= 0) break
            wake.awaitNanos(left)
        }
        check(!closed)
    }

    /** Hold only an unchanged active cursor. No state is returned until the
     * caller performs its fresh post-wait credential and visibility checks. */
    fun awaitChange(cursor: String) = lock.withLock {
        if (!closed && started != null && cursor.isNotEmpty() && last?.cursor == cursor &&
            version == lastVersion) waitForEvent(220)
        observedBeforeLookup = activeTurn
    }

    fun snapshot(cursor: String, revision: String, busy: Boolean, waitMs: Long = 0): Map<String, Any> = lock.withLock {
        check(!closed)
        // An authenticated SSE turn can start/finish while visibleRows is in
        // flight. Do not retire a just-started turn or blank a settled answer
        // with a superseded busy flag from that one request.
        val newerTurn = observedBeforeLookup?.let { it != activeTurn } == true
        observedBeforeLookup = null
        if (!newerTurn && !busy && started != null) clear()
        if (!newerTurn && busy && started == null) {
            started = clock()
            phase("手机正在处理")
        }
        fun signature() = digest("progress", scope, bot, thread, version.toString(), revision, run)
        var next = signature()
        if (waitMs > 0 && busy && cursor == next) {
            waitForEvent(waitMs)
            next = signature()
        }
        val changed = cursor != next
        val active = started != null
        val answer = linkedMapOf<String, Any>(
            "cursor" to next, "changed" to changed, "revision" to revision,
            "busy" to active, "runId" to run, "messageId" to message,
            "elapsedMs" to (started?.let { (clock() - it).coerceIn(0L, 2_592_000_000L) } ?: 0L),
            "thinking" to "", "tools" to emptyList<Any>(), "text" to "",
        )
        if (changed) {
            if (dirty) {
                visible = publicPrefix(output.toString())
                dirty = false
            }
            val summary = summaryText()
            val prior = last
            if (prior != null && prior.cursor == cursor && run.isNotEmpty() && prior.run == run &&
                (prior.message.isEmpty() || prior.message == message) &&
                visible.startsWith(prior.text) && summary.startsWith(prior.thinking)) {
                answer["append"] = true
                answer["baseCursor"] = cursor
                answer["text"] = visible.substring(prior.text.length)
                answer["thinking"] = summary.substring(prior.thinking.length)
            } else {
                answer["text"] = visible
                answer["thinking"] = summary
            }
            answer["tools"] = tools.map { (id, step) ->
                mapOf("id" to id, "name" to step.name, "status" to step.status)
            }
            last = Last(next, run, message, visible, summary)
            lastVersion = version
        }
        answer
    }
}
