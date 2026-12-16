package com.openmausbot.android.feature.flutter

import android.content.Context
import android.view.View
import com.openmausbot.android.BrowserPaneController
import com.openmausbot.android.BrowserPanes
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject

/**
 * The chat's Browser virtual screen, backed by the app's real in-app browser.
 *
 * This is the same [BrowserPaneController] the native split layout and the
 * full-screen browser window use: per-bot persistent profile, tabs, find,
 * downloads, zoom and the app's own start page. The Flutter side only draws the
 * chrome (address bar / reload / back) and talks to the pane through
 * [MozeBrowserPanes].
 */
internal class MozeBrowserPane(context: Context, private val viewId: Int, args: Map<*, *>) :
    PlatformView {

    private val controller: BrowserPaneController = BrowserPanes.create(
        context,
        args["botId"] as? String,
        args["threadId"] as? String,
    )

    init {
        MozeBrowserPanes.register(viewId, controller)
        if (args["active"] == true) BrowserPanes.registerSplitController(controller)
        val url = (args["url"] as? String)?.trim().orEmpty()
        if (url.isNotEmpty()) controller.loadUrl(url)
    }

    override fun getView(): View = controller.view

    override fun dispose() {
        MozeBrowserPanes.unregister(viewId)
        BrowserPanes.unregisterSplitController(controller)
        controller.destroy()
    }
}

/** Registry so the Flutter address bar can drive the visible browser pane. */
internal object MozeBrowserPanes {
    private val panes = mutableMapOf<Int, BrowserPaneController>()

    @Synchronized
    fun register(viewId: Int, controller: BrowserPaneController) {
        panes[viewId] = controller
    }

    @Synchronized
    fun unregister(viewId: Int) {
        panes.remove(viewId)
    }

    /** Runs one chrome action for the pane; returns its state, or null if gone. */
    @Synchronized
    fun apply(viewId: Int, action: String, value: String?): JSONObject? {
        val pane = panes[viewId] ?: return null
        when (action) {
            "load" -> pane.loadUrl(value)
            "back" -> if (pane.canGoBack()) pane.goBack()
            "reload" -> pane.reload()
            "setActive" -> if (value == "true") {
                BrowserPanes.registerSplitController(pane)
            } else {
                BrowserPanes.unregisterSplitController(pane)
            }
            "state" -> Unit
            else -> throw IllegalArgumentException("Unknown browser pane action: $action")
        }
        return pane.state()
    }
}

internal class MozeBrowserPaneFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val map = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return MozeBrowserPane(context, viewId, map)
    }
}
