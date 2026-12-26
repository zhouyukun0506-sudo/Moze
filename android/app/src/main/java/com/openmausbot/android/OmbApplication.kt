package com.openmausbot.android

import android.app.Activity
import android.app.Application
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.util.Log

/**
 * The `:app` process entry point.
 *
 * Milestone 12 parallel boot: the classic flow waited for MainActivity's
 * onCreate to start the `:harness` service, so the harness (Node + server)
 * and the WebView boot strictly sequentially. [OmbApplication.onCreate] now
 * starts [HarnessService] the moment ANY non-harness process spawns, which
 * means the server is already listening (or extracting) while MainActivity is
 * still being laid out, and the WebView only ever has to wait for the final
 * health poll. It also pre-warms the ogb-shim text off the main thread and
 * brings up the in-app virtual browser bridge (Milestone 12 Part 3).
 */
class OmbApplication : Application() {

    override fun onCreate() {
        super.onCreate()
        if (isHarnessProcess()) return // the :harness process must not start services
        // Parallel boot: harness (Node + loopback server) races the UI.
        NotificationHelper.ensureChannels(this)
        TaskNotifications.ensureChannel(this)
        HarnessService.start(this)
        // Milestone 12 Part 3: the loopback web bridge (web-bridge.json) and
        // the virtual WebView container live in :app. Bringing them up here
        // means MCP android_web_* calls work even before MainActivity shows.
        WebBridgeServer.start(this)
        BrowserBridge.initialize(this)
        // Browser windows are started from whichever surface is in front. The
        // shell cutover made MainActivity a trampoline, so binding the browner
        // host once at `window.ogb` time left the agent browser with a dead
        // Activity. Track the resumed one instead, and prewarm the shared
        // WebView profile on the UI thread (ProfileStore is main-thread-only).
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityResumed(activity: Activity) {
                BrowserBridge.setHost(activity)
            }

            override fun onActivityPaused(activity: Activity) {
                BrowserBridge.clearHost(activity)
            }

            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
        // Do not unconditionally preload 285 KB ogb-shim.js on every cold boot:
        // readShimSync() loads it lazily on demand if the legacy WebView opens.
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (!isHarnessProcess()) {
            LocalLlmManager.onTrimMemory(this, level)
        }
    }

    private fun isHarnessProcess(): Boolean {
        val name = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                Application.getProcessName()
            } else {
                @Suppress("DEPRECATION")
                Process.myPid().let { readProcessName(it) }
            }
        } catch (t: Throwable) {
            readProcessName(Process.myPid())
        } ?: ""
        return name.endsWith(":harness")
    }

    private fun readProcessName(pid: Int): String? = try {
        android.system.Os.readlink("/proc/$pid/cmdline").ifBlank {
            java.io.File("/proc/$pid/cmdline").readText().trim('\u0000', '\n').trim()
        }.ifBlank { null }
    } catch (t: Throwable) {
        null
    }

    private fun preloadShim() {
        try {
            java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "omb-shim-preload").apply { isDaemon = true } }.execute {
                try {
                    shimText = assets.open("ogb-shim.js").bufferedReader().use { it.readText() }
                } catch (t: Throwable) {
                    Log.e(TAG, "ogb-shim.js is missing", t)
                    shimText = ""
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "shim preload failed", t)
        }
    }

    companion object {
        private const val TAG = "OMB-App"

        /** The ogb-shim.js text, loaded off the main thread by [preloadShim]. */
        @Volatile var shimText: String? = null
            private set

        /** Fallback for a cold read when the preload thread has not finished yet. */
        fun readShimSync(application: Application): String {
            shimText?.let { return it }
            return try {
                application.assets.open("ogb-shim.js").bufferedReader().use { it.readText() }
            } catch (t: Throwable) {
                Log.e(TAG, "ogb-shim.js is missing", t)
                ""
            }.also { shimText = it }
        }
    }
}
