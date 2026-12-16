package com.openmausbot.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import com.openmausbot.android.feature.flutter.MozePhoneRelayDomains
import com.openmausbot.android.feature.flutter.PhoneRelayFiles
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Explicitly started from the unlocked Android consent surface. This service
 * opens no socket for listening and does not post to a public host. No boot
 * receivers, CPU wake locks, hidden notifications or silent process restarts. */
internal class PhoneCollaborationService : Service() {
    private val pool = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val active = ConcurrentHashMap<PhoneCollaborationGrant, Worker>()
    private val connectivity by lazy { getSystemService(ConnectivityManager::class.java) }
    private val blocked = ConcurrentHashMap.newKeySet<Network>()
    private val suspended = ConcurrentHashMap.newKeySet<Network>()
    private val links = ConcurrentHashMap<Network, String>()
    @Volatile private var darkSince: Long? = null

    private inner class Worker {
        val wake = Channel<Unit>(Channel.CONFLATED)
        @Volatile var session: Session? = null
        fun interrupt(network: Network? = null) {
            session?.takeIf { network == null || it.network == network }?.close()
            wake.trySend(Unit)
        }
    }

    private fun availableWifi() = wifi(this) { it !in blocked && it !in suspended }
    private fun wake() { active.values.forEach { it.wake.trySend(Unit) } }
    private fun disconnect(network: Network) { active.values.forEach { it.interrupt(network) } }

    // Watch the *underlying WLAN*, not just the default network (often a VPN).
    // Android callbacks supply ordered state. No synchronous network lookups
    // here; the IO supervisor revalidates the physical network before use.
    private val networkChanges = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = wake()
        override fun onLost(network: Network) {
            links.remove(network)
            blocked.remove(network)
            suspended.remove(network)
            disconnect(network)
        }
        override fun onBlockedStatusChanged(network: Network, isBlocked: Boolean) {
            if (isBlocked) {
                if (blocked.add(network)) disconnect(network)
            } else if (blocked.remove(network)) wake()
        }
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (Build.VERSION.SDK_INT >= 28 &&
                !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)) {
                if (suspended.add(network)) disconnect(network)
            } else if (suspended.remove(network)) wake()
        }
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
            val signature = properties.interfaceName.orEmpty() + properties.linkAddresses
                .map { it.address.hostAddress.orEmpty() }.sorted().joinToString(",")
            val old = links.put(network, signature)
            if (old == null) wake() else if (signature != old) disconnect(network)
        }
    }
    private val screenChanges = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> if (darkSince == null) darkSince = SystemClock.elapsedRealtime()
                Intent.ACTION_SCREEN_ON -> darkSince = null
            }
            active.values.forEach { it.session?.radio?.refresh() }
            wake()
        }
    }

    override fun onCreate() {
        super.onCreate()
        if (getSystemService(PowerManager::class.java)?.isInteractive != true)
            darkSince = SystemClock.elapsedRealtime()
        runCatching {
            val request = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build()
            connectivity?.registerNetworkCallback(request, networkChanges)
        }.onFailure { runCatching { connectivity?.registerDefaultNetworkCallback(networkChanges) } }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        }
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(screenChanges, filter, Context.RECEIVER_NOT_EXPORTED)
            else @Suppress("DEPRECATION") registerReceiver(screenChanges, filter)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == PAUSE) {
            PhoneCollaboration.pauseAll(this)
            stopSelfResult(startId)
            return START_NOT_STICKY
        }
        val grants = PhoneCollaboration.running()
        try {
            check(grants.isNotEmpty() && canNotify(this))
            val stop = PendingIntent.getService(this, 501,
                Intent(this, PhoneCollaborationService::class.java).setAction(PAUSE),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val notification = Notification.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle("Moze · 设备协同已开启")
                .setContentText("仅通过 Wi-Fi 与已授权电脑协同，锁屏期间也可访问。")
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setOngoing(true).setOnlyAlertOnce(true).setShowWhen(false)
                .addAction(Notification.Action.Builder(null, "暂停全部", stop).build()).build()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else startForeground(NOTIFICATION, notification)
            for (grant in grants) {
                val worker = Worker()
                if (active.putIfAbsent(grant, worker) != null) continue
                if (!PhoneCollaboration.observeStop(grant) { worker.interrupt() }) {
                    active.remove(grant, worker)
                    worker.wake.close()
                    continue
                }
                pool.launch {
                    try {
                        collaborate(grant, worker)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        // Unexpected local OS exceptions fail the generation closed.
                        android.util.Log.w("MozeCollabSvc", "collaboration stopped")
                    } finally {
                        worker.interrupt()
                        active.remove(grant, worker)
                        worker.wake.close()
                        PhoneCollaboration.stale(this@PhoneCollaborationService, grant, false)
                    }
                }
            }
        } catch (_: Exception) {
            PhoneCollaboration.stopped(this, grants)
            stopSelfResult(startId)
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?) = null

    override fun onDestroy() {
        // Capture these generations only: a service restart must not stop a new opt-in.
        PhoneCollaboration.stopped(this, active.keys.toList())
        active.values.forEach { it.interrupt() }
        pool.cancel()
        runCatching { unregisterReceiver(screenChanges) }
        runCatching { connectivity?.unregisterNetworkCallback(networkChanges) }
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    /** Network loss and local revoke are independent of a blocking Android
     * HttpsURLConnection read. The retired session cannot consume a late job;
     * a new WLAN does not wait for the old socket's read timeout. */
    private suspend fun collaborate(grant: PhoneCollaborationGrant, worker: Worker) {
        val policy = PhoneCollaborationTransportPolicy
        var failures = 0
        while (PhoneCollaboration.current(grant) && currentCoroutineContext().isActive) {
            val remaining = PhoneCollaboration.left(this, grant)
            if (remaining <= 0) {
                PhoneCollaboration.stale(this, grant, true)
                break
            }
            if (!canNotify(this)) break
            val network = availableWifi()
            if (network == null) {
                failures = 0
                PhoneCollaboration.offline(grant)
                withTimeoutOrNull(minOf(remaining, policy.NO_LINK_RECHECK_MS)) { worker.wake.receive() }
                continue
            }
            val current = Session(grant, network)
            worker.session = current
            val task = pool.async { current.serve() }
            var retry = false
            try {
                // Wake on link, screen or expiry while the independent worker
                // waits on pinned TLS. Cancel even when disconnect() is slow.
                while (PhoneCollaboration.current(grant) && !current.closed.get() &&
                    availableWifi() == network && canNotify(this)) {
                    val left = PhoneCollaboration.left(this, grant)
                    if (left <= 0L) break
                    val finished = withTimeoutOrNull(left) {
                        select<Boolean> {
                            task.onAwait { true }
                            worker.wake.onReceive { false }
                        }
                    }
                    if (finished != false) break
                }
            } catch (e: CancellationException) {
                if (!currentCoroutineContext().isActive) throw e
                retry = !current.closed.get()
            } catch (_: PhoneRelayPaused) {
                if (!current.closed.get()) {
                    PhoneCollaboration.stale(this, grant, false)
                    break
                }
            } catch (_: PhoneRelayUnauthorized) {
                // Only an explicit rejection over a current pinned transport
                // revokes consent. Network loss or timeout never erase pairing.
                if (!current.closed.get()) {
                    PhoneCollaboration.stale(this, grant, true)
                    break
                }
            } catch (_: Exception) {
                retry = !current.closed.get()
            } finally {
                current.close()
                task.cancel()
                worker.session = null
                PhoneCollaboration.offline(grant)
            }
            if (!PhoneCollaboration.current(grant)) break
            if (retry && availableWifi() == network) {
                if (PhoneCollaboration.left(this, grant) <= 0L) continue
                if (!runCatching { grant.boundTo(grant.mac, grant.phone, grant.pairedAt,
                        PhoneWorkspaceRelay.grantBinding(this, grant.mac, grant.phone, grant.pairedAt)) }
                    .getOrDefault(false)) break
                failures = if (current.joined) 1 else (failures + 1).coerceAtMost(10)
                withTimeoutOrNull(minOf(policy.retryMs(failures), PhoneCollaboration.left(this, grant))) {
                    worker.wake.receive()
                }
            } else failures = 0
        }
    }

    private inner class Session(val grant: PhoneCollaborationGrant, val network: Network) {
        private val app get() = this@PhoneCollaborationService.applicationContext
        private val pipe = PhoneRelayPipe(grant, { PhoneCollaboration.left(app, grant) }, network)
        private val id = grant.mac
        val closed = AtomicBoolean()
        val radio = PhoneCollaborationRadio(app) { darkSince }
        @Volatile var joined = false
            private set
        private val snapshots = Channel<Unit>(Channel.CONFLATED)
        private var projection: MozePhoneRelayDomains? = null
        private val domains: MozePhoneRelayDomains
            get() = synchronized(this) {
                check(!closed.get())
                projection ?: MozePhoneRelayDomains(app, if (pipe.legacyMode) null else grant.id,
                    ::epoch).also { projection = it }
            }
        private val files = PhoneRelayFiles(
            epoch = ::epoch,
            approved = { mac, rid, kind, _ ->
                mac == id && grant.permits(kind) &&
                    runCatching { pipe.checkExecuting(app, mac, rid, ::epoch) }.isSuccess
            },
        )

        private fun epoch(): Long {
            check(!closed.get() && PhoneCollaboration.current(grant) && PhoneCollaboration.left(app, grant) > 0)
            check(availableWifi() == network && canNotify(app))
            check(!closed.get())
            return 0L // exact immutable generation is captured by the pipe and this session
        }

        fun close() {
            if (!closed.compareAndSet(false, true)) return
            val disconnect = pipe.retireSession()
            snapshots.close()
            files.close()
            radio.close()
            PhoneCollaboration.releaseTransport { disconnect() }
            PhoneCollaboration.releaseTransport { synchronized(this@Session) { projection }?.close() }
        }

        suspend fun serve() {
            val policy = PhoneCollaborationTransportPolicy
            // One ordered, conflated writer: no accumulating publication jobs and
            // no title metadata request delaying the next command poll.
            val publisher = if (grant.permits("chat.read")) pool.launch {
                // The published index expires after 15s. A 5s debounce plus
                // an unrelated 10s idle poll used to leave no margin at all.
                // Never advertise until the peer confirms this exact grant.
                if (!snapshots.receiveCatching().isSuccess) return@launch
                while (isActive && !closed.get()) {
                    runCatching { PhoneWorkspaceShare.publishGranted(app, grant, network, ::epoch) }
                    val next = withTimeoutOrNull(policy.SIDEBAR_REFRESH_MS) {
                        snapshots.receiveCatching().isSuccess
                    }
                    if (next == false) break // channel closed; null = scheduled refresh
                }
            } else null
            try {
                while (currentCoroutineContext().isActive && !closed.get()) {
                    epoch()
                    val remaining = PhoneCollaboration.left(app, grant)
                    if (remaining <= 500L) {
                        delay(remaining.coerceAtLeast(1L))
                        return
                    }
                    val waitMs = policy.pollMs(remaining, joined, pipe.legacyMode)
                    val start = SystemClock.elapsedRealtime()
                    val poll = pipe.poll(app, id, ::epoch, waitMs)
                    val now = SystemClock.elapsedRealtime()
                    epoch()
                    PhoneCollaboration.seen(grant) { !closed.get() }
                    if (!joined && publisher != null) snapshots.trySend(Unit)
                    joined = true
                    val request = poll["request"] as? Map<*, *>
                    if (request != null) {
                        consume(request)
                        when (request["kind"]) {
                            "chat.anchor", "chat.send", "chat.stop" -> snapshots.trySend(Unit)
                        }
                    }
                    val rest = policy.idleMs(waitMs, now - start, request != null, pipe.legacyMode)
                    if (rest > 0) delay(rest)
                }
            } finally {
                publisher?.cancel()
            }
        }

        private suspend fun consume(request: Map<*, *>) {
            val rid = request.getValueOrThrow("id")
            val kind = request.getValueOrThrow("kind")
            check(grant.permits(kind))
            check(pipe.confirm(app, id, rid, ::epoch))
            val body = pipe.takeConfirmed(app, id, rid, kind, ::epoch)
            // An idle cursor check must not pin the Wi-Fi radio indefinitely.
            if (kind != "chat.progress") radio.work(PhoneCollaboration.left(app, grant))
            fun guard() {
                check(grant.permits(kind))
                pipe.checkExecuting(app, id, rid, ::epoch)
            }
            val pulse = pool.launch {
                while (isActive && !closed.get() && PhoneCollaboration.current(grant)) {
                    delay(5_000)
                    try {
                        pipe.pulse(app, id, rid, ::epoch)
                        PhoneCollaboration.seen(grant) { !closed.get() }
                    } catch (_: PhoneRelayUnauthorized) {
                        if (!closed.get()) PhoneCollaboration.stale(app, grant, true)
                        break
                    } catch (_: Exception) {
                        // No keepalive can authorize a new operation. If an I/O race
                        // loses the lease, CHECK/FINISH remain fail-closed and single-use.
                        break
                    }
                }
            }
            val status = try {
                guard()
                val response = when (kind) {
                    "file.list","file.read","file.write" -> files.execute(app, id, rid, kind, body)
                    "terminal.read" -> withContext(Dispatchers.Main.immediate) {
                        guard()
                        PhoneCollaboration.terminalRead(body["sessionId"] as? String)
                    }
                    "task.list","notice.list" -> {
                        // Do not follow a changed upstream workspace through the general surfaces API.
                        val tasks = PhoneWorkspaceShare.visibleRows(app, grant, ::epoch)
                            .filter { it["kind"] == "thread" }
                            .sortedByDescending { it["updatedAt"] as Long }.take(40)
                        val rows = if (kind == "task.list") tasks.map {
                            mapOf("id" to it["id"], "title" to it["title"],
                                "state" to if (it["busy"] == true) "running" else "idle")
                        } else tasks.filter { it["unread"] == true }.map {
                            mapOf("id" to it["id"], "title" to it["title"], "botId" to it["botId"],
                                "threadId" to it["id"], "state" to "new")
                        }
                        mapOf("items" to rows)
                    }
                    "search.read" -> domains.execute(kind, body, rid, ::guard)
                    else -> {
                        check(kind.startsWith("chat."))
                        // Wait only on a projection already scoped to this grant.
                        // All authority and visibility checks run after waking.
                        if (kind == "chat.progress") {
                            domains.awaitProgressChange(body)
                            guard()
                        }
                        val rows = PhoneWorkspaceShare.visibleRows(app, grant, ::epoch)
                        val selected = rows.single { it["kind"] == "thread" &&
                            it["botId"] == body["botId"] && it["id"] == body["threadId"] }
                        guard()
                        domains.execute(kind, body, rid, ::guard, selected)
                    }
                }
                guard()
                pipe.rememberResult(app, id, rid, response, ::epoch)
                "ok"
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                "failed"
            } finally {
                pulse.cancel()
            }
            pipe.finish(app, id, rid, status, emptyMap<String, Any>(), ::epoch)
        }

        private fun Map<*, *>.getValueOrThrow(key: String) = get(key) as? String ?: error("request")
    }

    companion object {
        private const val CHANNEL = "moze_phone_collaboration_v1"
        private const val NOTIFICATION = 50501
        private const val PAUSE = "app.moze.android.PAUSE_COLLABORATION"

        @Suppress("DEPRECATION")
        internal fun wifi(context: Context, eligible: (Network) -> Boolean = { true }): Network? {
            val manager = context.getSystemService(ConnectivityManager::class.java) ?: return null
            fun usable(network: Network): Boolean {
                if (!eligible(network)) return false
                val caps = manager.getNetworkCapabilities(network) ?: return false
                return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                    !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            }
            return manager.activeNetwork?.takeIf(::usable) ?: manager.allNetworks.firstOrNull(::usable)
        }

        internal fun canNotify(context: Context): Boolean {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            if (!manager.areNotificationsEnabled()) return false
            if (manager.getNotificationChannel(CHANNEL) == null) manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "手机与电脑协同", NotificationManager.IMPORTANCE_LOW))
            return (manager.getNotificationChannel(CHANNEL)?.importance ?: 0) > NotificationManager.IMPORTANCE_NONE
        }
    }
}
