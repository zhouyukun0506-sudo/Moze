package com.openmausbot.android

import java.util.UUID

/** The pin identifies the Mac across address changes. Pairing and grant IDs rotate
 * separately so neither re-pairing nor toggling access can revive a queued job. */
internal data class AssistantMacGrant(
    val macId: String,
    val registration: String,
    val hostFingerprint: String,
) {
    fun permits(current: AssistantMacGrant?, recordId: String?, fingerprint: String?): Boolean =
        current == this && macId == recordId && matchesHost(hostFingerprint, fingerprint)

    companion object {
        private val fingerprintPattern = Regex("^[0-9a-f]{64}$")

        fun issue(macId: String, fingerprint: String?): AssistantMacGrant {
            require(macId.isNotBlank() && fingerprint != null && fingerprintPattern.matches(fingerprint)) {
                "请扫描这台 Mac 的 HTTPS 配对二维码，验证身份后再共享给助手。"
            }
            return AssistantMacGrant(macId, UUID.randomUUID().toString(), fingerprint)
        }

        fun matchesHost(verifiedFingerprint: String?, savedFingerprint: String?): Boolean =
            verifiedFingerprint != null && fingerprintPattern.matches(verifiedFingerprint) &&
                verifiedFingerprint == savedFingerprint
    }
}

/** A failed heartbeat permanently invalidates this job, not the next job on the same Mac. */
internal class AssistantMacDispatch(val grant: AssistantMacGrant) {
    private enum class Lease { PENDING, ACTIVE, ENDED }
    @Volatile private var lease = Lease.PENDING
    val isActive: Boolean get() = lease == Lease.ACTIVE

    @Synchronized
    fun updateLease(code: Int, confirmed: Boolean): Boolean {
        if (lease == Lease.ENDED) return false
        lease = if (code in 200..299 && confirmed) Lease.ACTIVE else Lease.ENDED
        return isActive
    }

    fun permits(current: AssistantMacGrant?, recordId: String?, fingerprint: String?): Boolean =
        isActive && grant.permits(current, recordId, fingerprint)
}
