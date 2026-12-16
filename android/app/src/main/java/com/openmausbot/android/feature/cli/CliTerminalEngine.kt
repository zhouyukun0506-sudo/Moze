package com.openmausbot.android.feature.cli

import android.content.Context
import com.openmausbot.android.AppEnv
import com.openmausbot.android.WorkspaceStore
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.ArrayDeque
import java.util.concurrent.TimeUnit

/**
 * Runs one user-typed command at a time inside the app's own sandbox.
 *
 * Guarantees (all visible to the person in Settings → Tools and data):
 *  - the command is split and executed without a shell, so nothing is expanded
 *    beyond what was typed (an explicit `sh -c '...'` still works);
 *  - the working directory must be one of the app's own folders;
 *  - the process runs as this app's uid, so Android's sandbox, SELinux and the
 *    app's granted permissions are the limit — there is no root and no adb;
 *  - stdout/stderr are capped per stream, the run has a timeout and can be
 *    cancelled from the UI;
 *  - installed local JS CLIs are resolved by name to the bundled Node binary;
 *  - the recent-command log lives in memory only and never touches disk.
 */
class CliTerminalEngine(context: Context) {

    private val appContext = context.applicationContext
    private val env = AppEnv(appContext)
    internal val store = CliToolStore(appContext)

    companion object {
        /**
         * One engine per process: the shell window and a page window share the
         * same in-memory history and the same single-run rule, so two windows
         * can never start two commands at once or lose each other's log.
         */
        @Volatile
        private var instance: CliTerminalEngine? = null

        fun shared(context: Context): CliTerminalEngine =
            instance ?: synchronized(this) {
                instance ?: CliTerminalEngine(context).also { instance = it }
            }
    }

    /** A second command while one is running is refused instead of queued secretly. */
    class BusyException : IllegalStateException("A command is already running. Stop it first.")

    private class RunHandle {
        @Volatile var process: Process? = null
        @Volatile var cancelled = false
    }

    private val lock = Any()
    private var active: RunHandle? = null
    private val history = ArrayDeque<Map<String, Any?>>()

    // --------------------------------------------------------------- workspace

    /** The only folders a command may start in; labels are localised in Flutter. */
    fun workDirs(): List<Map<String, Any?>> {
        val dirs = mutableListOf<Map<String, Any?>>()
        fun add(id: String, label: String, dir: File) {
            if (dir.isDirectory) {
                dirs += mapOf("id" to id, "label" to label, "path" to (runCatching { dir.canonicalPath }.getOrDefault(dir.absolutePath)))
            }
        }
        add("home", "Home", env.homeDir)
        val workspace = runCatching { WorkspaceStore(appContext).active() }.getOrNull()
        if (workspace != null) add("workspace", workspace.name, workspace.dir)
        add("app", "App storage", env.filesDir)
        add("temp", "Temporary", env.tmpDir)
        return dirs
    }

    // ------------------------------------------------------------ verification

    /**
     * Parses the script with the bundled Node (`node --check`) — it compiles but
     * never executes the file. Returns null when it parses, else a message.
     */
    fun verifySyntax(file: File, timeoutMs: Long = 15_000): String? {
        if (!env.nodeBinary.isFile) return "Bundled Node is unavailable, so the script cannot be checked."
        val started = System.currentTimeMillis()
        return try {
            val process = ProcessBuilder(env.nodeBinary.absolutePath, "--check", file.absolutePath)
                .directory(file.parentFile ?: env.tmpDir)
                .apply { environment().putAll(terminalEnv()) }
                .redirectErrorStream(true)
                .start()
            process.outputStream.close()
            val capture = CliCore.BoundedCapture(8 * 1024)
            val pump = pump(process.inputStream, capture)
            if (!process.waitFor(timeoutMs, TimeUnit.MILLISECONDS)) {
                process.destroyForcibly()
                process.waitFor(2, TimeUnit.SECONDS)
                "Checking the script timed out."
            } else {
                pump.join(1_000)
                val exit = runCatching { process.exitValue() }.getOrDefault(-1)
                if (exit == 0) {
                    null
                } else {
                    val detail = capture.text().trim().ifBlank { "node --check exited with code $exit" }
                    "The script is not valid JavaScript: ${detail.take(600)}"
                }
            }
        } catch (error: Exception) {
            "The script could not be checked: ${error.message ?: error.javaClass.simpleName} (${System.currentTimeMillis() - started} ms)"
        }
    }

    // ------------------------------------------------------------------ versions

    /** Runs `<cli> --version` for one bundled executable; null when it is missing. */
    fun bundledVersion(path: File, args: List<String> = listOf("--version"), timeoutMs: Long = 8_000): String? {
        if (!path.isFile) return null
        return try {
            val process = ProcessBuilder(listOf(path.absolutePath) + args)
                .directory(env.homeDir.takeIf { it.isDirectory } ?: env.filesDir)
                .apply { environment().putAll(terminalEnv()) }
                .redirectErrorStream(true)
                .start()
            process.outputStream.close()
            val capture = CliCore.BoundedCapture(4 * 1024)
            val pump = pump(process.inputStream, capture)
            if (!process.waitFor(timeoutMs, TimeUnit.MILLISECONDS)) {
                process.destroyForcibly()
                process.waitFor(1, TimeUnit.SECONDS)
                "timed out"
            } else {
                pump.join(1_000)
                val exit = runCatching { process.exitValue() }.getOrDefault(-1)
                val line = CliCore.cleanVersion(capture.text())
                when {
                    line.isNotEmpty() -> line
                    exit == 0 -> "unknown"
                    else -> "exit $exit"
                }
            }
        } catch (error: Exception) {
            "unavailable: ${error.message ?: error.javaClass.simpleName}"
        }
    }

    // --------------------------------------------------------------------- run

    /**
     * Executes [command] in [cwdPath] for at most [timeoutMs]. Only replay-safe
     * command metadata is eligible for the bounded in-memory history.
     */
    fun run(command: String, cwdPath: String, timeoutMs: Int?): Map<String, Any?> {
        val tokens = CliCore.tokenize(command)
        if (tokens.isEmpty()) throw IOException("Type a command to run.")
        val cwd = resolveCwd(cwdPath)
        val handle = RunHandle()
        synchronized(lock) {
            if (active != null) throw BusyException()
            active = handle
        }
        val started = System.currentTimeMillis()
        try {
            val resolved = resolveCommand(tokens, cwd)
            if (handle.cancelled) throw IOException("Command stopped before launch.")
            val process = try {
                ProcessBuilder(resolved.tokens)
                    .directory(cwd)
                    .apply { environment().putAll(terminalEnv()) }
                    .start()
            } catch (error: IOException) {
                throw IOException(
                    "Could not start \"${tokens.first()}\": ${error.message ?: "not found"}",
                )
            }
            handle.process = process
            if (handle.cancelled) runCatching { process.destroyForcibly() }
            runCatching { process.outputStream.close() }
            val stdout = CliCore.BoundedCapture(CliCore.MAX_OUTPUT_BYTES)
            val stderr = CliCore.BoundedCapture(CliCore.MAX_OUTPUT_BYTES)
            val outPump = pump(process.inputStream, stdout)
            val errPump = pump(process.errorStream, stderr)
            val limit = CliCore.clampTimeout(timeoutMs)
            val finished = process.waitFor(limit.toLong(), TimeUnit.MILLISECONDS)
            if (!finished) {
                process.destroyForcibly()
                process.waitFor(5, TimeUnit.SECONDS)
            }
            outPump.join(2_000)
            errPump.join(2_000)
            val exitCode = runCatching { process.exitValue() }.getOrDefault(-1)
            val cancelled = handle.cancelled
            val timedOut = !finished && !cancelled
            val result = mapOf(
                "command" to command,
                "cwd" to cwd.absolutePath,
                "resolved" to resolved.description,
                "exitCode" to exitCode,
                "stdout" to stdout.text(),
                "stderr" to stderr.text(),
                "truncated" to (stdout.truncated || stderr.truncated),
                "stdoutTruncated" to stdout.truncated,
                "stderrTruncated" to stderr.truncated,
                "timedOut" to timedOut,
                "cancelled" to cancelled,
                "timeoutMs" to limit,
                "durationMs" to (System.currentTimeMillis() - started),
                "finishedAt" to System.currentTimeMillis(),
            )
            remember(result)
            return result
        } finally {
            synchronized(lock) {
                if (active === handle) active = null
            }
        }
    }

    /** Stops the running command; returns false when nothing was running. */
    fun cancel(): Boolean {
        val handle = synchronized(lock) { active } ?: return false
        handle.cancelled = true
        val process = handle.process
        if (process != null) {
            runCatching { process.destroy() }
            runCatching { process.destroyForcibly() }
        }
        return true
    }

    fun isRunning(): Boolean = synchronized(lock) { active != null }

    // ----------------------------------------------------------------- history

    fun historySnapshot(): List<Map<String, Any?>> = synchronized(history) {
        history.mapNotNull(TerminalHistoryPolicy::project)
    }

    fun clearHistory() {
        synchronized(history) { history.clear() }
    }

    private fun remember(result: Map<String, Any?>) {
        val entry = TerminalHistoryPolicy.project(result) ?: return
        synchronized(history) {
            history.addFirst(entry)
            while (history.size > CliCore.MAX_HISTORY) history.removeLast()
        }
    }

    // --------------------------------------------------------------- internals

    private class Resolved(val tokens: List<String>, val description: String)

    private fun resolveCwd(path: String): File {
        val target = if (path.isBlank()) env.homeDir else File(path)
        if (!target.isDirectory) throw IOException("The working directory no longer exists.")
        val roots = listOf(env.filesDir, env.cacheDir)
        if (roots.none { CliCore.isWithin(it, target) }) {
            throw SecurityException("Commands can only start inside this app's own folders.")
        }
        return target.canonicalFile
    }

    /**
     * Maps the typed command name to something runnable:
     * installed JS CLI name → bundled Node; `node` → bundled Node; otherwise the
     * command is looked up on PATH (system binaries such as `sh`/`ls` included).
     */
    private fun resolveCommand(tokens: List<String>, cwd: File): Resolved {
        val head = tokens.first()
        val rest = tokens.drop(1)
        val installed = store.resolve(head)
        if (installed != null) {
            if (!env.nodeBinary.isFile) {
                throw IOException("Bundled Node is missing, so \"$head\" cannot start.")
            }
            return Resolved(
                listOf(env.nodeBinary.absolutePath, installed.entry.absolutePath) + rest,
                "$head → node ${installed.entry.name}",
            )
        }
        if (head == "node" || head == "nodejs") {
            if (!env.nodeBinary.isFile) throw IOException("Bundled Node is missing.")
            return Resolved(listOf(env.nodeBinary.absolutePath) + rest, "bundled node")
        }
        val direct = if (head.contains('/')) {
            val candidate = if (head.startsWith("/")) File(head) else File(cwd, head)
            candidate.takeIf { it.isFile && it.canExecute() }
        } else {
            findOnPath(head)
        } ?: throw IOException(
            if (head.contains('/')) {
                "\"$head\" is not an executable file."
            } else {
                "Command not found: \"$head\". Installed JS CLIs are also resolved by name."
            },
        )
        return Resolved(listOf(direct.absolutePath) + rest, direct.absolutePath)
    }

    private fun findOnPath(name: String): File? {
        val paths = env.environment(forTerminal = true)["PATH"].orEmpty().split(':')
        for (dir in paths) {
            if (dir.isBlank()) continue
            val candidate = File(dir, name)
            if (candidate.isFile && candidate.canExecute()) return candidate
        }
        return null
    }

    private fun terminalEnv(): Map<String, String> =
        env.environment(forTerminal = true) + mapOf(
            // Plain text keeps the on-device output readable; nothing about the
            // person's environment or credentials is copied into the terminal.
            "TERM" to "dumb",
            "NO_COLOR" to "1",
            "OMB_TERMINAL" to "1",
        )

    private fun pump(input: InputStream, capture: CliCore.BoundedCapture): Thread {
        val thread = Thread({
            try {
                input.use { stream ->
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val read = stream.read(buffer)
                        if (read <= 0) break
                        capture.append(buffer, 0, read)
                    }
                }
            } catch (_: Throwable) {
                // A closed stream after cancel/timeout ends the pump quietly.
            }
        }, "moze-cli-pump")
        thread.isDaemon = true
        thread.start()
        return thread
    }
}

/**
 * The immediate result belongs to the calling screen, not the shared
 * searchable history. A credential-like command is omitted, never saved as
 * a runnable command with one substituted argument.
 */
internal object TerminalHistoryPolicy {
    private val sensitive = Regex(
        """[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]|token|auth|password|passwd|passphrase|secret|credential|bearer|cookie|(?:api|access|client|private|signing|session|ssh)[._ -]?key|(?:^|[^a-z0-9])(?:key|pass|session|pwd|otp|pin)(?:\s*[:=])|(?:^|\s)--(?:key|pass|session|pwd|otp|pin|user|login)(?:\s|=)|(?:^|\s)(?:login|signin)(?:\s|$)|(?:^|\s)(?:curl|wget|mysql|docker)\s+(?:\S+\s+)*-[up]|(?:^|\s)-(?:u|p)\s+\S+:\S+|://[^/\s]+@|(?:^|[^a-z0-9])(?:sk[-_]|rk[-_]|gh[pousr]_|github_pat_|glpat-|hf_|npm_|xox[baprs]-|ya29\.|AKIA|ASIA[A-Z0-9]{16}|AIza|eyJ[a-z0-9_-]+\.)|[a-z0-9]{36,}(?:$|[^a-z0-9])""",
        RegexOption.IGNORE_CASE,
    )

    fun project(result: Map<String, Any?>): Map<String, Any?>? {
        val command = result["command"] as? String ?: return null
        if (command.length > 2048 || command.isBlank()) return null
        // Inspect split quotes / escapes without changing a safe replay.
        val normalized = command.filterNot { it == '\'' || it == '"' || it == '\\' }
        if (sensitive.containsMatchIn(normalized)) return null
        return mapOf(
            "command" to command,
            "exitCode" to (result["exitCode"] as? Number)?.toInt(),
            "durationMs" to (result["durationMs"] as? Number)?.toLong(),
            "finishedAt" to (result["finishedAt"] as? Number)?.toLong(),
            "timedOut" to (result["timedOut"] == true),
            "cancelled" to (result["cancelled"] == true),
        )
    }
}
