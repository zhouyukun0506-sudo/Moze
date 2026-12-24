package com.openmausbot.android

/**
 * Pure whitelist redaction for diagnostics. Nothing here echoes raw log lines,
 * messages, credentials, device names or file paths: only allowlisted version,
 * client, service-status and error-category fields are emitted.
 */
data class DiagnosticsSnapshot(
    val appVersionName: String,
    val appVersionCode: Long,
    val platform: String,
    val osVersion: String,
    val sdk: String?,
    val byoOnly: Boolean,
    val sourceCommit: String?,
    val serverVersion: String?,
    val serverReachable: Boolean?,
    val harnessPhase: String?,
    val harnessUpdatedAt: Long?,
    val harnessMessage: String?,
    val recentLogLines: List<String>,
    val dataDir: String = "",
    val workspacePath: String = "",
    val deviceManufacturer: String = "",
    val deviceModel: String = "",
)

data class DiagnosticsLogSummary(
    val totalLines: Int,
    val errorLines: Int,
    val warningLines: Int,
    val recentErrorCategory: String,
)

data class DiagnosticsSummary(
    val appVersionName: String,
    val appVersionCode: Long,
    val platform: String,
    val osVersion: String,
    val sdk: String?,
    val clientType: String,
    val sourceCommit: String?,
    val serviceStatus: String,
    val serverVersion: String?,
    val recentErrorCategory: String,
    val logSummary: DiagnosticsLogSummary,
)

object DiagnosticsRedactor {
    private val COMMIT = Regex("^[0-9a-fA-F]{7,40}$")
    private val VERSION = Regex("^[0-9]{1,6}(?:\\.[0-9]{1,6}){0,3}(?:[-+][0-9A-Za-z]{1,12})?$")
    private val OS_NAME = Regex("^[0-9]{1,2}(?:\\.[0-9]{1,2}){0,2}[A-Za-z]?$")
    private val SDK = Regex("^[0-9]{1,4}$")
    private val ERROR_LINE = Regex("(?i)\\b(error|fatal|exception|failed|failure)\\b")
    private val WARN_LINE = Regex("(?i)\\bwarn(?:ing)?\\b")

    fun sourceCommit(env: Map<String, String>): String? {
        val raw = env["MOZE_SOURCE_COMMIT"]?.trim() ?: return null
        return if (COMMIT.matches(raw)) raw.lowercase() else null
    }

    fun clientType(byoOnly: Boolean): String = if (byoOnly) "community" else "daily"

    fun classifyErrorCategory(text: String?): String {
        val lower = text?.lowercase().orEmpty()
        if (lower.isBlank()) return "none"
        return when {
            lower.contains("certificate") || lower.contains("self-signed") ||
                lower.contains("self signed") || lower.contains("tls") ||
                lower.contains("ssl") -> "tls"
            lower.contains("401") || lower.contains("403") || lower.contains("unauthor") ||
                lower.contains("auth") || lower.contains("api key") ||
                lower.contains("credential") || lower.contains("denied") && lower.contains("key") -> "auth"
            lower.contains("econnrefused") || lower.contains("timeout") ||
                lower.contains("timed out") || lower.contains("offline") ||
                lower.contains("network") || lower.contains("unreachable") ||
                lower.contains("socket") -> "network"
            lower.contains("model") || lower.contains("engine") ||
                lower.contains("provider") || lower.contains("catalog") -> "model"
            lower.contains("permission") || lower.contains("accessibility") ||
                lower.contains("all files") || lower.contains("grant") -> "permission"
            lower.contains("enospc") || lower.contains("no space") ||
                lower.contains("disk") || lower.contains("storage") ||
                lower.contains("enoent") || lower.contains("file") ||
                lower.contains("path") -> "storage"
            lower.contains("exception") || lower.contains("crash") ||
                lower.contains("fatal") || lower.contains("error") ||
                lower.contains("failed") -> "runtime"
            else -> "other"
        }
    }

    fun summarizeLogs(
        lines: List<String>,
        harnessMessage: String? = null,
        phase: String? = null,
    ): DiagnosticsLogSummary {
        val errors = lines.count { ERROR_LINE.containsMatchIn(it) }
        val warnings = lines.count { WARN_LINE.containsMatchIn(it) }
        val lastErrorLine = lines.lastOrNull { ERROR_LINE.containsMatchIn(it) }
        val source = listOfNotNull(lastErrorLine, harnessMessage)
            .filter { it.isNotBlank() }
            .joinToString(" ")
            .ifBlank { null }
        val category = when {
            source != null -> classifyErrorCategory(source)
            phase != null && phase.equals("ERROR", ignoreCase = true) -> "runtime"
            else -> "none"
        }
        return DiagnosticsLogSummary(
            totalLines = lines.size,
            errorLines = errors,
            warningLines = warnings,
            recentErrorCategory = category,
        )
    }

    fun summarize(snapshot: DiagnosticsSnapshot): DiagnosticsSummary {
        val version = if (VERSION.matches(snapshot.appVersionName)) snapshot.appVersionName else "unknown"
        val platform = if (snapshot.platform == "macos" || snapshot.platform == "android") snapshot.platform else "unknown"
        val osVersion = if (OS_NAME.matches(snapshot.osVersion)) snapshot.osVersion else "unknown"
        val sdk = snapshot.sdk?.takeIf { SDK.matches(it) }
        val commit = snapshot.sourceCommit?.trim()?.takeIf { COMMIT.matches(it) }?.lowercase()
        val serverVersion = snapshot.serverVersion?.takeIf { VERSION.matches(it) }
        val serviceStatus = when {
            snapshot.serverReachable == true -> "connected"
            snapshot.serverReachable == false -> "not_answering"
            serverVersion != null -> "connected"
            else -> "unknown"
        }
        val logSummary = summarizeLogs(
            snapshot.recentLogLines,
            harnessMessage = snapshot.harnessMessage,
            phase = snapshot.harnessPhase,
        )
        return DiagnosticsSummary(
            appVersionName = version,
            appVersionCode = snapshot.appVersionCode,
            platform = platform,
            osVersion = osVersion,
            sdk = sdk,
            clientType = clientType(snapshot.byoOnly),
            sourceCommit = commit,
            serviceStatus = serviceStatus,
            serverVersion = serverVersion,
            recentErrorCategory = logSummary.recentErrorCategory,
            logSummary = logSummary,
        )
    }

    private fun jsonString(value: String?): String {
        if (value == null) return "null"
        val out = StringBuilder("\"")
        for (ch in value) {
            when (ch) {
                '\\' -> out.append("\\\\")
                '"' -> out.append("\\\"")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                else -> if (ch.code < 0x20 || ch.code == 0x7f) {
                    out.append("\\u").append(ch.code.toString(16).padStart(4, '0'))
                } else {
                    out.append(ch)
                }
            }
        }
        out.append('"')
        return out.toString()
    }

    fun summaryJson(snapshot: DiagnosticsSnapshot): String {
        val summary = summarize(snapshot)
        val log = summary.logSummary
        return buildString {
            append("{\n")
            append("  \"app\": \"openmausbot-android\",\n")
            append("  \"appVersionName\": ").append(jsonString(summary.appVersionName)).append(",\n")
            append("  \"appVersionCode\": ").append(summary.appVersionCode).append(",\n")
            append("  \"platform\": ").append(jsonString(summary.platform)).append(",\n")
            append("  \"osVersion\": ").append(jsonString(summary.osVersion)).append(",\n")
            append("  \"sdk\": ").append(jsonString(summary.sdk)).append(",\n")
            append("  \"clientType\": ").append(jsonString(summary.clientType)).append(",\n")
            append("  \"sourceCommit\": ").append(jsonString(summary.sourceCommit)).append(",\n")
            append("  \"serviceStatus\": ").append(jsonString(summary.serviceStatus)).append(",\n")
            append("  \"serverVersion\": ").append(jsonString(summary.serverVersion)).append(",\n")
            append("  \"recentErrorCategory\": ").append(jsonString(summary.recentErrorCategory)).append(",\n")
            append("  \"logSummary\": {\n")
            append("    \"totalLines\": ").append(log.totalLines).append(",\n")
            append("    \"errorLines\": ").append(log.errorLines).append(",\n")
            append("    \"warningLines\": ").append(log.warningLines).append(",\n")
            append("    \"recentErrorCategory\": ").append(jsonString(log.recentErrorCategory)).append("\n")
            append("  }\n")
            append("}\n")
        }
    }

    fun logsSummaryJson(snapshot: DiagnosticsSnapshot): String {
        val log = summarizeLogs(
            snapshot.recentLogLines,
            harnessMessage = snapshot.harnessMessage,
            phase = snapshot.harnessPhase,
        )
        return buildString {
            append("{\n")
            append("  \"totalLines\": ").append(log.totalLines).append(",\n")
            append("  \"errorLines\": ").append(log.errorLines).append(",\n")
            append("  \"warningLines\": ").append(log.warningLines).append(",\n")
            append("  \"recentErrorCategory\": ").append(jsonString(log.recentErrorCategory)).append("\n")
            append("}\n")
        }
    }

    fun previewMap(snapshot: DiagnosticsSnapshot): Map<String, Any?> {
        val summary = summarize(snapshot)
        return linkedMapOf(
            "appVersion" to summary.appVersionName,
            "buildNumber" to summary.appVersionCode,
            "platform" to summary.platform,
            "osVersion" to summary.osVersion,
            "sdk" to summary.sdk,
            "clientType" to summary.clientType,
            "sourceCommit" to summary.sourceCommit,
            "serviceStatus" to summary.serviceStatus,
            "serverVersion" to summary.serverVersion,
            "recentErrorCategory" to summary.recentErrorCategory,
        )
    }

    fun previewText(snapshot: DiagnosticsSnapshot): String {
        val summary = summarize(snapshot)
        return listOf(
            "Moze ${summary.appVersionName} (${summary.appVersionCode})",
            "Platform: ${summary.platform} ${summary.osVersion}" +
                (summary.sdk?.let { " · SDK $it" } ?: ""),
            "Client: ${summary.clientType}",
            "Source: ${summary.sourceCommit ?: "unavailable"}",
            "Service: ${summary.serviceStatus}" +
                (summary.serverVersion?.let { " · $it" } ?: ""),
            "Recent error: ${summary.recentErrorCategory}",
        ).joinToString("\n")
    }
}
