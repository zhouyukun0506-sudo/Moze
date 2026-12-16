package com.openmausbot.android

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardOpenOption.CREATE_NEW
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.util.UUID

/** File data only. No provider paths, permissions or credential material here. */
internal object WorkspacePublication {
    fun leaf(raw: String): String {
        val name = raw.replace(Regex("""[\p{Cntrl}/\\:]"""), "_").trim().trimStart('.').ifBlank { "file" }
        val ext = name.substringAfterLast('.', "").takeIf { it.isNotEmpty() && it != name && it.length <= 20 }
        val suffix = if (ext == null) "" else ".$ext"
        var stem = name.removeSuffix(suffix).take(220)
        while (stem.toByteArray().size + suffix.toByteArray().size > 210) stem = stem.dropLast(1)
        return stem.trimEnd { it.isHighSurrogate() }.ifEmpty { "file" } + suffix
    }

    private fun info(file: File) =
        Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, NOFOLLOW_LINKS)

    fun save(
        folder: File,
        name: String,
        input: InputStream,
        expectedSize: Long? = null,
        requireNonEmpty: Boolean = false,
        autoRename: Boolean = true,
        validate: (String) -> Boolean = { true },
    ): File? {
        require(name.isNotBlank() && !name.startsWith('.') && '/' !in name && '\\' !in name && '\u0000' !in name)
        val directory = info(folder)
        require(directory.isDirectory && !directory.isSymbolicLink)
        val parent = folder.canonicalFile
        val stage = File(parent, ".moze-" + UUID.randomUUID() + ".part")
        val hash = MessageDigest.getInstance("SHA-256")
        val channel = FileChannel.open(stage.toPath(), CREATE_NEW, WRITE, NOFOLLOW_LINKS)
        try {
            var total = 0L
            channel.use { out ->
                val bytes = ByteArray(256 * 1024)
                while (true) {
                    val n = input.read(bytes)
                    if (n == -1) break
                    if (n <= 0) throw IOException("Invalid read")
                    total += n
                    if (expectedSize != null && total > expectedSize) throw IOException("Source changed")
                    val buffer = ByteBuffer.wrap(bytes, 0, n)
                    while (buffer.hasRemaining()) if (out.write(buffer) <= 0) throw IOException("Short write")
                    hash.update(bytes, 0, n)
                }
                if ((requireNonEmpty && total == 0L) || (expectedSize != null && total != expectedSize) ||
                    out.size() != total) throw IOException("Incomplete file")
                out.force(true)
            }
            val key = hash.digest().joinToString("") { "%02x".format(it) }
            if (!validate(key)) return null
            val current = info(folder)
            require(current.isDirectory && current.fileKey() == directory.fileKey() &&
                folder.canonicalFile == parent && info(stage).isRegularFile)
            val suffix = name.lastIndexOf('.').takeIf { it > 0 }?.let { name.substring(it) }.orEmpty()
            for (index in 0..128) {
                val serial = when (index) {
                    0 -> ""
                    128 -> "-" + UUID.randomUUID()
                    else -> " ($index)"
                }
                val dest = File(parent, name.removeSuffix(suffix) + serial + suffix)
                try {
                    // link(2) publishes a complete inode or fails; never unlink a destination.
                    Files.createLink(dest.toPath(), stage.toPath())
                    return dest
                } catch (exists: FileAlreadyExistsException) {
                    if (!autoRename) throw exists
                }
            }
            throw IOException("Too many files with this name")
        } finally {
            // Cleanup cannot turn an already committed file into a reported failure.
            stage.delete()
        }
    }
}
