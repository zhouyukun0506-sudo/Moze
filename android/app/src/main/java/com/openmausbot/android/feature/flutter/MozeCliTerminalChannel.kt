package com.openmausbot.android.feature.flutter

import android.app.Activity
import android.content.Intent
import com.openmausbot.android.AppEnv
import com.openmausbot.android.BuildConfig
import com.openmausbot.android.feature.cli.ApkUpdate
import com.openmausbot.android.feature.cli.CliCore
import com.openmausbot.android.feature.cli.CliTerminalEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import org.json.JSONObject

/**
 * The dedicated Android-only channel behind Settings → Tools and data →
 * Terminal & CLI (`com.openmausbot.android/cli-tools`).
 *
 * It is deliberately separate from the shared `.../frontend` channel: the
 * terminal, local JS CLI installs and the APK upgrade path have no macOS
 * counterpart, so keeping them here leaves the shared Flutter channel contract
 * (verified by `scripts/check-channel-parity.py`) untouched.
 */
internal class MozeCliTerminalChannel(private val activity: Activity) {

    // Built lazily so a full/read-only data dir surfaces as a channel error in
    // the page instead of taking the Flutter engine down during startup.
    private val engine by lazy { CliTerminalEngine.shared(activity.applicationContext) }
    private val store get() = engine.store
    private val apk by lazy { ApkUpdate(activity.applicationContext) }

    private val shell = com.openmausbot.android.feature.cli.InteractiveShell(activity)
    // One lifecycle-bound pool per channel instance; dispose() shuts it down so
    // destroyed activities do not leave threads behind across engine restarts.
    private val worker = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "moze-cli-channel").apply { isDaemon = true }
    }
    @Volatile private var disposed = false
    private var pendingScriptPick: MethodChannel.Result? = null
    private var pendingApkPick: MethodChannel.Result? = null
    @Volatile private var pendingApkFile: File? = null
    @Volatile private var pendingApkDigest: String? = null

    fun relaySnapshot(id: String?): Map<String, Any?> = shell.relaySnapshot(id)
    fun relayInput(id: String, text: String, gate: () -> Unit) = shell.relayInput(id, text, gate)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            runCatching { result.error("cli_disposed", "The terminal window was closed.", null) }
            return
        }
        when (call.method) {
            "engineSetup" -> background(result) { EngineSetupBridge.perform(activity,call) }
            "ptyStart" -> background(result) {
                shell.start(call.argument<String>("cwd").orEmpty(), call.argument<Int>("columns") ?: 48,
                    call.argument<Int>("rows") ?: 24)
            }
            "ptyResume" -> result.success(shell.canResume(call.argument<String>("id").orEmpty()))
            "ptyRead" -> background(result) {
                shell.read(call.argument<String>("id").orEmpty(), call.argument<Number>("sequence")?.toLong())
            }
            "ptyInput" -> {
                try {
                    shell.input(call.argument<String>("id").orEmpty(),call.argument<ByteArray>("data"),
                        call.argument<Int>("columns") ?: 48,call.argument<Int>("rows") ?: 24)
                    result.success(null)
                } catch (_: java.util.concurrent.RejectedExecutionException) {
                    result.error("pty_busy", "Input was not queued. Check the terminal before retrying.", null)
                } catch (_: IllegalStateException) {
                    result.error("pty_closed", "This terminal has closed.", null)
                } catch (_: IllegalArgumentException) {
                    result.error("pty_size", "Input is too large.", null)
                }
            }
            "ptyStop" -> {
                shell.stop(call.argument<String>("id").orEmpty())
                result.success(null)
            }
            "getTerminalState" -> background(result) { terminalState() }
            "getNpmInventory" -> background(result) {
                npmInventory(call.argument<String>("cwd").orEmpty())
            }
            "getBundledClis" -> background(result) { bundledClis() }
            "listCliTools" -> background(result) { listCliTools() }
            "terminalHistory" -> background(result) { mapOf("items" to engine.historySnapshot()) }
            "clearTerminalHistory" -> {
                engine.clearHistory()
                result.success(null)
            }
            "runCommand" -> run(result, call)
            "cancelCommand" -> result.success(mapOf("cancelled" to engine.cancel()))
            "pickJsCli" -> pickScript(result)
            "installJsCli" -> installScript(result, call)
            "removeJsCli" -> removeScript(result, call)
            "pickApkForUpdate" -> pickApk(result)
            "installPickedApk" -> installPicked(result, call)
            "openInstallSettings" -> result.success(mapOf("opened" to apk.openInstallSettings()))
            else -> result.notImplemented()
        }
    }

    /** Called from [FlutterHomeActivity.onActivityResult]; true when consumed. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_PICK_SCRIPT) {
            val result = pendingScriptPick ?: return true
            pendingScriptPick = null
            val uri = data?.data?.takeIf { resultCode == Activity.RESULT_OK }
            if (uri == null) {
                result.success(mapOf("picked" to false))
                return true
            }
            background(result) {
                store.cleanupStaging()
                val staged = try {
                    store.stage(uri, null)
                } catch (error: Exception) {
                    return@background mapOf(
                        "picked" to true,
                        "ok" to false,
                        "reason" to (error.message ?: "The script could not be staged."),
                    )
                }
                val syntaxError = engine.verifySyntax(staged.file)
                if (syntaxError != null) {
                    runCatching { store.loadStaged(staged.token)?.file?.parentFile?.deleteRecursively() }
                    mapOf("picked" to true, "ok" to false, "reason" to syntaxError)
                } else {
                    val response = LinkedHashMap<String, Any?>()
                    response["picked"] = true
                    response["ok"] = true
                    response["verifiedSyntax"] = true
                    response.putAll(staged.toMap())
                    response
                }
            }
            return true
        }
        if (requestCode == REQUEST_PICK_APK) {
            val result = pendingApkPick ?: return true
            pendingApkPick = null
            val uri = data?.data?.takeIf { resultCode == Activity.RESULT_OK }
            if (uri == null) {
                result.success(mapOf("picked" to false))
                return true
            }
            background(result) {
                val candidate = apk.inspect(uri)
                pendingApkFile = if (candidate.ok) candidate.path else null
                pendingApkDigest = if (candidate.ok) candidate.digest else null
                if (!candidate.ok) apk.discard()
                val response = LinkedHashMap<String, Any?>()
                response["picked"] = true
                response.putAll(candidate.toMap())
                response
            }
            return true
        }
        return false
    }

    /** Fails any picker still waiting and stops background work when the hosting activity goes away. */
    fun dispose() {
        if (disposed) return
        disposed = true
        shell.dispose()
        pendingScriptPick?.let {
            pendingScriptPick = null
            runCatching { it.error("cli_disposed", "The terminal window was closed.", null) }
        }
        pendingApkPick?.let {
            pendingApkPick = null
            runCatching { it.error("cli_disposed", "The terminal window was closed.", null) }
        }
        pendingApkFile = null
        pendingApkDigest = null
        runCatching { worker.shutdownNow() }
    }

    // ------------------------------------------------------------------ state

    private fun terminalState(): Map<String, Any?> = mapOf(
        "app" to apk.installed().toMap(),
        "workDirs" to engine.workDirs(),
        "running" to engine.isRunning(),
        "canInstallPackages" to apk.canInstallPackages(),
        "limits" to mapOf(
            "maxOutputBytes" to CliCore.MAX_OUTPUT_BYTES,
            "historyLimit" to CliCore.MAX_HISTORY,
            "defaultTimeoutMs" to CliCore.DEFAULT_TIMEOUT_MS,
            "minTimeoutMs" to CliCore.MIN_TIMEOUT_MS,
            "maxTimeoutMs" to CliCore.MAX_TIMEOUT_MS,
        ),
    )

    /**
     * The bundled executables are APK-managed, so their version is whatever the
     * installed APK shipped; the label says so instead of pretending npm can
     * update them.
     */
    private fun bundledClis(): Map<String, Any?> {
        val env = AppEnv(activity.applicationContext)
        val entries = listOf(
            Triple("node", "Node.js", env.nodeBinary),
            Triple("npm", "npm", File(env.binDir, "npm")),
            Triple("npx", "npx", File(env.binDir, "npx")),
        ) + if (BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI) emptyList() else listOf(
            Triple("codex", "Codex", File(env.nativeLibDir, "libcodex.so")),
            Triple("dsh", "dsh", File(env.nativeLibDir, "libdsh_cli.so")),
            Triple("opencode", "opencode", File(env.nativeLibDir, "libopencode_cli.so")),
        )
        // ConcurrentHashMap rejects null values, so "" means "no answer".
        val versions = java.util.concurrent.ConcurrentHashMap<String, String>()
        val cliEngine = engine
        val deadline = System.nanoTime() + BUNDLED_VERSION_DEADLINE_MS * 1_000_000L
        val threads = entries.mapNotNull { (id, _, path) ->
            if (!path.isFile) return@mapNotNull null
            Thread({
                versions[id] = runCatching {
                    cliEngine.bundledVersion(path, timeoutMs = BUNDLED_VERSION_PROBE_MS)
                }.getOrNull().orEmpty()
            }, "moze-cli-version-$id").apply {
                isDaemon = true
                start()
            }
        }
        // All version probes run together under one overall deadline, instead
        // of waiting a fresh 9 s per executable (up to 54 s for six of them).
        for (thread in threads) {
            val remainingMs = (deadline - System.nanoTime()) / 1_000_000L
            if (remainingMs <= 0L) break
            runCatching { thread.join(remainingMs) }
        }
        val items = entries.map { (id, label, path) ->
            val version = versions[id].orEmpty().ifEmpty {
                if (path.isFile) "did not answer in time" else "not bundled in this APK"
            }
            mapOf(
                "id" to id,
                "label" to label,
                "version" to version,
                "available" to path.isFile,
                "managedBy" to "apk",
                "path" to path.name,
            )
        }
        return mapOf("items" to items, "app" to apk.installed().toMap(),
            "optionalCliTerminalOnly" to BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI)
    }

    /** Only return public package coordinates, never scripts, registry URLs,
     * credentials, or arbitrary metadata. No package code or network calls.
     * This is a bounded compatibility hint, not a successful launch probe. */
    private fun npmInventory(path: String): Map<String, Any?> {
        val env = AppEnv(activity.applicationContext)
        val dirs = engine.workDirs()
        val project = (if (path.isBlank()) dirs.firstOrNull { it["id"] == "workspace" }
            else dirs.firstOrNull { it["path"] == path })?.get("path") as? String
        val items = mutableListOf<Map<String, String>>()
        var partial = false
        val validName = Regex("""(?:@[a-z0-9][a-z0-9_.-]*/)?[a-z0-9][a-z0-9_.-]*""")
        val validVersion = Regex("""[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9a-zA-Z.-]+)*""")
        fun scan(root: File, scope: String) {
            if (!root.exists()) return
            if (!root.isDirectory || root.canonicalFile != root.absoluteFile ||
                !(CliCore.isWithin(env.filesDir, root) || CliCore.isWithin(env.tmpDir, root))) {
                partial = true
                return
            }
            var remaining = 160
            var budget = 2 * 1024 * 1024
            fun visit(dir: File, prefix: String) {
                java.nio.file.Files.newDirectoryStream(dir.toPath()).use { list ->
                    for (entry in list) {
                        if (--remaining < 0 || budget <= 0) { partial = true; break }
                        val pkg = entry.toFile()
                        if (pkg.name.startsWith(".")) continue
                        if (!java.nio.file.Files.isDirectory(entry, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
                            if (java.nio.file.Files.isSymbolicLink(entry)) partial = true
                            continue
                        }
                        if (prefix.isEmpty() && pkg.name.startsWith("@")) {
                            visit(pkg, pkg.name + "/")
                            continue
                        }
                        val name = prefix + pkg.name
                        if (name.length > 214 || !validName.matches(name)) continue
                        runCatching {
                            val file = File(pkg, "package.json")
                            require(file.isFile && file.canonicalFile == file.absoluteFile &&
                                file.length() in 1L..minOf(131072, budget).toLong())
                            val bytes = ByteArray(file.length().toInt().coerceIn(1, minOf(131072, budget)))
                            budget -= bytes.size
                            java.io.DataInputStream(file.inputStream()).use { it.readFully(bytes) }
                            val manifest = JSONObject(bytes.toString(Charsets.UTF_8))
                            require(manifest.optString("name") == name)
                            val version = manifest.optString("version")
                            require(version.length <= 80 && validVersion.matches(version))
                            val bin = manifest.opt("bin")
                            val executable = (bin as? String) ?: (bin as? JSONObject)?.let {
                                if (it.length() == 1) it.optString(it.keys().next()) else null
                            }
                            val header = executable?.let {
                                val code = File(pkg, it)
                                if (!code.isFile || !CliCore.isWithin(pkg, code) ||
                                    code.absoluteFile.normalize() != code.canonicalFile) return@let ""
                                val head = ByteArray(128)
                                val n = code.inputStream().use { stream -> stream.read(head) }
                                if (n < 1) "" else String(head, 0, n, Charsets.UTF_8).substringBefore('\n')
                            }.orEmpty()
                            val scripts = manifest.optJSONObject("scripts")
                            val lifecycle = listOf("preinstall", "install", "postinstall")
                                .mapNotNull { scripts?.optString(it)?.takeIf(String::isNotBlank) }
                            val kind = when {
                                manifest.optBoolean("gypfile") || File(pkg, "binding.gyp").isFile ||
                                    header.startsWith("\u007fELF") ||
                                    lifecycle.any { "node-gyp" in it || "prebuild-install" in it } -> "native"
                                header.startsWith("#!") && "node" !in header -> "external"
                                (manifest.optJSONObject("dependencies")?.length() ?: 0) == 0 &&
                                    (manifest.optJSONObject("optionalDependencies")?.length() ?: 0) == 0 &&
                                    lifecycle.isEmpty() && header.startsWith("#!") && "node" in header -> "js"
                                else -> "unknown"
                            }
                            items.add(mapOf("name" to name, "version" to version, "scope" to scope, "kind" to kind))
                        }.onFailure { partial = true }
                    }
                }
            }
            visit(root, "")
        }
        runCatching {
            val global = CliCore.globalNpmInventoryRoot(env.filesDir)
            if (global == null) partial = true else scan(global, "global")
        }.onFailure { partial = true }
        if (project != null) {
            runCatching { scan(File(project, "node_modules"), "project") }.onFailure { partial = true }
        } else partial = true
        return mapOf("items" to items.sortedBy { it["name"] }, "partial" to partial)
    }

    private fun listCliTools(): Map<String, Any?> = mapOf(
        "items" to store.list().map { it.toMap() },
        "reserved" to CliCore.RESERVED_TOOL_NAMES.sorted(),
        "maxScriptBytes" to 2L * 1024 * 1024,
    )

    // ------------------------------------------------------------------- run

    private fun run(result: MethodChannel.Result, call: MethodCall) {
        val command = call.argument<String>("command").orEmpty()
        val cwd = call.argument<String>("cwd").orEmpty()
        val timeout = call.argument<Number>("timeoutMs")?.toInt()
        background(result) {
            try {
                engine.run(command, cwd, timeout)
            } catch (busy: CliTerminalEngine.BusyException) {
                throw Busy(busy.message ?: "A command is already running.")
            }
        }
    }

    private class Busy(message: String) : Exception(message)

    // --------------------------------------------------------------- scripts

    private fun pickScript(result: MethodChannel.Result) {
        if (pendingScriptPick != null) {
            result.error("cli_picker_busy", "A file picker is already open.", null)
            return
        }
        pendingScriptPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        try {
            activity.startActivityForResult(intent, REQUEST_PICK_SCRIPT)
        } catch (error: Exception) {
            pendingScriptPick = null
            result.error("cli_file_picker_unavailable", error.message, null)
        }
    }

    private fun installScript(result: MethodChannel.Result, call: MethodCall) {
        if (call.argument<Boolean>("confirmed") != true) {
            result.success(mapOf("ok" to false, "reason" to "Installing a command must be confirmed."))
            return
        }
        val name = call.argument<String>("name").orEmpty().trim()
        val token = call.argument<String>("token").orEmpty()
        background(result) {
            try {
                val tool = store.install(name, token, call.argument<String>("replaceDigest")) { file -> engine.verifySyntax(file) }
                mapOf("ok" to true, "tool" to tool.toMap(), "items" to store.list().map { it.toMap() })
            } catch (error: Exception) {
                mapOf("ok" to false, "reason" to (error.message ?: "The command could not be installed."))
            }
        }
    }

    private fun removeScript(result: MethodChannel.Result, call: MethodCall) {
        if (call.argument<Boolean>("confirmed") != true) {
            result.success(mapOf("ok" to false, "reason" to "Removing a command must be confirmed."))
            return
        }
        val name = call.argument<String>("name").orEmpty()
        background(result) {
            val removed = store.remove(name)
            mapOf(
                "ok" to removed,
                "reason" to if (removed) null else "No installed command named \"$name\".",
                "items" to store.list().map { it.toMap() },
            )
        }
    }

    // ------------------------------------------------------------------- apk

    private fun pickApk(result: MethodChannel.Result) {
        if (pendingApkPick != null) {
            result.error("cli_picker_busy", "A file picker is already open.", null)
            return
        }
        pendingApkPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        try {
            activity.startActivityForResult(intent, REQUEST_PICK_APK)
        } catch (error: Exception) {
            pendingApkPick = null
            result.error("cli_file_picker_unavailable", error.message, null)
        }
    }

    private fun installPicked(result: MethodChannel.Result, call: MethodCall) {
        if (call.argument<Boolean>("confirmed") != true) {
            result.success(mapOf("launched" to false, "reason" to "Installing an update must be confirmed."))
            return
        }
        val file = pendingApkFile
        if (file == null || !file.isFile) {
            result.success(mapOf("launched" to false, "reason" to "Verify an APK before installing it."))
            return
        }
        if (!apk.canInstallPackages()) {
            result.success(
                mapOf(
                    "launched" to false,
                    "needsPermission" to true,
                    "reason" to "Android needs permission for this app to install packages.",
                ),
            )
            return
        }
        val digest = pendingApkDigest
        background(result) {
            if (digest == null || CliCore.sha256(file) != digest) {
                return@background mapOf("launched" to false, "reason" to "APK changed. Choose the file again.")
            }
            val launched = apk.launchInstaller(file)
            // Android may wait for user confirmation before it opens the URI.
            if (launched) pendingApkFile = null
            mapOf("launched" to launched, "reason" to if (launched) null else "No system package installer accepted the APK.")
        }
    }

    // -------------------------------------------------------------- plumbing

    private fun background(result: MethodChannel.Result?, block: () -> Any?) {
        if (disposed) {
            fail(result, "cli_disposed", "The terminal window was closed.")
            return
        }
        try {
            worker.execute {
                if (disposed) return@execute
                try {
                    val value = block()
                    // Results produced after dispose (or that arrive after the
                    // activity is gone) are dropped instead of touching it.
                    if (!disposed && result != null) {
                        activity.runOnUiThread { if (!disposed) runCatching { result.success(value) } }
                    }
                } catch (busy: Busy) {
                    fail(result, "terminal_busy", busy.message)
                } catch (error: SecurityException) {
                    fail(result, "terminal_denied", error.message ?: "That command is not allowed here.")
                } catch (error: Exception) {
                    fail(result, "cli_failed", error.message ?: error.javaClass.simpleName)
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            fail(result, "cli_disposed", "The terminal window was closed.")
        }
    }

    private fun fail(result: MethodChannel.Result?, code: String, message: String?) {
        if (result == null || disposed) return
        activity.runOnUiThread { if (!disposed) runCatching { result.error(code, message, null) } }
    }

    private companion object {
        const val REQUEST_PICK_SCRIPT = 7931
        const val REQUEST_PICK_APK = 7932
        const val BUNDLED_VERSION_DEADLINE_MS = 9_000L
        const val BUNDLED_VERSION_PROBE_MS = 8_000L
    }
}
