package com.openmausbot.android.feature.flutter

import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.security.MessageDigest

/** The only writable destination is a direct child of this pinned workspace's
 * imports directory. Nothing becomes visible before length, hash and grant checks. */
internal object CompanionInbox {
    const val MAX = 500L * 1024 * 1024
    private const val BUFFER = 64 * 1024
    private const val STALE_AGE_MS = 24L * 60L * 60L * 1000L
    private val stagingLock = Any()
    private val activeStaging = mutableSetOf<File>()
    private val stagingName = Regex("moze-receive-[0-9]{1,24}\\.part")

    private fun createStage(cache: File): File = synchronized(stagingLock) {
        // A killed process may leave a private, unpublished stage. Only sweep
        // this feature's exact stale names, and never follow a link.
        runCatching {
            val cutoff = System.currentTimeMillis() - STALE_AGE_MS
            Files.newDirectoryStream(cache.toPath(), "moze-receive-*.part").use { candidates ->
                for (path in candidates.asSequence().take(128)) {
                    val file = path.toFile()
                    if (file in activeStaging || !stagingName.matches(file.name)) continue
                    val attributes = runCatching {
                        Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java, NOFOLLOW_LINKS)
                    }.getOrNull() ?: continue
                    if (attributes.isRegularFile && attributes.lastModifiedTime().toMillis() < cutoff) {
                        runCatching { Files.deleteIfExists(path) }
                    }
                }
            }
        }
        File.createTempFile("moze-receive-", ".part", cache).also(activeStaging::add)
    }
    data class Saved(val file: File, val size: Long, val sha256: String, val duplicate: Boolean)
    class Invalid : Exception()
    class NoSpace : Exception()

    fun safeName(name: String): Boolean =
        name.isNotBlank() && name == name.trim() && !name.startsWith('.') &&
            name.toByteArray().size <= 220 && name.none {
                it == '/' || it == '\\' || it.isISOControl() ||
                    it in '\u202a'..'\u202e' || it in '\u2066'..'\u2069'
            }

    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

    private fun directory(path: File) {
        if (!Files.isDirectory(path.toPath(), NOFOLLOW_LINKS) || path.canonicalFile != path) throw Invalid()
    }

    private fun digest(file: File, length: Long, checkLive: () -> Unit): String {
        val hash = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(BUFFER)
        var bytes = 0L
        Files.newInputStream(file.toPath(), NOFOLLOW_LINKS).use { stream ->
            while (true) {
                checkLive()
                val count = stream.read(buffer)
                if (count < 0) break
                bytes += count
                if (count == 0 || bytes > length) throw Invalid()
                hash.update(buffer, 0, count)
            }
        }
        if (bytes != length) throw Invalid()
        return hash.digest().hex()
    }

    fun verified(receipt: Saved, workspace: File, checkLive: () -> Unit): Boolean {
        val folder = File(workspace, "imports")
        directory(workspace)
        directory(folder)
        val file = receipt.file
        return file.parentFile == folder && Files.isRegularFile(file.toPath(), NOFOLLOW_LINKS) &&
            file.length() == receipt.size && digest(file, receipt.size, checkLive) == receipt.sha256
    }

    fun save(
        cache: File, workspace: File, name: String, input: InputStream,
        length: Long, expectedSha: String?, checkLive: () -> Unit,
        verifyPeer: () -> Unit, progress: (Long, Long) -> Unit,
    ): Saved {
        if (!safeName(name) || length !in 0L..MAX ||
            (expectedSha != null && !expectedSha.matches(Regex("[A-Fa-f0-9]{64}")))) throw Invalid()
        checkLive()
        directory(workspace)
        directory(cache)
        val tmp = createStage(cache)
        try {
            if (cache.usableSpace < length) throw NoSpace()
            val hash = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(BUFFER)
            var bytes = 0L
            progress(0, length)
            FileOutputStream(tmp).use { out ->
                while (true) {
                    checkLive()
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (count == 0 || bytes + count > length) throw Invalid()
                    out.write(buffer, 0, count)
                    hash.update(buffer, 0, count)
                    bytes += count
                    progress(bytes, length)
                }
                if (bytes != length) throw Invalid()
                out.fd.sync()
            }
            val sha = hash.digest().hex()
            if (expectedSha != null && !sha.equals(expectedSha, ignoreCase = true)) throw Invalid()
            if (digest(tmp, bytes, checkLive) != sha) throw Invalid()
            checkLive()
            verifyPeer()
            checkLive()
            directory(workspace)
            val folder = File(workspace, "imports")
            if (!folder.mkdir()) directory(folder)
            val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
            // Each publish is one atomic, no-clobber operation. Unsupported
            // filesystems fail closed rather than falling back to rename().
            for (index in 0..999) {
                checkLive()
                directory(folder)
                val target = File(folder, if (index == 0) name
                    else name.take(dot) + " ($index)" + name.drop(dot))
                val receipt = Saved(target, bytes, sha, duplicate = false)
                try {
                    Files.createLink(target.toPath(), tmp.toPath())
                    return receipt
                } catch (_: FileAlreadyExistsException) {
                    if (verified(receipt, workspace, checkLive)) return receipt.copy(duplicate = true)
                }
            }
            throw Invalid()
        } finally {
            // Do not turn a committed receipt into a failed/retryable transfer.
            synchronized(stagingLock) {
                runCatching { Files.deleteIfExists(tmp.toPath()) }
                activeStaging.remove(tmp)
            }
        }
    }
}
