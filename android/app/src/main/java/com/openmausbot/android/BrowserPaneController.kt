package com.openmausbot.android

import android.content.Context
import org.json.JSONObject

/**
 * The public seam between the browser core and the chat split layout.
 *
 * [BrowserSurface] is the reusable browser session (per-bot profile, tabs,
 * find, zoom, UA, screenshot); [BrowserPaneController] exposes just enough of
 * it for a host that draws its own chrome (the chat's right-hand browser
 * region) to embed real browser pages. Both the pane controller and
 * [BrowserActivity] drive the same [BrowserSurface] class.
 *
 * Threading: create and use the controller on the main thread.
 */
internal class BrowserPaneController private constructor(
    private val surface: BrowserSurface,
) {

    /** Add this view to the host's right-hand region. It contains the page panes and divider. */
    val view: android.view.View get() = surface.view

    private var listener: ((String?, String?, Boolean) -> Unit)? = null

    init {
        surface.onStateChanged = { state ->
            listener?.invoke(
                state.optString("url").takeIf { it.isNotBlank() },
                state.optString("title").takeIf { it.isNotBlank() },
                state.optBoolean("loading", false),
            )
        }
    }

    /** Loads [url] in the focused pane; null opens the browser's start page. */
    fun loadUrl(url: String?) {
        if (url.isNullOrBlank()) surface.loadHome() else surface.open(url, newTab = false)
    }

    /** Loads an Intelligence-UI HTML card into the focused pane. */
    fun loadHtml(html: String, title: String?): Boolean = surface.loadHtml(html, title)

    /** Opens [urls] as 1..3 visible panes side by side; ratios is e.g. [0.5f, 0.5f]. */
    fun openPanes(urls: List<String>, ratios: FloatArray? = null): Boolean = surface.openPanes(urls, ratios)

    fun setVisiblePanes(count: Int, ratios: FloatArray? = null): Boolean = surface.setVisiblePanes(count, ratios)

    fun setRatios(ratios: FloatArray): Boolean = surface.setRatios(ratios)

    fun currentUrl(): String? = surface.activeTab()?.url ?: surface.activeTab()?.webView?.url

    fun currentTitle(): String? = surface.activeTab()?.title

    fun canGoBack(): Boolean = surface.canGoBack()

    fun goBack(): Boolean = surface.goBack()

    fun reload() = surface.reload()

    fun state(): JSONObject = surface.snapshot()

    /** Captures the visible page into [dir]; same contract as the window. */
    fun screenshot(dir: java.io.File): JSONObject? = surface.captureScreenshot(dir)

    /** The visible page's text, for the agent's state tool. */
    fun pageText(callback: (String?) -> Unit) = surface.pageText(callback)

    /** Throttled page-state pushes for the host's pane headers (null clears). */
    fun setOnStateChanged(listener: ((url: String?, title: String?, loading: Boolean) -> Unit)?) {
        this.listener = listener
    }

    fun destroy() {
        surface.onStateChanged = null
        listener = null
        surface.destroy()
    }

    companion object {
        fun create(context: Context, botId: String?, threadId: String?): BrowserPaneController {
            val app = context.applicationContext
            val spec = BrowserSurface.Spec(
                botId = botId,
                threadId = threadId,
                split = 1,
                ratios = floatArrayOf(1f),
                persist = true,
            )
            return BrowserPaneController(BrowserSurface(activityContext(context) ?: app as android.app.Activity, spec))
        }

        @Suppress("UNCHECKED_CAST")
        private fun activityContext(context: Context): android.app.Activity? {
            var current: Context? = context
            while (current is android.content.ContextWrapper) {
                if (current is android.app.Activity) return current
                current = current.baseContext
            }
            return null
        }
    }
}

/**
 * Factory + split-host registry for the chat's embedded browser region.
 *
 * The chat split layout creates controllers here, and registers itself as the
 * [SplitHost] while its browser region is on screen so that
 * `window.ogb.browser.open(url, {target:"split"})` and the agent's
 * `android_browser_open {target:"split"}` open a page in the embedded pane
 * instead of a separate full-screen window.
 */
internal object BrowserPanes {

    interface SplitHost {
        fun isSplitActive(): Boolean
        fun openInSplit(url: String?, botId: String?, threadId: String?): Boolean
        fun openSplit(url: String?, botId: String?, threadId: String?): Boolean
        fun paneState(): JSONObject
    }

    @Volatile private var splitHost: java.lang.ref.WeakReference<SplitHost>? = null

    /** The embedded browser pane currently on screen, if any. */
    @Volatile private var splitController: BrowserPaneController? = null

    @Synchronized
    fun registerSplitController(controller: BrowserPaneController) {
        splitController = controller
    }

    @Synchronized
    fun unregisterSplitController(controller: BrowserPaneController) {
        if (splitController === controller) splitController = null
    }

    fun splitController(): BrowserPaneController? = splitController

    fun create(context: Context, botId: String?, threadId: String?): BrowserPaneController =
        BrowserPaneController.create(context, botId, threadId)

    fun ownPorts(): Set<Int> = BrowserBridge.ownPorts()

    fun registerSplitHost(host: SplitHost?) {
        splitHost = if (host == null) null else java.lang.ref.WeakReference(host)
    }

    fun splitHost(): SplitHost? = splitHost?.get()?.takeIf { it.isSplitActive() }
}
