package com.openmausbot.android.feature.flutter

import android.annotation.SuppressLint
import android.content.Context
import android.view.MotionEvent
import android.view.View
import android.webkit.WebChromeClient
import android.webkit.WebView
import com.openmausbot.android.IuiHtmlSandbox
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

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
        IuiHtmlSandbox.applySafeSettings(this)
        settings.setSupportZoom(false)
        settings.builtInZoomControls = false
        setBackgroundColor(android.graphics.Color.TRANSPARENT)
        webChromeClient = WebChromeClient()
        webViewClient = IuiHtmlSandbox.sandboxClient()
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

}
