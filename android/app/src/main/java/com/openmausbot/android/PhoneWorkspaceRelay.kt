package com.openmausbot.android

import android.content.Context
import android.os.SystemClock
import android.util.JsonReader
import android.util.JsonToken
import com.openmausbot.android.PhoneRelayNetwork.Operation
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.StringReader
import java.security.MessageDigest

/** Separate lease tables: a manual request can never be elevated by opening a durable lease. */
internal object PhoneWorkspaceRelay : PhoneRelayPipe()

internal open class PhoneRelayPipe(
    private val grant: PhoneCollaborationGrant? = null,
    private val remaining: () -> Long = { 0L },
    private val network: android.net.Network? = null,
) {
    private val guard = PhoneRelayGuard { SystemClock.elapsedRealtime() }

    private val calls = grant?.let { PhoneRelayCalls() }
    var legacyMode = false
        private set
    private var negotiated = false

    /** Only for retiring the bound foreground service generation; the shared
     * one-shot pipe remains reusable and is never enrolled in long polling. */
    fun retireSession(): () -> Unit {
        check(grant != null)
        guard.close()
        return checkNotNull(calls).retire()
    }

    fun generation(): Long = guard.generation()
    fun invalidate() { guard.close() }
    fun freezeManual() { guard.pause() }
    fun blocked(mac: String) = guard.blocked(mac)
    fun resumeManual(mac: String, generation: Long) { guard.resume(mac, generation) }
    fun close(id: String): Boolean = guard.close(id)

    private class Scope(
        val id: String, val phoneId: String, val address: String, val pin: String,
        val bearer: String, val session: String, val binding: ByteArray, val registered: Long, val delegation: ByteArray,
    )

    private fun selected(context: Context, id: String, epoch: () -> Long): Scope {
        val generation = epoch()
        require(generation >= 0 && PhoneSnapshotRows.identifier(id) != null)
        check(RemoteComputerLink.activeComputerId(context) == null)
        // No discovery, "first available Mac", browser proxy, or fallback to a new pairing.
        val records = JSONArray(context.getSharedPreferences("moze_remote_computers", Context.MODE_PRIVATE)
            .getString("records", "[]") ?: "[]")
        val row = (0 until records.length()).asSequence()
            .mapNotNull { records.optJSONObject(it) }.single { it.opt("id") == id }
        val phone = requireNotNull(PhoneSnapshotRows.identifier(row.opt("deviceId")))
        val pin = row.opt("fp") as String
        val address = row.opt("address") as String
        val registered = row.getLong("pairedAt").also { require(it > 0) }
        val bearer = requireNotNull(SecureCredentialStore(context).get("remote.computer.$id"))
        val session = requireNotNull(BackendClient.storedToken(context)?.takeIf { it.isNotBlank() })
        // Read only the active workspace identity. WorkspaceStore.ensure() would create folders
        // and seed files; checking a grant must never create, switch or repair a workspace.
        val workspacesDir = File(context.filesDir.canonicalFile, "workspaces")
        val file = File(workspacesDir, ".workspaces.json")
        val workspace = if (!file.exists()) {
            "uninitialized"
        } else {
            require(file.isFile && !java.nio.file.Files.isSymbolicLink(workspacesDir.toPath()) &&
                !java.nio.file.Files.isSymbolicLink(file.toPath()) &&
                file.canonicalFile == file && file.length() in 1L..1_048_576L)
            val index = JSONObject(file.readText())
            val active = index.opt("activeId") as String
            val list = index.getJSONArray("workspaces")
            val entry = (0 until list.length()).asSequence()
                .mapNotNull { list.optJSONObject(it) }.single { it.opt("id") == active }
            require(active.matches(Regex("[a-zA-Z0-9_-]{1,128}")))
            "$active:" + entry.getLong("createdAt")
        }
        val core = context.getSharedPreferences("moze_primary_core", Context.MODE_PRIVATE)
        val binding = PhoneSnapshotConsent.scope(
            id, phone, pin, address, bearer, session, registered.toString(), row.optString("serverName"),
            row.optString("label"), generation.toString(), workspace,
            core.getString("mode", null).orEmpty(), core.getString("peerId", null).orEmpty(),
        )
        check(epoch() == generation && RemoteComputerLink.activeComputerId(context) == null)
        // The long-lived binding excludes user labels and the local backend's rotating session.
        // A per-operation lease still compares that local session at every boundary.
        val delegation = PhoneSnapshotConsent.scope("moze/phone/v1", id, phone, pin, address, bearer,
            registered.toString(), workspace, core.getString("mode", null).orEmpty(), core.getString("peerId", null).orEmpty())
        if (grant != null) check(grant.boundTo(id, phone, registered, delegation))
        return Scope(id, phone, address, pin, bearer, session, binding, registered, delegation)
    }

    fun grantBinding(context: Context, id: String, phone: String, pairedAt: Long): ByteArray {
        val scope = selected(context, id) { 0L }
        require(scope.phoneId == phone && scope.registered == pairedAt)
        PhoneRelayNetwork.target(scope.address)
        require(scope.pin.matches(Regex("[0-9a-f]{64}")) &&
            scope.bearer.matches(Regex("omb_[a-zA-Z0-9_-]{43}")))
        return scope.delegation
    }

    private fun post(
        context: Context, lease: PhoneRelayGuard.Lease, scope: Scope, operation: Operation,
        envelope: JSONObject, epoch: () -> Long, pollWindow: Int? = null,
    ): Map<String, Any?> {
        if (pollWindow != null) {
            require(grant != null && operation == Operation.POLL)
            envelope.put("waitMs", pollWindow)
            if (grant.permits("chat.read")) envelope.put("progress", true)
        }
        if (grant != null) {
            require(network != null)
            envelope.put("grantId", grant.id)
            if (operation == Operation.POLL) {
                envelope.put("scopes", JSONArray(grant.scopes.toList()))
                envelope.put("remainingMs", remaining().also { require(it > 0) })
            }
        }
        val wire = envelope.toString()
        check(scope.bearer !in wire && scope.session !in wire)
        val text = PhoneRelayNetwork.post(lease.target, operation, scope.pin, scope.bearer, wire.toByteArray(),
            network?.let { wifi -> { url -> wifi.openConnection(url, java.net.Proxy.NO_PROXY) as javax.net.ssl.HttpsURLConnection } },
            calls, pollWindow,
        ) {
            guard.verify(lease)
            check(MessageDigest.isEqual(scope.binding, selected(context, scope.id, epoch).binding))
            guard.verify(lease)
        }
        check(scope.bearer !in text && scope.session !in text)
        return reply(text).also { check(it["v"] == 1) }
    }

    // Poll/check/finish responses are shallow objects of primitive values. Refuse coercion,
    // repeated keys, trailing data, arrays or unbounded recursive/polymorphic JSON.
    private fun reply(text: String): Map<String, Any?> = JsonReader(StringReader(text)).use { reader ->
        reader.isLenient = false
        fun readObject(level: Int): Map<String, Any?> {
            require(level <= 2)
            val fields = linkedMapOf<String, Any?>()
            reader.beginObject()
            while (reader.hasNext()) {
                val key = reader.nextName()
                require(key.length <= 64 && key !in fields && fields.size < 12)
                fields[key] = when (reader.peek()) {
                    JsonToken.STRING -> reader.nextString()
                    JsonToken.NUMBER -> reader.nextString().toInt()
                    JsonToken.BOOLEAN -> reader.nextBoolean()
                    JsonToken.NULL -> { reader.nextNull(); null }
                    JsonToken.BEGIN_OBJECT -> readObject(level + 1)
                    else -> error("Unsupported relay data")
                }
            }
            reader.endObject()
            return fields
        }
        readObject(0).also { check(reader.peek() == JsonToken.END_DOCUMENT) }
    }

    fun poll(context: Context, id: String, scopeEpoch: () -> Long, waitMs: Int? = null): Map<String, Any?> = safe {
        val lease = guard.start(id)
        try {
            val scope = selected(context, id, scopeEpoch)
            lease.target = PhoneRelayNetwork.target(scope.address)
            fun requestPoll(window: Int?) = post(context, lease, scope, Operation.POLL,
                JSONObject().put("v", 1), scopeEpoch, window)
            val reply = try {
                requestPoll(if (legacyMode) null else waitMs)
            } catch (old: PhoneRelayLegacy) {
                // 502 rejects both new fields before dequeuing. A single retry
                // is safe only for the initial zero-wait feature probe and a
                // definite pinned 400. Never retry CHECK / FINISH or a timeout.
                if (negotiated || waitMs != 0 || grant == null || legacyMode) throw old
                legacyMode = true
                requestPoll(null)
            }
            require(reply["deviceId"] == scope.phoneId)
            if (grant != null) {
                require(reply.keys == setOf("v", "deviceId", "request", "grantId") && reply["grantId"] == grant.id)
            } else require(reply.keys == setOf("v", "deviceId", "request"))
            negotiated = true
            val request = reply["request"]
            if (request == null) {
                guard.end(lease)
                reply
            } else {
                require(request is Map<*, *>)
                if (grant != null) check(grant.permits(request["kind"] as String))
                if (request["kind"] == "chat.progress" || request["kind"] == "chat.stop")
                    check(grant != null && !legacyMode && waitMs != null)
                reply + ("request" to guard.bind(lease, scope.binding, lease.target, request,
                    receivedPoll = grant != null && !legacyMode && (waitMs ?: 0) > 0))
            }
        } catch (t: Throwable) {
            guard.end(lease)
            throw t
        }
    }

    // Both one-shot and scoped device grants require a fresh peer check.
    fun confirm(context: Context, id: String, requestId: String, scopeEpoch: () -> Long): Boolean = safe {
        val scope = selected(context, id, scopeEpoch)
        val lease = guard.confirming(id, requestId, scope.binding)
        try {
            val start = SystemClock.elapsedRealtime()
            val reply = post(context, lease, scope, Operation.CHECK,
                JSONObject().put("v", 1).put("id", requestId), scopeEpoch)
            check(reply.keys == setOf("v", "deviceId", "remainingMs") && reply["deviceId"] == scope.phoneId)
            guard.approved(lease, start, PhoneRelayRequest.lifetime(reply["remainingMs"]))
        } catch (t: Throwable) {
            guard.end(lease)
            throw t
        }
    }

    fun takeConfirmed(
        context: Context, id: String, requestId: String, kind: String, scopeEpoch: () -> Long,
    ): Map<String, Any?> = safe {
        guard.consume(id, requestId, kind, selected(context, id, scopeEpoch).binding)
    }

    fun checkExecuting(context: Context, id: String, requestId: String, scopeEpoch: () -> Long) = safe {
        guard.executing(id, requestId, selected(context, id, scopeEpoch).binding)
        Unit
    }

    /** A CHECK is tied to the immutable in-flight request. It cannot dequeue a
     * second request, consume consent, change scope, or extend either deadline. */
    fun pulse(context: Context, id: String, requestId: String, scopeEpoch: () -> Long) = safe {
        requireNotNull(grant)
        val scope = selected(context, id, scopeEpoch)
        val lease = guard.executing(id, requestId, scope.binding)
        val reply = post(context, lease, scope, Operation.CHECK,
            JSONObject().put("v", 1).put("id", requestId), scopeEpoch)
        check(reply.keys == setOf("v", "deviceId", "remainingMs") && reply["deviceId"] == scope.phoneId)
        PhoneRelayRequest.lifetime(reply["remainingMs"])
        guard.executing(id, requestId, scope.binding)
        Unit
    }

    // Freeze the native projection before returning to Flutter. A successful completion cannot
    // smuggle a replacement payload (e.g. another workspace's rows) through the method channel.
    fun rememberResult(
        context: Context, id: String, requestId: String, result: Map<*, *>, scopeEpoch: () -> Long,
    ) = safe {
        val scope = selected(context, id, scopeEpoch)
        val copy = PhoneRelayResult.checked(result, scope.bearer, scope.session)
        guard.record(id, requestId, scope.binding, copy)
    }

    @Suppress("UNUSED_PARAMETER") // Retain channel compatibility, never transmit Dart's body.
    fun finish(
        context: Context, id: String, requestId: String, status: String, body: Map<*, *>,
        scopeEpoch: () -> Long,
    ): Map<String, Any?> = safe {
        val scope = selected(context, id, scopeEpoch)
        val lease = guard.finishing(id, requestId, status, scope.binding)
        try {
            val result = if (status == "ok") lease.result else emptyMap()
            val envelope = JSONObject().put("v", 1).put("id", requestId).put("status", status)
                .put("body", JSONObject(result))
            val reply = post(context, lease, scope, Operation.FINISH, envelope, scopeEpoch)
            check(reply.keys == setOf("v", "accepted") && reply["accepted"] == true)
            reply
        } finally {
            guard.end(lease) // Even an uncertain response must not permit a side effect or reply replay.
        }
    }

    fun disconnect(context: Context, id: String, scopeEpoch: () -> Long): Boolean = safe {
        val scope = selected(context, id, scopeEpoch)
        val lease = guard.disconnect(id)
        try {
            lease.target = PhoneRelayNetwork.target(scope.address)
            val reply = post(context, lease, scope, Operation.DISCONNECT, JSONObject().put("v", 1), scopeEpoch)
            check(reply.keys == setOf("v", "deviceId", "cleared") &&
                reply["deviceId"] == scope.phoneId && reply["cleared"] == true)
            true
        } finally {
            guard.end(lease)
        }
    }

    private inline fun <T> safe(action: () -> T): T = try {
        action()
    } catch (e: PhoneRelayPaused) {
        throw e
    } catch (e: PhoneRelayUnauthorized) {
        throw e
    } catch (e: Exception) {
        // Network handovers and local revoke routinely interrupt a pending read.
        // Do not log the URL, credential context, workspace or server payload.
        throw IllegalStateException("本次请求已失效或连接不可用（${e::class.java.simpleName}）")
    }
}
