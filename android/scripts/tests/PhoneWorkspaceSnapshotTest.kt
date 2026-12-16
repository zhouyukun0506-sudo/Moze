package com.openmausbot.android

import java.net.InetAddress
import java.util.concurrent.Executors

private fun denied(why: String, action: () -> Unit) {
    check(runCatching(action).isFailure) { "did not reject $why" }
}

fun main(args: Array<String>) {
    var now = 50L
    val gate = PhoneSnapshotConsent { now }
    val identity = listOf("mac", "paired-subject", "name", "https://10.0.0.2", "pin", "bearer", "local-session", "12")
    fun digest(binding: List<String>) = PhoneSnapshotConsent.scope(*binding.toTypedArray())
    val selected = digest(identity)
    check(!digest(listOf("a", "bc")).contentEquals(digest(listOf("ab", "c"))))
    val body = "reviewed preview".toByteArray()
    denied("no preview") { gate.claim("wrong", selected) }
    for (i in identity.indices) {
        val ticket = gate.prepare(selected, body)
        val changed = digest(identity.toMutableList().apply { this[i] += "-changed" })
        denied("scope swap at $i") { gate.claim(ticket, changed) }
        denied("old pairing revived $i") { gate.claim(ticket, selected) }
        val ticket2 = gate.prepare(selected, body)
        gate.claim(ticket2, selected)
        denied("scope changed after handshake $i") { gate.verify(ticket2, changed, body) }
    }
    val wrongBody = gate.prepare(selected, body)
    denied("preview alone") { gate.verify(wrongBody, selected, body) }
    gate.claim(wrongBody, selected)
    denied("different data since preview") { gate.verify(wrongBody, selected, "updated".toByteArray()) }
    val older = gate.prepare(selected, body)
    val newer = gate.prepare(selected, body)
    check(!gate.cancel(older))
    denied("superseded") { gate.claim(older, selected) }
    check(gate.cancel(newer))
    denied("cancelled") { gate.claim(newer, selected) }
    val expired = gate.prepare(selected, body)
    now += 90_000L
    denied("expired") { gate.claim(expired, selected) }
    val session = gate.prepare(selected, body)
    val pool = Executors.newFixedThreadPool(8)
    try {
        val attempts = (1..100).map { pool.submit<Boolean> { runCatching { gate.claim(session, selected) }.isSuccess } }
        check(attempts.count { it.get() } == 1)
    } finally {
        pool.shutdownNow()
    }
    gate.verify(session, selected, body)
    check(gate.cancel(session))
    denied("consumed") { gate.verify(session, selected, body) }
    println("PASS one-shot, 100 concurrent confirms, expiry, preview content, cancellation, 8 binding changes before/after grant")

    val projection = PhoneSnapshotRows()
    val hidden = mapOf("id" to "private_bot", "sidebarHidden" to true)
    check(projection.bot(hidden) == null)
    check(projection.bot(mapOf("id" to "omb_123456789")) == null)
    check(projection.bot(mapOf("id" to "unused", "private" to true)) == null)
    check(projection.bot(mapOf("id" to "../no")) == null)
    val id = checkNotNull(projection.bot(mapOf(
        "id" to "studio", "name" to "工作室", "soul" to "SECRET", "modelSelection" to "SECRET",
        "avatarUrl" to "SECRET", "apiKey" to "SECRET", "messages" to "SECRET", "password" to "SECRET",
    )))
    val sample = mapOf("threadId" to "t2", "title" to "天气 🌤️", "updatedAt" to 440L, "unread" to true,
        "activity" to "working", "messages" to "SECRET", "draft" to "SECRET", "path" to "SECRET")
    projection.thread("unregistered", sample)
    for (skip in listOf("archivedAt", "private", "outside", "shared", "sharedChat", "botApi", "closedBy", "hidden")) {
        projection.thread(id, sample + (skip to true))
    }
    check(projection.rows.size == 1)
    projection.thread(id, sample)
    projection.thread(id, sample + ("title" to "duplicate"))
    check(projection.rows.size == 2)
    check(projection.rows.all { it.keys == setOf("id","title","botId","busy","unread","updatedAt","kind") })
    check("SECRET" !in projection.rows.toString())
    check(projection.rows.last().let { it["id"] == "t2" && it["botId"] == "studio" &&
        it["updatedAt"] == 440L && it["busy"] == true && it["unread"] == true })
    val longUnicode = "字".repeat(99) + "🦉"
    check(PhoneSnapshotRows.label(longUnicode) == "字".repeat(99))
    check(PhoneSnapshotRows.label("a\n\u202eb") == "a b")
    for (text in listOf("Bearer test", "token:abc", "file:///tmp/f", "sk-12345678", "/home/user/x", "c:\\test", "content://x", "api_key=value")) {
        check(PhoneSnapshotRows.label(text) == "已隐藏标题") { "unmasked sensitive preview" }
    }
    projection.thread(id, mapOf("threadId" to "t3", "title" to "label", "updatedAt" to Long.MAX_VALUE))
    check(projection.rows.last()["updatedAt"] == 0L)
    repeat(200) { projection.thread(id, sample + ("threadId" to "x$it")) }
    check(projection.rows.size == 100 && projection.truncated)
    if (args.size == 1) {
        // Test-side serialization only: consume real projected fields with the production TS parser.
        val snapshot = mapOf("v" to 1, "deviceId" to "fixture_phone",
            "snapshotId" to java.util.UUID.randomUUID().toString(), "rows" to projection.rows)
        java.io.File(args[0]).writeText(com.google.gson.Gson().toJson(snapshot))
    }
    println("PASS projection fields only, hidden/private/archived, Unicode bounds, duplicate IDs, secret/path redaction, 100-row cap")

    val peer = "synthetic_phone"
    val nonce = "synthetic_snapshot"
    val challenge = mapOf("v" to 1, "deviceId" to peer, "available" to true)
    val sent = mapOf("v" to 1, "deviceId" to peer, "snapshotId" to nonce, "accepted" to true)
    check(PhoneSnapshotReceipt.ready(peer, challenge))
    check(PhoneSnapshotReceipt.accepted(peer, nonce, sent))
    check(!PhoneSnapshotReceipt.ready(peer, sent))
    check(!PhoneSnapshotReceipt.accepted(peer, nonce, challenge))
    for (change in listOf("v" to "1", "v" to 0, "deviceId" to "wrong", "unknown" to true)) {
        check(!PhoneSnapshotReceipt.ready(peer, challenge + change))
        check(!PhoneSnapshotReceipt.accepted(peer, nonce, sent + change))
    }
    check(!PhoneSnapshotReceipt.ready(peer, challenge + ("available" to "true")))
    check(!PhoneSnapshotReceipt.ready(peer, challenge + ("available" to false)))
    check(!PhoneSnapshotReceipt.accepted(peer, nonce, sent + ("accepted" to 1)))
    check(!PhoneSnapshotReceipt.accepted(peer, "stale", sent))
    println("PASS preflight/receipt: strict booleans, exact version, subject, snapshot and allowed fields")

    val suffix = "/api/companion/phone/snapshot"
    for (ip in listOf("10.1.2.3", "172.16.0.1", "192.168.0.2")) {
        check(PhoneSnapshotLan.target("https://$ip:19010/") == "https://$ip:19010$suffix")
    }
    val local = InetAddress.getByAddress(byteArrayOf(10, 2, 3, 4))
    val public = InetAddress.getByAddress(byteArrayOf(8, 8, 8, 8))
    check(PhoneSnapshotLan.target("https://office.local") { listOf(public, local) } == "https://10.2.3.4$suffix")
    denied("public .local result") { PhoneSnapshotLan.target("https://mac.local") { listOf(public) } }
    for (bad in listOf("http://10.1.2.3", "https://127.0.0.1", "https://8.8.8.8", "https://172.32.0.1",
        "https://192.168.1.2#@", "https://10.0.0.1?x=1", "https://bob@10.0.0.1",
        "https://10.1.2.3/api/bots", "https://10.1.2.3/%2e", "https://10.1.2.3:70000",
        "https://10.1.2.3:0", "https://100.64.0.1", "https://192.168.01.001", "https://relay.example")) {
        denied("unsafe LAN target $bad") { PhoneSnapshotLan.target(bad) { listOf(local) } }
    }
    println("PASS saved LAN only, fixed endpoint, no credentials, query, relay, content paths or DNS rebinding")
}
