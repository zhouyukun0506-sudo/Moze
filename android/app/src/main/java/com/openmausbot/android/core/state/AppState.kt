package com.openmausbot.android.core.state

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import com.openmausbot.android.HarnessStatus
import com.openmausbot.android.HarnessStatusBus
import com.openmausbot.android.HarnessStatusStore
import com.openmausbot.android.core.state.models.AppConfigSummary
import com.openmausbot.android.core.state.models.BotsSnapshot
import com.openmausbot.android.core.state.models.BrowserSummary
import com.openmausbot.android.core.state.models.ThreadSummary
import com.openmausbot.android.core.state.models.ThreadsSnapshot
import com.openmausbot.android.core.state.models.UsageSummary
import com.openmausbot.android.core.state.repositories.BotsRepository
import com.openmausbot.android.core.state.repositories.BrowserRepository
import com.openmausbot.android.core.state.repositories.ConfigRepository
import com.openmausbot.android.core.state.repositories.UsageRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn

/**
 * The app's single, observable state tree — the Android-View counterpart of
 * FlClash's Riverpod provider graph.
 *
 * One process-wide object owns every read model:
 *
 *   [botsFlow]     § bots, their threads and unread flags  (GET /api/bots)
 *   [threadsFlow]  § the flattened conversation list        (derived, no request)
 *   [configFlow]   § server version/engines + cloud account (GET /api/config, …)
 *   [usageFlow]    § last-seven-days token/cost totals      (GET /api/usage)
 *   [browserFlow]  § the native virtual browser snapshot    (BrowserBridge)
 *   [harnessFlow]  § the `:harness` boot phase              (HarnessStatusBus)
 *
 * Pages never call a repository directly and never fetch their own copy: they
 * collect one or more of these flows and render. That is what makes "the same
 * data on every screen" true rather than aspirational, and it is why a refresh
 * is one call instead of one per screen.
 *
 * Additive by design: the existing WebView, Settings, Surfaces and Browser
 * activities keep their own data paths untouched; this object is only used by
 * the new native shell (guarded by `AppFlags.NATIVE_SHELL_V2`).
 */
object AppState {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var observerRegistered = false

    private fun context(): Context = appContext
        ?: throw IllegalStateException("AppState.init(context) was not called")

    // ------------------------------------------------------------------ stores

    private val botsStore = StateStore("bots", scope) { BotsRepository.load(context()) }
    private val configStore = StateStore("config", scope) { ConfigRepository.load(context()) }
    private val usageStore = StateStore("usage", scope) { UsageRepository.load(context()) }
    private val todayUsageStore = StateStore("usage-today", scope) { UsageRepository.loadToday(context()) }
    private val browserStore = StateStore("browser", scope) { BrowserRepository.load() }

    /** Every visible bot in server order. */
    val botsFlow: StateFlow<Resource<BotsSnapshot>> = botsStore.state

    /** Server/model/cloud summary shown by the Home hero. */
    val configFlow: StateFlow<Resource<AppConfigSummary>> = configStore.state

    /** Last seven days of usage; failures are annotated, never fatal. */
    val usageFlow: StateFlow<Resource<UsageSummary>> = usageStore.state

    /** Today's token/cost totals for Home's compact usage entry. */
    val todayUsageFlow: StateFlow<Resource<UsageSummary>> = todayUsageStore.state

    /** Native virtual-browser snapshot (open tab count, current page). */
    val browserFlow: StateFlow<Resource<BrowserSummary>> = browserStore.state

    /**
     * The flattened thread list, derived from [botsFlow]: zero extra requests,
     * exactly one source of truth. A future Inbox page can collect this instead
     * of calling `/api/bots` again.
     */
    val threadsFlow: StateFlow<Resource<ThreadsSnapshot>> = botsStore.state
        .map { resource ->
            resource.map { snapshot ->
                val threads: List<ThreadSummary> = snapshot.bots.flatMap { it.threads }
                    .sortedByDescending { it.updatedAt }
                ThreadsSnapshot(
                    threads = threads,
                    unreadCount = threads.count { it.unread || it.threadId in snapshot.queuedThreadIds },
                    workingCount = threads.count { it.busy },
                )
            }
        }
        .stateIn(scope, SharingStarted.WhileSubscribed(5_000), Resource())

    private val _harnessFlow = MutableStateFlow(HarnessStatus())

    /** Boot phase of the `:harness` process, pushed by [HarnessStatusBus]. */
    val harnessFlow: StateFlow<HarnessStatus> = _harnessFlow.asStateFlow()

    private val harnessReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val raw = intent?.getStringExtra(HarnessStatusBus.EXTRA_STATUS) ?: return
            HarnessStatus.fromJson(raw)?.let { _harnessFlow.value = it }
        }
    }

    // -------------------------------------------------------------------- init

    /**
     * Binds the process-wide state to the application context. Safe to call from
     * every activity's `onCreate`: the receiver and the initial snapshot are
     * installed exactly once.
     */
    @Synchronized
    fun init(context: Context) {
        val app = context.applicationContext ?: context
        appContext = app
        if (observerRegistered) return
        observerRegistered = true
        try {
            ContextCompat.registerReceiver(
                app,
                harnessReceiver,
                IntentFilter(HarnessStatusBus.ACTION),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        } catch (_: Throwable) {
            // A missing receiver only costs the live phase updates; the status
            // file read below still renders the last known phase.
        }
        HarnessStatusStore.read(app)?.let { _harnessFlow.value = it }
    }

    // ----------------------------------------------------------------- refresh

    /**
     * Loads every domain in parallel; the UI repaints as each store settles.
     *
     * @param force cancel any in-flight load and start over — only the
     *   explicit refresh action passes true, so background ticks never stack.
     */
    fun refreshAll(force: Boolean = false) {
        botsStore.refresh(force)
        configStore.refresh(force)
        usageStore.refresh(force)
        todayUsageStore.refresh(force)
        browserStore.refresh(force)
    }

    fun refreshBots(force: Boolean = false) = botsStore.refresh(force)
    fun refreshConfig(force: Boolean = false) = configStore.refresh(force)
    fun refreshUsage(force: Boolean = false) {
        usageStore.refresh(force)
        todayUsageStore.refresh(force)
    }
    fun refreshBrowser(force: Boolean = false) = browserStore.refresh(force)

    /** Marks everything stale; the next [refreshAll] reloads it. */
    fun invalidateAll() {
        botsStore.invalidate()
        configStore.invalidate()
        usageStore.invalidate()
        todayUsageStore.invalidate()
        browserStore.invalidate()
    }

    /** Clears all cached domain snapshots immediately (for example on brain switch). */
    fun clearAll() {
        botsStore.clear()
        configStore.clear()
        usageStore.clear()
        todayUsageStore.clear()
        browserStore.clear()
    }

    fun invalidateBots() = botsStore.invalidate()
    fun invalidateConfig() = configStore.invalidate()
    fun invalidateUsage() {
        usageStore.invalidate()
        todayUsageStore.invalidate()
    }
    fun invalidateBrowser() = browserStore.invalidate()

    /** Calls [refreshAll] only when something was invalidated since the last load. */
    fun refreshIfStale() {
        botsStore.refreshIfStale()
        configStore.refreshIfStale()
        usageStore.refreshIfStale()
        todayUsageStore.refreshIfStale()
        browserStore.refreshIfStale()
    }

    /** Convenience for a page that needs one bot without re-reading the list. */
    fun bot(id: String): com.openmausbot.android.core.state.models.BotSummary? =
        botsFlow.value.data?.bot(id)
}
