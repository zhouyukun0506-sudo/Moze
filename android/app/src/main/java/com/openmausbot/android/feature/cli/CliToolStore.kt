package com.openmausbot.android.feature.cli

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID

/**
 * Local JavaScript CLIs the person installed from a file they chose.
 *
 * On Android a downloaded ELF binary can never be executed (W^X blocks exec of
 * the writable app sandbox, and `nativeLibraryDir` is only written by
 * PackageManager), so this feature installs *JavaScript* only and runs it with
 * the bundled Node binary. That is a real install, not a symbolic one:
 *
 *  - the bytes are copied into `<filesDir>/cli-tools/tools/<name>/entry.js`;
 *  - the SHA-256 of the exact bytes is recorded and re-checked at commit time;
 *  - `node --check` must accept the file before and after staging;
 *  - replacement is atomic: new tree is renamed into place, the old tree is a
 *    sibling rename that is deleted only after the new tree is live;
 *  - nothing is downloaded, nothing runs at install time, no npm lifecycle
 *    scripts and no arbitrary URLs are involved.
 */
class CliToolStore(context: Context) {

    private val appContext = context.applicationContext

    val root = File(appContext.filesDir, "cli-tools")
    private val toolsDir = File(root, "tools")
    private val stagingDir = File(root, "staging")

    data class Tool(
        val name: String,
        val entry: File,
        val sha256: String,
        val bytes: Long,
        val installedAt: Long,
        val sourceName: String,
        val runtime: String = "node",
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "name" to name,
            "sha256" to sha256,
            "shortSha256" to CliCore.shortDigest(sha256),
            "bytes" to bytes,
            "installedAt" to installedAt,
            "sourceName" to sourceName,
            "runtime" to runtime,
            "entryName" to entry.name,
            "command" to name,
        )
    }

    data class Staged(
        val token: String,
        val file: File,
        val sourceName: String,
        val sha256: String,
        val bytes: Long,
        val suggestedName: String,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "token" to token,
            "sourceName" to sourceName,
            "sha256" to sha256,
            "shortSha256" to CliCore.shortDigest(sha256),
            "bytes" to bytes,
            "suggestedName" to suggestedName,
        )
    }

    init {
        ensureDirs()
        cleanLeftovers()
    }

    private fun ensureDirs() {
        if (!toolsDir.isDirectory && !toolsDir.mkdirs()) {
            throw IOException("Cannot create ${toolsDir.absolutePath}")
        }
        if (!stagingDir.isDirectory && !stagingDir.mkdirs()) {
            throw IOException("Cannot create ${stagingDir.absolutePath}")
        }
    }

    private fun cleanLeftovers() {
        // A process death between the two renames must not remove the only working copy.
        toolsDir.listFiles().orEmpty().forEach { dir ->
            if (dir.name.startsWith(".old-")) {
                runCatching {
                    val name = JSONObject(File(dir, META).readText()).getString("name")
                    if (CliCore.validateToolName(name) != null) return@runCatching
                    val target = File(toolsDir, name)
                    if (!target.exists()) dir.renameTo(target)
                    else if (readTool(target) != null) dir.deleteRecursively()
                }
            } else if (dir.name.startsWith(".commit-")) {
                runCatching { dir.deleteRecursively() }
            }
        }
        cleanupStaging()
    }

    fun cleanupStaging() {
        try {
            stagingDir.listFiles()?.forEach { runCatching { it.deleteRecursively() } }
        } catch (_: Throwable) {
        }
    }

    fun list(): List<Tool> {
        val entries = toolsDir.listFiles() ?: return emptyList()
        return entries
            .filter { it.isDirectory && !it.name.startsWith(".") }
            .mapNotNull { readTool(it) }
            .sortedBy { it.name }
    }

    fun resolve(name: String): Tool? {
        if (CliCore.validateToolName(name) != null) return null
        return readTool(File(toolsDir, name))
    }

    /**
     * Copies the picked document into staging, hashing while copying. The
     * document is read through the system picker grant only; no path is taken
     * from Dart and nothing outside the app sandbox is written.
     */
    fun stage(uri: Uri, displayName: String?): Staged {
        ensureDirs()
        val name = displayName?.trim()?.takeIf { it.isNotEmpty() } ?: queryDisplayName(uri) ?: "script.js"
        if (!CliCore.isJavaScript(name)) {
            throw IOException("Only .js, .mjs or .cjs scripts can be installed. Native binaries cannot run on Android.")
        }
        val token = UUID.randomUUID().toString()
        val folder = File(stagingDir, token)
        if (!folder.mkdirs()) throw IOException("Cannot prepare the staging folder.")
        val extension = when {
            name.lowercase().endsWith(".mjs") -> "mjs"
            name.lowercase().endsWith(".cjs") -> "cjs"
            else -> "js"
        }
        val target = File(folder, "entry.$extension")
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        try {
            val input = appContext.contentResolver.openInputStream(uri)
                ?: throw IOException("The selected file could not be opened.")
            input.use { source ->
                target.outputStream().buffered().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = source.read(buffer)
                        if (read <= 0) break
                        total += read
                        if (total > MAX_SCRIPT_BYTES) {
                            throw IOException("The script is larger than 2 MiB, which is more than this terminal installs.")
                        }
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                    }
                }
            }
            if (total == 0L) throw IOException("The selected file is empty.")
            val sha = CliCore.hex(digest.digest())
            val staged = Staged(
                token = token,
                file = target,
                sourceName = name,
                sha256 = sha,
                bytes = total,
                suggestedName = CliCore.suggestedName(name),
            )
            writeStagedMeta(staged)
            return staged
        } catch (t: Throwable) {
            runCatching { folder.deleteRecursively() }
            throw t
        }
    }

    fun loadStaged(token: String): Staged? {
        if (token.isBlank() || token.contains('/') || token.contains('\\') || token.contains("..")) return null
        val folder = File(stagingDir, token)
        val metaFile = File(folder, META)
        if (!metaFile.isFile) return null
        return try {
            val json = JSONObject(metaFile.readText())
            val entry = folder.listFiles()?.firstOrNull { it.isFile && it.name.startsWith("entry.") } ?: return null
            Staged(
                token = token,
                file = entry,
                sourceName = json.optString("sourceName", "script.js"),
                sha256 = json.optString("sha256"),
                bytes = json.optLong("bytes", entry.length()),
                suggestedName = json.optString("suggestedName", "my-cli"),
            )
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Commits a staged script as `<name>`. [verify] runs `node --check` and
     * returns an error message, or null when the script parses.
     */
    @Synchronized
    fun install(name: String, token: String, replaceDigest: String?, verify: (File) -> String?): Tool {
        CliCore.validateToolName(name.trim())?.let { throw IOException(it) }
        ensureDirs()
        val staged = loadStaged(token) ?: throw IOException("The chosen file has expired. Choose it again.")
        val actual = CliCore.sha256(staged.file)
        if (actual != staged.sha256) throw IOException("The staged copy changed after it was hashed. Choose the file again.")
        verify(staged.file)?.let { throw IOException(it) }
        val cleanName = name.trim()
        val tempDir = File(toolsDir, ".commit-$token")
        val backupDir = File(toolsDir, ".old-$token")
        try {
            if (!tempDir.mkdirs()) throw IOException("Cannot prepare the install folder.")
            staged.file.copyTo(File(tempDir, staged.file.name), overwrite = true)
            val installed = Tool(
                name = cleanName,
                entry = File(tempDir, staged.file.name),
                sha256 = actual,
                bytes = staged.bytes,
                installedAt = System.currentTimeMillis(),
                sourceName = staged.sourceName,
            )
            writeMeta(JSONObject().apply {
                put("name", installed.name)
                put("sha256", installed.sha256)
                put("bytes", installed.bytes)
                put("installedAt", installed.installedAt)
                put("sourceName", installed.sourceName)
                put("runtime", installed.runtime)
                put("entry", installed.entry.name)
            }, tempDir)
            val target = File(toolsDir, cleanName)
            val old = readTool(target)
            if (old?.sha256 != replaceDigest || (old == null && target.exists())) {
                throw IOException("Command already exists or changed. Refresh and use Update.")
            }
            if (target.exists() && !target.renameTo(backupDir)) {
                throw IOException("The existing \"$cleanName\" command could not be replaced.")
            }
            if (!tempDir.renameTo(target)) {
                runCatching { backupDir.renameTo(target) }
                throw IOException("The new \"$cleanName\" command could not be moved into place.")
            }
            val saved = readTool(target)
            if (saved == null || saved.sha256 != actual) {
                if (target.renameTo(tempDir)) backupDir.renameTo(target)
                throw IOException("Installed command failed verification.")
            }
            runCatching { backupDir.deleteRecursively() }
            runCatching { File(stagingDir, token).deleteRecursively() }
            return saved
        } catch (t: Throwable) {
            runCatching { tempDir.deleteRecursively() }
            throw t
        }
    }

    @Synchronized
    fun remove(name: String): Boolean {
        if (CliCore.validateToolName(name) != null) return false
        val target = File(toolsDir, name)
        if (!target.isDirectory) return false
        return runCatching { target.deleteRecursively() }.getOrDefault(false)
    }

    private fun readTool(folder: File): Tool? {
        if (!folder.isDirectory || folder.name.startsWith(".")) return null
        val metaFile = File(folder, META)
        if (!metaFile.isFile) return null
        return try {
            val json = JSONObject(metaFile.readText())
            val name = folder.name
            if (CliCore.validateToolName(name) != null) return null
            val entryName = json.optString("entry").ifBlank { "entry.js" }
            val entry = File(folder, entryName)
            if (entryName !in setOf("entry.js", "entry.mjs", "entry.cjs")) return null
            if (!entry.isFile || !CliCore.isWithin(toolsDir, folder) || !CliCore.isWithin(folder, entry)) return null
            if (entry.length() > MAX_SCRIPT_BYTES || CliCore.sha256(entry) != json.optString("sha256")) return null
            Tool(
                name = name,
                entry = entry,
                sha256 = json.optString("sha256"),
                bytes = json.optLong("bytes", entry.length()),
                installedAt = json.optLong("installedAt", 0L),
                sourceName = json.optString("sourceName", entryName),
                runtime = json.optString("runtime", "node").ifBlank { "node" },
            )
        } catch (_: Throwable) {
            null
        }
    }

    private fun writeMeta(json: JSONObject, folder: File) {
        val temp = File(folder, "$META.tmp")
        temp.writeText(json.toString(2))
        val meta = File(folder, META)
        if (meta.exists() && !meta.delete()) throw IOException("Cannot replace the command metadata.")
        if (!temp.renameTo(meta)) throw IOException("Cannot write the command metadata.")
    }

    private fun writeStagedMeta(staged: Staged) {
        writeMeta(JSONObject().apply {
            put("sourceName", staged.sourceName)
            put("sha256", staged.sha256)
            put("bytes", staged.bytes)
            put("suggestedName", staged.suggestedName)
            put("token", staged.token)
        }, staged.file.parentFile ?: throw IOException("The staging folder disappeared."))
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index < 0) null else cursor.getString(index)
            }
        } catch (_: Throwable) {
            null
        }
    }

    private companion object {
        const val META = "meta.json"
        const val MAX_SCRIPT_BYTES = 2L * 1024 * 1024
    }
}
