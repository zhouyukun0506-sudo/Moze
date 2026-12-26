package com.openmausbot.android

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.StatFs
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.speech.tts.TextToSpeech
import android.util.Log
import androidx.core.content.FileProvider
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.SecureRandom
import java.util.Locale
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * The loopback half of the built-in Android device MCP server.
 *
 * The `:harness` process owns the Android context, so it also owns the real
 * device capabilities: notifications, speech, vibration, sharing, clipboard and
 * workspace files. The MCP server (`harnesses/android-mcp/server.mjs`) runs as a
 * child of the OpenMausBot server and calls this bridge over 127.0.0.1 with a
 * per-boot bearer token. Nothing is reachable from outside the device.
 */
class DeviceBridgeServer internal constructor(internal val context: Context) {

    private val random = SecureRandom()
    private val token = ByteArray(32).also(random::nextBytes).joinToString("") { "%02x".format(it) }
    private val io = Executors.newCachedThreadPool { runnable -> Thread(runnable, "omb-device-bridge") }
    private var socket: ServerSocket? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var statusLoop: java.util.concurrent.ScheduledExecutorService? = null

    /** Last time an MCP call drove the phone (taps/swipes/typing) or organized files. */
    @Volatile private var lastPhoneControlAt = 0L
    @Volatile private var lastFilesAt = 0L
    @Volatile private var lastExplicitStateAt = 0L
    @Volatile private var chatBusy = false
    @Volatile private var chatBecameBusy = false
    @Volatile private var lastChatSampleAt = 0L
    @Volatile private var activeBotId = ""
    @Volatile private var activeThreadId = ""
    /** Wall-clock time of the last server-accepted Stop, until the server confirms idle. */
    @Volatile private var stopAcceptedAt = 0L
    private val bridgeStartedAt = System.currentTimeMillis()
    private var localAlerts: MozeLocalNotificationRules.Alerts? = null

    @Volatile
    var port: Int = 0
        private set

    fun start() {
        if (socket != null) return
        val server = ServerSocket(0, 32, InetAddress.getByName("127.0.0.1"))
        socket = server
        port = server.localPort
        HarnessContextHolder.set(context)
        TaskNotifications.ensureChannel(context)
        writeDescriptor()
        io.execute { acceptLoop(server) }
        startStatusLoop()
    }

    fun stop() {
        try {
            socket?.close()
        } catch (_: Throwable) {
        }
        socket = null
        statusLoop?.shutdownNow()
        statusLoop = null
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Throwable) {
        }
        tts = null
        ttsReady = false
        io.shutdownNow()
    }

    /**
     * Live Updates bridge: poll the phone server's actual bot/turn states so
     * background chat turns (thinking/streaming) surface in the status bar
     * even when the phone is just sitting in a pocket. Explicit MCP phone
     * control and file organizing stamp their own recency times, which win
     * over the chat state. A confirmed new turn can replace an old terminal
     * state, but never a pause requested by the person.
     */
    private fun startStatusLoop() {
        if (statusLoop != null) return
        val scheduler = java.util.concurrent.Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "omb-task-status").apply { isDaemon = true }
        }
        statusLoop = scheduler
        scheduler.scheduleWithFixedDelay({
            try {
                pollChatBusy()
                reconcileTaskState()
                pollLocalAlerts()
            } catch (_: Throwable) {
            }
        }, 4, 4, java.util.concurrent.TimeUnit.SECONDS)
    }

    /** Deliberately pin the phone workspace: never poll another computer
     * because the currently selected brain changed during a background tick. */
    private fun readLocal(path: String): JSONObject? {
        val response = localAuthorized(context, "GET", path, timeoutMs = 2_000)
        return if (response.code in 200..299) JSONObject(response.body) else null
    }

    private fun pollChatBusy() {
        val data = runCatching { readLocal("/api/bots?messages=0&phoneIndex=1") }.getOrNull() ?: return
        val bots = data.optJSONArray("bots") ?: return
        fun working(row: JSONObject) =
            MozeLocalNotificationRules.working(row.optBoolean("busy"), row.optString("activity"))
        val busy = (0 until bots.length()).any { i ->
            val bot = bots.optJSONObject(i) ?: return@any false
            if (working(bot)) return@any true
            val tasks = bot.optJSONArray("tasks") ?: return@any false
            (0 until tasks.length()).any { j -> tasks.optJSONObject(j)?.let(::working) == true }
        }
        // A truncated view cannot assert idle. Keep previously verified active
        // state only until it expires; a newly seen active task is conclusive.
        val truncated = data.optBoolean("phoneIndexMore")
        if (!busy && truncated) return
        val refs = busyTurns(data)
        TaskNotifications.observeIndex(bots, refs, truncated)
        // A truncated listing cannot prove uniqueness, so only remember a
        // server target when the whole phone index showed exactly one turn.
        activeBotId = if (!truncated && refs.size == 1) refs[0].first else ""
        activeThreadId = if (!truncated && refs.size == 1) refs[0].second else ""
        chatBecameBusy = busy && !chatBusy
        chatBusy = busy
        lastChatSampleAt = System.currentTimeMillis()
        if (!truncated) {
            if (!busy) {
                // Server confirmed no running turn: end any post-Stop settle window.
                AgentTaskTracker.noteServerIdle()
                stopAcceptedAt = 0L
            } else if (stopAcceptedAt > 0L && newestTurnStartedAt(data) > stopAcceptedAt) {
                // A turn whose server-side start time is after our accepted Stop
                // is a newer turn, not the interrupted one; let it surface.
                AgentTaskTracker.noteServerIdle()
                stopAcceptedAt = 0L
            }
        }
    }

    private fun pollLocalAlerts() {
        if (!NotificationHelper.notificationsAllowed(context)) return
        val data = runCatching { readLocal("/api/notifications") }.getOrNull() ?: return
        val rows = data.optJSONArray("notifications") ?: return
        val candidates = (0 until minOf(256, rows.length())).mapNotNull(rows::optJSONObject)
        val inForeground = runCatching {
            context.getSystemService(android.app.ActivityManager::class.java)?.runningAppProcesses?.any {
                it.processName == context.packageName &&
                    it.importance <= android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
            } == true
        }.getOrDefault(false)
        val state = alerts()
        val chosen = state.take(candidates.map {
            MozeLocalNotificationRules.Alert(it.optString("id"), it.optLong("at"), it.optBoolean("read"), it.optString("kind"))
        }, System.currentTimeMillis(), inForeground)
        persistAlerts(state)
        val validId = Regex("[A-Za-z0-9_-]{1,128}")
        for (row in candidates.distinctBy { it.optString("id") }) {
            val id = row.optString("id")
            if (id !in chosen) continue
            val payload = JSONObject().apply {
                put("tag", "moze:local-alert:$id")
                put("title", row.optString("title").take(160))
                // The notification is private on the lock screen, and never
                // includes a requested credential or an untrusted URL action.
                if (row.optString("kind") != "secret") put("body", row.optString("body").take(240))
                // Local alerts come from this device's local server workspace.
                put("workspaceId", "local")
                put("workspaceMode", "local")
                // Exact source ids travel only when the server actually put
                // them on the row. A legacy feed entry without them stays a
                // legacy notification (conversation run picker), never a guess.
                for (field in listOf("botId", "threadId", "turnId", "runId", "noticeId", "messageId")) {
                    if (!row.has(field) || row.isNull(field)) continue
                    val value = row.optString(field)
                    if (value.isNotEmpty() && value.length <= 200 && validId.matches(value)) put(field, value)
                }
            }
            NotificationHelper.showFromPage(context, payload)
        }
    }

    /** Loads persisted seen ids/cursor once per bridge instance; first run ignores pre-start history. */
    private fun alerts(): MozeLocalNotificationRules.Alerts {
        localAlerts?.let { return it }
        val prefs = context.getSharedPreferences(ALERTS_PREFS, Context.MODE_PRIVATE)
        val seen = LinkedHashMap<String, Long>()
        prefs.getString(KEY_ALERTS_SEEN, null)?.let { raw ->
            runCatching {
                val obj = JSONObject(raw)
                obj.keys().forEach { key ->
                    val at = obj.optLong(key, 0L)
                    if (at > 0L) seen[key] = at
                }
            }
        }
        val created = MozeLocalNotificationRules.Alerts(
            startedAt = bridgeStartedAt,
            persistedSeen = seen,
            persistedCursor = prefs.getLong(KEY_ALERTS_CURSOR, 0L),
        )
        localAlerts = created
        return created
    }

    private fun persistAlerts(state: MozeLocalNotificationRules.Alerts) {
        try {
            val seen = JSONObject()
            for ((id, at) in state.seenSnapshot()) seen.put(id, at)
            context.getSharedPreferences(ALERTS_PREFS, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_ALERTS_SEEN, seen.toString())
                .putLong(KEY_ALERTS_CURSOR, state.cursor)
                .apply()
        } catch (_: Throwable) {
            // Persistence is best effort; a failed write must not block alerts.
        }
    }

    private fun reconcileTaskState() {
        // A Stop request is in flight: leave the tracker untouched until the
        // server accepts or refuses it (HarnessService owns that transition).
        if (AgentTaskTracker.isStopPending()) return
        val current = AgentTaskTracker.current()
        val now = System.currentTimeMillis()
        val settling = AgentTaskTracker.stopSettling()
        val effectiveChatBusy = chatBusy && !settling
        val newTurn = effectiveChatBusy && chatBecameBusy
        chatBecameBusy = false
        if (now - lastChatSampleAt > 20_000L) chatBusy = false
        val uniqueBotId = activeBotId
        val uniqueThreadId = activeThreadId
        when (current.state) {
            AgentTaskTracker.State.DONE, AgentTaskTracker.State.ERROR -> {
                if (newTurn && effectiveChatBusy) {
                    AgentTaskTracker.update(
                        state = AgentTaskTracker.State.THINKING,
                        title = "", detail = "", progress = -1, target = "",
                        botId = uniqueBotId, threadId = uniqueThreadId,
                    )
                }
            }
            AgentTaskTracker.State.IDLE, AgentTaskTracker.State.THINKING, AgentTaskTracker.State.OPERATING_PHONE, AgentTaskTracker.State.ORGANIZING_FILES -> {
                val explicitFresh = now - lastExplicitStateAt < EXPLICIT_STATE_HOLD_MS
                val phoneFresh = now - lastPhoneControlAt < PHONE_ACTIVITY_WINDOW_MS
                val filesFresh = now - lastFilesAt < PHONE_ACTIVITY_WINDOW_MS
                val desired = when {
                    // After an accepted Stop, stale chat/phone/explicit stamps
                    // must not resurrect an active state while the server settles.
                    settling -> AgentTaskTracker.State.IDLE
                    explicitFresh && current.state.active() -> current.state
                    phoneFresh -> AgentTaskTracker.State.OPERATING_PHONE
                    filesFresh -> AgentTaskTracker.State.ORGANIZING_FILES
                    effectiveChatBusy -> AgentTaskTracker.State.THINKING
                    else -> AgentTaskTracker.State.IDLE
                }
                val idsStale = current.botId != uniqueBotId || current.threadId != uniqueThreadId
                if (desired != current.state) {
                    if (desired == AgentTaskTracker.State.THINKING) {
                        AgentTaskTracker.update(
                            state = desired,
                            title = "", detail = "", progress = -1, target = "",
                            botId = uniqueBotId, threadId = uniqueThreadId,
                        )
                    } else if (desired == AgentTaskTracker.State.IDLE) {
                        // Terminal IDLE clears botId/threadId automatically.
                        AgentTaskTracker.update(state = desired, title = "", detail = "", progress = -1, target = "")
                    } else if (idsStale) {
                        AgentTaskTracker.update(state = desired, botId = uniqueBotId, threadId = uniqueThreadId)
                    } else {
                        AgentTaskTracker.update(state = desired)
                    }
                    notifyTaskState(desired)
                } else if (desired.active()) {
                    if (idsStale) {
                        // Keep the Stop action's server target current.
                        AgentTaskTracker.update(
                            state = desired,
                            title = current.title, detail = current.detail,
                            progress = current.progress, target = current.target,
                            botId = uniqueBotId, threadId = uniqueThreadId,
                        )
                    } else {
                        // Keep the chronometer/progress fresh.
                        AgentTaskTracker.push(current)
                    }
                }
            }
            AgentTaskTracker.State.PAUSED -> {
                // Pause is local-only; keep the Stop action's server target in
                // sync with whatever turn is actually running server-side.
                AgentTaskTracker.syncTarget(uniqueBotId, uniqueThreadId)
            }
        }
    }

    /** Called after the server accepted Stop: drop stale recency/sampling so nothing resurrects. */
    private fun clearAfterTaskStop() {
        lastPhoneControlAt = 0L
        lastFilesAt = 0L
        lastExplicitStateAt = 0L
        chatBusy = false
        chatBecameBusy = false
        lastChatSampleAt = 0L
        activeBotId = ""
        activeThreadId = ""
        stopAcceptedAt = System.currentTimeMillis()
    }

    private fun writeDescriptor() {
        val file = AppEnv(context).deviceBridgeFile
        var temp: File? = null
        try {
            val dir = file.parentFile ?: throw IllegalStateException("descriptor has no parent directory")
            dir.mkdirs()
            // Unique temp beside the target; the descriptor is replaced only by
            // an atomic rename so readers never see a truncated/missing file.
            val staged = File(dir, ".${file.name}.${UUID.randomUUID()}.tmp")
            temp = staged
            staged.writeText(
                JSONObject()
                    .put("port", port)
                    .put("token", token)
                    .put("pid", android.os.Process.myPid())
                    .toString(),
            )
            restrictToOwner(staged)
            try {
                Files.move(
                    staged.toPath(),
                    file.toPath(),
                    StandardCopyOption.ATOMIC_MOVE,
                    StandardCopyOption.REPLACE_EXISTING,
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(staged.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
            temp = null
        } catch (t: Throwable) {
            Log.w(TAG, "cannot write the device bridge descriptor", t)
        } finally {
            try {
                temp?.delete()
            } catch (_: Throwable) {
            }
        }
    }

    private fun restrictToOwner(file: File) {
        try {
            // 0600: owner read/write only, matching the descriptor's token secrecy.
            android.system.Os.chmod(file.absolutePath, 0x180)
        } catch (_: Throwable) {
            try {
                file.setReadable(false, false)
                file.setReadable(true, true)
                file.setWritable(false, false)
                file.setWritable(true, true)
                file.setExecutable(false, false)
            } catch (_: Throwable) {
            }
        }
    }

    private fun acceptLoop(server: ServerSocket) {
        while (!server.isClosed) {
            try {
                val client = server.accept()
                io.execute { serve(client) }
            } catch (_: Throwable) {
                if (server.isClosed) return
            }
        }
    }

    private fun serve(client: Socket) {
        client.use { connection ->
            // android_ui_wait (<=15s) and android_ui_sequence (12 steps with
            // waits) are long calls; android_web_open can hold up to ~90s on a
            // slow page. 130s covers them without hanging forever.
            connection.soTimeout = 130_000
            val input = BufferedInputStream(connection.getInputStream())
            val head = readHead(input) ?: return@use
            val lines = head.split("\r\n")
            val requestLine = lines.firstOrNull()?.split(" ") ?: return@use
            if (requestLine.size < 2) return@use
            val method = requestLine[0]
            val pathName = requestLine[1].substringBefore('?')
            val headers = lines.drop(1).mapNotNull { line ->
                val index = line.indexOf(':')
                if (index <= 0) null else line.substring(0, index).trim().lowercase() to line.substring(index + 1).trim()
            }.toMap()
            val length = headers["content-length"]?.toIntOrNull() ?: 0
            val body = if (length > 0) readBody(input, length) else ""
            val authorization = headers["authorization"] ?: ""

            if (pathName == "/health") {
                respond(connection.getOutputStream(), 200, JSONObject().put("ok", true).put("port", port).toString())
                return@use
            }
            if (pathName != "/call" || method != "POST") {
                respond(connection.getOutputStream(), 404, JSONObject().put("error", "not found").toString())
                return@use
            }
            val expected = "Bearer $token".toByteArray(Charsets.UTF_8)
            val presented = authorization.toByteArray(Charsets.UTF_8)
            if (!java.security.MessageDigest.isEqual(presented, expected)) {
                respond(connection.getOutputStream(), 401, JSONObject().put("error", "unauthorized").toString())
                return@use
            }
            val request = try {
                JSONObject(body)
            } catch (_: Throwable) {
                respond(connection.getOutputStream(), 400, JSONObject().put("error", "invalid JSON").toString())
                return@use
            }
            val tool = request.optString("tool")
            val args = request.optJSONObject("args") ?: JSONObject()
            val response = try {
                JSONObject().put("ok", true).put("result", call(tool, args))
            } catch (t: Throwable) {
                JSONObject().put("ok", false).put("error", t.message ?: t.javaClass.simpleName)
            }
            respond(connection.getOutputStream(), 200, response.toString())
        }
    }

    private fun call(tool: String, args: JSONObject): Any = when (tool) {
        "android_device_info" -> deviceInfo()
        "android_clipboard" -> clipboard(args)
        "android_notify" -> notify(args)
        "android_tts" -> tts(args)
        "android_vibrate" -> vibrate(args)
        "android_share" -> share(args)
        "android_workspace_files" -> workspaceFiles(args)
        // Milestone 9: Phone File Organizer (SafetyPolicy-enforced).
        "android_files_list" -> { stampFiles(); SafetyFiles.list(this, args) }
        "android_files_search" -> { stampFiles(); SafetyFiles.search(this, args) }
        "android_files_read" -> { stampFiles(); SafetyFiles.read(this, args) }
        "android_files_organize" -> { stampFiles(); SafetyFiles.organize(this, args) }
        "android_files_trash" -> { stampFiles(); SafetyFiles.trash(this, args) }
        "android_safety_policy" -> safetyPolicy(args)
        // Milestone 9: Live Updates / 流体云 task status.
        "android_task_status" -> taskStatus(args)
        // Milestone 9: Accessibility Phone Control.
        "android_ui_tree" -> a11y {
            stampPhoneControl()
            it.uiTree(args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY))
        }
        "android_ui_tap" -> a11y {
            stampPhoneControl()
            val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
            val text = args.optString("text").trim()
            val viewId = args.optString("viewId").trim()
            val result = if (text.isNotBlank() || viewId.isNotBlank()) {
                it.tapSelector(text, viewId, displayId = displayId)
            } else {
                it.tap(args.optDouble("x", 0.0).toFloat(), args.optDouble("y", 0.0).toFloat(), displayId = displayId)
            }
            attachTree(args, it, result, displayId)
        }
        "android_ui_long_press" -> a11y {
            stampPhoneControl()
            val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
            attachTree(args, it, it.longPress(
                args.optDouble("x", 0.0).toFloat(),
                args.optDouble("y", 0.0).toFloat(),
                args.optLong("durationMs", 600),
                displayId = displayId,
            ), displayId)
        }
        "android_ui_swipe" -> a11y {
            stampPhoneControl()
            val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
            attachTree(args, it, it.swipe(
                args.optDouble("x1", 0.0).toFloat(), args.optDouble("y1", 0.0).toFloat(),
                args.optDouble("x2", 0.0).toFloat(), args.optDouble("y2", 0.0).toFloat(),
                args.optLong("durationMs", 400),
                displayId = displayId,
            ), displayId)
        }
        "android_ui_type" -> a11y {
            stampPhoneControl()
            val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
            attachTree(args, it, it.typeText(args.optString("text"), displayId = displayId), displayId)
        }
        "android_ui_global" -> a11y {
            stampPhoneControl()
            val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
            attachTree(args, it, it.global(args.optString("action"), displayId = displayId), displayId)
        }
        "android_launch_app" -> a11y {
            stampPhoneControl()
            val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
            attachTree(args, it, it.launchApp(args.optString("packageName"), args.optString("appName"), displayId = displayId), displayId)
        }
        // Milestone 11: high-speed compound phone tools (one MCP round-trip
        // for scroll+find, condition waits, and multi-step UI flows).
        "android_ui_scroll_find" -> a11y { stampPhoneControl(); attachTree(args, it, it.scrollFind(args), args.optInt("displayId", 0)) }
        "android_ui_wait" -> a11y { stampPhoneControl(); attachTree(args, it, it.uiWait(args), args.optInt("displayId", 0)) }
        "android_ui_sequence" -> a11y { stampPhoneControl(); attachTree(args, it, it.runSequence(args), args.optInt("displayId", 0)) }
        // Milestone 12 Part 3: the virtual browser lives in :app (WebView);
        // forward the android_web_* calls to that process's loopback bridge.
        "android_web_open", "android_web_state", "android_web_act", "android_web_takeover" -> forwardToWebBridge(tool, args)
        // Browser v2: the visible, multi-tab native browser (BrowserActivity),
        // also hosted in :app. These are the agent's path to the browser the
        // person can see, distinct from the off-screen android_web_* surface.
        "android_browser_open", "android_browser_state", "android_browser_act", "android_browser_screenshot" ->
            forwardToWebBridge(tool, args)
        // Milestone 12 Part 4: shell-hosted controlled VirtualDisplay.
        "android_vdisplay_status" -> vdisplayStatus()
        "android_vdisplay_create" -> vdisplayCreate(args)
        "android_vdisplay_launch" -> vdisplayLaunch(args)
        "android_vdisplay_screenshot" -> vdisplayScreenshot(args)
        "android_vdisplay_close" -> vdisplayClose(args)
        // Moze virtual screens: move the chat's curtain to a screen (the agent
        // calls this as android_virtual_screen, see harnesses/android-mcp).
        "android_virtual_screen" -> virtualScreen(args)
        // Milestone 13: ChatGPT-style Intelligence UI widget registry.
        "android_intelligence_ui" -> intelligenceUi(args)
        else -> throw IllegalArgumentException("Unknown Android tool: $tool")
    }

    // ------------------------------------------------------- virtual screens

    private fun virtualScreen(args: JSONObject): JSONObject {
        val screen = args.optString("screen").trim().lowercase().ifBlank { "browser" }
        val rawUrl = args.optString("url").trim().ifBlank { null }
        val url = rawUrl?.let { value ->
            val normalized = BrowserPolicy.normalize(value)
                ?: throw IllegalArgumentException("Only http:// and https:// addresses can open on the virtual Browser screen.")
            val refusal = SandboxUrlPolicy.virtualWebRefusal(normalized, BrowserBridge.ownPorts())
            if (refusal != null) throw IllegalArgumentException(refusal)
            normalized
        }
        val intent = Intent(VirtualScreenAction.ACTION)
            .setPackage(context.packageName)
            .putExtra(VirtualScreenAction.EXTRA_TAB, screen)
        if (url != null) intent.putExtra(VirtualScreenAction.EXTRA_URL, url)
        context.sendBroadcast(intent)
        return JSONObject().apply {
            put("ok", true)
            put("screen", screen)
            if (url != null) put("url", url) else put("url", JSONObject.NULL)
        }
    }

    // --------------------------------------------------- m12 vdisplay tools

    private fun vdisplayStatus(): JSONObject {
        val state = ShellDisplayClient.readState(context)
        val adbState = try {
            AdbShellManager.get(context).state()
        } catch (t: Throwable) {
            "Unpaired"
        }
        return JSONObject().apply {
            put("adb", adbState)
            if (state != null) {
                val alive = try {
                    ShellDisplayClient.status(context, state)
                } catch (t: Throwable) {
                    "ERR ${t.message}"
                }
                put("displayId", state.optInt("displayId", -1))
                put("width", state.optInt("width", 0))
                put("height", state.optInt("height", 0))
                put("dpi", state.optInt("dpi", 0))
                put("daemon", alive)
            } else {
                put("displayId", JSONObject.NULL)
                put("daemon", "no virtual display")
            }
        }
    }

    private fun vdisplayCreate(args: JSONObject): JSONObject {
        val width = args.optInt("width", 720).coerceIn(240, 1920)
        val height = args.optInt("height", 1280).coerceIn(240, 2560)
        val dpi = args.optInt("dpi", 280).coerceIn(120, 640)
        val state = ShellDisplayClient.create(context, width, height, dpi)
        return JSONObject()
            .put("displayId", state.optInt("displayId", -1))
            .put("width", state.optInt("width", width))
            .put("height", state.optInt("height", height))
            .put("dpi", state.optInt("dpi", dpi))
    }

    private fun vdisplayLaunch(args: JSONObject): JSONObject {
        val packageName = args.optString("packageName").trim()
        val appName = args.optString("appName").trim()
        val target = when {
            packageName.isNotBlank() -> packageName
            appName.isNotBlank() -> resolveAppByName(appName)
            else -> throw IllegalArgumentException("packageName or appName is required.")
        }
        if (!AutomationPolicy.validPackageName(target)) {
            throw IllegalArgumentException("Invalid package name: $target")
        }
        if (context.packageManager.getLaunchIntentForPackage(target) == null) {
            throw IllegalArgumentException("No launchable app: $target")
        }
        val reply = ShellDisplayClient.command(context, "launch $target", 20_000)
        if (!reply.startsWith("OK")) throw IllegalStateException(reply)
        return JSONObject().put("launched", target).put("reply", reply)
    }

    private fun vdisplayScreenshot(args: JSONObject): JSONObject {
        val png = ShellDisplayClient.screenshotPng(context)
            ?: throw IllegalStateException("No frame available from the virtual display.")
        val dir = File(WorkspaceStore(context).active().dir, "captures")
        dir.mkdirs()
        val file = File(dir, "vdisplay-${System.currentTimeMillis()}.png")
        file.outputStream().use { it.write(png) }
        val state = ShellDisplayClient.readState(context)
        return JSONObject()
            .put("file", file.absolutePath)
            .put("bytes", png.size)
            .put("displayId", state?.optInt("displayId", -1) ?: -1)
    }

    private fun vdisplayClose(args: JSONObject): JSONObject {
        ShellDisplayClient.close(context)
        return JSONObject().put("closed", true)
    }

    // --------------------------------------------------- m13 intelligence UI

    /**
     * Registers an Intelligence UI widget and returns the ready-to-embed
     * ```intelligence-ui fenced block. JSON kinds carry `spec`; the `html`
     * kind carries self-contained markup (external `<script src>` / remote
     * stylesheets are rejected so widgets always work offline and a hostile
     * payload cannot phone home). Compact payloads embed inline; large ones
     * embed a `{"widgetId"}` reference the widget runtime resolves through
     * the `widget.get` bridge call.
     */
    private fun intelligenceUi(args: JSONObject): JSONObject {
        val title = args.optString("title").trim().ifBlank { "Interactive widget" }.take(80)
        val kind = args.optString("kind").trim()
        if (kind !in IUI_KINDS) {
            throw IllegalArgumentException("kind must be one of: ${IUI_KINDS.joinToString()}")
        }
        val inlinePreferred = args.optBoolean("inlinePreferred", true)
        val record = JSONObject()
        if (kind == "html") {
            val html = args.optString("html")
            if (html.isBlank()) throw IllegalArgumentException("html is required for kind=html.")
            if (html.toByteArray(Charsets.UTF_8).size > IUI_MAX_HTML_BYTES) {
                throw IllegalArgumentException("html exceeds ${IUI_MAX_HTML_BYTES / 1024} KB.")
            }
            val lower = html.lowercase()
            val external = Regex("""<script[^>]+src\s*=\s*["']?(?:https?:)?//""", RegexOption.IGNORE_CASE)
            if (external.containsMatchIn(lower) ||
                Regex("""<script[^>]+src\s*=\s*["']https?:""", RegexOption.IGNORE_CASE).containsMatchIn(lower) ||
                Regex("""<link[^>]+href\s*=\s*["']https?:""", RegexOption.IGNORE_CASE).containsMatchIn(lower)
            ) {
                throw IllegalArgumentException("External <script src>/<link href> URLs are not allowed: widgets must work offline.")
            }
            record.put("html", html)
        } else {
            val spec = args.optJSONObject("spec")
                ?: throw IllegalArgumentException("spec is required for kind=$kind.")
            val encoded = spec.toString()
            if (encoded.toByteArray(Charsets.UTF_8).size > IUI_MAX_SPEC_BYTES) {
                throw IllegalArgumentException("spec exceeds ${IUI_MAX_SPEC_BYTES / 1024} KB.")
            }
            val keys = spec.keys().asSequence().toList()
            if (keys.none { it in IUI_SPEC_KEYS }) {
                throw IllegalArgumentException("spec needs one of: ${IUI_SPEC_KEYS.joinToString()}")
            }
            record.put("spec", spec)
        }
        if (args.has("state") && args.opt("state") is JSONObject) record.put("state", args.optJSONObject("state"))
        val stored = WidgetStore(context).put(title, kind, record)
        val widgetId = stored.optString("widgetId")

        // Embed block: inline when it fits, else a reference the runtime resolves.
        var inline = inlinePreferred
        var payload = JSONObject().apply {
            put("type", "intelligence-ui")
            put("kind", kind)
            put("title", title)
            put("widgetId", widgetId)
            if (record.has("spec")) put("spec", record.optJSONObject("spec"))
            if (record.has("html")) put("html", record.optString("html"))
        }.toString()
        if (payload.toByteArray(Charsets.UTF_8).size > IUI_INLINE_BYTES) inline = false
        if (!inline) {
            payload = JSONObject().apply {
                put("type", "intelligence-ui")
                put("widgetId", widgetId)
                put("title", title)
            }.toString()
        }
        val embedBlock = "```intelligence-ui\n$payload\n```"
        return JSONObject().apply {
            put("ok", true)
            put("widgetId", widgetId)
            put("title", title)
            put("kind", kind)
            put("inline", inline)
            put("file", File(AppEnv(context).dataDir, "widgets/$widgetId.json").absolutePath)
            put("embedBlock", embedBlock)
        }
    }

    /** Launcher-list resolution shared by android_launch_app and vdisplay launch. */
    private fun resolveAppByName(name: String): String {
        val query = name.trim().lowercase()
        val launchables = context.packageManager.queryIntentActivities(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER),
            0,
        )
        for (info in launchables) {
            val pkg = info.activityInfo.packageName
            val label = try {
                info.loadLabel(context.packageManager).toString()
            } catch (_: Throwable) {
                ""
            }
            if (!AutomationPolicy.validPackageName(pkg)) continue
            if (label.isNotBlank() && label.lowercase().contains(query)) return pkg
            if (pkg.lowercase().contains(query)) return pkg
        }
        throw IllegalArgumentException("No installed app matches: $name")
    }

    /**
     * Forwards an android_web_* call to the WebBridgeServer inside :app
     * (the process that owns the virtual WebView). The descriptor is
     * `filesDir/web-bridge.json`, shared by both processes. A missing
     * descriptor means :app has not run yet — explain instead of failing hard.
     */
    private fun forwardToWebBridge(tool: String, args: JSONObject): Any {
        val descriptorFile = File(AppEnv(context).filesDir, "web-bridge.json")
        val descriptor = try {
            JSONObject(descriptorFile.readText())
        } catch (_: Throwable) {
            throw IllegalStateException(
                "The virtual browser runs inside the OpenMausBot app. Open the OpenMausBot app once (it brings the web bridge up), then try again.",
            )
        }
        val port = descriptor.optInt("port", 0)
        val token = descriptor.optString("token")
        if (port <= 0 || token.isBlank()) {
            throw IllegalStateException("The web bridge descriptor is invalid; reopen the OpenMausBot app.")
        }
        val connection = try {
            java.net.Socket("127.0.0.1", port).apply { soTimeout = 90_000 }
        } catch (t: Throwable) {
            throw IllegalStateException("The web bridge is not reachable (${t.message}). Open the OpenMausBot app and try again.")
        }
        try {
            val body = JSONObject().put("tool", tool).put("args", args).toString()
            val output = connection.getOutputStream()
            val header = "POST /call HTTP/1.1\r\nhost: 127.0.0.1\r\ncontent-type: application/json\r\n" +
                "authorization: Bearer $token\r\ncontent-length: ${body.toByteArray(Charsets.UTF_8).size}\r\n" +
                "connection: close\r\n\r\n"
            output.write(header.toByteArray(Charsets.US_ASCII))
            output.write(body.toByteArray(Charsets.UTF_8))
            output.flush()
            val input = java.io.BufferedInputStream(connection.getInputStream())
            val response = parseHttpResponse(input)
            val json = try {
                JSONObject(response.body)
            } catch (_: Throwable) {
                throw IllegalStateException("The web bridge answered with an unreadable payload.")
            }
            if (response.code != 200) {
                throw IllegalStateException(json.optString("error", "web bridge answered ${response.code}"))
            }
            if (json.optBoolean("ok") != true) {
                throw IllegalStateException(json.optString("error", "The web bridge refused the call."))
            }
            return json.opt("result") ?: JSONObject()
        } finally {
            try {
                connection.close()
            } catch (_: Throwable) {
            }
        }
    }

    private class HttpReply(val code: Int, val body: String)

    private fun parseHttpResponse(input: java.io.BufferedInputStream): HttpReply {
        val head = StringBuilder()
        var previous3 = -1
        var previous2 = -1
        var previous1 = -1
        while (head.length < 32 * 1024) {
            val value = input.read()
            if (value < 0) break
            head.append(value.toChar())
            if (previous1 == '\r'.code && previous2 == '\n'.code && previous3 == '\r'.code && value == '\n'.code) break
            previous3 = previous2
            previous2 = previous1
            previous1 = value
        }
        val lines = head.toString().split("\r\n")
        val code = lines.firstOrNull()?.split(" ")?.getOrNull(1)?.toIntOrNull() ?: 502
        val contentLength = lines.drop(1).firstOrNull { it.startsWith("content-length", ignoreCase = true) }
            ?.substringAfter(':')?.trim()?.toIntOrNull() ?: 0
        val bodyBuilder = StringBuilder()
        val buffer = ByteArray(contentLength.coerceAtMost(8 shl 20))
        var offset = 0
        while (offset < buffer.size) {
            val read = input.read(buffer, offset, buffer.size - offset)
            if (read < 0) break
            offset += read
        }
        bodyBuilder.append(String(buffer, 0, offset, Charsets.UTF_8))
        return HttpReply(code, bodyBuilder.toString())
    }

    /**
     * `returnTree` (default true): every action tool also returns the post-
     * action UI tree, so the model sees the next screen in one round-trip
     * instead of a follow-up android_ui_tree call.
     */
    private fun attachTree(
        args: JSONObject,
        service: MausBotAccessibilityService,
        result: JSONObject,
        displayId: Int = android.view.Display.DEFAULT_DISPLAY,
    ): JSONObject {
        if (args.optBoolean("returnTree", true)) {
            try {
                result.put("tree", service.uiTree(args.optString("query").trim(), DEFAULT_TREE_MAX_NODES, displayId))
            } catch (t: Throwable) {
                // The action itself succeeded; a tree failure must not mask it.
                result.put("treeError", t.message ?: "tree unavailable")
            }
        }
        return result
    }

    /** The android_ui_tree MCP schema caps maxNodes at 260. */
    private val DEFAULT_TREE_MAX_NODES = 160

    private fun stampPhoneControl() {
        lastPhoneControlAt = System.currentTimeMillis()
        val state = AgentTaskTracker.current().state
        if (!state.active() && state != AgentTaskTracker.State.PAUSED) {
            AgentTaskTracker.update(state = AgentTaskTracker.State.OPERATING_PHONE, title = "Operating the phone")
        }
    }

    private fun stampFiles() {
        SafetyPolicy.get(context).refreshAllFiles()
        lastFilesAt = System.currentTimeMillis()
        val state = AgentTaskTracker.current().state
        if (!state.active() && state != AgentTaskTracker.State.PAUSED) {
            AgentTaskTracker.update(state = AgentTaskTracker.State.ORGANIZING_FILES, title = "Organizing files")
        }
    }

    /** Explicit agent updates hold their state for a while before the loop re-evaluates. */
    private fun stampExplicit() {
        lastExplicitStateAt = System.currentTimeMillis()
    }

    /** Terminal/paused task states fade the Apple Intelligence glow immediately. */
    private fun notifyTaskState(state: AgentTaskTracker.State) {
        MausBotAccessibilityService.instance()?.onAgentTaskStateChanged(state)
    }

    // -------------------------------------------------------------- device

    private fun deviceInfo(): JSONObject {
        val env = AppEnv(context)
        val battery = battery()
        val network = network()
        val storage = try {
            StatFs(env.filesDir.absolutePath)
        } catch (_: Throwable) {
            null
        }
        val free = storage?.availableBytes ?: 0L
        val total = storage?.totalBytes ?: 0L
        return JSONObject().apply {
            put("model", Build.MODEL)
            put("manufacturer", Build.MANUFACTURER)
            put("device", Build.DEVICE)
            put("androidRelease", Build.VERSION.RELEASE)
            put("sdk", Build.VERSION.SDK_INT)
            put("batteryPercent", battery.first)
            put("charging", battery.second)
            put("networkType", network.first)
            put("networkValidated", network.second)
            put("storageFreeBytes", free)
            put("storageTotalBytes", total)
            put("storageFreeGb", Math.round(free / 1_073_741_824.0 * 10) / 10.0)
            put("storageTotalGb", Math.round(total / 1_073_741_824.0 * 10) / 10.0)
            put("workspace", WorkspaceStore(context).active().dir.absolutePath)
            put("appVersion", BuildConfig.VERSION_NAME)
        }
    }

    private fun battery(): Pair<Int, Boolean> {
        val manager = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val percent = manager?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
        val charging = try {
            val intent = context.registerReceiver(null, android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
        } catch (_: Throwable) {
            false
        }
        return percent to charging
    }

    private fun network(): Pair<String, Boolean> {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return "unknown" to false
        val active = manager.activeNetwork ?: return "offline" to false
        val capabilities = manager.getNetworkCapabilities(active) ?: return "unknown" to false
        val type = when {
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            else -> "unknown"
        }
        return type to capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }

    // ------------------------------------------------------------ clipboard

    private fun clipboard(args: JSONObject): JSONObject {
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            ?: throw IllegalStateException("The clipboard is unavailable.")
        return when (args.optString("action", "get")) {
            "set" -> {
                val text = args.optString("text")
                manager.setPrimaryClip(ClipData.newPlainText("OpenMausBot", text))
                JSONObject().put("ok", true).put("set", true).put("length", text.length)
            }
            else -> {
                val clip = manager.primaryClip
                val text = if (clip != null && clip.itemCount > 0) {
                    clip.getItemAt(0).coerceToText(context)?.toString().orEmpty()
                } else {
                    ""
                }
                JSONObject().put("text", text).put("empty", text.isEmpty())
            }
        }
    }

    // --------------------------------------------------------- notification

    private fun notify(args: JSONObject): JSONObject {
        val validRef = Regex("[A-Za-z0-9_.:@-]{1,200}")
        val payload = JSONObject().apply {
            put("title", args.optString("title").ifBlank { "OpenMausBot" })
            put("body", args.optString("body"))
            for (field in listOf("botId", "threadId", "turnId", "runId", "noticeId", "messageId")) {
                if (!args.has(field)) continue
                val value = args.optString(field).trim()
                if (value.isNotEmpty() && validRef.matches(value)) put(field, value)
            }
            // android_notify runs inside this device's local workspace server.
            put("workspaceId", "local")
            put("workspaceMode", "local")
            put("tag", "android-mcp:${System.currentTimeMillis()}")
        }
        val shown = NotificationHelper.showFromPage(context, payload)
        return JSONObject().put("shown", shown).put("title", payload.optString("title"))
    }

    // ------------------------------------------------------------------ tts

    private fun tts(args: JSONObject): JSONObject {
        if (args.optString("action", "speak") == "stop") {
            tts?.stop()
            return JSONObject().put("stopped", true)
        }
        val text = args.optString("text").trim()
        if (text.isEmpty()) throw IllegalArgumentException("text is required to speak.")
        val engine = engine(5_000)
        val language = args.optString("language").ifBlank { null }
        if (language != null) {
            val locale = Locale.forLanguageTag(language)
            if (!locale.language.isNullOrBlank()) {
                val result = engine.setLanguage(locale)
                if (result == TextToSpeech.LANG_MISSING_DATA || result == TextToSpeech.LANG_NOT_SUPPORTED) {
                    engine.setLanguage(Locale.getDefault())
                }
            }
        }
        val spoken = engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "omb-android-tts")
        return JSONObject().put("ok", spoken == TextToSpeech.SUCCESS).put("speaking", spoken == TextToSpeech.SUCCESS)
    }

    @Synchronized
    private fun engine(timeoutMs: Long): TextToSpeech {
        tts?.let { if (ttsReady) return it }
        val latch = CountDownLatch(1)
        val engine = TextToSpeech(context) { status ->
            ttsReady = status == TextToSpeech.SUCCESS
            latch.countDown()
        }
        tts = engine
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS) || !ttsReady) {
            throw IllegalStateException("The phone's text-to-speech engine did not start.")
        }
        return engine
    }

    // -------------------------------------------------------------- vibrate

    private fun vibrate(args: JSONObject): JSONObject {
        val duration = args.optLong("durationMs", 80).coerceIn(10, 2_000)
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        } ?: throw IllegalStateException("This phone has no vibrator.")
        vibrator.vibrate(VibrationEffect.createOneShot(duration, VibrationEffect.DEFAULT_AMPLITUDE))
        return JSONObject().put("vibrated", true).put("durationMs", duration)
    }

    // ---------------------------------------------------------------- share

    private fun share(args: JSONObject): JSONObject {
        val text = args.optString("text").trim()
        val url = args.optString("url").trim()
        val filePath = args.optString("filePath").trim()

        if (filePath.isNotEmpty()) {
            val file = File(filePath)
            if (!file.isFile) throw IllegalArgumentException("No such file: $filePath")
            val uri = fileUri(file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = context.contentResolver.getType(uri) ?: guessMime(file.name)
                putExtra(Intent.EXTRA_STREAM, uri)
                if (text.isNotEmpty()) putExtra(Intent.EXTRA_TEXT, text)
                clipData = ClipData.newUri(context.contentResolver, file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(Intent.createChooser(intent, "Share file").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return JSONObject().put("opened", "share-sheet").put("file", file.absolutePath)
        }
        if (url.isNotEmpty() && text.isEmpty()) {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            return JSONObject().put("opened", "browser").put("url", url)
        }
        val body = listOf(text, url).filter { it.isNotBlank() }.joinToString("\n")
        if (body.isEmpty()) throw IllegalArgumentException("text, url or filePath is required.")
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, body)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(Intent.createChooser(intent, "Share").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return JSONObject().put("opened", "share-sheet")
    }

    private fun fileUri(file: File): Uri = try {
        FileProvider.getUriForFile(context, DiagnosticsExporter.AUTHORITY, file)
    } catch (_: Throwable) {
        Uri.fromFile(file)
    }

    private fun guessMime(name: String): String = when (name.substringAfterLast('.', "").lowercase()) {
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "webp" -> "image/webp"
        "pdf" -> "application/pdf"
        "zip" -> "application/zip"
        "md", "txt", "json", "csv", "log" -> "text/plain"
        else -> "application/octet-stream"
    }

    // ------------------------------------------------------------ workspace

    private fun workspaceFiles(args: JSONObject): JSONObject {
        val store = WorkspaceStore(context)
        val root = store.active().dir
        val relative = args.optString("path").trim().trimStart('/')
        val target = if (relative.isEmpty()) root else File(root, relative)
        if (!target.canonicalPath.startsWith(root.canonicalPath)) {
            throw IllegalArgumentException("That path is outside the workspace.")
        }
        return when (args.optString("action", "list")) {
            "export" -> {
                if (!target.isFile) throw IllegalArgumentException("No such file: $relative")
                share(JSONObject().put("filePath", target.absolutePath))
            }
            else -> {
                val files = JSONArray()
                val base = if (target.isDirectory) target else target.parentFile ?: root
                base.listFiles()?.sortedBy { it.name.lowercase() }?.take(200)?.forEach { file ->
                    files.put(JSONObject().apply {
                        put("name", file.name)
                        put("path", file.relativeTo(root).path)
                        put("directory", file.isDirectory)
                        put("size", if (file.isFile) file.length() else 0)
                    })
                }
                JSONObject().apply {
                    put("workspace", root.absolutePath)
                    put("folder", base.relativeTo(root).path.ifBlank { "." })
                    put("files", files)
                }
            }
        }
    }

    // ------------------------------------------------------ m9 live updates

    private fun taskStatus(args: JSONObject): JSONObject {
        val hasArgs = args.length() > 0
        val task = if (!hasArgs) {
            AgentTaskTracker.current()
        } else {
            val stateText = args.optString("state")
            val state = if (stateText.isBlank()) {
                null
            } else {
                AgentTaskTracker.State.entries.firstOrNull { it.wire == stateText }
                    ?: throw IllegalArgumentException("Unknown state: $stateText")
            }
            stampExplicit()
            val updated = AgentTaskTracker.update(
                state = state,
                title = if (args.has("title")) args.optString("title") else null,
                detail = if (args.has("detail")) args.optString("detail") else null,
                progress = if (args.has("progress")) args.optInt("progress", -1) else null,
                target = if (args.has("target")) args.optString("target") else null,
                botId = if (args.has("botId")) args.optString("botId").trim().takeIf { SAFE_ID.matches(it) } else null,
                threadId = if (args.has("threadId")) args.optString("threadId").trim().takeIf { SAFE_ID.matches(it) } else null,
            )
            notifyTaskState(updated.state)
            updated
        }
        return AgentTaskStore.toJson(task)
    }

    // ---------------------------------------------------- m9 safety policy

    private fun safetyPolicy(args: JSONObject): JSONObject {
        val policy = SafetyPolicy.get(context)
        val action = args.optString("action", "status")
        policy.refreshAllFiles()
        when (action) {
            "set-mode" -> {
                val mode = when (args.optString("mode")) {
                    "confirm" -> SafetyPolicy.Mode.CONFIRM
                    "allow-authorized" -> SafetyPolicy.Mode.ALLOW_AUTHORIZED
                    "read-only" -> SafetyPolicy.Mode.READ_ONLY
                    else -> throw IllegalArgumentException("mode must be confirm | allow-authorized | read-only")
                }
                policy.setOutsideMode(mode)
            }
            "add-saf" -> policy.addSafGrant(args.optString("uri"))
            "remove-saf" -> policy.removeSafGrant(args.optString("uri"))
            "refresh" -> {
                policy.refreshAllFiles()
                policy.refreshMediaRead()
            }
        }
        return policy.snapshot()
    }

    // -------------------------------------------------------- m9 a11y calls

    private inline fun a11y(block: (MausBotAccessibilityService) -> Any?): JSONObject {
        // Gestures and typing refuse while the Live Update pause flag is on.
        // Both sources are checked so :app (store) and :harness (tracker)
        // always agree on the paused state.
        if (AgentTaskTracker.current().state == AgentTaskTracker.State.PAUSED ||
            AgentTaskStore.read(context).state == AgentTaskTracker.State.PAUSED
        ) {
            throw SecurityException("blocked_by_safety_policy: paused")
        }
        val service = MausBotAccessibilityService.instance()
            ?: throw IllegalStateException("Accessibility Phone Control is not enabled. Turn it on in the Control Center.")
        val value = block(service)
        return if (value is JSONObject) value else JSONObject().put("ok", true)
    }

    // -------------------------------------------------------------- plumbing

    private fun readHead(input: BufferedInputStream): String? {
        val buffer = StringBuilder()
        var previous3 = -1
        var previous2 = -1
        var previous1 = -1
        while (buffer.length < 64 * 1024) {
            val value = input.read()
            if (value < 0) return null
            buffer.append(value.toChar())
            if (previous1 == '\r'.code && previous2 == '\n'.code && previous3 == '\r'.code && value == '\n'.code) {
                return buffer.toString().removeSuffix("\r\n\r\n")
            }
            previous3 = previous2
            previous2 = previous1
            previous1 = value
        }
        return null
    }

    private fun readBody(input: BufferedInputStream, length: Int): String {
        val bytes = ByteArray(length.coerceAtMost(1 shl 20))
        var offset = 0
        while (offset < bytes.size) {
            val read = input.read(bytes, offset, bytes.size - offset)
            if (read < 0) break
            offset += read
        }
        return String(bytes, 0, offset, Charsets.UTF_8)
    }

    private fun respond(output: OutputStream, code: Int, body: String) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val header = "HTTP/1.1 $code ${if (code == 200) "OK" else "Error"}\r\n" +
            "content-type: application/json; charset=utf-8\r\n" +
            "content-length: ${bytes.size}\r\n" +
            "connection: close\r\n\r\n"
        output.write(header.toByteArray(Charsets.US_ASCII))
        output.write(bytes)
        output.flush()
    }

    companion object {
        private const val TAG = "OMB-DeviceBridge"
        private const val PHONE_ACTIVITY_WINDOW_MS = 25_000L
        private const val EXPLICIT_STATE_HOLD_MS = 90_000L
        private const val ALERTS_PREFS = "moze_local_alerts"
        private const val KEY_ALERTS_SEEN = "seen"
        private const val KEY_ALERTS_CURSOR = "last_poll_at"
        private val SAFE_ID = Regex("[A-Za-z0-9_-]{1,128}")

        /** Result of the notification Stop's loopback interrupt request. */
        data class StopOutcome(val accepted: Boolean, val detail: String)

        private sealed class BusyLookup {
            data class Unique(val botId: String, val threadId: String) : BusyLookup()
            object None : BusyLookup()
            data class Ambiguous(val reason: String) : BusyLookup()
        }

        private data class InterruptAttempt(val code: Int, val outcome: StopOutcome)

        private fun postInterrupt(context: Context, botId: String, threadId: String): InterruptAttempt {
            val payload = JSONObject()
            if (SAFE_ID.matches(threadId)) payload.put("threadId", threadId)
            val response = localAuthorized(
                context, "POST", "/api/bots/$botId/interrupt", payload.toString(), timeoutMs = 5_000,
            )
            val json = runCatching { JSONObject(response.body) }.getOrNull()
            val error = json?.optString("error").orEmpty()
            val outcome = if (response.code in 200..299 && json?.optBoolean("ok") == true) {
                StopOutcome(true, json.optString("outcome").ifBlank { "stopped" })
            } else {
                StopOutcome(false, "server answered ${response.code}${if (error.isNotBlank()) ": ${error.take(160)}" else ""}")
            }
            return InterruptAttempt(response.code, outcome)
        }

        /** Local phone-server request with the stored loopback token; never routed to a remote brain. */
        internal fun localAuthorized(
            context: Context,
            method: String,
            path: String,
            body: String? = null,
            timeoutMs: Int = 3_000,
        ): BackendClient.Http {
            val token = BackendClient.ensureToken(context)
            var response = BackendClient.request(method, path, body, bearer = token, timeoutMs = timeoutMs)
            if (response.code == 401 || response.code == 403) {
                val next = BackendClient.ensureToken(context, force = true)
                response = BackendClient.request(method, path, body, bearer = next, timeoutMs = timeoutMs)
            }
            return response
        }

        /** One (botId, threadId) per running task; bot.busy is only a fallback when no task row is busy. */
        internal fun busyTurns(data: JSONObject): List<Pair<String, String>> {
            val bots = data.optJSONArray("bots") ?: return emptyList()
            val refs = LinkedHashSet<Pair<String, String>>()
            for (i in 0 until bots.length()) {
                val bot = bots.optJSONObject(i) ?: continue
                val botId = bot.optString("id")
                val botThread = bot.optString("threadId")
                var taskBusy = false
                val tasks = bot.optJSONArray("tasks")
                if (tasks != null) {
                    for (j in 0 until tasks.length()) {
                        val task = tasks.optJSONObject(j) ?: continue
                        if (!MozeLocalNotificationRules.working(task.optBoolean("busy"), task.optString("activity"))) continue
                        taskBusy = true
                        if (!SAFE_ID.matches(botId)) continue
                        val threadId = task.optString("threadId").ifBlank { botThread }
                        refs.add(botId to threadId.takeIf { SAFE_ID.matches(it) }.orEmpty())
                    }
                }
                if (!taskBusy && SAFE_ID.matches(botId) &&
                    MozeLocalNotificationRules.working(bot.optBoolean("busy"), bot.optString("activity"))
                ) {
                    val threadId = botThread.takeIf { SAFE_ID.matches(it) }.orEmpty()
                    refs.add(botId to threadId)
                }
            }
            return refs.toList()
        }

        internal fun newestTurnStartedAt(data: JSONObject): Long {
            val bots = data.optJSONArray("bots") ?: return 0L
            var newest = 0L
            for (i in 0 until bots.length()) {
                val bot = bots.optJSONObject(i) ?: continue
                if (MozeLocalNotificationRules.working(bot.optBoolean("busy"), bot.optString("activity"))) {
                    newest = maxOf(newest, bot.optLong("turnStartedAt", 0L))
                }
                val tasks = bot.optJSONArray("tasks") ?: continue
                for (j in 0 until tasks.length()) {
                    val task = tasks.optJSONObject(j) ?: continue
                    if (MozeLocalNotificationRules.working(task.optBoolean("busy"), task.optString("activity"))) {
                        newest = maxOf(newest, task.optLong("turnStartedAt", 0L))
                    }
                }
            }
            return newest
        }

        /** Looks for a single active turn; ambiguous/truncated views refuse a guessed stop. */
        private fun lookupUniqueBusyTurn(context: Context): BusyLookup {
            val response = localAuthorized(context, "GET", "/api/bots?messages=0&phoneIndex=1", timeoutMs = 3_000)
            if (response.code !in 200..299) {
                return BusyLookup.Ambiguous("cannot inspect active turns (HTTP ${response.code})")
            }
            val data = runCatching { JSONObject(response.body) }.getOrNull()
                ?: return BusyLookup.Ambiguous("server sent an unreadable bot list")
            if (data.optBoolean("phoneIndexMore")) {
                return BusyLookup.Ambiguous("active turn list is truncated; refusing a guessed stop")
            }
            val bots = data.optJSONArray("bots")
                ?: return BusyLookup.Ambiguous("server sent no bot list")
            val anyBusy = (0 until bots.length()).any { i ->
                val bot = bots.optJSONObject(i) ?: return@any false
                if (MozeLocalNotificationRules.working(bot.optBoolean("busy"), bot.optString("activity"))) return@any true
                val tasks = bot.optJSONArray("tasks") ?: return@any false
                (0 until tasks.length()).any { j ->
                    val task = tasks.optJSONObject(j) ?: return@any false
                    MozeLocalNotificationRules.working(task.optBoolean("busy"), task.optString("activity"))
                }
            }
            if (!anyBusy) return BusyLookup.None
            val refs = busyTurns(data)
            return when (refs.size) {
                1 -> BusyLookup.Unique(refs[0].first, refs[0].second)
                else -> BusyLookup.Ambiguous(
                    if (refs.isEmpty()) "cannot identify the active turn"
                    else "${refs.size} active turns are running; refusing a guessed stop",
                )
            }
        }

        /**
         * Interrupts the active server turn for the notification Stop action.
         * Uses the known bot/thread when present; otherwise looks up the busy
         * bot via /api/bots?messages=0&phoneIndex=1 and interrupts only when a
         * single turn is uniquely identified. accepted=true only when the
         * server accepted the interrupt (or confirmed nothing is running).
         */
        fun requestServerStop(context: Context, knownBotId: String = "", knownThreadId: String = ""): StopOutcome {
            val app = context.applicationContext ?: context
            return try {
                var botId = knownBotId.trim()
                var threadId = knownThreadId.trim()
                var lookedUp = false
                if (!SAFE_ID.matches(botId)) {
                    when (val lookup = lookupUniqueBusyTurn(app)) {
                        is BusyLookup.None -> return StopOutcome(true, "no active turn on the server")
                        is BusyLookup.Ambiguous -> return StopOutcome(false, lookup.reason)
                        is BusyLookup.Unique -> {
                            botId = lookup.botId
                            threadId = lookup.threadId
                            lookedUp = true
                        }
                    }
                }
                val first = postInterrupt(app, botId, threadId)
                if (first.outcome.accepted || lookedUp || (first.code != 404 && first.code != 409)) {
                    return first.outcome
                }
                // A remembered target can be stale (bot deleted or another task
                // started while paused): retry once only when the live busy turn
                // is uniquely identified.
                when (val lookup = lookupUniqueBusyTurn(app)) {
                    is BusyLookup.None -> StopOutcome(true, "no active turn on the server")
                    is BusyLookup.Ambiguous -> first.outcome
                    is BusyLookup.Unique -> {
                        if (lookup.botId == botId && lookup.threadId == threadId) {
                            first.outcome
                        } else {
                            postInterrupt(app, lookup.botId, lookup.threadId).outcome
                        }
                    }
                }
            } catch (t: Throwable) {
                StopOutcome(false, t.message ?: t.javaClass.simpleName)
            }
        }

        /** Forwarded by HarnessService once the server accepted a Stop. */
        fun notifyTaskStopped() {
            instance?.clearAfterTaskStop()
        }

        /** Intelligence UI widget kinds the runtime renders. */
        private val IUI_KINDS = setOf(
            "math-explorer", "calculator", "chart", "quiz", "cards", "comparison", "table",
            "dashboard", "tasks", "form", "diagram", "gallery", "map", "accordion", "actions",
            "weather", "finance", "sports", "shopping", "restaurant", "writing", "code", "html",
        )

        /** Top-level spec keys accepted for the JSON widget kinds. */
        private val IUI_SPEC_KEYS = setOf(
            "sliders", "readouts", "plot", "series", "labels", "questions", "options", "cards",
            "filters", "points", "columns", "rows", "metrics", "headline", "items", "fields",
            "nodes", "edges", "markers", "sections", "actions", "buttons", "hours", "days",
            "matches", "products", "restaurants", "places", "body", "text", "code", "lang",
            "location", "temp", "total", "change", "images", "title",
        )
        private const val IUI_MAX_SPEC_BYTES = 48 * 1024
        private const val IUI_MAX_HTML_BYTES = 96 * 1024
        private const val IUI_INLINE_BYTES = 3 * 1024

        @Volatile private var instance: DeviceBridgeServer? = null

        fun start(context: Context): DeviceBridgeServer {
            instance?.let { return it }
            synchronized(DeviceBridgeServer::class.java) {
                instance?.let { return it }
                val bridge = DeviceBridgeServer(context.applicationContext)
                bridge.start()
                instance = bridge
                return bridge
            }
        }

        fun stop() {
            synchronized(DeviceBridgeServer::class.java) {
                instance?.stop()
                instance = null
            }
        }
    }
}
