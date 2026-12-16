package com.openmausbot.android

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.URI
import java.security.cert.Certificate
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection

// Android-independent transport fixture. It neither opens a LAN socket nor
// asserts real power/FPS. Real certificate tests live in PhoneRelayGuardTest.
private class Reply(
    private val status: Int,
    private val waitForClose: Boolean = false,
) : HttpsURLConnection(URI("https://192.168.3.9:4567").toURL()) {
    val reading = CountDownLatch(1)
    val shut = CountDownLatch(1)
    val payload = ByteArrayOutputStream()
    override fun getCipherSuite() = "synthetic"
    override fun getLocalCertificates(): Array<Certificate>? = null
    override fun getServerCertificates(): Array<Certificate> = emptyArray()
    override fun usingProxy() = false
    override fun connect() {}
    override fun disconnect() { shut.countDown() }
    override fun getOutputStream() = payload
    override fun getInputStream() = ByteArrayInputStream("{}".toByteArray())
    override fun getContentLengthLong() = 2L
    override fun getContentType() = "application/json"
    override fun getResponseCode(): Int {
        reading.countDown()
        if (waitForClose) check(shut.await(3, TimeUnit.SECONDS))
        return status
    }
}

private fun send(
    fixture: Reply, wait: Int?, sessions: PhoneRelayCalls = PhoneRelayCalls(),
    op: PhoneRelayNetwork.Operation = PhoneRelayNetwork.Operation.POLL, checkCurrent: () -> Unit = {},
) = PhoneRelayNetwork.post(
    "https://192.168.3.9:4567", op, "1".repeat(64), "omb_" + "a".repeat(43),
    "{}".toByteArray(), { fixture }, sessions, wait, checkCurrent,
)

fun main() {
    val plan = PhoneCollaborationTransportPolicy
    check(plan.pollMs(100_000, false, false) == 0)
    check(plan.pollMs(100_000, true, false) == 10_000)
    check(plan.pollMs(9_900, true, false) == 9_400)
    check(plan.pollMs(500, true, false) == 0)
    check(plan.pollMs(100_000, true, true) == 0)
    check(plan.idleMs(10_000, 2, true, false) == 0L)
    check(plan.idleMs(10_000, 10_013, false, false) == 0L)
    check(plan.idleMs(10_000, 10, false, false) == 500L)
    check(plan.idleMs(0, 2, false, false) == 0L)
    check(plan.idleMs(0, 1, false, true) == 750L)
    check((1..8).map(plan::retryMs) == listOf(250L, 500L, 1000L, 2000L, 4000L, 8000L, 8000L, 8000L))
    println("PASS initial handshake, 10s deferred idle poll, receipt-to-next-job no sleep, grant bounds, legacy and hot-loop protection, retry cap")

    val radio = PhoneRadioPolicy
    fun lease(api: Int, dark: Long? = null, work: Long? = 100_000L,
              remaining: Long = 99_000L, allowed: Boolean = true, saver: Boolean = false) =
        radio.lease(api, 101_000, work, dark, remaining, allowed, saver)
    val off = PhoneRadioPolicy.Lease(PhoneRadioPolicy.Mode.NONE, 0)
    for (api in 26..37) {
        check(lease(api, work = null) == off)
        check(lease(api, work = 81_000L) == off)
        check(lease(api, work = 111_000L) == off)
        check(lease(api, dark = 1_000L) == off)
        check(lease(api, dark = 89_000L) == off)
        check(lease(api, saver = true) == off)
        check(lease(api, remaining = 0L) == off)
        check(lease(api, allowed = false) == off)
        check(lease(api, remaining = 234L).ttlMs == 234L)
        check(lease(api).ttlMs == 19_000L)
        check(lease(api).mode == if (api < 29) PhoneRadioPolicy.Mode.NORMAL else PhoneRadioPolicy.Mode.LOW_LATENCY)
        if (api >= 34) check(lease(api, 100_000L) == off) else {
            check(lease(api, 90_000L).ttlMs == 1_000L)
            check(lease(api, 90_000L).mode ==
                if (api < 29) PhoneRadioPolicy.Mode.NORMAL else PhoneRadioPolicy.Mode.HIGH_PERF)
        }
    }
    println("PASS API 26..37 radio policy: no work/no grant, stale, revoked, bounded screen off, 34+ foreground-only, power saver")

    fun failure(status: Int, wait: Int?) = runCatching { send(Reply(status), wait) }.exceptionOrNull()
    for (wait in listOf(null, 0, 10_000)) {
        check(failure(401, wait) is PhoneRelayUnauthorized)
        check(failure(403, wait) is PhoneRelayUnauthorized)
        check(failure(409, wait) is PhoneRelayPaused)
        check((failure(400, wait) is PhoneRelayLegacy) == (wait == 0))
        check(failure(503, wait) is IllegalStateException)
    }
    check(failure(200, 10_001) is IllegalArgumentException)
    check(failure(200, -1) is IllegalArgumentException)
    check(runCatching { send(Reply(200), 1000, op = PhoneRelayNetwork.Operation.CHECK) }.isFailure)
    val deferred = Reply(200)
    check(send(deferred, 10_000) == "{}")
    check(deferred.readTimeout == 15_000 && deferred.connectTimeout == 3_000)
    check(!deferred.instanceFollowRedirects && !deferred.useCaches)
    check(deferred.payload.toString() == "{}" && deferred.shut.count == 0L)
    val manual = Reply(200)
    send(manual, null)
    check(manual.readTimeout == 7_000)
    println("PASS 400 only on zero-wait probe; pause and auth keep their types; deferred timeout, no redirects, manual behavior unchanged")

    val pool = Executors.newFixedThreadPool(2)
    try {
        for (status in listOf(200, 400, 401, 403, 409)) {
            val live = AtomicBoolean(true)
            val active = PhoneRelayCalls()
            val waiter = Reply(status, true)
            val old = pool.submit<Throwable?> {
                runCatching { send(waiter, 10_000, active) { check(live.get()) { "retired" } } }.exceptionOrNull()
            }
            check(waiter.reading.await(2, TimeUnit.SECONDS))
            live.set(false)
            val close = active.retire()
            val late = Reply(200)
            check(runCatching { send(late, 10_000, active) }.isFailure)
            check(late.payload.size() == 0 && late.shut.count == 0L)
            // New generation can run while the old socket is still pending.
            check(send(Reply(200), 10_000) == "{}")
            close()
            check(old.get(2, TimeUnit.SECONDS)?.message == "retired")
            active.retire().invoke()
        }
    } finally { pool.shutdownNow() }
    println("PASS revoked or switched WLAN cancels pending call, forbids reattach, ignores stale data/auth rejection, replacement is independent")
}
