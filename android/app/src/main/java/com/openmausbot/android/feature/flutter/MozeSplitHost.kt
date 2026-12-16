package com.openmausbot.android.feature.flutter

import com.openmausbot.android.BrowserPanes
import org.json.JSONObject

/**
 * Bridges the native browser split seam to the Flutter shell's virtual screens.
 *
 * While a Flutter chat screen is mounted the shell registers this host, so
 * `android_browser_open {target:"split"}` (the agent's visible browser tools)
 * and `window.ogb.browser.open(url, {target:"split"})` open the page in the
 * chat's Browser screen instead of a full-screen window — the "curtain" the
 * Android skill guide promises.
 */
class MozeSplitHost(
    private val invokeInFlutter: (method: String, args: Map<String, Any?>) -> Boolean,
) : BrowserPanes.SplitHost {

    @Volatile
    var active: Boolean = false

    @Volatile
    private var lastUrl: String? = null

    fun updateActive(value: Boolean) {
        active = value
    }

    fun updateUrl(value: String?) {
        lastUrl = value
    }

    /** Shows [tab] (chat/activity/find/files/tasks/browser) with an optional URL. */
    fun openScreen(
        tab: String?,
        url: String?,
        botId: String? = null,
        threadId: String? = null,
    ): Boolean {
        if (tab == "browser" || tab == "web") lastUrl = url
        return invokeInFlutter(
            "openVirtualScreen",
            mapOf(
                "tab" to tab,
                "url" to url,
                "botId" to botId,
                "threadId" to threadId,
            ),
        )
    }

    private fun open(url: String?, botId: String?, threadId: String?): Boolean {
        lastUrl = url
        return invokeInFlutter(
            "openVirtualScreen",
            mapOf(
                "tab" to "browser",
                "url" to url,
                "botId" to botId,
                "threadId" to threadId,
            ),
        )
    }

    override fun isSplitActive(): Boolean = active

    override fun openInSplit(url: String?, botId: String?, threadId: String?): Boolean =
        open(url, botId, threadId)

    override fun openSplit(url: String?, botId: String?, threadId: String?): Boolean =
        open(url, botId, threadId)

    override fun paneState(): JSONObject = JSONObject().apply {
        put("active", active)
        put("target", "split")
        if (lastUrl != null) put("url", lastUrl) else put("url", JSONObject.NULL)
    }
}
