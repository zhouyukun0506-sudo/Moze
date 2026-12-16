package com.openmausbot.android.feature.flutter

import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.BasicFileAttributes
import java.nio.file.attribute.FileTime
import java.util.Base64
import java.util.UUID

/**
 * Phone-side capabilities. The peer never specifies a path, a workspace ID or
 * even a parent name. Only this activity's recent listing can grant a handle.
 * Directory depth matches SurfacesApi.files; no bot-data, hidden or trash roots.
 */
internal class PhoneRelayFileGrants(
    private val singleLink: (File) -> Boolean,
    private val pin: (File, Any, Boolean) -> Pinned,
    private val now: () -> Long = System::nanoTime,
) {
    class Pinned(val file: File, private val release: () -> Unit) : Closeable {
        override fun close() = release()
    }
    private data class Node(
        val file: File, val key: Any, val directory: Boolean, val size: Long, val modified: FileTime?,
    )
    private data class Grant(val peer: String, val epoch: Long, val chain: List<Node>, val issued: Long)
    private val grants = linkedMapOf<String, Grant>()

    @Synchronized fun reset() = grants.clear()

    @Synchronized private fun lookup(id: Any?, peer: String, epoch: Long, directory: Boolean): Grant {
        val grant = requireNotNull(grants[id as? String ?: error("invalid_handle")])
        check(grant.peer == peer && grant.epoch == epoch && grant.chain.last().directory == directory)
        check(now() - grant.issued in 0L until TTL_NS)
        return grant
    }

    // Local display only. A missing label never authorizes a fallback to the root.
    fun label(peer: String, epoch: Long, kind: String, body: Map<*, *>): String? {
        if (kind !in setOf("file.read", "file.list", "file.write")) return null
        val directory = kind != "file.read"
        if (directory && !body.containsKey("folderId")) return null
        return runCatching {
            lookup(body[if (directory) "folderId" else "fileId"], peer, epoch, directory)
                .chain.drop(1).joinToString(" › ") { it.file.name }
        }.getOrNull()
    }

    private fun node(file: File): Node {
        require(file.isAbsolute && file.canonicalFile == file)
        val attr = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        val key = requireNotNull(attr.fileKey())
        if (attr.isDirectory) return Node(file, key, true, 0, null)
        require(attr.isRegularFile && attr.size() in 0L..MAX_FILE.toLong() && singleLink(file))
        return Node(file, key, false, attr.size(), attr.lastModifiedTime())
    }

    fun execute(
        peer: String, epoch: Long, root: File, cache: File, kind: String, body: Map<*, *>,
        checkLive: () -> Unit,
    ): Map<String, Any?> {
        require(epoch >= 0 && peer.matches(Regex("[a-zA-Z0-9_-]{1,128}")))
        val allowed = when (kind) {
            "file.list" -> setOf("folderId")
            "file.read" -> setOf("fileId")
            "file.write" -> setOf("folderId", "name", "data")
            else -> error("invalid_operation")
        }
        require(body.keys.all { it in allowed })
        checkLive()
        val base = node(root)
        check(base.directory)
        val grant = when {
            kind == "file.read" -> lookup(body["fileId"], peer, epoch, false)
            body.containsKey("folderId") -> lookup(body["folderId"], peer, epoch, true)
            else -> Grant(peer, epoch, listOf(base), now())
        }
        fun verify() {
            checkLive()
            check(now() - grant.issued in 0L until TTL_NS && grant.chain.first() == base)
            check(grant.chain.all { node(it.file) == it })
        }
        verify()
        val target = grant.chain.last()
        return pin(target.file, target.key, target.directory).use { pinned ->
            verify()
            when (kind) {
                "file.list" -> list(grant, pinned.file, ::verify)
                "file.read" -> {
                    val bytes = readExactly(pinned.file, target.size.toInt())
                    verify()
                    mapOf("name" to target.file.name, "data" to Base64.getEncoder().encodeToString(bytes))
                }
                else -> publish(cache, pinned.file, body, ::verify)
            }
        }
    }

    private fun list(parent: Grant, pinned: File, verify: () -> Unit): Map<String, Any?> {
        val entries = mutableListOf<Node>()
        var scanned = 0
        var truncated = false
        Files.newDirectoryStream(pinned.toPath()).use { stream ->
            for (path in stream) {
                if (++scanned > 2048) { truncated = true; break }
                val name = path.fileName.toString()
                if (!safeName(name)) continue
                val file = File(parent.chain.last().file, name)
                val item = runCatching { node(file) }.getOrNull()
                if (item == null) { truncated = true; continue }
                if (item.directory && parent.chain.size >= 3) { truncated = true; continue }
                if (entries.size >= 128) { truncated = true; break }
                entries.add(item)
            }
        }
        verify()
        val issued = now()
        val items = entries.sortedWith(compareByDescending<Node> { it.directory }.thenBy { it.file.name })
            .map { item ->
                val id = UUID.randomUUID().toString()
                synchronized(this) {
                    while (grants.size >= 512) grants.remove(grants.keys.first())
                    grants[id] = Grant(parent.peer, parent.epoch, parent.chain + item, issued)
                }
                buildMap<String, Any> {
                    put("id", id)
                    put("name", item.file.name)
                    put("directory", item.directory)
                    if (!item.directory) put("size", item.size)
                }
            }
        verify()
        return if (truncated) mapOf("items" to items, "truncated" to true) else mapOf("items" to items)
    }

    // Stage under the private cache (not inside a peer-selected directory), fsync
    // and compare all bytes before one link(2). No overwrite or rename fallback.
    private fun publish(cache: File, folder: File, body: Map<*, *>, verify: () -> Unit): Map<String, Any?> {
        val name = body["name"] as String
        require(safeName(name))
        val encoded = body["data"] as String
        require(encoded.length <= ((MAX_FILE + 2) / 3) * 4 && encoded.length % 4 == 0)
        val bytes = Base64.getDecoder().decode(encoded)
        require(bytes.size <= MAX_FILE && Base64.getEncoder().encodeToString(bytes) == encoded)
        require(cache.canonicalFile == cache && Files.isDirectory(cache.toPath(), NOFOLLOW_LINKS))
        verify()
        val temp = Files.createTempFile(cache.toPath(), ".moze-phone-", ".part")
        try {
            FileChannel.open(temp, WRITE, NOFOLLOW_LINKS).use { channel ->
                val buffer = ByteBuffer.wrap(bytes)
                while (buffer.hasRemaining()) check(channel.write(buffer) > 0)
                channel.force(true)
            }
            check(bytes.contentEquals(readExactly(temp.toFile(), bytes.size)))
            val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
            for (i in 1..1000) {
                val proposal = if (i == 1) name else uniqueName(name, dot, i)
                val target = File(folder, proposal).toPath()
                verify()
                try {
                    Files.createLink(target, temp)
                } catch (_: FileAlreadyExistsException) {
                    continue
                }
                try {
                    verify()
                    check(Files.isRegularFile(target, NOFOLLOW_LINKS) && Files.isSameFile(target, temp))
                } catch (failure: Exception) {
                    runCatching {
                        if (Files.isRegularFile(target, NOFOLLOW_LINKS) && Files.isSameFile(target, temp)) {
                            Files.delete(target)
                        }
                    }
                    throw failure
                }
                return mapOf("saved" to true, "name" to proposal)
            }
            error("file_conflict")
        } finally {
            runCatching { Files.deleteIfExists(temp) }
        }
    }

    companion object {
        private const val MAX_FILE = 256 * 1024
        private const val TTL_NS = 300_000_000_000L
        private val forbidden = Regex("""[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]""")
        private fun safeName(name: String) =
            name.length in 1..180 && CompanionInbox.safeName(name) && name.toByteArray().decodeToString() == name &&
                !forbidden.containsMatchIn(name)

        private fun uniqueName(name: String, dot: Int, index: Int): String {
            // Truncate the basename by Unicode code point, never a single surrogate.
            val suffix = " ($index)" + name.drop(dot)
            var stem = name.take(dot)
            while (stem.isNotEmpty()) {
                if (safeName(stem + suffix)) return stem + suffix
                stem = stem.substring(0, stem.offsetByCodePoints(stem.length, -1))
            }
            error("file_conflict")
        }

        fun checkedText(value: Any?): String {
            val text = value as String
            require(text.isNotEmpty() && text.length <= 16384 && '\u0000' !in text)
            val utf8 = text.toByteArray()
            require(utf8.size <= 16384 && utf8.decodeToString() == text)
            return text
        }

        private fun readExactly(file: File, size: Int): ByteArray {
            val bytes = ByteArray(size)
            Files.newInputStream(file.toPath()).use { input ->
                var offset = 0
                while (offset < size) {
                    val count = input.read(bytes, offset, size - offset)
                    check(count > 0)
                    offset += count
                }
                check(input.read() == -1)
            }
            return bytes
        }
    }
}
