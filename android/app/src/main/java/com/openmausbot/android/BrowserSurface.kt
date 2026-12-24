package com.openmausbot.android

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.GeolocationPermissions
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.lang.ref.WeakReference
import java.io.File
import java.io.FileOutputStream

/**
 * The reusable browser core: a profile-bound session of tabs plus a
 * [BrowserPaneView] that can show 1..N of those tabs side by side.
 *
 * Two hosts share this exact component:
 *
 *  1. [BrowserActivity]: full-screen window, with the native chrome (address
 *     bar, tab strip, find bar, menu) drawn around `view`.
 *  2. The chat split layout: another native surface embeds `view` next to the
 *     conversation and calls [open] / [setVisiblePanes] / [setRatios] directly,
 *     or registers itself as the active [BrowserPaneHost] so
 *     `window.ogb.browser.open(url, {target: "split"})` and the agent's
 *     `android_browser_open {target:"split"}` reach it.
 *
 * Same session model everywhere: isolated per-bot [androidx.webkit.Profile],
 * http(s)-only policy, per-tab WebView state, find, zoom, UA, screenshot.
 */
internal class BrowserSurface(
    private val host: Activity,
    val spec: Spec,
) {

    data class Spec(
        val botId: String? = null,
        val threadId: String? = null,
        val startUrls: List<String> = emptyList(),
        val split: Int = 1,
        val ratios: FloatArray = floatArrayOf(1f),
        val persist: Boolean = true,
        val homeWhenEmpty: Boolean = true,
    )

    /** One JS dialog, so the host can draw it with its own theme. */
    sealed class DialogRequest {
        class Alert(val message: String, val result: JsResult) : DialogRequest()
        class Confirm(val message: String, val result: JsResult) : DialogRequest()
        class Prompt(val message: String, val defaultValue: String, val result: JsPromptResult) : DialogRequest()
    }

    val profileName: String = BrowserProfiles.profileNameFor(spec.botId)
    val view = BrowserPaneView(host)
    private val prefs = host.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val tabs = ArrayList<BrowserTab>()
    /** Tabs currently showing offline IUI HTML cards (sandboxed client, no page bridge). */
    private val sandboxTabs = HashSet<String>()
    private val visibleTabIds = ArrayList<String>()
    private var nextTabNumber = 1
    private var activeTabId: String? = null
    private var split = spec.split.coerceIn(1, MAX_PANES)
    private var ratios = if (spec.ratios.size == split) normalise(spec.ratios) else FloatArray(split) { 1f / split }
    private var zoomPercent = prefs.getInt(KEY_ZOOM, 100).coerceIn(50, 200)
    private var desktopMode = prefs.getBoolean(KEY_DESKTOP, false)
    private var helpersUseDocumentStart = false
    private var destroyed = false
    private var lastStateAt = 0L

    /** Fires whenever page/tab state changed; the host throttles its own redraws. */
    var onStateChanged: ((JSONObject) -> Unit)? = null

    /** The host answers JS dialogs; null means alert=OK, confirm=cancel, prompt=cancel. */
    var onJsDialog: ((DialogRequest) -> Boolean)? = null

    /** The host runs the file picker; null cancels the chooser. */
    var onFileChooser: ((ValueCallback<Array<Uri>>?, WebChromeClient.FileChooserParams?) -> Boolean)? = null

    /** The host starts a download; null means "not available here". */
    var onDownload: ((String, String, String, String) -> Unit)? = null

    /** The host draws the error panel; the surface only records it in state. */
    var onError: ((JSONObject) -> Unit)? = null

    init {
        BrowserProfiles.rememberBot(host, spec.botId, profileName)
        applyPrefsToView()
        readRatioPrefs()
        view.onPullRefresh = { tabId -> if (tabId == activeTabId) reload() }
        view.onPaneActivated = { tabId -> focusPane(tabId) }
        view.onRatiosChanged = { values ->
            ratios = normalise(values)
            persist()
            notify()
        }
        restoreOrStart()
    }

    // ------------------------------------------------------------------ tabs

    fun tabFor(tabId: String?): BrowserTab? = tabs.firstOrNull { it.id == tabId }

    fun tabForWebView(web: WebView?): BrowserTab? = tabs.firstOrNull { it.webView === web }

    fun tabs(): List<BrowserTab> = tabs

    fun activeTab(): BrowserTab? = tabFor(activeTabId) ?: tabs.firstOrNull()

    fun activeTabId(): String? = activeTabId ?: tabs.firstOrNull()?.id

    /** Opens [url] (or the start page when null) in the active pane. */
    fun open(url: String?, newTab: Boolean = false): BrowserTab? {
        val normalized = url?.let {
            val value = BrowserPolicy.normalize(it)
            if (value == null) return null
            if (BrowserPolicy.refusal(Uri.parse(value), BrowserBridge.ownPorts()) != null) return null
            value
        }
        val tab = if (newTab || tabs.isEmpty()) newTab(normalized) else activeTab().also {
            val target = it ?: newTab(normalized)
            if (target != null) {
                if (normalized != null) loadIn(target, normalized) else loadHomeIn(target)
            }
            return target
        }
        if (tab != null && normalized != null) loadIn(tab, normalized)
        return tab
    }

    /** Loads a bot-authored HTML card in the focused tab under the sandbox origin. */
    fun loadHtml(html: String, title: String?): Boolean {
        val tab = activeTab() ?: newTab() ?: return false
        tab.title = title?.takeIf { it.isNotBlank() } ?: "Interactive view"
        tab.url = IuiHtmlSandbox.ORIGIN
        tab.error = null
        sandboxTabs.add(tab.id)
        // A card must not keep the normal browser page bridge; IuiHtmlSandbox
        // installs the sandbox client and offline settings in loadInto().
        try {
            tab.webView.removeJavascriptInterface(PAGE_BRIDGE_NAME)
        } catch (_: Throwable) {
        }
        IuiHtmlSandbox.loadInto(tab.webView, tab.title ?: "Interactive view", html)
        notify(true)
        return true
    }

    /** Restores the normal browser client/settings after an offline HTML card. */
    private fun restoreBrowserSurface(tab: BrowserTab) {
        if (!sandboxTabs.remove(tab.id)) return
        applySettings(tab.webView)
        attachClients(tab)
        try {
            tab.webView.addJavascriptInterface(PageBridge(), PAGE_BRIDGE_NAME)
        } catch (_: Throwable) {
        }
    }

    fun newTab(url: String? = null): BrowserTab? {
        if (tabs.size >= MAX_TABS) return null
        val web = buildWebView()
        val tab = BrowserTab(id = "p${nextTabNumber++}", webView = web)
        tabs.add(tab)
        attachClients(tab)
        val index = visibleTabIds.indexOfFirst { it == activeTabId }.let { if (it < 0) 0 else it }
        if (visibleTabIds.isEmpty()) {
            visibleTabIds.add(tab.id)
        } else if (visibleTabIds.size < split) {
            visibleTabIds.add(tab.id)
        } else {
            visibleTabIds[index.coerceIn(0, visibleTabIds.size - 1)] = tab.id
        }
        activeTabId = tab.id
        refreshPanes()
        if (url != null) loadIn(tab, url) else if (tabs.size == 1) loadHomeIn(tab)
        persist()
        notify()
        return tab
    }

    fun closeTab(tabId: String? = null): Boolean {
        val target = tabId ?: activeTabId
        val tab = tabFor(target) ?: return false
        if (tabs.size <= 1) return false
        tabs.remove(tab)
        val wasVisible = visibleTabIds.remove(tab.id)
        destroyWebView(tab)
        if (wasVisible && visibleTabIds.isEmpty()) {
            tabs.firstOrNull()?.let { visibleTabIds.add(it.id) }
        }
        if (wasVisible) {
            // Replace the closed pane with another tab that is not already visible.
            val candidate = tabs.firstOrNull { it.id !in visibleTabIds }
            if (candidate != null && visibleTabIds.size < split) visibleTabIds.add(candidate.id)
        }
        if (activeTabId == tab.id) activeTabId = visibleTabIds.firstOrNull() ?: tabs.firstOrNull()?.id
        if (visibleTabIds.size < split) split = visibleTabIds.size.coerceAtLeast(1)
        refreshPanes()
        persist()
        notify()
        return true
    }

    /** Selects a tab; when it is not one of the visible panes it takes the focused pane. */
    fun selectTab(tabId: String): Boolean {
        val tab = tabFor(tabId) ?: return false
        if (tabId !in visibleTabIds) {
            if (split <= 1) {
                visibleTabIds.clear()
                visibleTabIds.add(tabId)
            } else {
                val focusedIndex = visibleTabIds.indexOf(activeTabId).let { if (it < 0) 0 else it }
                visibleTabIds[focusedIndex] = tabId
            }
        }
        activeTabId = tab.id
        refreshPanes()
        notify()
        return true
    }

    /** Shows [count] panes side by side (1..3), filling them from the open tabs. */
    /** Opens a set of pages as visible panes (2 or 3 side by side). */
    fun openPanes(urls: List<String>, wantedRatios: FloatArray? = null): Boolean {
        val wanted = urls.filter { it.isNotBlank() }.take(MAX_PANES)
        if (wanted.isEmpty()) return false
        // Reuse the first tab for the first page, add tabs for the rest.
        val existing = tabs.toList()
        for ((index, url) in wanted.withIndex()) {
            val normalized = BrowserPolicy.normalize(url) ?: continue
            if (BrowserPolicy.refusal(Uri.parse(normalized), BrowserBridge.ownPorts()) != null) continue
            val tab = existing.getOrNull(index)
            if (tab != null) {
                loadIn(tab, normalized)
            } else {
                newTabInternal(normalized)
            }
        }
        return setVisiblePanes(wanted.size.coerceAtMost(MAX_PANES), wantedRatios)
    }

    fun setVisiblePanes(count: Int, wantedRatios: FloatArray? = null): Boolean {
        val wanted = count.coerceIn(1, MAX_PANES)
        if (tabs.isEmpty()) return false
        split = wanted
        val ordered = ArrayList<String>()
        activeTabId?.let { if (tabFor(it) != null) ordered.add(it) }
        for (tab in tabs) if (tab.id !in ordered) ordered.add(tab.id)
        visibleTabIds.clear()
        for (index in 0 until wanted) {
            visibleTabIds.add(ordered.getOrElse(index) { ordered.last() })
        }
        ratios = if (wantedRatios != null && wantedRatios.size == wanted) {
            normalise(wantedRatios)
        } else {
            equalRatios(wanted)
        }
        refreshPanes()
        persist()
        notify()
        return true
    }

    fun setRatios(values: FloatArray): Boolean {
        if (values.size != split) return false
        ratios = normalise(values)
        refreshPanes()
        persist()
        notify()
        return true
    }

    fun paneCount(): Int = split

    fun paneRatios(): FloatArray = ratios.copyOf()

    private fun focusPane(tabId: String) {
        if (tabFor(tabId) == null) return
        activeTabId = tabId
        notify()
    }

    // ------------------------------------------------------------- navigation

    fun load(url: String) {
        val tab = activeTab() ?: return
        loadIn(tab, url)
    }

    fun loadHome() {
        val tab = activeTab() ?: return
        loadHomeIn(tab)
    }

    private fun loadHomeIn(tab: BrowserTab) {
        BrowserHomeServer.ensureStarted()
        val url = BrowserHomeServer.homeUrl()
        if (url != null) {
            loadIn(tab, url)
            return
        }
        // The start page server may still be starting; retry briefly.
        if (!destroyed) {
            tab.webView.postDelayed({
                if (!destroyed && tabFor(tab.id) != null) loadHomeIn(tab)
            }, 120)
        }
    }

    private fun loadIn(tab: BrowserTab, url: String) {
        val uri = try {
            Uri.parse(url)
        } catch (_: Throwable) {
            setError(tab, "address", "invalid", "Only http and https pages can open in the virtual browser.", url)
            return
        }
        if (!BrowserPolicy.isHttp(uri)) {
            setError(tab, "address", "scheme", "Only http and https pages can open in the virtual browser.", url)
            return
        }
        val refusal = BrowserPolicy.refusal(uri, BrowserBridge.ownPorts())
        if (refusal != null) {
            setError(tab, "address", "blocked", refusal, url)
            return
        }
        restoreBrowserSurface(tab)
        tab.url = url
        tab.title = null
        tab.loading = true
        tab.progress = 5
        tab.error = null
        tab.findQuery = ""
        tab.findMatches = 0
        tab.findActive = 0
        notify(force = true)
        tab.webView.loadUrl(url)
    }

    fun goBack(): Boolean {
        val tab = activeTab() ?: return false
        if (!tab.webView.canGoBack()) return false
        showHistoryTarget(tab, -1)
        tab.webView.goBack()
        notify(force = true)
        return true
    }

    fun goForward(): Boolean {
        val tab = activeTab() ?: return false
        if (!tab.webView.canGoForward()) return false
        showHistoryTarget(tab, 1)
        tab.webView.goForward()
        notify(force = true)
        return true
    }

    private fun showHistoryTarget(tab: BrowserTab, delta: Int) {
        try {
            val list = tab.webView.copyBackForwardList()
            val index = list.currentIndex + delta
            val item = if (index in 0 until list.size) list.getItemAtIndex(index) else null
            if (item != null) {
                tab.url = item.url
                tab.title = item.title?.takeIf { it.isNotBlank() }
                tab.loading = true
                tab.progress = 5
                tab.error = null
            }
        } catch (_: Throwable) {
        }
    }

    fun reload() {
        val tab = activeTab() ?: return
        tab.error = null
        val url = tab.webView.url ?: tab.url
        if (url.isNullOrBlank()) {
            loadHomeIn(tab)
        } else {
            tab.loading = true
            tab.webView.reload()
        }
        notify(force = true)
    }

    fun stop() {
        val tab = activeTab() ?: return
        tab.webView.stopLoading()
        tab.loading = false
        notify(force = true)
    }

    fun isBusy(): Boolean = activeTab()?.loading == true

    fun canGoBack(): Boolean = try {
        activeTab()?.webView?.canGoBack() == true
    } catch (_: Throwable) {
        false
    }

    fun canGoForward(): Boolean = try {
        activeTab()?.webView?.canGoForward() == true
    } catch (_: Throwable) {
        false
    }

    // -------------------------------------------------------------- find/share

    fun find(query: String): Boolean {
        val tab = activeTab() ?: return false
        val text = query.trim()
        if (text.isEmpty()) {
            clearFind()
            return false
        }
        tab.findQuery = text
        try {
            @Suppress("DEPRECATION")
            tab.webView.findAllAsync(text)
        } catch (_: Throwable) {
            return false
        }
        return true
    }

    fun findNext(forward: Boolean): Boolean {
        val tab = activeTab() ?: return false
        if (tab.findQuery.isBlank()) return false
        return try {
            tab.webView.findNext(forward)
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun clearFind() {
        val tab = activeTab() ?: return
        try {
            tab.webView.clearMatches()
        } catch (_: Throwable) {
        }
        tab.findQuery = ""
        tab.findMatches = 0
        tab.findActive = 0
        notify(force = true)
    }

    // ------------------------------------------------------------- zoom / UA

    fun setZoom(percent: Int): Int {
        zoomPercent = percent.coerceIn(50, 200)
        for (tab in tabs) {
            try {
                tab.webView.settings.textZoom = zoomPercent
            } catch (_: Throwable) {
            }
        }
        prefs.edit().putInt(KEY_ZOOM, zoomPercent).apply()
        notify(force = true)
        return zoomPercent
    }

    fun zoomStep(delta: Int): Int = setZoom(zoomPercent + delta)

    fun zoom(): Int = zoomPercent

    fun setDesktopMode(enabled: Boolean): Boolean {
        if (desktopMode == enabled) return true
        desktopMode = enabled
        for (tab in tabs) {
            try {
                applySettings(tab.webView)
            } catch (_: Throwable) {
            }
        }
        prefs.edit().putBoolean(KEY_DESKTOP, desktopMode).apply()
        activeTab()?.let { tab ->
            tab.loading = true
            tab.title = null
            tab.webView.reload()
        }
        notify(force = true)
        return true
    }

    fun isDesktopMode(): Boolean = desktopMode

    // ------------------------------------------------------- agent-facing bits

    /** Runs [script] in the active tab; the callback gets the raw JS result. */
    fun evaluateJavascript(script: String, callback: (String?) -> Unit) {
        val tab = activeTab()
        if (tab == null) {
            callback(null)
            return
        }
        try {
            tab.webView.evaluateJavascript(script) { value -> callback(value) }
        } catch (_: Throwable) {
            callback(null)
        }
    }

    fun pageText(callback: (String?) -> Unit) {
        evaluateJavascript(PAGE_TEXT_JS) { raw ->
            callback(unquoteJsString(raw))
        }
    }

    /** PNG of the active pane into [dir]; caller passes the workspace captures folder. */
    fun captureScreenshot(dir: File): JSONObject? {
        val tab = activeTab() ?: return null
        return try {
            val web = tab.webView
            val width = web.width.coerceAtLeast(1)
            val height = web.height.coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            web.draw(Canvas(bitmap))
            dir.mkdirs()
            val file = File(dir, "browser-${System.currentTimeMillis()}.png")
            FileOutputStream(file).use { out -> bitmap.compress(Bitmap.CompressFormat.PNG, 100, out) }
            val bytes = file.length()
            bitmap.recycle()
            JSONObject().apply {
                put("file", file.absolutePath)
                put("bytes", bytes)
                put("url", web.url ?: tab.url ?: "")
                put("title", tab.title ?: "")
                put("tabId", tab.id)
                put("width", width)
                put("height", height)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "screenshot failed", t)
            null
        }
    }

    // ------------------------------------------------------------------ state

    fun snapshot(): JSONObject = JSONObject().apply {
        val tab = activeTab()
        val names = BrowserProfiles.allProfileNames(host)
        put("open", !destroyed)
        put("available", true)
        put("engine", "android-webview")
        put("profile", profileName)
        put("profiles", JSONArray(names))
        put("isolated", BrowserProfiles.isIsolated(profileName))
        put("url", tab?.url ?: JSONObject.NULL)
        put("title", tab?.title ?: JSONObject.NULL)
        put("loading", tab?.loading ?: false)
        put("progress", tab?.progress ?: 0)
        put("canGoBack", canGoBack())
        put("canGoForward", canGoForward())
        put("error", tab?.error ?: JSONObject.NULL)
        val tabsJson = JSONArray()
        for (each in tabs) {
            tabsJson.put(each.snapshot(each.id == activeTabId))
        }
        put("tabs", tabsJson)
        val panes = JSONArray()
        for ((index, tabId) in visibleTabIds.withIndex()) {
            val paneTab = tabFor(tabId) ?: continue
            panes.put(JSONObject().apply {
                put("paneId", "pane${index + 1}")
                put("tabId", paneTab.id)
                put("title", paneTab.title ?: "")
                put("url", paneTab.url ?: "")
                put("ratio", ratios.getOrElse(index) { 1f / split })
                put("active", paneTab.id == activeTabId)
            })
        }
        put("panes", panes)
        put("split", split)
        put("ratios", JSONArray().apply { ratios.forEach { put(it.toDouble()) } })
        put("tabId", activeTabId ?: JSONObject.NULL)
        put("tabCount", tabs.size)
        put("history", historyJson(tab))
        put("find", JSONObject().apply {
            put("query", tab?.findQuery ?: "")
            put("matches", tab?.findMatches ?: 0)
            put("active", tab?.findActive ?: 0)
        })
        put("zoom", zoomPercent)
        put("userAgent", if (desktopMode) "desktop" else "mobile")
        put("desktop", desktopMode)
        put("botId", spec.botId ?: JSONObject.NULL)
        put("threadId", spec.threadId ?: JSONObject.NULL)
        put("startedAt", 0L)
    }

    private fun historyJson(tab: BrowserTab?): JSONArray {
        val array = JSONArray()
        if (tab == null) return array
        try {
            val list = tab.webView.copyBackForwardList()
            val first = maxOf(0, list.currentIndex - 19)
            for (index in first until list.size) {
                val item = list.getItemAtIndex(index) ?: continue
                array.put(JSONObject().apply {
                    put("url", item.url ?: "")
                    put("title", item.title ?: "")
                    put("current", index == list.currentIndex)
                })
            }
        } catch (_: Throwable) {
        }
        return array
    }

    private fun notify(force: Boolean = false) {
        if (destroyed) return
        val now = android.os.SystemClock.uptimeMillis()
        if (!force && now - lastStateAt < 120L) return
        lastStateAt = now
        val state = try {
            snapshot()
        } catch (_: Throwable) {
            return
        }
        onStateChanged?.invoke(state)
    }

    // ----------------------------------------------------------------- panes

    private fun refreshPanes() {
        if (visibleTabIds.isEmpty()) {
            tabs.firstOrNull()?.let { visibleTabIds.add(it.id) }
        }
        while (visibleTabIds.size > split) visibleTabIds.removeAt(visibleTabIds.size - 1)
        if (activeTabId == null || tabFor(activeTabId) == null) activeTabId = visibleTabIds.firstOrNull()
        if (activeTabId !in visibleTabIds) {
            visibleTabIds[0] = activeTabId ?: visibleTabIds[0]
        }
        val pages = visibleTabIds.mapNotNull { id -> tabFor(id)?.let { BrowserPaneView.Page(it.id, it.webView, it.title ?: "") } }
        ratios = when {
            ratios.size == pages.size -> ratios
            pages.isEmpty() -> floatArrayOf(1f)
            else -> equalRatios(pages.size)
        }
        view.showPages(pages, ratios)
    }

    private fun applyPrefsToView() {
        view.setBackgroundColor(Color.WHITE)
    }

    private fun readRatioPrefs() {
        if (!spec.persist) return
        try {
            val saved = paneStore().optJSONObject(persistKey()) ?: return
            if (spec.startUrls.isNotEmpty()) return
            val savedSplit = saved.optInt("split", split)
            val savedRatios = saved.optJSONArray("ratios")
            split = savedSplit.coerceIn(1, MAX_PANES)
            if (savedRatios != null && savedRatios.length() == split) {
                ratios = normalise(FloatArray(savedRatios.length()) { savedRatios.optDouble(it, 1.0 / split).toFloat() })
            }
        } catch (_: Throwable) {
        }
    }

    private fun restoreOrStart() {
        var restored = 0
        if (spec.persist && spec.startUrls.isEmpty()) {
            try {
                val saved = paneStore().optJSONObject(persistKey())
                val urls = saved?.optJSONArray("urls")
                if (urls != null) {
                    for (index in 0 until urls.length().coerceAtMost(MAX_TABS)) {
                        val url = urls.optString(index)
                        // The browser's own start page lives on an ephemeral
                        // loopback port that changes per process; restoring it
                        // would show ERR_CONNECTION_REFUSED after a restart.
                        if (url.isBlank() || isStaleOwnHome(url)) continue
                        val tab = newTabInternal(url)
                        if (tab != null) restored += 1
                    }
                }
            } catch (_: Throwable) {
                restored = 0
            }
        }
        val starts = if (restored > 0) emptyList() else spec.startUrls
        for (url in starts) newTabInternal(url)
        if (tabs.isEmpty()) {
            val tab = newTabInternal(null)
            if (spec.homeWhenEmpty) tab?.let { loadHomeIn(it) }
        }
        if (split > tabs.size) split = tabs.size.coerceAtLeast(1)
        while (visibleTabIds.size < split) {
            val candidate = tabs.firstOrNull { it.id !in visibleTabIds } ?: break
            visibleTabIds.add(candidate.id)
        }
        if (activeTabId == null) activeTabId = visibleTabIds.firstOrNull() ?: tabs.firstOrNull()?.id
        refreshPanes()
    }

    private fun isStaleOwnHome(url: String): Boolean {
        return try {
            val parsed = android.net.Uri.parse(url)
            val host = parsed.host ?: return false
            if (host != "127.0.0.1" && host != "localhost") return false
            parsed.port != BackendClient.PORT
        } catch (_: Throwable) {
            false
        }
    }

    private fun newTabInternal(url: String?): BrowserTab? {
        if (tabs.size >= MAX_TABS) return null
        val web = buildWebView()
        val tab = BrowserTab(id = "p${nextTabNumber++}", webView = web)
        tabs.add(tab)
        attachClients(tab)
        if (visibleTabIds.size < split) visibleTabIds.add(tab.id)
        if (activeTabId == null) activeTabId = tab.id
        if (url != null) loadIn(tab, url)
        return tab
    }

    // ------------------------------------------------------------------ prefs

    private fun persistKey(): String = "pane:" + (spec.threadId?.takeIf { it.isNotBlank() } ?: "default")

    private fun paneStore(): JSONObject = try {
        val raw = prefs.getString(KEY_PANES, null)
        if (raw.isNullOrBlank()) JSONObject() else JSONObject(raw)
    } catch (_: Throwable) {
        JSONObject()
    }

    private fun persist() {
        if (!spec.persist || destroyed) return
        try {
            val store = paneStore()
            val entry = JSONObject().apply {
                put("split", split)
                put("urls", JSONArray().apply {
                    for (tab in tabs) {
                        val url = tab.url ?: tab.webView.url
                        if (!url.isNullOrBlank()) put(url)
                    }
                })
                put("ratios", JSONArray().apply { ratios.forEach { put(it.toDouble()) } })
                put("updatedAt", System.currentTimeMillis())
            }
            store.put(persistKey(), entry)
            prefs.edit().putString(KEY_PANES, store.toString()).apply()
        } catch (_: Throwable) {
        }
    }

    /** Reads the saved pane set for a thread without opening anything (for the bridge). */
    fun savedPanes(): JSONObject {
        val saved = paneStore().optJSONObject(persistKey()) ?: return JSONObject()
        return JSONObject().apply {
            put("split", saved.optInt("split", 1))
            put("urls", saved.optJSONArray("urls") ?: JSONArray())
            put("ratios", saved.optJSONArray("ratios") ?: JSONArray())
        }
    }

    // --------------------------------------------------------------- WebView

    @SuppressLint("SetJavaScriptEnabled")
    private fun buildWebView(): BrowserPullWebView {
        val web = BrowserPullWebView(host.applicationContext) { reload() }
        BrowserProfiles.profile(profileName)?.let { profile ->
            try {
                WebViewCompat.setProfile(web, profile.name)
            } catch (t: Throwable) {
                Log.w(TAG, "could not attach the browser profile", t)
            }
        }
        applySettings(web)
        web.setBackgroundColor(Color.WHITE)
        try {
            BrowserProfiles.cookieManager(profileName)?.let { cookies ->
                cookies.setAcceptCookie(true)
                cookies.setAcceptThirdPartyCookies(web, false)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "could not configure browser cookies", t)
        }
        try {
            web.addJavascriptInterface(PageBridge(), PAGE_BRIDGE_NAME)
        } catch (_: Throwable) {
        }
        web.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            onDownload?.invoke(url, userAgent, contentDisposition, mimeType)
        }
        installPageHelpers(web)
        return web
    }

    private fun applySettings(web: WebView) {
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            blockNetworkImage = false
            blockNetworkLoads = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            mediaPlaybackRequiresUserGesture = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            safeBrowsingEnabled = true
            cacheMode = WebSettings.LOAD_DEFAULT
            builtInZoomControls = false
            displayZoomControls = false
            textZoom = zoomPercent
            useWideViewPort = desktopMode
            loadWithOverviewMode = desktopMode
            setGeolocationEnabled(false)
            userAgentString = if (desktopMode) DESKTOP_UA else "${WebSettings.getDefaultUserAgent(host)} OpenMausBotBrowser/${BuildConfig.VERSION_NAME}"
        }
    }

    private fun attachClients(tab: BrowserTab) {
        tab.webView.webViewClient = browserClient()
        tab.webView.webChromeClient = browserChromeClient()
        @Suppress("DEPRECATION")
        tab.webView.setFindListener { active, matches, _ ->
            tab.findMatches = matches
            tab.findActive = if (matches > 0) active + 1 else 0
            notify()
        }
    }

    private fun browserClient(): WebViewClient = object : WebViewClient() {

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (!request.isForMainFrame) return false
            val uri = request.url
            if (!BrowserPolicy.isHttp(uri)) return true
            return BrowserPolicy.refusal(uri, BrowserBridge.ownPorts()) != null
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val uri = request.url
            if (uri.scheme != "http" && uri.scheme != "https") return null
            val refusal = BrowserPolicy.refusal(uri, BrowserBridge.ownPorts()) ?: return null
            val body = "Blocked by the OpenMausBot virtual browser: $refusal"
            return WebResourceResponse(
                "text/plain",
                "utf-8",
                403,
                "Forbidden",
                mapOf("cache-control" to "no-store"),
                ByteArrayInputStream(body.toByteArray(Charsets.UTF_8)),
            )
        }

        override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
            super.onPageStarted(view, url, favicon)
            val tab = tabForWebView(view) ?: return
            if (url != null) tab.url = url
            tab.loading = true
            tab.progress = 5
            tab.title = null
            tab.error = null
            tab.rendererGone = false
            tab.findMatches = 0
            tab.findActive = 0
            notify(force = true)
            if (!helpersUseDocumentStart && view != null) {
                view.evaluateJavascript(PAGE_HELPER_JS, null)
            }
        }

        override fun onPageFinished(view: WebView?, url: String?) {
            super.onPageFinished(view, url)
            val tab = tabForWebView(view) ?: return
            val committed = view?.url ?: url
            if (committed != null && (url == null || url == committed)) {
                tab.url = committed
                BrowserBridge.recordVisit(committed, profileName)
            }
            tab.loading = false
            tab.progress = 100
            if (tab.findQuery.isNotBlank()) {
                try {
                    @Suppress("DEPRECATION")
                    tab.webView.findAllAsync(tab.findQuery)
                } catch (_: Throwable) {
                }
            }
            notify(force = true)
            persist()
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
            super.doUpdateVisitedHistory(view, url, isReload)
            val tab = tabForWebView(view) ?: return
            if (url != null) tab.url = url
            notify()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            super.onReceivedError(view, request, error)
            if (!request.isForMainFrame) return
            val tab = tabForWebView(view) ?: return
            val description = error.description?.toString().orEmpty()
            if (description.contains("ERR_ABORTED", ignoreCase = true)) return
            if (error.errorCode == ERROR_UNKNOWN && description.isBlank()) return
            setError(tab, "network", error.errorCode.toString(), description.ifBlank { "Page did not load" }, request.url.toString())
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            super.onReceivedHttpError(view, request, response)
            if (!request.isForMainFrame) return
            val tab = tabForWebView(view) ?: return
            val status = response.statusCode
            if (status < 400) return
            setError(tab, "http", status.toString(), "HTTP $status ${response.reasonPhrase.orEmpty()}".trim(), request.url.toString())
        }

        override fun onReceivedSslError(view: WebView?, handler: SslErrorHandler?, error: android.net.http.SslError?) {
            super.onReceivedSslError(view, handler, error)
            handler?.cancel()
            val tab = tabForWebView(view) ?: return
            setError(tab, "tls", "tls", "The page's certificate could not be verified, so it was not opened.", error?.url ?: tab.url.orEmpty())
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            val tab = tabForWebView(view) ?: return true
            tab.rendererGone = true
            tab.loading = false
            setError(tab, "crash", "renderer", "The page's renderer stopped. Try again to reload it.", tab.url.orEmpty())
            return true
        }
    }

    private fun browserChromeClient(): WebChromeClient = object : WebChromeClient() {
        override fun onProgressChanged(view: WebView?, newProgress: Int) {
            super.onProgressChanged(view, newProgress)
            val tab = tabForWebView(view) ?: return
            tab.progress = newProgress
            notify()
        }

        override fun onReceivedTitle(view: WebView?, title: String?) {
            super.onReceivedTitle(view, title)
            val tab = tabForWebView(view) ?: return
            tab.title = title?.takeIf { it.isNotBlank() }
            notify(force = true)
        }

        override fun onPermissionRequest(request: PermissionRequest) {
            request.deny()
        }

        override fun onGeolocationPermissionsShowPrompt(origin: String?, callback: GeolocationPermissions.Callback?) {
            callback?.invoke(origin, false, false)
        }

        override fun onShowFileChooser(
            view: WebView?,
            filePathCallback: ValueCallback<Array<Uri>>?,
            params: FileChooserParams?,
        ): Boolean {
            val handler = onFileChooser
            if (handler != null && handler(filePathCallback, params)) return true
            filePathCallback?.onReceiveValue(null)
            return true
        }

        override fun onConsoleMessage(consoleMessage: ConsoleMessage?): Boolean = true

        override fun onJsAlert(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean {
            val request = DialogRequest.Alert(message.orEmpty(), result ?: return true)
            val handler = onJsDialog
            if (handler != null && handler(request)) return true
            result?.confirm()
            return true
        }

        override fun onJsConfirm(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean {
            val request = DialogRequest.Confirm(message.orEmpty(), result ?: return true)
            val handler = onJsDialog
            if (handler != null && handler(request)) return true
            result?.cancel()
            return true
        }

        override fun onJsPrompt(
            view: WebView?,
            url: String?,
            message: String?,
            defaultValue: String?,
            result: JsPromptResult?,
        ): Boolean {
            val request = DialogRequest.Prompt(message.orEmpty(), defaultValue.orEmpty(), result ?: return true)
            val handler = onJsDialog
            if (handler != null && handler(request)) return true
            result?.cancel()
            return true
        }
    }

    private fun installPageHelpers(web: WebView) {
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            try {
                WebViewCompat.addDocumentStartJavaScript(web, PAGE_HELPER_JS, setOf("*"))
                helpersUseDocumentStart = true
                return
            } catch (t: Throwable) {
                Log.w(TAG, "document-start helper unavailable", t)
            }
        }
        helpersUseDocumentStart = false
    }

    /** Receives `window.open` / `target=_blank` requests from page JS. */
    inner class PageBridge {
        @android.webkit.JavascriptInterface
        fun openTab(url: String?): Boolean {
            val normalized = BrowserPolicy.normalize(url.orEmpty()) ?: return false
            if (BrowserPolicy.refusal(Uri.parse(normalized), BrowserBridge.ownPorts()) != null) return false
            host.runOnUiThread { newTab(normalized) }
            return true
        }

        @android.webkit.JavascriptInterface
        fun openInCurrentTab(url: String?): Boolean {
            val normalized = BrowserPolicy.normalize(url.orEmpty()) ?: return false
            if (BrowserPolicy.refusal(Uri.parse(normalized), BrowserBridge.ownPorts()) != null) return false
            host.runOnUiThread { load(normalized) }
            return true
        }
    }

    private fun setError(tab: BrowserTab, kind: String, code: String, description: String, url: String) {
        tab.error = JSONObject().apply {
            put("kind", kind)
            put("code", code)
            put("description", description)
            put("url", url)
        }
        tab.loading = false
        val error = tab.error
        if (error != null && tab.id == activeTabId) onError?.invoke(error)
        notify(force = true)
    }

    // --------------------------------------------------------------- teardown

    fun destroy() {
        if (destroyed) return
        persist()
        destroyed = true
        for (tab in tabs) destroyWebView(tab)
        tabs.clear()
        sandboxTabs.clear()
        visibleTabIds.clear()
        activeTabId = null
        try {
            view.removeAllViews()
        } catch (_: Throwable) {
        }
    }

    private fun destroyWebView(tab: BrowserTab) {
        try {
            (tab.webView.parent as? ViewGroup)?.removeView(tab.webView)
            tab.webView.webViewClient = WebViewClient()
            tab.webView.webChromeClient = WebChromeClient()
            tab.webView.removeJavascriptInterface(PAGE_BRIDGE_NAME)
            tab.webView.stopLoading()
            tab.webView.destroy()
        } catch (_: Throwable) {
        }
    }

    private fun equalRatios(count: Int): FloatArray =
        if (count <= 0) floatArrayOf(1f) else FloatArray(count) { 1f / count }

    private fun normalise(values: FloatArray): FloatArray {
        if (values.isEmpty()) return floatArrayOf(1f)
        val safe = values.map { if (it.isFinite() && it > 0f) it else 0.01f }
        val sum = safe.sum()
        return FloatArray(values.size) { safe[it] / sum }
    }

    private fun unquoteJsString(raw: String?): String? {
        if (raw == null) return null
        return try {
            val parsed = JSONObject("{\"v\":$raw}")
            if (parsed.isNull("v")) null else parsed.optString("v")
        } catch (_: Throwable) {
            raw
        }
    }

    companion object {
        const val TAG = "OMB-BrowserSurface"
        const val MAX_TABS = 8
        const val MAX_PANES = 3
        private const val PREFS = "omb-browser"
        private const val KEY_ZOOM = "zoom"
        private const val KEY_DESKTOP = "desktop-mode"
        private const val KEY_PANES = "panes"
        private const val PAGE_BRIDGE_NAME = "OmbBrowserPage"

        private const val DESKTOP_UA =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 OpenMausBotBrowser/${BuildConfig.VERSION_NAME}"

        private const val PAGE_TEXT_JS =
            "(function(){try{var t=(document.body&&document.body.innerText)||'';return t.replace(/\\s+/g,' ').trim().slice(0,4000)}catch(e){return ''}})()"

        /** The same page helper BrowserActivity used: popups become real tabs. */
        private val PAGE_HELPER_JS = """
            (function () {
              try {
                if (window.__ombVirtualBrowser) return;
                window.__ombVirtualBrowser = true;
                var native = window.OmbBrowserPage;
                var open = window.open;
                window.open = function (url) {
                  try {
                    var target = String(url == null ? "" : url);
                    if (/^https?:\/\//i.test(target)) {
                      if (native && native.openTab && native.openTab(target)) return null;
                      window.location.assign(target);
                      return null;
                    }
                  } catch (e) {}
                  try { return open.apply(window, arguments); } catch (e) { return null; }
                };
                document.addEventListener('click', function (event) {
                  try {
                    var node = event.target;
                    if (!node || !node.closest) return;
                    var anchor = node.closest('a[target]');
                    if (!anchor) return;
                    var rel = String(anchor.getAttribute('target') || '').toLowerCase();
                    if (rel !== '_blank' && rel !== '_new') return;
                    var href = anchor.href || '';
                    if (!/^https?:\/\//i.test(href)) return;
                    if (native && native.openTab && native.openTab(href)) {
                      event.preventDefault();
                      return;
                    }
                    event.preventDefault();
                    window.location.assign(href);
                  } catch (e) {}
                }, true);
              } catch (e) {}
            })();
        """.trimIndent()
    }
}

/**
 * The chat split layout registers itself here so the bridge and the agent can
 * open a page into the embedded browser pane instead of a full-screen window.
 */
internal interface BrowserPaneHost {
    fun isAlive(): Boolean
    fun openSplit(url: String?, botId: String?, threadId: String?): JSONObject
    fun paneState(): JSONObject
}


