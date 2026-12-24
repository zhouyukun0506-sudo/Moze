package com.openmausbot.android

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.ContextWrapper
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.io.ByteArrayInputStream

/**
 * Renders bot-authored Intelligence-UI `html` cards in a WebView that cannot
 * read app files or carry the app's loopback session.
 *
 * The page is loaded with `loadDataWithBaseURL("https://sandbox.invalid/")`, so
 * its origin is a reserved, unresolvable host rather than the app's loopback
 * origin. Top-level navigation away from that origin is refused.
 */
object IuiHtmlSandbox {
    const val ORIGIN = "https://sandbox.invalid/"

    /** No network of any kind: inline script/style and data: images only. */
    const val CSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; " +
        "img-src data:; font-src data:; media-src data:; connect-src 'none'; frame-src 'none'; " +
        "object-src 'none'; base-uri 'none'; form-action 'none'"

    /** Full-screen preview. The WebView is destroyed with the dialog. */
    fun show(activity: Activity, title: String, html: String) {
        val dialog = Dialog(activity)
        dialog.requestWindowFeature(android.view.Window.FEATURE_NO_TITLE)
        val dark = (activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val background = if (dark) Color.rgb(18, 20, 25) else Color.WHITE
        val foreground = if (dark) Color.rgb(229, 231, 235) else Color.rgb(32, 37, 45)
        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(background)
        }
        val header = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(activity, 16), dp(activity, 10), dp(activity, 8), dp(activity, 10))
        }
        val heading = TextView(activity).apply {
            text = title.ifBlank { "Interactive view" }
            setTextColor(foreground)
            textSize = 18f
            maxLines = 2
        }
        header.addView(heading, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val close = TextView(activity).apply {
            text = "✕"
            setTextColor(foreground)
            textSize = 22f
            gravity = Gravity.CENTER
            contentDescription = "Close"
            setPadding(dp(activity, 12), dp(activity, 6), dp(activity, 12), dp(activity, 6))
            setOnClickListener { dialog.dismiss() }
        }
        header.addView(close)
        root.addView(header, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        val web = WebView(activity)
        configure(web)
        root.addView(web, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        dialog.setContentView(root)
        dialog.setOnDismissListener {
            try {
                web.stopLoading()
                (web.parent as? ViewGroup)?.removeView(web)
                web.destroy()
            } catch (_: Throwable) {
            }
        }
        web.loadDataWithBaseURL(ORIGIN, document(html, dark), "text/html", "utf-8", null)
        dialog.window?.setBackgroundDrawable(ColorDrawable(background))
        dialog.window?.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
        dialog.window?.setDimAmount(0.35f)
        dialog.show()
    }

    /** Opens from a View context: full preview or the chat's virtual split. */
    fun open(context: Context, title: String, html: String, split: Boolean) {
        val activity = activityOf(context)
        if (activity == null) {
            toastSplitFailure(context)
            return
        }
        if (split) pushToSplit(context, title, html) { } else show(activity, title, html)
    }

    /** Pushes the page into the chat's right-hand virtual browser (split view). */
    fun pushToSplit(context: Context, title: String, html: String, done: (Boolean) -> Unit) {
        val handler = Handler(Looper.getMainLooper())
        var attempts = 0
        fun attempt() {
            val controller = BrowserPanes.splitController()
            if (controller != null) {
                val ok = runCatching { controller.loadHtml(html, title) }.getOrDefault(false)
                if (!ok) toastSplitFailure(context)
                done(ok)
                return
            }
            attempts += 1
            if (attempts >= 24) {
                toastSplitFailure(context)
                done(false)
                return
            }
            handler.postDelayed({ attempt() }, 100)
        }
        attempt()
    }

    /** Loads an already-configured split/browser WebView from a stored card payload. */
    internal fun isDark(context: Context): Boolean {
        val mode = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        return mode == Configuration.UI_MODE_NIGHT_YES
    }

    internal fun loadInto(web: WebView, title: String, html: String) {
        applySafeSettings(web)
        // The sandbox owns the client too: split cards must not keep the
        // normal browser client or its page bridge.
        web.webViewClient = sandboxClient()
        web.webChromeClient = WebChromeClient()
        web.loadDataWithBaseURL(ORIGIN, document(html, isDark(web.context)), "text/html", "utf-8", null)
        web.contentDescription = title
    }

    fun plainText(html: String, limit: Int = 180): String = html
        .replace(Regex("(?is)<(script|style)[^>]*>.*?</\\1>"), " ")
        .replace(Regex("(?s)<[^>]+>"), " ")
        .replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&amp;", "&")
        .replace(Regex("\\s+"), " ")
        .trim()
        .let { if (it.length > limit) "${it.take(limit).trimEnd()}…" else it }

    private fun toastSplitFailure(context: Context) {
        runCatching { Toast.makeText(context, R.string.chat_iui_html_split_failed, Toast.LENGTH_SHORT).show() }
    }

    private fun configure(web: WebView) {
        applySafeSettings(web)
        web.webChromeClient = WebChromeClient()
        web.webViewClient = sandboxClient()
    }

    internal fun applySafeSettings(web: WebView) {
        val settings = web.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = false
        settings.databaseEnabled = false
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.allowFileAccessFromFileURLs = false
        settings.allowUniversalAccessFromFileURLs = false
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.javaScriptCanOpenWindowsAutomatically = false
        settings.setSupportMultipleWindows(false)
        settings.mediaPlaybackRequiresUserGesture = true
        settings.builtInZoomControls = true
        settings.displayZoomControls = false
        settings.cacheMode = WebSettings.LOAD_NO_CACHE
        settings.loadsImagesAutomatically = true
        // Offline cards: data: images still render, network loads never leave the app.
        settings.blockNetworkImage = true
        settings.blockNetworkLoads = true
        web.setBackgroundColor(Color.TRANSPARENT)
        runCatching { CookieManager.getInstance().setAcceptThirdPartyCookies(web, false) }
    }

    internal fun sandboxClient(): WebViewClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
            val url = request?.url?.toString() ?: return true
            return !SandboxUrlPolicy.isSandboxNavigation(url)
        }

        override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean {
            return !SandboxUrlPolicy.isSandboxNavigation(url)
        }

        override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? {
            val url = request?.url?.toString() ?: return blocked()
            return if (SandboxUrlPolicy.isSandboxSubresourceAllowed(url)) null else blocked()
        }
    }

    private fun blocked(): WebResourceResponse = WebResourceResponse(
        "text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)),
    )

    internal fun document(html: String, dark: Boolean = true): String {
        val trimmed = html.trim()
        val themeCss = if (dark) {
            ":root{color-scheme:dark;--moze-bg:#121419;--moze-surface:#1c1f27;--moze-text:#e6e8ef;--moze-muted:#9ca3af;--moze-accent:#8ab4f8;--moze-border:#2c313d}"
        } else {
            ":root{color-scheme:light;--moze-bg:#f8fafc;--moze-surface:#ffffff;--moze-text:#111827;--moze-muted:#6b7280;--moze-accent:#1a73e8;--moze-border:#e5e7eb}"
        }
        val cspMeta = """<meta http-equiv="Content-Security-Policy" content="$CSP">"""
        val runtimeShim = cspMeta + """<meta name="viewport" content="width=device-width, initial-scale=1"><style>$themeCss html,body{background:var(--moze-bg);color:var(--moze-text);font-family:-apple-system,"Segoe UI",Roboto,sans-serif;box-sizing:border-box}*,*::before,*::after{box-sizing:inherit}img,svg,canvas,video{max-width:100%}pre,code{white-space:pre-wrap;overflow-wrap:anywhere}table{max-width:100%}button,input,select,textarea{font:inherit}</style><script>(function(){try{var s={};var mk=function(){return{getItem:function(k){return Object.prototype.hasOwnProperty.call(s,k)?s[k]:null},setItem:function(k,v){s[String(k)]=String(v)},removeItem:function(k){delete s[String(k)]},clear:function(){s={}},key:function(i){return Object.keys(s)[i]||null},get length(){return Object.keys(s).length}}};try{window.localStorage.setItem('__t','1');window.localStorage.removeItem('__t')}catch(_){Object.defineProperty(window,'localStorage',{value:mk()})}try{window.sessionStorage.setItem('__t','1');window.sessionStorage.removeItem('__t')}catch(_){Object.defineProperty(window,'sessionStorage',{value:mk()})}}catch(_){}window.addEventListener('error',function(e){try{var b=document.getElementById('__moze_err');if(!b){b=document.createElement('div');b.id='__moze_err';b.style.cssText='position:fixed;left:8px;right:8px;bottom:8px;z-index:99999;padding:8px 10px;border-radius:10px;background:#7f1d1d;color:#fecaca;font:12px/1.4 monospace;box-shadow:0 4px 12px rgba(0,0,0,.35)';document.body&&document.body.appendChild(b)}b.textContent='Script error: '+(e&&e.message?e.message:'unknown')}catch(_){}})})();</script>"""
        if (Regex("(?i)<html[\\s>]").containsMatchIn(trimmed)) {
            val head = Regex("(?i)<head[^>]*>").find(trimmed)
            if (head != null) {
                val inject = if (Regex("(?i)name=[\"']viewport[\"']").containsMatchIn(trimmed)) {
                    runtimeShim.replaceFirst("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">", "")
                } else {
                    runtimeShim
                }
                return trimmed.substring(0, head.range.last + 1) + inject + trimmed.substring(head.range.last + 1)
            }
            return trimmed.replaceFirst(Regex("(?i)<html([^>]*)>"), "<html$1><head>$runtimeShim</head>")
        }
        return "<!doctype html><html><head><meta charset=\"utf-8\">$runtimeShim" +
            "<style>html,body{margin:0;padding:14px;font-size:15px;line-height:1.5}</style></head><body>" +
            trimmed + "</body></html>"
    }

    private fun dp(context: Context, value: Int): Int =
        (value * context.resources.displayMetrics.density).toInt()

    /** The Activity hosting a Compose/View context, or null when only application context exists. */
    fun activityOf(context: Context): Activity? {
        var current: Context? = context
        while (current is ContextWrapper) {
            if (current is Activity) return current
            current = current.baseContext
        }
        return null
    }
}
