package com.openmausbot.android.feature.cli

import android.content.Context
import com.openmausbot.android.AppEnv
import com.openmausbot.android.WorkspaceStore
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.util.ArrayDeque
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock

/** At most four independent PTYs per Flutter host. Popping a route only detaches the view. */
internal class InteractiveShell(context: Context) {
    private val app = context.applicationContext
    private val env = AppEnv(app)

    private class Session(val process: Process) {
        companion object {
            const val MIRROR_BYTES = 8192
            const val MAX_PENDING_CHUNKS = 16
            const val MAX_PENDING_BYTES = 256 * 1024
        }
        val id = UUID.randomUUID().toString()
        val sink = DataOutputStream(process.outputStream)
        val cursor = PtyReadCursor()
        private val lock = ReentrantLock()
        private val changed = lock.newCondition()
        private val pending = ArrayDeque<ByteArray>()
        private var pendingBytes = 0
        private val mirror = ByteArray(MIRROR_BYTES)
        private var end = 0
        private var count = 0
        @Volatile var eof = false

        /**
         * Called only by the PTY output thread. Memory stays bounded and this
         * never waits for a reader: a background tab nobody polls drops its
         * oldest undelivered chunks instead of filling the PTY pipe, while the
         * screen mirror keeps the newest bytes for relay snapshots.
         */
        fun publish(chunk: ByteArray, alive: () -> Boolean) {
            lock.lock()
            try {
                if (!alive()) return
                for (value in chunk) {
                    mirror[end] = value
                    end = (end + 1) % mirror.size
                    if (count < mirror.size) count++
                }
                pending.addLast(chunk)
                pendingBytes += chunk.size
                while (pending.size > MAX_PENDING_CHUNKS || pendingBytes > MAX_PENDING_BYTES) {
                    val oldest = pending.pollFirst() ?: break
                    pendingBytes -= oldest.size
                }
                changed.signalAll()
            } finally {
                lock.unlock()
            }
        }

        /** Waits for the next unacknowledged chunk; empty means EOF or session gone. */
        fun awaitChunk(alive: () -> Boolean): ByteArray {
            lock.lock()
            try {
                while (true) {
                    if (!alive()) return byteArrayOf()
                    val next = pending.pollFirst()
                    if (next != null) {
                        pendingBytes -= next.size
                        return next
                    }
                    if (eof) return byteArrayOf()
                    try {
                        changed.await(200, TimeUnit.MILLISECONDS)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        return byteArrayOf()
                    }
                }
            } finally {
                lock.unlock()
            }
        }

        fun finish() {
            lock.lock()
            try {
                eof = true
                changed.signalAll()
            } finally {
                lock.unlock()
            }
        }

        fun copyMirror(): ByteArray {
            lock.lock()
            try {
                return ByteArray(count) { offset ->
                    mirror[(mirror.size + end - count + offset) % mirror.size]
                }
            } finally {
                lock.unlock()
            }
        }

        fun clear() {
            lock.lock()
            try {
                mirror.fill(0)
                end = 0
                count = 0
                pending.clear()
                pendingBytes = 0
                changed.signalAll()
            } finally {
                lock.unlock()
            }
        }

        // A blocked installer in another tab must never stall this shell.
        val writer = ThreadPoolExecutor(
            1, 1, 15L, TimeUnit.SECONDS, ArrayBlockingQueue(64),
            java.util.concurrent.ThreadFactory { runnable ->
                Thread(runnable, "moze-pty-input").apply { isDaemon = true }
            }
        ).apply { allowCoreThreadTimeOut(true) }
    }
    private val sessions = ConcurrentHashMap<String, Session>()
    @Volatile private var disposed = false

    @Synchronized fun start(path: String, columns: Int, rows: Int): String {
        check(!disposed) { "The terminal window was closed." }
        check(sessions.size < 4) { "Close a terminal tab before opening another." }
        val cwd = if (path.isBlank()) WorkspaceStore(app).active().dir else File(path)
        require(cwd.isDirectory && (CliCore.isWithin(env.filesDir, cwd) || CliCore.isWithin(env.tmpDir, cwd))) {
            "Working directory is outside Moze."
        }
        check(File(env.binDir,"npm").canExecute() && File(env.appDir,"npm/moze-npm.cjs").isFile) {
            "Moze is preparing npm. Reopen the terminal after startup."
        }
        val proc = ProcessBuilder(File(env.nativeLibDir,"libmozepty.so").absolutePath,
            columns.coerceIn(10,500).toString(), rows.coerceIn(2,300).toString())
            .directory(cwd)
            .redirectErrorStream(true)
            .apply {
                environment().putAll(env.environment(forTerminal = true))
                environment().putAll(mapOf("TERM" to "xterm-256color", "COLORTERM" to "truecolor",
                    "LANG" to "en_US.UTF-8", "ENV" to File(env.appDir, "npm/terminal.rc").absolutePath, "OMB_TERMINAL" to "1"))
                environment().remove("HISTFILE")
            }.start()
        val session = Session(proc)
        sessions[session.id] = session
        Thread({
            val scratch = ByteArray(32768)
            try {
                while (sessions[session.id] === session) {
                    val length = proc.inputStream.read(scratch)
                    if (length <= 0) break
                    session.publish(scratch.copyOf(length)) { sessions[session.id] === session }
                }
            } catch (_: IOException) {
                // EOF or explicit stop.
            } finally {
                session.finish()
            }
        }, "moze-pty-output").apply { isDaemon = true; start() }
        return session.id
    }

    fun canResume(id: String): Boolean = !disposed && sessions.containsKey(id)

    fun read(id: String, sequence: Long? = null): ByteArray {
        val session = sessions[id] ?: return byteArrayOf()
        val chunk = session.cursor.read(sequence) {
            session.awaitChunk { sessions[id] === session }
        }
        if (chunk.isEmpty() && session.eof && sessions[id] === session) stop(id)
        return if (sessions[id] === session) chunk else byteArrayOf()
    }

    fun input(id: String, data: ByteArray?, columns: Int, rows: Int) =
        enqueue(id, data, columns, rows, null)

    private fun enqueue(id: String, data: ByteArray?, columns: Int, rows: Int, gate: (() -> Unit)?, completion: java.util.concurrent.CompletableFuture<Boolean>? = null) {
        val s = sessions[id] ?: throw IllegalStateException("This terminal has closed.")
        require(data == null || data.size <= 262144)
        s.writer.execute {
            if (s !== sessions[id] || (gate != null && runCatching(gate).isFailure)) {
                completion?.complete(false)
                return@execute
            }
            try {
                with(s.sink) {
                    if (data == null) {
                        writeByte(1)
                        writeShort(columns.coerceIn(10,500))
                        writeShort(rows.coerceIn(2,300))
                    } else {
                        var offset = 0
                        while (offset < data.size) {
                            if (gate != null && runCatching(gate).isFailure) {
                                flush() // Do not leave a partial framed record.
                                completion?.complete(false)
                                return@execute
                            }
                            val size = minOf(4096, data.size - offset)
                            writeByte(0)
                            writeInt(size)
                            write(data,offset,size)
                            offset += size
                        }
                    }
                    flush()
                }
                completion?.complete(true)
            } catch (_: IOException) {
                completion?.complete(false)
                stop(id)
            }
        }
    }

    /** A bounded display copy, never a session creator or a competing reader. */
    fun relaySnapshot(id: String?): Map<String, Any?> {
        val rows = sessions.entries.filter { !it.value.eof }.sortedBy { it.key }
            .mapIndexed { index, entry -> mapOf("id" to entry.key, "label" to "PTY ${index + 1}") }
        if (id == null) return mapOf("sessions" to rows)
        val current = sessions[id]
        if (current == null || current.eof) return mapOf("sessions" to rows, "text" to "")
        val text = String(current.copyMirror(), Charsets.UTF_8)
            .replace(Regex("""\u001B\][^\u0007]*(?:\u0007|$)"""), "")
            .replace(Regex("""\u001B\[[0-?]*[ -/]*[@-~]"""), "")
            .replace(Regex("""[\p{Cc}\p{Cf}&&[^\r\n\t]]"""), "")
        return mapOf("sessions" to rows, "text" to text)
    }

    fun relayInput(id: String, text: String, gate: () -> Unit): Boolean {
        val bytes = text.toByteArray(Charsets.UTF_8)
        require(bytes.isNotEmpty() && bytes.size <= 8192 &&
            text.none { it < ' ' && it != '\n' && it != '\r' && it != '\t' })
        val completion = java.util.concurrent.CompletableFuture<Boolean>()
        enqueue(id, bytes, 48, 24, gate, completion)
        // A timeout is an uncertain result, without automatic retransmission.
        return completion.get(3, TimeUnit.SECONDS)
    }

    fun stop(id: String) {
        val s = sessions.remove(id) ?: return
        s.clear()
        s.writer.shutdownNow()
        Thread({
            // Process.destroy closes the streams too. Do not block the UI on a
            // pending pipe write. Let the normal EOF path signal foreground jobs.
            Thread({ runCatching { s.sink.close() } }, "moze-pty-eof").apply { isDaemon = true; start() }
            if (!s.process.waitFor(1200, TimeUnit.MILLISECONDS)) s.process.destroyForcibly()
            runCatching { s.process.inputStream.close() }
        }, "moze-pty-close").apply { isDaemon = true; start() }
    }

    @Synchronized fun dispose() {
        disposed = true
        sessions.keys.toList().forEach(::stop)
    }
}


/**
 * One unacknowledged chunk (at most the 32 KiB produced above) per tab.
 * n + 1 acknowledges n; a retry of n must replay the exact same bytes, even
 * when a split UTF-8 codepoint or ANSI escape is in flight. No input replay.
 */
internal class PtyReadCursor {
    private var index = -1L
    private var pending: ByteArray? = null
    private var legacy = false

    @Synchronized fun read(sequence: Long?, take: () -> ByteArray): ByteArray {
        if (sequence == null) {
            check(index == -1L)
            legacy = true
            return take()
        }
        require(!legacy && sequence in 0L until Long.MAX_VALUE)
        if (sequence == index) return requireNotNull(pending).copyOf()
        require(sequence == index + 1L)
        val next = take()
        require(next.size <= 32_768)
        pending = next.copyOf()
        index = sequence
        return next
    }
}
