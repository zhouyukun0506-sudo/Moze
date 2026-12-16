package com.openmausbot.android.feature.flutter

import android.annotation.SuppressLint
import android.content.Context
import android.view.MotionEvent
import android.view.View
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import com.openmausbot.android.IuiHtmlSandbox
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream

/**
 * A bot page (`kind:"app"`) drawn inside the chat transcript.
 *
 * The document is the server's iframe `srcdoc`: full HTML plus its CSP meta.
 * It loads under the same isolated origin as [IuiHtmlSandbox], with no file or
 * content access and no app cookies, so a bot-authored page cannot read the
 * app's own session or files.
 */
class MozeAppFrameFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return MozeAppFrame(
            context = context,
            html = params["html"] as? String ?: "",
            heightPx = (params["height"] as? Number)?.toInt() ?: 0,
        )
    }
}

@SuppressLint("SetJavaScriptEnabled")
class MozeAppFrame(
    context: Context,
    html: String,
    private val heightPx: Int,
) : PlatformView {

    private val webView: WebView = WebView(context).apply {
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = false
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.setSupportZoom(false)
        settings.builtInZoomControls = false
        settings.mediaPlaybackRequiresUserGesture = true
        settings.mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.cacheMode = android.webkit.WebSettings.LOAD_NO_CACHE
        setBackgroundColor(android.graphics.Color.TRANSPARENT)
        webChromeClient = WebChromeClient()
        webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                val uri = request?.url ?: return true
                val scheme = uri.scheme?.lowercase().orEmpty()
                if (scheme == "about" || scheme == "data") return false
                return !(scheme == "https" && uri.host.equals("sandbox.invalid", ignoreCase = true))
            }

            override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? {
                val scheme = request?.url?.scheme?.lowercase() ?: return blocked()
                return if (scheme == "file" || scheme == "content" || scheme == "javascript") blocked() else null
            }
        }
        setOnTouchListener { v, event ->
            if (event.action == MotionEvent.ACTION_DOWN || event.action == MotionEvent.ACTION_MOVE) {
                v.parent?.requestDisallowInterceptTouchEvent(true)
            }
            false
        }
        if (html.isNotBlank()) {
            loadDataWithBaseURL(
                IuiHtmlSandbox.ORIGIN,
                IuiHtmlSandbox.document(html, IuiHtmlSandbox.isDark(context)),
                "text/html",
                "utf-8",
                null,
            )
        }
    }

    override fun getView(): View = webView

    override fun dispose() {
        try {
            webView.stopLoading()
            webView.loadUrl("about:blank")
            webView.destroy()
        } catch (_: Throwable) {
            // A page can already be torn down by the time the row scrolls away.
        }
    }

    private fun blocked(): WebResourceResponse =
        WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))
}
