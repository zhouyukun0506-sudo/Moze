package com.openmausbot.android.feature.flutter

import android.content.Context
import com.openmausbot.android.RemoteComputerFailure
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.WorkspaceStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Activity-bound tickets, never a path-based file capability. Only a confirmed
 * Mac message attachment can be saved, to the phone location displayed at prepare. */
internal class CompanionFiles(private val epoch: () -> Long = { 0L }) {
    private class Ticket(
        val peer: String, val thread: String, val message: String, val ordinal: Int,
        val name: String, val reference: String,
        val workspace: WorkspaceStore.Workspace, val activeMac: String?, val generation: Long,
    ) {
        val handle = UUID.randomUUID().toString()
        val running = AtomicBoolean(false)
        @Volatile var cancelled = false
        @Volatile var bytes = 0L
        @Volatile var total = -1L
        @Volatile var saved: CompanionInbox.Saved? = null
    }
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var closed = false
    @Volatile private var current: Ticket? = null

    @Synchronized fun close() {
        closed = true
        current?.cancelled = true
        current = null
        io.shutdownNow()
    }

    private class Changed : Exception()
    private class Stopped : Exception()
    private class Busy : Exception()

    private fun guard(ticket: Ticket) {
        if (closed || current !== ticket || ticket.cancelled || Thread.currentThread().isInterrupted) throw Stopped()
        if (ticket.generation != epoch()) throw Changed()
    }

    private fun guardDestination(context: Context, ticket: Ticket) {
        guard(ticket)
        if (RemoteComputerLink.activeComputerId(context) != ticket.activeMac ||
            WorkspaceStore(context).active() != ticket.workspace) throw Changed()
        guard(ticket)
    }

    @Synchronized private fun prepare(context: Context, call: MethodCall): Map<String, Any> {
        if (closed) throw Stopped()
        if (current != null) throw Busy()
        val generation = epoch()
        if (generation < 0) throw Changed()
        val peer = call.argument<String>("id").orEmpty()
        val thread = call.argument<String>("threadId").orEmpty()
        val message = call.argument<String>("messageId").orEmpty()
        val ordinal = call.argument<Int>("ordinal") ?: -1
        val name = call.argument<String>("name").orEmpty()
        val reference = call.argument<String>("path").orEmpty()
        val key = Regex("[A-Za-z0-9_-]{1,80}")
        if (!key.matches(peer) || !key.matches(thread) || !key.matches(message) || ordinal !in 0..255 ||
            !CompanionInbox.safeName(name) || reference.length !in 1..4096 ||
            reference.any { it.isISOControl() }) throw CompanionInbox.Invalid()
        val activeMac = RemoteComputerLink.activeComputerId(context)
        val store = WorkspaceStore(context)
        val workspace = store.active()
        if (workspace.dir.parentFile != store.root || workspace.dir.canonicalFile != workspace.dir ||
            !workspace.dir.isDirectory || generation != epoch()) throw Changed()
        val ticket = Ticket(peer, thread, message, ordinal, name, reference, workspace, activeMac, generation)
        current = ticket
        return mapOf("handle" to ticket.handle, "id" to peer, "workspace" to workspace.name,
            "folder" to "imports", "name" to name)
    }

    private fun receive(context: Context, ticket: Ticket): Map<String, Any> {
        guardDestination(context, ticket)
        if (ticket.saved != null) return locate(context, ticket)
        ticket.total = -1L
        ticket.bytes = 0L
        try {
            RemoteComputerLink.streamMessageAttachment(context, ticket.peer, ticket.thread,
                ticket.message, ticket.ordinal, ticket.name, ticket.reference) { stream, size, sha, verify ->
                guardDestination(context, ticket)
                CompanionInbox.save(context.cacheDir.canonicalFile, ticket.workspace.dir,
                    ticket.name, stream, size, sha, { guard(ticket) }, {
                        verify()
                        guardDestination(context, ticket)
                    }, { n, length -> ticket.total = length; ticket.bytes = n })
                    .also { ticket.saved = it }
            }
        } catch (e: IOException) {
            // A transport close error after a durable publish is not a failed transfer.
            if (ticket.saved == null) throw e
        }
        return receipt(ticket)
    }

    private fun locate(context: Context, ticket: Ticket): Map<String, Any> {
        guardDestination(context, ticket)
        val saved = ticket.saved ?: throw Changed()
        if (!CompanionInbox.verified(saved, ticket.workspace.dir) { guard(ticket) }) throw Changed()
        guardDestination(context, ticket)
        return receipt(ticket)
    }

    private fun receipt(ticket: Ticket): Map<String, Any> {
        val file = ticket.saved ?: throw Changed()
        return mapOf("handle" to ticket.handle, "id" to ticket.peer, "workspace" to ticket.workspace.name,
            "folder" to "imports", "name" to file.file.name, "size" to file.size, "sha256" to file.sha256,
            "duplicate" to file.duplicate)
    }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val app = context.applicationContext
        val ticket = current?.takeIf { it.handle == call.argument<String>("handle") }
        if (call.method == "companionFileProgress") {
            result.success(ticket?.let { mapOf("bytes" to it.bytes, "total" to it.total) })
            return
        }
        if (call.method == "cancelCompanionFile") {
            if (ticket != null) {
                ticket.cancelled = true
                if (!ticket.running.get() && current === ticket) current = null
            }
            result.success(null)
            return
        }
        if (closed || (ticket == null && call.method != "prepareCompanionFile")) {
            result.error("file_changed", null, null)
            return
        }
        if (ticket != null && !ticket.running.compareAndSet(false, true)) {
            result.error("file_busy", null, null)
            return
        }
        io.execute {
            try {
                val value = when (call.method) {
                    "prepareCompanionFile" -> prepare(app, call)
                    "receiveCompanionFile" -> receive(app, ticket ?: throw Changed())
                    "locateCompanionFile" -> locate(app, ticket ?: throw Changed())
                    else -> throw Changed()
                }
                result.success(value)
            } catch (e: Exception) {
                val code = if (ticket?.cancelled == true) "file_cancelled" else when (e) {
                    is RemoteComputerFailure -> "computer_${e.state}"
                    is Changed -> "file_changed"
                    is Stopped -> "file_cancelled"
                    is Busy -> "file_busy"
                    is CompanionInbox.NoSpace -> "file_space"
                    is CompanionInbox.Invalid -> "file_invalid"
                    else -> "file_failed"
                }
                result.error(code, null, null)
            } finally {
                ticket?.running?.set(false)
                if (ticket != null && ticket.cancelled && current === ticket) current = null
            }
        }
    }
}
