package com.openmausbot.android

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.lang.ref.WeakReference
import java.net.URLEncoder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The Android virtual browser, owned by the `:app` process.
 *
 * This is the mobile counterpart of the desktop browser panel: native
 * [BrowserActivity] windows (multi-tab, per-bot WebView profiles), driven from
 * the app page through `window.ogb.browser` (see `ogb-shim.js`), from native
 * code through this object, and from the agent through the `android_browser_*`
 * MCP tools (which reach this object via the `:app` WebBridgeServer).
 *
 * The desktop contract is mapped onto the phone where the concept exists:
 * `open` = the panel's browserPane show, `navigate`/`history`/`reload`/
 * `tabNew`/`tabClose`/`tabSelect` = the panel's
 * `/api/bots/:id/browser/action` commands, `state` = its `url`/`tabs`/`control`
 * events, `sites`/`signOut` = the shape of `GET /api/browser-sites` and
 * `POST /api/browser-sites/sign-out`, `screenshot` = a workspace PNG the agent
 * can read, like the headless `android_web_state` screenshot contract.
 *
 * Isolation: pages run in their own WebView [androidx.webkit.Profile], never in
 * the app WebView's session; each bot gets a persistent profile derived from
 * its id ([BrowserProfiles]). OpenMausBot's own loopback services are refused
 * by [BrowserPolicy]; everything else that is http or https may load.
 */
object BrowserBridge {

    const val PROFILE_NAME = BrowserProfiles.BASE_PROFILE

    private const val TAG = "OMB-Browser"
    private const val PREFS = "omb-browser"
    private const val KEY_ORIGINS = "visited-origins"
    private const val KEY_ORIGINS_PREFIX = "visited-origins:"
    private const val MAX_ORIGINS = 64
    private const val OPEN_TIMEOUT_MS = 4_000L

    private val main = Handler(Looper.getMainLooper())

    @Volatile private var appContext: Context? = null

    @Volatile private var hostActivity: WeakReference<Activity>? = null

    @Volatile private var currentRef: WeakReference<BrowserActivity>? = null

    @Volatile private var emitter: ((String) -> Unit)? = null

    /** Ports of OpenMausBot's own loopback services: never opened in the browser. */
    @Volatile private var ownPorts: Set<Int> = setOf(BackendClient.PORT)

    // ------------------------------------------------------------------ wiring

    /**
     * Called once from [AndroidOgbBridge]: remembers how to start the activity,
     * keeps the page emitter, and warms the start page.
     */
    fun bind(context: Context, host: MainActivity, emit: (String) -> Unit) {
        initialize(context)
        setHost(host)
        emitter = emit
    }

    internal fun initialize(context: Context) {
        if (appContext != null) return
        val app = context.applicationContext
        appContext = app
        Thread({
            ownPorts = readOwnPorts(app)
            BrowserHomeServer.ensureStarted()
        }, "omb-browser-init").apply { isDaemon = true }.start()
    }

    /**
     * Who can start a browser window. The shell cutover means [MainActivity] is
     * only a trampoline: it finishes right after launching `AppShellActivity`,
     * so a host captured once at `window.ogb` bind time dies with it and every
     * agent `android_browser_*` call failed with "The app window is not
     * available". [OmbApplication] now feeds the resumed activity in here.
     */
    fun setHost(activity: Activity) {
        if (activity is BrowserActivity) return
        hostActivity = WeakReference(activity)
    }

    fun clearHost(activity: Activity) {
        if (hostActivity?.get() === activity) hostActivity = null
    }

    private fun hostOrNull(): Activity? =
        hostActivity?.get()?.takeIf { !it.isFinishing && !it.isDestroyed }

    fun current(): BrowserActivity? = currentRef?.get()

    internal fun onOpened(activity: BrowserActivity) {
        currentRef = WeakReference(activity)
        publish(activity)
    }

    internal fun onClosed(activity: BrowserActivity) {
        if (currentRef?.get() === activity) currentRef = null
        publish(null)
    }

    fun ownPorts(): Set<Int> = ownPorts

    fun profileName(): String = BrowserProfiles.BASE_PROFILE

    fun isIsolated(): Boolean = BrowserProfiles.isIsolated()

    // ------------------------------------------------------------------- state

    /** A page/bot calls this to read the browser's current URL, title and flags. */
    fun state(): JSONObject = stateFor(null)

    /** State of the browser window (or embedded chat pane) for [bot]. */
    fun stateFor(botProfile: String?): JSONObject {
        val activity = current()
        if (activity == null) {
            val pane = splitPane()
            if (pane != null) {
                return try {
                    onMain("split-state") { pane.state() }.let { state ->
                        if (!botProfile.isNullOrBlank() && state.optString("profile") != botProfile) {
                            closedState(botProfile)
                        } else {
                            state.put("target", "split")
                        }
                    }
                } catch (t: Throwable) {
                    Log.w(TAG, "embedded browser state failed", t)
                    closedState(botProfile)
                }
            }
            // The chat split layout may host the browser instead of BrowserActivity.
            val host = BrowserPanes.splitHost()
            if (host != null) {
                return try {
                    host.paneState()
                } catch (t: Throwable) {
                    Log.w(TAG, "pane state failed", t)
                    closedState(botProfile)
                }
            }
            val context = appContext
            val remembered = context?.let { VirtualScreenBridge.remembered(it) }
            if (remembered != null) {
                return closedState(botProfile).apply {
                    put("open", true)
                    put("target", "split")
                    put("url", remembered.optString("url"))
                    val title = remembered.optString("title")
                    if (title.isNotBlank()) put("title", title)
                }
            }
            return closedState(botProfile)
        }
        return try {
            onMain("state") {
                val snapshot = activity.snapshot()
                if (!botProfile.isNullOrBlank() && snapshot.optString("profile") != botProfile) {
                    // The open window belongs to another bot: report the closed-shaped
                    // state for the requested one instead of the wrong window's URL.
                    closedState(botProfile)
                } else {
                    snapshot
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "state failed", t)
            closedState(botProfile)
        }
    }

    /** Pushes a state snapshot to the page (`window.__ombBrowserState`). */
    internal fun publish(activity: BrowserActivity?) {
        val json = try {
            if (activity == null) closedState(null).toString() else snapshotOnMain(activity).toString()
        } catch (t: Throwable) {
            Log.w(TAG, "publish failed", t)
            return
        }
        emitter?.invoke(json)
    }

    private fun snapshotOnMain(activity: BrowserActivity): JSONObject {
        return if (Looper.myLooper() == Looper.getMainLooper()) {
            activity.snapshot()
        } else {
            onMain("state") { activity.snapshot() }
        }
    }

    private fun closedState(botProfile: String?): JSONObject = JSONObject().apply {
        val name = botProfile?.takeIf { it.isNotBlank() }
            ?: appContext?.let { BrowserProfiles.profileNameForBotOrName(it, null) }
            ?: BrowserProfiles.BASE_PROFILE
        put("open", false)
        put("available", true)
        put("engine", "android-webview")
        put("profile", name)
        put("profiles", JSONArray())
        put("isolated", BrowserProfiles.isIsolated(name))
        put("url", JSONObject.NULL)
        put("title", JSONObject.NULL)
        put("loading", false)
        put("progress", 0)
        put("canGoBack", false)
        put("canGoForward", false)
        put("error", JSONObject.NULL)
        put("tabs", JSONArray())
        put("tabId", JSONObject.NULL)
        put("tabCount", 0)
        put("history", JSONArray())
        put("find", JSONObject().put("open", false).put("query", "").put("matches", 0).put("active", 0))
        put("zoom", 100)
        put("userAgent", "mobile")
        put("desktop", false)
        put("botId", JSONObject.NULL)
        put("threadId", JSONObject.NULL)
        put("startedAt", 0L)
    }

    // ---------------------------------------------------------------- commands

    /**
     * Opens the browser on [url], or focuses it and navigates when already open.
     *
     * [options] may carry `botId`, `threadId` and `newTab`. The bot/thread pick
     * the persistent WebView profile; opening with a different bot while
     * another bot's window is up replaces the window instead of mixing
     * sessions.
     */
    fun open(url: String?, options: JSONObject? = null): JSONObject {
        val raw = url?.trim()?.takeIf { it.isNotEmpty() }
        var normalized: String? = null
        if (raw != null) {
            normalized = BrowserPolicy.normalize(raw)
            if (normalized == null) return fail("Only http and https addresses can open in the virtual browser.")
            val refusal = BrowserPolicy.refusal(Uri.parse(normalized), ownPorts)
            if (refusal != null) return fail(refusal)
        }
        val botId = options?.optString("botId")?.trim()?.takeIf { it.isNotBlank() }
        val threadId = options?.optString("threadId")?.trim()?.takeIf { it.isNotBlank() }
        val newTab = options?.optBoolean("newTab", false) == true
        val target = options?.optString("target")?.trim()?.lowercase().orEmpty()
        val wantedProfile = BrowserProfiles.profileNameFor(botId)
        val context = appContext

        // The chat's right-hand browser region can take the page instead of a
        // separate window. "split" asks for it explicitly; an already-open
        // split region takes the page by default, like the desktop panel.
        val host = BrowserPanes.splitHost()
        // Moze: the agent's visible browser belongs on the chat's virtual
        // screen, so every target prefers the embedded pane over a window.
        if (host == null && (target == "split" || target.isEmpty()) && normalized != null) {
            // The agent's browser tools run in :harness; the Flutter shell lives
            // in :app. Hand the page to the chat's virtual screen there.
            val context = appContext
            if (context != null &&
                VirtualScreenBridge.requestSplit(context, normalized, botId, threadId)
            ) {
                return JSONObject().apply {
                    put("ok", true)
                    put("target", "split")
                    put("url", normalized)
                    put("state",
                        VirtualScreenBridge.remembered(context) ?: closedState(wantedProfile))
                }
            }
        }
        if (host != null) {
            val opened = try {
                host.openInSplit(normalized, botId, threadId)
            } catch (t: Throwable) {
                Log.w(TAG, "split pane refused the page", t)
                false
            }
            if (opened) {
                if (context != null) BrowserProfiles.rememberBot(context, botId, wantedProfile)
                val state = awaitSplitState(botId?.let { wantedProfile }, normalized)
                return JSONObject().apply {
                    put("ok", true)
                    put("target", "split")
                    put("state", state)
                }
            }
            if (target == "split") return fail("The chat browser pane did not open the page.")
        }

        var existing = current()
        val first = existing
        if (first != null && first.currentProfileName() != wantedProfile) {
            try {
                onMain("open") { first.closeNow() }
            } catch (t: Throwable) {
                Log.w(TAG, "could not close the previous browser window", t)
            }
            val deadline = System.currentTimeMillis() + 2_000
            while (System.currentTimeMillis() < deadline && current() != null) {
                try {
                    Thread.sleep(30)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    break
                }
            }
            existing = current()
        }
        if (existing != null) {
            val opened = existing
            try {
                onMain("open") {
                    when {
                        newTab -> opened.newTab(url = normalized)
                        normalized != null -> opened.load(normalized)
                        else -> opened.loadHome()
                    }
                }
                awaitSettled(opened, 6_000)
            } catch (t: Throwable) {
                return fail(t.message ?: "The virtual browser could not navigate.")
            }
            if (context != null) BrowserProfiles.rememberBot(context, botId, wantedProfile)
            return ok(opened)
        }
        val started = onMain("open") {
            val host = hostOrNull()
            val launcher = host ?: appContext ?: return@onMain false
            try {
                val intent = BrowserActivity.intent(launcher, normalized, botId, threadId)
                // An application context needs a task of its own; an activity keeps the caller's task so Back returns there.
                if (host == null) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                launcher.startActivity(intent)
                true
            } catch (t: Throwable) {
                Log.w(TAG, "cannot start the virtual browser", t)
                false
            }
        }
        if (!started) return fail("The app window is not available to open the virtual browser.")
        // The activity registers itself in onCreate, which runs right after startActivity.
        val deadline = System.currentTimeMillis() + OPEN_TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            val opened = current()
            if (opened != null) {
                if (newTab && normalized != null) {
                    try {
                        onMain("open") { opened.newTab(url = normalized) }
                    } catch (_: Throwable) {
                    }
                }
                awaitSettled(opened, 6_000)
                if (context != null) BrowserProfiles.rememberBot(context, botId, wantedProfile)
                return ok(opened)
            }
            try {
                Thread.sleep(40)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                break
            }
        }
        return fail("The virtual browser did not open.")
    }

    fun navigate(url: String): JSONObject {
        val normalized = BrowserPolicy.normalize(url)
            ?: return fail("Only http and https addresses can open in the virtual browser.")
        val refusal = BrowserPolicy.refusal(Uri.parse(normalized), ownPorts)
        if (refusal != null) return fail(refusal)
        val activity = current() ?: return open(normalized)
        return try {
            onMain("navigate") { activity.load(normalized) }
            awaitSettled(activity, 6_000)
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "The virtual browser could not navigate.")
        }
    }

    fun back(): JSONObject = act("back") { it.goBackOnce() }

    fun forward(): JSONObject = act("forward") { it.goForwardOnce() }

    fun reload(): JSONObject = act("reload") {
        it.reloadPage()
        true
    }

    fun home(): JSONObject {
        val activity = current() ?: return open(null)
        return try {
            onMain("home") { activity.loadHome() }
            awaitSettled(activity, 6_000)
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "The start page could not open.")
        }
    }

    fun close(): JSONObject {
        val activity = current()
        if (activity != null) {
            try {
                onMain("close") { activity.closeNow() }
            } catch (t: Throwable) {
                Log.w(TAG, "close failed", t)
            }
            currentRef = null
            publish(null)
        }
        return ok(null)
    }

    // -------------------------------------------------------------------- tabs

    fun tabNew(url: String? = null): JSONObject {
        val normalized = url?.takeIf { it.isNotBlank() }?.let { BrowserPolicy.normalize(it) }
        if (!url.isNullOrBlank() && normalized == null) {
            return fail("Only http and https addresses can open in the virtual browser.")
        }
        if (normalized != null) {
            val refusal = BrowserPolicy.refusal(Uri.parse(normalized), ownPorts)
            if (refusal != null) return fail(refusal)
        }
        val activity = current() ?: return open(normalized, JSONObject().put("newTab", true))
        return try {
            val tab = onMain("tabNew") { activity.newTab(url = normalized) }
            if (tab == null) return fail("The virtual browser cannot open another tab.")
            awaitSettled(activity, 4_000)
            ok(activity).put("tabId", tab.id)
        } catch (t: Throwable) {
            fail(t.message ?: "The virtual browser could not open a tab.")
        }
    }

    fun tabClose(tabId: String? = null): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            val closed = onMain("tabClose") { activity.closeTab(tabId) }
            if (!closed) return fail("That tab is not open.")
            awaitSettled(activity, 2_000)
            ok(current())
        } catch (t: Throwable) {
            fail(t.message ?: "The virtual browser could not close the tab.")
        }
    }

    fun tabSelect(tabId: String?): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            val selected = onMain("tabSelect") { activity.selectTab(tabId) }
            if (!selected) return fail("That tab is not open.")
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "The virtual browser could not select the tab.")
        }
    }

    // --------------------------------------------------------------- page tools

    /** Find [text] in the active tab, waits briefly for the match count, returns state. */
    fun find(text: String, forward: Boolean = true): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        val query = text.trim()
        if (query.isEmpty()) return fail("The find query is empty.")
        return try {
            onMain("find") { activity.findInPage(query) }
            awaitFind(activity, 1_200)
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "Find in page failed.")
        }
    }

    fun findNext(forward: Boolean = true): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            val moved = onMain("findNext") { activity.findNext(forward) }
            if (!moved) return fail("There is no find query to move through.")
            awaitFind(activity, 600)
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "Find in page failed.")
        }
    }

    fun clearFind(): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            onMain("clearFind") { activity.clearFind() }
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "Find in page failed.")
        }
    }

    fun share(): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            val shared = onMain("share") { activity.sharePage() }
            if (!shared) return fail("There is no page to share yet.")
            ok(activity).put("shared", true)
        } catch (t: Throwable) {
            fail(t.message ?: "The page could not be shared.")
        }
    }

    /** Sets the zoom percent (50-200) or steps it by [delta]; returns the new value. */
    fun zoom(percent: Int?, delta: Int?): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            val value = onMain("zoom") {
                when {
                    percent != null -> activity.setZoom(percent)
                    delta != null -> activity.zoomStep(delta)
                    else -> activity.setZoom(100)
                }
            }
            ok(activity).put("zoom", value)
        } catch (t: Throwable) {
            fail(t.message ?: "The page zoom could not change.")
        }
    }

    /** `mode`: "desktop" or "mobile". Returns the applied UA mode. */
    fun userAgent(mode: String): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        val desktop = when (mode.trim().lowercase()) {
            "desktop", "desktop_site", "desktopsite", "pc" -> true
            "mobile", "phone", "default" -> false
            else -> return fail("Unknown user-agent mode \"$mode\" (use desktop or mobile).")
        }
        return try {
            onMain("userAgent") { activity.setDesktopMode(desktop) }
            ok(activity).put("userAgent", if (desktop) "desktop" else "mobile")
        } catch (t: Throwable) {
            fail(t.message ?: "The user agent could not change.")
        }
    }

    /**
     * Captures the active tab's viewport as a PNG in the active workspace's
     * `captures/` folder. The agent can then point at the file path (the same
     * contract the headless `android_web_state` screenshot uses).
     */
    fun screenshot(): JSONObject {
        val activity = current() ?: return splitScreenshot()
        if (Looper.myLooper() == Looper.getMainLooper()) {
            // A page call is already off the main thread; a main-thread caller
            // cannot block for a bitmap, so capture synchronously here.
            val shot = activity.captureScreenshot()
                ?: return fail("The page could not be captured.")
            return ok(activity).put("screenshot", shot)
        }
        val latch = CountDownLatch(1)
        var shot: JSONObject? = null
        try {
            onMain("screenshot") {
                shot = activity.captureScreenshot()
                latch.countDown()
            }
            latch.await(8_000, TimeUnit.MILLISECONDS)
        } catch (t: Throwable) {
            return fail(t.message ?: "The page could not be captured.")
        }
        val captured = shot ?: return fail("The page could not be captured.")
        return ok(activity).put("screenshot", captured)
    }

    /**
     * Moze: when the page lives on the chat's virtual screen there is no
     * BrowserActivity, so screenshot/state read the embedded pane directly.
     */
    private fun splitPane(): com.openmausbot.android.BrowserPaneController? =
        BrowserPanes.splitController()

    private fun awaitSplitState(profile: String?, url: String?): JSONObject {
        val deadline = android.os.SystemClock.elapsedRealtime() + 2_000L
        var state = stateFor(profile)
        while (Looper.myLooper() != Looper.getMainLooper() &&
            (!state.optBoolean("open") ||
                (url != null && state.optString("url").trimEnd('/') != url.trimEnd('/') && !state.optBoolean("loading"))) &&
            android.os.SystemClock.elapsedRealtime() < deadline
        ) {
            try {
                Thread.sleep(40L)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                break
            }
            state = stateFor(profile)
        }
        return state
    }

    private fun splitScreenshot(): JSONObject {
        val pane = splitPane() ?: return fail("The virtual browser is not open.")
        val context = appContext ?: return fail("The virtual browser is not open.")
        val dir = File(WorkspaceStore(context).active().dir, "captures")
        val shot = try {
            onMain("split-screenshot") { pane.screenshot(dir) }
        } catch (t: Throwable) {
            Log.w(TAG, "split screenshot failed", t)
            null
        } ?: return fail("The page could not be captured.")
        return JSONObject().apply {
            put("ok", true)
            put("target", "split")
            put("screenshot", shot)
        }
    }

    private fun splitStateWithText(): JSONObject {
        val pane = splitPane() ?: return failClosedWithText()
        val base = try {
            onMain("split-state") { pane.state() }.put("target", "split")
        } catch (t: Throwable) {
            return failClosedWithText()
        }
        if (Looper.myLooper() == Looper.getMainLooper()) return base.put("text", "")
        val textLatch = CountDownLatch(1)
        var text: String? = null
        try {
            onMain("split-page-text") {
                pane.pageText { value ->
                    text = value
                    textLatch.countDown()
                }
            }
            textLatch.await(3_000, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
        }
        return base.put("text", text ?: "")
    }

    /** State plus the visible page text, for the agent's state tool. */
    fun stateWithText(): JSONObject {
        val activity = current() ?: return splitStateWithText()
        val base = state()
        val text = pageText()
        return base.put("text", text ?: "")
    }

    private fun failClosedWithText(): JSONObject = JSONObject().apply {
        put("ok", false)
        put("error", "The virtual browser is not open.")
        put("state", state())
        put("text", "")
    }

    fun pageText(): String? {
        val activity = current() ?: return null
        if (Looper.myLooper() == Looper.getMainLooper()) return null
        val latch = CountDownLatch(1)
        var value: String? = null
        try {
            onMain("pageText") {
                activity.pageText { text ->
                    value = text
                    latch.countDown()
                }
            }
            latch.await(6_000, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
            return null
        }
        return value
    }

    /** Evaluates page JavaScript in the active tab (agent `eval` action). */
    fun evaluate(script: String): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        if (script.isBlank()) return fail("Nothing to evaluate.")
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return fail("JavaScript evaluation must run off the UI thread.")
        }
        val latch = CountDownLatch(1)
        var value: String? = null
        try {
            onMain("evaluate") {
                activity.evaluateJavascript(script) { raw ->
                    value = raw
                    latch.countDown()
                }
            }
            latch.await(12_000, TimeUnit.MILLISECONDS)
        } catch (t: Throwable) {
            return fail(t.message ?: "JavaScript evaluation failed.")
        }
        return ok(activity).put("result", value ?: JSONObject.NULL)
    }

    /** The desktop panel's command vocabulary, mapped onto this surface. */
    fun command(command: JSONObject): JSONObject {
        return when (val type = command.optString("type")) {
            "navigate" -> navigate(command.optString("url"))
            "history" -> if (command.optInt("delta", 0) < 0) back() else forward()
            "reload", "restart" -> reload()
            "tabNew" -> if (command.optString("url").isNotBlank()) tabNew(command.optString("url")) else tabNew(null)
            "tabClose" -> tabClose(command.optString("tabId").takeIf { it.isNotBlank() })
            "tabSelect" -> tabSelect(command.optString("tabId").takeIf { it.isNotBlank() })
            "find" -> {
                val text = command.optString("text").ifBlank { command.optString("query") }
                if (command.optBoolean("clear", false)) clearFind() else find(text)
            }
            "findNext" -> findNext(true)
            "findPrev" -> findNext(false)
            "share" -> share()
            "zoom" -> zoom(
                if (command.has("percent")) command.optInt("percent") else null,
                if (command.has("delta")) command.optInt("delta") else null,
            )
            "userAgent" -> userAgent(command.optString("mode").ifBlank { "mobile" })
            "screenshot" -> screenshot()
            "split" -> setVisiblePanes(command.optInt("count", 2).coerceIn(1, BrowserSurface.MAX_PANES))
            "panes" -> {
                val urls = ArrayList<String>()
                val array = command.optJSONArray("urls")
                if (array != null) for (index in 0 until array.length()) array.optString(index).takeIf { it.isNotBlank() }?.let(urls::add)
                if (urls.isEmpty()) command.optString("url").takeIf { it.isNotBlank() }?.let(urls::add)
                openPanes(urls, null, command.optString("botId").takeIf { it.isNotBlank() }, command.optString("threadId").takeIf { it.isNotBlank() })
            }
            "takeControl", "releaseControl", "resize", "client_drops", "ack", "dialog" -> ok(current())
            else -> fail("The virtual browser does not support the browser command \"$type\".")
        }
    }

    /** Opens [urls] as visible panes (1..3) in the embedded chat pane or a window. */
    fun openPanes(urls: List<String>, ratios: FloatArray? = null, botId: String? = null, threadId: String? = null): JSONObject {
        val clean = urls.mapNotNull { raw ->
            val normalized = BrowserPolicy.normalize(raw) ?: return@mapNotNull null
            if (BrowserPolicy.refusal(Uri.parse(normalized), ownPorts) != null) null else normalized
        }
        if (clean.isEmpty()) return fail("No http or https page to open.")
        val host = BrowserPanes.splitHost()
        if (host != null) {
            val opened = try {
                host.openSplit(clean.first(), botId, threadId)
            } catch (t: Throwable) {
                false
            }
            if (opened) return ok(null).put("target", "split")
        }
        val activity = current()
        if (activity != null) {
            return try {
                onMain("openPanes") { activity.openPanes(clean, ratios) }
                awaitSettled(activity, 6_000)
                ok(activity)
            } catch (t: Throwable) {
                fail(t.message ?: "The browser could not split into panes.")
            }
        }
        val started = onMain("openPanes") {
            val host = hostOrNull()
            val launcher = host ?: appContext ?: return@onMain false
            try {
                val intent = BrowserActivity.intent(launcher, clean.first(), botId, threadId, panes = clean.size, paneUrls = clean)
                if (host == null) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                launcher.startActivity(intent)
                true
            } catch (t: Throwable) {
                Log.w(TAG, "cannot start split browser", t)
                false
            }
        }
        if (!started) return fail("The app window is not available to open the virtual browser.")
        val deadline = System.currentTimeMillis() + OPEN_TIMEOUT_MS
        while (System.currentTimeMillis() < deadline) {
            val opened = current()
            if (opened != null) {
                awaitSettled(opened, 6_000)
                return ok(opened)
            }
            try {
                Thread.sleep(40)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                break
            }
        }
        return fail("The virtual browser did not open.")
    }

    /** Shows [count] panes side by side (1..3) in the open browser surface. */
    fun setVisiblePanes(count: Int, ratios: FloatArray? = null): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            val changed = onMain("setVisiblePanes") { activity.setVisiblePanes(count, ratios) }
            if (!changed) return fail("That split is not possible with the open tabs.")
            ok(activity)
        } catch (t: Throwable) {
            fail(t.message ?: "The browser could not split into panes.")
        }
    }

    private fun act(name: String, block: (BrowserActivity) -> Boolean): JSONObject {
        val activity = current() ?: return fail("The virtual browser is not open.")
        return try {
            // A command that arrives while a page is still loading would race
            // the navigation (history not committed yet); let it settle first.
            awaitSettled(activity)
            val moved = onMain(name) { block(activity) }
            if (moved) awaitSettled(activity, 4_000)
            if (moved) {
                ok(activity)
            } else {
                fail("The virtual browser cannot go further ${if (name == "back") "back" else "forward"}.")
            }
        } catch (t: Throwable) {
            fail(t.message ?: "The virtual browser could not move.")
        }
    }

    private fun ok(activity: BrowserActivity?): JSONObject = JSONObject().apply {
        put("ok", true)
        put("state", if (activity == null) state() else snapshotOnMain(activity))
    }

    private fun fail(message: String): JSONObject = JSONObject().apply {
        put("ok", false)
        put("error", message)
        put("state", state())
    }

    // ------------------------------------------------------------------- sites

    /**
     * The shape of `GET /api/browser-sites`: `{running, profile, sites:[{site,
     * cookies, storage, direct}]}`. With [bot] (a bot id or a profile name) the
     * answer is that bot's persistent profile; without it every profile this
     * app created is aggregated.
     */
    fun sites(bot: String? = null): JSONObject = onMain("sites") { sitesOnMain(bot) }

    /**
     * The shape of `POST /api/browser-sites/sign-out`; [site] null signs out of
     * everything for [bot] (or for every browser profile when no bot is given).
     */
    fun signOut(site: String?, bot: String? = null): JSONObject = onMain("signOut") {
        val profiles = if (bot.isNullOrBlank()) {
            BrowserProfiles.allProfileNames(appContext ?: return@onMain sitesOnMain(null))
        } else {
            listOf(BrowserProfiles.profileNameForBotOrName(appContext ?: return@onMain sitesOnMain(bot), bot))
        }
        val context = appContext
        if (context == null) return@onMain sitesOnMain(bot)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val target = site?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        for (profile in profiles) {
            val manager = BrowserProfiles.cookieManager(profile) ?: continue
            val origins = originsOf(prefs, profile)
            if (target == null) {
                BrowserProfiles.expireCookies(manager, origins, all = BrowserProfiles.isIsolated(profile))
                BrowserProfiles.clearStorage(profile, origins, all = true)
                prefs.edit().remove(originsKey(profile)).apply()
            } else {
                val matching = origins.filter { origin ->
                    val host = hostOf(origin)
                    host == target || host.endsWith(".$target")
                }
                matching.forEach { origin -> BrowserProfiles.expireCookies(manager, listOf(origin), all = false) }
                BrowserProfiles.clearStorage(profile, matching, all = false)
                val kept = origins.filter { it !in matching }
                prefs.edit().putString(originsKey(profile), JSONArray(kept).toString()).apply()
            }
        }
        publish(current())
        sitesOnMain(bot)
    }

    private fun sitesOnMain(bot: String?): JSONObject {
        val context = appContext
        if (context == null) {
            return JSONObject().put("running", current() != null).put("sites", JSONArray())
        }
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val profiles = if (bot.isNullOrBlank()) {
            BrowserProfiles.allProfileNames(context)
        } else {
            listOf(BrowserProfiles.profileNameForBotOrName(context, bot))
        }
        val sites = JSONArray()
        val seen = HashSet<String>()
        for (profile in profiles) {
            val manager = BrowserProfiles.cookieManager(profile) ?: continue
            val bySite = HashMap<String, Int>()
            for (origin in originsOf(prefs, profile)) {
                val host = hostOf(origin)
                if (host.isBlank()) continue
                val cookies = countCookies(manager, origin)
                if (cookies <= 0) continue
                bySite[host] = (bySite[host] ?: 0) + cookies
            }
            bySite.toSortedMap().forEach { (host, cookies) ->
                if (!seen.add(host)) return@forEach
                sites.put(JSONObject().apply {
                    put("site", host)
                    put("cookies", cookies)
                    put("storage", 0)
                    put("direct", true)
                    put("profile", profile)
                })
            }
        }
        val result = JSONObject().apply {
            put("running", current() != null)
            put("profile", if (bot.isNullOrBlank()) BrowserProfiles.BASE_PROFILE else BrowserProfiles.profileNameForBotOrName(context, bot))
            put("profiles", BrowserProfiles.namesJson(profiles))
            put("sites", sites)
        }
        return result
    }

    private fun countCookies(manager: android.webkit.CookieManager, origin: String): Int {
        return try {
            manager.getCookie(origin)?.split(';')?.count { it.contains('=') } ?: 0
        } catch (_: Throwable) {
            0
        }
    }

    // ------------------------------------------------------------ visit record

    /** Remembers http(s) origins a person/agent opened, per browser profile. */
    internal fun recordVisit(url: String, profileName: String) {
        val context = appContext ?: return
        val uri = try {
            Uri.parse(url)
        } catch (_: Throwable) {
            return
        }
        if (uri.scheme != "http" && uri.scheme != "https") return
        val host = uri.host?.lowercase()?.takeIf { it.isNotBlank() } ?: return
        val origin = buildString {
            append(uri.scheme)
            append("://")
            append(host)
            val port = uri.port
            if (port > 0) append(":$port")
        }
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val origins = originsOf(prefs, profileName)
        if (origins.contains(origin)) return
        origins.add(origin)
        while (origins.size > MAX_ORIGINS) origins.removeAt(0)
        prefs.edit().putString(originsKey(profileName), JSONArray(origins).toString()).apply()
        BrowserProfiles.rememberBot(context, current()?.currentBotId(), profileName)
    }

    private fun originsKey(profile: String): String = "$KEY_ORIGINS_PREFIX$profile"

    private fun originsOf(prefs: android.content.SharedPreferences, profile: String): MutableList<String> {
        val raw = prefs.getString(originsKey(profile), null)
            ?: if (profile == BrowserProfiles.BASE_PROFILE) prefs.getString(KEY_ORIGINS, null) else null
            ?: return ArrayList()
        return try {
            val array = JSONArray(raw)
            val list = ArrayList<String>(array.length())
            for (index in 0 until array.length()) {
                val value = array.optString(index)
                if (value.isNotBlank()) list.add(value)
            }
            list
        } catch (_: Throwable) {
            ArrayList()
        }
    }

    private fun hostOf(origin: String): String = try {
        Uri.parse(origin).host?.lowercase() ?: ""
    } catch (_: Throwable) {
        ""
    }

    // ---------------------------------------------------------------- plumbing

    /** Waits (bounded) for an in-flight page load before acting on history. */
    private fun awaitSettled(activity: BrowserActivity, timeoutMs: Long = 2_000) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val busy = try {
                onMain("busy") { activity.isBusy() }
            } catch (_: Throwable) {
                return
            }
            if (!busy) return
            try {
                Thread.sleep(50)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return
            }
        }
    }

    /** Find results arrive asynchronously from WebView; wait for the first count. */
    private fun awaitFind(activity: BrowserActivity, timeoutMs: Long) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val matches = try {
                onMain("findState") { activity.snapshot().optJSONObject("find")?.optInt("matches", 0) ?: 0 }
            } catch (_: Throwable) {
                0
            }
            if (matches > 0) return
            try {
                Thread.sleep(60)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return
            }
        }
    }

    private fun readOwnPorts(context: Context): Set<Int> {
        val ports = HashSet<Int>()
        ports.add(BackendClient.PORT)
        for (name in listOf("web-bridge.json", "device-bridge.json")) {
            try {
                val file = java.io.File(context.filesDir, name)
                if (!file.isFile) continue
                val port = JSONObject(file.readText()).optInt("port", 0)
                if (port > 0) ports.add(port)
            } catch (_: Throwable) {
            }
        }
        return ports
    }

    private fun <T> onMain(name: String, timeoutMs: Long = 5_000, block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val latch = CountDownLatch(1)
        var value: T? = null
        var failure: Throwable? = null
        main.post {
            try {
                value = block()
            } catch (t: Throwable) {
                failure = t
            } finally {
                latch.countDown()
            }
        }
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
            throw IllegalStateException("browser.$name timed out")
        }
        failure?.let { throw it }
        @Suppress("UNCHECKED_CAST")
        return value as T
    }
}

/**
 * URL policy for the virtual browser. Safe schemes only, and OpenMausBot's own
 * loopback services are never reachable from a page (the desktop egress gate
 * calls this class "omb" and refuses it too).
 */
internal object BrowserPolicy {

    private const val SEARCH = "https://duckduckgo.com/?q="

    private val SCHEME = Regex("^([A-Za-z][A-Za-z\\d+.-]*):")
    private val IPV4 = Regex("^\\d{1,3}(?:\\.\\d{1,3}){3}$")
    private val METADATA_HOSTS = setOf("169.254.169.254", "100.100.100.200", "metadata.google.internal")

    fun isHttp(uri: Uri): Boolean = uri.scheme == "http" || uri.scheme == "https"

    /** Turns address-bar text into an http(s) URL or a search URL; null when the scheme is refused. */
    fun normalize(raw: String): String? {
        val input = raw.trim()
        if (input.isEmpty()) return null
        if (input.any { it.isWhitespace() }) return SEARCH + encode(input)
        val scheme = SCHEME.find(input)?.groupValues?.get(1)?.lowercase()
        if (scheme != null) {
            if (scheme != "http" && scheme != "https") return null
            return if (isHttp(Uri.parse(input))) input else null
        }
        val candidate = "https://$input"
        val uri = Uri.parse(candidate)
        val host = uri.host ?: return SEARCH + encode(input)
        val local = host == "localhost" || host.contains('.') || IPV4.matches(host)
        return if (local) candidate else SEARCH + encode(input)
    }

    /** Why [uri] may not load in the virtual browser, or null when it may. */
    fun refusal(uri: Uri, ownPorts: Set<Int>): String? {
        if (!isHttp(uri)) return "Only http and https pages can open in the virtual browser."
        val host = uri.host?.lowercase()?.removePrefix("[")?.removeSuffix("]") ?: ""
        if (host.isEmpty()) return "That address has no host."
        if (host in METADATA_HOSTS) return "That address is not reachable from the virtual browser."
        if (host.startsWith("169.254.")) return "That address is not reachable from the virtual browser."
        if (host.startsWith("fe80:") || host == "::") return "That address is not reachable from the virtual browser."
        val port = uri.port
        if (port in ownPorts) {
            return "OpenMausBot's own local services are kept out of the virtual browser."
        }
        return null
    }

    private fun encode(value: String): String = try {
        URLEncoder.encode(value, "UTF-8")
    } catch (_: Throwable) {
        value
    }
}
