package com.openmausbot.android

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.BufferedReader
import java.io.File
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.io.InputStreamReader
import java.io.SequenceInputStream
import java.io.ByteArrayInputStream
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.ArrayDeque
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/**
 * Manages the on-device `llama-server` subprocess (`libllama_server.so` from `nativeLibraryDir`)
 * serving user-supplied `.gguf` models on `127.0.0.1:8891` for both direct chat and humanizing.
 */
object LocalLlmManager {
    const val PORT = 8891
    const val BASE_URL = "http://127.0.0.1:$PORT"
    const val ENDPOINT_V1 = "$BASE_URL/v1"
    const val MODEL_ALIAS = "human-friend-q35-4b"
    /** Upper bound for an imported model file: 8 GiB. */
    const val MAX_MODEL_BYTES = 8L * 1024L * 1024L * 1024L
    private const val PREFS = "moze_local_llm"
    private const val KEY_SELECTED_MODEL = "selected_model_path"
    private const val KEY_AUTO_START = "auto_start"
    private const val KEY_CTX_SIZE = "ctx_size"
    private const val DEFAULT_CTX_SIZE = 8192
    private const val MAX_LOGS = 60
    private const val START_TIMEOUT_MS = 60_000L
    private const val STOP_GRACE_SECONDS = 2L
    private const val HEALTH_TIMEOUT_MS = 800

    private val lock = Any()
    private val logs = ArrayDeque<String>()

    @Volatile private var process: Process? = null
    @Volatile private var pid: Int = -1
    @Volatile private var state: String = "stopped"
    @Volatile private var activeModelPath: String? = null
    @Volatile private var activeCtxSize: Int = DEFAULT_CTX_SIZE
    @Volatile private var lastError: String? = null
    /** Monotonic operation token: only the newest start/stop may mutate process/state. */
    @Volatile private var generation: Long = 0L
    @Volatile private var thermalRegistered = false

    const val BYO_MESSAGE = "公开社区版不内置推理运行时或模型；请在本地模型页连接你自行运行的兼容服务。"

    fun binaryFile(context: Context): File =
        File(context.applicationInfo.nativeLibraryDir, "libllama_server.so")

    fun primaryModelsDir(context: Context): File {
        val ext = context.getExternalFilesDir("models")
        val target = ext ?: File(context.filesDir, "models")
        target.mkdirs()
        return target
    }

    private fun modelDirs(context: Context): List<Pair<String, File>> {
        val out = mutableListOf<Pair<String, File>>()
        context.getExternalFilesDir("models")?.let { out.add("app_external" to it) }
        out.add("app_internal" to File(context.filesDir, "models"))
        out.add("downloads" to File("/sdcard/Download/MozeModels"))
        return out
    }

    fun listModels(context: Context): List<Map<String, Any?>> {
        val seen = HashSet<String>()
        val result = mutableListOf<Map<String, Any?>>()
        for ((loc, dir) in modelDirs(context)) {
            if (!dir.isDirectory || !dir.canRead()) continue
            val files = dir.listFiles() ?: continue
            for (file in files.sortedBy { it.name.lowercase() }) {
                if (!file.isFile || !file.name.lowercase().endsWith(".gguf")) continue
                val canonical = runCatching { file.canonicalPath }.getOrElse { file.absolutePath }
                if (!seen.add(canonical)) continue
                val bytes = file.length()
                val owned = loc == "app_external" || loc == "app_internal"
                result.add(
                    mapOf(
                        "path" to file.absolutePath,
                        "name" to file.name,
                        "sizeBytes" to bytes,
                        "sizeGb" to ((bytes / (1024.0 * 1024.0 * 1024.0)) * 100.0).roundToInt() / 100.0,
                        "location" to loc,
                        "deletable" to owned,
                    ),
                )
            }
        }
        return result
    }

    fun start(
        context: Context,
        requestedModelPath: String? = null,
        requestedCtxSize: Int? = null,
    ): Map<String, Any?> {
        if (BuildConfig.BYO_LOCAL_LLM_ONLY) return statusMap(context) + mapOf("lastError" to BYO_MESSAGE)
        val app: Context = context.applicationContext
        ensureThermalObserver(app)
        val binary = binaryFile(app)
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        var token = 0L
        var spawned: Process? = null
        var selectedPath: String? = null

        synchronized(lock) {
            // A new start supersedes any older in-flight start/stop. Its waiter
            // notices the token change and exits without touching the winner.
            token = ++generation
            if (!binary.isFile) {
                stopLocked()
                state = "error"
                lastError = "Missing ${binary.name} in nativeLibraryDir"
            } else {
                val selected = resolveModelFile(app, requestedModelPath)
                if (selected == null) {
                    stopLocked()
                    state = "error"
                    lastError = "未找到 .gguf 模型文件，请先导入模型。"
                } else {
                    val chosenCtx = (requestedCtxSize ?: prefs.getInt(KEY_CTX_SIZE, DEFAULT_CTX_SIZE))
                        .coerceIn(2048, 16384)
                    val current = process
                    if (current != null &&
                        current.isAlive &&
                        activeModelPath == selected.absolutePath &&
                        activeCtxSize == chosenCtx &&
                        probeHealth(selected.absolutePath)
                    ) {
                        state = "ready"
                        lastError = null
                    } else {
                        stopLocked()
                        state = "starting"
                        lastError = null
                        activeModelPath = selected.absolutePath
                        activeCtxSize = chosenCtx
                        prefs.edit()
                            .putString(KEY_SELECTED_MODEL, selected.absolutePath)
                            .putInt(KEY_CTX_SIZE, chosenCtx)
                            .apply()
                        clearLogs()
                        appendLog("starting ${binary.name} with ${selected.name} (ctx=$chosenCtx, fa=on, kv=q8_0)")

                        val cores = Runtime.getRuntime().availableProcessors().coerceAtLeast(2)
                        // Keep decode threads on performance cores (<=4) to avoid bandwidth contention, while batch prefill uses all cores.
                        val decodeThreads = minOf(4, maxOf(2, cores / 2))
                        val batchThreads = cores.coerceIn(4, 8)
                        val pb = ProcessBuilder(
                            binary.absolutePath,
                            "--model", selected.absolutePath,
                            "--alias", MODEL_ALIAS,
                            "--host", "127.0.0.1",
                            "--port", PORT.toString(),
                            "--ctx-size", chosenCtx.toString(),
                            "--threads", decodeThreads.toString(),
                            "--threads-batch", batchThreads.toString(),
                            "--batch-size", "512",
                            "--ubatch-size", "256",
                            "--flash-attn", "on",
                            "--cache-type-k", "q8_0",
                            "--cache-type-v", "q8_0",
                            "--cache-reuse", "256",
                            "--parallel", "1",
                            "--reasoning", "off",
                            "--no-warmup",
                        )
                            .directory(primaryModelsDir(app))
                            .redirectErrorStream(true)
                        try {
                            val started = pb.start()
                            process = started
                            pid = pidOf(started)
                            spawned = started
                            selectedPath = selected.absolutePath
                            startLogPump(started)
                        } catch (t: Throwable) {
                            stopLocked()
                            state = "error"
                            lastError = "Could not start llama-server: ${t.message ?: t.javaClass.simpleName}"
                        }
                    }
                }
            }
        }

        val started = spawned ?: return statusMap(app)
        val deadline = System.currentTimeMillis() + START_TIMEOUT_MS
        var ready = false
        var superseded = false
        var dead = false
        var interrupted = false

        while (System.currentTimeMillis() < deadline) {
            var lost = false
            var exited = false
            synchronized(lock) {
                if (generation != token || process !== started) {
                    lost = true
                } else if (!started.isAlive) {
                    val exit = runCatching { started.exitValue() }.getOrNull()
                    process = null
                    pid = -1
                    state = "error"
                    lastError = "llama-server exited early (code=${exit ?: -1}): ${recentLogs().lastOrNull().orEmpty()}"
                    exited = true
                }
            }
            if (lost) {
                superseded = true
                break
            }
            if (exited) {
                dead = true
                break
            }
            if (probeHealth(selectedPath)) {
                var won = false
                synchronized(lock) {
                    if (generation == token && process === started && started.isAlive) {
                        state = "ready"
                        lastError = null
                        won = true
                    } else {
                        superseded = true
                    }
                }
                if (won) {
                    ready = true
                    prefs.edit().putBoolean(KEY_AUTO_START, true).apply()
                    appendLog("ready on $ENDPOINT_V1 (pid=$pid)")
                }
                break
            }
            try {
                Thread.sleep(250L)
            } catch (_: InterruptedException) {
                interrupted = true
                Thread.currentThread().interrupt()
                break
            }
        }

        if (!ready && !superseded && !dead) {
            // Timeout/interrupt cleanup: only kill the process this operation
            // started, and only if no newer start/stop has taken ownership.
            synchronized(lock) {
                if (generation == token && process === started) {
                    process = null
                    pid = -1
                    stopProcess(started)
                    state = "error"
                    lastError = if (interrupted) {
                        "Interrupted while waiting for local llama-server to load model"
                    } else {
                        "Timed out waiting for local llama-server to load model"
                    }
                }
            }
        }
        return statusMap(app)
    }

    fun stop(context: Context? = null, userRequested: Boolean = false) {
        if (userRequested && context != null) {
            setAutoStart(context.applicationContext, false)
        }
        synchronized(lock) {
            // Invalidate any in-flight start waiter: it must not overwrite
            // "stopped" or kill a process a later start owns.
            generation += 1
            stopLocked()
        }
    }

    fun onTrimMemory(context: Context, level: Int) {
        @Suppress("DEPRECATION")
        val critical = level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
            level >= android.content.ComponentCallbacks2.TRIM_MEMORY_COMPLETE
        if (!critical) return
        val running = synchronized(lock) { process?.isAlive == true }
        if (!running) return
        appendLog("stopping llama-server due to system memory pressure (level=$level)")
        stop(context, userRequested = false)
        synchronized(lock) {
            lastError = "Stopped local model to relieve system memory pressure"
        }
    }

    private fun ensureThermalObserver(app: Context) {
        if (thermalRegistered || android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.Q) return
        synchronized<Unit>(lock) {
            if (thermalRegistered) return
            val pm = app.getSystemService(Context.POWER_SERVICE) as? android.os.PowerManager ?: return
            thermalRegistered = true
            pm.addThermalStatusListener(android.os.PowerManager.OnThermalStatusChangedListener { status ->
                if (status >= android.os.PowerManager.THERMAL_STATUS_SEVERE) {
                    val alive = synchronized(lock) { process?.isAlive == true }
                    if (alive) {
                        appendLog("stopping llama-server due to high device thermal status ($status)")
                        stop(app, userRequested = false)
                        synchronized(lock) {
                            lastError = "Paused local model due to high device temperature"
                        }
                    }
                }
            })
        }
    }

    fun startIfAutoStart(context: Context) {
        if (BuildConfig.BYO_LOCAL_LLM_ONLY) return
        val app: Context = context.applicationContext
        if (!binaryFile(app).isFile) return
        if (resolveModelFile(app, null) == null) return
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val cfgFile = File(app.filesDir, "omb-data/moze-local-llm.json")
        val cfgMode = if (cfgFile.isFile) {
            runCatching {
                org.json.JSONObject(cfgFile.readText()).optString("mode", "").trim().lowercase()
            }.getOrNull()
        } else {
            null
        }
        // The server config mode "off" is authoritative even when auto_start
        // was persisted as true by an earlier successful start. Ignore the
        // stored auto-start flag while off so reopening the app never launches
        // a local server the person turned off. chat/both/humanizer all permit it.
        if (cfgMode == "off") return
        if (prefs.contains(KEY_AUTO_START) && !prefs.getBoolean(KEY_AUTO_START, false)) return
        if (!prefs.contains(KEY_AUTO_START)) {
            // Missing config keeps the old behavior (no start unless auto_start
            // was saved); an existing config must explicitly allow local models.
            if (!cfgFile.isFile) return
            if (cfgMode != "chat" && cfgMode != "humanizer" && cfgMode != "both") return
        }
        start(app)
    }

    private fun stopProcess(target: Process) {
        try {
            target.destroy()
            if (!target.waitFor(STOP_GRACE_SECONDS, TimeUnit.SECONDS)) {
                target.destroyForcibly()
            }
        } catch (_: Throwable) {
            runCatching { target.destroyForcibly() }
        }
    }

    private fun stopLocked() {
        val current = process
        process = null
        pid = -1
        if (current != null) {
            stopProcess(current)
            appendLog("stopped local llama-server")
        }
        state = "stopped"
    }

    fun importFromUri(context: Context, uri: Uri): File {
        check(!BuildConfig.BYO_LOCAL_LLM_ONLY) { BYO_MESSAGE }
        val app: Context = context.applicationContext
        val resolver = app.contentResolver
        var rawName = "imported-model.gguf"
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    cursor.getString(idx)?.takeIf { it.isNotBlank() }?.let { rawName = it }
                }
            }
        }
        val rawStem = if (rawName.endsWith(".gguf", ignoreCase = true)) rawName.dropLast(5) else rawName
        val cleanName = WorkspacePublication.leaf(rawStem + ".gguf")
        // App-private storage supports atomic hard-link publication; emulated
        // external storage often does not. Existing external models stay put.
        val dir = File(app.filesDir, "models")
        if (!dir.mkdir() && !dir.isDirectory) throw IllegalStateException("无法创建模型目录。")
        if (File(primaryModelsDir(app), cleanName).exists() || File(dir, cleanName).exists()) {
            throw IllegalStateException("已存在同名模型，请改名后再导入。")
        }
        val expectedSize = runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                val idx = c.getColumnIndex(OpenableColumns.SIZE)
                if (c.moveToFirst() && idx >= 0 && !c.isNull(idx)) c.getLong(idx).takeIf { it >= 0 } else null
            }
        }.getOrNull()
        if (expectedSize != null) {
            if (expectedSize > MAX_MODEL_BYTES) {
                throw IllegalStateException("模型文件超过 8 GiB 上限，无法导入。")
            }
            if (expectedSize < 4L) {
                throw IllegalStateException("所选文件不是有效的 GGUF 模型文件。")
            }
        }
        val dest = resolver.openInputStream(uri)?.use { raw ->
            val header = ByteArray(4)
            var read = 0
            while (read < header.size) {
                val n = raw.read(header, read, header.size - read)
                if (n < 0) break
                read += n
            }
            if (read != 4 || !isGgufMagic(header)) {
                throw IllegalStateException("所选文件不是有效的 GGUF 模型文件。")
            }
            // The magic prefix was checked before staging; re-attach it and
            // stream under a hard 8 GiB cap in case OpenableColumns.SIZE lied.
            val stream = BoundedModelInputStream(SequenceInputStream(ByteArrayInputStream(header), raw), MAX_MODEL_BYTES)
            WorkspacePublication.save(dir, cleanName, stream, expectedSize, requireNonEmpty = true, autoRename = false)
                ?: throw IllegalStateException("无法保存模型文件。")
        } ?: throw IllegalStateException("无法读取所选模型文件")
        // Verify the published file itself has the GGUF magic header; never
        // keep or auto-select an invalid result.
        if (dest.length() > MAX_MODEL_BYTES || !hasGgufHeader(dest)) {
            runCatching { dest.delete() }
            throw IllegalStateException("模型文件校验失败，未保存。")
        }
        // Auto-selection happens only after the save and header check succeed.
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_SELECTED_MODEL, dest.absolutePath)
            .apply()
        return dest
    }

    private fun isGgufMagic(bytes: ByteArray): Boolean =
        bytes.size >= 4 && bytes[0] == 'G'.code.toByte() && bytes[1] == 'G'.code.toByte() &&
            bytes[2] == 'U'.code.toByte() && bytes[3] == 'F'.code.toByte()

    private fun hasGgufHeader(file: File): Boolean = try {
        if (!file.isFile || file.length() < 4L) {
            false
        } else {
            file.inputStream().use { input ->
                val header = ByteArray(4)
                var read = 0
                while (read < header.size) {
                    val n = input.read(header, read, header.size - read)
                    if (n < 0) break
                    read += n
                }
                read == 4 && isGgufMagic(header)
            }
        }
    } catch (_: Throwable) {
        false
    }

    private class BoundedModelInputStream(input: InputStream, private val limit: Long) : FilterInputStream(input) {
        private var total = 0L

        override fun read(): Int {
            val value = super.read()
            if (value >= 0) {
                total += 1L
                if (total > limit) throw IOException("Model file exceeds the 8 GiB limit")
            }
            return value
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            val n = super.read(b, off, len)
            if (n > 0) {
                total += n
                if (total > limit) throw IOException("Model file exceeds the 8 GiB limit")
            }
            return n
        }
    }

    fun deleteModel(context: Context, modelPath: String): Boolean {
        check(!BuildConfig.BYO_LOCAL_LLM_ONLY) { BYO_MESSAGE }
        val target = File(modelPath)
        val canonicalTarget = runCatching { target.canonicalPath }.getOrNull() ?: return false
        val ownedRoots = listOfNotNull(
            context.getExternalFilesDir("models")?.canonicalPath,
            File(context.filesDir, "models").canonicalPath,
        )
        if (ownedRoots.none { canonicalTarget.startsWith("$it${File.separator}") }) {
            throw SecurityException("只能删除应用自有目录中的模型文件")
        }
        if (activeModelPath == target.absolutePath || activeModelPath == canonicalTarget) {
            stop()
            synchronized(lock) { activeModelPath = null }
        }
        return target.delete()
    }

    fun setAutoStart(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_START, enabled)
            .apply()
    }

    fun statusMap(context: Context): Map<String, Any?> {
        if (BuildConfig.BYO_LOCAL_LLM_ONLY) return mapOf(
            "supported" to false, "managed" to false, "byoOnly" to true,
            "state" to "needs_configuration", "models" to emptyList<Any>(), "autoStart" to false,
        )
        val binary = binaryFile(context)
        val models = listModels(context)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val savedSelected = prefs.getString(KEY_SELECTED_MODEL, null)
        val running = process?.isAlive == true
        val liveState = when {
            running && state == "ready" -> "ready"
            running && state == "starting" -> "starting"
            // Identity-checked health: a foreign service answering 200 on 8891
            // without our model alias is never reported as our local model ready.
            !running && probeHealth() -> "ready"
            state == "error" -> "error"
            else -> "stopped"
        }
        if (!running && state == "ready" && liveState == "stopped") {
            state = "stopped"
            pid = -1
        }
        val selected = activeModelPath?.takeIf { File(it).isFile }
            ?: savedSelected?.takeIf { File(it).isFile }
            ?: models.firstOrNull()?.get("path") as? String
        return mapOf(
            "supported" to binary.isFile,
            "state" to liveState,
            "endpoint" to ENDPOINT_V1,
            "ctxSize" to prefs.getInt(KEY_CTX_SIZE, DEFAULT_CTX_SIZE),
            "pid" to pid.takeIf { it > 0 },
            "rssMb" to readRssMb(pid),
            "activeModelPath" to selected,
            "activeModelName" to selected?.let { File(it).name },
            "lastError" to lastError,
            "autoStart" to prefs.getBoolean(KEY_AUTO_START, false),
            "binaryPath" to binary.absolutePath,
            "modelsDir" to primaryModelsDir(context).absolutePath,
            "models" to models,
            "logs" to recentLogs(),
        )
    }

    private fun resolveModelFile(context: Context, requested: String?): File? {
        if (!requested.isNullOrBlank()) {
            val f = File(requested)
            if (f.isFile && f.name.lowercase().endsWith(".gguf")) return f
        }
        val saved = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_SELECTED_MODEL, null)
        if (!saved.isNullOrBlank()) {
            val f = File(saved)
            if (f.isFile && f.name.lowercase().endsWith(".gguf")) return f
        }
        val firstPath = listModels(context).firstOrNull()?.get("path") as? String
        return firstPath?.let { File(it) }?.takeIf { it.isFile }
    }

    /**
     * True only when the thing on 127.0.0.1:8891 serves /v1/models with our
     * launched alias (or the selected model name). A foreign 200/health service
     * on the same port is not our llama-server and must not look ready.
     */
    private fun probeHealth(expectedModel: String? = null): Boolean = try {
        val conn = (URL("$ENDPOINT_V1/models").openConnection(Proxy.NO_PROXY) as HttpURLConnection).apply {
            connectTimeout = HEALTH_TIMEOUT_MS
            readTimeout = HEALTH_TIMEOUT_MS
            requestMethod = "GET"
            useCaches = false
        }
        try {
            if (conn.responseCode != 200) {
                false
            } else {
                val body = StringBuilder()
                conn.inputStream.bufferedReader(Charsets.UTF_8).use { reader ->
                    val buffer = CharArray(4096)
                    while (body.length < 128 * 1024) {
                        val n = reader.read(buffer)
                        if (n < 0) break
                        body.append(buffer, 0, n)
                    }
                }
                if (body.length >= 128 * 1024) {
                    false
                } else {
                    val data = org.json.JSONObject(body.toString()).optJSONArray("data")
                    val wanted = HashSet<String>()
                    wanted.add(MODEL_ALIAS)
                    expectedModel?.takeIf { it.isNotBlank() }?.let { model ->
                        wanted.add(model)
                        runCatching { File(model).name }.getOrNull()?.takeIf { it.isNotBlank() }?.let(wanted::add)
                    }
                    data != null && (0 until data.length()).any { index ->
                        val id = data.optJSONObject(index)?.optString("id").orEmpty()
                        id in wanted
                    }
                }
            }
        } finally {
            conn.disconnect()
        }
    } catch (_: Throwable) {
        false
    }

    private fun readRssMb(targetPid: Int): Int? {
        if (targetPid <= 0) return null
        return try {
            val lines = File("/proc/$targetPid/status").readLines()
            val rssLine = lines.firstOrNull { it.startsWith("VmRSS:") } ?: return null
            val kb = Regex("(\\d+)").find(rssLine)?.groupValues?.get(1)?.toLongOrNull() ?: return null
            (kb / 1024L).toInt()
        } catch (_: Throwable) {
            null
        }
    }

    private fun startLogPump(started: Process) {
        Thread({
            try {
                BufferedReader(InputStreamReader(started.inputStream)).use { reader ->
                    while (true) {
                        val line = reader.readLine() ?: break
                        appendLog(line)
                    }
                }
            } catch (_: Throwable) {
            }
        }, "moze-llama-logs").apply {
            isDaemon = true
            start()
        }
    }

    private fun appendLog(line: String) {
        synchronized(logs) {
            logs.addLast(line.take(240))
            while (logs.size > MAX_LOGS) logs.removeFirst()
        }
    }

    private fun clearLogs() {
        synchronized(logs) { logs.clear() }
    }

    private fun recentLogs(): List<String> = synchronized(logs) { logs.toList() }

    private fun pidOf(p: Process): Int = try {
        when (val v = p.javaClass.getMethod("pid").invoke(p)) {
            is Int -> v
            is Long -> v.toInt()
            else -> -1
        }
    } catch (_: Throwable) {
        -1
    }
}
