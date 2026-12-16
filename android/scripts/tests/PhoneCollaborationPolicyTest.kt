package com.openmausbot.android

import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

private fun rejects(block: () -> Unit) {
    check(runCatching(block).isFailure)
}

fun main() {
    val binding = PhoneSnapshotConsent.scope("mac", "phone", "pairing generation", "workspace")
    val scopes = listOf("chat","files","tasks","terminal")
    fun grant(mac: String = "mac", rights: List<String> = scopes, hours: Int = 1) =
        PhoneCollaborationGrant(mac,"phone",42,UUID.randomUUID().toString(),1000,100,3,hours,rights,binding)
    val first = grant()
    check(first.boundTo("mac","phone",42,binding))
    check(!first.boundTo("mac","phone",43,binding))
    check(!first.boundTo("mac","other",42,binding))
    check(!first.boundTo("other","phone",42,binding))
    check(!first.boundTo("mac","phone",42,PhoneSnapshotConsent.scope("changed")))
    first.bindingCopy().fill(0)
    check(first.boundTo("mac","phone",42,binding))
    check(first.remaining(1000,100,3) == 3_600_000L)
    check(first.remaining(1000,3_600_099,3) == 1L)
    check(first.remaining(3_600_999,100,3) == 1L)
    check(first.remaining(999,150,3) == 0L)
    check(first.remaining(1500,99,3) == 0L)
    check(first.remaining(1500,150,4) == 0L)
    check(first.remaining(first.expiresAt,110,3) == 0L)
    check(first.remaining(1000,3_600_100,3) == 0L)
    check(grant(hours=720).remaining(1000,100,3) == 2_592_000_000L)
    rejects { grant(hours=0) }
    rejects { grant(hours=721) }
    rejects { grant(rights=emptyList()) }
    rejects { grant(rights=listOf("chat","chat")) }
    rejects { grant(rights=listOf("unknown")) }
    for (kind in listOf("chat.read","chat.progress","chat.stop","chat.anchor","chat.draft","chat.send","chat.attach",
                         "file.list","file.read","file.write","task.list","notice.list","terminal.read","search.read")) {
        check(first.permits(kind))
    }
    for (kind in listOf("terminal.input","photo.capture","photo.recent","chat.photo","chat.file",
                         "clipboard.offer","clipboard.read","notice.decide","shell","unknown")) {
        check(!first.permits(kind))
    }
    for (missing in listOf("chat","files","tasks")) check(!grant(rights=scopes - missing).permits("search.read"))
    val reduced = grant(rights=listOf("chat"))
    check(reduced.permits("chat.send") && !reduced.permits("file.list") && !reduced.permits("terminal.read"))
    println("PASS strict pairing, credential fingerprint, scope matrix, wall+monotonic expiry, reboot and invalid durations")
    val runs = PhoneCollaborationRuns()
    runs.start(first)
    rejects { runs.start(first) }
    val resume = first.resume()
    check(resume.id != first.id && resume.expiresAt == first.expiresAt)
    val other=grant("other")
    runs.start(other)
    val checkLate = CountDownLatch(1)
    val pool=Executors.newSingleThreadExecutor()
    try {
        val late=pool.submit<Boolean> {
            checkLate.await()
            runs.current(first) || runs.current(resume)
        }
        check(runs.remove("mac") === first)
        runs.start(resume)
        check(!runs.current(first))
        runs.remove("mac")
        runs.start(reduced)
        checkLate.countDown()
        check(!late.get())
    } finally {
        checkLate.countDown()
        pool.shutdownNow()
    }
    check(runs.current(reduced) && runs.current(other))
    check(!runs.current(grant()))
    runs.list().forEach { runs.remove(it.mac) }
    check(runs.isEmpty())
    println("PASS revoke/re-grant in flight, generation isolation, peer isolation, downgrade, no expiry extension")
    fun unread(held: Boolean=false, busy: Boolean=false, stamp:Long=123,
               anchor:String?="m1", now:Long=1_001L) =
        PhoneReadReceipt.unread(true,held,busy,stamp,"123:m1:1000",anchor,now)
    check(!unread())
    check(unread(held=true))
    check(unread(busy=true))
    check(unread(stamp=124))
    check(unread(anchor="m2"))
    check(unread(now=999))
    check(unread(now=86_401_001))
    println("PASS manual unread precedence over exact read, newer version, busy reply, moved anchor and expired receipt")
    val manual=PhoneRelayGuard { 44L }
    val beforePause=manual.start("mac")
    manual.pause()
    val pausedEpoch=manual.generation()
    rejects { manual.verify(beforePause) }
    rejects { manual.start("mac") }
    rejects { manual.start("other") }
    manual.close()
    rejects { manual.resume("mac",pausedEpoch) }
    manual.resume("mac",manual.generation())
    check(!manual.blocked("mac") && manual.blocked("other"))
    rejects { manual.verify(beforePause) }
    val after=manual.start("mac")
    manual.pause()
    rejects { manual.verify(after) }
    rejects { manual.start("mac") }
    println("PASS privacy blocks future polls, old callbacks, stale resume, other peers, and repeated pause")
    val policy=PhoneCollaborationPolicy
    val waits=(1..8).map { policy.waitMs(true,false,it,false) }
    check(waits == listOf(2000L,4000L,8000L,16000L,32000L,60000L,60000L,60000L))
    check(policy.waitMs(false,true,0,true) == 60_000L)
    check(policy.waitMs(true,true,0,false) < policy.waitMs(true,false,0,false))
    check(policy.waitMs(true,false,0,true) < policy.waitMs(true,false,0,false))
    println("PASS Wi-Fi gating schedule, exponential retry, charging and interactive cadence (policy, not measured power)")
    val chat = mapOf("botId" to "bot","threadId" to "thread")
    fun parse(kind:String, fields:Map<String,String>) = PhoneRelayRequest.validated(
        mapOf("id" to UUID.randomUUID().toString(),"kind" to kind,"remainingMs" to 1999,"body" to fields))
    val send = chat + mapOf("text" to "hi", "clientId" to "moze_" + "f".repeat(64))
    parse("chat.send",send)
    val progress = chat + ("cursor" to "")
    val stop = chat + ("runId" to "a".repeat(64))
    parse("chat.progress",progress)
    parse("chat.progress",chat + ("cursor" to "1".repeat(64)))
    parse("chat.stop",stop)
    for (kind in listOf("chat.progress", "chat.stop")) {
        val key = if (kind == "chat.progress") "cursor" else "runId"
        check(reduced.permits(kind))
        check(!grant(rights = scopes - "chat").permits(kind))
        rejects { parse(kind, chat) }
        rejects { parse(kind, chat + (key to "a".repeat(64)) + ("turnId" to "raw")) }
        for (invalid in listOf("a".repeat(63), "a".repeat(65), "A".repeat(64), "raw")) {
            rejects { parse(kind, chat + (key to invalid)) }
        }
    }
    rejects { parse("chat.stop", chat + ("runId" to "")) }
    var now = 1_000L
    val transport = PhoneRelayGuard { now }
    val lease = transport.start("mac")
    now += 10_000L
    val inbound = parse("chat.progress", progress)
    check(transport.bind(lease, binding, "peer", inbound, receivedPoll = true)["remainingMs"] == 1999)
    val incomingId = inbound.getValue("id") as String
    val serving = transport.confirming("mac", incomingId, binding)
    check(transport.approved(serving, now, 240))
    check(transport.consume("mac", incomingId, "chat.progress", binding) == progress)
    now += 240L
    rejects { transport.executing("mac", incomingId, binding) }
    val ceiling = transport.start("mac")
    now += 89_990L
    check(transport.bind(ceiling, binding, "peer", inbound, receivedPoll = true)["remainingMs"] == 10)
    println("PASS chat-only progress and stop, strict cursor, delayed poll timing, CHECK cap, hard expiry")
    rejects { parse("chat.send", send + ("clientId" to "bad")) }
    rejects { parse("chat.photo",send + ("photoId" to "invalid")) }
    rejects { parse("chat.file",send + mapOf("name" to "../bad","data" to "YQ==")) }
    rejects { parse("search.read",mapOf("query" to "a\u2066b")) }
    rejects { parse("search.read",mapOf("query" to "z".repeat(121))) }
    rejects { parse("photo.recent",mapOf("path" to "anywhere")) }
    println("PASS sender IDs, no delegated photo/clipboard/PTY writes, search control and path exclusions")
}
