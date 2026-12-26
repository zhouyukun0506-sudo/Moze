package com.openmausbot.android

import android.os.Build
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.WebView
import org.json.JSONArray
import org.json.JSONObject
import com.openmausbot.android.feature.chat.NativeChatEntry
import java.io.File
import java.util.concurrent.Executors

/**
 * `window.ogb` for Android, reached from `ogb-shim.js` through `window.OgbAndroid`.
 *
 * The JS side never touches the server directly for these calls: every method
 * is a Promise settled by [settle], so a slow loopback request or a system
 * dialog can never block the WebView's JS thread.
 */
class AndroidOgbBridge(
    private val activity: MainActivity,
    private val webView: WebView,
) {
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newCachedThreadPool { runnable -> Thread(runnable, "omb-ogb") }
    private val store = SecureCredentialStore(activity)

    init {
        // The virtual browser lives next to this bridge: same process, same
        // page. Binding here means window.ogb.browser works as soon as the
        // app page loads, and state changes can be pushed back to the page.
        BrowserBridge.bind(activity.applicationContext, activity) { payload -> emitBrowserState(payload) }
    }

    /** Pushes a virtual-browser state change into the page's onState listeners. */
    fun emitBrowserState(payload: String) {
        val script = "window.__ombBrowserState && window.__ombBrowserState(${JSONObject.quote(payload)});"
        main.post {
            try {
                webView.evaluateJavascript(script, null)
            } catch (_: Throwable) {
            }
        }
    }

    @JavascriptInterface
    fun info(): String = JSONObject().apply {
        put("platform", "android")
        put("arch", normalizedArch())
        put("versionName", BuildConfig.VERSION_NAME)
        put("versionCode", BuildConfig.VERSION_CODE)
        put("sdk", Build.VERSION.SDK_INT)
        put("device", "${Build.MANUFACTURER} ${Build.MODEL}".trim())
        put("port", BackendClient.PORT)
        put("url", BackendClient.BASE)
        put("filesDir", activity.filesDir.absolutePath)
        put("dataDir", AppEnv(activity).dataDir.absolutePath)
        put("workspace", AppEnv(activity).defaultWorkspace.absolutePath)
    }.toString()

    @JavascriptInterface
    fun request(id: String, method: String, argsJson: String) {
        val args = try {
            JSONArray(argsJson.ifBlank { "[]" })
        } catch (_: Throwable) {
            JSONArray()
        }
        io.execute {
            try {
                handle(id, method, args)
            } catch (t: Throwable) {
                settleError(id, t.message ?: t.javaClass.simpleName)
            }
        }
    }

    /** Lets MainActivity deliver a notification tap into the page's onOpen listeners. */
    fun deliverNotificationOpen(botId: String?, threadId: String?) {
        val target = JSONObject().apply {
            if (botId != null) put("botId", botId)
            if (threadId != null) put("threadId", threadId)
        }
        val script = "window.__ombNotifyOpen && window.__ombNotifyOpen(${JSONObject.quote(target.toString())});"
        main.post { webView.evaluateJavascript(script, null) }
    }

    /** Speech events: the page's speechStart/onSpeechTranscript/onSpeechEnd pair. */
    fun emitSpeechTranscript(payload: String) {
        val script = "window.__ombSpeechTranscript && window.__ombSpeechTranscript(${JSONObject.quote(payload)});"
        main.post { webView.evaluateJavascript(script, null) }
    }

    fun emitSpeechEnd(payload: String) {
        val script = "window.__ombSpeechEnd && window.__ombSpeechEnd(${JSONObject.quote(payload)});"
        main.post { webView.evaluateJavascript(script, null) }
    }

    /** Text, URLs or workspace files shared into the app from another Android app. */
    fun deliverShared(payload: String) {
        val script = "window.__ombShared && window.__ombShared(${JSONObject.quote(payload)});"
        main.post { webView.evaluateJavascript(script, null) }
    }

    // ------------------------------------------------------- direct JS hooks
    // These are called synchronously from ogb-shim.js (not Promise-wrapped):
    // they are cheap state notifications and must never wait on I/O.

    @JavascriptInterface
    fun setCanNavigateBack(can: Boolean) {
        main.post { activity.setInAppBackAvailable(can) }
    }

    @JavascriptInterface
    fun openWebBackWindow(id: Int) {
        main.post { activity.webBackWindows.open(id) }
    }

    @JavascriptInterface
    fun setWebBackWindowLocalBack(id: Int, enabled: Boolean) {
        main.post { activity.webBackWindows.setLocalBack(id, enabled) }
    }

    @JavascriptInterface
    fun closeWebBackWindow(id: Int) {
        main.post { activity.webBackWindows.close(id) }
    }

    @JavascriptInterface
    fun setSystemBars(background: String?, light: Boolean) {
        main.post { activity.applySystemBars(background, light) }
    }

    @JavascriptInterface
    fun snapAndAsk() {
        main.post { activity.snapAndAsk(fromGallery = false) }
    }

    @JavascriptInterface
    fun snapResult(ok: Boolean, message: String?) {
        main.post {
            android.widget.Toast.makeText(
                activity,
                message?.takeIf { it.isNotBlank() }
                    ?: if (ok) "Photo attached" else "Could not attach the photo",
                android.widget.Toast.LENGTH_SHORT,
            ).show()
            if (ok) activity.haptic("confirm") else activity.haptic("reject")
        }
    }

    @JavascriptInterface
    fun setDockVisible(visible: Boolean) {
        main.post { activity.setDockEnabled(visible) }
    }

    /**
     * The freeform team-map canvas is transform-heavy and triggers a WebView
     * compositor ghost on some GPUs. Software layers are only used while the
     * map is on screen; the rest of the app stays hardware accelerated.
     */
    @JavascriptInterface
    fun setTeamMapRendering(software: Boolean) {
        main.post {
            try {
                webView.setLayerType(
                    if (software) WebView.LAYER_TYPE_SOFTWARE else WebView.LAYER_TYPE_HARDWARE,
                    null,
                )
                webView.invalidate()
            } catch (_: Throwable) {
            }
        }
    }

    /** Forces a full WebView repaint after a large canvas transform change. */
    @JavascriptInterface
    fun redraw() {
        main.post {
            try {
                webView.invalidate()
                webView.postInvalidateOnAnimation()
            } catch (_: Throwable) {
            }
        }
    }

    @JavascriptInterface
    fun setDockAutoDim(enabled: Boolean) {
        main.post { activity.setDockAutoDim(enabled) }
    }

    private fun handle(id: String, method: String, args: JSONArray) {
        val workspaces = WorkspaceStore(activity)
        when (method) {
            "capabilities" -> ok(id, capabilities())
            "workspaces.state" -> ok(id, workspaces.state())
            "workspaces.menu" -> ok(id, workspaces.menu())
            "workspaces.line" -> ok(id, JSONObject.NULL)
            "workspaces.open" -> ok(id, workspaces.open(args.optString(0)))
            "workspaces.list" -> ok(id, JSONArray().apply { workspaces.list().forEach { put(JSONObject().put("id", it.id).put("name", it.name).put("path", it.dir.absolutePath)) } })
            "workspaces.add" -> fail(id, "Adding another computer from this app is not available yet.")
            "workspaces.local.create" -> ok(id, workspaces.create(args.optString(0), args.optString(1).ifBlank { null }))
            "workspaces.local.edit" -> ok(id, workspaces.edit(args.optString(0), args.optJSONObject(1)))
            "workspaces.local.remove" -> ok(id, workspaces.remove(args.optString(0)))
            "workspaces.import" -> main.post {
                activity.importFiles { result -> ok(id, result) }
            }

            // MausBot Cloud account. These routes sit behind the local server's
            // browser check, so the page can never fetch them itself: each call
            // is made here, over loopback, with the app's own owner session.
            "cloud.state" -> cloudCall(id, "GET", "/api/cloud/account/state")
            "cloud.signin" -> cloudCall(id, "POST", "/api/cloud/account/signin", timeoutMs = 30_000)
            "cloud.verify" -> cloudCall(id, "POST", "/api/cloud/account/signin/verify")
            "cloud.signout" -> cloudCall(id, "POST", "/api/cloud/account/signout", timeoutMs = 30_000)

            "environments.state" -> ok(id, environmentsState())
            "environments.switch" -> {
                val target = args.optString(0)
                ok(id, if (target == "local" || target.isBlank()) {
                    JSONObject().put("ok", true)
                } else {
                    JSONObject().put("ok", false).put("error", "This app runs one server: this device.")
                })
            }
            "environments.status" -> ok(id, JSONArray())
            "environments.retry" -> ok(id, JSONObject.NULL)
            "environments.addFromLink" -> fail(id, "Connecting to another computer from this app is not available yet.")
            "environments.create" -> ok(id, JSONObject().put("ok", false).put("error", "Only this device is available on Android.").put("state", environmentsState()))
            "environments.forget" -> ok(id, JSONObject().put("ok", false).put("error", "This device's own workspace cannot be removed."))
            "environments.pickDir" -> main.post {
                activity.pickFolder { path ->
                    if (path == null) ok(id, JSONObject().put("ok", false))
                    else ok(id, JSONObject().put("ok", true).put("path", path))
                }
            }

            "folder.pick" -> main.post {
                activity.pickFolder { path -> ok(id, path) }
            }
            "file.save" -> main.post {
                activity.saveFile(args.optString(0)) { saved -> ok(id, saved) }
            }
            "diagnostics.export" -> main.post {
                activity.exportDiagnostics { path -> ok(id, path) }
            }

            "credential.set" -> setCredential(id, args)
            "credential.get" -> ok(id, store.get(credentialKey(args.optString(0))))
            "credential.delete" -> deleteCredential(id, args)

            // Milestone 13: Intelligence UI widget registry + persistent state.
            "widget.get" -> ok(id, WidgetStore(activity).get(args.optString(0)) ?: JSONObject.NULL)
            "widget.saveState" -> ok(id, WidgetStore(activity).saveState(
                args.optString(0),
                args.optJSONObject(1) ?: JSONObject(),
            ))
            "widget.getState" -> ok(id, WidgetStore(activity).getState(args.optString(0)))
            "widget.list" -> ok(id, WidgetStore(activity).list())

            "accessibility.status" -> ok(id, JSONObject().put("enabled", AccessibilityShortcut.isEnabled(activity)))
            "accessibility.open" -> main.post {
                AccessibilityShortcut.openSettings(activity)
                ok(id, true)
            }

            "clipboard.copy" -> ok(id, activity.copyText(args.optString(0)))
            "external.open" -> ok(id, activity.openExternalUrl(args.optString(0)))
            "notification.show" -> ok(id, NotificationHelper.showFromPage(activity, args.optJSONObject(0) ?: JSONObject()))
            "notification.unread" -> ok(id, JSONObject.NULL)
            "notification.open" -> main.post {
                deliverNotificationOpen(args.optString(0).ifBlank { null }, args.optString(1).ifBlank { null })
                ok(id, true)
            }

            "approvals.setMode" -> setApprovalMode(id, args)
            "health" -> ok(id, health())
            "harness.restart" -> {
                HarnessService.restart(activity)
                ok(id, true)
            }
            "harness.stop" -> {
                HarnessService.stop(activity)
                ok(id, true)
            }
            "logs.open" -> ok(id, JSONObject().apply {
                put("folder", AppEnv(activity).logsDir.absolutePath)
                put("opened", true)
            })
            "folder.reveal" -> ok(id, reveal(args.optString(0)))
            "folder.open" -> ok(id, openFolder(args.optString(0)))
            "confirm" -> main.post {
                activity.confirm(args.optString(0)) { accepted -> ok(id, accepted) }
            }
            "mic.status" -> ok(id, JSONObject().apply {
                put("mic", if (activity.hasMicPermission()) "granted" else "denied")
                put("pageMic", "allowed")
            })
            "mic.request" -> main.post {
                activity.requestMicPermission { granted -> ok(id, granted) }
            }
            "speech.start" -> main.post {
                activity.speechStart(args.optLong(0, 0L)) { started -> ok(id, started) }
            }
            "speech.stop" -> {
                activity.speechStop()
                ok(id, true)
            }
            "speech.finish" -> {
                activity.speechFinish()
                ok(id, true)
            }
            "android.haptic" -> main.post {
                ok(id, activity.haptic(args.optString(0).ifBlank { null }))
            }
            "android.applySkin" -> main.post {
                ok(id, activity.applySkin(args.optString(0)))
            }
            "android.openControlPanel" -> main.post {
                activity.openControlPanel()
                ok(id, true)
            }
            "android.controlPill" -> ok(id, run {
                activity.setControlPillEnabled(args.optBoolean(0, true))
                true
            })
            "android.snapAndAsk" -> main.post {
                activity.snapAndAsk(fromGallery = args.optBoolean(0, false))
                ok(id, true)
            }
            "android.dock" -> main.post {
                if (args.length() > 0 && !args.isNull(0)) activity.setDockEnabled(args.optBoolean(0, true))
                if (args.length() > 1 && !args.isNull(1)) activity.setDockAutoDim(args.optBoolean(1, true))
                ok(id, true)
            }
            "settings.open" -> {
                activity.openAppSettings()
                ok(id, true)
            }
            // Native Settings shell. `settings.open` above deliberately keeps
            // opening the Android system page for this app (the mic-permission
            // row uses it); this is the in-app Settings page the avatar menu shows.
            "settings.native.open" -> main.post {
                activity.openNativeSettings(args.optString(0).ifBlank { null })
                ok(id, true)
            }
            // Native chat (NativeChatFlags.NATIVE_CHAT): the WebView home's bot rows
            // open the native conversation instead of the web thread.
            "chat.native.open" -> main.post {
                val botId = args.optString(0)
                val threadId = args.optString(1).takeIf { it.isNotBlank() }
                val skin = args.optString(2).takeIf { it.isNotBlank() }
                ok(id, NativeChatEntry.open(activity, botId, threadId, skin))
            }
            "app.relaunch" -> {
                main.post { activity.recreate() }
                ok(id, true)
            }
            // Virtual browser: the phone's own browser surface (BrowserActivity),
            // agent-controllable from the page through window.ogb.browser.
            "browser.splitPanes" -> main.post {
                val urls = mutableListOf<String>()
                val list = args.optJSONArray(0)
                if (list != null) for (index in 0 until list.length()) {
                    list.optString(index).takeIf { it.isNotBlank() }?.let(urls::add)
                }
                ok(id, activity.openChatBrowserPanes(urls))
            }
            "browser.open" -> ok(id, BrowserBridge.open(
                if (args.length() > 0 && !args.isNull(0)) args.optString(0) else null,
                args.optJSONObject(1),
            ))
            "browser.navigate" -> ok(id, BrowserBridge.navigate(args.optString(0)))
            "browser.back" -> ok(id, BrowserBridge.back())
            "browser.forward" -> ok(id, BrowserBridge.forward())
            "browser.reload" -> ok(id, BrowserBridge.reload())
            "browser.home" -> ok(id, BrowserBridge.home())
            "browser.close" -> ok(id, BrowserBridge.close())
            "browser.state" -> ok(id, BrowserBridge.state())
            "browser.tabs" -> ok(id, BrowserBridge.state())
            "browser.tabNew" -> ok(id, BrowserBridge.tabNew(
                if (args.length() > 0 && !args.isNull(0)) args.optString(0) else null,
            ))
            "browser.tabClose" -> ok(id, BrowserBridge.tabClose(
                if (args.length() > 0 && !args.isNull(0)) args.optString(0) else null,
            ))
            "browser.tabSelect" -> ok(id, BrowserBridge.tabSelect(
                if (args.length() > 0 && !args.isNull(0)) args.optString(0) else null,
            ))
            "browser.find" -> ok(id, BrowserBridge.find(args.optString(0)))
            "browser.findNext" -> ok(id, BrowserBridge.findNext(args.optBoolean(0, true)))
            "browser.clearFind" -> ok(id, BrowserBridge.clearFind())
            "browser.share" -> ok(id, BrowserBridge.share())
            "browser.zoom" -> ok(id, BrowserBridge.zoom(
                if (args.length() > 0 && !args.isNull(0)) args.optInt(0) else null,
                if (args.length() > 1 && !args.isNull(1)) args.optInt(1) else null,
            ))
            "browser.userAgent" -> ok(id, BrowserBridge.userAgent(args.optString(0)))
            "browser.screenshot" -> ok(id, BrowserBridge.screenshot())
            "browser.sites" -> ok(id, BrowserBridge.sites(
                if (args.length() > 0 && !args.isNull(0)) args.optString(0) else null,
            ))
            "browser.signOut" -> ok(id, BrowserBridge.signOut(
                if (args.length() > 0 && !args.isNull(0)) args.optString(0) else null,
                if (args.length() > 1 && !args.isNull(1)) args.optString(1) else null,
            ))
            "browser.command" -> ok(id, BrowserBridge.command(args.optJSONObject(0) ?: JSONObject()))
            else -> fail(id, "Unknown Android bridge method: $method")
        }
    }

    // ---------------------------------------------------------- capabilities

    private fun capabilities(): JSONObject = JSONObject().apply {
        put("host", JSONObject().apply {
            put("platform", "other")
            put("homeDir", activity.filesDir.absolutePath)
            put("label", "Android")
            put("session", "unknown")
            // False on purpose: the page then changes approval modes and keys
            // through the loopback HTTP API, the path a paired browser uses,
            // instead of the desktop's private server channel.
            put("packaged", false)
        })
        put("windowChrome", "native")
        put("windowFrame", false)
        put("screenPreview", JSONObject().apply {
            put("available", false)
            put("interaction", "none")
            put("reasonCode", "android-unsupported")
        })
        put("dictation", JSONObject().apply {
            put("available", true)
            put("engine", "android-speech")
            put("onDevice", false)
        })
        put("android", JSONObject().apply {
            put("controlPanel", true)
            put("shareSheet", true)
            put("workspaces", true)
            put("camera", true)
            put("cameraInComposer", true)
            put("attachmentSheet", true)
            put("deviceMcp", true)
            put("predictiveBack", Build.VERSION.SDK_INT >= 34)
            put("edgeDock", false)
            put("snapAndAsk", true)
            put("insetCss", true)
        })
        put("localComputer", JSONObject().apply {
            put("available", false)
            put("support", "unsupported")
            put("enabled", false)
            put("status", "unavailable")
            put("reasonCode", "android-unsupported")
        })
        // The phone's native browser surface: real WebView pages in isolated
        // per-bot profiles, driven from the page through window.ogb.browser and
        // from the agent through the android_browser_* MCP tools.
        put("browser", JSONObject().apply {
            put("available", true)
            put("engine", "android-webview")
            put("native", true)
            put("agent", true)
            put("sites", true)
            put("profiles", true)
            put("tabs", true)
            put("screenshots", true)
            put("find", true)
            put("share", true)
            put("userAgent", true)
            put("zoom", true)
            put("downloads", true)
            put("uploads", true)
            put("maxTabs", 8)
        })
    }

    private fun environmentsState(): JSONObject {
        val env = AppEnv(activity)
        return JSONObject().apply {
            put("localOrigin", BackendClient.BASE)
            put("remote", false)
            put("packaged", false)
            put("activeId", "local")
            put("environments", JSONArray().put(JSONObject().apply {
                put("id", "local")
                put("kind", "local")
                put("name", "This device")
                put("origin", BackendClient.BASE)
                put("dataDir", env.dataDir.absolutePath)
            }))
        }
    }

    // ------------------------------------------------------------ credentials

    private fun setCredential(id: String, args: JSONArray) {
        val name = args.optString(0)
        val value = args.optString(1, "")
        val options = args.optJSONObject(2)
        val patch = CredentialPatch.patch(name, value, options)
        if (patch == null) {
            settleError(id, "$name cannot be saved from this app.")
            return
        }
        store.put(credentialKey(name), value)
        val response = BackendClient.authorized(
            activity,
            "PUT",
            "/api/config",
            patch.toString(),
            timeoutMs = 30_000,
        )
        if (response.code !in 200..299) {
            settleError(id, errorText(response))
            return
        }
        settle(id, true, response.body.ifBlank { "null" })
    }

    private fun deleteCredential(id: String, args: JSONArray) {
        val name = args.optString(0)
        store.remove(credentialKey(name))
        val patch = CredentialPatch.patch(name, "", null)
        if (patch == null) {
            ok(id, true)
            return
        }
        val response = BackendClient.authorized(activity, "PUT", "/api/config", patch.toString(), timeoutMs = 30_000)
        if (response.code !in 200..299) settleError(id, errorText(response)) else ok(id, true)
    }

    private fun credentialKey(name: String) = "credential:$name"

    // ------------------------------------------------------------ cloud account

    /**
     * One MausBot Cloud account call over the app's loopback listener. A
     * WebView `fetch()` cannot be used here: the server classes the page as a
     * signed-in browser session, and the cloud routes only accept the local
     * owner trust (`auth.kind === "loopback"`, which the app sets through
     * OMB_LOOPBACK_TRUST=service + x-openmausbot-host-owner), so a page call is refused 403 cloud_forbidden.
     * This request carries no browser headers and no session cookie, so it is
     * exactly that local owner request - the same trust the shell's own setup
     * calls rely on.
     *
     * The promise always resolves with a cloud state object, as the desktop's
     * `cloudAccount.state()` does: a refused or failed request becomes
     * `{status:"unavailable", message}`, so the settings screen can render the
     * reason instead of waiting on a rejected promise.
     */
    private fun cloudCall(id: String, method: String, path: String, timeoutMs: Int = 20_000) {
        val response = try {
            BackendClient.request(
                method,
                path,
                if (method == "POST") "{}" else null,
                hostOwner = BackendClient.hostOwnerToken(activity),
                timeoutMs = timeoutMs,
            )
        } catch (t: Throwable) {
            ok(id, cloudUnavailable(t.message ?: t.javaClass.simpleName))
            return
        }
        if (response.code !in 200..299) {
            ok(id, cloudUnavailable(errorText(response)))
            return
        }
        val payload = try {
            JSONObject(response.body)
        } catch (_: Throwable) {
            null
        }
        if (payload == null) {
            ok(id, cloudUnavailable("The MausBot Cloud server sent an unreadable answer."))
            return
        }
        ok(id, payload)
    }

    private fun cloudUnavailable(message: String): JSONObject = JSONObject().apply {
        put("status", "unavailable")
        put("message", message)
    }

    private fun normalizedArch(): String = when (val raw = System.getProperty("os.arch") ?: "") {
        "aarch64", "arm64", "armv8", "armv8l" -> "arm64"
        "x86_64", "amd64" -> "x64"
        else -> raw.ifBlank { "arm64" }
    }

    // --------------------------------------------------------------- approval

    private fun setApprovalMode(id: String, args: JSONArray) {
        val botId = args.optString(0)
        val mode = args.optString(1)
        val options = args.optJSONObject(2) ?: JSONObject()
        val body = JSONObject(options.toString())
        body.put("approvalMode", mode)
        if (botId.isBlank()) {
            settleError(id, "A bot is required.")
            return
        }
        val response = BackendClient.authorized(activity, "PATCH", "/api/bots/$botId", body.toString())
        if (response.code !in 200..299) {
            settleError(id, errorText(response))
            return
        }
        val payload = try {
            val json = JSONObject(response.body)
            json.optJSONObject("bot") ?: json
        } catch (_: Throwable) {
            JSONObject.NULL
        }
        ok(id, payload)
    }

    // ----------------------------------------------------------------- health

    private fun health(): JSONObject {
        val status = HarnessStatusStore.read(activity) ?: HarnessStatus()
        val token = BackendClient.storedToken(activity)
        val live = BackendClient.health(token)
        return JSONObject().apply {
            put("ok", live?.optString("app") == "openmausbot" || status.phase == HarnessPhase.READY)
            put("port", BackendClient.PORT)
            put("url", BackendClient.BASE)
            put("phase", status.phase.wire)
            put("message", status.message)
            put("pid", status.pid)
            put("uptimeMs", if (status.phase == HarnessPhase.READY) System.currentTimeMillis() - status.updatedAt else 0)
            put("workspace", WorkspaceStore(activity).active().dir.absolutePath)
            put("device", JSONObject().apply {
                put("model", Build.MODEL)
                put("release", Build.VERSION.RELEASE)
                put("sdk", Build.VERSION.SDK_INT)
            })
            if (live != null) put("health", live)
        }
    }

    // ------------------------------------------------------------- shell bits

    private fun reveal(path: String): String {
        val file = File(path)
        return when {
            !file.exists() -> "missing"
            !file.isAbsolute -> "invalid"
            else -> "shown"
        }
    }

    private fun openFolder(path: String): String {
        val file = File(path)
        return when {
            !file.exists() -> "missing"
            !file.isDirectory -> "not-folder"
            !file.isAbsolute -> "invalid"
            // Android has no Finder/Explorer to reveal into; the app's own
            // Files view is the place this folder is shown.
            else -> "opened"
        }
    }

    private fun errorText(response: BackendClient.Http): String = try {
        val json = JSONObject(response.body)
        json.optString("error").ifBlank { "Request failed (${response.code})" }
    } catch (_: Throwable) {
        response.body.ifBlank { "Request failed (${response.code})" }.take(300)
    }

    // ------------------------------------------------------------- responses

    private fun ok(id: String, value: Any?) {
        settle(id, true, jsonText(value))
    }

    private fun fail(id: String, message: String) {
        settleError(id, message)
    }

    private fun settleError(id: String, message: String) {
        settle(id, false, message)
    }

    private fun settle(id: String, success: Boolean, payload: String) {
        val script = "window.__ombOgbSettle && window.__ombOgbSettle(" +
            "${JSONObject.quote(id)}, $success, ${JSONObject.quote(payload)});"
        main.post {
            try {
                webView.evaluateJavascript(script, null)
            } catch (_: Throwable) {
            }
        }
    }

    private fun jsonText(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "null"
        is String -> JSONObject.quote(value)
        is JSONObject, is JSONArray, is Boolean, is Number -> value.toString()
        else -> JSONObject.quote(value.toString())
    }
}
