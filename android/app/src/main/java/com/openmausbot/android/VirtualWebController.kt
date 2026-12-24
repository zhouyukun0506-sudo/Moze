package com.openmausbot.android

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import org.json.JSONArray
import java.io.ByteArrayInputStream
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Milestone 12 Part 3: the in-app virtual browser viewport.
 *
 * A dedicated, off-screen Android [WebView] that lives in the `:app` process
 * (next to MainActivity's chat WebView) and gives agents a real headless
 * Chromium for Web tasks — no desktop Chrome binary needed. [WebBridgeServer]
 * exposes it on 127.0.0.1 and [DeviceBridgeServer] (in :harness) forwards the
 * `android_web_*` MCP tools here.
 *
 * The stage is a [FrameLayout] holding exactly one WebView. While MainActivity
 * exists the stage is attached to its window (translated fully off-screen, so
 * it is laid out, composited and screenshot-able without ever covering the
 * chat UI); [TakeoverWebActivity] reparents the same stage visibly for human
 * takeover.
 *
 * Threading model: WebView/evaluateJavascript calls must happen on the main
 * Looper, and evaluateJavascript's callback is ALSO delivered on the main
 * Looper — so the public entry points never block the main thread. They run
 * as background-thread orchestrators that issue short main-thread posts and
 * await latches on the caller (bridge IO) thread.
 *
 * Safety: http/https URLs only, `allowFileAccess = false`,
 * `MIXED_CONTENT_NEVER_ALLOW`, an isolated cookie/storage session, and
 * password field values are never read (redacted to "[REDACTED]").
 */
object VirtualWebController {

    private const val TAG = "OMB-Web"
    /** Dedicated WebView profile, never the app's default cookie jar. */
    private const val VIRTUAL_PROFILE = "omb-virtual-web"

    /** Phone viewport (CSS px) - matches a modern Android phone. */
    private const val PHONE_WIDTH = 412.0
    private const val PHONE_HEIGHT = 915.0

    /** Desktop viewport (CSS px). */
    private const val DESKTOP_WIDTH = 1280.0
    private const val DESKTOP_HEIGHT = 800.0

    private const val DESKTOP_UA =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    /** Interactive-element CSS used for both extraction and ref lookup. */
    private const val INTERACTIVE_SELECTOR =
        "a,button,input,select,textarea,[role=button],[role=link],[role=checkbox],[role=radio],[role=tab],[contenteditable]"

    @Volatile private var appContext: android.content.Context? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var stage: FrameLayout? = null
    private var webView: WebView? = null
    private var stageParent: ViewGroup? = null

    @Volatile private var hostActivity: MainActivity? = null
    @Volatile private var takeoverActivity: TakeoverWebActivity? = null
    @Volatile private var takeoverActive = false

    /** The elements[] of the last state extraction (ref -> JSON). */
    private val lastElements = java.util.Collections.synchronizedList(mutableListOf<JSONObject>())

    /** Timestamp of the last onPageFinished (0 = loading). */
    @Volatile private var loadFinishedAt = 0L

    fun ensureContext(context: android.content.Context) {
        if (appContext == null) appContext = context.applicationContext
    }

    fun isOpen(): Boolean = webView != null

    /** Ensures the stage + WebView exist. Plain post (never called from main). */
    fun prepareStage() {
        mainHandler.post {
            try {
                ensureStageOnMain()
            } catch (t: Throwable) {
                Log.w(TAG, "web stage prepare failed", t)
            }
        }
    }

    /** Called from [TakeoverWebActivity]: reparents the live stage into its slot. */
    fun takeoverForActivity(activity: TakeoverWebActivity, slot: ViewGroup) {
        takeoverActivity = activity
        mainHandler.post {
            try {
                val stageView = stage
                if (stageView != null) {
                    (stageView.parent as? ViewGroup)?.removeView(stageView)
                    stageParent = null
                    slot.addView(
                        stageView,
                        ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT,
                        ),
                    )
                    stageView.translationX = 0f
                    stageView.visibility = View.VISIBLE
                }
            } catch (t: Throwable) {
                Log.w(TAG, "takeover reparent failed", t)
            }
        }
    }

    /** The takeover window is closing: the stage goes back off-screen. */
    fun onTakeoverActivityDestroyed(activity: TakeoverWebActivity) {
        if (takeoverActivity === activity) {
            takeoverActivity = null
        }
        takeoverActive = false
        mainHandler.post {
            try {
                val stageView = stage ?: return@post
                if (hostActivity != null) {
                    attachStage()
                } else if (stageView.parent != null) {
                    (stageView.parent as? ViewGroup)?.removeView(stageView)
                }
            } catch (t: Throwable) {
                Log.w(TAG, "web stage hand-back failed", t)
            }
        }
    }

    // ------------------------------------------------------------ attachment

    /** Called from [MainActivity.onCreate] so the stage can attach to its window. */
    fun attach(activity: MainActivity) {
        hostActivity = activity
        mainCall("attach", 5_000) {
            try {
                if (webView != null && stageParent == null && takeoverActivity == null) attachStage()
            } catch (t: Throwable) {
                Log.w(TAG, "web stage attach failed", t)
            }
            JSONObject().put("ok", true)
        }
    }

    fun detach(activity: MainActivity) {
        if (hostActivity === activity) hostActivity = null
        mainCall("detach", 5_000) {
            try {
                if (stageParent != null && takeoverActivity == null) detachStage()
            } catch (t: Throwable) {
                Log.w(TAG, "web stage detach failed", t)
            }
            JSONObject().put("ok", true)
        }
    }

    /** Must be called on the main thread. */
    private fun ensureStageOnMain() {
        val context = appContext ?: throw IllegalStateException("VirtualWebController is not initialized.")
        val view = webView
        if (view == null) {
            val stageView = FrameLayout(context)
            val web = buildWebView(context)
            stageView.addView(web, FrameLayout.LayoutParams(1, 1))
            stage = stageView
            webView = web
        }
        if (stageParent == null && takeoverActivity == null) attachStage()
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun buildWebView(context: android.content.Context): WebView {
        // Full-page rasterization for off-screen captures: without this flag
        // Chromium may cull tiles outside the "visible" viewport, and
        // web.draw(Canvas(bitmap)) of the 4096px-translated stage could come
        // back blank. Must be set before the first WebView is instantiated.
        WebView.enableSlowWholeDocumentDraw()
        val web = WebView(context)
        BrowserProfiles.profile(VIRTUAL_PROFILE)?.let { profile ->
            try {
                WebViewCompat.setProfile(web, profile.name)
            } catch (t: Throwable) {
                Log.w(TAG, "could not attach the virtual browser profile", t)
            }
            try {
                profile.cookieManager.setAcceptCookie(true)
                profile.cookieManager.setAcceptThirdPartyCookies(web, false)
            } catch (t: Throwable) {
                Log.w(TAG, "could not configure the virtual browser cookies", t)
            }
        } ?: run {
            // No multi-profile provider: still never share the app's backend
            // session cookies; loopback URLs are refused below.
            runCatching {
                CookieManager.getInstance().setAcceptThirdPartyCookies(web, false)
            }
        }
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = false
            allowFileAccess = false
            allowContentAccess = false
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            mediaPlaybackRequiresUserGesture = true
            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
            builtInZoomControls = false
            displayZoomControls = false
            userAgentString = "${android.webkit.WebSettings.getDefaultUserAgent(context)} OpenMausBotVirtualWeb/${BuildConfig.VERSION_NAME}"
        }
        web.setBackgroundColor(0xFFFFFFFF.toInt())
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                // http/https only, and never loopback, metadata hosts or our own ports.
                val url = request.url.toString()
                return !SandboxUrlPolicy.isHttpUrl(url) ||
                    SandboxUrlPolicy.virtualWebRefusal(url, BrowserBridge.ownPorts()) != null
            }

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                val url = request.url.toString()
                val refusal = SandboxUrlPolicy.virtualWebRefusal(url, BrowserBridge.ownPorts())
                if (refusal == null) return null
                return WebResourceResponse(
                    "text/plain",
                    "utf-8",
                    403,
                    "Forbidden",
                    mapOf("cache-control" to "no-store"),
                    ByteArrayInputStream("Blocked: $refusal".toByteArray(Charsets.UTF_8)),
                )
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                loadFinishedAt = System.currentTimeMillis()
            }
        }
        web.webChromeClient = WebChromeClient()
        return web
    }

    private fun attachStage() {
        val stageView = stage ?: return
        if (stageParent != null) return
        val activity = hostActivity ?: return
        val root = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        (stageView.parent as? ViewGroup)?.removeView(stageView)
        // Index 0: the stage sits BEHIND the opaque chat UI, which owns every
        // touch and pixel the human sees.
        root.addView(
            stageView,
            0,
            ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        // On-screen at (0,0) but imperceptible (1% alpha behind the chat UI):
        // a fully off-screen stage (translationX = 4096) gets its Chromium
        // tiles culled on Android 15/17, so web.draw(Canvas) captured blank
        // white pages. An attached, technically-visible stage keeps the tile
        // pipeline warm so android_web_state(screenshot) gets real pixels.
        stageView.translationX = 0f
        stageView.translationY = 0f
        stageView.alpha = 0.01f
        stageView.visibility = View.VISIBLE
        stageParent = root
    }

    private fun detachStage() {
        val stageView = stage ?: return
        (stageView.parent as? ViewGroup)?.removeView(stageView)
        stageParent = null
    }

    /** Applies viewport + UA mode. Main thread only. */
    private fun applyViewportOnMain(widthCss: Float, heightCss: Float, desktopMode: Boolean) {
        val web = webView ?: return
        val density = appContext?.resources?.displayMetrics?.density ?: 2f
        val w = (widthCss * density).toInt().coerceIn(64, 4096)
        val h = (heightCss * density).toInt().coerceIn(64, 4096)
        val lp = web.layoutParams as? FrameLayout.LayoutParams ?: FrameLayout.LayoutParams(w, h)
        lp.width = w
        lp.height = h
        web.layoutParams = lp
        web.translationX = 0f
        web.translationY = 0f
        web.measure(
            View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY),
        )
        web.layout(0, 0, w, h)
        web.settings.apply {
            userAgentString = if (desktopMode) {
                DESKTOP_UA
            } else {
                "${android.webkit.WebSettings.getDefaultUserAgent(appContext)} OpenMausBotVirtualWeb/${BuildConfig.VERSION_NAME}"
            }
            useWideViewPort = desktopMode
            loadWithOverviewMode = desktopMode
        }
    }

    // -------------------------------------------------------------- entries

    fun open(args: JSONObject): JSONObject {
        val url = args.optString("url").trim()
        val desktopMode = args.optBoolean("desktopMode", false)
        val width = args.optDouble("width", if (desktopMode) DESKTOP_WIDTH else PHONE_WIDTH)
        val height = args.optDouble("height", if (desktopMode) DESKTOP_HEIGHT else PHONE_HEIGHT)
        val timeoutMs = args.optLong("timeoutMs", 20_000).coerceIn(2_000, 90_000)
        if (!SandboxUrlPolicy.isHttpUrl(url)) {
            throw IllegalArgumentException("url must start with http:// or https:// (got ${JSONObject.quote(url)})")
        }
        val refusal = SandboxUrlPolicy.virtualWebRefusal(url, BrowserBridge.ownPorts())
        if (refusal != null) throw IllegalArgumentException(refusal)
        // 1. Main thread: stage + viewport + loadUrl (quick, never blocks).
        mainCall("open", 10_000) {
            ensureStageOnMain()
            applyViewportOnMain(width.toFloat(), height.toFloat(), desktopMode)
            loadFinishedAt = 0L
            webView?.loadUrl(url)
            JSONObject().put("ok", true)
        }
        // 2. Background: wait for onPageFinished / network settle.
        val deadline = System.currentTimeMillis() + timeoutMs
        while (loadFinishedAt == 0L && System.currentTimeMillis() < deadline) {
            try {
                Thread.sleep(50)
            } catch (_: InterruptedException) {
                break
            }
        }
        try {
            Thread.sleep(700)
        } catch (_: InterruptedException) {
        }
        // 3. Background: extraction posts to main and awaits off-thread.
        return stateInternal(includeText = true, includeElements = true, screenshot = false)
    }

    fun state(args: JSONObject): JSONObject {
        val includeText = args.optBoolean("includeText", true)
        val includeElements = args.optBoolean("includeElements", true)
        val screenshot = args.optBoolean("screenshot", false)
        if (takeoverActive && screenshot) {
            return JSONObject()
                .put("takeover", true)
                .put("paused", true)
                .put("message", "Screenshots are paused while a human takeover is active.")
        }
        return stateInternal(includeText, includeElements, screenshot)
    }

    fun act(args: JSONObject): JSONObject {
        val timeoutMs = args.optLong("timeoutMs", 12_000).coerceIn(1_000, 60_000)
        if (takeoverActive) {
            throw IllegalStateException("A human takeover is active. Wait for it to end (android_web_takeover action=close).")
        }
        val action = args.optString("action").ifBlank { "" }
        when (action) {
            "click" -> actClick(args)
            "type" -> actType(args)
            "scroll" -> actScroll(args)
            "back" -> mainCall("back", 3_000) {
                webView?.goBack()
                JSONObject().put("ok", true)
            }
            "eval" -> actEval(args.optString("script"))
            "wait" -> actWait(args, timeoutMs)
            "sequence" -> {
                val steps = args.optJSONArray("steps") ?: JSONArray()
                val results = JSONArray()
                for (i in 0 until steps.length()) {
                    val step = steps.optJSONObject(i) ?: continue
                    try {
                        results.put(JSONObject().put("ok", true).put("step", act(step)))
                    } catch (t: Throwable) {
                        results.put(
                            JSONObject()
                                .put("ok", false)
                                .put("error", t.message ?: t.javaClass.simpleName)
                                .put("step", step.opt("action")),
                        )
                        break
                    }
                }
                lastElements.clear()
            }
            else -> throw IllegalArgumentException("Unknown web action: ${JSONObject.quote(action)}")
        }
        // Every act returns the settled state in one round-trip.
        settle()
        return stateInternal(includeText = true, includeElements = true, screenshot = false)
    }

    fun takeover(args: JSONObject): JSONObject {
        val action = args.optString("action", "request").ifBlank { "request" }
        val reason = args.optString("reason").ifBlank { "The AI needs your help on this page." }
        return mainCall("takeover", 10_000) {
            when (action) {
                "close" -> {
                    takeoverActive = false
                    takeoverActivity?.let { activity ->
                        activity.finishAndHandBack()
                    }
                    takeoverActivity = null
                    JSONObject().put("takeover", false).put("closed", true)
                }
                else -> {
                    val activity = hostActivity
                    if (activity == null) {
                        throw IllegalStateException(
                            "The virtual browser needs the OpenMausBot app window. Open the app once, then call android_web_takeover again.",
                        )
                    }
                    takeoverActive = true
                    val intent = android.content.Intent(activity, TakeoverWebActivity::class.java)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        .putExtra(TakeoverWebActivity.EXTRA_REASON, reason)
                    activity.startActivity(intent)
                    JSONObject()
                        .put("takeover", true)
                        .put("reason", reason)
                        .put("message", "Takeover sheet launched. Screenshots paused; the page stays live for the human.")
                }
            }
        }
    }

    fun close(): JSONObject = mainCall("close", 5_000) {
        takeoverActive = false
        detachStage()
        val web = webView
        webView = null
        stage = null
        lastElements.clear()
        web?.stopLoading()
        web?.destroy()
        JSONObject().put("closed", true)
    }

    // ------------------------------------------------------------ actions

    private fun settle() {
        try {
            Thread.sleep(250)
        } catch (_: InterruptedException) {
        }
    }

    private fun resolveSelector(args: JSONObject): String {
        val ref = args.optInt("ref", -1)
        if (ref >= 0) {
            val selector = synchronized(lastElements) {
                lastElements.getOrNull(ref)?.optString("selector").orEmpty()
            }
            if (selector.isNotBlank()) return selector
            throw IllegalArgumentException("ref $ref is stale; call android_web_state again.")
        }
        val selector = args.optString("selector").trim()
        if (selector.isNotBlank()) return selector
        throw IllegalArgumentException("ref or selector is required for this action.")
    }

    private fun actClick(args: JSONObject) {
        val x = if (args.has("x")) args.optDouble("x", Double.NaN) else Double.NaN
        val y = if (args.has("y")) args.optDouble("y", Double.NaN) else Double.NaN
        if (!x.isNaN() && !y.isNaN()) {
            // Coordinate tap: dispatch a real MotionEvent pair on the WebView.
            mainCall("tap", 3_000) {
                val web = webView
                if (web != null) {
                    val now = android.os.SystemClock.uptimeMillis()
                    val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat(), 0)
                    val up = MotionEvent.obtain(now, now + 60, MotionEvent.ACTION_UP, x.toFloat(), y.toFloat(), 0)
                    try {
                        web.dispatchTouchEvent(down)
                        web.dispatchTouchEvent(up)
                    } finally {
                        down.recycle()
                        up.recycle()
                    }
                }
                JSONObject().put("ok", true)
            }
            return
        }
        val selector = resolveSelector(args)
        evalJs(
            "(function(){" +
                "var e=document.querySelector(" + jsString(selector) + ");" +
                "if(!e) return JSON.stringify({ok:false,error:'no element matches'});" +
                "e.scrollIntoView({block:'center'});" +
                "e.focus();" +
                "e.click();" +
                "return JSON.stringify({ok:true});" +
                "})()",
        )
    }

    private fun actType(args: JSONObject) {
        val text = args.optString("text")
        val selector = resolveSelector(args)
        evalJs(
            "(function(){" +
                "var e=document.querySelector(" + jsString(selector) + ");" +
                "if(!e) return JSON.stringify({ok:false,error:'no element matches'});" +
                "e.scrollIntoView({block:'center'});" +
                "e.focus();" +
                "var proto=Object.getPrototypeOf(e);" +
                "var desc=Object.getOwnPropertyDescriptor(proto,'value');" +
                "if(desc&&desc.set){desc.set.call(e," + jsString(text) + ");}else{e.value=" + jsString(text) + ";}" +
                "e.dispatchEvent(new Event('input',{bubbles:true}));" +
                "e.dispatchEvent(new Event('change',{bubbles:true}));" +
                "return JSON.stringify({ok:true});" +
                "})()",
        )
    }

    private fun actScroll(args: JSONObject) {
        val dx = args.optDouble("dx", 0.0)
        val dy = args.optDouble("dy", 0.0)
        evalJs("(function(){window.scrollBy($dx, $dy);return JSON.stringify({ok:true, x:window.scrollX, y:window.scrollY});})()")
    }

    private fun actEval(script: String) {
        if (script.isBlank()) throw IllegalArgumentException("script is required for action=eval.")
        evalJs(script)
    }

    private fun actWait(args: JSONObject, timeoutMs: Long) {
        val selector = resolveSelector(args)
        val gone = args.optBoolean("gone", false)
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val result = evalJs(
                "(function(){var e=document.querySelector(" + jsString(selector) + ");return JSON.stringify({found:e!==null});})()",
            )
            val found = try {
                JSONObject(result).optBoolean("found", false)
            } catch (t: Throwable) {
                false
            }
            if (gone != found) return
            try {
                Thread.sleep(150)
            } catch (_: InterruptedException) {
                return
            }
        }
        throw IllegalStateException("wait timed out after ${timeoutMs}ms: $selector")
    }

    // --------------------------------------------------------------- state

    private fun stateInternal(includeText: Boolean, includeElements: Boolean, screenshot: Boolean): JSONObject {
        val payload = extractState(includeText, includeElements)
        if (includeElements) {
            lastElements.clear()
            val elements = payload.optJSONArray("elements") ?: JSONArray()
            for (i in 0 until elements.length()) {
                elements.optJSONObject(i)?.let { lastElements.add(it) }
            }
        }
        // WebView getters (url/title/progress) run checkThread(): read them
        // on the main thread, never on the calling (bridge IO) thread.
        val meta = mainCall("state", 5_000) {
            val web = webView
            JSONObject()
                .put("url", web?.url ?: "")
                .put("title", web?.title ?: "")
                .put("progress", web?.progress ?: 0)
        }
        val out = JSONObject()
            .put("url", payload.optString("url", meta.optString("url")))
            .put("title", payload.optString("title", meta.optString("title")))
            .put("loading", meta.optInt("progress") in 1 until 100)
        if (includeElements) out.put("elements", payload.optJSONArray("elements") ?: JSONArray())
        if (includeText) out.put("text", payload.optString("text", ""))
        if (screenshot) {
            val path = screenshotNow()
            out.put("screenshot", path)
        }
        return out
    }

    /** Runs the JS extractor; callable from a background thread. */
    private fun extractState(includeText: Boolean, includeElements: Boolean): JSONObject {
        val js = buildExtractorJs(includeText, includeElements)
        val raw = evalJs(js, 10_000)
        return try {
            // evaluateJavascript delivers a JSON string literal (escaped,
            // wrapped in quotes) followed by a trailing newline; trim, then
            // unescape through the JSON parser before parsing the payload.
            var text = raw.trim()
            if (text.startsWith("\"") && text.endsWith("\"")) {
                text = unquote(text)
            }
            JSONObject(text)
        } catch (t: Throwable) {
            Log.w(TAG, "state extraction parse failed", t)
            JSONObject()
        }
    }

    /** Renders the WebView into a PNG under the active workspace's captures/ folder. */
    private fun screenshotNow(): String {
        val context = appContext ?: throw IllegalStateException("No context.")
        val holder = arrayOfNulls<Bitmap>(1)
        mainCall("screenshot", 8_000) {
            val web = webView ?: throw IllegalStateException("WebView unavailable.")
            if (web.width <= 0 || web.height <= 0) throw IllegalStateException("WebView is not laid out yet.")
            val bitmap = Bitmap.createBitmap(web.width, web.height, Bitmap.Config.ARGB_8888)
            web.draw(Canvas(bitmap))
            holder[0] = bitmap
            JSONObject().put("ok", true)
        }
        val bitmap = holder[0] ?: throw IllegalStateException("Screenshot capture failed.")
        try {
            val dir = File(WorkspaceStore(context).active().dir, "captures")
            dir.mkdirs()
            val file = File(dir, "web-${System.currentTimeMillis()}.png")
            FileOutputStream(file).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 90, out)
            }
            return file.absolutePath
        } finally {
            bitmap.recycle()
        }
    }

    // ----------------------------------------------------------------- misc

    /** Runs the JS extractor; callable from a background thread. */
    private fun evalJs(js: String, timeoutMs: Long = 10_000): String {
        val done = CountDownLatch(1)
        val holder = arrayOfNulls<String>(1)
        mainHandler.post {
            try {
                val web = webView
                if (web == null) {
                    done.countDown()
                } else {
                    web.evaluateJavascript(js) { result ->
                        holder[0] = result
                        done.countDown()
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "evalJs post failed", t)
                done.countDown()
            }
        }
        if (!done.await(timeoutMs, TimeUnit.MILLISECONDS)) {
            throw IllegalStateException("JavaScript eval timed out after ${timeoutMs}ms.")
        }
        return holder[0] ?: "{}"
    }

    /**
     * Runs a short main-thread block and awaits it on the CALLER's thread.
     * The block must be quick (no waits on main-thread-delivered callbacks).
     *
     * When the CALLER is already on the main Looper (MainActivity.onCreate /
     * onDestroy call attach()/detach()), posting to mainHandler and blocking
     * on the latch would deadlock the SAME thread against itself: the posted
     * block could never run while the main thread sits in latch.await(). Run
     * the block inline instead — it is a quick, non-blocking view operation.
     */
    private fun mainCall(name: String, timeoutMs: Long, block: () -> JSONObject): JSONObject {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return block()
        }
        val latch = CountDownLatch(1)
        var result: JSONObject? = null
        var failure: Throwable? = null
        mainHandler.post {
            try {
                result = block()
            } catch (t: Throwable) {
                failure = t
            } finally {
                latch.countDown()
            }
        }
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
            throw IllegalStateException("android_web_$name timed out after ${timeoutMs}ms.")
        }
        failure?.let { throw it }
        return result ?: JSONObject()
    }

    /**
     * The JS extractor: visible interactive elements with ref/tag/role/type/
     * text/placeholder/href/selector/rect + page text. Password values are
     * NEVER read: input[type=password] is redacted to "[REDACTED]".
     */
    private fun buildExtractorJs(includeText: Boolean, includeElements: Boolean): String {
        val textPart = if (includeText) {
            "text:(document.body&&document.body.innerText?document.body.innerText.slice(0,4000):'')"
        } else {
            "text:''"
        }
        val elementsPart = if (includeElements) {
            "elements:(function(){" +
                "var out=[];" +
                "var nodes=document.querySelectorAll('$INTERACTIVE_SELECTOR');" +
                "for(var i=0;i<nodes.length&&out.length<120;i++){" +
                "var e=nodes[i];" +
                "var r=e.getBoundingClientRect();" +
                "if(r.width<2||r.height<2) continue;" +
                "var s=window.getComputedStyle(e);" +
                "if(s.visibility==='hidden'||s.display==='none'||parseFloat(s.opacity)===0) continue;" +
                "var tag=e.tagName.toLowerCase();" +
                "var type=(e.getAttribute('type')||'');" +
                "var value=(typeof e.value==='string')?e.value:'';" +
                "if(tag==='input'&&(type==='password'||e.getAttribute('autocomplete')==='current-password')){value='[REDACTED]';}" +
                "var role=e.getAttribute('role')||'';" +
                "if(!role){role=(tag==='a'?'link':(tag==='button'||tag==='input'||tag==='select'||tag==='textarea'?tag:'generic'));}" +
                "var text=(e.innerText||e.placeholder||e.getAttribute('aria-label')||value||'');" +
                "text=String(text).replace(/\\s+/g,' ').trim().slice(0,200);" +
                "out.push({ref:out.length,tag:tag,role:role,type:type," +
                "text:text," +
                "placeholder:(e.placeholder||'')," +
                "href:(e.getAttribute('href')||'')," +
                "selector:cssPath(e)," +
                "rect:[Math.round(r.left),Math.round(r.top),Math.round(r.width),Math.round(r.height)]});" +
                "}" +
                "return out;})()"
        } else {
            "elements:[]"
        }
        return "(function(){" +
            "function cssPath(el){" +
            "if(!(el instanceof Element)) return '';" +
            "var path=[];" +
            "while(el&&el.nodeType===Node.ELEMENT_NODE&&path.length<6){" +
            "var sel=el.nodeName.toLowerCase();" +
            "if(el.id){sel='#'+el.id;path.unshift(sel);break;}" +
            "var sib=el,n=1;" +
            "while((sib=sib.previousElementSibling)){if(sib.nodeName===el.nodeName)n++;}" +
            "if(n>1||el.parentNode&&el.parentNode.children.length>1){sel+=':nth-of-type('+n+')';}" +
            "path.unshift(sel);el=el.parentNode;}" +
            "return path.join(' > ');" +
            "}" +
            "return JSON.stringify({" +
            "url:location.href," +
            "title:document.title||''," +
            textPart + "," +
            elementsPart +
            "});" +
            "})()"
    }

    private fun jsString(value: String): String = JSONObject.quote(value)

    /** Unescapes the JSON string literal evaluateJavascript wraps around a JS string result. */
    private fun unquote(quoted: String): String {
        val array = JSONArray("[$quoted]")
        return array.getString(0)
    }
}
