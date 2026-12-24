package com.openmausbot.android

import java.util.Locale

/**
 * Pure policy checks shared by the shell-hosted virtual display daemon, the
 * device bridge and the accessibility service. Keeping the checks here makes
 * the authorization rules independently testable without Android classes.
 */
internal object AutomationPolicy {

    /** Strict Android package name shape; also rejects shell metacharacters and whitespace. */
    private val PACKAGE_NAME = Regex("^[A-Za-z][A-Za-z0-9_]*(?:\\.[A-Za-z][A-Za-z0-9_]*)+$")

    private val SENSITIVE_PKGS = setOf(
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.oplus.securitypermission",
        "com.coloros.safecenter",
        "com.coloros.securitypermission",
        "com.oppo.safe",
        "com.google.android.packageinstaller",
        "com.android.packageinstaller",
        "com.android.systemui", // lock screen / keyguard
        "com.android.settings.password",
    )

    private val SENSITIVE_WORDS = listOf(
        "bank", "wallet", "payment", "authenticator", "keyguard", "credential",
    )

    private val ACTIVE_STATES = setOf("thinking", "operating_phone", "organizing_files")
    private val TERMINAL_STATES = setOf("done", "error")
    private val KNOWN_STATES = ACTIVE_STATES + TERMINAL_STATES + setOf("idle", "paused")

    fun validPackageName(raw: String?): Boolean {
        val value = raw.orEmpty()
        return value.isNotEmpty() && value.length <= 255 && PACKAGE_NAME.matches(value)
    }

    fun isSensitivePackage(raw: String?): Boolean {
        val pkg = raw?.trim().orEmpty()
        if (pkg.isEmpty()) return false
        if (pkg in SENSITIVE_PKGS) return true
        val lower = pkg.lowercase(Locale.ROOT)
        return SENSITIVE_WORDS.any { lower.contains(it) }
    }

    /**
     * Fail-closed screen check shared by observation and gestures.
     * - paused or unknown task state -> refuse
     * - terminal task (done/error) or, for input, an inactive task -> refuse
     * - keyguard true/unknown -> refuse
     * - root missing / package blank (unknown screen) -> refuse
     * - sensitive package or password field -> refuse
     * - expected package mismatch (wrong target screen) -> refuse
     */
    fun guardRefusal(
        paused: Boolean?,
        taskState: String?,
        keyguardLocked: Boolean?,
        rootAvailable: Boolean,
        rootPackage: String?,
        hasPasswordField: Boolean,
        requireActiveTask: Boolean,
        expectedPackage: String? = null,
        checkScreen: Boolean = true,
    ): String? {
        if (paused == true) return "blocked_by_safety_policy: paused"
        if (paused == null) return "blocked_by_safety_policy: automation state unknown"
        val state = taskState?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (state.isEmpty() || state !in KNOWN_STATES) {
            return "blocked_by_safety_policy: automation state unknown"
        }
        if (state == "paused") return "blocked_by_safety_policy: paused"
        if (state in TERMINAL_STATES) return "blocked_by_safety_policy: task ended"
        if (requireActiveTask && state !in ACTIVE_STATES) {
            return "blocked_by_safety_policy: task not active"
        }
        if (keyguardLocked != false) return "blocked_by_safety_policy: keyguard locked"
        if (!checkScreen) return null
        if (!rootAvailable) return "blocked_by_safety_policy: active window cannot be verified"
        val pkg = rootPackage?.trim().orEmpty()
        if (pkg.isEmpty()) return "blocked_by_safety_policy: active window cannot be verified"
        if (isSensitivePackage(pkg)) return "blocked_by_safety_policy: sensitive screen ($pkg)"
        if (expectedPackage != null && expectedPackage.isNotBlank() && pkg != expectedPackage.trim()) {
            return "blocked_by_safety_policy: target screen mismatch (expected $expectedPackage, got $pkg)"
        }
        if (hasPasswordField) return "blocked_by_safety_policy: password field on screen"
        if (!validPackageName(pkg)) return "blocked_by_safety_policy: active window cannot be verified"
        return null
    }
}
