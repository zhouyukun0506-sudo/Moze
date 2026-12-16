package com.openmausbot.android

// Offline model of two Macs with identical display names and moving IP addresses.
// The grant and lease checks are the same ones used on each real request.
private class FakeMac(val id: String, val pin: String, var address: String) {
    val name = "Mac"
    var online = true
    var calls = 0
    fun accept(job: AssistantMacDispatch, selected: AssistantMacGrant?): Boolean {
        if (!online || !job.permits(selected, id, pin)) return false
        calls++
        return true
    }
}

fun main() {
    val a = FakeMac("A", "a".repeat(64), "192.168.1.2")
    val b = FakeMac("B", "b".repeat(64), "192.168.1.3")
    val original = AssistantMacGrant.issue(a.id, a.pin)
    val other = AssistantMacGrant.issue(b.id, b.pin)
    val reissued = AssistantMacGrant.issue(a.id, a.pin)
    check(original.registration != reissued.registration)
    check(original.permits(original, a.id, a.pin))
    check(!original.permits(null, a.id, a.pin))
    check(!original.permits(original, null, null))
    check(!original.permits(other, b.id, b.pin))
    check(!original.permits(original, a.id, b.pin))
    check(!original.permits(original, b.id, a.pin))
    check(!original.permits(reissued, a.id, a.pin))
    for (invalid in listOf(null, "", "a", "z".repeat(64))) {
        check(!AssistantMacGrant.matchesHost(invalid, invalid))
        check(runCatching { AssistantMacGrant.issue(a.id, invalid) }.isFailure)
    }

    val queued = AssistantMacDispatch(original)
    check(!a.accept(queued, original)) // No lease yet.
    check(queued.updateLease(200, true))
    val oldAddress = a.address
    a.address = "192.168.1.4"
    b.address = oldAddress
    check(a.name == b.name && !b.accept(queued, original))
    check(a.accept(queued, original)) // Metadata fetch.
    check(!a.accept(queued, null)) // Revoked before input.
    check(!a.accept(queued, other))
    check(!a.accept(queued, reissued))
    a.online = false
    check(listOf(b, a).none { it.accept(queued, original) })
    check(listOf(b).none { it.accept(queued, other) }) // Removed while queued.

    val rescanned = FakeMac("A-new", a.pin, a.address)
    val paired = listOf(a, b).filterNot { AssistantMacGrant.matchesHost(rescanned.pin, it.pin) } + rescanned
    check(paired == listOf(b, rescanned))
    check(!rescanned.accept(queued, original))
    val fresh = AssistantMacGrant.issue(rescanned.id, rescanned.pin)
    check(!rescanned.accept(queued, fresh))
    val freshJob = AssistantMacDispatch(fresh)
    check(freshJob.updateLease(200, true) && rescanned.accept(freshJob, fresh))

    for ((code, confirmed) in listOf(401 to true, 503 to true, 200 to false, 0 to false)) {
        val job = AssistantMacDispatch(original)
        check(job.updateLease(200, true))
        check(!job.updateLease(code, confirmed))
        check(!job.updateLease(200, true)) // A late heartbeat cannot revive it.
        check(!job.permits(original, a.id, a.pin))
    }
    check(a.calls == 1 && b.calls == 0 && rescanned.calls == 1)
    println("Assistant grant, identity, re-pairing and lease tests passed; wrong-Mac calls: 0")
}
