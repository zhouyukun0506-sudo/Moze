package com.openmausbot.android.feature.flutter

import android.content.Context
import android.net.Uri
import com.openmausbot.android.BackendClient
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.PhoneWorkspaceShare
import org.json.JSONObject
import java.util.UUID

/**
 * search.read is a read-only projection, not a second file API. The caller's
 * lease must authorize chat, tasks AND files. Handles minted while listing are
 * local to this invocation; no paths, handles or arbitrary result bodies leave.
 */
internal object PhoneContentSearch {
    private val unsafeQuery = Regex("[\\p{Cc}\\p{Cf}\\p{Cs}]")

    fun execute(context: Context, query: String, gate: () -> Unit): Map<String, Any?> {
        require(query == query.trim() && query.length in 1..120 &&
            query.toByteArray().size <= 480 && !unsafeQuery.containsMatchIn(query))
        fun local() {
            gate()
            check(RemoteComputerLink.activeComputerId(context) == null)
        }
        local()
        val workspace = PhoneRelayFiles.existingWorkspace(context)
        fun checkLive() {
            local()
            check(PhoneRelayFiles.existingWorkspace(context) == workspace)
        }
        val hits = BackendClient.authorized(context, "GET",
            "/api/search?q=" + Uri.encode(query) + "&limit=100",
            timeoutMs = 8_000, expectedChatWorkspace = "local")
        check(hits.code in 200..299)
        checkLive()
        val messages = JSONObject(hits.body).getJSONArray("hits")
        val files = mutableListOf<Map<String, String>>()
        val table = PhoneRelayFiles.table()
        val visit = UUID.randomUUID().toString()
        // Same pinned, depth-bounded, single-link and name-filtered listings as
        // file.list. A peer cannot influence the path or cursor.
        val folders = ArrayDeque<Map<String, Any?>>()
        folders.add(emptyMap())
        var scanned = 0
        while (folders.isNotEmpty() && files.size < 8 && ++scanned <= 12) {
            val page = table.execute(visit, 0L, workspace, context.cacheDir.canonicalFile,
                "file.list", folders.removeFirst(), ::checkLive)
            val items = page["items"] as? List<*> ?: error("invalid_file_listing")
            for (raw in items) {
                val item = raw as? Map<*, *> ?: continue
                if (item["directory"] == true) {
                    val handle = item["id"] as? String ?: continue
                    if (folders.size < 12) folders.add(mapOf("folderId" to handle))
                    continue
                }
                val name = item["name"] as? String ?: continue
                if (!name.contains(query, ignoreCase = true)) continue
                PhoneSearchRow.make("file", name, "")?.let(files::add)
                if (files.size == 8) break
            }
        }
        table.reset()
        checkLive()
        // Bot/thread DTOs omit private, shared, hidden, moved and closed
        // flags. Re-read the exact shareable projection *after* the search.
        val threads = PhoneWorkspaceShare.localRows(context, ::checkLive)
            .filter { it["kind"] == "thread" && it["title"] != "已隐藏标题" }
            .associateBy { (it["botId"] as String) to (it["id"] as String) }
        val tasks = threads.values.filter { (it["title"] as String).contains(query, ignoreCase = true) }
            .sortedByDescending { it["updatedAt"] as Long }.mapNotNull {
                PhoneSearchRow.make("task", it["title"] as String, if (it["busy"] == true) "running" else "")
            }.take(8)
        val rows = mutableListOf<Map<String, String>>()
        for (index in 0 until minOf(messages.length(), 100)) {
            val row = messages.optJSONObject(index) ?: continue
            if (row.opt("onActivePath") != true || row.has("groupId")) continue
            val bot = row.opt("botId") as? String ?: continue
            val thread = row.opt("threadId") as? String ?: continue
            val visible = threads[bot to thread] ?: continue
            val msg = row.opt("messageId") as? String ?: continue
            val kind = row.opt("kind") as? String ?: continue
            val role = row.opt("role") as? String ?: continue
            if (PhoneRelayChatProjection.role(msg, kind, role,
                    row.has("card"), row.has("tool")) == null) continue
            val snippet = row.opt("snippet") as? String ?: continue
            if (snippet.isBlank()) continue
            PhoneSearchRow.make("message", visible["title"] as String,
                snippet, bot, thread, msg)?.let(rows::add)
            if (rows.size + files.size + tasks.size == 40) break
        }
        checkLive()
        return mapOf("items" to (rows + tasks + files))
    }
}
