package com.openmausbot.android

import java.security.MessageDigest
import java.util.UUID

/** Phone-local capability. None of the binding, bearer or local account token is sent to Flutter.
 * [id] is a fresh generation, not an alternate authenticator. All requests still need pairing. */
internal class PhoneCollaborationGrant(
    val mac: String, val phone: String, val pairedAt: Long, val id: String,
    val startedWall: Long, val startedElapsed: Long, val boot: Int, val hours: Int,
    scopes: Collection<String>, binding: ByteArray,
) {
    private val binding = binding.copyOf()
    val scopes = scopes.toSortedSet().toSet()
    val expiresAt: Long = Math.addExact(startedWall, hours * 3_600_000L)

    init {
        require(PhoneSnapshotRows.identifier(mac) == mac && PhoneSnapshotRows.identifier(phone) == phone)
        require(pairedAt > 0 && startedWall > 0 && startedElapsed >= 0 && boot >= 0)
        require(hours in setOf(1,24,168,720) && binding.size == 32)
        require(UUID.fromString(id).let { it.version() == 4 && it.variant() == 2 && it.toString() == id })
        require(scopes.isNotEmpty() && scopes.size == this.scopes.size && scopes.all { it in allowed })
    }

    /** A clock rollback, reboot, expiration or authorization replacement fails closed. */
    fun remaining(wall: Long, elapsed: Long, currentBoot: Int): Long {
        if (currentBoot != boot || elapsed < startedElapsed || wall < startedWall || wall >= expiresAt) return 0L
        return minOf(expiresAt - wall, hours * 3_600_000L - (elapsed - startedElapsed)).coerceAtLeast(0)
    }

    fun boundTo(mac: String, phone: String, pairedAt: Long, credentialFingerprint: ByteArray): Boolean =
        this.mac == mac && this.phone == phone && this.pairedAt == pairedAt &&
            MessageDigest.isEqual(binding, credentialFingerprint)

    fun permits(kind: String): Boolean = when (kind) {
        "chat.read", "chat.progress", "chat.stop", "chat.anchor", "chat.draft", "chat.send", "chat.attach" -> "chat" in scopes
        "file.list", "file.read", "file.write" -> "files" in scopes
        "task.list", "notice.list" -> "tasks" in scopes
        "terminal.read" -> "terminal" in scopes
        "search.read" -> scopes.containsAll(listOf("chat", "files", "tasks"))
        else -> false // Clipboard, photo, terminal input and approvals always need explicit foreground consent.
    }

    fun resume() = PhoneCollaborationGrant(mac, phone, pairedAt, UUID.randomUUID().toString(),
        startedWall, startedElapsed, boot, hours, scopes, binding)

    fun bindingCopy() = binding.copyOf()

    companion object {
        private val allowed = setOf("chat", "files", "tasks", "terminal")
    }
}

internal object PhoneCollaborationPolicy {
    // Heartbeats are outbound only, during a visible and authorized device session.
    // Never retry on cellular/VPN or take a wake lock. A network callback wakes a backed-off loop.
    fun waitMs(wifi: Boolean, charging: Boolean, failures: Int, interactive: Boolean): Long = when {
        !wifi -> 60_000
        failures > 0 -> (2_000L shl (failures - 1).coerceIn(0, 5)).coerceAtMost(60_000)
        interactive -> if (charging) 420 else 850
        charging -> 3_000
        else -> 5_500
    }
}

/** Captured references, not just device ids, are the liveness proof. A paused
 * generation cannot become current again after resume, replacement or downgrade. */
internal class PhoneCollaborationRuns {
    private val byMac = mutableMapOf<String, PhoneCollaborationGrant>()
    @Synchronized operator fun get(mac: String) = byMac[mac]
    @Synchronized fun current(grant: PhoneCollaborationGrant) = byMac[grant.mac] === grant
    @Synchronized fun canStart(mac: String) = mac !in byMac && byMac.size < 4
    @Synchronized fun start(grant: PhoneCollaborationGrant) {
        check(canStart(grant.mac))
        byMac[grant.mac] = grant
    }
    @Synchronized fun remove(mac: String) = byMac.remove(mac)
    @Synchronized fun list() = byMac.values.toList()
    @Synchronized fun isEmpty() = byMac.isEmpty()
}

/** A receipt changes presentation only. Explicit holds, newer rows, in-progress
 * replies, old anchors and stale clocks preserve the authoritative unread flag. */
internal object PhoneReadReceipt {
    fun unread(unread: Boolean, held: Boolean, busy: Boolean, stamp: Long,
               receipt: String?, anchor: String?, now: Long): Boolean {
        if (held) return true
        if (!unread || busy || stamp <= 0) return unread
        val mark = receipt?.split(':') ?: return true
        if (mark.size != 3 || mark[0].toLongOrNull() != stamp) return true
        val saved = mark[2].toLongOrNull() ?: return true
        return now - saved !in 0L..86_400_000 || mark[1] != anchor
    }
}
