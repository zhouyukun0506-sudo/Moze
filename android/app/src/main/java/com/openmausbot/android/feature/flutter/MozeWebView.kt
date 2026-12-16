package com.openmausbot.android.feature.flutter

import android.annotation.SuppressLint
import android.content.Context
import android.view.View
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * A WebView pane for the chat side dock ("Moze" split view).
 *
 * The dock shows one pane at a time next to the conversation; the browser pane
 * needs a real engine view, so it is a hybrid-composition platform view rather
 * than a second Activity.
 */
class MozeWebViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        return MozeWebView(context, params?.get("url") as? String)
    }
}

@SuppressLint("SetJavaScriptEnabled")
class MozeWebView(context: Context, url: String?) : PlatformView {
    private val webView: WebView = WebView(context).apply {
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.useWideViewPort = true
        settings.loadWithOverviewMode = true
        settings.mediaPlaybackRequiresUserGesture = true
        settings.setSupportZoom(true)
        settings.builtInZoomControls = false
        webViewClient = WebViewClient()
        url?.takeIf { it.isNotBlank() }?.let { loadUrl(it) }
    }

    override fun getView(): View = webView

    override fun dispose() {
        try {
            webView.stopLoading()
            webView.loadUrl("about:blank")
            webView.destroy()
        } catch (_: Throwable) {
            // A WebView can already be torn down by the time the pane closes.
        }
    }
}
