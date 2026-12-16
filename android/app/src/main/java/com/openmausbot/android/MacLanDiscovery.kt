package com.openmausbot.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Discovers OpenMausBot / Moze Companion instances on the local Wi-Fi via Android NsdManager
 * (`_openmausbot._tcp.`). Provides fallback candidate URLs when a paired Mac changes LAN IP.
 */
internal object MacLanDiscovery {
    private const val TAG = "MozeLanDiscovery"
    private const val SERVICE_TYPE = "_openmausbot._tcp."
    private const val MAX_ENTRY_AGE_MS = 10 * 60 * 1000L

    private data class DiscoveredService(
        val serviceName: String,
        val displayName: String,
        val localHost: String?,
        val ipv4Host: String?,
        val port: Int,
        val tls: Boolean,
        val fp: String?,
        val seenAt: Long,
    )

    private val lock = Any()
    private val services = ConcurrentHashMap<String, DiscoveredService>()
    private val localHostPattern = Regex("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\\.local\\.?$")
    private val fpPattern = Regex("^[0-9a-f]{64}$")

    private var nsdManager: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var executor: ExecutorService? = null
    private val infoCallbacks = ConcurrentHashMap<String, Any>()
    private val resolveLock = Any()
    private var started = false

    fun start(context: Context) {
        synchronized(lock) {
            if (started) return
            val manager = context.applicationContext.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
            nsdManager = manager
            val exec = Executors.newSingleThreadExecutor { r ->
                Thread(r, "moze-nsd").apply { isDaemon = true }
            }
            executor = exec
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {
                    Log.i(TAG, "NSD discovery started for $regType")
                }

                override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                    if (!serviceInfo.serviceType.contains("_openmausbot._tcp")) return
                    resolveDiscovered(manager, serviceInfo, exec)
                }

                override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                    val name = serviceInfo.serviceName ?: return
                    services.remove(name)
                    unregisterServiceCallbackLocked(manager, name)
                }

                override fun onDiscoveryStopped(serviceType: String) {
                    Log.i(TAG, "NSD discovery stopped")
                }

                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "NSD startDiscovery failed: code=$errorCode")
                    synchronized(lock) {
                        started = false
                        discoveryListener = null
                    }
                }

                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "NSD stopDiscovery failed: code=$errorCode")
                }
            }
            discoveryListener = listener
            started = true
            try {
                manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
            } catch (t: Throwable) {
                Log.w(TAG, "NSD discoverServices threw: ${t.message}")
                started = false
                discoveryListener = null
            }
        }
    }

    fun stop() {
        synchronized(lock) {
            if (!started && discoveryListener == null) return
            started = false
            val manager = nsdManager
            val listener = discoveryListener
            discoveryListener = null
            if (manager != null) {
                if (listener != null) {
                    runCatching { manager.stopServiceDiscovery(listener) }
                }
                for (name in infoCallbacks.keys.toList()) {
                    unregisterServiceCallbackLocked(manager, name)
                }
            }
            executor?.shutdownNow()
            executor = null
        }
    }

    /**
     * Returns recently discovered `http(s)://<host>:<port>` candidate URLs,
     * preferring `.local` hostnames ahead of private IPv4 addresses.
     */
    fun candidateUrls(preferHttps: Boolean = false): List<String> {
        val fresh = freshServices()
        val urls = linkedSetOf<String>()
        for (item in fresh) {
            if (item.port !in 1..65535) continue
            val scheme = if (item.tls || preferHttps) "https" else "http"
            item.localHost?.let { host -> urls.add("$scheme://$host:${item.port}") }
            item.ipv4Host?.let { host -> urls.add("$scheme://$host:${item.port}") }
        }
        return urls.toList()
    }

    /**
     * Structured list of nearby Companion hosts for Flutter UI ("Nearby Macs").
     */
    fun discoveredComputers(): List<Map<String, Any?>> = freshServices().mapNotNull { item ->
        val primaryHost = item.ipv4Host ?: item.localHost ?: return@mapNotNull null
        val scheme = if (item.tls) "https" else "http"
        mapOf(
            "serviceName" to item.serviceName,
            "name" to item.displayName,
            "host" to (item.localHost ?: primaryHost),
            "ip" to (item.ipv4Host ?: primaryHost),
            "port" to item.port,
            "tls" to item.tls,
            "fp" to (item.fp ?: ""),
            "address" to "$scheme://$primaryHost:${item.port}",
            "seenAt" to item.seenAt,
        )
    }

    /** Looks up a TLS fingerprint advertised on mDNS matching the given host/IP. */
    fun findFingerprint(host: String): String? {
        val needle = host.trim().lowercase().trimEnd('.')
        if (needle.isEmpty()) return null
        return freshServices().firstOrNull { item ->
            item.fp != null && (item.ipv4Host?.lowercase() == needle || item.localHost?.lowercase() == needle)
        }?.fp
    }

    private fun freshServices(): List<DiscoveredService> {
        val now = System.currentTimeMillis()
        val fresh = mutableListOf<DiscoveredService>()
        val iterator = services.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            if (now - entry.value.seenAt > MAX_ENTRY_AGE_MS) {
                iterator.remove()
            } else {
                fresh.add(entry.value)
            }
        }
        fresh.sortByDescending { it.seenAt }
        return fresh
    }

    private fun resolveDiscovered(manager: NsdManager, info: NsdServiceInfo, exec: ExecutorService) {
        val serviceName = info.serviceName ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerApi33Callback(manager, info, serviceName, exec)
        } else {
            resolveLegacy(manager, info, exec)
        }
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private fun registerApi33Callback(
        manager: NsdManager,
        info: NsdServiceInfo,
        serviceName: String,
        exec: ExecutorService,
    ) {
        unregisterServiceCallbackLocked(manager, serviceName)
        val callback = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                Log.w(TAG, "NSD service info registration failed ($serviceName): $errorCode")
                infoCallbacks.remove(serviceName)
            }

            override fun onServiceUpdated(updated: NsdServiceInfo) {
                recordResolved(
                    updated.serviceName ?: serviceName,
                    updated.hostAddresses,
                    updated.port,
                    updated.attributes,
                )
            }

            override fun onServiceLost() {
                services.remove(serviceName)
            }

            override fun onServiceInfoCallbackUnregistered() {
                infoCallbacks.remove(serviceName)
            }
        }
        infoCallbacks[serviceName] = callback
        runCatching {
            manager.registerServiceInfoCallback(info, exec, callback)
        }.onFailure {
            infoCallbacks.remove(serviceName)
            Log.w(TAG, "registerServiceInfoCallback failed: ${it.message}")
        }
    }

    private fun resolveLegacy(manager: NsdManager, info: NsdServiceInfo, exec: ExecutorService) {
        exec.execute {
            synchronized(resolveLock) {
                val latch = java.util.concurrent.CountDownLatch(1)
                @Suppress("DEPRECATION")
                val listener = object : NsdManager.ResolveListener {
                    override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                        Log.w(TAG, "NSD resolveFailed (${serviceInfo.serviceName}): $errorCode")
                        latch.countDown()
                    }

                    override fun onServiceResolved(resolved: NsdServiceInfo) {
                        @Suppress("DEPRECATION")
                        val host = resolved.host
                        recordResolved(
                            resolved.serviceName ?: info.serviceName.orEmpty(),
                            listOfNotNull(host),
                            resolved.port,
                            resolved.attributes,
                        )
                        latch.countDown()
                    }
                }
                runCatching {
                    @Suppress("DEPRECATION")
                    manager.resolveService(info, listener)
                    latch.await(3, java.util.concurrent.TimeUnit.SECONDS)
                }.onFailure {
                    Log.w(TAG, "NSD resolveService threw: ${it.message}")
                }
            }
        }
    }

    private fun unregisterServiceCallbackLocked(manager: NsdManager, serviceName: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val existing = infoCallbacks.remove(serviceName) as? NsdManager.ServiceInfoCallback ?: return
        runCatching { manager.unregisterServiceInfoCallback(existing) }
    }

    private fun recordResolved(
        serviceName: String,
        addresses: List<InetAddress>,
        port: Int,
        attributes: Map<String, ByteArray>? = null,
    ) {
        if (serviceName.isBlank() || port !in 1..65535) return
        var localHost: String? = null
        var ipv4Host: String? = null
        for (addr in addresses) {
            val hostName = addr.hostName?.trim()?.lowercase()?.trimEnd('.')
            if (hostName != null && localHostPattern.matches("$hostName.")) {
                localHost = localHost ?: hostName
            }
            if (addr is Inet4Address && isPrivateRfc1918(addr)) {
                ipv4Host = ipv4Host ?: addr.hostAddress
            }
        }
        if (localHost == null && ipv4Host == null) return
        val txtName = attributes?.get("name")?.toString(Charsets.UTF_8)?.trim()?.takeIf { it.isNotEmpty() }
        val fp = attributes?.get("fp")?.toString(Charsets.UTF_8)?.trim()?.lowercase()?.takeIf { fpPattern.matches(it) }
        val tls = fp != null || attributes?.get("tls")?.toString(Charsets.UTF_8)?.trim() == "1"
        services[serviceName] = DiscoveredService(
            serviceName = serviceName,
            displayName = txtName ?: serviceName,
            localHost = localHost,
            ipv4Host = ipv4Host,
            port = port,
            tls = tls,
            fp = fp,
            seenAt = System.currentTimeMillis(),
        )
    }

    private fun isPrivateRfc1918(addr: Inet4Address): Boolean {
        val bytes = addr.address
        if (bytes.size != 4) return false
        val b0 = bytes[0].toInt() and 0xff
        val b1 = bytes[1].toInt() and 0xff
        return b0 == 10 ||
            (b0 == 172 && b1 in 16..31) ||
            (b0 == 192 && b1 == 168)
    }
}
