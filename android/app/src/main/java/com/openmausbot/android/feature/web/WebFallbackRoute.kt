package com.openmausbot.android.feature.web

import android.app.Activity
import android.content.Context
import android.content.Intent
import com.openmausbot.android.MainActivity
import com.openmausbot.android.NotificationHelper
import com.openmausbot.android.app.AppFlags

/**
 * The WebView fallback page the native shell falls back to.
 *
 * The full React app stays the app's most complete UI, and it is also where
 * chat threads actually live this wave. Instead of creating a second WebView
 * (which would lose `window.ogb`, the bridge and the existing attach/mic/back
 * plumbing), the shell opens the real [MainActivity] with the fallback marker:
 *
 *  - the marker tells MainActivity not to bounce back into the shell;
 *  - the optional bot/thread extras are the same ones a notification tap uses,
 *    so the page lands on the exact conversation;
 *  - MainActivity becomes a page on the Android back stack: back closes it and
 *    returns to the native shell, so a chat is never a dead end.
 */
object WebFallbackRoute {

    /** Opens the web app at its home list. */
    fun open(context: Context) = launch(context, botId = null, threadId = null)

    /** Opens the web app directly on one conversation. */
    fun openThread(context: Context, botId: String?, threadId: String?) =
        launch(context, botId = botId, threadId = threadId)

    private fun launch(context: Context, botId: String?, threadId: String?) {
        val intent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra(AppFlags.EXTRA_WEB_FALLBACK, true)
            if (!botId.isNullOrBlank()) putExtra(NotificationHelper.EXTRA_BOT_ID, botId)
            if (!threadId.isNullOrBlank()) putExtra(NotificationHelper.EXTRA_THREAD_ID, threadId)
        }
        if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
        } catch (_: Throwable) {
            // A failed start is reported by Android; the shell keeps working.
        }
    }
}
