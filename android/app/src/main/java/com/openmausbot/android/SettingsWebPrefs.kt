package com.openmausbot.android

import android.annotation.SuppressLint
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import org.json.JSONObject
import java.io.ByteArrayInputStream

/**
 * Reads and writes the appearance preferences the web app keeps in
 * `localStorage` for this origin — the source of truth for the web's skin,
 * advanced mode and message-tint switches.
 *
 * There is no Android API for a WebView's localStorage, so this bridge loads a
 * tiny same-origin document on a hidden 1×1 WebView. The document is answered
 * locally by [WebViewClient.shouldInterceptRequest] for [PREFS_PATH], so it
 * never reaches the server and never boots the SPA; sharing scheme+host+port
 * with the app origin is what makes the storage space the same one the main
 * WebView uses.
 */
class SettingsWebPrefs(
    private val activity: android.app.Activity,
    private val container: ViewGroup,
) {
    companion object {
        const val PREFS_PATH = "/__omb/native-settings-prefs"
        const val KEY_SKIN = "omb-skin"
        const val KEY_ADVANCED = "omb-advanced-mode"
        const val KEY_BUBBLES = "omb-color-user-bubbles"
        const val KEY_CHAT_WIDTH = "omb-chat-width"
        const val KEY_FONT = "omb-font"
        const val KEY_THEME = "omb-theme"

        /** The web's own skin ids (styles-*.js): system follows the OS, else a fixed skin id. */
        const val SKIN_SYSTEM = "system"
        const val SKIN_LIGHT = "daylight"
        const val SKIN_DARK = "midnight"
    }

    private val main = Handler(Looper.getMainLooper())
    private var webView: WebView? = null
    private var ready = false
    private var destroyed = false
    private val afterReady = ArrayDeque<(Boolean) -> Unit>()

    private val document: String
        get() = "<!doctype html><html><head><meta charset=\"utf-8\"><title>prefs</title></head>" +
            "<body style=\"margin:0;background:transparent\"></body></html>"

    fun ensure() {
        if (webView != null || destroyed) return
        val view = WebView(activity)
        @SuppressLint("SetJavaScriptEnabled")
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            blockNetworkLoads = false
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            cacheMode = android.webkit.WebSettings.LOAD_NO_CACHE
        }
        view.setBackgroundColor(Color.TRANSPARENT)
        view.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                val url = request?.url ?: return null
                if (url.path != PREFS_PATH) return null
                return WebResourceResponse(
                    "text/html",
                    "utf-8",
                    ByteArrayInputStream(document.toByteArray(Charsets.UTF_8)),
                )
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                if (destroyed) return
                ready = true
                val queue = ArrayList(afterReady)
                afterReady.clear()
                for (callback in queue) callback(true)
            }
        }
        container.addView(view, 8, 8)
        container.visibility = ViewGroup.VISIBLE
        view.loadUrl(BackendClient.BASE + PREFS_PATH)
        webView = view
    }

    private fun eval(script: String, callback: (String?) -> Unit) {
        ensure()
        val view = webView
        if (view == null) {
            callback(null)
            return
        }
        main.post {
            if (destroyed) return@post
            try {
                view.evaluateJavascript(script) { value -> callback(unquote(value)) }
            } catch (_: Throwable) {
                callback(null)
            }
        }
    }

    /** Strips the JSON string quotes `evaluateJavascript` adds around a JS string result. */
    private fun unquote(value: String?): String? {
        if (value == null || value == "null") return null
        if (value.length >= 2 && value.startsWith("\"") && value.endsWith("\"")) {
            return try {
                JSONObject("{\"v\":$value}").optString("v")
            } catch (_: Throwable) {
                value.substring(1, value.length - 1)
            }
        }
        return value
    }

    private fun whenReady(callback: (Boolean) -> Unit) {
        if (destroyed) {
            callback(false)
            return
        }
        if (ready) {
            callback(true)
            return
        }
        if (afterReady.size > 32) afterReady.removeFirst()
        afterReady.addLast(callback)
        ensure()
    }

    /** Reads the appearance preferences the native pages mirror. */
    fun read(callback: (Map<String, String>) -> Unit) {
        whenReady { ok ->
            if (!ok) {
                callback(emptyMap())
                return@whenReady
            }
            val script = "(function(){try{var o={};o[${JSONObject.quote(KEY_SKIN)}]=localStorage.getItem(${JSONObject.quote(KEY_SKIN)});" +
                "o[${JSONObject.quote(KEY_ADVANCED)}]=localStorage.getItem(${JSONObject.quote(KEY_ADVANCED)});" +
                "o[${JSONObject.quote(KEY_BUBBLES)}]=localStorage.getItem(${JSONObject.quote(KEY_BUBBLES)});" +
                "o[${JSONObject.quote(KEY_CHAT_WIDTH)}]=localStorage.getItem(${JSONObject.quote(KEY_CHAT_WIDTH)});" +
                "o[${JSONObject.quote(KEY_FONT)}]=localStorage.getItem(${JSONObject.quote(KEY_FONT)});" +
                "o[${JSONObject.quote(KEY_THEME)}]=localStorage.getItem(${JSONObject.quote(KEY_THEME)});" +
                "return JSON.stringify(o)}catch(e){return '{}'}})()"
            eval(script) { raw ->
                val out = HashMap<String, String>()
                if (raw != null) {
                    try {
                        val json = JSONObject(raw)
                        for (key in json.keys()) {
                            val value = json.optString(key)
                            if (value.isNotEmpty() && value != "null") out[key] = value
                        }
                    } catch (_: Throwable) {
                    }
                }
                callback(out)
            }
        }
    }

    /** Writes one localStorage key and reports the result. */
    fun write(key: String, value: String, callback: (Boolean) -> Unit = {}) {
        whenReady { ok ->
            if (!ok) {
                callback(false)
                return@whenReady
            }
            val script = if (value.isEmpty()) {
                "(function(){try{localStorage.removeItem(${JSONObject.quote(key)});return 'ok'}catch(e){return 'err:'+e}})()"
            } else {
                "(function(){try{localStorage.setItem(${JSONObject.quote(key)},${JSONObject.quote(value)});return 'ok'}catch(e){return 'err:'+e}})()"
            }
            eval(script) { raw -> callback(raw == "ok") }
        }
    }

    /**
     * Applies a skin to the already-open main WebView without a reload: the web
     * styles itself from `documentElement.dataset.skin`, and `window.ogb.applySkin`
     * is what repaints the native status/navigation bars (the shim's bridge call).
     */
    fun applySkinToMain(skin: String) {
        NativeSettingsEntry.mainWebView()?.let { view ->
            val resolved = when (skin) {
                SKIN_SYSTEM -> "system"
                else -> skin
            }
            val script = "(function(){try{" +
                "localStorage.setItem(${JSONObject.quote(KEY_SKIN)},${JSONObject.quote(skin)});" +
                "var r=${JSONObject.quote(resolved)};" +
                "if(r==='system'){r=(window.matchMedia&&window.matchMedia('(prefers-color-scheme: dark)').matches)?'midnight':'daylight';}" +
                "document.documentElement.dataset.skin=r;" +
                "try{if(window.ogb&&typeof window.ogb.applySkin==='function'){window.ogb.applySkin(r);}}catch(e){}" +
                "}catch(e){}})()"
            try {
                view.evaluateJavascript(script, null)
            } catch (_: Throwable) {
            }
        }
    }

    /** Same-origin storage is shared, so the hidden page also has the app's cookie. */
    fun destroy() {
        destroyed = true
        afterReady.clear()
        val view = webView ?: return
        webView = null
        ready = false
        try {
            (view.parent as? ViewGroup)?.removeView(view)
            view.destroy()
        } catch (_: Throwable) {
        }
    }
}
