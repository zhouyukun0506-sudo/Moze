package com.openmausbot.android

import android.content.Context
import android.content.Intent
import org.json.JSONObject
import java.io.File

/**
 * Cross-process seam for Moze's chat virtual screens.
 *
 * The agent's `android_browser_*` tools run in the `:harness` process, while the
 * Flutter shell (and the real in-app browser pane) live in the main process, so
 * the `BrowserPanes.splitHost` registry cannot be seen from the harness. This
 * object carries the request across with the same broadcast the external
 * automation entry point uses, and keeps a tiny state file both processes can
 * read so browser_state is not "closed" right after a split open.
 */
object VirtualScreenBridge {

    private const val STATE_FILE = "omb-data/split-browser.json"

    /** Main process: remembers what the embedded pane is showing. */
    fun remember(context: Context, url: String?, title: String? = null, open: Boolean = true) {
        try {
            val file = File(context.filesDir, STATE_FILE)
            file.parentFile?.mkdirs()
            val json = JSONObject()
                .put("open", open)
                .put("url", url ?: JSONObject.NULL)
                .put("title", title ?: JSONObject.NULL)
                .put("at", System.currentTimeMillis())
            val temp = File(file.parentFile, file.name + ".tmp")
            temp.writeText(json.toString())
            if (!temp.renameTo(file)) {
                file.delete()
                temp.renameTo(file)
            }
        } catch (_: Throwable) {
        }
    }

    /** Any process: the last URL the embedded pane opened, or null when closed. */
    fun remembered(context: Context): JSONObject? = try {
        val file = File(context.filesDir, STATE_FILE)
        if (!file.isFile) null
        else JSONObject(file.readText()).takeIf { it.optBoolean("open", false) }
    } catch (_: Throwable) {
        null
    }

    /** Harness process: ask the app process to show [url] on the chat's Browser screen. */
    fun requestSplit(context: Context, url: String?, botId: String?, threadId: String?): Boolean {
        if (url.isNullOrBlank()) return false
        return try {
            val intent = Intent(VirtualScreenAction.ACTION)
                .setPackage(context.packageName)
                .putExtra(VirtualScreenAction.EXTRA_TAB, "browser")
                .putExtra(VirtualScreenAction.EXTRA_URL, url)
                .putExtra("botId", botId)
                .putExtra("threadId", threadId)
            context.sendBroadcast(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }
}
