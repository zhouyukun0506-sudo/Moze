package com.openmausbot.android.feature.flutter

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.system.ErrnoException
import android.system.OsConstants
import androidx.core.content.FileProvider
import com.openmausbot.android.RemoteComputerFailure
import com.openmausbot.android.RemoteComputerLink
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.util.UUID

/**
 * Native bridge helpers for Moze 0.6.0 / 0.6.1:
 * - F4 editable documents (atomic JSON store with optimistic revision & safe export)
 * - F5 bidirectional continuation handoff proxy (read-only verify, revoke, inbox)
 * - D11/601 safe allowlisted cache preview/clear & workspace-scoped storage summary
 */
object MozeV060Bridge {
    private val safeScope = Regex("^(local|mac:[A-Za-z0-9_-]{1,80})$")
    private val safeId = Regex("^[A-Za-z0-9_.:-]{8,96}$")
    private val docWriteLock = Any()
    private val exportWriteLock = Any()
    private val cacheLock = Any()

    // Single allowlist shared by preview, stats, and clear execution.
    // All other directories under context.cacheDir (tmp, npm, v8-compile-cache,
    // diagnostics, backups, camera, captures, board-previews, exports, *.part)
    // are strictly skipped and never deleted.
    private const val REBUILDABLE_CACHE_SUBDIR = "moze_rebuildable_cache"
    private const val ACTIVE_WRITE_GRACE_MS = 5_000L

    private fun isActiveTempName(name: String): Boolean {
        val low = name.lowercase()
        return low.endsWith(".part") || low.endsWith(".tmp") || low.endsWith(".lock")
    }

    private fun scopeDigest(workspace: String): String {
        val clean = workspace.trim().ifEmpty { "local" }
        require(safeScope.matches(clean)) { "Invalid workspace scope" }
        return MessageDigest.getInstance("SHA-256")
            .digest(clean.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
            .take(24)
    }

    private fun docsDir(context: Context): File = File(context.filesDir, "moze_docs")

    private fun docsFile(context: Context, workspace: String): File {
        val dir = docsDir(context)
        dir.mkdirs()
        return File(dir, "${scopeDigest(workspace)}.json")
    }

    private fun handoffStoreFile(context: Context, workspace: String): File {
        val dir = File(context.filesDir, "moze_handoffs")
        dir.mkdirs()
        return File(dir, "${scopeDigest(workspace)}.json")
    }

    private fun isSymlink(path: Path): Boolean = Files.isSymbolicLink(path)

    private fun realPathOrNull(file: File): Path? = runCatching {
        if (!file.exists()) return@runCatching null
        val p = file.toPath()
        if (isSymlink(p)) return@runCatching null
        p.toRealPath(LinkOption.NOFOLLOW_LINKS)
    }.getOrNull()

    // ------------------------------------------------------------------ F4 docs

    fun readEditableDocs(context: Context, workspace: String): Map<String, Any?> {
        val file = docsFile(context, workspace)
        if (!file.exists()) {
            return mapOf("schemaVersion" to 1, "revision" to 0L, "docs" to emptyList<Any>())
        }
        val text = runCatching { file.readText(Charsets.UTF_8) }.getOrNull()
            ?: return mapOf("schemaVersion" to 1, "revision" to 0L, "docs" to emptyList<Any>(), "status" to "unreadable")
        val json = runCatching { JSONObject(text) }.getOrNull()
            ?: return mapOf("schemaVersion" to 1, "revision" to 0L, "docs" to emptyList<Any>(), "status" to "unreadable")
        val docs = jsonArrayToList(json.optJSONArray("docs") ?: JSONArray())
        return mapOf(
            "schemaVersion" to json.optInt("schemaVersion", 1),
            "revision" to json.optLong("revision", 0L),
            "docs" to docs,
        )
    }

    fun writeEditableDocs(
        context: Context,
        workspace: String,
        expectedRevision: Long,
        payloadJson: String,
    ): Map<String, Any?> = synchronized(docWriteLock) {
        val file = docsFile(context, workspace)
        val currentRev = if (file.exists()) {
            runCatching { JSONObject(file.readText(Charsets.UTF_8)).optLong("revision", 0L) }.getOrDefault(0L)
        } else 0L
        if (expectedRevision != currentRev) {
            return@synchronized mapOf(
                "ok" to false,
                "status" to "revision_conflict",
                "diskState" to readEditableDocs(context, workspace),
            )
        }
        val parsed = runCatching { JSONObject(payloadJson) }.getOrNull()
            ?: throw IllegalArgumentException("Invalid document store JSON")
        val nextRevision = currentRev + 1L
        parsed.put("schemaVersion", 1)
        parsed.put("revision", nextRevision)
        val bytes = parsed.toString().toByteArray(Charsets.UTF_8)
        val tmp = File(file.parentFile, ".${file.name}.${UUID.randomUUID()}.tmp")
        try {
            FileOutputStream(tmp).use { out ->
                out.write(bytes)
                out.flush()
                out.fd.sync()
            }
            if (!tmp.renameTo(file)) {
                tmp.copyTo(file, overwrite = true)
                tmp.delete()
            }
        } catch (t: Throwable) {
            runCatching { tmp.delete() }
            if (isDiskFull(t)) {
                return@synchronized mapOf("ok" to false, "status" to "disk_full", "error" to "disk_full")
            }
            throw t
        }
        mapOf("ok" to true, "status" to "saved", "revision" to nextRevision)
    }

    fun exportEditableDocument(
        activity: Activity,
        title: String,
        format: String,
        content: String,
        suggestedFileName: String,
        allowOverwrite: Boolean,
        openAfterExport: Boolean,
    ): Map<String, Any?> = synchronized(exportWriteLock) {
        val ext = if (format == "txt") "txt" else "md"
        val sanitized = sanitizeExportName(suggestedFileName.ifBlank { title.ifBlank { "document" } }, ext)
        val dir = File(activity.filesDir, "exports/moze_docs")
        dir.mkdirs()
        val target = File(dir, sanitized)
        val targetPath = target.toPath()
        if (Files.exists(targetPath, LinkOption.NOFOLLOW_LINKS) && !allowOverwrite) {
            val alt = nextAvailableName(dir, sanitized)
            return@synchronized mapOf(
                "ok" to false,
                "status" to "file_exists",
                "fileName" to sanitized,
                "suggestedAlternative" to alt,
            )
        }
        val bytes = content.toByteArray(Charsets.UTF_8)
        if (!allowOverwrite) {
            // Atomically reserve the target path to prevent TOCTOU overwrite.
            try {
                Files.createFile(targetPath)
            } catch (_: java.nio.file.FileAlreadyExistsException) {
                val alt = nextAvailableName(dir, sanitized)
                return@synchronized mapOf(
                    "ok" to false,
                    "status" to "file_exists",
                    "fileName" to sanitized,
                    "suggestedAlternative" to alt,
                )
            } catch (t: Throwable) {
                if (isDiskFull(t)) {
                    return@synchronized mapOf("ok" to false, "status" to "disk_full", "error" to "disk_full")
                }
                throw t
            }
        }
        val tmp = File(dir, ".${target.name}.${UUID.randomUUID()}.tmp")
        try {
            FileOutputStream(tmp).use { out ->
                out.write(bytes)
                out.flush()
                out.fd.sync()
            }
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
        } catch (t: Throwable) {
            runCatching { tmp.delete() }
            if (!allowOverwrite) runCatching { Files.deleteIfExists(targetPath) }
            if (isDiskFull(t)) {
                return@synchronized mapOf("ok" to false, "status" to "disk_full", "error" to "disk_full")
            }
            throw t
        }
        if (openAfterExport) {
            runCatching {
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", target)
                val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, if (ext == "txt") "text/plain" else "text/markdown")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                activity.startActivity(Intent.createChooser(viewIntent, title.ifBlank { target.name }))
            }
        }
        mapOf(
            "ok" to true,
            "status" to "exported",
            "fileName" to target.name,
            "bytes" to bytes.size,
        )
    }

    // -------------------------------------------------------------- F5 handoff

    private const val HANDOFF_PREFS = "moze_handoff_grants"

    fun isComputerContinuationHandoffEnabled(context: Context, deviceId: String): Boolean {
        val clean = deviceId.trim()
        if (clean.isEmpty()) return false
        return context.getSharedPreferences(HANDOFF_PREFS, Context.MODE_PRIVATE)
            .getBoolean("allow_$clean", false)
    }

    fun setComputerContinuationHandoffEnabled(
        context: Context,
        deviceId: String,
        allowed: Boolean,
    ): Map<String, Any?> {
        val clean = deviceId.trim()
        require(safeId.matches(clean)) { "Invalid deviceId" }
        context.getSharedPreferences(HANDOFF_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean("allow_$clean", allowed)
            .apply()
        return mapOf("id" to clean, "continuationHandoffAccess" to allowed)
    }

    fun offerContinuationHandoff(context: Context, args: Map<*, *>): Map<String, Any?> {
        val deviceId = (args["deviceId"] as? String)?.trim().orEmpty()
        val workspace = ((args["workspaceScope"] as? String) ?: (args["workspace"] as? String))?.trim().orEmpty().ifEmpty { "local" }
        if (!isComputerContinuationHandoffEnabled(context, deviceId)) {
            throw RemoteComputerFailure("handoff_revoked", "Continuation handoff is turned off for this Mac.")
        }
        val payload = JSONObject(mapToJson(args))
        if (deviceId.isNotEmpty() && RemoteComputerLink.isComputerPaired(context, deviceId)) {
            val reply = RemoteComputerLink.continuationHandoffJson(
                context,
                deviceId,
                "POST",
                "/api/companion/handoff/offer",
                payload,
                12_000,
            )
            val item = reply.optJSONObject("handoff") ?: payload
            upsertLocalHandoff(context, workspace, item)
            return jsonObjectToMap(reply)
        }
        throw RemoteComputerFailure("offline", "Target Mac is not paired or unreachable.")
    }

    fun listContinuationHandoffs(context: Context, args: Map<*, *>): Map<String, Any?> {
        val workspace = ((args["workspaceScope"] as? String) ?: (args["workspace"] as? String))?.trim().orEmpty().ifEmpty { "local" }
        val deviceId = (args["deviceId"] as? String)?.trim().orEmpty()
        val merged = LinkedHashMap<String, JSONObject>()
        for (local in readLocalHandoffs(context, workspace)) {
            val id = local.optString("handoffId")
            if (id.isNotEmpty()) merged[id] = local
        }
        if (deviceId.isNotEmpty() &&
            RemoteComputerLink.isComputerPaired(context, deviceId) &&
            isComputerContinuationHandoffEnabled(context, deviceId)
        ) {
            val remote = runCatching {
                RemoteComputerLink.continuationHandoffJson(
                    context,
                    deviceId,
                    "GET",
                    "/api/companion/handoff/inbox",
                    null,
                    8_000,
                )
            }.getOrNull()
            val arr = remote?.optJSONArray("items")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val item = arr.optJSONObject(i) ?: continue
                    val id = item.optString("handoffId")
                    if (id.isNotEmpty()) merged[id] = item
                }
                writeLocalHandoffs(context, workspace, merged.values.toList())
            }
        }
        return mapOf(
            "schemaVersion" to 1,
            "items" to merged.values.map { jsonObjectToMap(it) },
        )
    }

    fun respondContinuationHandoff(context: Context, args: Map<*, *>): Map<String, Any?> {
        val handoffId = (args["handoffId"] as? String)?.trim().orEmpty()
        val decision = (args["decision"] as? String)?.trim().orEmpty()
        val deviceId = (args["deviceId"] as? String)?.trim().orEmpty()
        val workspace = ((args["workspaceScope"] as? String) ?: (args["workspace"] as? String))?.trim().orEmpty().ifEmpty { "local" }
        require(safeId.matches(handoffId)) { "Invalid handoffId" }
        require(decision in setOf("accept", "later", "reject")) { "Invalid decision" }
        if (!isComputerContinuationHandoffEnabled(context, deviceId)) {
            throw RemoteComputerFailure("handoff_revoked", "Continuation handoff is turned off for this Mac.")
        }
        if (deviceId.isNotEmpty() && RemoteComputerLink.isComputerPaired(context, deviceId)) {
            val reply = RemoteComputerLink.continuationHandoffJson(
                context,
                deviceId,
                "POST",
                "/api/companion/handoff/$handoffId/respond",
                JSONObject().put("decision", decision),
                10_000,
            )
            reply.optJSONObject("handoff")?.let { upsertLocalHandoff(context, workspace, it) }
            return jsonObjectToMap(reply)
        }
        throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
    }

    /** Strictly read-only GET check: never triggers a secondary write or resend. */
    fun verifyContinuationHandoff(context: Context, args: Map<*, *>): Map<String, Any?> {
        val handoffId = (args["handoffId"] as? String)?.trim().orEmpty()
        val deviceId = (args["deviceId"] as? String)?.trim().orEmpty()
        val workspace = ((args["workspaceScope"] as? String) ?: (args["workspace"] as? String))?.trim().orEmpty().ifEmpty { "local" }
        require(safeId.matches(handoffId)) { "Invalid handoffId" }
        if (deviceId.isEmpty() || !RemoteComputerLink.isComputerPaired(context, deviceId)) {
            return mapOf("ok" to false, "status" to "unpaired")
        }
        val reply = RemoteComputerLink.continuationHandoffJson(
            context,
            deviceId,
            "GET",
            "/api/companion/handoff/$handoffId",
            null,
            8_000,
        )
        reply.optJSONObject("handoff")?.let { upsertLocalHandoff(context, workspace, it) }
        return jsonObjectToMap(reply) + mapOf("ok" to true)
    }

    fun revokeContinuationHandoff(context: Context, args: Map<*, *>): Map<String, Any?> {
        val handoffId = (args["handoffId"] as? String)?.trim().orEmpty()
        val deviceId = (args["deviceId"] as? String)?.trim().orEmpty()
        val workspace = ((args["workspaceScope"] as? String) ?: (args["workspace"] as? String))?.trim().orEmpty().ifEmpty { "local" }
        require(safeId.matches(handoffId)) { "Invalid handoffId" }
        if (deviceId.isEmpty() || !RemoteComputerLink.isComputerPaired(context, deviceId)) {
            throw RemoteComputerFailure("unpaired", "This Mac is no longer paired.")
        }
        val reply = RemoteComputerLink.continuationHandoffJson(
            context,
            deviceId,
            "POST",
            "/api/companion/handoff/$handoffId/revoke",
            JSONObject(),
            10_000,
        )
        reply.optJSONObject("handoff")?.let { upsertLocalHandoff(context, workspace, it) }
        return jsonObjectToMap(reply)
    }

    // ------------------------------------------------- D11/601 safe storage & cache

    private data class BucketStat(
        val bytes: Long,
        val count: Int,
        val status: String, // ok | empty | unreadable | restricted | unknown_remote
    )

    private data class ClearOutcome(
        val clearedBytes: Long,
        val clearedCount: Int,
        val skippedCount: Int,
        val failedCount: Int,
        val status: String,
    )

    fun getWorkspaceStorageSummary(context: Context, workspace: String): Map<String, Any?> = synchronized(cacheLock) {
        val cleanScope = workspace.trim().ifEmpty { "local" }
        val wsDigest = runCatching { scopeDigest(cleanScope) }.getOrNull()

        // Workspace-scoped stats (strictly filtered to cleanScope).
        val wsDocsStat = if (wsDigest == null) {
            BucketStat(0, 0, "unreadable")
        } else {
            fileStat(File(docsDir(context), "$wsDigest.json"))
        }
        val wsHandoffStat = if (wsDigest == null) {
            BucketStat(0, 0, "unreadable")
        } else {
            fileStat(File(File(context.filesDir, "moze_handoffs"), "$wsDigest.json"))
        }
        val wsUserFilesStat = if (cleanScope == "local") {
            dirStatSafe(File(context.filesDir, "workspaces"))
        } else {
            BucketStat(0, 0, "unknown_remote")
        }

        // Device-app stats (non-overlapping buckets).
        val allDocsStat = dirStatSafe(docsDir(context))
        val docExportsStat = dirStatSafe(File(context.filesDir, "exports/moze_docs"))
        val otherExportsStat = dirStatSafe(File(context.filesDir, "exports"), excludeChildName = "moze_docs")
        val allHandoffsStat = dirStatSafe(File(context.filesDir, "moze_handoffs"))
        val modelsInternalStat = dirStatSafe(File(context.filesDir, "models"))
        val modelsExternalDir = runCatching { context.getExternalFilesDir("models") }.getOrNull()
        val modelsExternalStat = if (modelsExternalDir != null) dirStatSafe(modelsExternalDir) else BucketStat(0, 0, "empty")
        val allUserFilesStat = dirStatSafe(File(context.filesDir, "workspaces"))
        val combinedAttachmentsBytes = otherExportsStat.bytes + allHandoffsStat.bytes
        val combinedAttachmentsCount = otherExportsStat.count + allHandoffsStat.count

        // Safe allowlisted rebuildable cache root ONLY.
        val cacheRoot = File(context.cacheDir, REBUILDABLE_CACHE_SUBDIR)
        val candidateStat = safeCandidateStats(context.cacheDir, cacheRoot)

        // Read-only protected categories under context.cacheDir (NEVER deleted).
        val skippedCategories = inspectProtectedCacheCategories(context.cacheDir)
        val protectedCacheBytes = skippedCategories.sumOf { (it["bytes"] as? Long) ?: 0L }

        val docsTotalBytes = allDocsStat.bytes + docExportsStat.bytes
        val modelsTotalBytes = modelsInternalStat.bytes + modelsExternalStat.bytes

        val candidates = listOf(
            mapOf(
                "id" to REBUILDABLE_CACHE_SUBDIR,
                "labelEn" to "Rebuildable app cache",
                "labelZh" to "可重建应用缓存",
                "bytes" to candidateStat.bytes,
                "count" to candidateStat.count,
                "status" to candidateStat.status,
                "safeToClear" to true,
            )
        )

        mapOf(
            "schemaVersion" to 2,
            "workspace" to cleanScope,
            "workspaceStats" to mapOf(
                "docsBytes" to wsDocsStat.bytes,
                "docsCount" to wsDocsStat.count,
                "docsStatus" to wsDocsStat.status,
                "handoffsBytes" to wsHandoffStat.bytes,
                "handoffsCount" to wsHandoffStat.count,
                "handoffsStatus" to wsHandoffStat.status,
                "workspaceFilesBytes" to wsUserFilesStat.bytes,
                "workspaceFilesCount" to wsUserFilesStat.count,
                "workspaceFilesStatus" to wsUserFilesStat.status,
            ),
            "deviceStats" to mapOf(
                "docsBytes" to docsTotalBytes,
                "docsCount" to (allDocsStat.count + docExportsStat.count),
                "docsStatus" to combineStatus(allDocsStat.status, docExportsStat.status),
                "attachmentsBytes" to combinedAttachmentsBytes,
                "attachmentsCount" to combinedAttachmentsCount,
                "attachmentsStatus" to combineStatus(otherExportsStat.status, allHandoffsStat.status),
                "modelsBytes" to modelsTotalBytes,
                "modelsCount" to (modelsInternalStat.count + modelsExternalStat.count),
                "modelsStatus" to combineStatus(modelsInternalStat.status, modelsExternalStat.status),
                "userFilesBytes" to allUserFilesStat.bytes,
                "userFilesCount" to allUserFilesStat.count,
                "userFilesStatus" to allUserFilesStat.status,
                "rebuildableCacheBytes" to candidateStat.bytes,
                "rebuildableCacheCount" to candidateStat.count,
                "rebuildableCacheStatus" to candidateStat.status,
                "protectedCacheBytes" to protectedCacheBytes,
            ),
            "candidates" to candidates,
            "skippedCategories" to skippedCategories,
            // Legacy top-level keys retained for compatibility.
            "docsBytes" to docsTotalBytes,
            "docsCount" to (allDocsStat.count + docExportsStat.count),
            "attachmentsBytes" to combinedAttachmentsBytes,
            "attachmentsCount" to combinedAttachmentsCount,
            "rebuildableCacheBytes" to candidateStat.bytes,
            "rebuildableCacheCount" to candidateStat.count,
            "userFilesBytes" to allUserFilesStat.bytes,
            "userFilesCount" to allUserFilesStat.count,
            "totalBytes" to (docsTotalBytes + combinedAttachmentsBytes + modelsTotalBytes + allUserFilesStat.bytes + candidateStat.bytes + protectedCacheBytes),
        )
    }

    fun clearAppRebuildableCache(context: Context): Map<String, Any?> = synchronized(cacheLock) {
        val baseCache = context.cacheDir
        val root = File(baseCache, REBUILDABLE_CACHE_SUBDIR)
        val outcome = clearAllowlistedRootSafely(baseCache, root, System.currentTimeMillis())
        val after = safeCandidateStats(baseCache, root)
        mapOf(
            "schemaVersion" to 2,
            "status" to outcome.status,
            "clearedBytes" to outcome.clearedBytes,
            "clearedCount" to outcome.clearedCount,
            "skippedCount" to outcome.skippedCount,
            "failedCount" to outcome.failedCount,
            "remainingBytes" to after.bytes,
            "remainingCount" to after.count,
        )
    }

    private fun safeCandidateStats(baseCache: File, root: File): BucketStat {
        val baseReal = realPathOrNull(baseCache) ?: return BucketStat(0, 0, "unreadable")
        if (!root.exists()) return BucketStat(0, 0, "empty")
        if (isSymlink(root.toPath())) return BucketStat(0, 0, "restricted")
        val rootReal = realPathOrNull(root) ?: return BucketStat(0, 0, "unreadable")
        if (!rootReal.startsWith(baseReal) || rootReal == baseReal) return BucketStat(0, 0, "restricted")

        val nowMs = System.currentTimeMillis()
        var bytes = 0L
        var count = 0
        var unreadable = false
        val stack = ArrayDeque<File>()
        stack.add(root)
        while (stack.isNotEmpty()) {
            val cur = stack.removeFirst()
            val curPath = cur.toPath()
            if (isSymlink(curPath)) continue
            val children = cur.listFiles()
            if (children == null) {
                unreadable = true
                continue
            }
            for (child in children) {
                val cp = child.toPath()
                val attrs = runCatching {
                    Files.readAttributes(cp, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                }.getOrNull() ?: continue
                if (attrs.isSymbolicLink) continue
                val cReal = runCatching { cp.toRealPath(LinkOption.NOFOLLOW_LINKS) }.getOrNull() ?: continue
                if (!cReal.startsWith(rootReal)) continue
                if (attrs.isDirectory) {
                    stack.add(child)
                } else if (attrs.isRegularFile) {
                    if (isActiveTempName(child.name)) continue
                    if (nowMs - attrs.lastModifiedTime().toMillis() < ACTIVE_WRITE_GRACE_MS) continue
                    bytes += attrs.size()
                    count += 1
                }
            }
        }
        val status = when {
            unreadable && count == 0 -> "unreadable"
            count == 0 -> "empty"
            else -> "ok"
        }
        return BucketStat(bytes, count, status)
    }

    private fun clearAllowlistedRootSafely(baseCache: File, root: File, nowMs: Long): ClearOutcome {
        val baseReal = realPathOrNull(baseCache) ?: return ClearOutcome(0, 0, 0, 1, "unreadable")
        if (!root.exists()) return ClearOutcome(0, 0, 0, 0, "empty")
        if (isSymlink(root.toPath())) return ClearOutcome(0, 0, 1, 0, "restricted")
        val rootReal = realPathOrNull(root) ?: return ClearOutcome(0, 0, 0, 1, "unreadable")
        if (!rootReal.startsWith(baseReal) || rootReal == baseReal) return ClearOutcome(0, 0, 1, 0, "restricted")

        data class SnapshotEntry(val path: Path, val size: Long, val mtimeMs: Long, val fileKey: Any?)

        val files = ArrayList<SnapshotEntry>()
        val dirs = ArrayList<Path>()
        var skipped = 0
        var failed = 0
        val stack = ArrayDeque<File>()
        stack.add(root)
        while (stack.isNotEmpty()) {
            val cur = stack.removeFirst()
            if (isSymlink(cur.toPath())) {
                skipped += 1
                continue
            }
            val children = cur.listFiles()
            if (children == null) {
                failed += 1
                continue
            }
            for (child in children) {
                val cp = child.toPath()
                val attrs = runCatching {
                    Files.readAttributes(cp, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                }.getOrNull()
                if (attrs == null) {
                    failed += 1
                    continue
                }
                if (attrs.isSymbolicLink) {
                    skipped += 1
                    continue
                }
                val cReal = runCatching { cp.toRealPath(LinkOption.NOFOLLOW_LINKS) }.getOrNull()
                if (cReal == null || !cReal.startsWith(rootReal)) {
                    skipped += 1
                    continue
                }
                if (attrs.isDirectory) {
                    dirs.add(cp)
                    stack.add(child)
                } else if (attrs.isRegularFile) {
                    if (isActiveTempName(child.name) || (nowMs - attrs.lastModifiedTime().toMillis() < ACTIVE_WRITE_GRACE_MS)) {
                        skipped += 1
                        continue
                    }
                    files.add(SnapshotEntry(cp, attrs.size(), attrs.lastModifiedTime().toMillis(), attrs.fileKey()))
                } else {
                    skipped += 1
                }
            }
        }

        var clearedBytes = 0L
        var clearedCount = 0
        for (entry in files) {
            val reAttrs = runCatching {
                Files.readAttributes(entry.path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            }.getOrNull()
            if (reAttrs == null) {
                skipped += 1
                continue
            }
            // Refuse entries swapped or modified between scan and delete (TOCTOU guard).
            if (reAttrs.isSymbolicLink || !reAttrs.isRegularFile ||
                reAttrs.size() != entry.size ||
                reAttrs.lastModifiedTime().toMillis() != entry.mtimeMs ||
                (entry.fileKey != null && reAttrs.fileKey() != entry.fileKey)
            ) {
                skipped += 1
                continue
            }
            val cReal = runCatching { entry.path.toRealPath(LinkOption.NOFOLLOW_LINKS) }.getOrNull()
            if (cReal == null || !cReal.startsWith(rootReal)) {
                skipped += 1
                continue
            }
            val deleted = runCatching { Files.deleteIfExists(entry.path) }.getOrNull()
            if (deleted == true) {
                clearedBytes += entry.size
                clearedCount += 1
            } else {
                failed += 1
            }
        }

        // Remove only now-empty non-symlink subdirectories strictly inside rootReal.
        dirs.sortByDescending { it.nameCount }
        for (d in dirs) {
            if (isSymlink(d)) continue
            val dReal = runCatching { d.toRealPath(LinkOption.NOFOLLOW_LINKS) }.getOrNull() ?: continue
            if (!dReal.startsWith(rootReal) || dReal == rootReal) continue
            val empty = runCatching {
                Files.list(d).use { it.findFirst().isEmpty }
            }.getOrDefault(false)
            if (empty) runCatching { Files.deleteIfExists(d) }
        }

        val status = when {
            failed > 0 && clearedCount > 0 -> "partial"
            failed > 0 -> "failed"
            clearedCount == 0 && skipped > 0 -> "skipped_only"
            clearedCount == 0 -> "empty"
            else -> "ok"
        }
        return ClearOutcome(clearedBytes, clearedCount, skipped, failed, status)
    }

    private fun inspectProtectedCacheCategories(baseCache: File): List<Map<String, Any?>> {
        val knownLabels = mapOf(
            "tmp" to ("Active temp directory" to "运行中临时目录"),
            "npm" to ("Node package cache (active runtime)" to "包管理缓存（运行中跳过）"),
            "v8-compile-cache" to ("Runtime compile cache (active)" to "运行编译缓存（运行中跳过）"),
            "diagnostics" to ("Backups, updates & diagnostics" to "备份、更新暂存与诊断导出"),
            "chat-camera" to ("Camera capture drafts" to "拍照草稿"),
            "captures" to ("Captured photos & artifacts" to "拍照与产物副本"),
            "board-previews" to ("Board attachment previews" to "画板预览缓存"),
            "exports" to ("User-exported files" to "用户导出文件"),
        )
        val children = baseCache.listFiles() ?: return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        var unknownBytes = 0L
        var unknownCount = 0
        var stagingBytes = 0L
        var stagingCount = 0

        for (child in children) {
            if (child.name == REBUILDABLE_CACHE_SUBDIR) continue
            if (isSymlink(child.toPath())) continue
            val stat = if (child.isDirectory) dirStatSafe(child) else fileStat(child)
            if (child.name.endsWith(".part") || child.name.startsWith("moze-receive-") || child.name.startsWith(".moze-phone-")) {
                stagingBytes += stat.bytes
                stagingCount += stat.count
                continue
            }
            val label = knownLabels[child.name]
            if (label != null) {
                if (stat.bytes > 0 || stat.count > 0 || stat.status == "unreadable") {
                    out.add(
                        mapOf(
                            "id" to child.name,
                            "labelEn" to label.first,
                            "labelZh" to label.second,
                            "bytes" to stat.bytes,
                            "count" to stat.count,
                            "status" to stat.status,
                            "reason" to "protected_active_or_user_data",
                        )
                    )
                }
            } else {
                unknownBytes += stat.bytes
                unknownCount += stat.count
            }
        }
        if (stagingCount > 0) {
            out.add(
                mapOf(
                    "id" to "active-transfers",
                    "labelEn" to "Active transfer staging",
                    "labelZh" to "传输暂存文件",
                    "bytes" to stagingBytes,
                    "count" to stagingCount,
                    "status" to "ok",
                    "reason" to "active_transfer",
                )
            )
        }
        if (unknownCount > 0) {
            out.add(
                mapOf(
                    "id" to "unknown-cache",
                    "labelEn" to "Other / unknown cache entries",
                    "labelZh" to "未知目录或文件（已保护跳过）",
                    "bytes" to unknownBytes,
                    "count" to unknownCount,
                    "status" to "ok",
                    "reason" to "unknown_not_allowlisted",
                )
            )
        }
        return out
    }

    // ------------------------------------------------------------------ helpers

    private fun combineStatus(a: String, b: String): String = when {
        a == "restricted" || b == "restricted" -> "restricted"
        a == "unreadable" || b == "unreadable" -> "unreadable"
        a == "ok" || b == "ok" -> "ok"
        else -> "empty"
    }

    private fun fileStat(file: File): BucketStat {
        val p = file.toPath()
        if (!Files.exists(p, LinkOption.NOFOLLOW_LINKS)) return BucketStat(0, 0, "empty")
        val attrs = runCatching {
            Files.readAttributes(p, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        }.getOrNull() ?: return BucketStat(0, 0, "unreadable")
        if (attrs.isSymbolicLink || !attrs.isRegularFile) return BucketStat(0, 0, "restricted")
        return BucketStat(attrs.size(), 1, "ok")
    }

    private fun dirStatSafe(dir: File, excludeChildName: String? = null): BucketStat {
        if (!dir.exists()) return BucketStat(0L, 0, "empty")
        if (isSymlink(dir.toPath())) return BucketStat(0L, 0, "restricted")
        val rootReal = realPathOrNull(dir) ?: return BucketStat(0L, 0, "unreadable")
        var bytes = 0L
        var count = 0
        var unreadable = false
        val stack = ArrayDeque<File>()
        stack.add(dir)
        while (stack.isNotEmpty()) {
            val cur = stack.removeFirst()
            val children = cur.listFiles()
            if (children == null) {
                unreadable = true
                continue
            }
            for (child in children) {
                if (cur == dir && excludeChildName != null && child.name == excludeChildName) continue
                val cp = child.toPath()
                val attrs = runCatching {
                    Files.readAttributes(cp, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                }.getOrNull() ?: run {
                    unreadable = true
                    continue
                }
                if (attrs.isSymbolicLink) continue
                val cReal = runCatching { cp.toRealPath(LinkOption.NOFOLLOW_LINKS) }.getOrNull() ?: continue
                if (!cReal.startsWith(rootReal)) continue
                if (attrs.isDirectory) stack.add(child)
                else if (attrs.isRegularFile) {
                    bytes += attrs.size()
                    count += 1
                }
            }
        }
        val status = when {
            unreadable && count == 0 -> "unreadable"
            count == 0 -> "empty"
            else -> "ok"
        }
        return BucketStat(bytes, count, status)
    }

    private fun isDiskFull(t: Throwable): Boolean {
        var cur: Throwable? = t
        while (cur != null) {
            if (cur is ErrnoException && cur.errno == OsConstants.ENOSPC) return true
            val msg = cur.message.orEmpty().lowercase()
            if (msg.contains("enospc") || msg.contains("no space left")) return true
            cur = cur.cause
        }
        return false
    }

    private fun sanitizeExportName(raw: String, ext: String): String {
        val cleaned = raw.replace(Regex("[/\\\\\\u0000-\\u001f\\u007f]"), "_")
            .trim()
            .trimStart('.')
            .take(120)
            .ifEmpty { "document" }
        return if (cleaned.lowercase().endsWith(".$ext")) cleaned else "$cleaned.$ext"
    }

    private fun nextAvailableName(dir: File, fileName: String): String {
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        for (i in 1..999) {
            val candidate = "$stem ($i)$ext"
            if (!File(dir, candidate).exists()) return candidate
        }
        return "$stem-${System.currentTimeMillis()}$ext"
    }

    private fun readLocalHandoffs(context: Context, workspace: String): List<JSONObject> {
        val file = handoffStoreFile(context, workspace)
        if (!file.exists()) return emptyList()
        val arr = runCatching { JSONArray(file.readText(Charsets.UTF_8)) }.getOrNull() ?: return emptyList()
        return (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
    }

    private fun writeLocalHandoffs(context: Context, workspace: String, items: List<JSONObject>) {
        val file = handoffStoreFile(context, workspace)
        val arr = JSONArray()
        for (item in items.take(60)) arr.put(item)
        val tmp = File(file.parentFile, ".${file.name}.${UUID.randomUUID()}.tmp")
        tmp.writeText(arr.toString(), Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            tmp.copyTo(file, overwrite = true)
            tmp.delete()
        }
    }

    private fun upsertLocalHandoff(context: Context, workspace: String, item: JSONObject) {
        val id = item.optString("handoffId")
        if (id.isEmpty()) return
        val existing = readLocalHandoffs(context, workspace).filterNot { it.optString("handoffId") == id }
        writeLocalHandoffs(context, workspace, listOf(item) + existing)
    }

    private fun jsonObjectToMap(obj: JSONObject): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            out[k] = jsonAny(obj.opt(k))
        }
        return out
    }

    private fun jsonArrayToList(arr: JSONArray): List<Any?> =
        (0 until arr.length()).map { jsonAny(arr.opt(it)) }

    private fun jsonAny(v: Any?): Any? = when (v) {
        null, JSONObject.NULL -> null
        is JSONObject -> jsonObjectToMap(v)
        is JSONArray -> jsonArrayToList(v)
        is Boolean, is Number, is String -> v
        else -> v.toString()
    }

    private fun mapToJson(map: Map<*, *>): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        for ((k, v) in map) {
            if (k is String) out[k] = toJsonCompatible(v)
        }
        return out
    }

    private fun toJsonCompatible(v: Any?): Any? = when (v) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject(mapToJson(v))
        is List<*> -> JSONArray(v.map { toJsonCompatible(it) })
        is Boolean, is Number, is String -> v
        else -> v.toString()
    }
}
