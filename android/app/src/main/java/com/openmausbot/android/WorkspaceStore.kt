package com.openmausbot.android

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption

/** A workspace file operation the Flutter channel reports as a `PlatformException`. */
class WorkspaceFileException(val code: String, message: String) : Exception(message)

/**
 * Reading a transcript beyond this size is skipped and counts as a reference:
 * an unreadable transcript must never let a rename or delete orphan a chat
 * attachment.
 */
private const val TRANSCRIPT_SCAN_LIMIT = 8L * 1024 * 1024

private fun referencedFileMessage(count: Int, action: String): String {
    val conversations = if (count == 1) "conversation" else "conversations"
    return "This file is used by $count $conversations. Remove it from them before $action."
}

/**
 * Real, user-visible workspaces under `<filesDir>/workspaces/<slug>`.
 *
 * The desktop app's Server menu has several places; a phone has one device but
 * still needs separate folders for separate jobs. The index keeps the display
 * name, colour and active id; each workspace is an ordinary directory the
 * server, the Android MCP tools and the share receiver can all use.
 */
class WorkspaceStore(private val context: Context) {

    data class Workspace(val id: String, val name: String, val color: String?, val createdAt: Long, val dir: File)

    val root = File(context.filesDir, "workspaces")
    private val indexFile = File(root, ".workspaces.json")

    @Synchronized
    fun ensure(): Workspace {
        if (!root.isDirectory && !root.mkdirs()) throw IllegalStateException("Cannot create ${root.absolutePath}")
        val index = readIndex()
        if (index.optJSONArray("workspaces") == null || index.optJSONArray("workspaces")!!.length() == 0) {
            val workspace = File(root, "default")
            if (!workspace.isDirectory) workspace.mkdirs()
            val entry = JSONObject().apply {
                put("id", "default")
                put("name", "This device")
                put("color", "blue")
                put("createdAt", System.currentTimeMillis())
            }
            val workspaces = JSONArray().put(entry)
            index.put("workspaces", workspaces)
            index.put("activeId", "default")
            writeIndex(index)
        }
        val active = active(index)
        if (!active.dir.isDirectory) active.dir.mkdirs()
        // Milestone 13: seed/upgrade every existing workspace too, not only a
        // fresh index — older installs still carry the v1 "browser tools are
        // unavailable" AGENTS.md. seedWorkspace is idempotent and cheap.
        seed(active.dir)
        return active
    }

    @Synchronized
    fun list(): List<Workspace> {
        ensure()
        val index = readIndex()
        val array = index.optJSONArray("workspaces") ?: return emptyList()
        return buildList {
            for (position in 0 until array.length()) {
                val entry = array.optJSONObject(position) ?: continue
                val id = entry.optString("id").ifBlank { continue }
                add(
                    Workspace(
                        id = id,
                        name = entry.optString("name").ifBlank { id },
                        color = entry.optString("color").ifBlank { null },
                        createdAt = entry.optLong("createdAt", 0L),
                        dir = File(root, id),
                    ),
                )
            }
        }
    }

    @Synchronized
    fun active(): Workspace {
        ensure()
        return active(readIndex())
    }

    fun activeRoot(): File = active().dir

    @Synchronized
    fun state(): JSONObject {
        val workspace = active()
        return JSONObject().apply {
            put("local", true)
            put("name", workspace.name)
            put("role", "owner")
            put("localPath", workspace.dir.absolutePath)
            put("id", workspace.id)
            if (workspace.color != null) put("color", workspace.color)
        }
    }

    @Synchronized
    fun menu(): JSONObject = JSONObject().apply {
        put("activeId", active().id)
        put("workspaces", JSONArray().apply {
            list().forEach { workspace ->
                put(JSONObject().apply {
                    put("id", workspace.id)
                    put("name", workspace.name)
                    put("color", workspace.color ?: JSONObject.NULL)
                    put("path", workspace.dir.absolutePath)
                })
            }
        })
    }

    @Synchronized
    fun create(name: String, color: String?): JSONObject {
        ensure()
        val label = name.trim()
        if (label.isEmpty()) return JSONObject().put("outcome", "name")
        val id = uniqueSlug(label)
        if (id == null) return JSONObject().put("outcome", "taken")
        val dir = File(root, id)
        if (!dir.isDirectory && !dir.mkdirs()) return JSONObject().put("outcome", "failed")
        val index = readIndex()
        val array = index.optJSONArray("workspaces") ?: JSONArray()
        array.put(JSONObject().apply {
            put("id", id)
            put("name", label.take(40))
            put("color", color ?: "blue")
            put("createdAt", System.currentTimeMillis())
        })
        index.put("workspaces", array)
        index.put("activeId", id)
        if (!writeIndex(index)) return JSONObject().put("outcome", "failed")
        seed(dir)
        return JSONObject().put("outcome", "made").put("id", id)
    }

    @Synchronized
    fun edit(id: String, changes: JSONObject?): JSONObject {
        val index = readIndex()
        val array = index.optJSONArray("workspaces") ?: return JSONObject().put("outcome", "gone")
        for (position in 0 until array.length()) {
            val entry = array.optJSONObject(position) ?: continue
            if (entry.optString("id") != id) continue
            changes?.let { change ->
                if (change.has("name")) {
                    val name = change.optString("name").trim()
                    if (name.isEmpty()) return JSONObject().put("outcome", "name")
                    entry.put("name", name.take(40))
                }
                if (change.has("color")) entry.put("color", change.optString("color"))
            }
            if (!writeIndex(index)) return JSONObject().put("outcome", "failed")
            return JSONObject().put("outcome", "saved")
        }
        return JSONObject().put("outcome", "gone")
    }

    @Synchronized
    fun remove(id: String): JSONObject {
        if (id == "default") return JSONObject().put("outcome", "failed")
        val index = readIndex()
        val array = index.optJSONArray("workspaces") ?: return JSONObject().put("outcome", "gone")
        var found = -1
        for (position in 0 until array.length()) {
            if (array.optJSONObject(position)?.optString("id") == id) {
                found = position
                break
            }
        }
        if (found < 0) return JSONObject().put("outcome", "gone")
        val remaining = JSONArray()
        for (position in 0 until array.length()) if (position != found) remaining.put(array.optJSONObject(position))
        index.put("workspaces", remaining)
        if (index.optString("activeId") == id) index.put("activeId", "default")
        val dir = File(root, id)
        if (dir.isDirectory && !dir.deleteRecursively()) return JSONObject().put("outcome", "failed")
        if (!writeIndex(index)) return JSONObject().put("outcome", "failed")
        return JSONObject().put("outcome", "removed")
    }

    @Synchronized
    fun open(id: String): JSONObject {
        val index = readIndex()
        val array = index.optJSONArray("workspaces") ?: return JSONObject().put("outcome", "gone")
        for (position in 0 until array.length()) {
            if (array.optJSONObject(position)?.optString("id") == id) {
                index.put("activeId", id)
                if (!writeIndex(index)) return JSONObject().put("outcome", "failed")
                return JSONObject().put("outcome", "opened").put("id", id).put("state", state())
            }
        }
        return JSONObject().put("outcome", "gone")
    }

    /** Copies SAF documents into `<active>/imports`; returns the number copied and the paths. */
    fun importUris(
        uris: List<Uri>,
        expectedWorkspaceRoot: String? = null,
        stillCurrent: () -> Boolean = { true },
    ): JSONObject = importInto("imports", uris, expectedWorkspaceRoot, stillCurrent)

    /** Copies documents shared into OpenMausBot into `<active>/shared-inbox`. */
    fun importShared(uris: List<Uri>): JSONObject = importInto("shared-inbox", uris)

    /**
     * Resolves [path] to a regular file inside the active workspace.
     *
     * The Files screen hands the channel absolute paths; a relative path is
     * resolved from the active workspace. Canonical paths do the containment
     * check, so `..`, absolute paths elsewhere and symlinks that leave the
     * workspace are all refused.
     */
    @Synchronized
    fun activeFile(path: String): File {
        val requested = File(path)
        if (path.isBlank()) throw WorkspaceFileException("file_invalid", "No file was chosen.")
        if (requested.name == ".workspaces.json") {
            throw WorkspaceFileException("file_invalid", "That workspace file is managed by the app.")
        }
        val base = active().dir.canonicalFile
        val direct = if (requested.isAbsolute) requested else File(base, path)
        val canonical = try {
            direct.canonicalFile
        } catch (_: Throwable) {
            throw WorkspaceFileException("file_invalid", "That file path cannot be used.")
        }
        if (!canonical.path.startsWith(base.path + File.separator)) {
            throw WorkspaceFileException("file_outside_workspace", "That file is outside the active workspace.")
        }
        if (canonical.name == ".workspaces.json") {
            throw WorkspaceFileException("file_invalid", "That workspace file is managed by the app.")
        }
        if (Files.isSymbolicLink(direct.toPath())) {
            throw WorkspaceFileException("file_invalid", "Links cannot be changed here.")
        }
        if (!Files.isRegularFile(canonical.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            val message = if (Files.isDirectory(canonical.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                "Folders cannot be changed here."
            } else {
                "That file no longer exists."
            }
            throw WorkspaceFileException("file_missing", message)
        }
        return canonical
    }

    /**
     * How many `omb-data/messages-*.json` transcripts name [absolutePath].
     *
     * Attachments are stored in message text and JSON by their absolute path,
     * so renaming or deleting one must first prove no conversation still
     * points at it. Read errors and over-limit files count as references.
     */
    fun countMessageFilesReferencing(absolutePath: String, limitBytes: Long = TRANSCRIPT_SCAN_LIMIT): Int {
        if (absolutePath.isBlank()) return 0
        val dataDir = try {
            AppEnv(context).dataDir
        } catch (_: Throwable) {
            return 1
        }
        if (!dataDir.isDirectory) return 0
        val files = try {
            dataDir.listFiles { file ->
                file.isFile && file.name.startsWith("messages-") && file.name.endsWith(".json")
            }
        } catch (_: Throwable) {
            null
        } ?: return 1
        var referenced = 0
        for (file in files) {
            val text = try {
                if (file.length() >= limitBytes) {
                    referenced += 1
                    continue
                }
                file.readText()
            } catch (_: Throwable) {
                referenced += 1
                continue
            }
            if (text.contains(absolutePath)) referenced += 1
        }
        return referenced
    }

    /** Renames one file in the active workspace; [newName] is a bare file name. */
    @Synchronized
    fun renameActiveFile(path: String, newName: String): File {
        val source = activeFile(path)
        val name = newName.trim()
        if (name.isEmpty() || name == "." || name == ".." ||
            '/' in name || '\\' in name || '\u0000' in name
        ) {
            throw WorkspaceFileException("file_invalid", "Enter a new file name.")
        }
        if (name == ".workspaces.json") {
            throw WorkspaceFileException("file_invalid", "That workspace file is managed by the app.")
        }
        if (name == source.name) return source
        val target = File(source.parentFile, name)
        if (Files.exists(target.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            throw WorkspaceFileException("file_exists", "A file named \"$name\" already exists.")
        }
        val references = countMessageFilesReferencing(source.absolutePath)
        if (references > 0) {
            throw WorkspaceFileException("file_referenced", referencedFileMessage(references, "renaming it"))
        }
        try {
            // Files.move may perform check-then-rename on Unix. link(2)
            // publishes exclusively; interruption leaves both names, never zero.
            val old = source.toPath()
            val next = target.toPath()
            val before = Files.readAttributes(old, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            check(before.isRegularFile)
            Files.createLink(next, old)
            fun stillLinked(): Boolean {
                val published = Files.readAttributes(next, java.nio.file.attribute.BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                return published.isRegularFile && before.fileKey() == published.fileKey() &&
                    Files.isRegularFile(old, LinkOption.NOFOLLOW_LINKS) && Files.isSameFile(old, next)
            }
            try {
                check(stillLinked())
                Files.delete(old)
            } catch (error: Exception) {
                // Undo only a link to the still-present original. Never touch a
                // replacement or the sole remaining copy after interruption.
                runCatching { if (stillLinked()) Files.delete(next) }
                throw error
            }
        } catch (_: FileAlreadyExistsException) {
            throw WorkspaceFileException("file_exists", "A file named \"$name\" already exists.")
        } catch (error: Exception) {
            throw WorkspaceFileException("file_rename_failed", error.message ?: "The file could not be renamed.")
        }
        return target
    }

    /** Deletes one file from the active workspace after the same reference check. */
    @Synchronized
    fun deleteActiveFile(path: String): Boolean {
        val file = activeFile(path)
        val references = countMessageFilesReferencing(file.absolutePath)
        if (references > 0) {
            throw WorkspaceFileException("file_referenced", referencedFileMessage(references, "deleting it"))
        }
        val deleted = try {
            file.delete()
        } catch (_: Throwable) {
            false
        }
        if (!deleted) throw WorkspaceFileException("file_delete_failed", "The file could not be deleted.")
        return true
    }

    private fun importInto(
        folder: String,
        uris: List<Uri>,
        expectedWorkspaceRoot: String? = null,
        stillCurrent: () -> Boolean = { true },
    ): JSONObject {
        val workspace = activeRoot()
        fun checkOwner() {
            if ((expectedWorkspaceRoot != null && expectedWorkspaceRoot != workspace.absolutePath) ||
                !stillCurrent() || readIndex().optString("activeId") != workspace.name ||
                Files.isSymbolicLink(root.toPath()) ||
                Files.isSymbolicLink(workspace.toPath()) || workspace.canonicalFile.parentFile != root.canonicalFile) {
                throw WorkspaceFileException("workspace_changed", "工作区已切换，请重新选择文件。")
            }
        }
        checkOwner()
        val target = File(workspace, folder)
        if (!target.mkdir() && !Files.isDirectory(target.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            throw WorkspaceFileException("unsafe_folder", "导入目录不可用。")
        }
        val saved = JSONArray()
        val failures = JSONArray()
        val seen = hashSetOf<String>()
        val digests = hashSetOf<Pair<String, String>>()
        var duplicates = 0
        for (uri in uris) {
            var name = "file"
            try {
                checkOwner()
                if (uri.toString() in seen) { duplicates++; continue }
                val (display, expectedSize) = documentInfo(uri)
                name = WorkspacePublication.leaf(display)
                val input = if (uri.scheme == "file") {
                    uri.path?.let { File(it).takeIf(File::isFile)?.inputStream() }
                } else {
                    context.contentResolver.openInputStream(uri)
                } ?: throw java.io.IOException("Cannot read document")
                var digest = ""
                val destination = try {
                    WorkspacePublication.save(target, name, input, expectedSize) { sha ->
                        checkOwner()
                        digest = sha
                        (name to sha) !in digests
                    }
                } finally {
                    // A provider close error must not hide a file already published.
                    runCatching { input.close() }
                }
                seen.add(uri.toString())
                if (destination == null) {
                    duplicates++
                } else {
                    digests.add(name to digest)
                    saved.put(destination.absolutePath)
                }
            } catch (error: Exception) {
                val reason = if (error is WorkspaceFileException) error.message else "文件未保存，请检查权限、文件内容和可用空间。"
                failures.put(JSONObject().put("name", name).put("reason", reason))
            }
        }
        return JSONObject().put("count", saved.length()).put("paths", saved).put("folder", target.absolutePath)
            .put("duplicateCount", duplicates).put("failedCount", failures.length()).put("failures", failures)
    }

    private fun documentInfo(uri: Uri): Pair<String, Long?> {
        if (uri.scheme == "file") {
            val file = File(uri.path ?: throw java.io.IOException("Missing file"))
            return file.name to file.length()
        }
        val fallback = uri.lastPathSegment?.substringAfterLast('/') ?: "file"
        return runCatching {
            val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            context.contentResolver.query(uri, columns, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val name = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val size = cursor.getColumnIndex(OpenableColumns.SIZE)
                val label = if (name >= 0 && !cursor.isNull(name)) cursor.getString(name) else fallback
                val bytes = if (size >= 0 && !cursor.isNull(size)) cursor.getLong(size).takeIf { it >= 0 } else null
                label to bytes
            }
        }.getOrNull() ?: (fallback to null)
    }

    private fun active(index: JSONObject): Workspace {
        val array = index.optJSONArray("workspaces") ?: JSONArray()
        val wanted = index.optString("activeId")
        val list = buildList {
            for (position in 0 until array.length()) {
                val entry = array.optJSONObject(position) ?: continue
                val id = entry.optString("id").ifBlank { continue }
                add(
                    Workspace(
                        id = id,
                        name = entry.optString("name").ifBlank { id },
                        color = entry.optString("color").ifBlank { null },
                        createdAt = entry.optLong("createdAt", 0L),
                        dir = File(root, id),
                    ),
                )
            }
        }
        return list.firstOrNull { it.id == wanted } ?: list.firstOrNull()
            ?: Workspace("default", "This device", "blue", System.currentTimeMillis(), File(root, "default").apply { mkdirs() })
    }

    private fun uniqueSlug(name: String): String? {
        val base = name.lowercase()
            .replace(Regex("[^a-z0-9]+"), "-")
            .trim('-')
            .ifBlank { "workspace" }
            .take(40)
        var id = base
        var suffix = 2
        while (File(root, id).exists() || list().any { it.id == id }) {
            if (suffix > 99) return null
            id = "${base.take(36)}-$suffix"
            suffix += 1
        }
        return id
    }

    private fun readIndex(): JSONObject = try {
        if (indexFile.isFile) JSONObject(indexFile.readText()) else JSONObject()
    } catch (_: Throwable) {
        JSONObject()
    }

    private fun writeIndex(index: JSONObject): Boolean = try {
        if (!root.isDirectory) root.mkdirs()
        val temp = File(root, ".workspaces.json.tmp")
        temp.writeText(index.toString())
        if (!temp.renameTo(indexFile)) {
            indexFile.delete()
            temp.renameTo(indexFile)
        }
        true
    } catch (_: Throwable) {
        false
    }

    private fun seed(dir: File) {
        try {
            SkillSeeder.seedWorkspace(dir)
            File(dir, "shared-inbox").mkdirs()
        } catch (_: Throwable) {
            // A read-only or full volume still gets a working workspace.
        }
    }
}
