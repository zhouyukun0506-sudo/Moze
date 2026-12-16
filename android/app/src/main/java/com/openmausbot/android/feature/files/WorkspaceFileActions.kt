package com.openmausbot.android.feature.files

import java.io.File
import java.io.IOException
import java.nio.channels.Channels
import java.nio.channels.FileChannel
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardOpenOption.READ
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.BasicFileAttributes
import java.util.UUID

/**
 * Only app-private, ordinary files in the selected WorkspaceStore root.
 * A trash entry is .moze-trash/uuid/<original relative path>. This makes
 * recovery independent of a separate manifest or Flutter process lifetime.
 * The native layer supplies both the root and the transcript reference check.
 */
class WorkspaceFileActions(
    private val root: File,
    private val isCurrent: () -> Boolean,
    private val isReferenced: (String) -> Boolean,
) {
    private val base = root.toPath()
    private val bin = base.resolve(".moze-trash")
    // An Android app container may have a trusted OS prefix alias. Pin its
    // resolved location, but reject links at workspaces/ and the active root.
    private val canonicalBase = root.canonicalFile.toPath()

    private fun verifyRoot() {
        check(isCurrent() && base.isAbsolute && base.normalize() == base &&
            root.canonicalFile.toPath() == canonicalBase && Files.isDirectory(base.parent, NOFOLLOW_LINKS) &&
            Files.isDirectory(base, NOFOLLOW_LINKS)) { "workspace_changed" }
    }

    private fun verifyDirectory(path: Path) {
        require(path.isAbsolute && path.startsWith(base) && path.normalize() == path)
        check(path.toFile().canonicalFile.toPath() == canonicalBase.resolve(base.relativize(path)) &&
            Files.isDirectory(path, NOFOLLOW_LINKS))
    }

    private fun visible(path: Path): Boolean =
        path.startsWith(base) && path.normalize() == path &&
            base.relativize(path).none { it.toString().startsWith(".") }

    private fun stat(path: Path): BasicFileAttributes {
        verifyDirectory(path.parent)
        val meta = Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        require(meta.isRegularFile)
        return meta
    }

    private fun original(path: Path): Path {
        require(path.startsWith(bin) && path.normalize() == path)
        val rel = bin.relativize(path)
        require(rel.nameCount in 2..4 && UUID.fromString(rel.first().toString()).toString() == rel.first().toString())
        return base.resolve(rel.subpath(1, rel.nameCount)).also { require(visible(it)) }
    }

    fun snapshot(): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        val trash = mutableListOf<Map<String, Any>>()
        fun scan(directory: Path, depth: Int) {
            verifyDirectory(directory)
            Files.newDirectoryStream(directory).use { stream ->
                for (entry in stream) {
                    if (depth > 0 && Files.isDirectory(entry, NOFOLLOW_LINKS)) {
                        scan(entry, depth - 1)
                    } else if (!entry.fileName.toString().startsWith(".") && Files.isRegularFile(entry, NOFOLLOW_LINKS)) {
                        val target = runCatching { original(entry) }.getOrNull() ?: continue
                        val attrs = stat(entry)
                        trash.add(mapOf(
                            "originKind" to "workspace", "name" to target.fileName.toString(),
                            "path" to entry.toString(), "size" to attrs.size(),
                            "modified" to attrs.lastModifiedTime().toMillis(),
                        ))
                    }
                }
            }
        }
        if (Files.isDirectory(bin, NOFOLLOW_LINKS)) scan(bin, 3)
        verifyRoot()
        mapOf("workspaceRoot" to base.toString(),
            "fileOps" to listOf("copy", "move", "trash", "restore"), "trashedFiles" to trash)
    }

    fun mutate(args: Map<*, *>): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        require(args["workspaceRoot"] == base.toString())
        val op = args["operation"] as String
        require(op in setOf("copy", "move", "trash", "restore"))
        val source = File(args["path"] as String).toPath()
        val restore = if (op == "restore") original(source) else null
        if (restore == null) require(visible(source) && base.relativize(source).nameCount in 1..3)
        val meta = stat(source)
        require((args["expectedSize"] as Number).toLong() == meta.size() &&
            (args["expectedModified"] as Number).toLong() == meta.lastModifiedTime().toMillis())
        val destructive = op != "copy"
        fun verifySource() {
            verifyRoot()
            val current = stat(source)
            check(meta.fileKey() == current.fileKey() && meta.size() == current.size() &&
                meta.lastModifiedTime() == current.lastModifiedTime()) { "file_changed" }
            if (destructive && isReferenced(source.toString())) throw IOException("file_referenced")
        }
        verifySource()
        val destination = when (op) {
            "trash" -> {
                // Never traverse an existing link, even under the private trash directory.
                try { Files.createDirectory(bin) } catch (_: FileAlreadyExistsException) {}
                verifyDirectory(bin)
                val bucket = Files.createDirectory(bin.resolve(UUID.randomUUID().toString()))
                var parent = bucket
                if (source.parent != base) {
                    for (part in base.relativize(source.parent)) {
                        parent = Files.createDirectory(parent.resolve(part))
                    }
                }
                parent
            }
            "restore" -> restore!!.parent
            else -> File(args["directory"] as String).toPath().also {
                require(visible(it) && (it == base || base.relativize(it).nameCount <= 2))
                require(op != "move" || it != source.parent)
            }
        }
        verifyDirectory(destination)
        var pending: Path? = null
        try {
            // Stage independently even for moves. A process kill between
            // publication and source unlink may leave two complete copies,
            // but edits to one can never alter the other.
            val staged = Files.createTempFile(destination, ".moze-copy-", ".tmp")
            pending = staged
            Files.newInputStream(source, READ, NOFOLLOW_LINKS).use { input ->
                FileChannel.open(staged, WRITE, NOFOLLOW_LINKS).use { output ->
                    check(input.copyTo(Channels.newOutputStream(output), 64 * 1024) == meta.size())
                    output.force(true)
                }
            }
            check(stat(staged).size() == meta.size())
            if (destructive) Files.setLastModifiedTime(staged, meta.lastModifiedTime())
            verifySource()
            verifyDirectory(destination)
            val name = source.fileName.toString()
            val split = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
            for (i in 1..10000) {
                val proposal = if (i == 1) name else
                    name.substring(0, split) + " ($i)" + name.substring(split)
                val target = destination.resolve(proposal)
                // link(2) publishes one complete inode or fails; unlike Files.move,
                // a racing creator cannot be overwritten between exists and rename.
                try {
                    Files.createLink(target, staged)
                } catch (_: FileAlreadyExistsException) {
                    continue
                }
                try {
                    verifyDirectory(destination)
                    check(Files.isSameFile(staged, target))
                    verifySource()
                    if (destructive) Files.delete(source)
                } catch (failure: Exception) {
                    // Roll back only our own published link, never a racing
                    // replacement. There is no action after a source unlink
                    // that could fall into this branch.
                    runCatching {
                        verifyDirectory(destination)
                        if (Files.isRegularFile(target, NOFOLLOW_LINKS) && Files.isSameFile(staged, target)) {
                            Files.delete(target)
                        }
                    }
                    throw failure
                }
                if (op == "restore") cleanEmptyParents(source.parent)
                return@synchronized mapOf("path" to target.toString(), "name" to proposal)
            }
            throw IOException("file_conflict")
        } finally {
            pending?.let { Files.deleteIfExists(it) }
            if (op == "trash") cleanEmptyParents(destination)
        }
    }

    private fun cleanEmptyParents(start: Path) {
        var current = start
        while (current != bin && current.startsWith(bin)) {
            val dir = current
            if (runCatching {
                    verifyDirectory(dir)
                    Files.delete(dir) // non-recursive: any retained file stops pruning
                }.isFailure) break
            current = dir.parent
        }
    }

    private companion object {
        val lock = Any() // shared across channel invocations / WorkspaceStore instances
    }
}
