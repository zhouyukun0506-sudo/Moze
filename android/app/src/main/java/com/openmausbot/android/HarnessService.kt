package com.openmausbot.android

import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * The `:harness` process: extracts the bundled runtime, starts the loopback
 * server under the extracted Node, and keeps both alive with its ongoing
 * user-visible notification. This is the local runtime, not a data transfer.
 */
class HarnessService : Service() {

    private val worker = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "omb-harness") }
    /** Serializes harness-log writes so no lifecycle callback ever does disk I/O on the main thread. */
    private val logWriter = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "omb-harness-log").apply { isDaemon = true }
    }
    private val logLines = ArrayDeque<String>()
    private val logTime = SimpleDateFormat("HH:mm:ss", Locale.US)
    private val harnessLogFile: File by lazy { AppEnv(this).harnessLog }

    private var foregroundStarted = false
    @Volatile private var booting = false
    @Volatile private var stopping = false
    @Volatile private var serverPid = -1
    @Volatile private var process: Process? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastNotificationAt = 0L
    private var lastPhase: HarnessPhase? = null

    override fun onCreate() {
        super.onCreate()
        NotificationHelper.ensureChannels(this)
        TaskNotifications.ensureChannel(this)
        try {
            startInForeground(buildNotification(HarnessPhase.STARTING, getString(R.string.startup_starting), -1))
            foregroundStarted = true
        } catch (error: RuntimeException) {
            if (error !is SecurityException &&
                !(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    error is ForegroundServiceStartNotAllowedException)
            ) throw error
            // Do not start the bridge or acquire a lock if Android denies promotion.
            // Leave a retryable status instead of crashing the separate process.
            android.util.Log.w("OMB-Harness", "foreground start rejected", error)
            publish(HarnessPhase.ERROR, getString(R.string.harness_foreground_denied), -1,
                retryable = true, updateNotification = false)
            stopSelf()
            return
        }
        // The MCP bridge descriptor must exist before the local server starts.
        DeviceBridgeServer.start(this)
        acquireWakeLock()
        append("service created (pid ${android.os.Process.myPid()})")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!foregroundStarted) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        when (intent?.action) {
            ACTION_STOP -> {
                stopping = true
                Thread({
                    stopProcess()
                    append("service stopped by request")
                    publish(HarnessPhase.STOPPED, "Stopped", -1)
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }, "omb-harness-stop").start()
                return START_NOT_STICKY
            }
            ACTION_RESTART -> {
                stopping = true
                booting = true
                worker.execute {
                    stopProcess()
                    stopping = false
                    booting = false
                    boot()
                }
                return START_STICKY
            }
            // Live Update notification buttons: pause/continue or abort the
            // current agent task. The accessibility guard reads the same state.
            TaskNotifications.ACTION_TOGGLE_PAUSE -> {
                // Pause is local-only: the server has no pause API, so the turn
                // keeps running server-side while phone gestures are refused.
                // Remember the active state so resume restores it (THINKING,
                // OPERATING_PHONE or ORGANIZING_FILES) instead of hardcoding
                // OPERATING_PHONE; resume falls back to IDLE if it was lost.
                val next = if (AgentTaskTracker.current().state == AgentTaskTracker.State.PAUSED) {
                    AgentTaskTracker.resume().state
                } else {
                    AgentTaskTracker.pause().state
                }
                MausBotAccessibilityService.instance()?.onAgentTaskStateChanged(next)
                append("agent task ${next.wire} (notification action)")
                return START_STICKY
            }
            TaskNotifications.ACTION_STOP_TASK -> {
                // Real server-side Stop: the local pill/overlay and tracker are
                // only cleared after the loopback server accepts the interrupt.
                // Network I/O runs on its own thread, never on the main thread.
                val snapshot = AgentTaskTracker.current()
                val stored = if (snapshot.botId.isBlank() || snapshot.threadId.isBlank()) {
                    AgentTaskStore.read(this)
                } else {
                    null
                }
                val botId = snapshot.botId.ifBlank { stored?.botId.orEmpty() }
                val threadId = snapshot.threadId.ifBlank { stored?.threadId.orEmpty() }
                val token = AgentTaskTracker.beginStop()
                append(
                    "agent task stop requested (bot=${botId.ifBlank { "-" }}, thread=${threadId.ifBlank { "-" }})",
                )
                Thread({
                    val outcome = DeviceBridgeServer.requestServerStop(applicationContext, botId, threadId)
                    if (outcome.accepted) {
                        // Clear stale recency stamps/poll state first so the
                        // 4s status loop cannot resurrect THINKING while settling.
                        DeviceBridgeServer.notifyTaskStopped()
                        val applied = AgentTaskTracker.finishStop(token, accepted = true)
                        if (applied) {
                            AgentTaskTracker.update(
                                state = AgentTaskTracker.State.IDLE,
                                title = "",
                                detail = "",
                                progress = -1,
                                target = "",
                                botId = "",
                                threadId = "",
                            )
                            MausBotAccessibilityService.instance()?.let { service ->
                                // Belt and braces: any overlay the AI was showing goes away.
                                android.util.Log.i("OMB-Harness", "agent task stopped from the notification")
                                service.onAgentTaskStateChanged(AgentTaskTracker.State.IDLE)
                                service.stopEverythingForSafety()
                            }
                            append("agent task stopped (server accepted: ${outcome.detail})")
                        }
                    } else {
                        val current = AgentTaskTracker.finishStop(token, accepted = false)
                        if (current) {
                            append("agent task stop failed: ${outcome.detail}")
                        }
                    }
                }, "omb-harness-task-stop").start()
                return START_STICKY
            }
        }
        if (!booting) {
            booting = true
            worker.execute { boot() }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopping = true
        releaseWakeLock()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        append("Android requested foreground service stop (type $fgsType)")
        publish(HarnessPhase.ERROR, getString(R.string.harness_foreground_timeout), -1,
            retryable = true, updateNotification = false)
    }

    override fun onDestroy() {
        stopping = true
        stopProcess()
        worker.shutdownNow()
        logWriter.shutdown()
        releaseWakeLock()
        DeviceBridgeServer.stop()
        super.onDestroy()
    }

    // ---------------------------------------------------------------- boot

    private fun boot() {
        try {
            // Reopening with a healthy child still has to release the boot gate.
            if (stopping || process?.isAlive == true) return
            val env = AppEnv(this)
            bootRuntime(env)
        } finally {
            booting = false
        }
    }

    private fun bootRuntime(env: AppEnv) {
        try {
            publish(HarnessPhase.STARTING, "Preparing this device…", -1)
            env.prepareDirectories()

            publish(HarnessPhase.STARTING, "Checking bundled runtime…", -1)
            val installer = AssetInstaller(this)
            val installed = installer.install(::append, { copied, total ->
                if (stopping) return@install
                val message = if (total > 0) "Extracting runtime · $copied / $total files" else "Extracting runtime · $copied files"
                val percent = if (total > 0) (copied * 100 / total).coerceIn(0, 100) else -1
                publish(HarnessPhase.EXTRACTING, message, percent)
            }, cancelled = { stopping })
            if (installed.installed) {
                append("runtime extracted: ${installed.files} files, ${installed.bytes / (1024 * 1024)} MB")
            } else {
                append("runtime already current (versionCode ${BuildConfig.VERSION_CODE})")
            }
            env.seedDeviceMcpConfig()
            if (stopping) return

            publish(HarnessPhase.STARTING, "Linking harness executables…", -1)
            val problems = env.ensureBinaryLinks()
            if (problems.isEmpty()) {
                append("bin ready: ${env.binDir.absolutePath}")
            } else {
                // Surfaced, not swallowed: without these PATH names the three
                // drivers show as "not installed" in Settings → AI.
                problems.forEach { append("symlink problem: $it") }
                append("WARNING: ${problems.size} harness link(s) unavailable; driver discovery may be incomplete")
            }
            if (stopping) return

            publish(HarnessPhase.STARTING_SERVER, "Starting server…", -1)
            clearStalePauseOnFreshBoot()
            retireStaleServerLease(env)
            val started = startServer(env)
            watchExit(started, env)
            awaitListening(env)
        } catch (t: Throwable) {
            if (!stopping) fail(env, t)
        }
    }

    /**
     * A reboot, force-stop or APK upgrade can leave `paused` behind in the
     * durable task store while the server that set it is gone. A fresh boot
     * with no live server on the port must never start stuck in PAUSED —
     * the accessibility guard would refuse every phone tool.
     */
    private fun clearStalePauseOnFreshBoot() {
        if (BackendClient.health() != null) return // a live server owns the state
        val paused = AgentTaskTracker.current().state == AgentTaskTracker.State.PAUSED ||
            AgentTaskStore.read(this).state == AgentTaskTracker.State.PAUSED
        if (!paused) return
        AgentTaskTracker.update(state = AgentTaskTracker.State.IDLE, title = "", detail = "")
        append("cleared leftover PAUSED task state from a previous run")
    }

    /**
     * Retires a stale `openmausbot-server.lease` before a new server spawns.
     *
     * An APK upgrade kills the old `:harness` process without a graceful
     * server exit, so the lease can survive with the old PID. Android then
     * reuses that PID for an unrelated system process, the lease looks
     * "alive", and the fresh server refuses the data directory
     * ("already using this data directory", exit code 1). If nothing answers
     * on 127.0.0.1:8799, no live server exists — the lease on disk is stale
     * by definition and is deleted (with its lock file) automatically.
     */
    private fun retireStaleServerLease(env: AppEnv) {
        if (BackendClient.health() != null) return // a live server owns the port
        val lease = File(env.dataDir, "openmausbot-server.lease")
        if (!lease.isFile) return
        append("stale server lease with no live server on 127.0.0.1:${BackendClient.PORT}; retiring it")
        try {
            if (!lease.delete()) lease.deleteOnExit()
            File(env.dataDir, "openmausbot-server.lease.lock").takeIf { it.isFile }?.delete()
        } catch (t: Throwable) {
            append("lease cleanup failed: ${t.message}")
        }
    }

    private fun startServer(env: AppEnv): Process {
        if (!env.nodeBinary.isFile) throw IllegalStateException("Missing ${env.nodeBinary.absolutePath}")
        if (!env.serverEntry.isFile) throw IllegalStateException("Missing ${env.serverEntry.absolutePath}")
        env.serverLog.parentFile?.mkdirs()

        val builder = ProcessBuilder(env.nodeBinary.absolutePath, env.serverEntry.absolutePath)
            .directory(env.filesDir)
            .redirectErrorStream(true)
            .redirectOutput(ProcessBuilder.Redirect.appendTo(env.serverLog))
        val child = builder.environment()
        // NODE_OPTIONS must be exactly ours: an inherited one (none on Android,
        // but be explicit) could add flags the server does not expect.
        child.remove("NODE_OPTIONS")
        child.putAll(env.environment())
        child["MOZE_RUNTIME_PROFILE"] = if (BuildConfig.BYO_LOCAL_LLM_ONLY) "community-byo" else "daily"

        val started = builder.start()
        process = started
        serverPid = pidOf(started)
        append("server spawned: pid $serverPid")
        append("  node=${env.nodeBinary.absolutePath}")
        append("  entry=${env.serverEntry.absolutePath}")
        append("  data=${env.dataDir.absolutePath}")
        return started
    }

    private fun watchExit(started: Process, env: AppEnv) {
        Thread({
            val code = try {
                started.waitFor()
            } catch (_: InterruptedException) {
                return@Thread
            }
            if (stopping || process !== started) return@Thread
            val tail = env.tail(env.serverLog, 16)
            append("server exited (code $code)")
            tail.forEach { append("server| $it") }
            publish(HarnessPhase.ERROR, "The server stopped (code $code). Open the log for details.", -1)
        }, "omb-harness-watch").start()
    }

    /** `Process.pid()` is a long on Java 9+; reflection keeps this working if a vendor runtime hides it. */
    private fun pidOf(process: Process): Int = try {
        when (val value = process.javaClass.getMethod("pid").invoke(process)) {
            is Int -> value
            is Long -> value.toInt()
            else -> -1
        }
    } catch (_: Throwable) {
        -1
    }

    /**
     * Waits for `/api/health` for as long as the child process is alive.
     *
     * A first start on a slow device (18k assets to extract, SQLite stores to
     * open, a cold JS bundle) can take minutes. A fixed deadline used to show
     * "The server did not answer within 180s." over a server that answered 20s
     * later, and the WebView never loaded. The wait now ends only when the
     * server answers or the process dies; after [SLOW_NOTICE_SECONDS] the
     * message says so and the overlay offers Restart as an escape hatch.
     */
    private fun awaitListening(env: AppEnv) {
        val startedAt = System.currentTimeMillis()
        var lastNotice = 0L
        while (!stopping) {
            if (process?.isAlive != true) {
                append("server process ended before listening")
                publish(HarnessPhase.ERROR, "The server ended before it could start.", -1)
                return
            }
            val health = BackendClient.health()
            if (health?.optString("app") == "openmausbot") {
                val reported = health.optInt("pid", -1)
                if (reported > 0) serverPid = reported
                val seconds = (System.currentTimeMillis() - startedAt) / 1000
                append("server ready at ${env.serverUrl} (pid $serverPid) after ${seconds}s")
                publish(HarnessPhase.READY, "Ready · 127.0.0.1:${BackendClient.PORT}", -1)
                return
            }
            val now = System.currentTimeMillis()
            if (now - lastNotice > 10_000) {
                lastNotice = now
                val seconds = (now - startedAt) / 1000
                val slow = seconds >= SLOW_NOTICE_SECONDS
                val message = if (slow) {
                    "Still starting after ${seconds}s · first start can take a few minutes"
                } else {
                    "Starting the server… ${seconds}s"
                }
                publish(HarnessPhase.STARTING_SERVER, message, -1, retryable = slow)
            }
            try {
                // Adaptive poll: the server usually answers within a couple of
                // seconds on a warm boot, so front-load the polling (40ms for
                // the first 2s) instead of always sleeping 250ms and paying up
                // to a quarter second of dead latency on every poll.
                Thread.sleep(when (now - startedAt) {
                    in 0 until 2_000 -> 40L
                    in 2_000 until 8_000 -> 100L
                    else -> 250L
                })
            } catch (_: InterruptedException) {
                return
            }
        }
    }

    private fun fail(env: AppEnv, error: Throwable) {
        append("ERROR: ${error.javaClass.simpleName}: ${error.message}")
        env.tail(env.serverLog, 16).forEach { append("server| $it") }
        publish(HarnessPhase.ERROR, error.message ?: error.javaClass.simpleName, -1)
    }

    // ------------------------------------------------------------- stopping

    private fun stopProcess() {
        val current = process ?: return
        process = null
        serverPid = -1
        try {
            current.destroy()
            if (!current.waitFor(3, TimeUnit.SECONDS)) current.destroyForcibly()
        } catch (_: Throwable) {
            current.destroyForcibly()
        }
    }

    // ----------------------------------------------------------- reporting

    private fun append(line: String) {
        val stamped = "${logTime.format(Date())} $line"
        synchronized(logLines) {
            logLines.addLast(stamped)
            while (logLines.size > MAX_LOG_LINES) logLines.removeFirst()
        }
        // The file write stays off the caller's thread: onCreate/onStartCommand
        // run on the main thread, and a slow append there is all Android needs
        // to report "executing service ... waited N ms" on a loaded device.
        try {
            val target = harnessLogFile
            val entry = stamped + "\n"
            logWriter.execute {
                try {
                    writeLogLine(target, entry)
                } catch (_: Throwable) {
                    // Logging must never take the harness down.
                }
            }
        } catch (_: Throwable) {
            // The queue is gone (service stopping); the in-memory copy remains.
        }
    }

    /** Appends one line on the single log writer thread, rotating at ~2 MB. */
    private fun writeLogLine(target: File, line: String) {
        target.parentFile?.mkdirs()
        val incoming = line.toByteArray(Charsets.UTF_8).size.toLong()
        if (target.isFile && target.length() > 0L && target.length() + incoming > MAX_HARNESS_LOG_BYTES) {
            rotateHarnessLog(target)
        }
        target.appendText(line)
    }

    /** Shifts harness.log -> .1 -> .2 -> .3 and drops the oldest backup. */
    private fun rotateHarnessLog(target: File) {
        val parent = target.parentFile ?: return
        val name = target.name
        for (index in MAX_HARNESS_LOG_BACKUPS downTo 1) {
            val dest = File(parent, "$name.$index")
            val src = if (index == 1) target else File(parent, "$name.${index - 1}")
            if (!src.isFile) continue
            try {
                if (index == MAX_HARNESS_LOG_BACKUPS) {
                    try {
                        Files.deleteIfExists(dest.toPath())
                    } catch (_: Throwable) {
                        dest.delete()
                    }
                }
                try {
                    Files.move(src.toPath(), dest.toPath(), StandardCopyOption.REPLACE_EXISTING)
                } catch (_: Throwable) {
                    if (dest.exists()) dest.delete()
                    if (!src.renameTo(dest) && index == 1) {
                        // Renames refused: still keep the log bounded.
                        RandomAccessFile(target, "rw").use { it.setLength(0L) }
                    }
                }
            } catch (_: Throwable) {
                if (index == 1) {
                    runCatching { RandomAccessFile(target, "rw").use { it.setLength(0L) } }
                }
            }
        }
    }

    private fun recentLogs(count: Int = 10): List<String> = synchronized(logLines) {
        logLines.toList().takeLast(count)
    }

    private fun publish(phase: HarnessPhase, message: String, progress: Int, retryable: Boolean = false, updateNotification: Boolean = true) {
        val status = HarnessStatus(
            phase = phase,
            message = message,
            progress = progress,
            port = BackendClient.PORT,
            pid = serverPid,
            logs = recentLogs(),
            retryable = retryable,
        )
        HarnessStatusBus.publish(this, status)
        if (!updateNotification) return
        val now = System.currentTimeMillis()
        if (phase != lastPhase || now - lastNotificationAt > 750) {
            lastPhase = phase
            lastNotificationAt = now
            try {
                val manager = getSystemService(android.app.NotificationManager::class.java)
                manager?.notify(NOTIFICATION_ID, buildNotification(phase, message, progress))
            } catch (_: SecurityException) {
                // POST_NOTIFICATIONS may be denied; the service still runs.
            }
        }
    }

    private fun buildNotification(phase: HarnessPhase, message: String, progress: Int): Notification {
        val stop = PendingIntent.getService(
            this,
            1,
            Intent(this, HarnessService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val restart = PendingIntent.getService(
            this,
            2,
            Intent(this, HarnessService::class.java).setAction(ACTION_RESTART),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = Notification.Builder(this, NotificationHelper.HARNESS_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setContentTitle(getString(R.string.harness_notification_title))
            .setContentText(message.ifBlank { phase.wire })
            .setContentIntent(NotificationHelper.openIntent(this, 0, null, null))
            .setOngoing(phase != HarnessPhase.ERROR && phase != HarnessPhase.STOPPED)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .addAction(Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_camera), getString(R.string.shortcut_snap_short), snapAndAsk()).build())
            .addAction(Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_diagnostics), getString(R.string.harness_notification_control), controlPanel()).build())
            .addAction(Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_stat_harness), getString(R.string.harness_notification_stop), stop).build())
            .addAction(Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_stat_harness), getString(R.string.harness_notification_restart), restart).build())
        if (progress in 0..100) {
            builder.setProgress(100, progress, false)
        } else if (phase == HarnessPhase.STARTING || phase == HarnessPhase.STARTING_SERVER) {
            builder.setProgress(0, 0, true)
        }
        return builder.build()
    }

    private fun controlPanel(): PendingIntent =
        PendingIntent.getActivity(
            this,
            3,
            Intent(this, ControlCenterActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun snapAndAsk(): PendingIntent =
        PendingIntent.getActivity(
            this,
            4,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                .putExtra(MainActivity.EXTRA_ACTION, "snap_and_ask"),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun startInForeground(notification: Notification) {
        when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ->
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ->
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_NONE)
            else -> startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun acquireWakeLock() {
        try {
            val power = getSystemService(POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "OpenMausBot:harness").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Throwable) {
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
    }

    companion object {
        const val ACTION_START = "com.openmausbot.android.action.START"
        const val ACTION_STOP = "com.openmausbot.android.action.STOP"
        const val ACTION_RESTART = "com.openmausbot.android.action.RESTART"

        private const val NOTIFICATION_ID = 4101
        private const val MAX_LOG_LINES = 400
        private const val MAX_HARNESS_LOG_BYTES = 2L * 1024L * 1024L
        private const val MAX_HARNESS_LOG_BACKUPS = 3

        /** After this long on "Starting server…", the overlay offers Restart while still waiting. */
        private const val SLOW_NOTICE_SECONDS = 180L

        fun start(context: android.content.Context) {
            try {
                val intent = Intent(context, HarnessService::class.java).setAction(ACTION_START)
                androidx.core.content.ContextCompat.startForegroundService(context, intent)
            } catch (t: Throwable) {
                android.util.Log.e("OMB-Harness", "cannot start the harness service", t)
            }
        }

        fun restart(context: android.content.Context) {
            try {
                val intent = Intent(context, HarnessService::class.java).setAction(ACTION_RESTART)
                androidx.core.content.ContextCompat.startForegroundService(context, intent)
            } catch (t: Throwable) {
                android.util.Log.e("OMB-Harness", "cannot restart the harness service", t)
            }
        }

        fun stop(context: android.content.Context) {
            try {
                androidx.core.content.ContextCompat.startForegroundService(
                    context,
                    Intent(context, HarnessService::class.java).setAction(ACTION_STOP),
                )
            } catch (t: Throwable) {
                android.util.Log.e("OMB-Harness", "cannot stop the harness service", t)
            }
        }
    }
}
