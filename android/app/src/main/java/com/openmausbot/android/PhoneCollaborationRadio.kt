package com.openmausbot.android

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock

/** One short-lived, non-reference-counted radio lock per active grant.
 * Expiry also runs while the IO worker waits for a network response.
 * No WakeLock, alarms, battery exemption, or process restart. */
internal class PhoneCollaborationRadio(
    app: Context, private val darkSince: () -> Long?,
) {
    private val wifi = app.applicationContext.getSystemService(WifiManager::class.java)
    private val power = app.getSystemService(PowerManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val timeout = Runnable { synchronized(this) { release() } }
    private var lock: WifiManager.WifiLock? = null
    private var mode = PhoneRadioPolicy.Mode.NONE
    private var lastWork: Long? = null
    private var deadline = 0L
    private var lastDark: Long? = null
    private var retired = false

    @Synchronized fun work(remaining: Long) {
        if (retired) return
        val now = SystemClock.elapsedRealtime()
        lastWork = now
        deadline = now + remaining
        refresh()
    }

    @Synchronized fun refresh() {
        if (retired || lastWork == null) return
        val now = SystemClock.elapsedRealtime()
        // A missed broadcast must not renew the screen-off budget on every job.
        // Failure to read power state disables the optional radio optimization.
        val lease = runCatching {
            lastDark = if (power?.isInteractive == true) null else darkSince() ?: lastDark ?: now
            PhoneRadioPolicy.lease(
                Build.VERSION.SDK_INT, now, lastWork, lastDark, deadline - now, true,
                saving = power == null || power.isPowerSaveMode || power.isDeviceIdleMode,
            )
        }.getOrElse {
            handler.removeCallbacks(timeout)
            release()
            return
        }
        handler.removeCallbacks(timeout)
        if (lease.mode != mode || lease.mode == PhoneRadioPolicy.Mode.NONE) release()
        if (lease.mode == PhoneRadioPolicy.Mode.NONE) return
        val manager = wifi ?: return
        // Wi-Fi optimizations are optional. No hardware support or denied locks
        // must never disable an otherwise valid authenticated collaboration.
        if (lock == null) {
            @Suppress("DEPRECATION")
            val type = when (lease.mode) {
                PhoneRadioPolicy.Mode.NORMAL -> WifiManager.WIFI_MODE_FULL
                PhoneRadioPolicy.Mode.HIGH_PERF -> WifiManager.WIFI_MODE_FULL_HIGH_PERF
                PhoneRadioPolicy.Mode.LOW_LATENCY -> WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                PhoneRadioPolicy.Mode.NONE -> return
            }
            lock = runCatching {
                manager.createWifiLock(type, "Moze:collaboration").apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }.getOrNull() ?: return
            mode = lease.mode
        }
        if (!handler.postDelayed(timeout, lease.ttlMs)) release()
    }

    @Synchronized fun close() {
        retired = true
        handler.removeCallbacks(timeout)
        lastWork = null
        release()
    }

    private fun release() {
        val current = lock
        lock = null
        mode = PhoneRadioPolicy.Mode.NONE
        if (current != null) runCatching { if (current.isHeld) current.release() }
    }
}
