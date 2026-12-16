package com.openmausbot.android.core.state.repositories

import com.openmausbot.android.BrowserBridge
import com.openmausbot.android.core.state.models.BrowserSummary

/**
 * The phone's virtual-browser state for the Home entry.
 *
 * The browser is native, so its truth lives in [BrowserBridge] in this same
 * `:app` process, not on the server: asking the bridge is the direct read of
 * the same snapshot `window.ogb.browser.state()` returns to the web page. That
 * keeps the Home row honest without opening a second browser session.
 */
object BrowserRepository {

    fun load(): BrowserSummary {
        val state = try {
            BrowserBridge.state()
        } catch (_: Throwable) {
            return BrowserSummary()
        }
        val url = state.optString("url").takeIf { it.isNotBlank() && !state.isNull("url") }
        val title = state.optString("title").takeIf { it.isNotBlank() && !state.isNull("title") }
        return BrowserSummary(
            open = state.optBoolean("open", false),
            url = url,
            title = title,
            tabCount = state.optInt("tabCount", 0),
            isolated = state.optBoolean("isolated", true),
        )
    }
}
