package com.openmausbot.android

import com.google.gson.JsonParser
import java.io.File
import java.net.InetAddress
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.Base64
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

private fun refuse(why: String, block: () -> Unit) {
    check(runCatching(block).isFailure) { "Accepted $why" }
}

private fun tlsFixture(path: String) {
    val password = "fixture-only".toCharArray()
    val keys = KeyStore.getInstance("PKCS12").apply { File(path).inputStream().use { load(it, password) } }
    fun certificate(alias: String) = keys.getCertificate(alias) as X509Certificate
    fun fingerprint(cert: X509Certificate) =
        MessageDigest.getInstance("SHA-256").digest(cert.encoded).joinToString("") { "%02x".format(it) }
    val valid = certificate("valid")
    val expired = certificate("expired")
    val trust = PhoneRelayTrust(fingerprint(valid))
    trust.checkServerTrusted(arrayOf(valid), "EC")
    refuse("untrusted leaf") { PhoneRelayTrust("0".repeat(64)).checkServerTrusted(arrayOf(valid),"EC") }
    refuse("expired pinned leaf") { PhoneRelayTrust(fingerprint(expired)).checkServerTrusted(arrayOf(expired),"EC") }
    refuse("client certificate") { trust.checkClientTrusted(arrayOf(valid),"EC") }
    refuse("empty peer") { trust.checkServerTrusted(emptyArray(),"EC") }
    refuse("bad pin") { PhoneRelayTrust("abc") }
    keys.deleteEntry("expired") // Ephemeral in-memory test store only.
    val km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, password) }
    val server = SSLContext.getInstance("TLS").apply { init(km.keyManagers, null, null) }
    // Test process only: encrypted loopback handshake. No production route, HTTP or user data.
    fun handshake(pin: PhoneRelayTrust): Boolean {
        val client = SSLContext.getInstance("TLS").apply { init(null, arrayOf(pin), null) }
        val address = InetAddress.getLoopbackAddress()
        val pool = Executors.newSingleThreadExecutor()
        try {
            (server.serverSocketFactory.createServerSocket(0, 1, address) as SSLServerSocket).use { socket ->
                socket.soTimeout = 4_000
                val peer = pool.submit<Boolean> {
                    runCatching {
                        (socket.accept() as SSLSocket).use { it.soTimeout = 4_000; it.startHandshake() }
                    }.isSuccess
                }
                val connected = runCatching {
                    (client.socketFactory.createSocket(address, socket.localPort) as SSLSocket).use {
                        it.soTimeout = 4_000
                        it.startHandshake()
                    }
                }.isSuccess
                val accepted = peer.get(6, TimeUnit.SECONDS)
                return connected && accepted
            }
        } finally { pool.shutdownNow() }
    }
    check(handshake(trust))
    check(!handshake(PhoneRelayTrust("0".repeat(64))))
    val address = PhoneRelayNetwork.target("https://192.168.5.23:4312")
    for (op in PhoneRelayNetwork.Operation.values()) {
        check(PhoneRelayNetwork.endpoint(address, op).toString() ==
            "https://192.168.5.23:4312/api/companion/phone/relay/" + op.route)
    }
    for (bad in listOf("http://10.2.1.1", "https://127.0.0.1", "https://example.org",
        "https://192.168.5.23/a", "https://192.168.5.23:34?q", "https://user@10.1.1.1", "https://8.8.8.8")) {
        refuse("untrusted URL $bad") { PhoneRelayNetwork.endpoint(bad, PhoneRelayNetwork.Operation.POLL) }
    }
    println("PASS JVM TLS loopback good/bad pin; expired/empty cert and changed LAN destination refused")
}

fun main(args: Array<String>) {
    val roles = com.openmausbot.android.feature.flutter.PhoneRelayChatProjection
    check(roles.role("m1", "text", "bot", false, false) == "assistant")
    check(roles.role("m2", "text", "user", false, false) == "user")
    check(roles.role("m3", "text", "assistant", false, false) == "assistant")
    check(roles.role("m4", "text", "system", false, false) == null)
    check(roles.role("m5", "activity", "bot", false, false) == null)
    check(roles.role("m6", "text", "bot", true, false) == null)
    check(roles.role("m7", "text", "bot", false, true) == null)
    check(roles.role("../other", "text", "bot", false, false) == null)
    check(roles.confirmedDecision("allow", true, "allowed-once"))
    check(roles.confirmedDecision("deny", true, "rejected"))
    for (decision in listOf("allow", "deny")) for (outcome in listOf(null, "unavailable", "answered", "allowed-session", "allowed-always")) {
        check(!roles.confirmedDecision(decision, true, outcome))
    }
    check(!roles.confirmedDecision("deny", true, "allowed-once"))
    check(!roles.confirmedDecision("allow", "true", "allowed-once"))
    println("PASS true runtime bot/user text reachable, system/tool/card/invalid ids filtered")

    tlsFixture(args[0])
    var elapsed = 420L
    val guard = PhoneRelayGuard { elapsed }
    val mac = "selected_mac"
    val scope = PhoneSnapshotConsent.scope(mac, "phone", "pairing", "generation1")
    val changed = PhoneSnapshotConsent.scope(mac, "phone", "pairing", "generation2")
    val records = JsonParser.parseString(File(args[1]).readText()).asJsonArray
    check(records.size() == 20)
    for (row in records) {
        val data = row.asJsonObject
        val id = data["id"].asString
        val kind = data["kind"].asString
        val body = data["body"].asJsonObject.entrySet().associate { (k,v) -> k to v.asString }
        val request = mapOf("id" to id, "kind" to kind, "body" to body, "remainingMs" to data["remainingMs"].asInt)
        val poll = guard.start(mac)
        elapsed += 50
        check(guard.bind(poll, scope, "numeric", request)["remainingMs"] == 89950)
        refuse("no local positive approval") { guard.consume(mac,id,kind,scope) }
        refuse("success before approval") { guard.finishing(mac,id,"ok",scope) }
        refuse("parallel poll") { guard.start(mac) }
        refuse("wrong pairing") { guard.confirming("other",id,scope) }
        refuse("wrong request id") { guard.confirming(mac,"other",scope) }
        val permission = guard.confirming(mac,id,scope)
        refuse("consume before server check") { guard.consume(mac,id,kind,scope) }
        check(guard.approved(permission, elapsed, 89_940))
        refuse("changed kind") { guard.consume(mac,id,"other",scope) }
        refuse("unconsumed permission") { guard.finishing(mac,id,"ok",scope) }
        check(guard.consume(mac,id,kind,scope) == body)
        refuse("replayed execution") { guard.consume(mac,id,kind,scope) }
        guard.executing(mac,id,scope)
        refuse("no native result") { guard.finishing(mac,id,"ok",scope) }
        val mutable = mutableMapOf("id" to "reviewed")
        val output = PhoneRelayResult.checked(mapOf("items" to listOf(mutable)), "pairing", "session")
        guard.record(mac,id,scope,output)
        mutable["id"] = "modified"
        refuse("result replacement") { guard.record(mac,id,scope,emptyMap()) }
        val completion = guard.finishing(mac,id,"ok",scope)
        check(completion.result == mapOf("items" to listOf(mapOf("id" to "reviewed"))))
        refuse("replayed reply") { guard.finishing(mac,id,"ok",scope) }
        guard.end(completion)
        refuse("replayed callback") { guard.verify(completion) }
        refuse("unexpected path field") { PhoneRelayRequest.validated(request + ("body" to (body + ("path" to "file")))) }
    }
    println("PASS 20 production TS Companion requests -> Kotlin validator, subject/scope, approval/check/consume, immutable native reply, replay fences")

    val id = UUID.randomUUID().toString()
    fun envelope(kind: String, body: Map<String, String>) =
        mapOf("id" to id, "kind" to kind, "body" to body, "remainingMs" to 90000)
    val original = envelope("task.list", emptyMap())
    fun waiting() = guard.start(mac).also { guard.bind(it,scope,"numeric",original) }
    val stale = guard.start(mac)
    val old = guard.generation()
    guard.close(mac)
    check(guard.generation() != old)
    refuse("late poll") { guard.bind(stale, scope, "numeric", original) }
    waiting()
    refuse("workspace switch") { guard.confirming(mac,id,changed) }
    refuse("previous generation revived") { guard.confirming(mac,id,scope) }
    waiting()
    guard.end(guard.finishing(mac,id,"denied",scope))
    waiting()
    val checkLease = guard.confirming(mac,id,scope)
    val disconnection = guard.disconnect(mac)
    refuse("late check after disconnect") { guard.approved(checkLease,elapsed,5000) }
    guard.end(disconnection)
    waiting()
    elapsed += 90000
    refuse("expired") { guard.confirming(mac,id,scope) }
    waiting()
    val shortLease = guard.confirming(mac,id,scope)
    guard.approved(shortLease,elapsed,100)
    elapsed += 100
    refuse("remote TTL shortened") { guard.consume(mac,id,"task.list",scope) }
    waiting()
    guard.approved(guard.confirming(mac,id,scope),elapsed,1000)
    val pool = Executors.newFixedThreadPool(8)
    try {
        val calls = (1..100).map { pool.submit<Boolean> { runCatching { guard.consume(mac,id,"task.list",scope) }.isSuccess } }
        check(calls.count { it.get() } == 1)
    } finally { pool.shutdownNow() }
    refuse("scope changed mid-operation") { guard.executing(mac,id,changed) }
    refuse("finish after revoked scope") { guard.finishing(mac,id,"ok",scope) }
    println("PASS pause, disconnect, late reply, device/epoch change, TTL shortening, 100 concurrent consumers -> exactly one")

    fun raw(size: Int) = Base64.getEncoder().encodeToString(ByteArray(size))
    fun file(name: String, data: String) = PhoneRelayRequest.validated(envelope("file.write", mapOf("name" to name,"data" to data)))
    file("sample.txt",raw(256 * 1024))
    refuse("file too large") { file("sample.txt",raw(256 * 1024 + 1)) }
    refuse("noncanonical base64") { file("sample.txt","Zh==") }
    refuse("path") { file("../x","") }
    refuse("control chars") { file("a\u0000","") }
    refuse("extra method") { PhoneRelayRequest.validated(envelope("unknown",emptyMap())) }
    refuse("negative ttl") { PhoneRelayRequest.validated(original + ("remainingMs" to -1)) }
    refuse("invalid UUID") { PhoneRelayRequest.validated(original + ("id" to "fake")) }
    refuse("nested grant") { PhoneRelayRequest.validated(original + ("approved" to true)) }
    fun safe(value: Any?) = PhoneRelayResult.checked(mapOf("items" to value),"pair-fixture","session-fixture")
    safe(listOf(mapOf("id" to "id","title" to "已确认","optional" to null)))
    refuse("embedded pairing") { safe("text pair-fixture") }
    refuse("embedded session") { safe("session-fixture") }
    refuse("credential fields") { safe(listOf(mapOf("accessToken" to "hidden"))) }
    refuse("unbounded result") { safe(List(2001) { 1 }) }
    refuse("unbounded depth") { safe((1..12).fold(0 as Any) { value,_ -> listOf(value) }) }
    println("PASS file/name/base64/size, invalid actions, unknown metadata, result and credential filters")
}
