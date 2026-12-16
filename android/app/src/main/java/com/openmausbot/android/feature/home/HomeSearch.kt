package com.openmausbot.android.feature.home

import android.content.Context
import android.net.Uri
import com.openmausbot.android.BackendClient
import com.openmausbot.android.RemoteComputerLink
import org.json.JSONObject

/**
 * Message-body search behind the Home search field (`GET /api/search?q=…`).
 * The server returns `{hits:[…]}`; field names are read defensively because the
 * hit shape differs between conversation hits and message hits.
 */
internal object HomeSearch {

    data class Hit(
        val threadId: String,
        val botId: String,
        val messageId: String = "",
        val title: String,
        val snippet: String,
    )

    fun messages(context: Context, query: String, limit: Int = 20): List<Hit> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()
        val path = "/api/search?q=${Uri.encode(trimmed)}&limit=$limit"
        val selected = RemoteComputerLink.activeComputerId(context)
        val response = BackendClient.authorized(context, "GET", path, timeoutMs = 8_000,
            expectedChatWorkspace = selected?.let { "mac:$it" } ?: "local")
        check(response.code in 200..299 && RemoteComputerLink.activeComputerId(context) == selected)
        val root = JSONObject(response.body)
        val hits = root.optJSONArray("hits") ?: return emptyList()
        val out = ArrayList<Hit>(hits.length())
        for (index in 0 until minOf(hits.length(), limit)) {
            val hit = hits.optJSONObject(index) ?: continue
            val threadId = hit.optString("threadId").ifBlank { hit.optString("thread") }
            val botId = hit.optString("botId").ifBlank { hit.optString("bot") }
            val messageId = firstNonBlank(hit, "messageId", "msgId", "id")
            val title = firstNonBlank(hit, "botName", "name", "title", "author", "kind")
            val snippet = firstNonBlank(hit, "snippet", "text", "preview", "content", "message", "excerpt")
            if (snippet.isBlank() && title.isBlank()) continue
            out.add(Hit(threadId = threadId, botId = botId, messageId = messageId, title = title, snippet = snippet))
        }
        return out
    }

    private fun firstNonBlank(json: JSONObject, vararg keys: String): String {
        for (key in keys) {
            val value = json.optString(key)
            if (value.isNotBlank() && value != "null") return value
        }
        return ""
    }
}
