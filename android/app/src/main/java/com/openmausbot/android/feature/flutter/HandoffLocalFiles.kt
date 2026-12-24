package com.openmausbot.android.feature.flutter

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.security.MessageDigest

/**
 * Read-only verification and mutation checks for files saved into the local
 * workspace 'imports' folder. Never accepts a path from a history record: the
 * folder comes from the trusted app workspace index and the leaf name is
 * validated and looked up inside it.
 */
internal object HandoffLocalFiles {
    const val MAX_IMPORTS_BYTES = 500L * 1024L * 1024L
    private const val MAX_SCAN_FILES = 200
    private const val MAX_INDEX_BYTES = 1024L * 1024L
    private val activeIdRe = Regex("^[A-Za-z0-9_-]{1,80}$")
    private val activeIdField = Regex("\"activeId\"\\s*:\\s*\"([^\"]+)\"")

    data class LocalImports(val dir: File?, val status: String?)
    data class Match(
        val status: String,
        val name: String? = null,
        val size: Long? = null,
        val sha256: String? = null,
        val file: File? = null,
    )

    private fun isPlainDir(dir: File): Boolean =
        dir.isDirectory && !Files.isSymbolicLink(dir.toPath()) &&
            runCatching { dir.canonicalFile == dir }.getOrDefault(false)

    /** Reads the active workspace without creating, seeding or modifying anything. */
    fun localImports(workspacesRoot: File): LocalImports {
        if (!isPlainDir(workspacesRoot)) return LocalImports(null, "workspace_changed")
        val index = File(workspacesRoot, ".workspaces.json")
        val path = index.toPath()
        if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS) ||
            Files.isSymbolicLink(path) || index.length() !in 1..MAX_INDEX_BYTES) {
            return LocalImports(null, "workspace_changed")
        }
        val text = runCatching { index.readText(Charsets.UTF_8) }.getOrNull()
            ?: return LocalImports(null, "workspace_changed")
        val active = activeIdField.find(text)?.groupValues?.getOrNull(1)
        if (active == null || !activeIdRe.matches(active)) {
            return LocalImports(null, "workspace_changed")
        }
        val workspace = File(workspacesRoot, active)
        if (!isPlainDir(workspace) || workspace.parentFile != workspacesRoot) {
            return LocalImports(null, "workspace_changed")
        }
        val imports = File(workspace, "imports")
        if (!imports.exists()) return LocalImports(null, "missing")
        if (!isPlainDir(imports) || imports.parentFile != workspace) {
            return LocalImports(null, "workspace_changed")
        }
        return LocalImports(imports, null)
    }

    fun sha256(file: File, expectedSize: Long?, checkLive: () -> Unit = {}): String? {
        return runCatching {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(64 * 1024)
            var total = 0L
            Files.newInputStream(file.toPath(), LinkOption.NOFOLLOW_LINKS).use { input ->
                while (true) {
                    checkLive()
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (n == 0) continue
                    total += n
                    if (expectedSize != null && total > expectedSize) return null
                    digest.update(buffer, 0, n)
                }
            }
            if (expectedSize != null && total != expectedSize) return null
            digest.digest().joinToString("") { "%02x".format(it) }
        }.getOrNull()
    }

    private fun plainFile(file: File): Boolean =
        Files.isRegularFile(file.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            !Files.isSymbolicLink(file.toPath()) &&
            runCatching { file.canonicalFile == file }.getOrDefault(false)

    private fun findRenamed(
        imports: File,
        expectedName: String,
        expectedSize: Long,
        expectedSha: String,
        checkLive: () -> Unit,
    ): Match {
        val names = (imports.listFiles() ?: emptyArray())
            .asSequence()
            .filter { it.name != expectedName && !it.name.startsWith(".") && plainFile(it) }
            .sortedBy { it.name }
            .take(MAX_SCAN_FILES)
            .filter { it.length() == expectedSize }
            .mapNotNull { candidate ->
                checkLive()
                val digest = sha256(candidate, expectedSize, checkLive) ?: return@mapNotNull null
                candidate.name.takeIf { digest == expectedSha }
            }
            .toList()
        return when (names.size) {
            0 -> Match("missing")
            1 -> Match("moved", name = names[0], size = expectedSize, sha256 = expectedSha)
            else -> Match("ambiguous")
        }
    }

    /**
     * Verifies the saved file identity inside [imports]. A same-name file whose
     * bytes changed is 'replaced'; a file found under another name with the
     * same size and digest is 'moved'; multiple such files are 'ambiguous'.
     */
    fun verifyImportsFile(
        imports: File,
        expectedName: String,
        expectedSize: Long,
        expectedSha: String,
        checkLive: () -> Unit = {},
    ): Match {
        if (!HandoffTransferStore.safeName(expectedName) ||
            expectedSize !in 0L..MAX_IMPORTS_BYTES ||
            !HandoffTransferStore.validSha256(expectedSha)) {
            return Match("replaced")
        }
        if (!isPlainDir(imports)) return Match("workspace_changed")
        val target = File(imports, expectedName)
        if (target.parentFile != imports) return Match("replaced")
        if (!target.exists() && !Files.isSymbolicLink(target.toPath())) {
            return findRenamed(imports, expectedName, expectedSize, expectedSha, checkLive)
        }
        if (!plainFile(target)) return Match("replaced")
        if (target.length() != expectedSize) return Match("replaced")
        checkLive()
        val digest = sha256(target, expectedSize, checkLive) ?: return Match("replaced")
        checkLive()
        if (digest != expectedSha) return Match("replaced")
        if (target.length() != expectedSize) return Match("replaced")
        return Match("found", name = target.name, size = expectedSize, sha256 = digest, file = target)
    }
}
