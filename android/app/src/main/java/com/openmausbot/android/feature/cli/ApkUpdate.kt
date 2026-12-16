package com.openmausbot.android.feature.cli

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import com.openmausbot.android.BuildConfig
import com.openmausbot.android.DiagnosticsExporter
import java.io.File
import java.security.MessageDigest

/**
 * The update channel for the native CLIs (Codex, dsh, opencode, Node).
 *
 * Those executables ship inside the APK, so the only honest update path is a
 * new APK. This class lets the person hand the app an APK they chose, verifies
 * that it is the same package signed by the same certificate and strictly
 * newer, and only then hands it to the system package installer. It never
 * downloads anything, never mutates the installed app itself and never claims
 * a successful update: the OS installer and the person make that decision.
 */
class ApkUpdate(context: Context) {

    private val appContext = context.applicationContext
    private val packageManager: PackageManager = appContext.packageManager

    data class AppInfo(
        val packageName: String,
        val versionName: String,
        val versionCode: Long,
        val signerSha256: List<String>,
        val installer: String,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "packageName" to packageName,
            "versionName" to versionName,
            "versionCode" to versionCode,
            "signerSha256" to signerSha256,
            "shortSigner" to signerSha256.map { CliCore.shortDigest(it) },
            "installer" to installer,
        )
    }

    data class Candidate(
        val ok: Boolean,
        val reason: String?,
        val packageName: String,
        val versionName: String,
        val versionCode: Long,
        val signerSha256: List<String>,
        val sameSigner: Boolean,
        val newer: Boolean,
        val bytes: Long,
        val path: File?,
        val digest: String? = null,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "ok" to ok,
            "reason" to reason,
            "packageName" to packageName,
            "versionName" to versionName,
            "versionCode" to versionCode,
            "signerSha256" to signerSha256,
            "shortSigner" to signerSha256.map { CliCore.shortDigest(it) },
            "sameSigner" to sameSigner,
            "newer" to newer,
            "bytes" to bytes,
        )
    }

    fun installed(): AppInfo {
        val info = packageManager.getPackageInfo(appContext.packageName, packageFlags())
        return AppInfo(
            packageName = appContext.packageName,
            versionName = info.versionName ?: BuildConfig.VERSION_NAME,
            versionCode = PackageInfoCompat.getLongVersionCode(info),
            signerSha256 = signerDigests(info),
            installer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                runCatching {
                    packageManager.getInstallSourceInfo(appContext.packageName).installingPackageName
                }.getOrNull()?.takeIf { it.isNotBlank() } ?: "unknown"
            } else {
                "unknown"
            },
        )
    }

    /**
     * Copies the chosen APK into the app's cache (the provider already exposes
     * `cache/diagnostics/`, so no new manifest path is needed) and inspects it
     * without executing anything.
     */
    fun inspect(uri: Uri): Candidate {
        val folder = File(appContext.cacheDir, "diagnostics/apk-update")
        if (!folder.isDirectory && !folder.mkdirs()) {
            return rejected("The update folder could not be created.")
        }
        val target = File(folder, "candidate.apk")
        runCatching { target.delete() }
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        try {
            val input = appContext.contentResolver.openInputStream(uri)
                ?: return rejected("The selected APK could not be opened.")
            input.use { source ->
                target.outputStream().buffered().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = source.read(buffer)
                        if (read <= 0) break
                        total += read
                        if (total > MAX_APK_BYTES) {
                            target.delete()
                            return rejected("That file is larger than 400 MiB and is not treated as this app's update.")
                        }
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                    }
                }
            }
        } catch (error: Exception) {
            target.delete()
            return rejected("The selected file could not be copied: ${error.message ?: error.javaClass.simpleName}")
        }
        if (total == 0L) {
            target.delete()
            return rejected("The selected file is empty.")
        }
        val candidateInfo = try {
            packageManager.getPackageArchiveInfo(target.absolutePath, packageFlags())
        } catch (_: Throwable) {
            null
        } ?: run {
            target.delete()
            return rejected("That file is not a readable Android APK.")
        }
        val installedInfo = installed()
        val candidatePackage = candidateInfo.packageName.orEmpty()
        val signers = signerDigests(candidateInfo)
        val candidateVersionCode = PackageInfoCompat.getLongVersionCode(candidateInfo)
        val candidateVersionName = candidateInfo.versionName ?: ""
        val sameSigner = CliCore.sameSigner(signers, installedInfo.signerSha256)
        val newer = CliCore.isNewer(candidateVersionCode, installedInfo.versionCode)
        val base = Candidate(
            ok = false,
            reason = null,
            packageName = candidatePackage,
            versionName = candidateVersionName,
            versionCode = candidateVersionCode,
            signerSha256 = signers,
            sameSigner = sameSigner,
            newer = newer,
            bytes = total,
            path = target,
            digest = CliCore.hex(digest.digest()),
        )
        return when {
            candidatePackage != appContext.packageName ->
                base.copy(reason = "This APK is for \"$candidatePackage\", not \"${appContext.packageName}\".")
            !sameSigner ->
                base.copy(reason = "This APK was signed by a different certificate. Installing it would be refused and is not offered.")
            !newer ->
                base.copy(reason = "The installed version (${installedInfo.versionName}, code ${installedInfo.versionCode}) is not older than this APK (${candidateVersionName.ifBlank { "?" }}, code $candidateVersionCode).")
            else -> base.copy(ok = true)
        }
    }

    /** True when Android will let this app hand an APK to the package installer. */
    fun canInstallPackages(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()

    /** Opens the per-app "install unknown apps" screen; the person grants it. */
    fun openInstallSettings(): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            appContext.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${appContext.packageName}"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } else {
            false
        }
    } catch (_: Throwable) {
        false
    }

    /**
     * Hands a verified APK to the system installer. Returns true when the
     * installer activity was launched (the person still confirms there).
     */
    fun launchInstaller(file: File): Boolean {
        if (!file.isFile) return false
        if (!canInstallPackages()) return false
        val uri: Uri = try {
            FileProvider.getUriForFile(appContext, DiagnosticsExporter.authority(appContext), file)
        } catch (_: Throwable) {
            return false
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            clipData = ClipData.newUri(appContext.contentResolver, file.name, uri)
        }
        return try {
            appContext.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    /** Removes a stale candidate; never touches the installed app. */
    fun discard() {
        runCatching { File(appContext.cacheDir, "diagnostics/apk-update/candidate.apk").delete() }
    }

    private fun rejected(reason: String): Candidate = Candidate(
        ok = false,
        reason = reason,
        packageName = "",
        versionName = "",
        versionCode = 0,
        signerSha256 = emptyList(),
        sameSigner = false,
        newer = false,
        bytes = 0,
        path = null,
    )

    private fun packageFlags(): Int {
        var flags = PackageManager.GET_META_DATA
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            flags = flags or PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            flags = flags or PackageManager.GET_SIGNATURES
        }
        return flags
    }

    private fun signerDigests(info: PackageInfo): List<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        } ?: return emptyList()
        return signatures.mapNotNull { signature ->
            runCatching { CliCore.sha256(signature.toByteArray()) }.getOrNull()
        }.distinct().sorted()
    }

    private companion object {
        const val MAX_APK_BYTES = 400L * 1024 * 1024
    }
}
