package com.openmausbot.android

import java.security.MessageDigest
import java.util.Base64

/** Only a closed set of data projections. No URL, endpoint, local path, shell or method dispatch. */
internal object PhoneRelayRequest {
    const val MAX_WIRE = 2 * 1024 * 1024
    const val MAX_FILE = 256 * 1024
    private val requestId = Regex("[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}")
    private val identifier = Regex("[a-zA-Z0-9_-]{1,128}")
    private val digest = Regex("[a-fA-F0-9]{64}")
    private val invalidName = Regex("""[/\\\p{Cc}\p{Cf}\p{Zl}\p{Zp}]""")

    fun lifetime(value: Any?): Long {
        require(value is Int && value in 1..90_000)
        return value.toLong()
    }

    fun validated(request: Map<*, *>): Map<String, Any> {
        require(request.keys == setOf("id", "kind", "body", "remainingMs"))
        val id = request["id"] as String
        require(requestId.matches(id))
        val kind = request["kind"] as String
        val ttl = lifetime(request["remainingMs"])
        val raw = request["body"] as Map<*, *>
        val body = raw.entries.associate { (key, value) -> (key as String) to (value as String) }
        fun fields(required: Set<String>, optional: Set<String> = emptySet()) {
            require(body.keys.containsAll(required) && body.keys.all { it in required || it in optional })
            for ((key, value) in body) {
                if (key.endsWith("Id")) require(identifier.matches(value))
                require(value.toByteArray().toString(Charsets.UTF_8) == value && '\u0000' !in value)
            }
        }
        fun text(key: String = "text", bytes: Int = 8192, allowEmpty: Boolean = false) {
            val value = body.getValue(key)
            require((allowEmpty || (if (kind == "chat.send") value.isNotBlank() else value.isNotEmpty())) && value.toByteArray().size <= bytes)
        }
        val chat = setOf("botId", "threadId")
        when (kind) {
            "chat.read" -> fields(chat)
            "chat.progress" -> {
                fields(chat + "cursor")
                val cursor = body.getValue("cursor")
                require(cursor.isEmpty() || (digest.matches(cursor) && cursor == cursor.lowercase()))
            }
            "chat.stop" -> {
                fields(chat + "runId")
                val turn = body.getValue("runId")
                require(digest.matches(turn) && turn == turn.lowercase())
            }
            "chat.draft" -> {
                fields(chat + setOf("text", "expectedDraft"))
                text(allowEmpty = true)
                text("expectedDraft", allowEmpty = true)
            }
            "chat.send" -> {
                fields(chat + "text", setOf("clientId"))
                body["clientId"]?.let { require(it.matches(Regex("moze_[a-f0-9]{64}"))) }
                text()
            }
            "photo.recent" -> fields(emptySet())
            "chat.photo" -> {
                fields(chat + setOf("clientId", "photoId", "text"))
                require(requestId.matches(body.getValue("photoId")))
                require(body.getValue("clientId").matches(Regex("moze_[a-f0-9]{64}")))
                text(allowEmpty = true)
            }
            "search.read" -> {
                fields(setOf("query"))
                val query = body.getValue("query")
                require(query.length in 1..120 && query.trim() == query &&
                    !Regex("[\\p{Cc}\\p{Cf}]").containsMatchIn(query))
                text("query", 480)
            }
            "chat.anchor" -> fields(setOf("botId", "threadId", "messageId"))
            "file.list" -> fields(emptySet(), setOf("folderId"))
            "file.read" -> fields(setOf("fileId"))
            "file.write", "chat.attach", "chat.file" -> {
                if (kind == "chat.file") {
                    fields(chat + setOf("name", "data", "text", "clientId"))
                    require(body.getValue("clientId").matches(Regex("moze_[a-f0-9]{64}")))
                    text(allowEmpty = true)
                } else if (kind == "chat.attach") fields(chat + setOf("name","data"))
                else fields(setOf("name", "data"), setOf("folderId"))
                val name = body.getValue("name")
                require(name.length in 1..180 && name.trim() == name && name != "." && name != ".." &&
                    !invalidName.containsMatchIn(name))
                val data = body.getValue("data")
                require(data.length <= ((MAX_FILE + 2) / 3) * 4)
                val bytes = Base64.getDecoder().decode(data)
                require(bytes.size <= MAX_FILE && Base64.getEncoder().encodeToString(bytes) == data)
            }
            "clipboard.offer" -> { fields(setOf("text")); text(bytes = 16384) }
            "clipboard.read", "photo.capture", "task.list", "notice.list" -> fields(emptySet())
            "terminal.read" -> fields(emptySet(), setOf("sessionId"))
            "terminal.input" -> {
                fields(setOf("sessionId", "text"))
                text()
                require(body.getValue("text").none { it.code in 0..31 && it !in "\t\r\n" })
            }
            "notice.decide" -> {
                fields(chat + setOf("requestId", "decision"), setOf("reviewedSha256"))
                require(body["decision"] in setOf("allow", "deny"))
                body["reviewedSha256"]?.let { require(digest.matches(it)) }
            }
            else -> error("Unsupported phone request")
        }
        return mapOf("id" to id, "kind" to kind, "body" to body, "remainingMs" to ttl.toInt())
    }
}

/**
 * Single, in-memory foreground request. A poll cannot grant permission. A positive local action
 * also needs a fresh authenticated server check; one native domain operation consumes the grant.
 * Clearing the object invalidates outstanding I/O callbacks, including a poll that has not returned.
 */
internal class PhoneRelayGuard(private val elapsed: () -> Long) {
    class Lease(val mac: String, val started: Long) {
        internal var state = Stage.POLLING
        internal var expires = started + 90_000L
        internal var binding = ByteArray(0)
        internal var id = ""
        internal var kind = ""
        internal var body = emptyMap<String, Any?>()
        internal var target = ""
        internal var result = emptyMap<String, Any?>()
    }
    enum class Stage { POLLING, AWAITING, CHECKING, APPROVED, EXECUTING, COMPLETED, FINISHING }

    private var current: Lease? = null
    private var epoch = 0L

    // Privacy pause differs from leaving the page: a stale foreground timer
    // must not create another lease until the phone explicitly clears its inbox.
    private var frozen = false
    private val reopened = mutableSetOf<String>()
    @Synchronized fun generation() = epoch
    @Synchronized fun pause() {
        frozen = true
        reopened.clear()
        close()
    }
    @Synchronized fun blocked(mac: String) = frozen && mac !in reopened
    @Synchronized fun resume(mac: String, expected: Long) {
        check(blocked(mac) && epoch == expected && PhoneSnapshotRows.identifier(mac) != null)
        reopened.add(mac)
        close()
    }

    @Synchronized fun close(mac: String? = null): Boolean {
        if (mac != null && current?.mac?.let { it != mac } == true) return false
        current = null
        epoch++
        return true
    }

    @Synchronized fun end(lease: Lease) {
        if (current === lease) current = null
    }

    @Synchronized fun start(mac: String): Lease {
        require(PhoneSnapshotRows.identifier(mac) != null)
        check(!blocked(mac) && current?.let { expired(it) } != false)
        return Lease(mac, elapsed()).also { current = it }
    }

    @Synchronized fun disconnect(mac: String): Lease {
        require(current?.mac?.let { it == mac } != false)
        current = null
        return start(mac)
    }

    @Synchronized fun verify(lease: Lease) {
        check(current === lease)
        if (expired(lease)) {
            current = null
            error("Expired phone relay")
        }
    }

    private fun expired(lease: Lease) = elapsed() !in lease.started until lease.expires

    @Synchronized fun bind(
        lease: Lease, scope: ByteArray, target: String, request: Map<*, *>,
        receivedPoll: Boolean = false,
    ): Map<String, Any> {
        verify(lease)
        check(lease.state == Stage.POLLING)
        val safe = PhoneRelayRequest.validated(request)
        // The Companion computes remainingMs when a waiting poll is fulfilled, not
        // when it was opened. CHECK remains authoritative before any execution;
        // neither a delayed reply nor a long wait may extend the outer lease.
        val issued = if (receivedPoll) elapsed() else lease.started
        lease.expires = minOf(lease.expires, issued + PhoneRelayRequest.lifetime(safe["remainingMs"]))
        verify(lease)
        lease.binding = scope.copyOf()
        lease.target = target
        lease.id = safe["id"] as String
        lease.kind = safe["kind"] as String
        // Every supported request has a flat object of immutable strings. Never hand the native
        // operation a value returned from the UI or a map it could have mutated.
        lease.body = (safe["body"] as Map<*, *>).entries.associate { (k, v) -> (k as String) to v }
        lease.state = Stage.AWAITING
        return safe + ("remainingMs" to remaining(lease))
    }

    private fun remaining(lease: Lease): Int {
        val ms = lease.expires - elapsed()
        check(ms in 1L..90_000L)
        return ms.toInt()
    }

    private fun checked(mac: String, requestId: String, scope: ByteArray): Lease {
        val lease = checkNotNull(current)
        verify(lease)
        check(lease.mac == mac && lease.id.isNotEmpty() && lease.id == requestId)
        if (!MessageDigest.isEqual(lease.binding, scope)) {
            current = null
            error("Changed phone scope")
        }
        return lease
    }

    @Synchronized fun confirming(mac: String, requestId: String, scope: ByteArray): Lease {
        val lease = checked(mac, requestId, scope)
        check(lease.state == Stage.AWAITING)
        lease.state = Stage.CHECKING
        return lease
    }

    @Synchronized fun approved(lease: Lease, start: Long, remaining: Long): Boolean {
        verify(lease)
        check(lease.state == Stage.CHECKING && remaining in 1L..90_000L)
        lease.expires = minOf(lease.expires, start + remaining)
        verify(lease)
        lease.state = Stage.APPROVED
        return true
    }

    @Synchronized fun consume(mac: String, requestId: String, kind: String, scope: ByteArray): Map<String, Any?> {
        val lease = checked(mac, requestId, scope)
        check(lease.state == Stage.APPROVED && lease.kind == kind)
        lease.state = Stage.EXECUTING
        return lease.body.toMap().also { lease.body = emptyMap() }
    }

    @Synchronized fun executing(mac: String, requestId: String, scope: ByteArray): Lease {
        val lease = checked(mac, requestId, scope)
        check(lease.state == Stage.EXECUTING)
        return lease
    }

    @Synchronized fun record(
        mac: String, requestId: String, scope: ByteArray, result: Map<String, Any?>,
    ) {
        val lease = checked(mac, requestId, scope)
        check(lease.state == Stage.EXECUTING)
        lease.result = result
        lease.state = Stage.COMPLETED
    }

    @Synchronized fun finishing(mac: String, requestId: String, status: String, scope: ByteArray): Lease {
        val lease = checked(mac, requestId, scope)
        check(when (status) {
            "ok" -> lease.state == Stage.COMPLETED
            "denied" -> lease.state == Stage.AWAITING
            "failed" -> lease.state in setOf(Stage.AWAITING, Stage.APPROVED, Stage.EXECUTING, Stage.COMPLETED)
            else -> false
        })
        lease.body = emptyMap()
        lease.state = Stage.FINISHING
        return lease
    }
}

/** Only copied StandardMessageCodec data may leave the process. Never forward exception text,
 * channel methods, platform handles or credentials. Match the Companion payload budget. */
internal object PhoneRelayResult {
    private val safeKey = Regex("[a-zA-Z][a-zA-Z0-9_-]{0,127}")
    private val forbidden = setOf("constructor", "prototype", "authorization", "bearer",
        "accesstoken", "refreshtoken", "token", "apikey", "password", "secret")

    fun checked(body: Map<*, *>, pairing: String, session: String): Map<String, Any?> {
        var nodes = 24_000
        var remaining = PhoneRelayRequest.MAX_WIRE
        fun copy(value: Any?, depth: Int): Any? {
            require(--nodes >= 0 && depth <= 10)
            return when (value) {
                is String -> {
                    require(value.length <= remaining && '\u0000' !in value && pairing !in value && session !in value)
                    val bytes = value.toByteArray()
                    remaining -= bytes.size
                    require(remaining >= 0 && bytes.toString(Charsets.UTF_8) == value)
                    value
                }
                is Boolean, is Int, is Long, null -> value
                is Double -> value.also { require(it.isFinite()) }
                is Map<*, *> -> {
                    require(value.size <= 128)
                    value.entries.associate { (k,v) ->
                        require(k is String && safeKey.matches(k) && k.lowercase() !in forbidden)
                        k to copy(v, depth + 1)
                    }
                }
                is List<*> -> {
                    require(value.size <= 2000)
                    value.map { copy(it, depth + 1) }
                }
                else -> error("Unsupported relay result")
            }
        }
        @Suppress("UNCHECKED_CAST")
        return copy(body, 0) as Map<String, Any?>
    }
}
