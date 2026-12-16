package com.openmausbot.android

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The MCP-side implementations of the Phone File Organizer. Every call goes
 * through [SafetyPolicy] first: app workspaces are always writable, public
 * folders need a granted scope (media permissions / SAF grant / All-Files),
 * and the hard deny-list (system, other apps' data, credentials) is never
 * lifted. Deletions are always reversible via SafetyPolicy.trash().
 */
object SafetyFiles {

    private val stamp = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)

    private fun defaultScope(): List<File> = listOf(
        File("/storage/emulated/0/Download"),
        File("/storage/emulated/0/Documents"),
    )

    // ---------------------------------------------------------------- list

    fun list(bridge: com.openmausbot.android.DeviceBridgeServer, args: JSONObject): JSONObject {
        val policy = SafetyPolicy.get(bridge.context)
        val target = resolveDir(bridge, args)
        val decision = policy.check(target, write = false)
        if (!decision.allowed) throw SecurityException(decision.reason)
        val files = JSONArray()
        val entries = target.listFiles()?.sortedWith(
            compareByDescending<File> { it.isDirectory }.thenBy { it.name.lowercase() },
        )?.asSequence()?.filter { policy.check(it, write = false).allowed }?.take(300) ?: emptySequence()
        for (file in entries) {
            files.put(entryJson(file, policy))
        }
        return JSONObject().apply {
            put("folder", target.absolutePath)
            put("scope", decision.reason)
            put("count", files.length())
            put("files", files)
        }
    }

    // -------------------------------------------------------------- search

    fun search(bridge: com.openmausbot.android.DeviceBridgeServer, args: JSONObject): JSONObject {
        val policy = SafetyPolicy.get(bridge.context)
        val target = resolveDir(bridge, args)
        val decision = policy.check(target, write = false)
        if (!decision.allowed) throw SecurityException(decision.reason)
        val query = args.optString("query").trim().lowercase()
        val extension = args.optString("ext").trim().lowercase().removePrefix(".")
        val newerThanMs = args.optLong("newerThanMs", 0L)
        val results = JSONArray()
        val limit = args.optInt("limit", 60).coerceIn(1, 200)
        val queue = ArrayDeque<File>()
        val folders = if (args.optString("path").isBlank()) {
            (listOf(target) + policy.sharedStorageFolders()).distinct()
        } else {
            listOf(target)
        }
        queue.addAll(folders)
        var visited = 0
        while (queue.isNotEmpty() && results.length() < limit && visited < 4_000) {
            val dir = queue.removeFirst()
            val children = dir.listFiles() ?: continue
            for (child in children) {
                visited += 1
                if (visited > 4_000) break
                if (!policy.check(child, write = false).allowed) continue
                if (child.isDirectory) {
                    queue.add(child)
                    continue
                }
                if (!child.isFile) continue
                if (query.isNotEmpty() && !child.name.lowercase().contains(query)) continue
                if (extension.isNotEmpty() && child.extension.lowercase() != extension) continue
                if (newerThanMs > 0 && child.lastModified() < System.currentTimeMillis() - newerThanMs) continue
                results.put(entryJson(child, policy))
                if (results.length() >= limit) break
            }
        }
        return JSONObject().apply {
            put("folder", target.absolutePath)
            put("folders", JSONArray(folders.map { it.absolutePath }))
            put("query", query)
            put("ext", extension)
            put("count", results.length())
            put("matches", results)
        }
    }

    // ---------------------------------------------------------------- read

    fun read(bridge: com.openmausbot.android.DeviceBridgeServer, args: JSONObject): JSONObject {
        val policy = SafetyPolicy.get(bridge.context)
        val file = resolveFile(bridge, args.optPathArg("path", "from") ?: "")
        val decision = policy.check(file, write = false)
        if (!decision.allowed) throw SecurityException(decision.reason)
        if (!file.isFile) throw IllegalArgumentException("Not a file: ${file.absolutePath}")
        val size = file.length()
        val limit = args.optLong("maxBytes", 64 * 1024).coerceIn(64, 1_000_000)
        val content = if (size <= limit) {
            try {
                file.readText().take(limit.toInt())
            } catch (_: Throwable) {
                "" // binary
            }
        } else {
            ""
        }
        return JSONObject().apply {
            put("path", file.absolutePath)
            put("size", size)
            put("modified", stamp.format(Date(file.lastModified())))
            put("truncated", size > limit || content.isEmpty())
            if (content.isNotEmpty()) put("content", content)
        }
    }

    // ------------------------------------------------------------ organize

    /** mkdir | move | copy | rename inside authorized scopes. */
    fun organize(bridge: com.openmausbot.android.DeviceBridgeServer, args: JSONObject): JSONObject {
        val policy = SafetyPolicy.get(bridge.context)
        val action = args.optString("action")
        val from = resolveFile(bridge, args.optPathArg("from", "path") ?: "")
        val to = args.optPathArg("to", "target")?.let { resolveFile(bridge, it) }
        val result = when (action) {
            "mkdir" -> {
                val dir = from
                checkWrite(policy, dir)
                if (!dir.mkdirs() && !dir.isDirectory) {
                    throw IllegalStateException("Cannot create ${dir.absolutePath}")
                }
                JSONObject().put("created", dir.absolutePath)
            }
            "move" -> {
                val destination = requireDestination(to)
                checkTransfer(policy, from, destination)
                if (!from.renameTo(destination) &&
                    (!copyTree(policy, from, destination) || !from.deleteRecursively())
                ) throw IllegalStateException("Cannot move ${from.name} to ${destination.name}")
                JSONObject().put("moved", from.absolutePath).put("to", destination.absolutePath)
            }
            "copy" -> {
                val destination = requireDestination(to)
                checkTransfer(policy, from, destination)
                if (!copyTree(policy, from, destination)) {
                    throw IllegalStateException("Cannot copy ${from.name} to ${destination.name}")
                }
                JSONObject().put("copied", from.absolutePath).put("to", destination.absolutePath)
            }
            "rename" -> {
                val destination = requireDestination(to)
                checkTransfer(policy, from, destination)
                if (!from.renameTo(destination)) throw IllegalStateException("Cannot rename to ${destination.name}")
                JSONObject().put("renamed", from.absolutePath).put("to", destination.absolutePath)
            }
            else -> throw IllegalArgumentException("action must be mkdir | move | copy | rename")
        }
        // Every mutation belongs to an organizing task in the Live Update.
        AgentTaskTracker.update(
            state = AgentTaskTracker.State.ORGANIZING_FILES,
            title = "Organizing files",
            detail = action,
        )
        return result
    }

    // --------------------------------------------------------------- trash

    fun trash(bridge: com.openmausbot.android.DeviceBridgeServer, args: JSONObject): JSONObject {
        val policy = SafetyPolicy.get(bridge.context)
        val file = resolveFile(bridge, args.optPathArg("path", "from") ?: "")
        val trashedTo = policy.trash(file)
        AgentTaskTracker.update(
            state = AgentTaskTracker.State.ORGANIZING_FILES,
            title = "Organizing files",
            detail = "trash ${file.name}",
        )
        return JSONObject()
            .put("trashed", file.absolutePath)
            .put("trashPath", trashedTo.absolutePath)
            .put("reversible", true)
    }

    // ------------------------------------------------------------- helpers

    private fun checkWrite(policy: SafetyPolicy, file: File) {
        val decision = policy.check(file, write = true)
        if (!decision.allowed) throw SecurityException(decision.reason)
    }

    private fun requireDestination(to: File?): File = to ?: throw IllegalArgumentException("to/target is required.")

    private fun checkTransfer(policy: SafetyPolicy, source: File, destination: File) {
        checkWrite(policy, source)
        checkWrite(policy, destination)
        require(!java.nio.file.Files.isSymbolicLink(source.toPath()) &&
            !java.nio.file.Files.exists(destination.toPath(), java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
            "Source is a link or destination already exists."
        }
        val from = source.canonicalPath
        val to = destination.canonicalPath
        require(to != from && !to.startsWith("$from/")) {
            "Choose a destination outside the source."
        }
    }

    private fun copyTree(policy: SafetyPolicy, source: File, destination: File): Boolean {
        checkWrite(policy, source)
        checkWrite(policy, destination)
        if (java.nio.file.Files.isSymbolicLink(source.toPath())) return false
        if (source.isDirectory) {
            val children = source.listFiles() ?: return false
            if (!destination.mkdirs()) return false
            var ok = true
            for (child in children) {
                ok = copyTree(policy, child, File(destination, child.name)) && ok
            }
            return ok
        }
        return try {
            destination.parentFile?.mkdirs()
            val expected = source.length()
            val out = java.nio.file.Files.newOutputStream(destination.toPath(),
                java.nio.file.StandardOpenOption.CREATE_NEW, java.nio.file.StandardOpenOption.WRITE)
            try {
                out.use { target ->
                    source.inputStream().use { input -> check(input.copyTo(target) == expected) }
                }
                true
            } catch (error: Exception) {
                destination.delete()
                throw error
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun resolveDir(bridge: com.openmausbot.android.DeviceBridgeServer, args: JSONObject): File {
        val raw = args.optString("path").trim()
        if (raw.isEmpty()) {
            // Default listing scope: the workspace, then the public Download folder.
            val workspace = WorkspaceStore(bridge.context).active().dir
            if (workspace.isDirectory) return workspace
            return defaultScope().firstOrNull { it.isDirectory } ?: workspace
        }
        if (raw.startsWith("saf:")) {
            val policy = SafetyPolicy.get(bridge.context)
            val index = raw.removePrefix("saf:").toIntOrNull() ?: 0
            val grants = policy.safGrantsList()
            val dir = grants.getOrNull(index)?.let { policy.safUriToDir(it) }
                ?: throw IllegalArgumentException("No SAF grant #$index. Grant a folder in the Control Center first.")
            return File(dir)
        }
        return expand(raw)
    }

    private fun resolveFile(bridge: com.openmausbot.android.DeviceBridgeServer, rawPath: String): File {
        val raw = rawPath.trim()
        if (raw.isEmpty()) throw IllegalArgumentException("path is required.")
        if (raw.startsWith("saf:")) return resolveDir(bridge, JSONObject().put("path", raw))
        return expand(raw)
    }

    private fun expand(raw: String): File = when {
        raw == "~" || raw.startsWith("~/") -> File(raw.replaceFirst("~", "/storage/emulated/0"))
        raw.startsWith("/") -> File(raw)
        else -> File("/storage/emulated/0", raw)
    }

    private fun entryJson(file: File, policy: SafetyPolicy): JSONObject = JSONObject().apply {
        put("name", file.name)
        put("path", file.absolutePath)
        put("directory", file.isDirectory)
        put("size", if (file.isFile) file.length() else 0)
        put("modified", stamp.format(Date(file.lastModified())))
        try {
            put("canWrite", policy.check(file, write = true).allowed)
        } catch (_: Throwable) {
            put("canWrite", false)
        }
    }
}

    /** JSONObject helpers used above. */
fun JSONObject.optPathArg(vararg names: String): String? {
    for (name in names) {
        val value = optString(name, "")
        if (value.isNotBlank()) return value
    }
    return null
}
