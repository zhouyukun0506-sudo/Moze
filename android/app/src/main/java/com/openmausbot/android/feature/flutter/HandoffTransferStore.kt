package com.openmausbot.android.feature.flutter

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption

/**
 * Persistent mapping between a Dart transfer id and the Mac upload id /
 * receipt for phone -> Mac uploads. Metadata only: no paths, content, handles
 * or credentials. Writes are atomic and happen before remote side effects.
 */
internal class HandoffTransferStore(
    private val file: File,
    private val clock: () -> Long = System::currentTimeMillis,
    private val maxEntries: Int = 64,
) {
    data class Mapping(
        val transferId: String,
        val macId: String,
        val workspace: String,
        val uploadId: String?,
        val requestedName: String,
        val savedName: String?,
        val size: Long?,
        val sha256: String?,
        val state: String,
        val at: Long,
        val updatedAt: Long,
        val verifiedAt: Long?,
    )

    private val rows = LinkedHashMap<String, Mapping>()
    private var loaded = false

    companion object {
        const val DIRECTION = "phoneToMac"
        const val STATE_PENDING = "pending"
        const val STATE_RECEIPT = "receipt"
        private const val HEADER = "moze-handoff-transfer-v1"
        private const val MAX_PHONE_TO_MAC = 1024L * 1024L * 1024L
        private val transferRe = Regex("^tx_[0-9a-f]{16,40}$")
        private val uploadRe = Regex("^[A-Za-z0-9_-]{1,128}$")
        private val macRe = Regex("^[A-Za-z0-9_-]{1,80}$")
        private val scopeRe = Regex("^(local|mac:[A-Za-z0-9_-]{1,80})$")
        private val shaRe = Regex("^[a-f0-9]{64}$")
        private val unsafe = Regex("[\\u0000-\\u001f\\u007f-\\u009f\\u202a-\\u202e\\u2066-\\u2069]")

        fun validTransferId(value: String?): Boolean = value != null && transferRe.matches(value)
        fun validUploadId(value: String?): Boolean = value != null && uploadRe.matches(value)
        fun validMacId(value: String?): Boolean = value != null && macRe.matches(value)
        fun validWorkspace(value: String?): Boolean = value != null && scopeRe.matches(value)
        fun validSha256(value: String?): Boolean = value != null && shaRe.matches(value)

        fun safeName(value: String?): Boolean =
            value != null && value.isNotEmpty() && value == value.trim() &&
                !value.startsWith(".") && value.toByteArray(Charsets.UTF_8).size <= 220 &&
                !unsafe.containsMatchIn(value)

        fun savedNameMatches(requested: String, saved: String?): Boolean {
            if (saved == null) return false
            if (saved == requested) return true
            val dot = requested.lastIndexOf('.').let { if (it > 0) it else requested.length }
            val stem = requested.substring(0, dot)
            val extension = requested.substring(dot)
            if (!saved.startsWith(stem) || !saved.endsWith(extension) || saved.length <= requested.length) return false
            val number = saved.substring(stem.length, saved.length - extension.length)
            return Regex("^ \\([1-9][0-9]{0,2}\\)$").matches(number)
        }

        fun scopeMatchesWorkspace(scope: String?, candidate: String?): Boolean =
            validWorkspace(scope) && validWorkspace(candidate)
    }

    @Synchronized
    fun find(transferId: String): Mapping? {
        if (!validTransferId(transferId)) return null
        ensureLoaded()
        return rows[transferId]
    }

    @Synchronized
    fun begin(
        transferId: String,
        macId: String,
        workspace: String,
        requestedName: String,
        size: Long?,
    ): Mapping? {
        if (!validTransferId(transferId) || !validMacId(macId) || !validWorkspace(workspace) ||
            !safeName(requestedName) || (size != null && (size < 0 || size > MAX_PHONE_TO_MAC))) return null
        ensureLoaded()
        val now = clock().coerceAtLeast(1L)
        val existing = rows[transferId]
        if (existing != null) {
            if (existing.macId != macId || existing.workspace != workspace ||
                existing.requestedName != requestedName || (existing.size != null && size != null && existing.size != size) ||
                existing.state == STATE_RECEIPT) return null
            val reset = existing.copy(
                uploadId = null, savedName = null, size = size, sha256 = null,
                state = STATE_PENDING, updatedAt = now, verifiedAt = null,
            )
            rows[transferId] = reset
            prune()
            if (!persist()) {
                rows[transferId] = existing
                return null
            }
            return reset
        }
        val mapping = Mapping(
            transferId = transferId, macId = macId, workspace = workspace, uploadId = null,
            requestedName = requestedName, savedName = null, size = size, sha256 = null,
            state = STATE_PENDING, at = now, updatedAt = now, verifiedAt = null,
        )
        rows[transferId] = mapping
        prune()
        if (!persist()) {
            rows.remove(transferId)
            return null
        }
        return mapping
    }

    @Synchronized
    fun attachUpload(transferId: String, uploadId: String): Mapping? {
        if (!validTransferId(transferId) || !validUploadId(uploadId)) return null
        ensureLoaded()
        val existing = rows[transferId] ?: return null
        if (existing.state != STATE_PENDING) return null
        if (existing.uploadId != null && existing.uploadId != uploadId) return null
        val updated = existing.copy(uploadId = uploadId, updatedAt = clock().coerceAtLeast(1L))
        rows[transferId] = updated
        if (!persist()) {
            rows[transferId] = existing
            return null
        }
        return updated
    }

    @Synchronized
    fun complete(
        transferId: String,
        uploadId: String,
        savedName: String,
        size: Long,
        sha256: String,
    ): Mapping? {
        if (!validTransferId(transferId) || !validUploadId(uploadId) ||
            !safeName(savedName) || size < 0 || size > MAX_PHONE_TO_MAC || !validSha256(sha256)) return null
        ensureLoaded()
        val existing = rows[transferId] ?: return null
        if (existing.state == STATE_RECEIPT) {
            if (existing.uploadId == uploadId && existing.savedName == savedName &&
                existing.size == size && existing.sha256 == sha256) return existing
            return null
        }
        if (existing.uploadId != null && existing.uploadId != uploadId) return null
        if (!savedNameMatches(existing.requestedName, savedName)) return null
        if (existing.size != null && existing.size != size) return null
        val now = clock().coerceAtLeast(1L)
        val updated = existing.copy(
            uploadId = uploadId, savedName = savedName, size = size, sha256 = sha256,
            state = STATE_RECEIPT, updatedAt = now, verifiedAt = now,
        )
        rows[transferId] = updated
        if (!persist()) {
            rows[transferId] = existing
            return null
        }
        return updated
    }

    @Synchronized
    fun markVerified(transferId: String): Mapping? {
        ensureLoaded()
        val existing = rows[transferId] ?: return null
        val now = clock().coerceAtLeast(1L)
        val updated = existing.copy(updatedAt = now, verifiedAt = now)
        rows[transferId] = updated
        if (!persist()) {
            rows[transferId] = existing
            return null
        }
        return updated
    }

    @Synchronized
    fun remove(transferId: String): Boolean {
        ensureLoaded()
        if (rows.remove(transferId) == null) return false
        persist()
        return true
    }

    @Synchronized
    fun snapshot(): List<Mapping> {
        ensureLoaded()
        return rows.values.toList()
    }

    private fun ensureLoaded() {
        if (loaded) return
        loaded = true
        rows.clear()
        val parent = file.parentFile ?: return
        if (!parent.isDirectory || Files.isSymbolicLink(parent.toPath()) ||
            !Files.isRegularFile(file.toPath(), LinkOption.NOFOLLOW_LINKS) ||
            Files.isSymbolicLink(file.toPath()) || file.length() !in 1..(1024L * 1024L)) return
        val text = runCatching { file.readText(Charsets.UTF_8) }.getOrNull() ?: return
        val lines = text.split('\n')
        if (lines.firstOrNull() != HEADER) return
        for (line in lines.drop(1)) {
            if (line.isEmpty()) continue
            val parts = line.split('\t')
            if (parts.size != 12) continue
            val mapping = parse(parts) ?: continue
            rows[mapping.transferId] = mapping
            if (rows.size >= maxEntries) break
        }
    }

    private fun parse(p: List<String>): Mapping? {
        val transferId = p[0]
        val macId = p[1]
        val workspace = p[2]
        val uploadId = p[3].takeIf { it != "-" }
        val requestedName = p[4]
        val savedName = p[5].takeIf { it != "-" }
        val size = p[6].takeIf { it != "-" }?.toLongOrNull()
        val sha = p[7].takeIf { it != "-" }
        val state = p[8]
        val at = p[9].toLongOrNull()
        val updated = p[10].toLongOrNull()
        val verified = p[11].takeIf { it != "-" }?.toLongOrNull()
        if (!validTransferId(transferId) || !validMacId(macId) || !validWorkspace(workspace) ||
            (uploadId != null && !validUploadId(uploadId)) || !safeName(requestedName) ||
            (savedName != null && !safeName(savedName)) ||
            (size != null && (size < 0 || size > MAX_PHONE_TO_MAC)) ||
            (sha != null && !validSha256(sha)) ||
            (state != STATE_PENDING && state != STATE_RECEIPT) ||
            at == null || at <= 0 || updated == null || updated <= 0 ||
            (verified != null && verified <= 0)) return null
        if (state == STATE_RECEIPT && (savedName == null || size == null || sha == null)) return null
        if (savedName != null && !savedNameMatches(requestedName, savedName)) return null
        return Mapping(transferId, macId, workspace, uploadId, requestedName, savedName, size, sha,
            state, at, updated, verified)
    }

    private fun prune() {
        if (rows.size <= maxEntries) return
        val ordered = rows.values.sortedBy { it.updatedAt }
        for (mapping in ordered.take(rows.size - maxEntries)) rows.remove(mapping.transferId)
    }

    private fun persist(): Boolean {
        val parent = file.parentFile ?: return false
        if (!parent.isDirectory && !parent.mkdirs()) return false
        if (Files.isSymbolicLink(parent.toPath()) || Files.isSymbolicLink(file.toPath())) return false
        val canonicalParent = runCatching { parent.canonicalFile }.getOrNull() ?: return false
        if (canonicalParent != parent) return false
        val temp = File(parent, file.name + ".tmp")
        if (Files.isSymbolicLink(temp.toPath())) return false
        val text = buildString {
            append(HEADER).append('\n')
            for (mapping in rows.values) {
                append(listOf(
                    mapping.transferId, mapping.macId, mapping.workspace,
                    mapping.uploadId ?: "-", mapping.requestedName, mapping.savedName ?: "-",
                    mapping.size?.toString() ?: "-", mapping.sha256 ?: "-", mapping.state,
                    mapping.at.toString(), mapping.updatedAt.toString(), mapping.verifiedAt?.toString() ?: "-",
                ).joinToString("\t")).append('\n')
            }
        }
        return runCatching {
            FileOutputStream(temp).use { out ->
                out.write(text.toByteArray(Charsets.UTF_8))
                out.fd.sync()
            }
            Files.move(temp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            true
        }.getOrElse {
            runCatching { temp.delete() }
            false
        }
    }
}
