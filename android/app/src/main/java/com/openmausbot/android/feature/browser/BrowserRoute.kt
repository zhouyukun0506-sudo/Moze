package com.openmausbot.android.feature.browser

import android.content.Context
import com.openmausbot.android.BrowserActivity

/**
 * Entry point from the shell into the phone's native virtual browser.
 *
 * The browser is its own activity with per-bot WebView profiles and
 * agent-driven tabs (BrowserBridge); the shell opens a window on it rather than
 * re-implementing tabs. Wave 4 embeds the browser pane inside a shell page.
 */
object BrowserRoute {

    fun open(context: Context, url: String? = null, botId: String? = null, threadId: String? = null) {
        try {
            context.startActivity(BrowserActivity.intent(context, url, botId, threadId))
        } catch (_: Throwable) {
            // Nothing to open is not an error the person should see.
        }
    }
}
