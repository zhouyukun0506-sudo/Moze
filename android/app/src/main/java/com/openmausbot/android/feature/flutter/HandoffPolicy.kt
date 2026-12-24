package com.openmausbot.android.feature.flutter

/**
 * Pure response validation/classification for handoff verification and file
 * actions. Kept free of Android and org.json so the identity rules can be unit
 * tested directly.
 */
internal object HandoffPolicy {
    private val macFolder = "Downloads/Moze"

    fun validateMapping(
        mapping: HandoffTransferStore.Mapping?,
        deviceId: String,
        workspace: String,
        requestedName: String?,
        size: Long?,
    ): String? {
        if (mapping == null) return "unable_to_verify"
        if (!HandoffTransferStore.validMacId(mapping.macId) ||
            !HandoffTransferStore.validWorkspace(mapping.workspace) ||
            !HandoffTransferStore.safeName(mapping.requestedName)) return "unable_to_verify"
        if (mapping.macId != deviceId || mapping.workspace != workspace) return "mismatch"
        if (requestedName != null && mapping.requestedName != requestedName) return "mismatch"
        if (size != null && mapping.size != null && mapping.size != size) return "mismatch"
        return null
    }

    fun validateSavedIdentity(
        mapping: HandoffTransferStore.Mapping,
        deviceId: String,
        workspace: String,
        savedName: String,
        size: Long,
        sha256: String?,
    ): String? {
        if (mapping.macId != deviceId || mapping.workspace != workspace) return "unable_to_verify"
        if (mapping.savedName == null || mapping.size == null || mapping.sha256 == null) return "unable_to_verify"
        if (mapping.savedName != savedName || mapping.size != size) return "replaced"
        if (sha256 != null && mapping.sha256 != sha256) return "replaced"
        return null
    }

    private fun longOf(value: Any?): Long? = (value as? Number)?.toLong()

    private fun validateFound(
        raw: Map<String, Any?>,
        mapping: HandoffTransferStore.Mapping?,
        expectedName: String?,
        expectedSize: Long?,
        expectedSha: String?,
        fallbackUploadId: String?,
        fallbackTransferId: String?,
    ): Map<String, Any?> {
        val name = raw["name"] as? String
        val size = longOf(raw["size"])
        val sha = raw["sha256"] as? String
        if (!HandoffTransferStore.safeName(name) || size == null || size !in 0L..(1024L * 1024L * 1024L) ||
            !HandoffTransferStore.validSha256(sha)) {
            return mapOf("status" to "failed")
        }
        if (expectedName != null && !HandoffTransferStore.savedNameMatches(expectedName, name)) {
            return mapOf("status" to "mismatch")
        }
        if (expectedSize != null && expectedSize != size) return mapOf("status" to "mismatch")
        if (expectedSha != null && !expectedSha.equals(sha, ignoreCase = true)) return mapOf("status" to "mismatch")
        if (mapping != null) {
            if (mapping.requestedName != expectedName && expectedName != null) return mapOf("status" to "mismatch")
            if (mapping.size != null && mapping.size != size) return mapOf("status" to "mismatch")
            if (mapping.savedName != null && mapping.savedName != name) return mapOf("status" to "mismatch")
            if (mapping.sha256 != null && !mapping.sha256.equals(sha, ignoreCase = true)) {
                return mapOf("status" to "mismatch")
            }
        }
        val uploadId = (raw["uploadId"] as? String) ?: mapping?.uploadId ?: fallbackUploadId
        if (uploadId != null && !HandoffTransferStore.validUploadId(uploadId)) return mapOf("status" to "failed")
        val transferId = (raw["transferId"] as? String) ?: mapping?.transferId ?: fallbackTransferId
        if (transferId != null && !HandoffTransferStore.validTransferId(transferId)) {
            return mapOf("status" to "failed")
        }
        if (mapping?.uploadId != null && uploadId != null && mapping.uploadId != uploadId) {
            return mapOf("status" to "mismatch")
        }
        val out = linkedMapOf<String, Any?>(
            "status" to "found",
            "name" to name,
            "size" to size,
            "sha256" to sha!!.lowercase(),
            "folder" to macFolder,
        )
        if (uploadId != null) out["uploadId"] = uploadId
        if (transferId != null) out["transferId"] = transferId
        (raw["verifiedAt"] as? Number)?.let { out["verifiedAt"] = it.toLong() }
        return out
    }

    /**
     * Classifies the Mac /upload verify reply. Missing mapping or a network
     * failure never turns into 'not_found'; legacy replies are honest too.
     */
    fun verifyFromMac(
        raw: Map<String, Any?>?,
        mapping: HandoffTransferStore.Mapping?,
        expectedRequestedName: String?,
        expectedSize: Long?,
        expectedSha: String?,
        fallbackUploadId: String?,
        fallbackTransferId: String?,
    ): Map<String, Any?> {
        if (raw == null) return mapOf("status" to "failed")
        val status = raw["status"] as? String
        if (status != null) {
            return when (status) {
                "found" -> validateFound(raw, mapping, expectedRequestedName, expectedSize,
                    expectedSha, fallbackUploadId, fallbackTransferId)
                "not_found", "missing", "processing", "permission", "expired", "offline",
                "unpaired", "revoked", "unsupported", "unable_to_verify", "mismatch",
                "workspace_changed" -> mapOf("status" to status)
                else -> mapOf("status" to "failed")
            }
        }
        if (raw["found"] == true) {
            return validateFound(raw, mapping, expectedRequestedName, expectedSize,
                expectedSha, fallbackUploadId, fallbackTransferId)
        }
        if (raw["found"] == false) {
            // A 506 Mac only kept in-memory receipts: absence cannot be proven
            // after a restart, so it is never reported as "not found".
            return mapOf("status" to "unable_to_verify")
        }
        return mapOf("status" to "failed")
    }

    /** Maps RemoteComputerFailure state to a Dart verify/file status. */
    fun fromFailureState(state: String?): String = when (state) {
        "permission", "certificate_changed" -> "permission"
        "revoked" -> "revoked"
        "expired" -> "expired"
        "offline" -> "offline"
        "unsupported" -> "unsupported"
        "unpaired" -> "unpaired"
        else -> "failed"
    }

    fun fileActionFromMac(
        raw: Map<String, Any?>?,
        expectedName: String,
        expectedSize: Long,
        expectedSha: String?,
    ): Map<String, Any?> {
        if (raw == null) return mapOf("status" to "failed")
        val status = raw["status"] as? String ?: return mapOf("status" to "failed")
        val success = setOf("opened", "located", "located_parent", "parent", "verified", "ok")
        if (status in success) {
            val name = raw["name"] as? String
            val size = longOf(raw["size"])
            val sha = raw["sha256"] as? String
            if (!HandoffTransferStore.safeName(name) || name != expectedName ||
                size != expectedSize ||
                (expectedSha != null && !expectedSha.equals(sha, ignoreCase = true)) ||
                (expectedSha == null && sha != null && !HandoffTransferStore.validSha256(sha))) {
                return mapOf("status" to "replaced")
            }
            val out = linkedMapOf<String, Any?>(
                "status" to status,
                "name" to name,
                "size" to size,
                "sha256" to sha,
                "folder" to macFolder,
            )
            (raw["mode"] as? String)?.takeIf { it == "view" || it == "send" || it == "finder" }?.let {
                if (it == "view" || it == "send") out["mode"] = it
            }
            (raw["uploadId"] as? String)?.takeIf { HandoffTransferStore.validUploadId(it) }?.let { out["uploadId"] = it }
            (raw["transferId"] as? String)?.takeIf { HandoffTransferStore.validTransferId(it) }?.let { out["transferId"] = it }
            return out
        }
        val mapped = when (status) {
            "moved", "replaced", "missing", "not_found", "ambiguous", "no_app", "unable_to_verify",
            "located_parent", "parent", "offline", "unsupported", "unpaired", "failed" ->
                if (status == "not_found") "missing" else status
            "permission", "revoked", "expired" -> "revoked"
            "workspace_changed" -> "workspace_changed"
            "other_device" -> "other_device"
            else -> "failed"
        }
        return mapOf("status" to mapped)
    }

    fun localVerifyResult(
        direction: String,
        local: HandoffLocalFiles.Match,
        savedName: String?,
        requestedName: String?,
    ): Map<String, Any?> {
        return when (local.status) {
            "found" -> {
                if (savedName == null || local.name == null || local.name != savedName) {
                    mapOf("status" to "not_found")
                } else {
                    linkedMapOf(
                        "status" to "found",
                        "name" to local.name,
                        "size" to local.size,
                        "sha256" to local.sha256,
                        "folder" to "imports",
                    )
                }
            }
            "workspace_changed" -> mapOf("status" to "workspace_changed")
            "moved" -> mapOf("status" to "not_found", "reason" to "moved")
            "replaced" -> mapOf("status" to "not_found", "reason" to "replaced")
            "ambiguous" -> mapOf("status" to "not_found", "reason" to "ambiguous")
            else -> mapOf("status" to "not_found", "reason" to "missing")
        }
    }
}
