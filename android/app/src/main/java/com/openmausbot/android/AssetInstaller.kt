package com.openmausbot.android

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.ZipEntry
import java.util.zip.ZipFile

/**
 * Copies the APK's bundled runtime (`assets/app`, `assets/harnesses`,
 * `assets/cacert.pem`) into `filesDir` the first time a build is seen.
 *
 * It reads the APK's own zip entries rather than `AssetManager.list()`: AAPT
 * now keeps npm's `_`/dot directories (see app/build.gradle.kts), and walking
 * the zip guarantees every packaged file is written with its exact name and no
 * empty-directory guesswork.
 *
 * Two-phase parallel extraction (Milestone 12 cold-start optimization):
 *
 *   Phase 1 (CORE, synchronous): `assets/app` files, `assets/harnesses/android-
 *   mcp` files and `assets/cacert.pem` (~2.5k files) are extracted by WORKERS
 *   parallel worker threads, each opening its own read-only [ZipFile] on the
 *   APK (zip reads are thread-safe). When it finishes, the staged tree is
 *   swapped into place atomically, `.core-stamp.json` is written, and
 *   [install] returns — so [HarnessService] starts the Node server right
 *   away without waiting for the 18k harness files.
 *
 *   Phase 2 (HARNESS BACKGROUNDS): `assets/harnesses/dsh` and
 *   `assets/harnesses/opencode` extract in a second 4-thread pool into
 *   their own staging folder, swap atomically and write the full
 *   `.asset-stamp.json`. Callers that explicitly launch dsh/opencode can
 *   block on [awaitHarnessesReady] (a clean CountDownLatch) if Phase 2 has
 *   not finished yet.
 *
 *   Warm skip: when BOTH stamps match the current build and the runtime is
 *   present, [install] returns within milliseconds without touching the zip.
 *   A device killed mid-upgrade after Phase 1 completes runs ONLY Phase 2 on
 *   the next launch.
 *
 * Each worker thread reuses ONE 64 KB buffer (never one allocation per
 * entry: the previous 256 KB-per-entry loop thrashed GC across ~18k files).
 * The stamp is the APK versionCode plus the hash `scripts/sync-android-assets.sh`
 * writes into `assets/asset-manifest.json`.
 */
class AssetInstaller(private val context: Context) {

    data class Result(val installed: Boolean, val files: Int, val bytes: Long)

    private data class Manifest(val versionCode: Int, val hash: String, val fileCount: Int, val totalBytes: Long, val versionName: String)

    private val harnessesLatch = CountDownLatch(1)

    /** True once Phase 2 (dsh + opencode) is staged and swapped in. */
    @Volatile private var harnessesReady = false

    fun install(
        log: (String) -> Unit,
        progress: (copied: Int, total: Int) -> Unit,
        cancelled: () -> Boolean = { false },
    ): Result {
        active = this
        val env = AppEnv(context)
        val manifest = readManifest()
        val coreStamp = File(env.filesDir, CORE_STAMP)
        val fullStamp = File(env.filesDir, FULL_STAMP)

        val warmFull = manifest != null && isCurrent(fullStamp, manifest) && runtimePresent(env)
        if (warmFull) {
            harnessesReady = true
            harnessesLatch.countDown()
            return Result(installed = false, files = manifest!!.fileCount, bytes = manifest.totalBytes)
        }

        val warmCore = manifest != null && isCurrent(coreStamp, manifest) && corePresent(env)
        val apk = File(context.applicationInfo.sourceDir)
        if (!apk.isFile) throw IOException("Cannot read this APK at ${apk.absolutePath}")

        val copied = IntArray(1)
        val bytes = LongArray(1)
        if (warmCore) {
            log("core runtime already current; extracting harnesses in the background")
            copied[0] = manifest!!.fileCount
            bytes[0] = manifest.totalBytes
        } else {
            if (manifest != null && manifest.totalBytes > 0) {
                val needed = manifest.totalBytes + manifest.totalBytes / 5 + 64L * 1024 * 1024
                if (env.filesDir.usableSpace in 1 until needed) {
                    throw IOException(
                        "Not enough free storage: ${env.filesDir.usableSpace / (1024 * 1024)} MB available, " +
                            "${needed / (1024 * 1024)} MB needed. Free space and try again.",
                    )
                }
            }

            try {
                // ---- Phase 1: core runtime (app + android-mcp + cacert.pem) ----
                val coreResult = extractParallel(
                    apk = apk,
                    staging = File(env.filesDir, ".asset-staging"),
                    filter = { name ->
                        name.startsWith("assets/app/") ||
                            name.startsWith("assets/harnesses/android-mcp/") ||
                            name == "assets/cacert.pem"
                    },
                    log = log,
                    progress = progress,
                    cancelled = cancelled,
                )
                val staging = File(env.filesDir, ".asset-staging")
                replaceDirectory(File(staging, "app"), env.appDir, log)
                replaceDirectory(File(File(staging, "harnesses"), "android-mcp"), env.harnessesDir.resolve("android-mcp"), log)
                replaceFile(File(staging, "cacert.pem"), env.cacert)
                if (!corePresent(env)) throw IOException("Core extraction finished but the runtime is incomplete")
                writeStamp(coreStamp, manifest ?: Manifest(BuildConfig.VERSION_CODE, "unknown", coreResult.first, coreResult.second, BuildConfig.VERSION_NAME))
                log("core runtime extracted: ${coreResult.first} files (${coreResult.second / (1024 * 1024)} MB); server can start now")
                copied[0] = coreResult.first
                bytes[0] = coreResult.second
            } finally {
                File(env.filesDir, ".asset-staging").deleteRecursively()
            }
        }

        if (BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI) {
            // Community has no second asset tier. Stale private installs or user
            // terminal packages are not part of the packaged app runtime.
            if (manifest != null) writeStamp(fullStamp, manifest)
            harnessesReady = true
            harnessesLatch.countDown()
            return Result(installed = !warmCore, files = copied[0], bytes = bytes[0])
        }

        // ---- Phase 2: dsh + opencode in the background ----
        val needPhase2 = !warmCore || !isCurrent(fullStamp, manifest ?: return Result(installed = true, files = copied[0], bytes = bytes[0])) || !harnessesPresent(env)
        if (needPhase2) {
            startHarnessesPhase(apk, log)
        } else {
            harnessesReady = true
            harnessesLatch.countDown()
        }
        log("harness extraction continues in the background; awaiting server start")
        return Result(installed = true, files = copied[0], bytes = bytes[0])
    }

    /** Blocks until Phase 2 (dsh + opencode) is swapped in, or the timeout passes. */
    fun awaitHarnessesReady(timeoutMs: Long): Boolean {
        if (harnessesReady) return true
        harnessesLatch.await(timeoutMs, TimeUnit.MILLISECONDS)
        return harnessesReady
    }

    /**
     * Phase 2: dsh + opencode, four workers, own staging dir, atomic swap,
     * then the full stamp. Runs on its own daemon threads; a process kill
     * simply resumes next launch (Phase 1 stamp survives).
     */
    private fun startHarnessesPhase(apk: File, log: (String) -> Unit) {
        val env = AppEnv(context)
        val manifest = readManifest()
        val pool = Executors.newFixedThreadPool(WORKERS) { runnable ->
            Thread(runnable, "omb-asset-harnesses").apply { isDaemon = true }
        }
        pool.execute {
            try {
                val staging = File(env.filesDir, ".asset-staging-h")
                try {
                    val result = extractParallel(
                        apk = apk,
                        staging = staging,
                        filter = { name ->
                            name.startsWith("assets/harnesses/dsh/") || name.startsWith("assets/harnesses/opencode/")
                        },
                        log = log,
                        progress = { _, _ -> },
                        cancelled = { false },
                    )
                    replaceDirectory(File(File(staging, "harnesses"), "dsh"), env.harnessesDir.resolve("dsh"), log)
                    replaceDirectory(File(File(staging, "harnesses"), "opencode"), env.harnessesDir.resolve("opencode"), log)
                    if (!harnessesPresent(env)) throw IOException("Harness extraction finished but dsh/opencode are incomplete")
                    writeStamp(
                        File(env.filesDir, FULL_STAMP),
                        manifest ?: Manifest(BuildConfig.VERSION_CODE, "unknown", result.first, result.second, BuildConfig.VERSION_NAME),
                    )
                    log("harnesses extracted: ${result.first} files (${result.second / (1024 * 1024)} MB)")
                } finally {
                    staging.deleteRecursively()
                }
            } catch (t: Throwable) {
                log("harness extraction failed: ${t.message ?: t.javaClass.simpleName}")
            } finally {
                harnessesReady = true
                harnessesLatch.countDown()
                pool.shutdown()
            }
        }
    }

    /**
     * The shared 4-worker zip extractor. Every worker opens its OWN read-only
     * [ZipFile] on the APK (ZipFile reads are thread-safe across instances),
     * and reuses a single 64 KB buffer for every entry it copies — one small
     * allocation per thread instead of ~18k per-entry allocations.
     */
    private fun extractParallel(
        apk: File,
        staging: File,
        filter: (String) -> Boolean,
        log: (String) -> Unit,
        progress: (copied: Int, total: Int) -> Unit,
        cancelled: () -> Boolean,
    ): Pair<Int, Long> {
        if (staging.exists() && !staging.deleteRecursively()) {
            throw IOException("Cannot clear ${staging.absolutePath}")
        }
        if (!staging.mkdirs()) throw IOException("Cannot create ${staging.absolutePath}")

        // Snapshot the entry list once on the caller thread (ZipFile.name uses
        // its central directory; share only the immutable list, never the
        // ZipFile itself across workers).
        val entries: List<ZipEntry> = ZipFile(apk).use { zip ->
            zip.entries().asSequence().filter { !it.isDirectory && filter(it.name) }.toList()
        }
        if (entries.isEmpty()) throw IOException("This APK carries no matching runtime assets")
        val total = entries.size
        val copied = AtomicInteger(0)
        val bytes = AtomicLong(0)
        val failure = AtomicBoolean(false)
        val pool: ExecutorService = Executors.newFixedThreadPool(WORKERS) { runnable ->
            Thread(runnable, "omb-asset-worker").apply { isDaemon = true }
        }
        try {
            for (worker in 0 until WORKERS) {
                pool.execute {
                    // One 64 KB buffer per WORKER THREAD, reused for every
                    // entry — fixes the per-entry allocation that previously
                    // churned hundreds of MB of garbage across the 4.7 GB run.
                    val buffer = ByteArray(BUFFER_SIZE)
                    try {
                        ZipFile(apk).use { zip ->
                            var index = worker
                            while (index < total) {
                                if (cancelled()) throw IOException("extraction cancelled")
                                val entry = entries[index]
                                val destination = File(staging, entry.name.removePrefix("assets/"))
                                destination.parentFile?.let { parent ->
                                    // Parallel workers race on shared parents:
                                    // mkdirs can lose to another thread that
                                    // created it in between — re-check.
                                    if (!parent.isDirectory && !parent.mkdirs() && !parent.isDirectory) {
                                        throw IOException("Cannot create ${parent.absolutePath}")
                                    }
                                }
                                zip.getInputStream(entry).use { input ->
                                    FileOutputStream(destination).use { output ->
                                        while (true) {
                                            val read = input.read(buffer)
                                            if (read < 0) break
                                            output.write(buffer, 0, read)
                                            bytes.addAndGet(read.toLong())
                                        }
                                    }
                                }
                                val done = copied.incrementAndGet()
                                if (done % 200 == 0 || done == total) {
                                    try {
                                        progress(done, total)
                                    } catch (_: Throwable) {
                                    }
                                }
                                index += WORKERS
                            }
                        }
                    } catch (t: Throwable) {
                        failure.set(true)
                        log("asset worker failed: ${t.message ?: t.javaClass.simpleName}")
                    }
                }
            }
        } finally {
            pool.shutdown()
        }
        pool.awaitTermination(3, TimeUnit.HOURS)
        if (failure.get()) throw IOException("extraction worker failed")
        return copied.get() to bytes.get()
    }

    /** Core subset only (server can boot): app + android-mcp + cacert. */
    private fun corePresent(env: AppEnv): Boolean =
        env.serverEntry.isFile && env.distDir.isDirectory && env.bootstrap.isFile && env.cacert.length() > 0 &&
            env.androidMcpServer.isFile && (!BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI ||
            (env.appDir.resolve("npm/moze-npm.cjs").isFile && env.appDir.resolve("npm/moze-npx.cjs").isFile))

    /** Everything: core + dsh + opencode. */
    private fun runtimePresent(env: AppEnv): Boolean =
        corePresent(env) && (BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI || harnessesPresent(env))

    private fun harnessesPresent(env: AppEnv): Boolean = env.dshEntry.isFile && env.opencodeEntry.isFile

    private fun isCurrent(stamp: File, manifest: Manifest): Boolean = try {
        if (!stamp.isFile) false else {
            val json = JSONObject(stamp.readText())
            json.optInt("versionCode", -1) == manifest.versionCode &&
                json.optString("assetHash") == manifest.hash
        }
    } catch (_: Throwable) {
        false
    }

    private fun writeStamp(stamp: File, manifest: Manifest) {
        val json = JSONObject().apply {
            put("versionCode", manifest.versionCode)
            put("versionName", manifest.versionName)
            put("assetHash", manifest.hash)
            put("fileCount", manifest.fileCount)
            put("totalBytes", manifest.totalBytes)
            put("installedAt", System.currentTimeMillis())
        }
        val temp = File(stamp.parentFile, "${stamp.name}.tmp")
        temp.writeText(json.toString())
        if (!temp.renameTo(stamp)) {
            stamp.delete()
            temp.renameTo(stamp)
        }
    }

    private fun readManifest(): Manifest? {
        return try {
            val text = context.assets.open("asset-manifest.json").bufferedReader().use { it.readText() }
            val json = JSONObject(text)
            Manifest(
                versionCode = json.optInt("versionCode", -1),
                hash = json.optString("assetHash", ""),
                fileCount = json.optInt("fileCount", -1),
                totalBytes = json.optLong("totalBytes", -1),
                versionName = json.optString("versionName", ""),
            )
        } catch (_: Throwable) {
            null
        }
    }

    private fun replaceDirectory(staged: File, target: File, log: (String) -> Unit) {
        if (!staged.isDirectory) throw IOException("Missing staged directory ${staged.absolutePath}")
        // The swap needs the target's parent to exist (e.g. files/harnesses
        // does not exist until the first android-mcp/dsh install).
        target.parentFile?.let { parent -> if (!parent.isDirectory && !parent.mkdirs()) throw IOException("Cannot create ${parent.absolutePath}") }
        val previous = File(target.parentFile, "${target.name}.old-${System.currentTimeMillis()}")
        if (target.exists() && !target.renameTo(previous)) {
            throw IOException("Cannot move ${target.absolutePath} aside")
        }
        if (!staged.renameTo(target)) {
            // Put the old tree back: a boot must never see no app at all.
            if (previous.exists()) previous.renameTo(target)
            throw IOException("Cannot install ${target.absolutePath}")
        }
        if (previous.exists()) {
            val removed = previous.deleteRecursively()
            if (!removed) log("warning: could not fully remove ${previous.absolutePath}")
        }
    }

    private fun replaceFile(staged: File, target: File) {
        if (!staged.isFile) throw IOException("Missing staged file ${staged.absolutePath}")
        val temp = File(target.parentFile, "${target.name}.new")
        staged.copyTo(temp, overwrite = true)
        if (!temp.renameTo(target)) {
            target.delete()
            if (!temp.renameTo(target)) throw IOException("Cannot install ${target.absolutePath}")
        }
    }

    companion object {
        private const val CORE_STAMP = ".core-stamp.json"
        private const val FULL_STAMP = ".asset-stamp.json"
        private const val WORKERS = 4
        private const val BUFFER_SIZE = 64 * 1024

        /** The installer of the current boot (awaitHarnessesReady targets Phase 2 of the latest install). */
        @Volatile private var active: AssetInstaller? = null

        /**
         * Static helper: cleanly blocks on the latest installer's Phase 2
         * (dsh/opencode) latch. Returns true immediately when the harnesses
         * are already in place (warm skip or nothing running).
         */
        @JvmStatic
        fun awaitHarnessesReadyGlobal(timeoutMs: Long): Boolean {
            val installer = active ?: return true
            return installer.awaitHarnessesReady(timeoutMs)
        }
    }
}
