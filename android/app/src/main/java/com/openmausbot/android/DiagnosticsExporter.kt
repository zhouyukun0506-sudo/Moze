package com.openmausbot.android

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * A redacted diagnostic archive a person can actually send: only allowlisted
 * version, client, service-status and error-category summaries from
 * [DiagnosticsRedactor]. Raw logs, messages, credentials, device identifiers
 * and file paths are never copied into the archive. It is written to the app
 * cache and handed to the Android Share Sheet through [FileProvider], so no
 * storage permission is needed and nothing leaves the phone unasked.
 */
object DiagnosticsExporter {

    const val AUTHORITY_SUFFIX = ".files"
    const val AUTHORITY = BuildConfig.APPLICATION_ID + AUTHORITY_SUFFIX

    fun authority(context: Context): String = AUTHORITY

    fun build(context: Context): File {
        val env = AppEnv(context)
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val folder = File(env.cacheDir, "diagnostics")
        if (!folder.isDirectory) folder.mkdirs()
        val archive = File.createTempFile("openmausbot-android-$stamp-", ".zip", folder)
        try {
            writeArchive(context, env, archive)
        } catch (error: Throwable) {
            archive.delete()
            throw error
        }
        return archive
    }

    private fun snapshot(context: Context, env: AppEnv): DiagnosticsSnapshot {
        val status = runCatching { HarnessStatusStore.read(context) }.getOrNull()
        val health = runCatching { BackendClient.health(BackendClient.storedToken(context)) }.getOrNull()
        val workspacePath = runCatching {
            WorkspaceStore(context).active().dir.absolutePath
        }.getOrNull().orEmpty()
        val logLines = runCatching {
            env.tail(env.harnessLog, 80) + env.tail(env.serverLog, 80)
        }.getOrDefault(emptyList())
        return DiagnosticsSnapshot(
            appVersionName = BuildConfig.VERSION_NAME,
            appVersionCode = BuildConfig.VERSION_CODE.toLong(),
            platform = "android",
            osVersion = android.os.Build.VERSION.RELEASE.orEmpty(),
            sdk = android.os.Build.VERSION.SDK_INT.toString(),
            byoOnly = BuildConfig.BYO_LOCAL_LLM_ONLY,
            sourceCommit = DiagnosticsRedactor.sourceCommit(System.getenv()),
            serverVersion = health?.optString("version")?.takeIf { it.isNotBlank() },
            serverReachable = health != null,
            harnessPhase = status?.phase?.wire,
            harnessUpdatedAt = status?.updatedAt,
            harnessMessage = status?.message,
            recentLogLines = logLines,
            dataDir = env.dataDir.absolutePath,
            workspacePath = workspacePath,
            deviceManufacturer = android.os.Build.MANUFACTURER.orEmpty(),
            deviceModel = android.os.Build.MODEL.orEmpty(),
        )
    }

    /** Whitelisted, already-redacted diagnostics preview for the About screen. */
    fun preview(context: Context): Map<String, Any?> {
        val env = AppEnv(context)
        return DiagnosticsRedactor.previewMap(snapshot(context, env))
    }

    private fun writeArchive(context: Context, env: AppEnv, archive: File) {
        // Only allowlisted summaries are archived. Raw logs, status messages,
        // device names and file paths are never copied into the archive.
        val snapshot = snapshot(context, env)
        ZipOutputStream(archive.outputStream().buffered()).use { zip ->
            fun addText(name: String, text: String) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(text.toByteArray(Charsets.UTF_8))
                zip.closeEntry()
            }
            addText("summary.json", DiagnosticsRedactor.summaryJson(snapshot))
            addText("logs-summary.json", DiagnosticsRedactor.logsSummaryJson(snapshot))
        }
    }

    /** Shares a file through the app's FileProvider; false when no share target exists. */
    fun share(context: Context, file: File, mime: String, subject: String? = null): Boolean {
        if (!file.isFile) return false
        val uri: Uri = try {
            FileProvider.getUriForFile(context, authority(context), file)
        } catch (_: Throwable) {
            return false
        }
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            if (subject != null) putExtra(Intent.EXTRA_SUBJECT, subject)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            clipData = ClipData.newUri(context.contentResolver, file.name, uri)
        }
        return try {
            context.startActivity(Intent.createChooser(send, subject ?: "Share").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun exportAndShare(context: Context): String? {
        val archive = try {
            build(context)
        } catch (_: Throwable) {
            return null
        }
        return if (share(context, archive, "application/zip", "OpenMausBot diagnostics")) {
            archive.absolutePath
        } else {
            archive.absolutePath
        }
    }
}
