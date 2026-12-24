package com.openmausbot.android.feature.files

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.channels.Channels
import java.nio.channels.FileChannel
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption.READ
import java.nio.file.StandardOpenOption.WRITE
import java.security.MessageDigest
import java.nio.file.attribute.BasicFileAttributes
import java.util.Properties
import java.util.UUID

class WorkspaceActionException(val code: String, override val message: String) : Exception(message)

/**
 * Only app-private, ordinary files in the selected WorkspaceStore root.
 * A trash entry is .moze-trash/uuid/<original relative path>. This makes
 * recovery independent of a separate manifest or Flutter process lifetime.
 * The native layer supplies both the root and the transcript reference check.
 *
 * actionId writes persist a pre-execution intent (bound to workspace, operation,
 * source identity and content sha256, requested target and confirmation scope)
 * BEFORE touching user files, then an atomically committed receipt after write.
 * Reconcile without either a matching committed receipt or a matching durable
 * intent never infers completion from same-name/size/mtime candidates alone.
 */
class WorkspaceFileActions(
    private val root: File,
    private val isCurrent: () -> Boolean,
    private val isReferenced: (String) -> Boolean,
    private val beforeReceiptWrite: (() -> Unit)? = null,
) {
    private val base = root.toPath()
    private val bin = base.resolve(".moze-trash")
    private val ledgerDir = base.resolve(".moze-action-receipts")
    private val canonicalBase = root.canonicalFile.toPath()

    private fun verifyRoot() {
        if (!(isCurrent() && base.isAbsolute && base.normalize() == base &&
            root.canonicalFile.toPath() == canonicalBase && Files.isDirectory(base.parent, NOFOLLOW_LINKS) &&
            Files.isDirectory(base, NOFOLLOW_LINKS))) {
            throw WorkspaceActionException("workspace_changed", "工作区已切换，请重新确认文件操作。")
        }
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
            "fileOps" to listOf("copy", "move", "trash", "restore", "actionLedger"),
            "fileActionProtocol" to 1, "trashedFiles" to trash)
    }

    fun mutate(args: Map<*, *>): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        require(args["workspaceRoot"] == base.toString())
        val actionId = parseActionId(args["actionId"])
        val op = args["operation"] as String
        require(op in setOf("copy", "move", "trash", "restore"))
        val source = File(args["path"] as String).toPath().normalize()
        val dirKey = requestedDirKey(op, args)
        val confirmationScope = args["confirmationScope"] as? String ?: ""
        val expectedShaArg = (args["expectedSha256"] as? String).orEmpty().trim().lowercase()

        if (actionId != null) {
            val existing = loadProps(receiptFileName(actionId))
            if (existing != null) {
                if (!receiptMatches(existing, op, source, dirKey, args, confirmationScope, expectedShaArg) ||
                    !receiptOnDisk(existing)) {
                    throw WorkspaceActionException("action_receipt_mismatch", "原动作回执与当前请求绑定或文件状态不一致，需人工核对。")
                }
                return@synchronized receiptResult(existing, deduplicated = true)
            }
            val intent = loadProps(intentFileName(actionId))
            if (intent != null) {
                if (!intentMatches(intent, op, source, dirKey, args, confirmationScope, expectedShaArg)) {
                    throw WorkspaceActionException("action_receipt_mismatch", "动作 ID 绑定的操作、源版本或目标与本次请求不一致，未重试。")
                }
                val rec = reconcile(args)
                if (rec["state"] == "completed" && rec["verified"] == true) {
                    return@synchronized rec
                }
                throw WorkspaceActionException("action_unverified", "存在上次未完成核实的动作凭证，保持待核实且未自动重试。")
            }
        }

        val meta = try {
            stat(source)
        } catch (e: Exception) {
            throw WorkspaceActionException("file_version_conflict", "源文件已移动或不可用，本次未执行。")
        }
        val expectedSize = (args["expectedSize"] as Number).toLong()
        val expectedModified = (args["expectedModified"] as Number).toLong()
        if (expectedSize != meta.size() || expectedModified != meta.lastModifiedTime().toMillis()) {
            throw WorkspaceActionException("file_version_conflict", "文件在确认后已被修改，本次未执行。")
        }
        val sourceSha = sha256File(source)
        if (expectedShaArg.isNotEmpty() && sourceSha != expectedShaArg) {
            throw WorkspaceActionException("file_version_conflict", "文件内容在确认后已变化（内容摘要不一致），本次未执行。")
        }

        if (actionId != null) {
            if (!SHA256_REGEX.matches(expectedShaArg)) {
                throw WorkspaceActionException("file_version_conflict", "缺少确认时的文件内容摘要，未执行。")
            }
            writeIntent(actionId, intentMap(
                actionId, op, source, dirKey, expectedSize, expectedModified,
                sourceSha, confirmationScope, publishedPath = null,
            ))
        }
        val outcome: Map<String, Any>
        try {
            outcome = performMutation(args, op, source, meta, sourceSha) { published ->
                if (actionId != null) {
                    writeIntent(actionId, intentMap(
                        actionId, op, source, dirKey, expectedSize, expectedModified,
                        sourceSha, confirmationScope, publishedPath = published,
                    ))
                }
            }
        } catch (failure: Throwable) {
            if (actionId != null) {
                // Clean failure before publication leaves source intact at the confirmed
                // version/hash and no published target. Only then clear the prepared intent
                // so a user-confirmed fresh retry is not mistaken for a crash.
                val afterIntent = loadProps(intentFileName(actionId))
                val publishedRecorded = afterIntent?.get("publishedPath") as? String
                val publishedGone = publishedRecorded.isNullOrEmpty() ||
                    !Files.exists(File(publishedRecorded).toPath(), NOFOLLOW_LINKS)
                val sourceStillIntact = runCatching {
                    val m = stat(source)
                    m.size() == expectedSize && m.lastModifiedTime().toMillis() == expectedModified &&
                        sha256File(source) == sourceSha
                }.getOrDefault(false)
                if (publishedGone && sourceStillIntact) {
                    removeProps(intentFileName(actionId))
                }
            }
            if (failure is WorkspaceActionException) throw failure
            throw failure
        }
        if (actionId != null) {
            beforeReceiptWrite?.invoke()
            val targetPath = File(outcome["path"] as String).toPath()
            val targetSha = sha256File(targetPath)
            val receipt = receiptMap(
                actionId, op, source.toString(), outcome, targetSha, sourceSha,
                dirKey, expectedSize, expectedModified, confirmationScope,
            )
            writeProps(receiptFileName(actionId), receipt)
            return@synchronized receiptResult(receipt, deduplicated = false)
        }
        return@synchronized outcome
    }

    /** Read-only SHA-256 of a visible workspace file for confirmation-time binding. */
    fun fileSha256(pathString: String): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        val path = File(pathString).toPath().normalize()
        val trashEntry = path.startsWith(bin) && runCatching { original(path) }.isSuccess
        require(visible(path) || trashEntry)
        val meta = stat(path)
        val sha = sha256File(path)
        mapOf("sha256" to sha, "size" to meta.size(), "modified" to meta.lastModifiedTime().toMillis())
    }

    /** Persists a pre-execution intent credential without running the mutation (crash-recovery tests / staged execution). */
    fun prepareIntent(args: Map<*, *>): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        require(args["workspaceRoot"] == base.toString())
        val actionId = parseActionId(args["actionId"])
            ?: throw WorkspaceActionException("invalid_action_id", "缺少动作 ID。")
        val op = args["operation"] as String
        require(op in setOf("copy", "move", "trash", "restore"))
        val source = File(args["path"] as String).toPath().normalize()
        val dirKey = requestedDirKey(op, args)
        val confirmationScope = args["confirmationScope"] as? String ?: ""
        val expectedShaArg = (args["expectedSha256"] as? String).orEmpty().trim().lowercase()
        if (!SHA256_REGEX.matches(expectedShaArg)) {
            throw WorkspaceActionException("file_version_conflict", "缺少确认时的文件内容摘要。")
        }
        val meta = runCatching { stat(source) }.getOrNull()
            ?: throw WorkspaceActionException("file_version_conflict", "源文件不可用。")
        val expectedSize = (args["expectedSize"] as? Number)?.toLong() ?: -1L
        val expectedModified = (args["expectedModified"] as? Number)?.toLong() ?: -1L
        if (meta.size() != expectedSize || meta.lastModifiedTime().toMillis() != expectedModified ||
            sha256File(source) != expectedShaArg) {
            throw WorkspaceActionException("file_version_conflict", "文件版本或内容与确认不一致。")
        }
        val intent = intentMap(actionId, op, source, dirKey, expectedSize, expectedModified,
            expectedShaArg, confirmationScope, null)
        writeIntent(actionId, intent)
        intent
    }

    /** Read-only check plus recovery of a committed result whose bridge receipt was lost. */
    fun reconcile(args: Map<*, *>): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        require(args["workspaceRoot"] == base.toString())
        val actionId = parseActionId(args["actionId"])
            ?: throw WorkspaceActionException("invalid_action_id", "缺少核对动作 ID。")
        val op = args["operation"] as String
        require(op in setOf("copy", "move", "trash", "restore"))
        val source = File(args["path"] as String).toPath().normalize()
        val expectedSize = (args["expectedSize"] as? Number)?.toLong() ?: -1L
        val expectedModified = (args["expectedModified"] as? Number)?.toLong() ?: -1L
        val dirKey = requestedDirKey(op, args)
        val confirmationScope = args["confirmationScope"] as? String ?: ""
        val expectedShaArg = (args["expectedSha256"] as? String).orEmpty().trim().lowercase()

        val existing = loadProps(receiptFileName(actionId))
        if (existing != null) {
            if (receiptMatches(existing, op, source, dirKey, args, confirmationScope, expectedShaArg) &&
                receiptOnDisk(existing)) {
                return@synchronized receiptResult(existing, deduplicated = true)
                    .plus("state" to "completed").plus("verified" to true)
            }
            val reason = if (receiptMatches(existing, op, source, dirKey, args, confirmationScope, expectedShaArg))
                "ledger_state_changed" else "action_binding_mismatch"
            return@synchronized unverifiedResult(actionId, reason)
        }

        val sourceExists = Files.exists(source, NOFOLLOW_LINKS)
        val intent = loadProps(intentFileName(actionId))
        if (intent == null) {
            val candidates = findPostConditionCandidates(op, source, expectedSize, expectedModified, args["directory"] as? String)
            val sourceUnchanged = sourceVersionMatches(source, expectedSize, expectedModified, expectedShaArg)
            if (op != "copy" && sourceExists && sourceUnchanged && candidates.isEmpty()) {
                return@synchronized mapOf("state" to "not_executed", "verified" to true,
                    "actionId" to actionId, "reason" to "source_unchanged")
            }
            // No pre-execution credential exists for this actionId: same-name/size/mtime
            // candidates in the destination prove nothing about action ownership.
            return@synchronized unverifiedResult(actionId, "missing_action_credential")
        }

        if (!intentMatches(intent, op, source, dirKey, args, confirmationScope, expectedShaArg)) {
            return@synchronized unverifiedResult(actionId, "action_binding_mismatch")
        }
        val sourceSha = intent["sourceSha256"] as? String ?: return@synchronized unverifiedResult(actionId, "intent_invalid")
        if (sourceExists) {
            val currentSha = runCatching { sha256File(source) }.getOrNull()
            if (currentSha != sourceSha) return@synchronized unverifiedResult(actionId, "source_content_changed")
        }

        val publishedPath = intent["publishedPath"] as? String
        if (!publishedPath.isNullOrEmpty()) {
            val target = File(publishedPath).toPath().normalize()
            if (publishedTargetAllowed(op, target, dirKey)) {
                val targetOk = targetMatches(target, sourceSha, expectedSize, expectedModified, op)
                val sourceConditionOk = if (op == "copy") sourceExists else !sourceExists
                if (targetOk && sourceConditionOk) {
                    return@synchronized anchorRecoveredReceipt(
                        actionId, op, source, target, sourceSha, dirKey, expectedSize,
                        expectedModified, confirmationScope,
                    )
                }
            }
            return@synchronized unverifiedResult(actionId, "published_target_changed")
        }

        val candidates = findPostConditionCandidates(op, source, expectedSize, expectedModified, args["directory"] as? String)
            .filter { runCatching { sha256File(it) }.getOrNull() == sourceSha }

        if (op != "copy" && sourceExists && candidates.isEmpty() &&
            sourceVersionMatches(source, expectedSize, expectedModified, sourceSha)
        ) {
            return@synchronized mapOf("state" to "not_executed", "verified" to true,
                "actionId" to actionId, "reason" to "source_unchanged_with_intent")
        }
        // A pre-execution intent alone only proves preparation, never our own write.
        // Pre-existing identical destination files must not be claimed as this action.
        return@synchronized unverifiedResult(actionId, "no_committed_write_record")
    }

    private fun anchorRecoveredReceipt(
        actionId: String, op: String, source: Path, target: Path, sourceSha: String,
        dirKey: String, expectedSize: Long, expectedModified: Long, confirmationScope: String,
    ): Map<String, Any> {
        val meta = stat(target)
        val outcome = mapOf<String, Any>(
            "path" to target.toString(), "name" to target.fileName.toString(),
            "size" to meta.size(), "modified" to meta.lastModifiedTime().toMillis(),
        )
        val receipt = receiptMap(actionId, op, source.toString(), outcome, sourceSha, sourceSha,
            dirKey, expectedSize, expectedModified, confirmationScope)
        writeProps(receiptFileName(actionId), receipt)
        return receiptResult(receipt, deduplicated = true)
            .plus("state" to "completed").plus("verified" to true)
            .plus("recoveredWithoutReceipt" to true).plus("credentialSource" to "intent")
    }

    private fun publishedTargetAllowed(op: String, target: Path, dirKey: String): Boolean {
        if (!target.startsWith(base) || target.normalize() != target) return false
        return when (op) {
            "trash" -> target.startsWith(bin)
            "restore" -> visible(target) && target.parent != null
            else -> dirKey.isNotEmpty() && normPath(target.parent?.toString()) == dirKey
        }
    }

    private fun targetMatches(target: Path, sha: String, expectedSize: Long, expectedModified: Long, op: String): Boolean {
        val meta = runCatching { stat(target) }.getOrNull() ?: return false
        if (meta.size() != expectedSize) return false
        if (op != "copy" && meta.lastModifiedTime().toMillis() != expectedModified) return false
        return runCatching { sha256File(target) }.getOrNull() == sha
    }

    private fun sourceVersionMatches(source: Path, expectedSize: Long, expectedModified: Long, expectedSha: String): Boolean {
        val meta = runCatching { stat(source) }.getOrNull() ?: return false
        if (meta.size() != expectedSize || meta.lastModifiedTime().toMillis() != expectedModified) return false
        if (expectedSha.isNotEmpty()) {
            return runCatching { sha256File(source) }.getOrNull() == expectedSha
        }
        return true
    }

    private fun unverifiedResult(actionId: String, reason: String): Map<String, Any> = mapOf(
        "state" to "unverified", "verified" to false, "actionId" to actionId, "reason" to reason,
    )

    /** Atomically creates a brand-new txt/md/csv file (never overwrites) and verifies SHA-256 by disk read-back. */
    fun createText(args: Map<*, *>): Map<String, Any> = synchronized(lock) {
        verifyRoot()
        require(args["workspaceRoot"] == base.toString())
        val actionId = parseActionId(args["actionId"])
        val rawName = args["fileName"] as String
        require(safeExportName(rawName)) { "invalid export file name" }
        val directory = (args["directory"] as? String)?.let { File(it).toPath() } ?: base
        verifyDirectory(directory)
        require(directory == base || base.relativize(directory).nameCount <= 2)
        val text = args["text"] as String
        val bytes = text.toByteArray(Charsets.UTF_8)
        require(bytes.size <= 4 * 1024 * 1024)
        val expectedSha = sha256Hex(bytes)
        if (actionId != null) {
            val existing = loadProps(receiptFileName(actionId))
            if (existing != null) {
                if (existing["operation"] == "createText" &&
                    existing["sha256"] == expectedSha &&
                    (existing["path"] as? String)?.let { normPath(File(it).parentFile?.path) } == normPath(directory.toString()) &&
                    receiptOnDisk(existing)) {
                    return@synchronized receiptResult(existing, deduplicated = true)
                }
                throw WorkspaceActionException("action_receipt_mismatch", "原导出动作回执不一致，未重复写入。")
            }
        }
        val dot = rawName.lastIndexOf('.')
        val stem = rawName.substring(0, dot)
        val ext = rawName.substring(dot)
        var target: Path? = null
        var staged: Path? = null
        try {
            staged = Files.createTempFile(directory, ".moze-write-", ".tmp")
            FileChannel.open(staged, WRITE).use { ch -> ch.write(java.nio.ByteBuffer.wrap(bytes)); ch.force(true) }
            for (i in 1..10000) {
                val proposal = if (i == 1) rawName else "$stem (${i - 1})$ext"
                val candidate = directory.resolve(proposal)
                try {
                    Files.createLink(candidate, staged)
                } catch (_: FileAlreadyExistsException) {
                    continue
                }
                target = candidate
                break
            }
            val outPath = target ?: throw IOException("file_conflict")
            val diskBytes = Files.readAllBytes(outPath)
            if (diskBytes.size != bytes.size || sha256Hex(diskBytes) != expectedSha) {
                throw IOException("readback_mismatch")
            }
            val meta = stat(outPath)
            val receipt = mapOf<String, Any>(
                "actionId" to (actionId ?: "text-${System.nanoTime()}"),
                "operation" to "createText", "sourcePath" to outPath.toString(),
                "workspaceRoot" to base.toString(),
                "targetDirKey" to normPath(directory.toString()),
                "path" to outPath.toString(), "name" to outPath.fileName.toString(),
                "size" to meta.size(), "modified" to meta.lastModifiedTime().toMillis(),
                "expectedSize" to meta.size(), "expectedModified" to meta.lastModifiedTime().toMillis(),
                "sha256" to expectedSha, "committedAtMs" to System.currentTimeMillis(), "executionCount" to 1L,
            )
            if (actionId != null) writeProps(receiptFileName(actionId), receipt)
            return@synchronized receiptResult(receipt, deduplicated = false).plus("sha256" to expectedSha)
        } finally {
            staged?.let { Files.deleteIfExists(it) }
        }
    }

    private fun safeExportName(name: String): Boolean {
        if (name.isBlank() || name.startsWith(".") || name.length > 120 ||
            name.any { it.code < 32 || it in charArrayOf('/', '\\', ':') }) return false
        val ext = name.substringAfterLast('.', "").lowercase()
        return ext in setOf("txt", "md", "csv")
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun sha256File(path: Path): String {
        val digest = MessageDigest.getInstance("SHA-256")
        Files.newInputStream(path, READ, NOFOLLOW_LINKS).use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                if (n > 0) digest.update(buffer, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    private fun performMutation(
        args: Map<*, *>, op: String, source: Path, meta: BasicFileAttributes,
        sourceSha: String, onPublished: (String) -> Unit,
    ): Map<String, Any> {
        val restore = if (op == "restore") original(source) else null
        if (restore == null) require(visible(source) && base.relativize(source).nameCount in 1..3)
        val destructive = op != "copy"
        fun verifySource() {
            verifyRoot()
            val current = stat(source)
            check(meta.fileKey() == current.fileKey() && meta.size() == current.size() &&
                meta.lastModifiedTime() == current.lastModifiedTime()) { "file_changed" }
            if (destructive && isReferenced(source.toString())) throw IOException("file_referenced")
        }
        fun verifySourceContent() {
            check(sha256File(source) == sourceSha) { "source_content_changed" }
        }
        verifySource()
        verifySourceContent()
        val destination = when (op) {
            "trash" -> {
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
            val staged = Files.createTempFile(destination, ".moze-copy-", ".tmp")
            pending = staged
            Files.newInputStream(source, READ, NOFOLLOW_LINKS).use { input ->
                FileChannel.open(staged, WRITE, NOFOLLOW_LINKS).use { output ->
                    check(input.copyTo(Channels.newOutputStream(output), 64 * 1024) == meta.size())
                    output.force(true)
                }
            }
            check(stat(staged).size() == meta.size() && sha256File(staged) == sourceSha)
            if (destructive) Files.setLastModifiedTime(staged, meta.lastModifiedTime())
            verifySource()
            verifyDirectory(destination)
            val name = source.fileName.toString()
            val split = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
            for (i in 1..10000) {
                val proposal = if (i == 1) name else
                    name.substring(0, split) + " ($i)" + name.substring(split)
                val target = destination.resolve(proposal)
                try {
                    Files.createLink(target, staged)
                } catch (_: FileAlreadyExistsException) {
                    continue
                }
                try {
                    verifyDirectory(destination)
                    check(Files.isSameFile(staged, target))
                    verifySource()
                    verifySourceContent()
                    onPublished(target.toString())
                    if (destructive) Files.delete(source)
                } catch (failure: Exception) {
                    runCatching {
                        verifyDirectory(destination)
                        if (Files.isRegularFile(target, NOFOLLOW_LINKS) && Files.isSameFile(staged, target)) {
                            Files.delete(target)
                        }
                    }
                    throw failure
                }
                if (op == "restore") cleanEmptyParents(source.parent)
                val outMeta = stat(target)
                return mapOf("path" to target.toString(), "name" to proposal,
                    "size" to outMeta.size(), "modified" to outMeta.lastModifiedTime().toMillis())
            }
            throw IOException("file_conflict")
        } finally {
            pending?.let { Files.deleteIfExists(it) }
            if (op == "trash") cleanEmptyParents(destination)
        }
    }

    private fun parseActionId(raw: Any?): String? {
        if (raw == null) return null
        if (raw !is String || !Regex("^[A-Za-z0-9_-]{1,80}$").matches(raw)) {
            throw WorkspaceActionException("invalid_action_id", "动作 ID 格式无效。")
        }
        return raw
    }

    private fun normPath(raw: String?): String {
        if (raw.isNullOrEmpty()) return ""
        return runCatching { File(raw).canonicalPath }
            .getOrDefault(File(raw).path.let { File(it).toPath().normalize().toString() })
    }

    private fun requestedDirKey(op: String, args: Map<*, *>): String =
        if (op == "trash" || op == "restore") "" else normPath(args["directory"] as? String)

    private fun intentFileName(actionId: String) = "$actionId.intent.properties"
    private fun receiptFileName(actionId: String) = "$actionId.properties"

    private fun propsFile(name: String, createDir: Boolean): Path {
        if (createDir) {
            try { Files.createDirectory(ledgerDir) } catch (_: FileAlreadyExistsException) {}
            verifyDirectory(ledgerDir)
        } else if (!Files.isDirectory(ledgerDir, NOFOLLOW_LINKS)) {
            return ledgerDir.resolve(name)
        }
        return ledgerDir.resolve(name)
    }

    private fun writeProps(name: String, values: Map<String, Any>) {
        verifyRoot()
        val target = propsFile(name, createDir = true)
        verifyDirectory(ledgerDir)
        val props = Properties()
        for ((k, v) in values) props.setProperty(k, v.toString())
        val bytes = ByteArrayOutputStream().also { props.store(it, null) }.toByteArray()
        val tmp = Files.createTempFile(ledgerDir, ".rcpt-", ".tmp")
        try {
            Files.write(tmp, bytes)
            FileChannel.open(tmp, WRITE).use { it.force(true) }
            try {
                Files.move(tmp, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING)
            }
        } finally {
            Files.deleteIfExists(tmp)
        }
    }

    private fun removeProps(name: String) {
        val file = ledgerDir.resolve(name)
        if (Files.exists(file, NOFOLLOW_LINKS)) {
            verifyDirectory(ledgerDir)
            Files.deleteIfExists(file)
        }
    }

    private fun loadProps(name: String): Map<String, Any>? {
        val file = ledgerDir.resolve(name)
        if (!Files.isRegularFile(file, NOFOLLOW_LINKS)) return null
        verifyDirectory(ledgerDir)
        return try {
            val props = Properties()
            props.load(ByteArrayInputStream(Files.readAllBytes(file)))
            val out = HashMap<String, Any>()
            for (key in props.stringPropertyNames()) {
                val value = props.getProperty(key)
                if (key in numericKeys) {
                    out[key] = value.toLong()
                } else {
                    out[key] = value
                }
            }
            if (out["actionId"] == name.substringBefore('.')) out else null
        } catch (_: Throwable) {
            null
        }
    }

    private fun writeIntent(actionId: String, intent: Map<String, Any>) =
        writeProps(intentFileName(actionId), intent)

    private fun intentMap(
        actionId: String, op: String, source: Path, dirKey: String,
        expectedSize: Long, expectedModified: Long, sourceSha: String,
        confirmationScope: String, publishedPath: String?,
    ): Map<String, Any> {
        val map = mutableMapOf<String, Any>(
            "actionId" to actionId, "recordType" to "intent",
            "operation" to op, "workspaceRoot" to normPath(base.toString()),
            "sourcePath" to normPath(source.toString()),
            "targetDirKey" to dirKey,
            "expectedSize" to expectedSize, "expectedModified" to expectedModified,
            "sourceSha256" to sourceSha, "confirmationScope" to confirmationScope,
            "createdAtMs" to System.currentTimeMillis(),
        )
        if (!publishedPath.isNullOrEmpty()) map["publishedPath"] = publishedPath
        return map
    }

    private fun receiptMap(
        actionId: String, op: String, sourcePath: String, outcome: Map<String, Any>,
        targetSha: String, sourceSha: String, dirKey: String,
        expectedSize: Long, expectedModified: Long, confirmationScope: String,
    ): Map<String, Any> =
        mapOf(
            "actionId" to actionId, "recordType" to "receipt",
            "operation" to op, "workspaceRoot" to normPath(base.toString()),
            "sourcePath" to normPath(sourcePath), "targetDirKey" to dirKey,
            "path" to outcome["path"] as String, "name" to outcome["name"] as String,
            "size" to (outcome["size"] as Number).toLong(),
            "modified" to (outcome["modified"] as Number).toLong(),
            "expectedSize" to expectedSize, "expectedModified" to expectedModified,
            "sha256" to targetSha, "sourceSha256" to sourceSha,
            "confirmationScope" to confirmationScope,
            "committedAtMs" to System.currentTimeMillis(), "executionCount" to 1L,
        )

    private fun numValue(v: Any?): Long? = (v as? Number)?.toLong()

    private fun intentMatches(
        intent: Map<String, Any>, op: String, source: Path, dirKey: String,
        args: Map<*, *>, confirmationScope: String, expectedShaArg: String,
    ): Boolean {
        val reqSize = (args["expectedSize"] as? Number)?.toLong() ?: -1L
        val reqMod = (args["expectedModified"] as? Number)?.toLong() ?: -1L
        if (intent["recordType"] != "intent" || intent["operation"] != op) return false
        if (normPath(intent["workspaceRoot"] as? String) != normPath(base.toString())) return false
        if (normPath(intent["sourcePath"] as? String) != normPath(source.toString())) return false
        if ((intent["targetDirKey"] as? String ?: "") != dirKey) return false
        if (numValue(intent["expectedSize"]) != reqSize || numValue(intent["expectedModified"]) != reqMod) return false
        if ((intent["confirmationScope"] as? String ?: "") != confirmationScope) return false
        if (expectedShaArg.isNotEmpty() && (intent["sourceSha256"] as? String) != expectedShaArg) return false
        return true
    }

    private fun receiptMatches(
        receipt: Map<String, Any>, op: String, source: Path, dirKey: String,
        args: Map<*, *>, confirmationScope: String, expectedShaArg: String,
    ): Boolean {
        val reqSize = (args["expectedSize"] as? Number)?.toLong() ?: -1L
        val reqMod = (args["expectedModified"] as? Number)?.toLong() ?: -1L
        if (receipt["operation"] != op) return false
        val receiptWs = receipt["workspaceRoot"] as? String ?: return false
        if (normPath(receiptWs) != normPath(base.toString())) return false
        if (normPath(receipt["sourcePath"] as? String) != normPath(source.toString())) return false
        val storedDir = (receipt["targetDirKey"] as? String)
            ?: (receipt["path"] as? String)?.let { File(it).parentFile?.path }?.let { normPath(it) }.orEmpty()
        if (normPath(storedDir) != normPath(dirKey)) return false
        if (reqSize >= 0 && numValue(receipt["expectedSize"]) != reqSize) return false
        if (reqMod >= 0 && numValue(receipt["expectedModified"]) != reqMod) return false
        if (receipt["expectedSize"] != null && reqSize < 0) return false
        if ((receipt["confirmationScope"] as? String ?: "") != confirmationScope) return false
        if (expectedShaArg.isNotEmpty() && (receipt["sha256"] as? String) != expectedShaArg) return false
        return true
    }

    private fun receiptResult(receipt: Map<String, Any>, deduplicated: Boolean): Map<String, Any> {
        val out = mutableMapOf<String, Any>(
            "path" to (receipt["path"] as String),
            "name" to (receipt["name"] as String),
            "size" to (receipt["size"] as Number).toLong(),
            "modified" to (receipt["modified"] as Number).toLong(),
            "actionId" to (receipt["actionId"] as String),
            "executionCount" to ((receipt["executionCount"] as? Number)?.toLong() ?: 1L),
            "deduplicated" to deduplicated,
            "verified" to true,
        )
        (receipt["sha256"] as? String)?.let { out["sha256"] = it }
        return out
    }

    private fun receiptOnDisk(receipt: Map<String, Any>): Boolean {
        val resultPath = receipt["path"] as? String ?: return false
        val op = receipt["operation"] as? String ?: return false
        val target = File(resultPath).toPath()
        if (!target.startsWith(base) || target.normalize() != target) return false
        val meta = runCatching { stat(target) }.getOrNull() ?: return false
        if (meta.size() != (receipt["size"] as? Number)?.toLong() ||
            meta.lastModifiedTime().toMillis() != (receipt["modified"] as? Number)?.toLong()) return false
        if (op != "copy" && op != "createText" &&
            Files.exists(File(receipt["sourcePath"] as String).toPath(), NOFOLLOW_LINKS)) return false
        val sha = receipt["sha256"] as? String
        if (sha != null) {
            val actualSha = runCatching { sha256File(target) }.getOrNull() ?: return false
            if (actualSha != sha) return false
        }
        return true
    }

    private fun findPostConditionCandidates(
        op: String, source: Path, expectedSize: Long, expectedModified: Long, directory: String?,
    ): List<Path> {
        if (op == "copy" || expectedSize < 0) return emptyList()
        val name = source.fileName.toString()
        val split = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        val stem = name.substring(0, split)
        val ext = name.substring(split)
        val nameRegex = Regex("^" + Regex.escape(stem) + " \\((\\d+)\\)" + Regex.escape(ext) + "$")
        fun nameMatches(candidate: String) = candidate == name || nameRegex.matches(candidate)
        val found = mutableListOf<Path>()
        if (op == "trash") {
            if (!Files.isDirectory(bin, NOFOLLOW_LINKS)) return emptyList()
            verifyDirectory(bin)
            Files.newDirectoryStream(bin).use { buckets ->
                for (bucket in buckets) {
                    if (!Files.isDirectory(bucket, NOFOLLOW_LINKS)) continue
                    Files.walk(bucket, 4).use { paths ->
                        paths.filter { Files.isRegularFile(it, NOFOLLOW_LINKS) }.forEach { p ->
                            val fn = p.fileName.toString()
                            if (nameMatches(fn)) {
                                val m = runCatching { stat(p) }.getOrNull()
                                if (m != null && m.size() == expectedSize && m.lastModifiedTime().toMillis() == expectedModified) {
                                    found.add(p)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            if (directory == null) return emptyList()
            val dir = File(directory).toPath()
            runCatching { verifyDirectory(dir) }.getOrElse { return emptyList() }
            Files.newDirectoryStream(dir).use { children ->
                for (child in children) {
                    if (!Files.isRegularFile(child, NOFOLLOW_LINKS)) continue
                    if (!nameMatches(child.fileName.toString())) continue
                    val m = runCatching { stat(child) }.getOrNull() ?: continue
                    if (m.size() == expectedSize && m.lastModifiedTime().toMillis() == expectedModified) {
                        found.add(child)
                    }
                }
            }
        }
        return found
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
        val numericKeys = setOf("size", "modified", "committedAtMs", "executionCount", "expectedSize", "expectedModified")
        val SHA256_REGEX = Regex("^[0-9a-f]{64}$")
    }
}
