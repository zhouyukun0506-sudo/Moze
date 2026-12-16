package com.openmausbot.android.feature.flutter

import java.io.InputStream
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URI
import java.time.Instant
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal data class PhoneRuntimeFrame(
    val kind: String,
    val seq: Long = 0,
    val cursor: String = "",
    val resumed: Boolean = false,
    val thread: String = "",
    val read: (String) -> Any? = { null },
)

/**
 * An outbound reader on the existing authenticated phone loopback only. A
 * service session owns it. No cursor in SharedPreferences, no remote workspace
 * fallback, no boot task, no pointer to the foreground ChatApi.Events listener.
 * The live reader exists only while generating or arming a send, not for idle
 * chat list refreshes. A new grant cannot inherit an older session's transcript.
 */
internal class PhoneProgressFeed(
    private val grant: String,
    private val base: String,
    private val session: () -> String,
    private val epoch: () -> Long,
    private val decode: (String) -> PhoneRuntimeFrame?,
    private val now: () -> Long = { TimeUnit.NANOSECONDS.toMillis(System.nanoTime()) },
) {
    private val lock = Any()
    private val tracks = linkedMapOf<String, Slot>()
    // A shared reader can have already passed the start of another thread.
    // Rewind that thread only. Keep per-slot high water even for frames with
    // no eventId, and never feed a previously visible turn twice.
    private data class Slot(
        val state: PhoneChatProgress, var used: Long, var turnStart: Long?,
        var through: Long, var replayEnd: Long = -1,
    )
    private class Link(val token: String, val cursor: String?, val catchUp: Boolean) {
        val ready = CountDownLatch(1)
        @Volatile var connection: HttpURLConnection? = null
        @Volatile var closed = false
    }

    // One active reader, one retiring reader and at most one pending handoff.
    // Bursts replace only a superseded, not-yet-started job. Always enqueue
    // under lock in the same order as current-link ownership changes.
    private fun workers(count: Int, queue: Int, name: String) = ThreadPoolExecutor(
        count, count, 20, TimeUnit.SECONDS, ArrayBlockingQueue(queue),
        { job -> Thread(job, name).apply { isDaemon = true } },
        ThreadPoolExecutor.DiscardOldestPolicy(),
    ).apply { allowCoreThreadTimeOut(true) }

    private val readers = workers(2, 1, "moze-phone-progress")
    private val retirements = workers(1, 2, "moze-phone-retire")
    private fun retire(link: Link) {
        link.closed = true
        link.ready.countDown()
        // disconnect() can block on a read held by an older Android runtime.
        // Reader finally also disconnects; never hold up the new slot.
        link.connection?.let { socket -> retirements.execute { runCatching { socket.disconnect() } } }
    }

    private var current: Link? = null
    private var identity = ""
    private var nonce = UUID.randomUUID().toString()
    private var cursor: String? = null
    private var expires = 0L
    private var closed = false

    init {
        require(grant.isNotEmpty() && base.matches(Regex("http://127\\.0\\.0\\.1:[0-9]{1,5}")))
    }

    /** Never arm a send on an unverified/changed loopback session. */
    fun track(
        bot: String, thread: String, busy: Boolean, beforeSend: Boolean = false,
        turnStart: Long? = null,
    ): PhoneChatProgress {
        check(epoch() >= 0)
        val token = session().also { require(it.isNotBlank()) }
        val fingerprint = PhoneChatProgress.digest(grant, token)
        var old: Link? = null
        var start: Link? = null
        val wait: Link?
        val state: PhoneChatProgress
        synchronized(lock) {
            check(!closed)
            if (identity != fingerprint) {
                old = current
                current = null
                tracks.values.forEach { it.state.close() }
                tracks.clear()
                identity = fingerprint
                nonce = UUID.randomUUID().toString()
                cursor = null
            }
            val time = now()
            prune(time)
            val existing = tracks.remove(thread)
            if (existing != null && existing.state.bot != bot) existing.state.close()
            if (tracks.size >= 4) tracks.remove(tracks.keys.first())?.state?.close()
            val prior = existing?.takeIf { it.state.bot == bot }
            state = prior?.state
                ?: PhoneChatProgress(PhoneChatProgress.digest(grant, nonce, UUID.randomUUID().toString()), bot, thread, now)
            val replay = busy && !beforeSend && turnStart != null &&
                (prior == null || prior.turnStart != turnStart && !state.hasVerifiedPrefix())
            val slot = prior ?: Slot(state, time, turnStart, cursor?.substringAfter(':')?.toLong() ?: -1L)
            slot.used = time
            slot.turnStart = turnStart
            if (replay) {
                if (prior != null) state.gap()
                slot.through = -1
                slot.replayEnd = Long.MAX_VALUE
                if (current != null) {
                    old = current
                    current = null
                }
            }
            tracks[thread] = slot
            if (busy || beforeSend) {
                expires = time + 12_000
                if (current == null) {
                    val rewind = tracks.values.any { it.replayEnd == Long.MAX_VALUE }
                    val from = cursor?.let {
                        if (!rewind) it
                        else it.substringBefore(':') + ":" + (it.substringAfter(':').toLong() - 192L).coerceAtLeast(0L)
                    }
                    start = Link(token, from, rewind && from == null)
                    current = start
                }
            }
            wait = current
            old?.let(::retire)
            start?.let { connection -> readers.execute { consume(connection) } }
        }
        // SSE hello comes before dispatch of the first token. A missing local
        // event source must not block delivery or cause a retry of the write.
        if (beforeSend) wait?.ready?.await(300, TimeUnit.MILLISECONDS)
        check(epoch() >= 0 && session() == token)
        return state
    }

    fun awaitChange(bot: String, thread: String, cursor: String) {
        val state = synchronized(lock) {
            check(!closed)
            if (current == null) null
            else tracks[thread]?.state?.takeIf { it.bot == bot }
        }
        // Do not hold the feed lock while waiting: the reader needs it to wake us.
        state?.awaitChange(cursor)
    }

    fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            tracks.values.forEach { it.state.close() }
            tracks.clear()
            cursor = null; identity = ""
            current?.let(::retire)
            current = null
            readers.shutdownNow()
            retirements.shutdown()
        }
    }

    private fun prune(time: Long) {
        val slots = tracks.iterator()
        while (slots.hasNext()) {
            val slot = slots.next().value
            if (time - slot.used >= 30_000) {
                slot.state.close()
                slots.remove()
            }
        }
    }

    private fun current(link: Link): Boolean = synchronized(lock) {
        val time = now()
        prune(time)
        !closed && current === link && !link.closed && time < expires && tracks.isNotEmpty()
    }

    private fun consume(link: Link) {
        try {
            var since = link.cursor
            var bootstrap = link.catchUp
            while (current(link)) {
                check(epoch() >= 0 && session() == link.token)
                val conn = URI.create(base + "/api/events?frames=thread&screens=off").toURL()
                    .openConnection(Proxy.NO_PROXY) as HttpURLConnection
                link.connection = conn
                try {
                    if (!current(link)) return
                    conn.instanceFollowRedirects = false
                    conn.useCaches = false
                    conn.connectTimeout = 1_000
                    conn.readTimeout = 18_000
                    conn.setRequestProperty("Accept", "text/event-stream")
                    conn.setRequestProperty("Authorization", "Bearer " + link.token)
                    since?.let { conn.setRequestProperty("Last-Event-ID", it) }
                    check(conn.responseCode == 200 &&
                        conn.contentType?.substringBefore(';')?.trim()?.equals("text/event-stream", true) == true)
                    var stream: String? = null
                    var sequence = -1L
                    var retry = false
                    var lastCheck = now()
                    conn.inputStream.use { input ->
                        lines(input, link) { data ->
                            if (!current(link)) return@lines false
                            if (now() - lastCheck >= 1_000) {
                                check(epoch() >= 0 && session() == link.token)
                                lastCheck = now()
                            }
                            if (!data.startsWith("data:")) return@lines true
                            val frame = decode(data.substring(5).trimStart()) ?: return@lines true
                            if (frame.kind == "hello") {
                                check(stream == null && frame.cursor.matches(Regex("[a-f0-9]{8}:[0-9]{1,16}")))
                                stream = frame.cursor.substringBefore(':')
                                val latest = frame.cursor.substringAfter(':').toLong()
                                if (bootstrap && latest > 0) {
                                    // A Mac opening an existing *busy* thread may
                                    // have missed turn.started. Request one bounded
                                    // authorized replay. Never query inspector logs.
                                    since = stream + ":" + (latest - 192L).coerceAtLeast(0L)
                                    bootstrap = false; retry = true
                                    return@lines false
                                }
                                synchronized(lock) {
                                    if (current !== link || closed) return@lines false
                                    val resumed = frame.resumed && since?.substringBefore(':') == stream
                                    sequence = if (resumed) requireNotNull(since).substringAfter(':').toLong() else latest
                                    for (slot in tracks.values) {
                                        if (since != null && !resumed) {
                                            slot.state.gap()
                                            slot.through = latest
                                        }
                                        if (slot.replayEnd == Long.MAX_VALUE || !resumed) {
                                            slot.replayEnd = if (resumed) latest else -1L
                                        }
                                    }
                                    // Until rewind drains, resume from the last *processed*
                                    // frame if this socket breaks; established slots keep
                                    // their own high-water marks across that reconnect.
                                    cursor = stream + ":" + sequence
                                }
                                link.ready.countDown()
                            } else if (stream != null && frame.seq > sequence) {
                                sequence = frame.seq
                                synchronized(lock) {
                                    if (current !== link || closed) return@lines false
                                    val slot = tracks[frame.thread]
                                    // A fresh attach may replay older turns of this same thread.
                                    // Only the active busy generation is eligible; otherwise
                                    // remain pending until an authenticated live event arrives.
                                    val state = slot?.takeIf { sequence > it.through }?.let {
                                        it.through = sequence
                                        if (sequence > it.replayEnd || replayEligible(frame, it.turnStart)) it.state else null
                                    }
                                    if (state != null) when (frame.kind) {
                                        "runtime" -> state.runtime(frame.read)
                                        "message", "message.patch" -> state.saved(
                                            frame.thread, frame.read("turnId") as? String ?: "",
                                            frame.read("itemId") as? String ?: "", frame.read("id") as? String ?: "",
                                            frame.read("role") as? String ?: "", frame.read("kind") as? String ?: "",
                                        )
                                    }
                                    cursor = stream + ":" + sequence
                                }
                            }
                            true
                        }
                    }
                    if (!retry) return
                } finally {
                    link.connection = null
                    conn.disconnect()
                }
            }
        } catch (_: Exception) {
            // One passive attempt per active read, never a background retry loop.
            // Reconnect with the last applied sequence, not a new hello's high water.
        } finally {
            link.ready.countDown()
            synchronized(lock) {
                if (current === link) {
                    current = null
                    if (now() >= expires) {
                        tracks.values.forEach { it.state.close() }
                        tracks.clear()
                        cursor = null
                    }
                }
            }
        }
    }

    private fun replayEligible(frame: PhoneRuntimeFrame, startedAt: Long?): Boolean {
        if (startedAt == null || frame.kind != "runtime") return false
        val created = frame.read("createdAt") as? String ?: return false
        if (created.length > 48) return false
        return runCatching { Instant.parse(created).toEpochMilli() >= startedAt }.getOrDefault(false)
    }

    // The loopback server emits one data line per frame. Cap before allocating
    // the JSON tree; a large unrelated bot frame cannot grow relay memory.
    private fun lines(input: InputStream, link: Link, visit: (String) -> Boolean) {
        val data = CharArray(8_192)
        val reader = input.reader(Charsets.UTF_8)
        val row = StringBuilder()
        var clipped = false
        while (true) {
            val count = reader.read(data)
            if (count < 0) return
            for (i in 0 until count) when (val ch = data[i]) {
                '\n' -> {
                    if (clipped) {
                        synchronized(lock) {
                            if (current !== link || closed) return
                            tracks.values.forEach { it.state.gap() }
                        }
                    } else if (!visit(row.toString())) return
                    row.clear(); clipped = false
                }
                '\r' -> Unit
                else -> if (row.length >= 524_288) clipped = true else row.append(ch)
            }
        }
    }
}
