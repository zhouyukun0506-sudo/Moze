package com.openmausbot.android.feature.flutter

import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.net.Uri
import android.speech.RecognizerIntent
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.lifecycle.lifecycleScope
import com.openmausbot.android.HarnessPhase
import com.openmausbot.android.VirtualScreenAction
import com.openmausbot.android.HarnessService
import com.openmausbot.android.MainActivity
import com.openmausbot.android.NotificationHelper
import com.openmausbot.android.SettingsActivity
import com.openmausbot.android.SurfacesActivity
import com.openmausbot.android.app.AppShellActivity
import com.openmausbot.android.app.AppFlags
import com.openmausbot.android.app.ShellIntentRouter
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.Resource
import com.openmausbot.android.core.state.models.BotsSnapshot
import com.openmausbot.android.core.ui.ShellAppearance
import com.openmausbot.android.core.ui.ShellLocale
import com.openmausbot.android.feature.chat.NativeChatEntry
import com.openmausbot.android.feature.chat.ChatApi
import com.openmausbot.android.feature.chat.ChatApiException
import com.openmausbot.android.feature.chat.ChatFiles
import com.openmausbot.android.feature.home.HomeSearch
import com.openmausbot.android.feature.home.NewBotApi
import com.openmausbot.android.feature.surfaces.SurfacesActions
import com.openmausbot.android.feature.surfaces.SurfacesState
import com.openmausbot.android.feature.surfaces.UsageRange
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.SettingsApi
import com.openmausbot.android.PhoneWorkspaceShare
import com.openmausbot.android.PhoneWorkspaceRelay
import com.openmausbot.android.PhoneCollaboration
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.WorkspaceFileException
import com.openmausbot.android.WorkspaceStore
import com.openmausbot.android.feature.web.WebFallbackRoute
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import java.io.File
import java.util.ArrayDeque
import java.util.UUID
import org.json.JSONObject
import org.json.JSONArray

/** Flutter Material 3 owns the app's first-party shell; Android keeps the runtime and OS integrations. */
open class FlutterHomeActivity : FlutterActivity() {
    private val isPage get() = this is FlutterPageActivity


    private var channel: MethodChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var chatEvents: ChatApi.Events? = null
    private val pendingChatFrames = ArrayDeque<JSONObject>()
    @Volatile private var desktopStreamStop = false
    private var desktopStreamThread: Thread? = null
    private var desktopVideoPlayer: DesktopVideoPlayer? = null
    private var desktopVideoEventSink: EventChannel.EventSink? = null
    private var desktopVideoEngine: FlutterEngine? = null
    private var pendingUploadPick: MethodChannel.Result? = null
    private var pendingUploadPurpose: String? = null
    private var pendingUploadSource: String? = null
    private var pendingUploadWorkspace: Map<String, Any?>? = null
    private var pendingCameraFile: File? = null
    private var pendingCameraPermission: MethodChannel.Result? = null
    private var pendingPairingQr: MethodChannel.Result? = null
    private var pairingQrScanner: MozePairingQrScanner? = null
    private var pendingFileAccess: MethodChannel.Result? = null
    private var pendingVoiceResult: MethodChannel.Result? = null
    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingImportScope: Pair<String, Map<String, Any?>>? = null
    private val companionFiles = CompanionFiles { if (workspaceSwitching.get()) -1L else workspaceEpoch.get() }
    private val phoneDomains by lazy { MozePhoneRelayDomains(this) }
    private val phoneRelayFiles = PhoneRelayFiles(
        epoch = { if (workspaceSwitching.get() || !resumedHere) -1L else workspaceEpoch.get() },
        approved = { id, request, _, _ ->
            runCatching { PhoneWorkspaceRelay.checkExecuting(this, id, request, ::phoneRelayEpoch) }.isSuccess
        },
    )
    private fun phoneRelayEpoch(): Long {
        check(resumedHere && !workspaceSwitching.get() && !isFinishing && !isDestroyed &&
            lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED))
        return workspaceEpoch.get()
    }


    private val desktopUpload = DesktopUpload()
    private var desktopUploading = false
    private var desktopPicker: MethodChannel.Result? = null
    private var pendingLocalModelImport: MethodChannel.Result? = null
    private var splitHost: MozeSplitHost? = null
    private val workspaceSettings by lazy { MozeWorkspaceSettings(this) }
    private var workspaceSettingsChannel: MethodChannel? = null
    private var boardChannel: MozeBoardChannel? = null
    private var cliTerminalChannel: MozeCliTerminalChannel? = null


    private val virtualScreenReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: android.content.Context?, intent: Intent?) {
            if (!resumedHere || intent?.action != VirtualScreenAction.ACTION) return
            val tab = intent.getStringExtra(VirtualScreenAction.EXTRA_TAB)
            val url = intent.getStringExtra(VirtualScreenAction.EXTRA_URL)
            val botId = intent.getStringExtra("botId")
            val threadId = intent.getStringExtra("threadId")
            splitHost?.updateActive(true)
            if (tab == null || tab == "browser" || tab == "web") {
                val app = context ?: this@FlutterHomeActivity
                com.openmausbot.android.VirtualScreenBridge.remember(app, url)
            }
            splitHost?.openScreen(tab, url, botId, threadId)
        }
    }

    @Volatile private var resumedHere = false
    private val launchQueue = MozeLaunchQueue()
    @Volatile private var dartReady = false
    private var launchEventSeeded = false

    internal fun isWorkspaceVisit501(epoch: Long): Boolean =
        !workspaceSwitching.get() && workspaceEpoch.get() == epoch && !isFinishing && !isDestroyed

    internal fun closeLocalRelayGrants() {
        phoneRelayFiles.close()
        PhoneSharePhotos.release(this)
    }


    override fun onResume() {
        super.onResume()
        resumedHere = true
        if (!isPage) PhoneCollaboration.bind(this, cliTerminalChannel)
        com.openmausbot.android.BrowserPanes.registerSplitHost(splitHost)
    }

    override fun onPause() {
        resumedHere = false
        val uploadingOrPicking = desktopPicker != null || desktopUploading
        if (!uploadingOrPicking) {
            PhoneWorkspaceRelay.invalidate()
            phoneRelayFiles.close()
        }
        if (com.openmausbot.android.BrowserPanes.splitHost() === splitHost) {
            com.openmausbot.android.BrowserPanes.registerSplitHost(null)
        }
        super.onPause()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        androidx.core.content.ContextCompat.registerReceiver(
            this,
            virtualScreenReceiver,
            android.content.IntentFilter(VirtualScreenAction.ACTION),
            // Exported on purpose: Moze's virtual screen is an automation target
            // (adb/Tasker/shortcut can push a page the same way the agent does).
            androidx.core.content.ContextCompat.RECEIVER_EXPORTED,
        )
        applyLanguage(getSharedPreferences(LANGUAGE_PREFS, MODE_PRIVATE).getString("language", "system") ?: "system")
        AppState.init(applicationContext)
        com.openmausbot.android.MacLanDiscovery.start(applicationContext)
        com.openmausbot.android.MacSharedComputerBridge.start(applicationContext)
        HarnessService.start(this)
        SurfacesState.init(applicationContext)
        if (!isPage) {
            AppState.refreshAll()
            SurfacesState.refreshEverything()
            Thread({
                com.openmausbot.android.LocalLlmManager.startIfAutoStart(applicationContext)
            }, "moze-local-llm-autostart").apply { isDaemon = true }.start()
        }
        if (ShellIntentRouter.isShare(intent)) {
            // Moze 0.7.0: share lands in the native Flutter session as a draft,
            // never redirected to the legacy WebView fallback.
            MozeV070Bridge.onShareIntent(this, intent)
        }
    }

    /**
     * singleTask re-delivery: a notification/deep-link tap while the Flutter
     * shell is alive arrives here. setIntent() makes the new launch readable,
     * the event is staged for Flutter, and pushed to the running engine when
     * Dart has already asked for a launch target.
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (isPage) return
        if (ShellIntentRouter.isShare(intent)) {
            MozeV070Bridge.onShareIntent(this, intent)
            return
        }
        val event = publishLaunchEvent(intent) ?: return
        if (dartReady) {
            runOnUiThread {
                channel?.invokeMethod("launchTargetChanged", event.payload)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        desktopVideoEngine = flutterEngine
        // The chat's Browser virtual screen embeds the app's real in-app
        // browser (BrowserSurface) as a platform view, not a bare WebView.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "moze/browser", MozeBrowserPaneFactory(),
        )
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "moze/chat-camera", MozeChatCameraFactory(this, flutterEngine.dartExecutor.binaryMessenger),
        )
        // Bot pages (`kind:"app"`) render in a sandboxed WebView inside the chat.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "moze/app-frame", MozeAppFrameFactory(),
        )
        // While a Flutter chat is on screen the agent's browser_* tools can put
        // a page into the chat's virtual Browser screen instead of a window.
        splitHost = MozeSplitHost { method, args ->
            val host = channel
            if (host == null) {
                false
            } else {
                runOnUiThread { host.invokeMethod(method, args) }
                true
            }
        }.also {
            // Moze keeps the agent's visible browser on the chat's virtual
            // screen for the whole session; the shell navigates to the chat and
            // opens the Browser screen when the page arrives.
            it.updateActive(true)
        }
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).also { methodChannel ->
            methodChannel.setMethodCallHandler(::handleMethodCall)
        }
        MozeV070Bridge.attach(this)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "$CHANNEL/v070-events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    MozeV070Bridge.onEventListen(events)
                }
                override fun onCancel(arguments: Any?) {
                    MozeV070Bridge.onEventCancel()
                }
            })
        boardChannel = MozeBoardChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        // Settings → Tools and data → Terminal & CLI. Android-only by design
        // (no macOS counterpart), so it has its own channel instead of adding
        // methods to the shared frontend contract.
        cliTerminalChannel = MozeCliTerminalChannel(this).also { channel ->
            MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger, CLI_TERMINAL_CHANNEL,
            ).also { it.setMethodCallHandler(channel::handle) }
        }
        workspaceSettingsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "com.openmausbot.android/workspace-settings",
        ).also { it.setMethodCallHandler(workspaceSettings::handle) }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "$CHANNEL/chat-events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    eventSink = events
                    while (pendingChatFrames.isNotEmpty()) {
                        events.success(jsonValue(pendingChatFrames.removeFirst()))
                    }
                    if (chatEvents == null) {
                        chatEvents = ChatApi.Events(this@FlutterHomeActivity,
                            onFrame = { frame -> runOnUiThread { deliverChatFrame(frame) } },
                            onConnection = { connected, detail -> runOnUiThread {
                                eventSink?.success(mapOf("kind" to "connection", "connected" to connected, "detail" to detail))
                            } }).also { it.start() }
                    }
                }
                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "$CHANNEL/desktop-stream")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val map = arguments as? Map<*, *>
                    val computerId = (map?.get("id") as? String).orEmpty()
                    val maxWidth = (map?.get("maxWidth") as? Number)?.toInt() ?: 1024
                    if (computerId.isBlank()) {
                        events.error("invalid_computer", "缺少电脑编号", null)
                        return
                    }
                    desktopStreamStop = true
                    desktopStreamThread?.interrupt()
                    desktopStreamStop = false
                    desktopStreamThread = Thread({
                        try {
                            val supported = RemoteComputerLink.streamDesktopFrames(
                                context = this@FlutterHomeActivity,
                                id = computerId,
                                maxWidth = maxWidth,
                                isStopped = { desktopStreamStop || Thread.currentThread().isInterrupted },
                                onFrame = { frame ->
                                    if (!desktopStreamStop) {
                                        runOnUiThread {
                                            if (!desktopStreamStop) {
                                                runCatching { events.success(frame) }
                                            }
                                        }
                                    }
                                },
                            )
                            if (!supported && !desktopStreamStop) {
                                runOnUiThread {
                                    runCatching { events.error("stream_unsupported", "Mac endpoint does not support /stream", null) }
                                }
                            }
                        } catch (failure: com.openmausbot.android.RemoteComputerFailure) {
                            if (!desktopStreamStop) {
                                runOnUiThread {
                                    runCatching { events.error("computer_${failure.state}", failure.message, null) }
                                }
                            }
                        } catch (t: Throwable) {
                            if (!desktopStreamStop) {
                                runOnUiThread {
                                    runCatching { events.error("computer_failed", t.message ?: "桌面画面流中断", null) }
                                }
                            }
                        }
                    }, "moze-desktop-stream").apply {
                        isDaemon = true
                        start()
                    }
                }

                override fun onCancel(arguments: Any?) {
                    desktopStreamStop = true
                    desktopStreamThread?.interrupt()
                    desktopStreamThread = null
                }
            })
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "$CHANNEL/desktop-video-events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    desktopVideoEventSink = events
                }
                override fun onCancel(arguments: Any?) {
                    desktopVideoEventSink = null
                }
            })
    }

    override fun onStop() {
        MozeV070Bridge.onHostBackground(this)
        super.onStop()
    }

    override fun onDestroy() {
        MozeV070Bridge.shutdown(this)
        PhoneCollaboration.unbind(this)
        PhoneSharePhotos.release(this)
        runCatching { unregisterReceiver(virtualScreenReceiver) }
        if (!isPage) com.openmausbot.android.MacLanDiscovery.stop()
        desktopUpload.cancel()
        desktopPicker = null
        pendingLocalModelImport = null
        channel?.setMethodCallHandler(null)
        workspaceSettingsChannel?.setMethodCallHandler(null)
        boardChannel?.close()
        boardChannel = null
        cliTerminalChannel?.dispose()
        cliTerminalChannel = null
        pairingQrScanner?.cancel()
        pairingQrScanner = null
        pendingPairingQr?.error("scan_cancelled", "QR scan was closed", null)
        pendingPairingQr = null
        splitHost = null
        chatEvents?.stop()
        chatEvents = null
        desktopStreamStop = true
        desktopStreamThread?.interrupt()
        desktopStreamThread = null
        desktopVideoPlayer?.release()
        desktopVideoPlayer = null
        desktopVideoEventSink = null
        desktopVideoEngine = null
        pendingChatFrames.clear()
        channel = null
        companionFiles.close()
        super.onDestroy()
    }

    private fun deliverChatFrame(frame: JSONObject) {
        if (frame.optString("kind") == "runtime") {
            frame.optJSONObject("event")?.put("observedAt", System.currentTimeMillis())
        }
        val sink = eventSink
        if (sink != null) {
            sink.success(jsonValue(frame))
            return
        }
        if (frame.optString("kind") != "runtime") return
        pendingChatFrames.addLast(frame)
        while (pendingChatFrames.size > 512) pendingChatFrames.removeFirst()
    }

    @Deprecated("The document picker returns through this compatibility callback")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (MozeV070Bridge.onRequestPermissionsResult(this, requestCode, grantResults)) return
        if (requestCode == REQUEST_CAMERA_PERMISSION) {
            pendingCameraPermission?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            pendingCameraPermission = null
        } else if (requestCode == REQUEST_PAIRING_QR_PERMISSION) {
            val pending = pendingPairingQr
            pendingPairingQr = null
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED && pending != null) {
                startPairingQrScan(pending)
            } else {
                pending?.error("camera_permission_denied", "Camera permission was denied. You can still enter the Mac address and code manually.", null)
            }
        }
    }

    private fun scanPairingQr(result: MethodChannel.Result) {
        if (pairingQrScanner != null || pendingPairingQr != null) {
            result.error("scan_in_progress", "A QR scan is already open", null)
            return
        }
        if (checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            startPairingQrScan(result)
        } else {
            pendingPairingQr = result
            requestPermissions(arrayOf(android.Manifest.permission.CAMERA), REQUEST_PAIRING_QR_PERMISSION)
        }
    }

    private fun startPairingQrScan(result: MethodChannel.Result) {
        val scanner = MozePairingQrScanner(this) { value, error ->
            pairingQrScanner = null
            if (error != null) result.error("qr_scan_failed", error, null)
            else result.success(value)
        }
        pairingQrScanner = scanner
        scanner.show()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (MozeV070Bridge.onActivityResult(this, requestCode, resultCode, data)) return
        if (PhoneSharePhotos.onResult(this, requestCode, resultCode, data)) return
        if (pairingQrScanner?.onActivityResult(requestCode, resultCode, data) == true) return
        if (workspaceSettings.onActivityResult(requestCode, resultCode, data)) return
        if (cliTerminalChannel?.onActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode == REQUEST_ALL_FILES_ACCESS) {
            val result = pendingFileAccess
            pendingFileAccess = null
            result?.success(hasAllFilesAccess())
            return
        }
        if (requestCode == REQUEST_VOICE_INPUT) {
            val result = pendingVoiceResult
            pendingVoiceResult = null
            val spoken = if (resultCode == RESULT_OK) data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull() else null
            result?.success(spoken)
            return
        }
        if (requestCode == REQUEST_DESKTOP_FILES) {
            val result = desktopPicker ?: return
            desktopPicker = null
            val uris = buildList<Uri> {
                if (resultCode == RESULT_OK) {
                    data?.clipData?.let { clip ->
                        for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(::add)
                    }
                    if (isEmpty()) data?.data?.let(::add)
                }
            }
            for (uri in uris) {
                runCatching {
                    contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                    )
                }
            }
            lifecycleScope.launch {
                try {
                    result.success(withContext(Dispatchers.IO) { desktopUpload.select(applicationContext, uris) })
                } catch (e: Exception) {
                    result.error("desktop_picker", e.message, null)
                }
            }
            return
        }
        if (requestCode == REQUEST_IMPORT_PICKER) {
            val importResult = pendingImportResult
            pendingImportResult = null
            val importScope = pendingImportScope
            pendingImportScope = null
            if (importResult == null) return
            val picked = buildList<Uri> {
                data?.clipData?.let { clip ->
                    for (index in 0 until clip.itemCount) clip.getItemAt(index).uri?.let(::add)
                }
                if (isEmpty()) data?.data?.let(::add)
            }
            if (resultCode != RESULT_OK || picked.isEmpty()) {
                importResult.success(mapOf("count" to 0))
                return
            }
            lifecycleScope.launch {
                try {
                    val (root, expected) = checkNotNull(importScope)
                    val saved = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        WorkspaceStore(this@FlutterHomeActivity).importUris(
                            picked,
                            expectedWorkspaceRoot = root,
                            stillCurrent = { runCatching { requireWorkspace(expected) }.isSuccess },
                        )
                    }
                    importResult.success(mapOf(
                        "count" to saved.optInt("count"),
                        "folder" to saved.optString("folder"),
                        "failedCount" to saved.optInt("failedCount"),
                        "duplicateCount" to saved.optInt("duplicateCount"),
                        "failures" to jsonValue(saved.optJSONArray("failures")),

                        "names" to (0 until saved.optJSONArray("paths").let { it?.length() ?: 0 }).map { index ->
                            java.io.File(saved.optJSONArray("paths")!!.optString(index)).name
                        },
                    ))
                } catch (t: Throwable) {
                    importResult.error("import_failed", "No further files could be imported. Check the current workspace and try again.", null)
                }
            }
            return
        }
        if (requestCode == REQUEST_LOCAL_MODEL_PICKER) {
            val importResult = pendingLocalModelImport
            pendingLocalModelImport = null
            if (importResult == null) return
            val picked = data?.data
            if (resultCode != RESULT_OK || picked == null) {
                importResult.success(null)
                return
            }
            lifecycleScope.launch {
                try {
                    val status = withContext(Dispatchers.IO) {
                        com.openmausbot.android.LocalLlmManager.importFromUri(this@FlutterHomeActivity, picked)
                        com.openmausbot.android.LocalLlmManager.statusMap(this@FlutterHomeActivity)
                    }
                    importResult.success(status)
                } catch (t: Throwable) {
                    importResult.error("local_llm_import_failed", t.message ?: "模型导入失败", null)
                }
            }
            return
        }
        if (requestCode != REQUEST_UPLOAD_PICKER) return
        val result = pendingUploadPick ?: return
        val purpose = pendingUploadPurpose
        val source = pendingUploadSource
        val workspace = pendingUploadWorkspace
        val cameraFile = pendingCameraFile
        pendingUploadPick = null
        pendingUploadPurpose = null
        pendingUploadSource = null
        pendingUploadWorkspace = null
        pendingCameraFile = null
        if (resultCode != RESULT_OK) {
            cameraFile?.delete()
            result.success(if (purpose == "pickBotAvatar") null else emptyList<Map<String, Any?>>())
            return
        }
        val uris = buildList<Uri> {
            if (cameraFile != null) {
                if (cameraFile.length() > 0L) add(cameraUri(cameraFile))
            } else {
                data?.clipData?.let { clip ->
                    for (index in 0 until clip.itemCount) clip.getItemAt(index).uri?.let(::add)
                }
                if (isEmpty()) data?.data?.let(::add)
            }
        }.distinct()
        if (uris.isEmpty()) {
            if (cameraFile != null) {
                cameraFile.delete()
                result.error("camera_empty", null, null)
            } else {
                result.success(if (purpose == "pickBotAvatar") null else emptyList<Map<String, Any?>>())
            }
            return
        }
        if (purpose == "pickBotAvatar") {
            lifecycleScope.launch {
                try {
                    requireAttachmentWorkspace(checkNotNull(workspace))
                    val picked = withContext(Dispatchers.IO) { ChatFiles.read(this@FlutterHomeActivity, uris.first()) }
                        ?: throw java.io.IOException("Could not read the selected image")
                    requireAttachmentWorkspace(workspace)
                    if (!picked.image) throw java.io.IOException("Choose an image file")
                    result.success(mapOf("bytes" to picked.bytes, "mime" to picked.mime, "name" to picked.name))
                } catch (t: Throwable) {
                    result.error("avatar_read_failed", t.message ?: "Image could not be read", null)
                }
            }
            return
        }
        lifecycleScope.launch {
            try {
                val uploaded = uploadChatAttachments(
                    uris,
                    checkNotNull(workspace),
                    gallery = source == "photos",
                    origin = when (source) {
                        "camera" -> "camera"
                        "photos" -> "attachment"
                        else -> "attachment"
                    },
                )
                requireAttachmentWorkspace(workspace)
                result.success(uploaded)
            } catch (t: Throwable) {
                result.error("attachment_upload_failed", t.message ?: "Selected files could not be uploaded", null)
            } finally {
                cameraFile?.delete()
            }
        }
    }

    private fun cameraUri(file: File): Uri =
        FileProvider.getUriForFile(this, "$packageName.files", file)

    internal fun newChatCameraFile(): File {
        val directory = File(cacheDir, "chat-camera").apply { mkdirs() }
        return File.createTempFile("Photo-", ".jpg", directory)
    }

    internal fun attachmentWorkspace(): Map<String, Any?> {
        val scope = scopedWorkspaceState()
        requireWorkspace(scope)
        return if (scope["mode"] == "local") {
            scope + ("attachmentRoot" to WorkspaceStore(this).active().dir.absolutePath)
        } else scope
    }

    private fun requireAttachmentWorkspace(scope: Map<String, Any?>) {
        requireWorkspace(scope)
        check(scope["mode"] != "local" ||
            WorkspaceStore(this).active().dir.absolutePath == scope["attachmentRoot"]) {
            "Workspace changed. Reopen the attachment picker."
        }
    }

    internal suspend fun uploadChatCameraPhoto(file: File, workspace: Map<String, Any?>): Map<String, Any> =
        uploadChatAttachments(listOf(cameraUri(file)), workspace, origin = "camera").single().also {
            requireAttachmentWorkspace(workspace)
        }

    private suspend fun uploadChatAttachments(
        uris: List<Uri>,
        workspace: Map<String, Any?>,
        gallery: Boolean = false,
        origin: String = "attachment",
    ): List<Map<String, Any>> =
        withContext(Dispatchers.IO) {
            requireAttachmentWorkspace(workspace)
            val route = workspace["id"]?.let { "mac:$it" } ?: "local"
            val api = ChatApi(this@FlutterHomeActivity, expectedChatWorkspace = route)
            val staged = uris.map { uri ->
                requireAttachmentWorkspace(workspace)
                val picked = (if (gallery) ChatFiles.readPhoto(this@FlutterHomeActivity, uri)
                    else ChatFiles.read(this@FlutterHomeActivity, uri))
                    ?: throw java.io.IOException("Could not read the selected file")
                requireAttachmentWorkspace(workspace)
                val local = MozeV070Intake.stageBytes(
                    this@FlutterHomeActivity,
                    picked.name,
                    picked.mime,
                    picked.bytes,
                    uri.toString(),
                ) ?: throw java.io.IOException("Could not keep a local copy of the selected file")
                picked to local
            }
            try {
                staged.map { (picked, local) ->
                    requireAttachmentWorkspace(workspace)
                    val remote = if (picked.image) api.uploadImage(picked.bytes, picked.mime, picked.name)
                    else api.uploadFile(picked.bytes, picked.mime, picked.name)
                    requireAttachmentWorkspace(workspace)
                    mapOf(
                        "id" to UUID.randomUUID().toString(),
                        "kind" to if (picked.image) "image" else "file",
                        "name" to remote.name,
                        "mime" to remote.mime,
                        "path" to remote.path,
                        "size" to remote.bytes,
                        "localPath" to (local["path"] as? String ?: ""),
                        "sha256" to (local["sha256"] as? String ?: ""),
                        "bytes" to picked.bytes.size.toLong(),
                    )
                }
            } catch (t: Throwable) {
                val files = staged.map { it.second }
                if (files.isNotEmpty()) {
                    withContext(Dispatchers.Main) {
                        MozeV070Bridge.emitEvent(mapOf(
                            "type" to "share",
                            "event" to MozeV070Intake.localIntakeEvent(files, origin),
                        ))
                    }
                }
                throw t
            }
        }

    private fun chatDraftKeys(call: MethodCall, files: Boolean): Pair<String, String?> {
        val workspace = call.argument<String>("draftWorkspace")
            ?: RemoteComputerLink.activeComputerId(this)?.let { "mac:$it" } ?: "local"
        val ids = listOf("botId", "groupId", "threadId").map { call.argument<String>(it).orEmpty() }
        val prefix = if (files) "attachments:" else ""
        val key = prefix + (listOf(workspace) + ids).joinToString("") { "${it.length}#$it" }
        val legacy = if (workspace == "local") prefix + ids.joinToString(":") else null
        return key to legacy
    }

    private fun readChatDraft(call: MethodCall, files: Boolean): String? {
        val (key, legacy) = chatDraftKeys(call, files)
        return getSharedPreferences("flutter-chat-drafts-v2", MODE_PRIVATE).getString(key, null)
            ?: legacy?.let { getSharedPreferences("flutter-chat-drafts", MODE_PRIVATE).getString(it, null) }
    }

    // Model settings mutate this phone's runtime, never the active Mac's.
    private fun requireLocalModelSettings() {
        check(RemoteComputerLink.activeComputerId(this) == null) {
            "Switch to This device before changing its model settings."
        }
    }

    private fun scopedWorkspaceState(): Map<String, Any?> =
        RemoteComputerLink.activeWorkspaceState(this) +
            mapOf("workspaceEpoch" to workspaceEpoch.get(), "workspaceSwitching" to workspaceSwitching.get())

    private fun requireWorkspace(expected: Map<String, Any?>) {
        val now = scopedWorkspaceState()
        check(now["workspaceSwitching"] == false &&
            now["workspaceEpoch"] == expected["workspaceEpoch"] &&
            now["mode"] == expected["mode"] && now["id"] == expected["id"]) {
            "Workspace changed. Reopen this view."
        }
    }

    private fun requireFileWorkspace(
        call: MethodCall,
        scope: Map<String, Any?>,
        store: WorkspaceStore,
        file: java.io.File? = null,
    ) {
        requireWorkspace(scope)
        check(scope["mode"] == "local")
        call.argument<Number>("workspaceEpoch")?.let {
            check(it.toLong() == scope["workspaceEpoch"])
        }
        call.argument<String>("workspaceRoot")?.let {
            check(it == store.active().dir.absolutePath)
        }
        if (file != null) {
            call.argument<Number>("expectedSize")?.let { check(it.toLong() == file.length()) }
            call.argument<Number>("expectedModified")?.let { check(it.toLong() == file.lastModified()) }
        }
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "v070TakePendingShare", "v070AckShare", "v070PickFiles", "v070ContentAnalyze", "v070PickDirectory", "v070WatchSnapshot", "v070WatchOpen", "v070WatchRelease", "v070CalendarStatus", "v070RequestCalendarPermission", "v070ListCalendars", "v070ReadCalendar", "v070WriteCalendarEvent", "v070FollowUpMail", "v070DelegateList", "v070DelegateFetch", "v070DelegatePrepDoc", "v070DelegateVerify", "v070ComputerCapabilities", "v070FileAction", "v070SpeechPermission", "v070SpeechStart", "v070SpeechStop", "v070Speak", "v070StopSpeaking", "v070SyncReminders", "v070ReminderPermission" -> MozeV070Bridge.handle(this, call, result)
            "getFlutterWindow" -> result.success(
                if (isPage) intent.getStringExtra(EXTRA_PAGE) else null
            )
            "openFlutterWindow" -> {
                val page = call.argument<String>("page")
                if (isFinishing || isDestroyed || page.isNullOrBlank() || page.length > 48000) {
                    result.success(false)
                } else {
                    try {
                        startActivity(
                            Intent(this, FlutterPageActivity::class.java).putExtra(EXTRA_PAGE, page),
                        )
                        result.success(true)
                    } catch (_: Throwable) {
                        result.success(false)
                    }
                }
            }
            "getComputerConnections" -> lifecycleScope.launch {
                try {
                    result.success(withContext(Dispatchers.IO) { RemoteComputerLink.list(this@FlutterHomeActivity) })
                } catch (t: Throwable) {
                    result.error("computer_list_failed", t.message ?: "无法读取已连接电脑。", null)
                }
            }
            "setComputerHandoffAccess" -> lifecycleScope.launch {
                val id = call.argument<String>("id")?.trim().orEmpty()
                val allowed = call.argument<Boolean>("allowed") == true
                try {
                    result.success(withContext(Dispatchers.IO) {
                        MozeV060Bridge.setComputerContinuationHandoffEnabled(this@FlutterHomeActivity, id, allowed)
                    })
                } catch (t: Throwable) {
                    result.error("handoff_grant_failed", t.message ?: "无法更新跨端接力开关。", null)
                }
            }
            "previewPhoneWorkspaceShare", "publishPhoneWorkspaceShare" -> lifecycleScope.launch {
                val id = call.argument<String>("id")
                if (id == null || !id.matches(Regex("[A-Za-z0-9_-]{1,80}"))) {
                    result.error("phone_workspace", "Invalid paired Mac", null)
                    return@launch
                }
                val scope = {
                    check(!workspaceSwitching.get() && !isFinishing && !isDestroyed &&
                        lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED))
                    workspaceEpoch.get()
                }
                try {
                    val response = withContext(Dispatchers.IO) {
                        if (call.method == "previewPhoneWorkspaceShare") {
                            PhoneWorkspaceShare.preview(this@FlutterHomeActivity, id, scope)
                        } else {
                            val ticket = requireNotNull(call.argument<String>("ticket"))
                            PhoneWorkspaceShare.publish(this@FlutterHomeActivity, id, ticket, scope)
                        }
                    }
                    result.success(response)
                } catch (cancelled: kotlinx.coroutines.CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    result.error("phone_workspace", "Phone workspace share failed", null)
                }
            }
            "cancelPhoneWorkspaceShare" -> {
                val ticket = call.argument<String>("ticket")
                result.success(ticket != null && PhoneWorkspaceShare.cancel(ticket))
            }
            "readRelayOutbox", "writeRelayOutbox" -> MozeOutbox.handle(this, call, result)
            "chooseRelayPhotos", "clearRelayPhotos" -> PhoneSharePhotos.handle(this, call, result)
            "getPhoneCollaboration", "setPhoneCollaboration", "pausePhoneCollaboration", "resumePhoneCollaboration" ->
                PhoneCollaboration.handle(this, call, result)
            "closePhoneRelay" -> {
                val id = call.argument<String>("id").orEmpty()
                val closed = PhoneWorkspaceRelay.close(id)
                if (closed) phoneRelayFiles.close()
                result.success(closed)
            }
            "pollPhoneRelay", "confirmPhoneRelay", "finishPhoneRelay", "executePhoneRelay", "disconnectPhoneRelay" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val requestId = call.argument<String>("requestId").orEmpty()
                val generation = PhoneWorkspaceRelay.generation()
                val scope = {
                    check(generation == PhoneWorkspaceRelay.generation())
                    phoneRelayEpoch()
                }
                try {
                    val response: Any? = withContext(Dispatchers.IO) {
                        when (call.method) {
                            "pollPhoneRelay" -> {
                                val value = PhoneWorkspaceRelay.poll(this@FlutterHomeActivity, id, scope)
                                val request = value["request"] as? Map<*, *>
                                val kind = request?.get("kind") as? String
                                val body = request?.get("body") as? Map<*, *>
                                val label = if (kind != null && body != null) phoneRelayFiles.label(id, kind, body) else null
                                if (label == null || request == null) value else value + ("request" to (request + ("fileLabel" to label)))
                            }
                            "confirmPhoneRelay" -> PhoneWorkspaceRelay.confirm(this@FlutterHomeActivity, id, requestId, scope)
                            "finishPhoneRelay" -> PhoneWorkspaceRelay.finish(this@FlutterHomeActivity, id, requestId,
                                call.argument<String>("status").orEmpty(), call.argument<Map<*, *>>("body").orEmpty(), scope)
                            "disconnectPhoneRelay" -> {
                                phoneRelayFiles.close()
                                PhoneWorkspaceRelay.disconnect(this@FlutterHomeActivity, id, scope)
                            }
                            else -> {
                                val kind = call.argument<String>("kind").orEmpty()
                                val body = PhoneWorkspaceRelay.takeConfirmed(this@FlutterHomeActivity, id, requestId, kind, scope)
                                val gate = { PhoneWorkspaceRelay.checkExecuting(this@FlutterHomeActivity, id, requestId, scope) }
                                gate()
                                val outcome = when (kind) {
                                    "file.list", "file.read", "file.write", "clipboard.offer", "clipboard.read" ->
                                        phoneRelayFiles.execute(this@FlutterHomeActivity, id, requestId, kind, body)
                                    "photo.recent", "chat.photo", "chat.file" ->
                                        PhoneSharePhotos.execute(this@FlutterHomeActivity, id, requestId, kind, body, gate)
                                    "photo.capture" -> PhoneRelayPhoto.capture(this@FlutterHomeActivity, gate)
                                    "terminal.read" -> requireNotNull(cliTerminalChannel).relaySnapshot(body["sessionId"] as? String)
                                    "terminal.input" -> {
                                        val session = body["sessionId"] as? String ?: error("session")
                                        val text = body["text"] as? String ?: error("text")
                                        check(requireNotNull(cliTerminalChannel).relayInput(session, text, gate))
                                        mapOf("accepted" to true)
                                    }
                                    else -> phoneDomains.execute(kind, body, requestId, gate)
                                }
                                gate()
                                PhoneWorkspaceRelay.rememberResult(this@FlutterHomeActivity, id, requestId, outcome, scope)
                                outcome
                            }
                        }
                    }
                    result.success(response)
                } catch (cancelled: kotlinx.coroutines.CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    result.error("phone_relay", "This phone relay action could not be confirmed", null)
                }
            }
            "getPrimaryCore" -> {
                val prefs = getSharedPreferences("moze_primary_core", MODE_PRIVATE)
                val mode = prefs.getString("mode", null)
                result.success(if (mode == null) null else mapOf(
                    "version" to 1, "mode" to mode, "peerId" to prefs.getString("peerId", null)
                ))
            }
            "setPrimaryCore" -> lifecycleScope.launch {
                val mode = call.argument<String>("mode")
                val peer = call.argument<String>("peerId")
                if (call.argument<Int>("version") != 1 ||
                    (mode != "phoneFirst" && mode != "computerFirst") ||
                    (peer != null && !peer.matches(Regex("[A-Za-z0-9_-]{1,80}"))) ||
                    (mode == "computerFirst" && peer == null)
                ) {
                    result.success(false)
                    return@launch
                }
                result.success(withContext(Dispatchers.IO) {
                    getSharedPreferences("moze_primary_core", MODE_PRIVATE).edit()
                        .putString("mode", mode).putString("peerId", peer).commit()
                })
            }
            "getActiveWorkspace" -> result.success(scopedWorkspaceState())
            "getPlanUsage" -> lifecycleScope.launch {
                val refresh = if (call.argument<Boolean>("refresh") == true) "1" else "0"
                try {
                    val r = withContext(Dispatchers.IO) {
                        SettingsApi.call(this@FlutterHomeActivity, "GET", "/api/moze/plan-usage?refresh=$refresh", null, 25_000)
                    }
                    if (!r.ok) {
                        result.error("plan_usage_failed", r.error ?: "Plan usage failed (${r.code})", null)
                    } else {
                        result.success(jsonValue(org.json.JSONObject(r.body)))
                    }
                } catch (t: Throwable) {
                    result.error("plan_usage_error", t.message ?: "无法查询额度。", null)
                }
            }
            "setActiveWorkspace" -> lifecycleScope.launch {
                if (!workspaceSwitching.compareAndSet(false, true)) {
                    result.error("workspace_switch_busy", "A workspace switch is in progress.", null)
                    return@launch
                }
                PhoneWorkspaceRelay.invalidate()
                phoneRelayFiles.close()
                workspaceEpoch.incrementAndGet()
                try {
                    val state = withContext(Dispatchers.IO) {
                        RemoteComputerLink.setActiveWorkspace(this@FlutterHomeActivity, call.argument<String>("id"))
                    }
                    AppState.clearAll()
                    SurfacesState.clearAll()
                    workspaceEpoch.incrementAndGet()
                    workspaceSwitching.set(false)
                    result.success(state + mapOf("workspaceEpoch" to workspaceEpoch.get(),
                        "workspaceSwitching" to false))
                    AppState.refreshAll(force = true)
                    SurfacesState.refreshEverything(force = true)
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("workspace_switch_failed", t.message ?: "无法切换工作区。", null)
                } finally {
                    workspaceSwitching.set(false)
                }
            }
            "updateComputerEndpoint" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val url = call.argument<String>("url").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.updateRemoteEndpoint(this@FlutterHomeActivity, id, url)
                    })
                } catch (t: Throwable) {
                    result.error("computer_endpoint_failed", t.message ?: "无法更新远程连接地址。", null)
                }
            }
            "getDiscoveredComputers" -> {
                com.openmausbot.android.MacLanDiscovery.start(applicationContext)
                result.success(com.openmausbot.android.MacLanDiscovery.discoveredComputers())
            }
            "connectComputer" -> lifecycleScope.launch {
                val address = call.argument<String>("address").orEmpty()
                val code = call.argument<String>("code").orEmpty()
                val fingerprint = call.argument<String>("fingerprint")
                try {
                    val connected = withContext(Dispatchers.IO) {
                        RemoteComputerLink.connect(this@FlutterHomeActivity, address, code, fingerprint)
                    }
                    result.success(connected)
                } catch (t: Throwable) {
                    result.error(RemoteComputerLink.pairingFailureCode(t), t.message ?: "电脑配对失败。", null)
                }
            }
            "connectComputerQr" -> lifecycleScope.launch {
                val link = call.argument<String>("link").orEmpty()
                try {
                    val connected = withContext(Dispatchers.IO) {
                        RemoteComputerLink.connectInvite(this@FlutterHomeActivity, link)
                    }
                    result.success(connected)
                } catch (t: Throwable) {
                    result.error(RemoteComputerLink.pairingFailureCode(t), t.message ?: "配对二维码无效或已失效。", null)
                }
            }
            "checkComputerConnection" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.checkConnection(this@FlutterHomeActivity, id)
                    })
                } catch (t: Throwable) {
                    result.error("computer_check_failed", t.message ?: "无法完成连接自检。", null)
                }
            }
            "scanPairingQr" -> scanPairingQr(result)
            "setAssistantMac" -> lifecycleScope.launch {
                val id = call.argument<String>("id")
                try {
                    withContext(Dispatchers.IO) {
                        synchronized(RemoteComputerLink) {
                            if (call.argument<Boolean>("guarded") == true) {
                                check(!workspaceSwitching.get() && workspaceEpoch.get() ==
                                    call.argument<Number>("workspaceEpoch")?.toLong())
                                check(RemoteComputerLink.assistantGrant(applicationContext)?.macId ==
                                    call.argument<String>("expectedMacId"))
                            }
                            RemoteComputerLink.setAssistantMac(applicationContext, id)
                        }
                    }
                    result.success(null)
                } catch (t: Exception) {
                    result.error("assistant_mac_failed", t.message, null)
                }
            }
            "disconnectComputer" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.disconnect(this@FlutterHomeActivity, id)
                    })
                } catch (t: Throwable) {
                    result.error("computer_disconnect_failed", t.message ?: "无法断开电脑。", null)
                }
            }
            "getComputerWorkspace" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.snapshot(this@FlutterHomeActivity, id)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法读取 Mac 工作区。", null)
                }
            }
            "getComputerDesktopInfo", "getComputerDesktopState" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.desktopState(this@FlutterHomeActivity, id)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法读取 Mac 桌面状态。", null)
                }
            }
            "getComputerDesktopFrame" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val maxWidth = call.argument<Int>("maxWidth") ?: 1400
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.desktopFrame(this@FlutterHomeActivity, id, maxWidth)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法读取 Mac 画面。", null)
                }
            }
            "getComputerDesktopWindows" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.desktopWindows(this@FlutterHomeActivity, id)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法读取 Mac 窗口列表。", null)
                }
            }
            "focusComputerDesktopWindow" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val windowId = call.argument<Number>("windowId")?.toInt() ?: 0
                val pid = call.argument<Number>("pid")?.toInt()
                val fitAspect = call.argument<Number>("fitAspect")?.toDouble()
                val restore = call.argument<Boolean>("restore") ?: (windowId <= 0)
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.focusDesktopWindow(
                            context = this@FlutterHomeActivity,
                            id = id,
                            windowId = windowId,
                            pid = pid,
                            fitAspect = fitAspect,
                            restore = restore,
                        )
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法切换 Mac 窗口。", null)
                }
            }
            "startDesktopVideo" -> {
                val id = call.argument<String>("id").orEmpty()
                val width = call.argument<Number>("maxWidth")?.toInt() ?: 2560
                val fps = call.argument<Number>("fps")?.toInt() ?: 60
                val bitrate = call.argument<Number>("bitrate")?.toInt() ?: 10_000_000
                val engine = desktopVideoEngine
                if (id.isBlank() || engine == null) {
                    result.error("unavailable", "Video surface unavailable", null)
                } else {
                    runCatching { desktopVideoPlayer?.release() }
                    val entry = engine.renderer.createSurfaceTexture()
                    val player = DesktopVideoPlayer(
                        context = this@FlutterHomeActivity,
                        textureEntry = entry,
                        onStats = { stats ->
                            runOnUiThread {
                                if (desktopVideoPlayer?.textureId == entry.id()) runCatching { desktopVideoEventSink?.success(stats) }
                            }
                        },
                        onError = { code, message ->
                            runOnUiThread {
                                if (desktopVideoPlayer?.textureId == entry.id()) runCatching { desktopVideoEventSink?.error(code, message, null) }
                            }
                        },
                        onUnsupported = {
                            runOnUiThread {
                                if (desktopVideoPlayer?.textureId == entry.id()) runCatching { desktopVideoEventSink?.error("stream_unsupported", "Mac does not support /h264", null) }
                            }
                        },
                    )
                    desktopVideoPlayer = player
                    player.start(computerId = id, maxWidth = width, fps = fps, bitrate = bitrate)
                    result.success(mapOf("textureId" to player.textureId))
                }
            }
            "stopDesktopVideo" -> {
                runCatching { desktopVideoPlayer?.release() }
                desktopVideoPlayer = null
                result.success(null)
            }
            "pickDesktopFiles" -> {
                if (desktopPicker != null || desktopUploading) {
                    result.error("desktop_busy", "已有文件正在传输。", null)
                } else {
                    desktopPicker = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "*/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        }, REQUEST_DESKTOP_FILES)
                    } catch (e: Exception) {
                        desktopPicker = null
                        result.error("desktop_picker", e.message, null)
                    }
                }
            }
            "desktopUploadProgress" -> result.success(desktopUpload.progress(call.argument<String>("handle").orEmpty()))
            "cancelDesktopUpload" -> {
                desktopUpload.cancel()
                result.success(null)
            }
            "uploadDesktopFile" -> lifecycleScope.launch {
                if (desktopUploading || desktopPicker != null) {
                    result.error("desktop_busy", "已有文件正在传输。", null)
                    return@launch
                }
                desktopUploading = true
                val id = call.argument<String>("id").orEmpty()
                val handle = call.argument<String>("handle").orEmpty()
                val transferId = call.argument<String>("transferId")
                val workspace = call.argument<String>("workspace")
                try {
                    val saved = withContext(Dispatchers.IO) {
                        desktopUpload.send(applicationContext, id, handle, transferId, workspace)
                    }
                    // onDestroy() cancels the upload; never deliver a receipt to a gone activity.
                    if (!isFinishing && !isDestroyed) result.success(saved)
                } catch (cancelled: kotlinx.coroutines.CancellationException) {
                    throw cancelled
                } catch (e: Exception) {
                    if (!isFinishing && !isDestroyed) result.error("desktop_upload", e.message, null)
                } finally {
                    desktopUploading = false
                }
            }
            "sendComputerDesktopInput" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val events = call.argument<List<Map<String, Any?>>>("events").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.sendDesktopInput(this@FlutterHomeActivity, id, events)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "Mac 没有应用这次输入。", null)
                }
            }
            "requestComputerDesktopPermissions" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.requestDesktopPermissions(this@FlutterHomeActivity, id)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法请求 Mac 授权。", null)
                }
            }
            "runComputerCheck" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val botId = call.argument<String>("botId").orEmpty()
                val title = call.argument<String>("title").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.createCheckThread(this@FlutterHomeActivity, id, botId, title)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "Mac 操作失败。", null)
                }
            }
            "undoComputerCheck" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val botId = call.argument<String>("botId").orEmpty()
                val threadId = call.argument<String>("threadId").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.undoCheckThread(this@FlutterHomeActivity, id, botId, threadId)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法撤销 Mac 操作。", null)
                }
            }
            "computerThreadFusion" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("id").orEmpty()
                    val bot = call.argument<String>("botId").orEmpty()
                    val thread = call.argument<String>("threadId").orEmpty()
                    val change = call.argument<Map<String, Any>>("fusion")?.let { org.json.JSONObject(it) }
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.threadFusion(this@FlutterHomeActivity, id, bot, thread, change)
                    })
                } catch (t: Throwable) { result.error("computer_failed", t.message, null) }
            }
            "getComputerThreadMessages" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val threadId = call.argument<String>("threadId").orEmpty()
                val limit = call.argument<Int>("limit") ?: 60
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.threadMessages(this@FlutterHomeActivity, id, threadId, limit)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法读取 Mac 会话消息。", null)
                }
            }
            "sendComputerThreadMessage" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val botId = call.argument<String>("botId").orEmpty()
                val threadId = call.argument<String>("threadId").orEmpty()
                val text = call.argument<String>("text").orEmpty()
                try {
                    result.success(withContext(Dispatchers.IO) {
                        RemoteComputerLink.sendThreadMessage(this@FlutterHomeActivity, id, botId, threadId, text)
                    })
                } catch (t: com.openmausbot.android.RemoteComputerFailure) {
                    result.error("computer_${t.state}", t.message, null)
                } catch (t: Throwable) {
                    result.error("computer_failed", t.message ?: "无法向 Mac 会话发送消息。", null)
                }
            }
            "openComputerDesktop" -> {
                val id = call.argument<String>("rustdeskId")?.trim()
                    ?: call.argument<String>("id")?.trim().orEmpty()
                if (!id.matches(Regex("^\\d{5,12}$"))) {
                    result.error("invalid_remote_id", "Mac 没有提供有效的 RustDesk ID。", null)
                } else {
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("rustdesk://connection/new/${Uri.encode(id)}"))
                            .setPackage("com.carriez.flutter_hbb")
                        startActivity(intent)
                        result.success(mapOf("state" to "handedOff", "id" to id))
                    } catch (_: android.content.ActivityNotFoundException) {
                        result.success(mapOf("state" to "notInstalled", "id" to id))
                    } catch (t: Throwable) {
                        result.success(mapOf("state" to "failed", "error" to (t.message ?: "无法打开 RustDesk"), "id" to id))
                    }
                }
            }
            "getRemoteControlState" -> {
                val installed = runCatching {
                    if (Build.VERSION.SDK_INT >= 33) packageManager.getPackageInfo("com.carriez.flutter_hbb", PackageManager.PackageInfoFlags.of(0))
                    else @Suppress("DEPRECATION") packageManager.getPackageInfo("com.carriez.flutter_hbb", 0)
                }.getOrNull()
                result.success(mapOf("supported" to true, "installed" to (installed != null), "version" to installed?.versionName))
            }
            "openRustDeskConnection" -> {
                val id = call.argument<String>("id")?.trim().orEmpty()
                if (!id.matches(Regex("[A-Za-z0-9._-]{1,64}"))) {
                    result.error("invalid_remote_id", "请输入有效的 RustDesk ID", null)
                } else try {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse("rustdesk://connection/new/${Uri.encode(id)}"))
                        .setPackage("com.carriez.flutter_hbb")
                    startActivity(intent)
                    result.success(mapOf("state" to "handedOff"))
                } catch (_: android.content.ActivityNotFoundException) {
                    result.success(mapOf("state" to "notInstalled"))
                } catch (t: Throwable) {
                    result.success(mapOf("state" to "failed", "error" to (t.message ?: "无法打开 RustDesk")))
                }
            }
            "requestChatCamera" -> when {
                checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED ->
                    result.success(true)
                pendingCameraPermission != null -> result.success(false)
                else -> {
                    pendingCameraPermission = result
                    requestPermissions(arrayOf(android.Manifest.permission.CAMERA), REQUEST_CAMERA_PERMISSION)
                }
            }
            "getAllFilesAccess" -> result.success(hasAllFilesAccess())
            "requestAllFilesAccess" -> when {
                hasAllFilesAccess() -> result.success(true)
                pendingFileAccess != null -> result.error("file_access_pending", null, null)
                else -> {
                    pendingFileAccess = result
                    try {
                        openAllFilesAccess(REQUEST_ALL_FILES_ACCESS)
                    } catch (_: android.content.ActivityNotFoundException) {
                        pendingFileAccess = null
                        result.error("file_access_unavailable", null, null)
                    }
                }
            }
            "getAppearance" -> {
                val theme = ShellAppearance.resolve(this)
                val prefs = getSharedPreferences("moze_appearance", MODE_PRIVATE)
                val accent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    runCatching { getColor(android.R.color.system_accent1_500) }.getOrNull()
                } else null
                result.success(mapOf(
                    "mode" to ShellAppearance.rawMode(this), "dark" to theme.dark,
                    "amoled" to theme.isAmoled, "custom" to prefs.getString("custom", null),
                    "accent" to accent?.toLong()?.and(0xffffffffL),
                ))
            }
            "getAppearanceFonts" -> lifecycleScope.launch {
                // Read only public Android system font aliases. Never scan personal storage.
                val families = withContext(Dispatchers.IO) {
                    val names = sortedSetOf<String>()
                    val config = java.io.File("/system/etc/fonts.xml")
                    runCatching {
                        config.inputStream().buffered().use { stream ->
                            val parser = android.util.Xml.newPullParser()
                            parser.setInput(stream, null)
                            while (parser.next() != org.xmlpull.v1.XmlPullParser.END_DOCUMENT && names.size < 512) {
                                if (parser.eventType == org.xmlpull.v1.XmlPullParser.START_TAG &&
                                    (parser.name == "family" || parser.name == "alias")) {
                                    parser.getAttributeValue(null, "name")?.takeIf {
                                        it.isNotBlank() && it.length <= 128 && !it.startsWith(".")
                                    }?.let { names.add(it) }
                                }
                            }
                        }
                    }
                    names.toList()
                }
                result.success(families)
            }
            "getHomeBoardPin" -> {
                val raw = getSharedPreferences("moze_home_layout", MODE_PRIVATE)
                    .getString("pinnedBoard", null)
                result.success(raw?.let { jsonValue(JSONObject(it)) })
            }
            "setHomeBoardPin" -> {
                val pin = call.argument<Map<String, Any?>>("pin")
                val edit = getSharedPreferences("moze_home_layout", MODE_PRIVATE).edit()
                if (pin == null || pin["boardId"]?.toString().isNullOrEmpty()) {
                    edit.remove("pinnedBoard")
                } else {
                    edit.putString("pinnedBoard", JSONObject(pin).toString())
                }
                if (edit.commit()) result.success(true)
                else result.error("home_pin_save_failed", "Home pin could not be saved", null)
            }
            "getMozeLayoutConfig" -> {
                val prefs = getSharedPreferences("moze_layout_config", MODE_PRIVATE)
                val raw = prefs.getString("record", null)
                val record = raw?.let { runCatching { JSONObject(it) }.getOrNull() }
                val recovered = if (record == null && raw != null) {
                    prefs.getString("lastKnownGood", null)
                        ?.let { runCatching { JSONObject(it) }.getOrNull() }
                        ?.let { JSONObject().put("config", it).put("history", JSONArray()) }
                } else record
                result.success(recovered?.let { jsonValue(it) })
            }
            "saveMozeLayoutConfig" -> {
                val prefs = getSharedPreferences("moze_layout_config", MODE_PRIVATE)
                val config = call.argument<Map<String, Any?>>("config")
                if (config == null || config["version"] != 1) {
                    result.error("layout_invalid", "Layout configuration is invalid", null)
                    return
                }
                val previous = prefs.getString("record", null)
                val history = JSONArray()
                if (previous != null) {
                    val oldRecord = runCatching { JSONObject(previous) }.getOrNull()
                    val oldHistory = oldRecord?.optJSONArray("history")
                    if (oldHistory != null) {
                        for (index in maxOf(0, oldHistory.length() - 19) until oldHistory.length()) {
                            history.put(oldHistory.optJSONObject(index))
                        }
                    }
                    oldRecord?.optJSONObject("config")?.let { history.put(it) }
                }
                val record = JSONObject().put("config", JSONObject(config)).put("history", history)
                if (prefs.edit()
                        .putString("record", record.toString())
                        .putString("lastKnownGood", JSONObject(config).toString())
                        .commit()) result.success(true)
                else result.error("layout_save_failed", "Layout configuration could not be saved", null)
            }
            "resolveBackendUrl" -> {
                val path = call.argument<String>("path").orEmpty()
                result.success("${com.openmausbot.android.BackendClient.BASE}/${path.trimStart('/')}")
            }
            "patchBotAvatar" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val fields = call.argument<Map<String, Any?>>("fields").orEmpty()
                    val bytes = call.argument<ByteArray>("imageBytes")
                    val removeImage = call.argument<Boolean>("removeImage") == true
                    val mime = call.argument<String>("imageMime") ?: "image/png"
                    val name = call.argument<String>("imageName") ?: "bot-avatar.png"
                    val update = JSONObject()
                    fields.forEach { (key, value) -> update.put(key, value ?: JSONObject.NULL) }
                    withContext(Dispatchers.IO) {
                        if (bytes != null) {
                            val upload = ChatApi(this@FlutterHomeActivity).uploadImage(bytes, mime, name)
                            update.put("avatarUrl", upload.path)
                        }
                        if (removeImage) update.put("avatarUrl", JSONObject.NULL)
                        val response = com.openmausbot.android.SettingsApi.call(
                            this@FlutterHomeActivity, "PATCH", "/api/bots/$botId", update.toString(), 20_000
                        )
                        if (!response.ok) throw java.io.IOException(response.error ?: "Bot avatar could not be saved")
                    }
                    AppState.refreshAll(force = true)
                    awaitBotsSettled()
                    result.success(true)
                } catch (t: Throwable) {
                    result.error("bot_avatar_save_failed", t.message ?: "Bot avatar could not be saved", null)
                }
            }
            "deleteBot" -> lifecycleScope.launch {
                val botId = call.argument<String>("botId").orEmpty()
                if (botId.isBlank()) {
                    result.error("bot_delete_refused", "No bot was chosen to delete", mapOf("status" to 0))
                    return@launch
                }
                try {
                    val outcome = withContext(Dispatchers.IO) {
                        SettingsApi.call(this@FlutterHomeActivity, "DELETE", "/api/bots/$botId", timeoutMs = 60_000)
                    }
                    if (!outcome.ok) {
                        result.error(
                            "bot_delete_refused",
                            outcome.error ?: "The bot could not be deleted (HTTP ${outcome.code})",
                            mapOf("status" to outcome.code),
                        )
                        return@launch
                    }
                    AppState.refreshAll(force = true)
                    SurfacesState.refreshInbox(force = true)
                    SurfacesState.refreshRoutines(force = true)
                    runCatching { withTimeout(10_000L) { awaitFreshBotList() } }
                    result.success(true)
                } catch (t: Throwable) {
                    result.error("bot_delete_refused", t.message ?: "The bot could not be deleted", null)
                }
            }
            "getBotEditData" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    result.success(withContext(Dispatchers.IO) {
                        NativeBridges.botEditData(this@FlutterHomeActivity, botId)
                    })
                } catch (t: Throwable) {
                    result.failWith(t, "bot_edit_load_failed", "The bot could not be loaded")
                }
            }
            "getBotModelCatalog" -> lifecycleScope.launch {
                try {
                    result.success(withContext(Dispatchers.IO) {
                        NativeBridges.modelCatalog(this@FlutterHomeActivity)
                    })
                } catch (t: Throwable) {
                    result.failWith(t, "bot_models_load_failed", "Models could not be loaded")
                }
            }
            "patchBotDetails" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val fields = call.argument<Map<String, Any?>>("fields").orEmpty()
                    val saved = withContext(Dispatchers.IO) {
                        call.argument<String>("modelWorkspace")?.let {
                            require(it == "local")
                            requireLocalModelSettings()
                        }
                        NativeBridges.patchBotDetails(this@FlutterHomeActivity, botId, fields)
                    }
                    AppState.refreshAll(force = true)
                    awaitBotsSettled()
                    result.success(saved)
                } catch (t: Throwable) {
                    result.failWith(t, "bot_save_failed", "The bot could not be saved")
                }
            }
            "setBotSidebarHidden" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val hidden = call.argument<Boolean>("hidden") ?: false
                    val saved = withContext(Dispatchers.IO) {
                        NativeBridges.setBotSidebarHidden(this@FlutterHomeActivity, botId, hidden)
                    }
                    AppState.refreshAll(force = true)
                    awaitBotsSettled()
                    result.success(saved)
                } catch (t: Throwable) {
                    result.failWith(t, "bot_save_failed", "The bot could not be saved")
                }
            }
            "listHiddenBots" -> lifecycleScope.launch {
                try {
                    result.success(withContext(Dispatchers.IO) {
                        NativeBridges.hiddenBots(this@FlutterHomeActivity)
                    })
                } catch (t: Throwable) {
                    result.failWith(t, "hidden_bots_load_failed", "Hidden bots could not be loaded")
                }
            }
            "updateRoom" -> lifecycleScope.launch {
                try {
                    val roomId = call.argument<String>("roomId").orEmpty()
                    val fields = call.argument<Map<String, Any?>>("fields").orEmpty()
                    val room = withContext(Dispatchers.IO) {
                        NativeBridges.updateRoom(this@FlutterHomeActivity, roomId, fields)
                    }
                    AppState.refreshBots(force = true)
                    SurfacesState.refreshRooms(force = true)
                    SurfacesState.refreshInbox(force = true)
                    result.success(room)
                } catch (t: Throwable) {
                    result.failWith(t, "room_update_failed", "The room could not be saved")
                }
            }
            "deleteRoom" -> lifecycleScope.launch {
                try {
                    val roomId = call.argument<String>("roomId").orEmpty()
                    val deleted = withContext(Dispatchers.IO) {
                        NativeBridges.deleteRoom(this@FlutterHomeActivity, roomId)
                    }
                    AppState.refreshBots(force = true)
                    SurfacesState.refreshRooms(force = true)
                    SurfacesState.refreshInbox(force = true)
                    result.success(deleted)
                } catch (t: Throwable) {
                    result.failWith(t, "room_delete_failed", "The room could not be deleted")
                }
            }
            "prepareCompanionFile", "receiveCompanionFile", "companionFileProgress", "cancelCompanionFile", "locateCompanionFile" ->
                companionFiles.handle(this, call, result)
            "mutateWorkspaceFile" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val receipt = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        requireFileWorkspace(call, expected, store)
                        val workspace = store.active()
                        val operations = com.openmausbot.android.feature.files.WorkspaceFileActions(
                            workspace.dir,
                            { runCatching { requireWorkspace(expected); store.active().dir == workspace.dir }.getOrDefault(false) },
                            { store.countMessageFilesReferencing(it) > 0 },
                        )
                        operations.mutate(args)
                    }
                    SurfacesState.refreshEverything(force = true)
                    result.success(receipt)
                } catch (e: com.openmausbot.android.feature.files.WorkspaceActionException) {
                    result.error(e.code, e.message, null)
                } catch (e: Throwable) {
                    val code = when {
                        e.message?.contains("Workspace changed") == true -> "workspace_changed"
                        e is IllegalStateException -> "file_changed"
                        else -> "file_action_failed"
                    }
                    result.error(code, "The operation could not be confirmed. Refresh the workspace before retrying.", null)
                }
            }
            "createWorkspaceFileText" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val receipt = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        requireFileWorkspace(call, expected, store)
                        val workspace = store.active()
                        val operations = com.openmausbot.android.feature.files.WorkspaceFileActions(
                            workspace.dir,
                            { runCatching { requireWorkspace(expected); store.active().dir == workspace.dir }.getOrDefault(false) },
                            { store.countMessageFilesReferencing(it) > 0 },
                        )
                        operations.createText(args)
                    }
                    SurfacesState.refreshEverything(force = true)
                    result.success(receipt)
                } catch (e: com.openmausbot.android.feature.files.WorkspaceActionException) {
                    result.error(e.code, e.message, null)
                } catch (_: Throwable) {
                    result.error("file_create_failed", "The file was not confirmed. Refresh before retrying.", null)
                }
            }
            "reconcileWorkspaceFileAction" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val state = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        requireFileWorkspace(call, expected, store)
                        val workspace = store.active()
                        val operations = com.openmausbot.android.feature.files.WorkspaceFileActions(
                            workspace.dir,
                            { runCatching { requireWorkspace(expected); store.active().dir == workspace.dir }.getOrDefault(false) },
                            { store.countMessageFilesReferencing(it) > 0 },
                        )
                        operations.reconcile(args)
                    }
                    result.success(state)
                } catch (e: com.openmausbot.android.feature.files.WorkspaceActionException) {
                    result.error(e.code, e.message, null)
                } catch (_: Throwable) {
                    result.error("file_reconcile_failed", "The operation could not be verified yet.", null)
                }
            }
            "sha256WorkspaceFile" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val info = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        requireFileWorkspace(call, expected, store)
                        val workspace = store.active()
                        val operations = com.openmausbot.android.feature.files.WorkspaceFileActions(
                            workspace.dir,
                            { runCatching { requireWorkspace(expected); store.active().dir == workspace.dir }.getOrDefault(false) },
                            { store.countMessageFilesReferencing(it) > 0 },
                        )
                        val path = args["path"] as? String ?: throw IllegalArgumentException("missing path")
                        operations.fileSha256(path)
                    }
                    result.success(info)
                } catch (e: Throwable) {
                    result.error("file_action_failed", "Could not read file digest.", null)
                }
            }
            "mozeStorageOverview" -> lifecycleScope.launch {
                try {
                    val info = withContext(Dispatchers.IO) {
                        fun dirBytes(dir: File): Long {
                            if (!dir.isDirectory || java.nio.file.Files.isSymbolicLink(dir.toPath())) return 0L
                            var total = 0L
                            var count = 0
                            val stack = java.util.ArrayDeque<File>()
                            stack.add(dir)
                            while (stack.isNotEmpty() && count < 20000) {
                                val cur = stack.removeFirst()
                                val kids = cur.listFiles() ?: continue
                                for (k in kids) {
                                    count++
                                    if (java.nio.file.Files.isSymbolicLink(k.toPath())) continue
                                    if (k.isDirectory) stack.add(k) else total += k.length()
                                    if (count >= 20000) break
                                }
                            }
                            return total
                        }
                        val cacheB = dirBytes(cacheDir)
                        val extFiles = getExternalFilesDir(null)
                        val dlB = (if (extFiles != null) dirBytes(File(extFiles, "Download")) else 0L) +
                            dirBytes(File(filesDir, "downloads"))
                        val wsDir = runCatching { WorkspaceStore(this@FlutterHomeActivity).active().dir }.getOrNull()
                        val projB = if (wsDir != null) dirBytes(wsDir) else dirBytes(File(filesDir, "workspace"))
                        val backupB = dirBytes(File(filesDir, "backups")) + dirBytes(File(filesDir, "backup"))
                        val pm = packageManager
                        val pi = if (Build.VERSION.SDK_INT >= 33) {
                            pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()))
                        } else {
                            @Suppress("DEPRECATION")
                            pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
                        }
                        val sigBytes = if (Build.VERSION.SDK_INT >= 28) {
                            pi.signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()
                        } else {
                            @Suppress("DEPRECATION")
                            pi.signatures?.firstOrNull()?.toByteArray()
                        }
                        val certSha = if (sigBytes != null) {
                            java.security.MessageDigest.getInstance("SHA-256").digest(sigBytes)
                                .joinToString("") { "%02x".format(it.toInt() and 0xff) }
                        } else ""
                        val vCode = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else pi.versionCode.toLong()
                        mapOf<String, Any>(
                            "cacheBytes" to cacheB, "downloadsBytes" to dlB,
                            "projectMaterialsBytes" to projB, "backupBytes" to backupB,
                            "versionName" to (pi.versionName ?: ""), "versionCode" to vCode,
                            "packageName" to packageName,
                            "channel" to (if (com.openmausbot.android.BuildConfig.BYO_LOCAL_LLM_ONLY) "community-byo" else "daily"),
                            "apkCertSha256" to certSha,
                        )
                    }
                    result.success(info)
                } catch (e: Throwable) {
                    result.error("storage_info_failed", "Could not read storage overview.", null)
                }
            }
            "mozeClearCache" -> lifecycleScope.launch {
                try {
                    val res = withContext(Dispatchers.IO) {
                        fun dirBytes(dir: File): Long {
                            if (!dir.isDirectory) return 0L
                            var total = 0L
                            for (k in dir.listFiles() ?: emptyArray()) {
                                if (java.nio.file.Files.isSymbolicLink(k.toPath())) continue
                                total += if (k.isDirectory) dirBytes(k) else k.length()
                            }
                            return total
                        }
                        fun clearDirContents(dir: File) {
                            for (k in dir.listFiles() ?: emptyArray()) {
                                if (java.nio.file.Files.isSymbolicLink(k.toPath())) {
                                    k.delete()
                                } else if (k.isDirectory) {
                                    clearDirContents(k)
                                    k.delete()
                                } else {
                                    k.delete()
                                }
                            }
                        }
                        val before = dirBytes(cacheDir)
                        clearDirContents(cacheDir)
                        val after = dirBytes(cacheDir)
                        mapOf<String, Any>("freedBytes" to (before - after), "cacheBytes" to after)
                    }
                    result.success(res)
                } catch (e: Throwable) {
                    result.error("cache_clear_failed", "Cache cleanup did not complete.", null)
                }
            }
            "renameWorkspaceFile" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val path = call.argument<String>("path").orEmpty()
                    val newName = call.argument<String>("newName").orEmpty()
                    val renamed = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        requireFileWorkspace(call, expected, store, store.activeFile(path))
                        store.renameActiveFile(path, newName)
                    }
                    result.success(mapOf("path" to renamed.absolutePath, "name" to renamed.name))
                } catch (t: Throwable) {
                    result.failWith(t, "file_rename_failed", "The file could not be renamed")
                }
            }
            "deleteWorkspaceFile" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val path = call.argument<String>("path").orEmpty()
                    val deleted = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        val file = store.activeFile(path)
                        requireFileWorkspace(call, expected, store, file)
                        val workspace = store.active()
                        val actions = com.openmausbot.android.feature.files.WorkspaceFileActions(
                            workspace.dir,
                            { runCatching { requireWorkspace(expected); store.active().dir == workspace.dir }.getOrDefault(false) },
                            { store.countMessageFilesReferencing(it) > 0 },
                        )
                        actions.mutate(mapOf("operation" to "trash", "workspaceRoot" to workspace.dir.absolutePath,
                            "path" to file.absolutePath, "expectedSize" to file.length(),
                            "expectedModified" to file.lastModified()))
                        true
                    }
                    result.success(deleted)
                } catch (t: Throwable) {
                    result.failWith(t, "file_delete_failed", "The file could not be deleted")
                }
            }
            "shareWorkspaceFile" -> lifecycleScope.launch {
                try {
                    val expected = scopedWorkspaceState()
                    requireWorkspace(expected)
                    check(expected["mode"] == "local")
                    val path = call.argument<String>("path").orEmpty()
                    val file = withContext(Dispatchers.IO) {
                        requireWorkspace(expected)
                        val store = WorkspaceStore(this@FlutterHomeActivity)
                        store.activeFile(path).also { requireFileWorkspace(call, expected, store, it) }
                    }
                    requireWorkspace(expected)
                    val extension = file.name.substringAfterLast('.', "").lowercase()
                    val mime = android.webkit.MimeTypeMap.getSingleton()
                        .getMimeTypeFromExtension(extension) ?: "application/octet-stream"
                    val entry = SurfacesApi.FileEntry(
                        name = file.name,
                        path = file.absolutePath,
                        origin = "",
                        originKind = "workspace",
                        botId = null,
                        threadId = null,
                        size = file.length(),
                        modified = file.lastModified(),
                        mime = mime,
                    )
                    result.success(SurfacesApi.shareFile(this@FlutterHomeActivity, entry))
                } catch (t: Throwable) {
                    result.failWith(t, "file_share_failed", "The file could not be shared")
                }
            }
            "setAppearance" -> {
                val mode = call.argument<String>("mode")
                val custom = call.argument<String>("custom")
                // The legacy mode and the profile are distinct preference writes.
                if (mode != null && custom == null && mode in setOf("system", "light", "dark", "amoled")) {
                    ShellAppearance.setRawMode(this, mode)
                    result.success(true)
                } else if (mode == null && custom != null && custom.length <= 4096 &&
                    custom.toByteArray(Charsets.UTF_8).size <= 4096 && runCatching {
                        val json = JSONObject(custom)
                        json.has("seed") && json.getLong("seed") in 0xff000000L..0xffffffffL &&
                            json.getJSONArray("colors").length() <= 128 && json.getString("font").length <= 128
                    }.getOrDefault(false)) {
                    val prefs = getSharedPreferences("moze_appearance", MODE_PRIVATE)
                    lifecycleScope.launch {
                        val success = withContext(Dispatchers.IO) {
                            runCatching { prefs.edit().putString("custom", custom).commit() }.getOrDefault(false)
                        }
                        result.success(success)
                    }
                } else {
                    result.success(false)
                }
            }
            "getLanguage" -> result.success(getSharedPreferences(LANGUAGE_PREFS, MODE_PRIVATE).getString("language", "system"))
            "setLanguage" -> {
                val language = call.argument<String>("language")?.takeIf { it in setOf("system", "zh", "en") } ?: "system"
                getSharedPreferences(LANGUAGE_PREFS, MODE_PRIVATE).edit().putString("language", language).apply()
                applyLanguage(language)
                result.success(null)
            }
            "completeWelcome" -> {
                getSharedPreferences("moze_startup", MODE_PRIVATE).edit()
                    .putBoolean("welcomePending", false).apply()
                result.success(true)
            }
            "getLaunchTarget" -> result.success(launchTarget())
            "consumeLaunchTarget" -> {
                val eventId = call.argument<String>("eventId")?.trim().orEmpty()
                val consumed = eventId.isNotEmpty() && launchQueue.consume(eventId)
                if (consumed) clearConsumedLaunchIntent()
                result.success(consumed)
            }
            "getHomeSnapshot" -> lifecycleScope.launch {
                try {
                    // Flutter may launch before the foreground runtime is ready.
                    // Retry the shared stores when Home asks again so an early
                    // connection refusal does not remain cached forever.
                    val waitFresh = call.argument<Boolean>("force") == true || AppState.botsFlow.value.data == null
                    AppState.refreshAll(force = true)
                    result.success(withContext(Dispatchers.IO) { awaitHomeSnapshot(waitForFresh = waitFresh) })
                } catch (t: Throwable) {
                    result.error("home_unavailable", t.message ?: "Home could not be loaded", null)
                }
            }
            "getChatDraft" -> result.success(readChatDraft(call, files = false).orEmpty())
            "getChatAttachmentsDraft" -> {
                val raw = readChatDraft(call, files = true) ?: "[]"
                result.success(runCatching { jsonValue(org.json.JSONArray(raw)) }.getOrNull() ?: emptyList<Any>())
            }
            "getChatDraftThumbnail" -> lifecycleScope.launch {
                val path = call.argument<String>("path").orEmpty()
                val bytes = withContext(Dispatchers.IO) {
                    runCatching { ChatFiles.draftThumbnail(this@FlutterHomeActivity, path) }.getOrNull()
                }
                result.success(bytes)
            }
            "saveChatAttachmentsDraft" -> {
                val key = chatDraftKeys(call, files = true).first
                val items = call.argument<List<Map<String, Any?>>>("attachments").orEmpty()
                getSharedPreferences("flutter-chat-drafts-v2", MODE_PRIVATE).edit()
                    .putString(key, org.json.JSONArray(items).toString()).apply()
                result.success(null)
            }
            "importWorkspaceFiles" -> {
                if (pendingImportResult != null) {
                    result.error("picker_busy", "A file picker is already open", null)
                } else {
                    try {
                        val expected = scopedWorkspaceState()
                        requireWorkspace(expected)
                        check(expected["mode"] == "local")
                        val store = WorkspaceStore(this)
                        requireFileWorkspace(call, expected, store)
                        val root = store.active().dir.absolutePath
                        pendingImportScope = root to expected
                        pendingImportResult = result
                        val picker = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                        }
                        startActivityForResult(picker, REQUEST_IMPORT_PICKER)
                    } catch (_: Throwable) {
                        pendingImportResult = null
                        pendingImportScope = null
                        result.error("file_picker_unavailable", "Switch to the local workspace before importing.", null)
                    }
                }
            }
            "pickChatAttachments", "pickRoutineAttachments", "pickBotAvatar" -> {
                if (pendingUploadPick != null) {
                    result.error("picker_busy", "A file picker is already open", null)
                } else {
                    val source = if (call.method == "pickChatAttachments") call.argument<String>("source") else null
                    pendingUploadPick = result
                    pendingUploadPurpose = call.method
                    pendingUploadSource = source
                    try {
                        pendingUploadWorkspace = attachmentWorkspace()
                        val picker = when (source) {
                            "camera" -> {
                                val photo = newChatCameraFile()
                                pendingCameraFile = photo
                                val uri = cameraUri(photo)
                                ActivityResultContracts.TakePicture().createIntent(this, uri).apply {
                                    clipData = ClipData.newRawUri("Photo", uri)
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                }
                            }
                            "photos" -> ActivityResultContracts.PickMultipleVisualMedia(10).createIntent(
                                this, PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                            )
                            else -> Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = if (call.method == "pickBotAvatar") "image/*" else "*/*"
                                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, call.method != "pickBotAvatar")
                            }
                        }
                        startActivityForResult(picker, REQUEST_UPLOAD_PICKER)
                    } catch (t: Throwable) {
                        pendingCameraFile?.delete()
                        pendingCameraFile = null
                        pendingUploadPick = null
                        pendingUploadPurpose = null
                        pendingUploadSource = null
                        pendingUploadWorkspace = null
                        val code = when (source) {
                            "camera" -> "camera_unavailable"
                            "photos" -> "photo_picker_unavailable"
                            else -> "file_picker_unavailable"
                        }
                        result.error(code, null, null)
                    }
                }
            }
            "startVoiceInput" -> {
                if (pendingVoiceResult != null) result.error("voice_busy", "Voice input is already open", null)
                else {
                    pendingVoiceResult = result
                    val voice = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                        putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                        putExtra(RecognizerIntent.EXTRA_PROMPT, if (resources.configuration.locales[0].language == "zh") "请开始说话" else "Speak now")
                    }
                    try { startActivityForResult(voice, REQUEST_VOICE_INPUT) }
                    catch (t: Throwable) { pendingVoiceResult = null; result.error("voice_unavailable", "Speech recognition is unavailable on this device", null) }
                }
            }
            "saveChatDraft" -> {
                val key = chatDraftKeys(call, files = false).first
                getSharedPreferences("flutter-chat-drafts-v2", MODE_PRIVATE).edit()
                    .putString(key, call.argument<String>("text").orEmpty()).apply()
                result.success(null)
            }
            "getUsageTraces" -> lifecycleScope.launch {
                try {
                    val days = call.argument<Int>("days") ?: 30
                    val offset = call.argument<Int>("offset")
                    val payload = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.init(this@FlutterHomeActivity)
                        val range = if (days <= 7) 7 else 30
                        if (offset != null) {
                            val chunk = com.openmausbot.android.SettingsData.moreTraces(this@FlutterHomeActivity, offset)
                            return@withContext mapOf<String, Any?>(
                                "roots" to chunk.roots.map { root -> traceRootMap(root) },
                                "next" to chunk.next,
                                "days" to range,
                            )
                        }
                        com.openmausbot.android.SettingsData.setTraceWindow(range)
                        com.openmausbot.android.SettingsData.traces.refresh(force = true)
                        com.openmausbot.android.SettingsData.insights.refresh(force = true)
                        val traces = runCatching {
                            withTimeout(25_000L) {
                                com.openmausbot.android.SettingsData.traces.state.first { !it.loading }
                            }
                        }.getOrNull()
                        val insights = runCatching {
                            withTimeout(25_000L) {
                                com.openmausbot.android.SettingsData.insights.state.first { !it.loading }
                            }
                        }.getOrNull()
                        val page = traces?.data
                        mapOf<String, Any?>(
                            "fromDay" to page?.fromDay,
                            "toDay" to page?.toDay,
                            "next" to page?.next,
                            "roots" to page?.roots.orEmpty().map { root -> traceRootMap(root) },
                            "totals" to page?.totals?.let { totals ->
                                mapOf(
                                    "tokens" to totals.tokens,
                                    "input" to totals.input,
                                    "output" to totals.output,
                                    "durationMs" to totals.durationMs,
                                    "steps" to totals.steps,
                                    "errors" to totals.errors,
                                    "costUsd" to totals.costUsd,
                                )
                            },
                            "insights" to insights?.data?.let { data ->
                                mapOf(
                                    "turns" to data.turns,
                                    "activeDays" to data.activeDays,
                                    "days" to data.days,
                                    "errors" to data.errors,
                                    "input" to data.input,
                                    "output" to data.output,
                                    "durationMs" to data.durationMs,
                                    "costUsd" to data.costUsd,
                                )
                            },
                            "error" to (traces?.error ?: insights?.error),
                            "days" to range,
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("usage_traces_failed", t.message ?: "Run traces could not be loaded", null)
                }
            }
            "getUsageTraceDetail" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("id").orEmpty()
                    val at = call.argument<Long>("at") ?: 0L
                    val payload = withContext(Dispatchers.IO) {
                        val detail = com.openmausbot.android.SettingsData.loadTraceDetail(this@FlutterHomeActivity, id, at)
                        mapOf<String, Any?>(
                            "root" to traceRootMap(detail.root),
                            "turns" to detail.turns.map { turn ->
                                mapOf(
                                    "id" to turn.id,
                                    "botName" to turn.botName,
                                    "model" to turn.model,
                                    "driverKind" to turn.driverKind,
                                    "status" to turn.status,
                                    "startedAt" to turn.startedAt,
                                    "durationMs" to turn.durationMs,
                                    "input" to turn.input,
                                    "output" to turn.output,
                                    "cachedInput" to turn.cachedInput,
                                    "contextTokens" to turn.contextTokens,
                                    "costUsd" to turn.costUsd,
                                    "steps" to turn.steps.map { step ->
                                        mapOf(
                                            "id" to step.id,
                                            "startedAt" to step.startedAt,
                                            "endedAt" to step.endedAt,
                                            "tokenTotal" to step.tokenTotal,
                                            "contextTokens" to step.contextTokens,
                                        )
                                    },
                                )
                            },
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("usage_trace_failed", t.message ?: "The run could not be loaded", null)
                }
            }
            "exportUsageCsv" -> lifecycleScope.launch {
                try {
                    val file = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.exportUsageCsv(this@FlutterHomeActivity)
                    }
                    val shared = com.openmausbot.android.DiagnosticsExporter.share(
                        this@FlutterHomeActivity, file, "text/csv", file.name)
                    result.success(mapOf("name" to file.name, "shared" to shared))
                } catch (t: Throwable) {
                    result.error("csv_export_failed", t.message ?: "The CSV could not be exported", null)
                }
            }
            "getVaultSettings" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.init(this@FlutterHomeActivity)
                        com.openmausbot.android.SettingsData.vault.refresh(force = true)
                        val resource = runCatching {
                            withTimeout(20_000L) {
                                com.openmausbot.android.SettingsData.vault.state.first { !it.loading }
                            }
                        }.getOrNull()
                        val data = resource?.data
                        mapOf<String, Any?>(
                            "secrets" to data?.secrets.orEmpty().map { secret ->
                                mapOf(
                                    "id" to secret.id,
                                    "name" to secret.name,
                                    "bots" to secret.bots,
                                    "source" to secret.source,
                                    "createdAt" to secret.createdAt,
                                    "updatedAt" to secret.updatedAt,
                                    "lastUsedAt" to secret.lastUsedAt,
                                    "refOnly" to secret.refOnly,
                                )
                            },
                            "linkedCount" to (data?.linkedCount ?: 0),
                            "loginsCount" to (data?.loginsCount ?: 0),
                            "onePasswordConnected" to (data?.onePasswordConnected ?: false),
                            "bitwardenConnected" to (data?.bitwardenConnected ?: false),
                            "error" to resource?.error,
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("vault_load_failed", t.message ?: "The credential vault could not be loaded", null)
                }
            }
            "saveVaultSecret" -> lifecycleScope.launch {
                try {
                    val name = call.argument<String>("name").orEmpty().trim()
                    val value = call.argument<String>("value").orEmpty()
                    if (name.isEmpty() || value.isEmpty()) throw java.io.IOException("Name and value are required")
                    val outcome = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.saveVaultSecret(this@FlutterHomeActivity, name, value)
                    }
                    if (!outcome.ok) throw java.io.IOException(outcome.error ?: "The credential was not saved")
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("vault_save_failed", t.message ?: "The credential was not saved", null)
                }
            }
            "deleteVaultSecret" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("id").orEmpty()
                    val outcome = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.removeVaultSecret(this@FlutterHomeActivity, id)
                    }
                    if (!outcome.ok) throw java.io.IOException(outcome.error ?: "The credential was not removed")
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("vault_delete_failed", t.message ?: "The credential was not removed", null)
                }
            }
            "getDiagnosticsPreview" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) {
                        com.openmausbot.android.DiagnosticsExporter.preview(this@FlutterHomeActivity)
                    }
                    result.success(payload)
                } catch (_: Throwable) {
                    result.error("diagnostics_failed", "Diagnostics preview unavailable", null)
                }
            }
            "checkAppUpdates" -> lifecycleScope.launch {
                val fresh = call.argument<Boolean>("fresh") ?: true
                try {
                    val reply = withContext(Dispatchers.IO) {
                        val suffix = if (fresh) "?fresh=1" else ""
                        val root = com.openmausbot.android.core.state.repositories.Loopback.get(this@FlutterHomeActivity, "/api/updates/check$suffix")
                        mapOf<String, Any?>(
                            "current" to root.optString("current"),
                            "latest" to root.optString("latest").ifBlank { null },
                            "available" to root.optBoolean("available", false),
                            "channel" to root.optString("channel").ifBlank { null },
                            "install" to root.optString("install").ifBlank { null },
                            "releaseUrl" to root.optString("releaseUrl").ifBlank { null },
                        )
                    }
                    result.success(reply)
                } catch (t: Throwable) {
                    result.error("update_check_failed", t.message ?: "无法检查更新", null)
                }
            }
            "getAboutInfo" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) {
                        val packageInfo = packageManager.getPackageInfo(packageName, 0)
                        val health = runCatching { SettingsApi.health(this@FlutterHomeActivity) }.getOrNull()
                        val status = com.openmausbot.android.HarnessStatusStore.read(this@FlutterHomeActivity)
                        mapOf<String, Any?>(
                            "appVersion" to packageInfo.versionName,
                            "versionCode" to packageInfo.longVersionCode,
                            "packageName" to packageName,
                            "channel" to packageName,
                            "sourceCommit" to com.openmausbot.android.BuildConfig.MOZE_GIT_COMMIT,
                            "assetHash" to BuildIdentityStreamHashes.assetManifestHash(assets),
                            "binarySha256" to BuildIdentityStreamHashes.apkSha256(java.io.File(applicationInfo.sourceDir)),
                            "runtimeEntrySha256" to BuildIdentityStreamHashes.runtimeEntrySha256(assets),
                            "android" to android.os.Build.VERSION.RELEASE,
                            "sdk" to android.os.Build.VERSION.SDK_INT,
                            "manufacturer" to android.os.Build.MANUFACTURER,
                            "model" to android.os.Build.MODEL,
                            "workspace" to runCatching {
                                com.openmausbot.android.WorkspaceStore(this@FlutterHomeActivity).active().name
                            }.getOrNull(),
                            "address" to com.openmausbot.android.BackendClient.BASE,
                            "serverVersion" to health?.optString("version")?.takeIf { it.isNotBlank() },
                            "harnessPhase" to status?.phase?.name,
                            "harnessPort" to status?.port,
                            "docsUrl" to "https://www.openmausbot.com",
                            "sourceUrl" to "https://github.com/milind-soni/OpenMausBot",
                            "fork" to runCatching {
                                val json = JSONObject(
                                    assets.open("moze-fork.json").bufferedReader().use { reader -> reader.readText() },
                                )
                                mapOf(
                                    "product" to json.optString("product", "Moze"),
                                    "basedOn" to json.optString("basedOn", "OpenMausBot"),
                                    "upstream" to json.optString("upstream"),
                                    "upstreamBase" to json.optString("upstreamBase"),
                                    "lastGoodTag" to json.optString("lastGoodTag"),
                                )
                            }.getOrNull(),
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("about_failed", t.message ?: "App information could not be loaded", null)
                }
            }
            "engineSetup" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) { EngineSetupBridge.perform(this@FlutterHomeActivity, call) }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("engine_setup_failed", "Provider setup failed", null)
                }
            }
            "getAiSettings" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) {
                        val fresh = call.argument<Boolean>("refresh") == true
                        val active = RemoteComputerLink.activeComputerId(this@FlutterHomeActivity)
                        val engines = runCatching { SettingsApi.engines(this@FlutterHomeActivity, fresh = fresh) }.getOrNull()
                        check(RemoteComputerLink.activeComputerId(this@FlutterHomeActivity) == active) {
                            "The workspace changed. Reload model settings."
                        }
                        val isLocalSetup = active == null
                        val default = if (isLocalSetup) SettingsApi.defaultModelSelection(this@FlutterHomeActivity) else null
                        val config = if (isLocalSetup) SettingsApi.config(this@FlutterHomeActivity) else null
                        mapOf<String, Any?>(
                            "engines" to engines.orEmpty().map { engine ->
                                val key = SettingsApi.keyEntryFor(engine.instanceId)
                                mapOf(
                                    "instanceId" to engine.instanceId,
                                    "name" to engine.displayName,
                                    "driverKind" to engine.driverKind,
                                    "cli" to engine.cli,
                                    "cliDefault" to engine.cliDefault,
                                    "cliCandidates" to engine.cliCandidates,
                                    "reason" to engine.reason,
                                    "authMethod" to engine.authMethod,
                                    "install" to engine.installCommands["linux"],
                                    "installMap" to engine.installCommands,
                                    "installServerAvailable" to engine.installServerAvailable,
                                    "npmPackage" to engine.npmPackage,
                                    "signInCommand" to engine.signInCommand,
                                    "docsUrl" to engine.docsUrl,
                                    "localSetup" to isLocalSetup,
                                    "ready" to engine.ready,
                                    "authenticated" to engine.authenticated,
                                    "hasAuth" to engine.hasAuth,
                                    "canSignOut" to engine.signOut,
                                    "keyLabel" to key?.label,
                                    "keyConfigured" to key?.let { SettingsApi.configured(config, it.section) },
                                    "effortLevels" to engine.effortLevels,
                                    "options" to engine.options.map { option ->
                                        mapOf(
                                            "id" to option.id,
                                            "label" to option.label,
                                            "contextWindow" to option.contextWindow,
                                            "effortLevels" to option.effortLevels,
                                            "variants" to option.variants.map { variant ->
                                                mapOf("id" to variant.id, "label" to variant.label)
                                            },
                                        )
                                    },
                                )
                            },
                            "enginesError" to if (engines == null) "The server did not answer /api/instances" else null,
                            "defaultInstanceId" to default?.optString("instanceId")?.takeIf { it.isNotBlank() },
                            "defaultModel" to default?.optString("model")?.takeIf { it.isNotBlank() },
                            "defaultVariant" to default?.optString("variant")?.takeIf { it.isNotBlank() },
                            "defaultEffort" to default?.optString("effort")?.takeIf { it.isNotBlank() },
                            "iuiFrequency" to if (isLocalSetup) SettingsApi.iuiFrequency(this@FlutterHomeActivity) else null,
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("ai_settings_failed", t.message ?: "AI settings could not be loaded", null)
                }
            }
            "saveAiProviderKey" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("instanceId").orEmpty()
                    val entry = requireNotNull(SettingsApi.keyEntryFor(id))
                    val value = call.argument<String>("value").orEmpty().trim()
                    require(value.isNotEmpty() && value.length <= 512)
                    val outcome = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.saveKey(this@FlutterHomeActivity, entry, value).also { saved ->
                            if (saved.ok) runCatching { SettingsApi.engines(this@FlutterHomeActivity, fresh = true) }
                        }
                    }
                    if (!outcome.ok) throw java.io.IOException("The provider key was not saved")
                    result.success(null)
                } catch (_: Exception) {
                    result.error("provider_key_failed", "The provider key was not saved", null)
                }
            }
            "clearAiProviderKey" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("instanceId").orEmpty()
                    val entry = requireNotNull(SettingsApi.keyEntryFor(id))
                    val outcome = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.clearKey(this@FlutterHomeActivity, entry).also { saved ->
                            if (saved.ok) runCatching { SettingsApi.engines(this@FlutterHomeActivity, fresh = true) }
                        }
                    }
                    if (!outcome.ok) throw java.io.IOException("The provider key was not removed")
                    result.success(null)
                } catch (_: Exception) {
                    result.error("provider_key_failed", "The provider key was not removed", null)
                }
            }
            "getProviderKeyPool" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("section").orEmpty()
                        .ifBlank { call.argument<String>("instanceId").orEmpty() }
                    val section = SettingsApi.keyEntryFor(id)?.section ?: id
                    val payload = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        val vault = SettingsApi.multiKeyVault(this@FlutterHomeActivity)
                        val providers = vault?.optJSONObject("providers")
                        val pool = if (section.isNotBlank()) providers?.optJSONObject(section) else null
                        mapOf("section" to section, "provider" to jsonValue(pool))
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("key_pool_failed", t.message ?: "Key pool could not be loaded", null)
                }
            }
            "addProviderKey" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("section").orEmpty()
                        .ifBlank { call.argument<String>("instanceId").orEmpty() }
                    val section = SettingsApi.keyEntryFor(id)?.section ?: id
                    val label = call.argument<String>("label").orEmpty().trim().ifBlank { "Key" }
                    val key = call.argument<String>("key").orEmpty().trim()
                    val baseUrl = call.argument<String>("baseUrl")?.trim()?.takeIf { it.isNotBlank() }
                    val activate = call.argument<Boolean>("activate") ?: true
                    require(section.isNotBlank() && key.isNotEmpty())
                    val r = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.addMultiKey(this@FlutterHomeActivity, section, label, key, baseUrl, activate)
                    }
                    if (!r.ok) throw java.io.IOException(r.error ?: "Key could not be added")
                    runCatching { SettingsApi.engines(this@FlutterHomeActivity, fresh = true) }
                    result.success(jsonValue(runCatching { JSONObject(r.body) }.getOrNull()))
                } catch (t: Throwable) {
                    result.error("key_pool_add_failed", t.message ?: "Key could not be added", null)
                }
            }
            "updateProviderKey" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("section").orEmpty()
                        .ifBlank { call.argument<String>("instanceId").orEmpty() }
                    val section = SettingsApi.keyEntryFor(id)?.section ?: id
                    val keyId = call.argument<String>("id").orEmpty()
                    val patch = JSONObject()
                    call.argument<String>("label")?.let { patch.put("label", it) }
                    call.argument<Boolean>("enabled")?.let { patch.put("enabled", it) }
                    call.argument<Boolean>("activate")?.let { patch.put("activate", it) }
                    require(section.isNotBlank() && keyId.isNotBlank())
                    val r = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.patchMultiKey(this@FlutterHomeActivity, section, keyId, patch)
                    }
                    if (!r.ok) throw java.io.IOException(r.error ?: "Key could not be updated")
                    runCatching { SettingsApi.engines(this@FlutterHomeActivity, fresh = true) }
                    result.success(jsonValue(runCatching { JSONObject(r.body) }.getOrNull()))
                } catch (t: Throwable) {
                    result.error("key_pool_update_failed", t.message ?: "Key could not be updated", null)
                }
            }
            "deleteProviderKey" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("section").orEmpty()
                        .ifBlank { call.argument<String>("instanceId").orEmpty() }
                    val section = SettingsApi.keyEntryFor(id)?.section ?: id
                    val keyId = call.argument<String>("id").orEmpty()
                    require(section.isNotBlank() && keyId.isNotBlank())
                    val r = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.deleteMultiKey(this@FlutterHomeActivity, section, keyId)
                    }
                    if (!r.ok) throw java.io.IOException(r.error ?: "Key could not be removed")
                    runCatching { SettingsApi.engines(this@FlutterHomeActivity, fresh = true) }
                    result.success(jsonValue(runCatching { JSONObject(r.body) }.getOrNull()))
                } catch (t: Throwable) {
                    result.error("key_pool_delete_failed", t.message ?: "Key could not be removed", null)
                }
            }
            "testProviderKey" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("section").orEmpty()
                        .ifBlank { call.argument<String>("instanceId").orEmpty() }
                    val section = SettingsApi.keyEntryFor(id)?.section ?: id
                    val keyId = call.argument<String>("id").orEmpty()
                    require(section.isNotBlank() && keyId.isNotBlank())
                    val r = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.testMultiKey(this@FlutterHomeActivity, section, keyId)
                    }
                    if (!r.ok) throw java.io.IOException(r.error ?: "Key test failed")
                    result.success(jsonValue(runCatching { JSONObject(r.body) }.getOrNull()))
                } catch (t: Throwable) {
                    result.error("key_pool_test_failed", t.message ?: "Key test failed", null)
                }
            }
            "setProviderKeyStrategy" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("section").orEmpty()
                        .ifBlank { call.argument<String>("instanceId").orEmpty() }
                    val section = SettingsApi.keyEntryFor(id)?.section ?: id
                    val strategy = call.argument<String>("strategy").orEmpty()
                    require(section.isNotBlank() && strategy.isNotBlank())
                    val r = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.setMultiKeyStrategy(this@FlutterHomeActivity, section, strategy)
                    }
                    if (!r.ok) throw java.io.IOException(r.error ?: "Strategy could not be updated")
                    result.success(jsonValue(runCatching { JSONObject(r.body) }.getOrNull()))
                } catch (t: Throwable) {
                    result.error("key_pool_strategy_failed", t.message ?: "Strategy could not be updated", null)
                }
            }
            "saveDefaultModel" -> lifecycleScope.launch {
                try {
                    val instanceId = call.argument<String>("instanceId").orEmpty()
                    val model = call.argument<String>("model").orEmpty()
                    val effort = call.argument<String>("effort")?.takeIf { it.isNotBlank() }
                    val variant = call.argument<String>("variant")?.takeIf { it.isNotBlank() }
                    val outcome = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.saveDefaultModel(this@FlutterHomeActivity, instanceId, model, effort, variant)
                    }
                    if (!outcome.ok) throw java.io.IOException(outcome.error ?: "The default model was not saved")
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("default_model_failed", t.message ?: "The default model was not saved", null)
                }
            }
            "saveIuiFrequency" -> lifecycleScope.launch {
                try {
                    val value = call.argument<String>("value").orEmpty()
                    val saved = withContext(Dispatchers.IO) {
                        requireLocalModelSettings()
                        SettingsApi.saveIuiFrequencyDurable(this@FlutterHomeActivity, value)
                    }
                    if (!saved) throw java.io.IOException("The IUI preference was not saved")
                    result.success(true)
                } catch (t: Throwable) {
                    result.error("iui_frequency_failed", t.message ?: "The IUI preference was not saved", null)
                }
            }
            "browserPaneAction" -> {
                val id = call.argument<Int>("id")
                val action = call.argument<String>("action") ?: "state"
                val value = call.argument<String>("value")
                val state = if (id == null) null else MozeBrowserPanes.apply(id, action, value)
                if (action == "load") {
                    com.openmausbot.android.VirtualScreenBridge.remember(this, value)
                }
                result.success(state?.toString())
            }
            "setVirtualScreenActive" -> {
                // Still accepted for the page URL, but the split stays enabled:
                // the agent's browser must land on the virtual screen.
                splitHost?.updateActive(true)
                splitHost?.updateUrl(call.argument<String>("url"))
                result.success(null)
            }
            "openIuiHtml" -> {
                val html = call.argument<String>("html").orEmpty()
                val title = call.argument<String>("title")?.takeIf { it.isNotBlank() } ?: "Interactive view"
                val split = call.argument<Boolean>("split") == true
                if (html.isBlank()) {
                    result.error("iui_html_empty", "This card has no HTML to render.", null)
                } else if (split) {
                    com.openmausbot.android.IuiHtmlSandbox.pushToSplit(this@FlutterHomeActivity, title, html) { ok ->
                        result.success(ok)
                    }
                } else {
                    com.openmausbot.android.IuiHtmlSandbox.show(this@FlutterHomeActivity, title, html)
                    result.success(true)
                }
            }
            // Settings -> Features: the server's feature switches.
            "getFeatures" -> lifecycleScope.launch {
                val payload = withContext(Dispatchers.IO) {
                    // Cold start can race the local server; retry briefly so the
                    // page does not say "no switches" while the server boots.
                    var config: org.json.JSONObject? = null
                    repeat(6) {
                        config = runCatching { SettingsApi.config(this@FlutterHomeActivity) }.getOrNull()
                        if (config != null) return@repeat
                        kotlinx.coroutines.delay(700)
                    }
                    val rows = ArrayList<Map<String, Any?>>()
                    if (config != null) {
                        for (topKey in listOf("freehand", "superBrain")) {
                            val section = config.optJSONObject(topKey)
                            rows.add(
                                mapOf(
                                    "key" to topKey,
                                    "title" to topKey,
                                    "subtitle" to null,
                                    "enabled" to (section?.optBoolean("enabled", false) == true),
                                ),
                            )
                        }
                    }
                    val features = config?.optJSONObject("features")
                    if (features != null) {
                        val keys = features.keys()
                        val names = ArrayList<String>()
                        while (keys.hasNext()) names.add(keys.next())
                        for (key in names.sorted()) {
                            if (key == "freehand" || key == "superBrain") continue
                            if (features.opt(key) !is Boolean) continue
                            val titleId = resources.getIdentifier(
                                "settings_features_$key", "string", packageName)
                            val lineId = resources.getIdentifier(
                                "settings_features_${key}_line", "string", packageName)
                            rows.add(
                                mapOf(
                                    "key" to key,
                                    "title" to if (titleId != 0) getString(titleId) else key,
                                    "subtitle" to if (lineId != 0) getString(lineId) else null,
                                    "enabled" to features.optBoolean(key),
                                ),
                            )
                        }
                    }
                    val brain = config?.optJSONObject("superBrain")
                    mapOf(
                        "features" to rows,
                        "superBrain" to mapOf(
                            "enabled" to (brain?.optBoolean("enabled", false) == true),
                            "triggerMode" to (brain?.optString("triggerMode")?.takeIf { it.isNotBlank() } ?: "on_stuck"),
                            "openingReply" to (brain?.optBoolean("openingReply", false) == true),
                        ),
                    )
                }
                result.success(payload)
            }
            "saveFeature" -> lifecycleScope.launch {
                val key = call.argument<String>("key")
                val enabled = call.argument<Boolean>("enabled") ?: false
                if (key.isNullOrBlank()) {
                    result.success(mapOf("ok" to false, "error" to "missing key"))
                } else {
                    val reply = withContext(Dispatchers.IO) {
                        val patch = when (key) {
                            "freehand", "superBrain" -> org.json.JSONObject().put(
                                key, org.json.JSONObject().put("enabled", enabled))
                            else -> org.json.JSONObject().put(
                                "features", org.json.JSONObject().put(key, enabled))
                        }
                        val r = SettingsApi.patchConfig(this@FlutterHomeActivity, patch)
                        mapOf("ok" to r.ok, "error" to r.error)
                    }
                    result.success(reply)
                }
            }
            "saveSuperBrainSettings" -> lifecycleScope.launch {
                val patch = org.json.JSONObject()
                call.argument<Boolean>("enabled")?.let { patch.put("enabled", it) }
                call.argument<String>("triggerMode")?.takeIf { it.isNotBlank() }?.let { patch.put("triggerMode", it) }
                call.argument<Boolean>("openingReply")?.let { patch.put("openingReply", it) }
                if (patch.length() == 0) {
                    result.success(mapOf("ok" to false, "error" to "nothing to save"))
                } else {
                    val reply = withContext(Dispatchers.IO) {
                        val r = SettingsApi.patchConfig(this@FlutterHomeActivity,
                            org.json.JSONObject().put("superBrain", patch))
                        mapOf("ok" to r.ok, "error" to r.error)
                    }
                    result.success(reply)
                }
            }
            "connectedAppsAction" -> lifecycleScope.launch {
                val answer = withContext(Dispatchers.IO) {
                    runCatching {
                        MozeConnectedApps.execute(this@FlutterHomeActivity,
                            call.argument<String>("operation") ?: "", call.argument<String>("arguments") ?: "{}")
                    }.getOrElse { MozeConnectedApps.Answer("""{"ok":false,"code":"unavailable"}""") }
                }
                val opened = answer.external?.let { url -> runCatching {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
                }.isSuccess }
                val payload = JSONObject(answer.raw)
                if (opened != null) payload.put("opened", opened)
                result.success(payload.toString())
            }
            // Settings -> Advanced: advanced mode plus server facts.
            "getAdvancedSettings" -> lifecycleScope.launch {
                val advanced = getSharedPreferences("omb_ui", MODE_PRIVATE)
                    .getBoolean("settings_advanced", false)
                val info = withContext(Dispatchers.IO) {
                    val workspace = runCatching { com.openmausbot.android.WorkspaceStore(this@FlutterHomeActivity).active().dir.absolutePath }.getOrNull()
                    var health: org.json.JSONObject? = null
                    repeat(6) {
                        health = runCatching { SettingsApi.health(this@FlutterHomeActivity) }.getOrNull()
                        if (health != null) return@repeat
                        kotlinx.coroutines.delay(700)
                    }
                    val config = runCatching { SettingsApi.config(this@FlutterHomeActivity) }.getOrNull()
                    val contextEngine = config?.optJSONObject("contextEngine")
                    mapOf(
                        "workspace" to workspace,
                        "version" to health?.optString("version"),
                        "pid" to health?.optInt("pid", -1),
                        "port" to com.openmausbot.android.BackendClient.PORT,
                        "contextEngine" to mapOf(
                            "promptMode" to (contextEngine?.optString("promptMode")?.takeIf { it.isNotBlank() } ?: "balanced"),
                            "intentToolGating" to (contextEngine?.optBoolean("intentToolGating", true) ?: true),
                        ),
                    )
                }
                result.success(mapOf("advanced" to advanced) + info)
            }
            "setAdvancedMode" -> {
                val enabled = call.argument<Boolean>("enabled") == true
                getSharedPreferences("omb_ui", MODE_PRIVATE).edit()
                    .putBoolean("settings_advanced", enabled).apply()
                lifecycleScope.launch(Dispatchers.IO) {
                    runCatching { SettingsApi.reportWindowPrefs(this@FlutterHomeActivity, "appearance.advanced", enabled) }
                }
                result.success(mapOf("ok" to true, "advanced" to enabled))
            }
            "saveContextEngine" -> lifecycleScope.launch {
                val patch = org.json.JSONObject()
                call.argument<String>("promptMode")?.takeIf { it.isNotBlank() }?.let { patch.put("promptMode", it) }
                call.argument<Boolean>("intentToolGating")?.let { patch.put("intentToolGating", it) }
                if (patch.length() == 0) {
                    result.success(mapOf("ok" to false, "error" to "nothing to save"))
                } else {
                    val reply = withContext(Dispatchers.IO) {
                        val r = SettingsApi.patchConfig(this@FlutterHomeActivity,
                            org.json.JSONObject().put("contextEngine", patch))
                        mapOf("ok" to r.ok, "error" to r.error)
                    }
                    result.success(reply)
                }
            }
            "getDeviceSnapshot" -> lifecycleScope.launch {
                try {
                    val snapshot = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.init(this@FlutterHomeActivity)
                        val engines = runCatching { SettingsApi.engines(this@FlutterHomeActivity) }.getOrNull()
                        val health = runCatching { SettingsApi.health(this@FlutterHomeActivity) }.getOrNull()
                        com.openmausbot.android.SettingsData.sessions.refresh(force = true)
                        val sessions = runCatching {
                            withTimeout(10_000L) {
                                com.openmausbot.android.SettingsData.sessions.state.first { !it.loading }
                            }.data
                        }.getOrNull()
                        mapOf<String, Any?>(
                            "manufacturer" to android.os.Build.MANUFACTURER,
                            "model" to android.os.Build.MODEL,
                            "android" to android.os.Build.VERSION.RELEASE,
                            "sdk" to android.os.Build.VERSION.SDK_INT,
                            "workspace" to runCatching {
                                com.openmausbot.android.WorkspaceStore(this@FlutterHomeActivity).active().name
                            }.getOrNull(),
                            "address" to com.openmausbot.android.BackendClient.BASE,
                            "version" to health?.optString("version")?.takeIf { it.isNotBlank() },
                            "ports" to mapOf(
                                "server" to com.openmausbot.android.BackendClient.PORT,
                                "harness" to (com.openmausbot.android.HarnessStatusStore.read(this@FlutterHomeActivity)?.port
                                    ?: com.openmausbot.android.BackendClient.PORT),
                                "deviceBridge" to deviceBridgePort(),
                                "webBridge" to webBridgePort(),
                            ),
                            "engines" to engines.orEmpty().map { engine ->
                                mapOf(
                                    "instanceId" to engine.instanceId,
                                    "name" to engine.displayName,
                                    "state" to engine.state,
                                    "ready" to engine.ready,
                                    "reason" to engine.reason,
                                    "models" to engine.options.size,
                                )
                            },
                            "enginesError" to if (engines == null) "The server did not answer /api/instances" else null,
                            "sessions" to sessions?.rows.orEmpty().map { row ->
                                mapOf(
                                    "id" to row.id,
                                    "label" to row.label,
                                    "source" to row.source,
                                    "createdAt" to row.createdAt,
                                    "lastSeenAt" to row.lastSeenAt,
                                    "scopes" to row.scopes,
                                    "current" to row.current,
                                )
                            },
                        )
                    }
                    result.success(snapshot)
                } catch (t: Throwable) {
                    result.error("device_snapshot_failed", t.message ?: "Device info could not be loaded", null)
                }
            }
            "getPairingOffers" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.init(this@FlutterHomeActivity)
                        com.openmausbot.android.SettingsData.pairing.refresh(force = true)
                        val resource = runCatching {
                            withTimeout(15_000L) {
                                com.openmausbot.android.SettingsData.pairing.state.first { !it.loading }
                            }
                        }.getOrNull()
                        val host = runCatching {
                            val uri = java.net.URI(com.openmausbot.android.BackendClient.BASE)
                            "${uri.host}:${com.openmausbot.android.BackendClient.PORT}"
                        }.getOrDefault(com.openmausbot.android.BackendClient.BASE)
                        mapOf<String, Any?>(
                            "host" to host,
                            "offers" to resource?.data?.offers.orEmpty().map { offer ->
                                pairingOfferMap(offer)
                            },
                            "error" to resource?.error,
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("pairing_load_failed", t.message ?: "Pairing codes could not be loaded", null)
                }
            }
            "createPairingOffer" -> lifecycleScope.launch {
                try {
                    val scopes = if (call.argument<String>("scope") == "chat") listOf("client") else listOf("admin", "client")
                    val offer = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.createPairing(this@FlutterHomeActivity, scopes)
                    }
                    com.openmausbot.android.SettingsData.pairing.refresh(force = true)
                    result.success(pairingOfferMap(offer))
                } catch (t: Throwable) {
                    result.error("pairing_create_failed", t.message ?: "The pairing code could not be created", null)
                }
            }
            "cancelPairingOffer" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("id").orEmpty()
                    val outcome = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.cancelPairing(this@FlutterHomeActivity, id)
                    }
                    if (!outcome.ok) throw java.io.IOException(outcome.error ?: "The pairing code was not cancelled")
                    com.openmausbot.android.SettingsData.pairing.refresh(force = true)
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("pairing_cancel_failed", t.message ?: "The pairing code was not cancelled", null)
                }
            }
            "reconnectBackend" -> lifecycleScope.launch {
                try {
                    val payload = withContext(Dispatchers.IO) {
                        val token = com.openmausbot.android.BackendClient.ensureToken(this@FlutterHomeActivity, force = true)
                        val health = com.openmausbot.android.SettingsApi.health(this@FlutterHomeActivity)
                        mapOf<String, Any?>(
                            "ok" to token.isNotBlank(),
                            "version" to health?.optString("version")?.takeIf { it.isNotBlank() },
                            "pid" to health?.optInt("pid", -1),
                        )
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("reconnect_failed", t.message ?: "The connection could not be renewed", null)
                }
            }
            "revokeDeviceSession" -> lifecycleScope.launch {
                try {
                    val id = call.argument<String>("id").orEmpty()
                    val outcome = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SettingsData.revokeSession(this@FlutterHomeActivity, id)
                    }
                    if (!outcome.ok) throw java.io.IOException(outcome.error ?: "The device was not revoked")
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("revoke_failed", t.message ?: "The device was not revoked", null)
                }
            }
            "getChatAppDocument" -> lifecycleScope.launch {
                try {
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val messageId = call.argument<String>("messageId").orEmpty()
                    val rev = call.argument<Int>("rev")
                    val payload = withContext(Dispatchers.IO) {
                        val api = ChatApi(this@FlutterHomeActivity)
                        val doc = api.appDocument(threadId, messageId, rev)
                        jsonValue(doc)
                    }
                    result.success(payload)
                } catch (t: Throwable) {
                    result.error("app_document_failed", t.message ?: "This page could not be loaded", null)
                }
            }
            // Workbench controls always name the specific run or guarded branch.
            // In particular, never fall back to stopChat with a missing turn id.
            "mozeStopRun", "mozeContinueRun" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val id = Regex("[A-Za-z0-9_-]{1,160}")
                    require(id.matches(botId) && id.matches(threadId))
                    val body = JSONObject().put("threadId", threadId)
                    val endpoint = if (call.method == "mozeStopRun") {
                        val turn = call.argument<String>("turnId").orEmpty()
                        require(turn.isNotBlank() && turn.length <= 200)
                        body.put("turnId", turn)
                        "interrupt"
                    } else {
                        val mode = call.argument<String>("expectedApprovalMode").orEmpty()
                        val leaf = call.argument<String>("expectedActiveLeafId").orEmpty()
                        val receipt = call.argument<String>("sendId").orEmpty()
                        val text = call.argument<String>("text").orEmpty().trim()
                        require(mode == "ask" || mode == "full")
                        require(id.matches(leaf) && Regex("moze_[a-f0-9]{64}").matches(receipt))
                        require(text.isNotEmpty() && text.length <= 2000)
                        body.put("text", text).put("sendId", receipt)
                            .put("expectedActiveLeafId", leaf).put("expectedApprovalMode", mode)
                        "messages/guarded"
                    }
                    val response = withContext(Dispatchers.IO) {
                        val r = SettingsApi.call(this@FlutterHomeActivity, "POST", "/api/bots/$botId/$endpoint", body.toString())
                        if (!r.ok) throw java.io.IOException(r.error ?: "Refresh this task and try again")
                        JSONObject(r.body)
                    }
                    result.success(response.optBoolean("ok") && response.optString("outcome") != "already-stopped")
                } catch (e: Exception) {
                    result.error("workbench_run", e.message, null)
                }
            }
            "mozeWorkbench" -> lifecycleScope.launch {
                try {
                    val input = JSONObject(call.arguments as Map<*, *>)
                    val payload = withContext(Dispatchers.IO) {
                        val r = SettingsApi.call(this@FlutterHomeActivity, "POST", "/api/moze/workbench", input.toString())
                        if (!r.ok) throw java.io.IOException(r.error ?: "Workspace request failed")
                        jsonValue(JSONObject(r.body))
                    }
                    result.success(payload)
                } catch (e: Exception) {
                    result.error("workbench", e.message, null)
                }
            }
            "getSurfaceSnapshot" -> {
                val surface = call.argument<String>("surface").orEmpty()
                lifecycleScope.launch {
                    try {
                        val expected = scopedWorkspaceState()
                        requireWorkspace(expected)
                        AppState.refreshAll(force = true)
                        SurfacesState.refreshEverything(force = true)
                        val snapshot = withContext(Dispatchers.IO) {
                            awaitSurfaceSnapshot(surface, call.argument<String>("range"), waitFresh = true)
                        }
                        requireWorkspace(expected)
                        result.success(snapshot + mapOf("activeWorkspace" to expected))
                    } catch (_: Throwable) {
                        result.error("surface_unavailable", "This page could not be loaded for the selected workspace.", null)
                    }
                }
            }
            "saveUsageBudget" -> lifecycleScope.launch {
                try {
                    val amount = call.argument<Double>("monthlyUsd")
                        ?: call.argument<Int>("monthlyUsd")?.toDouble()
                        ?: throw IllegalArgumentException("A monthly amount is required")
                    val warnAt = call.argument<Int>("warnAtPercent") ?: 80
                    val saved = withContext(Dispatchers.IO) {
                        com.openmausbot.android.SurfacesApi.saveBudgetConfig(this@FlutterHomeActivity, amount, warnAt)
                    }
                    if (saved.ok) result.success(true)
                    else result.error("budget_save_failed", saved.error ?: "Budget could not be saved", null)
                } catch (t: Throwable) {
                    result.error("budget_save_failed", t.message ?: "Budget could not be saved", null)
                }
            }
            "setRoutineEnabled" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val enabled = call.argument<Boolean>("enabled") ?: false
                val changed = withContext(Dispatchers.IO) { SurfacesApi.setRoutineEnabled(this@FlutterHomeActivity, id, enabled) }
                if (!changed.ok) result.error("routine_update_failed", changed.error ?: "Routine could not be updated", null)
                else {
                    withContext(Dispatchers.IO) {
                        awaitFreshResource(SurfacesState.routinesFlow) { SurfacesState.refreshRoutines(force = true) }
                    }
                    result.success(null)
                }
            }
            "saveRoutine" -> lifecycleScope.launch {
                val id = call.argument<String>("id")
                @Suppress("UNCHECKED_CAST")
                val payloadMap = call.argument<Map<String, Any?>>("payload") ?: emptyMap<String, Any?>()
                val payload = org.json.JSONObject(payloadMap)
                val saved = withContext(Dispatchers.IO) { SurfacesApi.run { if (id.isNullOrBlank()) createRoutine(this@FlutterHomeActivity, payload) else updateRoutine(this@FlutterHomeActivity, id, payload) } }
                if (!saved.ok) result.error("routine_save_failed", saved.error ?: "Routine could not be saved", null)
                else {
                    withContext(Dispatchers.IO) {
                        awaitFreshResource(SurfacesState.routinesFlow) { SurfacesState.refreshRoutines(force = true) }
                    }
                    result.success(null)
                }
            }
            "runRoutine" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val started = withContext(Dispatchers.IO) { SurfacesApi.runRoutine(this@FlutterHomeActivity, id) }
                if (!started.ok) result.error("routine_run_failed", started.error ?: "Routine could not be started", null)
                else result.success(null)
            }
            "cancelRoutineRun" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val cancelled = withContext(Dispatchers.IO) {
                    SurfacesApi.cancelRoutineRun(this@FlutterHomeActivity, id)
                }
                if (!cancelled.ok) {
                    result.error("routine_cancel_failed", cancelled.error ?: "Task could not be stopped", null)
                } else {
                    withContext(Dispatchers.IO) {
                        awaitFreshResource(SurfacesState.routinesFlow) {
                            SurfacesState.refreshRoutines(force = true)
                        }
                    }
                    result.success(null)
                }
            }
            "getWebhooks" -> lifecycleScope.launch {
                try {
                    val value = withContext(Dispatchers.IO) {
                        SurfacesApi.webhooks(this@FlutterHomeActivity)
                    }
                    result.success(jsonValue(value))
                } catch (t: Throwable) {
                    result.error("webhooks_load_failed", t.message ?: "Webhook triggers could not be loaded", null)
                }
            }
            "createWebhook", "updateWebhook", "testWebhook" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                @Suppress("UNCHECKED_CAST")
                val values = call.argument<Map<String, Any?>>("payload") ?: emptyMap()
                val payload = org.json.JSONObject(values)
                val response = withContext(Dispatchers.IO) {
                    when (call.method) {
                        "createWebhook" -> SurfacesApi.createWebhook(this@FlutterHomeActivity, payload)
                        "updateWebhook" -> SurfacesApi.updateWebhook(this@FlutterHomeActivity, id, payload)
                        else -> SurfacesApi.testWebhook(this@FlutterHomeActivity, id, payload)
                    }
                }
                if (!response.ok) {
                    result.error("webhook_action_failed", response.error ?: "Webhook trigger could not be updated", null)
                } else {
                    result.success(response.body?.let(::jsonValue))
                }
            }
            "getWebhookAddress", "deleteWebhook" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val response = withContext(Dispatchers.IO) {
                    if (call.method == "getWebhookAddress") {
                        SurfacesApi.webhookAddress(this@FlutterHomeActivity, id)
                    } else {
                        SurfacesApi.deleteWebhook(this@FlutterHomeActivity, id)
                    }
                }
                if (!response.ok) {
                    result.error("webhook_action_failed", response.error ?: "Webhook trigger could not be updated", null)
                } else {
                    result.success(response.body?.let(::jsonValue))
                }
            }
            "markInboxRowRead" -> lifecycleScope.launch {
                val id = call.argument<String>("id").orEmpty()
                val marked = SurfacesActions.markInboxRowRead(this@FlutterHomeActivity, id)
                if (!marked) result.error("inbox_update_failed", "Message could not be marked read", null)
                else {
                    withContext(Dispatchers.IO) {
                        awaitFreshResource(SurfacesState.inboxFlow) { SurfacesState.refreshInbox(force = true) }
                    }
                    result.success(null)
                }
            }
            "markAllInboxRead" -> lifecycleScope.launch {
                withContext(Dispatchers.IO) { SurfacesApi.markAllInboxRead(this@FlutterHomeActivity) }
                withContext(Dispatchers.IO) {
                    awaitFreshResource(SurfacesState.inboxFlow) { SurfacesState.refreshInbox(force = true) }
                }
                result.success(null)
            }
            "createBot" -> {
                val name = call.argument<String>("name")?.trim().orEmpty()
                if (name.isBlank()) {
                    result.error("invalid_name", "Enter a name for the bot", null)
                } else lifecycleScope.launch {
                    val created = withContext(Dispatchers.IO) { NewBotApi.create(this@FlutterHomeActivity, name) }
                    if (created == null) result.error("create_failed", "Bot could not be created", null)
                    else {
                        withContext(Dispatchers.IO) {
                            awaitFreshResource(AppState.botsFlow) { AppState.refreshBots(force = true) }
                        }
                        result.success(created.id)
                    }
                }
            }
            "openChat" -> {
                val botId = call.argument<String>("botId").orEmpty()
                val threadId = call.argument<String>("threadId")
                val skin = if (ShellAppearance.resolve(this).dark) "midnight" else "daylight"
                if (!NativeChatEntry.open(this, botId, threadId, skin)) {
                    WebFallbackRoute.openThread(this, botId, threadId)
                }
                result.success(null)
            }
            "rememberLocalPhoneReadingAnchor" -> {
                val saved = runCatching {
                    phoneRelayEpoch() // local, foreground, stable workspace only
                    check(RemoteComputerLink.activeComputerId(this) == null)
                    MozePhoneRelayDomains.saveAnchor(this,
                        call.argument<String>("botId").orEmpty(),
                        call.argument<String>("threadId").orEmpty(),
                        call.argument<String>("messageId").orEmpty())
                }.isSuccess
                result.success(saved)
            }
            "getChatSnapshot" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val groupId = call.argument<String>("groupId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val waitMs = (call.argument<Number>("waitForServiceMs")?.toLong() ?: 0L)
                        .coerceIn(0L, 30_000L)
                    result.success(withContext(Dispatchers.IO) {
                        awaitHarnessReadyForChat(waitMs)
                        chatSnapshot(botId, groupId, threadId)
                    })
                } catch (t: com.openmausbot.android.feature.chat.ChatApiException) {
                    // 509: keep transient readiness/transport failures distinct
                    // from a missing or revoked conversation so Dart can retry
                    // only what can recover and explain terminal failures.
                    val code = when (t.status) {
                        404 -> "message_not_found"
                        401, 403 -> "chat_access_revoked"
                        408, 425, 429, 500, 502, 503, 504 -> "chat_not_ready"
                        else -> "chat_load_failed"
                    }
                    result.error(code, t.message ?: "Chat could not be loaded", null)
                } catch (t: java.net.SocketTimeoutException) {
                    result.error("chat_timeout", t.message ?: "Chat request timed out", null)
                } catch (t: java.io.IOException) {
                    result.error("chat_not_ready", t.message ?: "Local service is not ready", null)
                } catch (t: Throwable) {
                    result.error("chat_load_failed", t.message ?: "Chat could not be loaded", null)
                }
            }
            "loadChatMessages" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val groupId = call.argument<String>("groupId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    require(threadId.isNotBlank()) { "Missing conversation" }
                    val limit = (call.argument<Number>("limit")?.toInt() ?: 80).coerceIn(1, 200)
                    val before = call.argument<String>("before")?.takeIf { it.isNotBlank() }
                    val around = call.argument<String>("around")?.takeIf { it.isNotBlank() }
                    val snap = withContext(Dispatchers.IO) {
                        chatSnapshot(botId, groupId, threadId, before = before, around = around, limit = limit)
                    }
                    result.success(mapOf(
                        "messages" to snap["messages"],
                        "hasMore" to (snap["hasMore"] == true),
                        "activeLeafId" to snap["activeLeafId"],
                        "threadId" to snap["threadId"],
                    ))
                } catch (t: com.openmausbot.android.feature.chat.ChatApiException) {
                    val code = when (t.status) {
                        404 -> "message_not_found"
                        401, 403 -> "chat_access_revoked"
                        else -> "chat_load_failed"
                    }
                    result.error(code, t.message ?: "Chat could not be loaded", null)
                } catch (t: Throwable) {
                    result.error("chat_load_failed", t.message ?: "Chat could not be loaded", null)
                }
            }
            "verifyChatSend" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: error("Missing chat arguments")
                    val verified = withContext(Dispatchers.IO) {
                        ChatApi(this@FlutterHomeActivity).verifySendStatus(args)
                    }
                    result.success(verified)
                } catch (_: Throwable) {
                    // Never turn a transport problem into permission to resend.
                    result.success(mapOf("ok" to false))
                }
            }
            "checkChatAttachments" -> lifecycleScope.launch {
                try {
                    val workspace = call.argument<String>("draftWorkspace") ?: "local"
                    val attachments = call.argument<List<Map<String, Any?>>>("attachments") ?: emptyList()
                    val checked = withContext(Dispatchers.IO) {
                        val api = ChatApi(this@FlutterHomeActivity, expectedChatWorkspace = workspace)
                        attachments.mapNotNull { row ->
                            val id = row["id"] as? String
                            if (id.isNullOrBlank() || id.length > 120) return@mapNotNull null
                            val path = (row["path"] as? String).orEmpty().trim()
                            val state = if (path.isEmpty()) "missing" else api.probeAttachment(path)
                            mapOf("id" to id, "state" to state)
                        }
                    }
                    result.success(checked)
                } catch (_: Throwable) {
                    result.error("attachment_check_failed", "Attachments could not be checked", null)
                }
            }
            "recoverChatAnswer" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: error("Missing arguments")
                    result.success(withContext(Dispatchers.IO) {
                        ChatApi(this@FlutterHomeActivity).recoverAnswer(args)
                    })
                } catch (_: Throwable) {
                    result.success(mapOf("ok" to false, "unsupported" to true, "code" to "answer_recovery_unavailable"))
                }
            }
            "continueChatAnswer" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: error("Missing arguments")
                    result.success(withContext(Dispatchers.IO) {
                        ChatApi(this@FlutterHomeActivity).continueAnswer(args)
                    })
                } catch (_: Throwable) {
                    // A transport failure is never permission to continue again.
                    result.success(mapOf("ok" to false, "code" to "continue_unconfirmed"))
                }
            }
            "verifyHandoffTransfer", "openHandoffFile", "locateHandoffFile" -> {
                // Handoff transfer actions live in their own bridge. Resolve it
                // without a hard compile dependency; a missing bridge answers
                // honestly as unsupported instead of pretending success.
                val handled = runCatching {
                    val type = Class.forName("com.openmausbot.android.feature.flutter.HandoffTransferBridge")
                    val method = type.getMethod(
                        "handle",
                        FlutterHomeActivity::class.java,
                        MethodCall::class.java,
                        MethodChannel.Result::class.java,
                    )
                    val receiver = runCatching { type.getField("INSTANCE").get(null) }.getOrNull()
                    (method.invoke(receiver, this@FlutterHomeActivity, call, result) as? Boolean) == true
                }.getOrDefault(false)
                if (!handled) {
                    result.success(mapOf("ok" to false, "status" to "unsupported", "code" to "${call.method}_unavailable"))
                }
            }
            "createChatThread" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val groupId = call.argument<String>("groupId").orEmpty()
                    val incognitoMap = call.argument<Map<*, *>>("incognito")
                    val incognitoJson = incognitoMap?.let { map ->
                        org.json.JSONObject().apply {
                            map.forEach { (k, v) -> if (k is String && v != null) put(k, v) }
                        }
                    }
                    val api = ChatApi(this@FlutterHomeActivity)
                    val created = withContext(Dispatchers.IO) {
                        if (groupId.isNotBlank()) api.newGroupThread(groupId)
                        else api.newThread(botId, incognitoJson)
                    }
                    val id = created.optJSONObject("task")?.optString("threadId").orEmpty()
                    if (id.isBlank()) result.error("chat_create_failed", "A new conversation was not returned", null) else result.success(id)
                } catch (t: Throwable) { result.error("chat_create_failed", t.message ?: "Conversation could not be created", null) }
            }
            "getChatModels" -> lifecycleScope.launch {
                try {
                    val catalog = withContext(Dispatchers.IO) { ChatApi(this@FlutterHomeActivity).modelCatalog() }
                    result.success(catalog.options.map { option -> mapOf(
                        "driverKind" to option.driverKind, "instanceId" to option.instanceId, "instanceLabel" to option.instanceLabel,
                        "modelId" to option.modelId, "modelLabel" to option.modelLabel,
                        "effortLevels" to option.effortLevels,
                        "variants" to option.variants.map { variant -> mapOf("id" to variant.id, "label" to variant.label) },
                    ) })
                } catch (t: Throwable) { result.error("models_load_failed", t.message ?: "Models could not be loaded", null) }
            }
            "setChatFusion" -> lifecycleScope.launch {
                try {
                    val input = org.json.JSONObject(call.argument<Map<String, Any>>("fusion")!!)
                    val bot = call.argument<String>("botId").orEmpty()
                    val thread = call.argument<String>("threadId").orEmpty()
                    withContext(Dispatchers.IO) {
                        ChatApi(this@FlutterHomeActivity).patchThread(bot, thread, org.json.JSONObject().put("fusion", input))
                    }
                    AppState.refreshBots(force = true)
                    result.success(null)
                } catch (t: Throwable) { result.error("fusion_update_failed", t.message, null) }
            }
            "setChatModel" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val selection = org.json.JSONObject()
                        .put("instanceId", call.argument<String>("instanceId").orEmpty())
                        .put("model", call.argument<String>("model").orEmpty())
                    call.argument<String>("variant")?.takeIf { it.isNotBlank() }?.let { selection.put("variant", it) }
                    call.argument<String>("effort")?.takeIf { it.isNotBlank() }?.let { selection.put("effort", it) }
                    withContext(Dispatchers.IO) {
                        ChatApi(this@FlutterHomeActivity).patchThread(
                            botId, threadId, org.json.JSONObject().put("modelSelection", selection))
                    }
                    AppState.refreshBots(force = true)
                    result.success(null)
                } catch (t: Throwable) { result.error("model_update_failed", t.message ?: "The model could not be changed", null) }
            }
            "chatThreadAction" -> lifecycleScope.launch {
                try {
                    val api = ChatApi(this@FlutterHomeActivity)
                    val action = call.argument<String>("action").orEmpty()
                    val botId = call.argument<String>("botId").orEmpty()
                    val groupId = call.argument<String>("groupId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val value = withContext(Dispatchers.IO) {
                        when (action) {
                            "rename" -> {
                                val patch = org.json.JSONObject().put("title", call.argument<String>("title").orEmpty())
                                if (groupId.isNotBlank()) api.patchGroupThread(groupId, threadId, patch)
                                else api.patchThread(botId, threadId, patch)
                                null
                            }
                            "pin" -> {
                                val patch = org.json.JSONObject().put("pinned", call.argument<Boolean>("pinned") ?: true)
                                if (groupId.isNotBlank()) api.patchGroupThread(groupId, threadId, patch)
                                else api.patchThread(botId, threadId, patch)
                                null
                            }
                            "archive", "unarchive" -> {
                                val patch = org.json.JSONObject().put(
                                    "archivedAt",
                                    if (action == "archive") System.currentTimeMillis() else org.json.JSONObject.NULL,
                                )
                                if (groupId.isNotBlank()) api.patchGroupThread(groupId, threadId, patch)
                                else api.patchThread(botId, threadId, patch)
                                null
                            }
                            "incognito" -> {
                                val raw = call.argument<Any?>("incognito")
                                val valueJson: Any = when (raw) {
                                    null -> org.json.JSONObject.NULL
                                    is Boolean -> raw
                                    is Map<*, *> -> org.json.JSONObject().apply {
                                        raw.forEach { (k, v) -> if (k is String && v != null) put(k, v) }
                                    }
                                    else -> throw IllegalArgumentException("Invalid incognito setting")
                                }
                                val patch = org.json.JSONObject().put("incognito", valueJson)
                                val res = api.patchThread(botId, threadId, patch)
                                val taskObj = res.optJSONObject("task")
                                val incObj = taskObj?.optJSONObject("incognito")
                                mapOf(
                                    "threadId" to threadId,
                                    "incognito" to incObj?.let { inc ->
                                        buildMap<String, Any?> {
                                            if (inc.has("startedAt")) put("startedAt", inc.optLong("startedAt"))
                                            if (inc.has("ttlMs")) put("ttlMs", inc.optLong("ttlMs"))
                                            if (inc.has("expiresAt")) put("expiresAt", inc.optLong("expiresAt"))
                                            if (inc.has("localOnly")) put("localOnly", inc.optBoolean("localOnly"))
                                        }
                                    },
                                )
                            }
                            "fork" -> {
                                val messageId = call.argument<String>("messageId")?.takeIf { it.isNotBlank() }
                                val branchLeafId = call.argument<String>("branchLeafId")?.takeIf { it.isNotBlank() }
                                val forkTitle = call.argument<String>("title")?.takeIf { it.isNotBlank() }
                                val clientRequestId = call.argument<String>("clientRequestId")?.takeIf { it.isNotBlank() }
                                val forked = try {
                                    if (groupId.isNotBlank()) {
                                        api.forkGroup(groupId, threadId, messageId = messageId, title = forkTitle, clientRequestId = clientRequestId)
                                    } else {
                                        api.fork(botId, threadId, latest = messageId == null, messageId = messageId, branchLeafId = branchLeafId, title = forkTitle, clientRequestId = clientRequestId)
                                    }
                                } catch (e: ChatApiException) {
                                    val bodyErr = runCatching { org.json.JSONObject(e.body.orEmpty()) }.getOrNull()
                                    val errCode = bodyErr?.optString("code").orEmpty()
                                    if (messageId != null && (e.status == 405 || e.status == 501 ||
                                            (e.status == 400 && errCode.isEmpty()))) {
                                        throw BridgeFailure("fork_message_unsupported", "This host does not support branching from a specific message.")
                                    }
                                    if (errCode.isNotEmpty()) {
                                        throw BridgeFailure(errCode, e.message ?: "Could not create branch")
                                    }
                                    throw e
                                }
                                mapOf(
                                    "threadId" to forked.optJSONObject("task")?.optString("threadId"),
                                    "deduplicated" to forked.optBoolean("deduplicated", false),
                                )
                            }
                            "delete" -> {
                                if (groupId.isNotBlank()) api.deleteGroupThread(groupId, threadId)
                                else api.deleteThread(botId, threadId)
                                null
                            }
                            "compact" -> { api.compact(botId, threadId); null }
                            "start-fresh" -> { api.startFresh(botId, threadId); null }
                            "export" -> api.exportThread(threadId).also { markdown ->
                                if (markdown.isBlank()) throw java.io.IOException("The transcript was empty")
                            }
                            else -> throw IllegalArgumentException("Unknown conversation action")
                        }
                    }
                    if (action == "export") {
                        com.openmausbot.android.feature.chat.ChatFiles.shareMarkdown(
                            this@FlutterHomeActivity,
                            call.argument<String>("title").orEmpty().ifBlank { "Conversation" },
                            value as String,
                        )
                    }
                    AppState.refreshBots(force = true)
                    if (action == "fork" && value is Map<*, *>) {
                        result.success(mapOf(
                            "threadId" to (value["threadId"] as? String),
                            "deduplicated" to (value["deduplicated"] == true),
                            "deleted" to false,
                        ))
                    } else if (action == "incognito" && value is Map<*, *>) {
                        result.success(mapOf(
                            "threadId" to (value["threadId"] as? String),
                            "incognito" to value["incognito"],
                            "deleted" to false,
                        ))
                    } else {
                        result.success(mapOf("threadId" to (value as? String), "deleted" to (action == "delete")))
                    }
                } catch (t: Throwable) { result.failWith(t, "chat_action_failed", "Conversation action failed") }
            }
            "sendChatMessage" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: error("Missing chat arguments")
                    val sent = withContext(Dispatchers.IO) {
                        if (args.containsKey("outboxScope")) MozeOutbox.verifySend(this@FlutterHomeActivity, args)
                        ChatApi(this@FlutterHomeActivity).sendFlutterChat(args, steerQueued = false)
                    }
                    result.success(sent)
                } catch (_: Throwable) {
                    result.error("chat_send_failed", "Message delivery could not be confirmed", null)
                }
            }
            "steerQueuedChatMessage" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: error("Missing chat arguments")
                    val sent = withContext(Dispatchers.IO) {
                        ChatApi(this@FlutterHomeActivity).sendFlutterChat(args, steerQueued = true)
                    }
                    result.success(sent)
                } catch (_: Throwable) {
                    result.error("chat_send_failed", "Message delivery could not be confirmed", null)
                }
            }
            "stopChat" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val groupId = call.argument<String>("groupId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    withContext(Dispatchers.IO) {
                        val api = ChatApi(this@FlutterHomeActivity)
                        if (groupId.isNotBlank()) api.interruptGroup(groupId, threadId) else api.interrupt(botId, threadId, null)
                    }
                    result.success(null)
                } catch (t: Throwable) { result.error("chat_stop_failed", t.message ?: "Turn could not be stopped", null) }
            }
            "setShowToolCalls" -> lifecycleScope.launch {
                val enabled = call.argument<Boolean>("enabled") ?: false
                val patch = org.json.JSONObject().put("features", org.json.JSONObject().put("showToolCalls", enabled))
                val saved = withContext(Dispatchers.IO) { com.openmausbot.android.SettingsApi.patchConfig(this@FlutterHomeActivity, patch) }
                if (!saved.ok) result.error("setting_save_failed", saved.error ?: "Could not save chat display setting", null)
                else result.success(enabled)
            }
            "respondChatCard" -> lifecycleScope.launch {
                try {
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val requestId = call.argument<String>("requestId").orEmpty()
                    val behavior = call.argument<String>("behavior").orEmpty()
                    val botId = call.argument<String>("botId").orEmpty()
                    val allowKey = call.argument<String>("allowKey")
                    val response = withContext(Dispatchers.IO) {
                        val api = ChatApi(this@FlutterHomeActivity)
                        if (behavior == "allow" && !allowKey.isNullOrBlank()) {
                            check(botId.isNotBlank()) { "The bot for this approval is unavailable" }
                            api.alwaysAllow(botId, threadId, allowKey)
                        }
                        api.respond(
                            threadId, requestId, behavior, call.argument("message"),
                            call.argument<Boolean>("always") ?: false,
                            call.argument<Boolean>("rememberCommand") ?: false,
                            call.argument("reviewedSha256"))
                    }
                    result.success(response.toString())
                } catch (t: Throwable) { result.error("card_response_failed", t.message ?: "The request could not be answered", null) }
            }
            "dismissChatCard" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val messageId = call.argument<String>("messageId").orEmpty()
                    val dismissed = withContext(Dispatchers.IO) { ChatApi(this@FlutterHomeActivity).dismissCard(botId, messageId, threadId) }
                    result.success(dismissed.toString())
                } catch (t: Throwable) { result.error("card_dismiss_failed", t.message ?: "The request could not be dismissed", null) }
            }
            "pressChatWidget" -> lifecycleScope.launch {
                try {
                    val botId = call.argument<String>("botId").orEmpty()
                    val groupId = call.argument<String>("groupId").orEmpty()
                    val threadId = call.argument<String>("threadId").orEmpty()
                    val messageId = call.argument<String>("messageId").orEmpty()
                    val ref = call.argument<String>("ref").orEmpty()
                    val rev = call.argument<Int>("rev") ?: 0
                    @Suppress("UNCHECKED_CAST")
                    val values = call.argument<Map<String, Any?>>("values")
                    val sent = withContext(Dispatchers.IO) { ChatApi(this@FlutterHomeActivity).pressWidget(
                        botId.takeIf { it.isNotBlank() }, groupId.takeIf { it.isNotBlank() }, threadId,
                        messageId, ref, rev, UUID.randomUUID().toString().replace("-", ""),
                        values?.let { org.json.JSONObject(it) }) }
                    result.success(sent.optJSONObject("message")?.optString("id"))
                } catch (t: Throwable) { result.error("widget_action_failed", t.message ?: "Action could not be sent", null) }
            }
            "getWidgetState" -> {
                val key = call.argument<String>("key").orEmpty()
                result.success(jsonValue(com.openmausbot.android.WidgetStore(this).getState(key)))
            }
            "getWidgetPayload" -> {
                val id = call.argument<String>("id").orEmpty()
                result.success(jsonValue(com.openmausbot.android.WidgetStore(this).get(id)))
            }
            "saveWidgetState" -> {
                val key = call.argument<String>("key").orEmpty()
                @Suppress("UNCHECKED_CAST")
                val state = call.argument<Map<String, Any?>>("state") ?: emptyMap<String, Any?>()
                result.success(jsonValue(com.openmausbot.android.WidgetStore(this).saveState(key, org.json.JSONObject(state))))
            }
            "runRuntimeCoordination" -> lifecycleScope.launch {
                try {
                    @Suppress("UNCHECKED_CAST")
                    val payload = call.arguments as? Map<String, Any?> ?: emptyMap()
                    val reqAction = (payload["action"] as? String)?.takeIf {
                        it == "coordinate" || it == "coordinateStatus" || it == "coordinateCancel"
                    } ?: "coordinate"
                    val body = org.json.JSONObject(payload).put("action", reqAction).toString()
                    val http = withContext(Dispatchers.IO) {
                        com.openmausbot.android.BackendClient.authorized(
                            this@FlutterHomeActivity,
                            "POST",
                            "/api/moze/workbench",
                            body = body,
                            timeoutMs = 6_000,
                        )
                    }
                    if (http.code in 200..299) {
                        result.success(jsonValue(org.json.JSONObject(http.body)))
                    } else {
                        result.success(mapOf("ok" to false, "fallback" to true))
                    }
                } catch (_: Throwable) {
                    result.success(mapOf("ok" to false, "fallback" to true))
                }
            }
            "openExternalUrl" -> {
                val raw = call.argument<String>("url").orEmpty().trim()
                val normalized = if (raw.startsWith("www.", ignoreCase = true)) "https://$raw" else raw
                val uri = runCatching { android.net.Uri.parse(normalized) }.getOrNull()
                val scheme = uri?.scheme?.lowercase()
                val refusal = com.openmausbot.android.SandboxUrlPolicy.virtualWebRefusal(
                    normalized, com.openmausbot.android.BrowserBridge.ownPorts())
                if (uri == null || scheme !in setOf("http", "https") || uri.host.isNullOrBlank() || refusal != null) {
                    result.error("invalid_url", refusal ?: "Unsupported link", null)
                } else try {
                    val intent = Intent(Intent.ACTION_VIEW, uri)
                        .addCategory(Intent.CATEGORY_BROWSABLE)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("open_url_failed", t.message ?: "Link could not be opened", null)
                }
            }
            "localLlmStatus" -> lifecycleScope.launch {
                try {
                    val status = withContext(Dispatchers.IO) {
                        com.openmausbot.android.LocalLlmManager.statusMap(this@FlutterHomeActivity)
                    }
                    result.success(status)
                } catch (t: Throwable) {
                    result.error("local_llm_status_failed", t.message ?: "无法读取本地模型状态", null)
                }
            }
            "localLlmStart" -> lifecycleScope.launch {
                try {
                    val modelPath = call.argument<String>("modelPath")
                    val ctxSize = call.argument<Number>("ctxSize")?.toInt()
                    val status = withContext(Dispatchers.IO) {
                        com.openmausbot.android.LocalLlmManager.start(this@FlutterHomeActivity, modelPath, ctxSize)
                    }
                    result.success(status)
                } catch (t: Throwable) {
                    result.error("local_llm_start_failed", t.message ?: "本地模型启动失败", null)
                }
            }
            "localLlmStop" -> lifecycleScope.launch {
                try {
                    val status = withContext(Dispatchers.IO) {
                        com.openmausbot.android.LocalLlmManager.stop(this@FlutterHomeActivity, userRequested = true)
                        com.openmausbot.android.LocalLlmManager.statusMap(this@FlutterHomeActivity)
                    }
                    result.success(status)
                } catch (t: Throwable) {
                    result.error("local_llm_stop_failed", t.message ?: "停止本地模型失败", null)
                }
            }
            "localLlmImportModel" -> {
                if (com.openmausbot.android.BuildConfig.BYO_LOCAL_LLM_ONLY) {
                    result.error("optional_local_engine", com.openmausbot.android.LocalLlmManager.BYO_MESSAGE, null)
                } else if (pendingLocalModelImport != null) {
                    result.error("picker_busy", "A model file picker is already open", null)
                } else {
                    pendingLocalModelImport = result
                    val picker = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    try {
                        startActivityForResult(picker, REQUEST_LOCAL_MODEL_PICKER)
                    } catch (_: Throwable) {
                        pendingLocalModelImport = null
                        result.error("file_picker_unavailable", "The Android file picker could not be opened", null)
                    }
                }
            }
            "localLlmDeleteModel" -> lifecycleScope.launch {
                try {
                    val modelPath = call.argument<String>("modelPath").orEmpty()
                    val status = withContext(Dispatchers.IO) {
                        com.openmausbot.android.LocalLlmManager.deleteModel(this@FlutterHomeActivity, modelPath)
                        com.openmausbot.android.LocalLlmManager.statusMap(this@FlutterHomeActivity)
                    }
                    result.success(status)
                } catch (t: Throwable) {
                    result.error("local_llm_delete_failed", t.message ?: "删除本地模型失败", null)
                }
            }
            "openNativeChat" -> {
                val botId = call.argument<String>("botId").orEmpty()
                val groupId = call.argument<String>("groupId").orEmpty()
                val threadId = call.argument<String>("threadId")
                val skin = if (ShellAppearance.resolve(this).dark) "midnight" else "daylight"
                if (groupId.isNotBlank()) NativeChatEntry.openGroup(this, groupId, threadId, skin)
                else NativeChatEntry.open(this, botId, threadId, skin)
                result.success(null)
            }
            "createRoom" -> lifecycleScope.launch {
                val name = call.argument<String>("name").orEmpty()
                val description = call.argument<String>("description").orEmpty()
                val members = call.argument<List<String>>("memberIds").orEmpty()
                val created = withContext(Dispatchers.IO) { SurfacesApi.createRoom(this@FlutterHomeActivity, name, members, description) }
                if (!created.ok) result.error("room_create_failed", created.error ?: "Room could not be created", null)
                else { SurfacesState.refreshRooms(force = true); result.success(null) }
            }
            "openFile", "readFilePreview" -> lifecycleScope.launch {
                try {
                    val scope = scopedWorkspaceState()
                    val path = call.argument<String>("path").orEmpty()
                    val entry = requireNotNull(SurfacesState.filesFlow.value.data?.firstOrNull { it.path == path })
                    val pathFile = java.io.File(entry.path)
                    val store = WorkspaceStore(this@FlutterHomeActivity)
                    requireFileWorkspace(call, scope, store, pathFile)
                    if (entry.originKind == "workspace") store.activeFile(path)
                    if (call.method == "openFile") {
                        check(SurfacesActions.openFile(this@FlutterHomeActivity, entry))
                        result.success(null)
                    } else {
                        val preview = withContext(Dispatchers.IO) {
                            requireFileWorkspace(call, scope, store, pathFile)
                            SurfacesActions.readPreviewText(entry)
                        }
                        requireFileWorkspace(call, scope, store, pathFile)
                        result.success(preview)
                    }
                } catch (_: Throwable) {
                    result.error("file_unavailable", "The file or selected workspace changed. Refresh the file list.", null)
                }
            }
            "openMessage" -> {
                val botId = call.argument<String>("botId").orEmpty()
                val threadId = call.argument<String>("threadId")
                val messageId = call.argument<String>("messageId")
                val highlight = call.argument<String>("query")
                val skin = if (ShellAppearance.resolve(this).dark) "midnight" else "daylight"
                if (!NativeChatEntry.open(this, botId, threadId, skin, highlight = highlight, messageId = messageId)) {
                    WebFallbackRoute.openThread(this, botId, threadId)
                }
                result.success(null)
            }
            "openGroup" -> {
                val groupId = call.argument<String>("groupId").orEmpty()
                val threadId = call.argument<String>("threadId")
                val skin = if (ShellAppearance.resolve(this).dark) "midnight" else "daylight"
                if (!NativeChatEntry.openGroup(this, groupId, threadId, skin)) {
                    val fallback = Intent(this, MainActivity::class.java)
                        .putExtra(AppFlags.EXTRA_WEB_FALLBACK, true)
                    startActivity(fallback)
                }
                result.success(null)
            }
            "searchMessages" -> {
                val query = call.argument<String>("query").orEmpty()
                lifecycleScope.launch {
                    try {
                        val hits = withContext(Dispatchers.IO) {
                            HomeSearch.messages(this@FlutterHomeActivity, query)
                        }
                        result.success(hits.map { hit ->
                            mapOf("botId" to hit.botId, "threadId" to hit.threadId, "messageId" to hit.messageId,
                                "title" to hit.title, "snippet" to hit.snippet)
                        })
                    } catch (cancelled: kotlinx.coroutines.CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        result.error("search_unavailable", null, null)
                    }
                }
            }
            "openRoute" -> {
                openRoute(call.argument<String>("route").orEmpty())
                result.success(null)
            }
            "openAiProviderSetup" -> {
                val instanceId = call.argument<String>("instanceId").orEmpty()
                if (instanceId.isBlank()) {
                    result.error("provider_missing", null, null)
                } else if (RemoteComputerLink.activeComputerId(this) != null) {
                    result.error("provider_workspace", "Switch to This device to manage providers.", null)
                } else {
                    startActivity(SettingsActivity.providerSetupIntent(this, instanceId))
                    result.success(null)
                }
            }
            "openNativeSurface" -> {
                val surface = call.argument<String>("surface").orEmpty()
                startActivity(SurfacesActivity.intent(this, surface, fromHub = true))
                result.success(null)
            }
            "readEditableDocs" -> lifecycleScope.launch {
                try {
                    val ws = call.argument<String>("workspace").orEmpty().ifBlank { "local" }
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.readEditableDocs(this@FlutterHomeActivity, ws) })
                } catch (t: Throwable) { result.failWith(t, "docs_read_failed", "Documents could not be loaded") }
            }
            "writeEditableDocs" -> lifecycleScope.launch {
                try {
                    val ws = call.argument<String>("workspace").orEmpty().ifBlank { "local" }
                    val rev = (call.argument<Number>("expectedRevision"))?.toLong() ?: 0L
                    val payload = call.argument<String>("payloadJson").orEmpty()
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.writeEditableDocs(this@FlutterHomeActivity, ws, rev, payload) })
                } catch (t: Throwable) { result.failWith(t, "docs_write_failed", "Document changes could not be saved") }
            }
            "exportEditableDocument" -> lifecycleScope.launch {
                try {
                    val title = call.argument<String>("title").orEmpty()
                    val format = call.argument<String>("format").orEmpty()
                    val content = call.argument<String>("content").orEmpty()
                    val suggested = call.argument<String>("suggestedFileName").orEmpty()
                    val allowOverwrite = call.argument<Boolean>("allowOverwrite") ?: false
                    val openAfterExport = call.argument<Boolean>("openAfterExport") ?: false
                    result.success(withContext(Dispatchers.IO) {
                        MozeV060Bridge.exportEditableDocument(
                            this@FlutterHomeActivity, title, format, content, suggested, allowOverwrite, openAfterExport,
                        )
                    })
                } catch (t: Throwable) { result.failWith(t, "docs_export_failed", "Document could not be exported") }
            }
            "offerContinuationHandoff" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.offerContinuationHandoff(this@FlutterHomeActivity, args) })
                } catch (t: Throwable) { result.failWith(t, "handoff_offer_failed", "Continuation handoff could not be sent") }
            }
            "listContinuationHandoffs" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.listContinuationHandoffs(this@FlutterHomeActivity, args) })
                } catch (t: Throwable) { result.failWith(t, "handoff_list_failed", "Handoffs could not be loaded") }
            }
            "respondContinuationHandoff" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.respondContinuationHandoff(this@FlutterHomeActivity, args) })
                } catch (t: Throwable) { result.failWith(t, "handoff_respond_failed", "Could not update handoff") }
            }
            "verifyContinuationHandoff" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.verifyContinuationHandoff(this@FlutterHomeActivity, args) })
                } catch (t: Throwable) { result.failWith(t, "handoff_verify_failed", "Could not verify handoff status") }
            }
            "revokeContinuationHandoff" -> lifecycleScope.launch {
                try {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.revokeContinuationHandoff(this@FlutterHomeActivity, args) })
                } catch (t: Throwable) { result.failWith(t, "handoff_revoke_failed", "Could not revoke handoff") }
            }
            "getReminderNotificationPermission" -> {
                result.success(MozeReminderScheduler.permissionState(this))
            }
            "scheduleFollowUpReminder" -> {
                try {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                    result.success(MozeReminderScheduler.schedule(this, args))
                } catch (t: Throwable) { result.failWith(t, "reminder_schedule_failed", "Could not schedule reminder") }
            }
            "cancelFollowUpReminder" -> {
                val id = call.argument<String>("reminderId")
                result.success(MozeReminderScheduler.cancel(this, id))
            }
            "syncFollowUpReminders" -> {
                val rawItems = call.argument<List<*>>("items") ?: emptyList<Any?>()
                result.success(MozeReminderScheduler.syncAll(this, rawItems))
            }
            "getWorkspaceStorageSummary" -> lifecycleScope.launch {
                try {
                    val ws = call.argument<String>("workspace").orEmpty().ifBlank { "local" }
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.getWorkspaceStorageSummary(this@FlutterHomeActivity, ws) })
                } catch (t: Throwable) { result.failWith(t, "storage_summary_failed", "Could not inspect storage") }
            }
            "clearAppRebuildableCache" -> lifecycleScope.launch {
                try {
                    result.success(withContext(Dispatchers.IO) { MozeV060Bridge.clearAppRebuildableCache(this@FlutterHomeActivity) })
                } catch (t: Throwable) { result.failWith(t, "cache_clear_failed", "Could not clear cache") }
            }
            else -> result.notImplemented()
        }
    }

    private suspend fun awaitFreshBotList() {
        AppState.botsFlow.first { !it.loading && it.data != null }
    }

    private suspend fun awaitHomeSnapshot(waitForFresh: Boolean = false): Map<String, Any?> {
        val requestedWorkspace = scopedWorkspaceState()
        requireWorkspace(requestedWorkspace)
        val resource = if (waitForFresh) {
            withTimeout(7_000L) {
                AppState.botsFlow.first { !it.loading && (it.data != null || it.error != null) }
            }
        } else {
            withTimeout(10_000L) {
                AppState.botsFlow.first { it.data != null || it.error != null }
            }
        }
        val snapshot = resource.data ?: BotsSnapshot.EMPTY
        val localPhone = requestedWorkspace["mode"] != "mac"
        val threads = snapshot.bots.asSequence().flatMap { it.threads.asSequence() }
            .distinctBy { it.threadId }
            .sortedByDescending { it.updatedAt }
            .map { thread ->
                buildMap<String, Any?> {
                    put("threadId", thread.threadId)
                    put("botId", thread.botId)
                    put("botName", thread.botName)
                    put("title", thread.title)
                    put("unread", if (localPhone) MozePhoneRelayDomains.effectiveUnread(this@FlutterHomeActivity, thread) else thread.unread)
                    put("busy", thread.busy)
                    put("updatedAt", thread.updatedAt)
                    put("routineRunId", thread.routineRunId)
                    if (thread.originThreadId != null && thread.originMessageId != null) {
                        put("origin", mapOf("threadId" to thread.originThreadId, "messageId" to thread.originMessageId))
                    }
                    if (thread.incognito != null) {
                        put("incognito", thread.incognito)
                    }
                }
            }.toList()
        val routineCounts = SurfacesState.routinesFlow.value.data?.routines.orEmpty()
            .groupingBy { it.botId.orEmpty() }.eachCount()
        val bots = snapshot.bots.distinctBy { it.id }.map { bot ->
            // A routine run's thread is not the conversation the person last had
            // with the bot, so keep it out of the row subtitle and tap target.
            val latest = bot.latestConversation ?: bot.latestThread
            mapOf("id" to bot.id, "name" to bot.name, "initials" to bot.initials,
                "subtitle" to (latest?.title?.takeIf(String::isNotBlank) ?: bot.description),
                "working" to bot.working,
                "unread" to if (localPhone) MozePhoneRelayDomains.effectiveBotUnread(this, bot) else bot.unread,
                "threadId" to latest?.threadId,
                "lastActivityAt" to bot.lastActivityAt, "color" to bot.colorName,
                "taskCount" to bot.taskCount, "routineCount" to routineCounts[bot.id],
                "avatarUrl" to bot.avatarUrl, "mascotBody" to bot.mascotBody,
                "mascotExpression" to bot.mascotExpression, "mascotFaceColor" to bot.mascotFaceColor,
                "mascotBodyColor" to bot.mascotBodyColor, "mascotMaterial" to bot.mascotMaterial,
                "avatarCrop" to bot.avatarCrop, "avatarZoom" to bot.avatarZoom,
                "avatarFocusX" to bot.avatarFocusX, "avatarFocusY" to bot.avatarFocusY)
        }
        val config = runCatching {
            withTimeout(8_000L) { AppState.configFlow.first { it.data != null || it.error != null } }
                .data
        }.getOrNull()
        val status = AppState.harnessFlow.value
        val today = runCatching {
            withTimeout(8_000L) { AppState.todayUsageFlow.first { it.data != null || it.error != null } }
                .data
        }.getOrNull()
        requireWorkspace(requestedWorkspace)
        val activeWorkspace = requestedWorkspace
        val isMacBrain = activeWorkspace["mode"] == "mac"
        val isRunning = if (isMacBrain) (resource.error == null && resource.data != null) else (status.phase == HarnessPhase.READY)
        return mapOf(
            "bots" to bots,
            "threads" to threads,
            "unreadCount" to snapshot.unreadCount,
            "engines" to (config?.engines ?: 0),
            "todayTokens" to today?.totalTokens,
            "running" to isRunning,
            "loading" to resource.loading,
            "error" to resource.error,
            "activeWorkspace" to activeWorkspace,
            "showToolCalls" to (com.openmausbot.android.SettingsApi.config(this)?.optJSONObject("features")?.optBoolean("showToolCalls") == true),
        )
    }

    private suspend fun <T> awaitResource(
        flow: StateFlow<Resource<T>>,
        waitFresh: Boolean = false,
    ): Resource<T> = withTimeout(20_000L) {
        flow.first { (!waitFresh || !it.loading) && (it.data != null || it.error != null) }
    }

    private suspend fun <T> awaitFreshResource(
        flow: StateFlow<Resource<T>>,
        refresh: () -> Unit,
    ): Resource<T> {
        refresh()
        return awaitResource(flow, waitFresh = true)
    }

    private suspend fun awaitSurfaceSnapshot(surface: String, requestedRange: String? = null, waitFresh: Boolean = false): Map<String, Any?> = when (surface) {
        "inbox" -> {
            val inbox = awaitResource(SurfacesState.inboxFlow, waitFresh)
            val conversations = awaitResource(SurfacesState.conversationsFlow, waitFresh)
            val data = inbox.data
            mapOf<String, Any?>(
                "loading" to (inbox.loading || conversations.loading),
                "error" to (inbox.error ?: conversations.error),
                "unreadCount" to (data?.unreadCount ?: 0),
                "needsYou" to data?.needsYou.orEmpty().map { row ->
                    mapOf("id" to row.id, "kind" to row.kind, "title" to row.title, "text" to row.text,
                        "fromName" to row.fromName, "botId" to row.botId, "threadId" to row.threadId,
                        "unread" to row.unread, "at" to row.at)
                },
                "activity" to data?.activity.orEmpty().map { row ->
                    mapOf("id" to row.id, "kind" to row.kind, "title" to row.title, "text" to row.text,
                        "fromName" to row.fromName, "botId" to row.botId, "threadId" to row.threadId,
                        "unread" to row.unread, "at" to row.at)
                },
                "conversations" to conversations.data.orEmpty().map { item ->
                    mapOf("ownerKind" to item.ownerKind, "ownerId" to item.ownerId, "ownerName" to item.ownerName,
                        "botId" to if (item.isRoom) "" else item.ownerId, "groupId" to if (item.isRoom) item.ownerId else "",
                        "threadId" to item.threadId, "title" to item.title, "unread" to item.unread,
                        "working" to item.working, "updatedAt" to item.updatedAt,
                        "routineRunId" to item.routineRunId)
                },
            )
        }
        "routines" -> {
            val resource = awaitResource(SurfacesState.routinesFlow, waitFresh)
            mapOf<String, Any?>(
                "loading" to resource.loading,
                "error" to resource.error,
                "deviceTimeZone" to java.util.TimeZone.getDefault().id,
                "routines" to resource.data?.routines.orEmpty().map { routine ->
                    mapOf("id" to routine.id, "name" to routine.name, "enabled" to routine.enabled,
                        "prompt" to routine.prompt, "botId" to routine.botId, "groupId" to routine.groupId,
                        "runOn" to routine.runOn, "durationMinutes" to routine.durationMinutes,
                        "timeoutMinutes" to routine.timeoutMinutes, "weekdays" to routine.weekdays,
                        "everyMinutes" to routine.everyMinutes, "scheduleAt" to routine.scheduleAt,
                        "cronExpression" to routine.cronExpression, "limitEngine" to routine.limitEngine,
                        "limitRepeat" to routine.limitRepeat, "cronTimeZone" to routine.cronTimeZone,
                        "runOnStartup" to routine.runOnStartup, "overlap" to routine.overlap,
                        "sameConversation" to routine.sameConversation, "continuity" to routine.continuity,
                        "attachments" to (0 until routine.attachments.length()).map { jsonValue(routine.attachments.opt(it)) },
                        "target" to (routine.botName?.ifBlank { null } ?: routine.groupId?.let { "Room" } ?: "No target"),
                        "targetType" to routine.target,
                        "scheduleType" to routine.scheduleType, "scheduleTime" to routine.scheduleTime,
                        "nextAt" to routine.nextAt, "lastStatus" to routine.lastStatus, "lastError" to routine.lastError,
                        "needsYou" to routine.needsYou)
                },
                "runs" to resource.data?.runs.orEmpty().take(40).map { run ->
                    mapOf("id" to run.id, "routineId" to run.routineId, "routineName" to run.routineName,
                        "status" to run.status, "startedAt" to run.startedAt, "finishedAt" to run.finishedAt,
                        "error" to run.error, "threadId" to run.threadId)
                },
            )
        }
        "rooms" -> {
            val resource = awaitResource(SurfacesState.roomsFlow, waitFresh)
            mapOf("loading" to resource.loading, "error" to resource.error, "rooms" to resource.data.orEmpty().distinctBy { it.id }.map { room ->
                mapOf("id" to room.id, "name" to room.name, "description" to room.description,
                    "memberIds" to room.memberIds, "memberNames" to room.memberNames, "threadId" to room.threadId,
                    "threadCount" to room.threadCount, "unread" to room.unread, "working" to room.working,
                    "lastActivity" to room.lastActivity, "threads" to room.threads.map { thread ->
                        mapOf("threadId" to thread.threadId, "title" to thread.title, "unread" to thread.unread,
                            "working" to thread.working, "updatedAt" to thread.updatedAt)
                    })
            })
        }
        "files" -> {
            val expected = scopedWorkspaceState()
            requireWorkspace(expected)
            if (expected["mode"] != "local") {
                mapOf("loading" to false, "error" to "Browse files on the selected Mac. Use the authorized file transfer to bring a file here.",
                    "files" to emptyList<Map<String, Any?>>())
            } else {
                val resource = awaitResource(SurfacesState.filesFlow, waitFresh)
                requireWorkspace(expected)
                val store = WorkspaceStore(this)
                val workspace = store.active()
                val operations = com.openmausbot.android.feature.files.WorkspaceFileActions(
                    workspace.dir,
                    { runCatching { requireWorkspace(expected); store.active().dir == workspace.dir }.getOrDefault(false) },
                    { store.countMessageFilesReferencing(it) > 0 },
                )
                val prefix = workspace.dir.absolutePath.trimEnd('/') + "/"
                val rows = resource.data.orEmpty().filter { it.originKind != "workspace" || it.path.startsWith(prefix) }
                mapOf<String, Any?>("loading" to resource.loading, "error" to resource.error,
                    "workspaceId" to workspace.id, "workspaceName" to workspace.name, "files" to rows.map { file ->
                        mapOf("name" to file.name, "path" to file.path, "origin" to file.origin, "originKind" to file.originKind,
                            "threadId" to file.threadId, "botId" to file.botId, "size" to file.size,
                            "modified" to file.modified, "mime" to file.mime, "isImage" to file.isImage, "isText" to file.isText)
                    }) + operations.snapshot()
            }
        }
        "usage" -> {
            val rangeName = requestedRange?.uppercase()?.takeIf { it in UsageRange.entries.map(UsageRange::name) } ?: "WEEK"
            val range = UsageRange.valueOf(rangeName)
            val resource = awaitResource(SurfacesState.usageFlow(range), waitFresh)
            val usage = resource.data
            mapOf("loading" to resource.loading, "error" to resource.error,
                "range" to range.name.lowercase(), "turns" to (usage?.turns ?: 0),
                "input" to (usage?.input ?: 0L), "output" to (usage?.output ?: 0L),
                "cachedInput" to (usage?.cachedInput ?: 0L), "totalTokens" to (usage?.totalTokens ?: 0L),
                "costUsd" to usage?.costUsd, "estimatedUsd" to usage?.estimatedUsd,
                "unpriced" to (usage?.unpriced ?: 0), "currency" to (usage?.currency ?: "USD"),
                "budget" to usage?.budget?.let { mapOf("month" to it.month, "monthlyUsd" to it.monthlyUsd,
                    "spentUsd" to it.spentUsd, "percent" to it.percent, "warnAtPercent" to it.warnAtPercent,
                    "warn" to it.warn, "exceeded" to it.exceeded) + it.ledgerFields },
                "groups" to usage?.groups.orEmpty().map { group -> mapOf("key" to group.key, "label" to group.label,
                    "turns" to group.turns, "input" to group.input, "output" to group.output,
                    "cachedInput" to group.cachedInput, "costUsd" to group.costUsd,
                    "estimatedUsd" to group.estimatedUsd, "unpriced" to group.unpriced, "barTokens" to group.barTokens) + group.ledgerFields }) + usage?.ledgerFields.orEmpty()
        }
        else -> mapOf("error" to "Unknown surface", "loading" to false)
    }

    private suspend fun chatSnapshot(botId: String, groupId: String, requestedThread: String,
        before: String? = null, around: String? = null, limit: Int = 160): Map<String, Any?> {
        val api = ChatApi(this)
        val fleet = api.fleet()
        val bot = fleet.bots.firstOrNull { it.id == botId }
        val group = fleet.groups.firstOrNull { it.id == groupId }
        val ownerName = group?.name ?: bot?.name ?: "Chat"
        val threads = group?.threads ?: bot?.threads.orEmpty()
        val threadId = requestedThread.takeIf { it.isNotBlank() }
            ?: group?.threadId?.takeIf { it.isNotBlank() }
            ?: bot?.mainThreadId?.takeIf { it.isNotBlank() }
            ?: bot?.threadId?.takeIf { it.isNotBlank() }
            ?: threads.firstOrNull()?.threadId.orEmpty()
        val page = if (threadId.isBlank()) null else api.threadPage(threadId, limit = limit, before = before, around = around)
        val messages = page?.messages?.map { message ->
            mapOf("id" to message.id, "role" to message.role, "kind" to message.kind,
                "text" to message.text, "at" to message.at, "parentId" to message.parentId,
                "sendId" to message.sendId, "queueId" to message.queueId, "local" to message.local,
                "reacted" to message.reacted, "hasImage" to message.hasImage,
                "fromAppTitle" to message.fromAppTitle, "senderName" to message.senderName,
                "humanized" to jsonValue(message.humanized),
                "mozeExecution" to jsonValue(message.mozeExecution),
                "reasoning" to message.reasoning, "reasoningMs" to message.reasoningMs,
                "toolName" to message.tool?.let { it.label ?: it.name },
                "toolSummary" to message.tool?.let { it.summary ?: it.stepTitle ?: it.label ?: it.name },
                "toolOutput" to message.tool?.output,
                "toolError" to (message.tool?.isError == true),
                "tool" to message.tool?.let { tool ->
                    mapOf("name" to tool.name, "label" to tool.label,
                        "summary" to tool.summary, "input" to tool.input, "output" to tool.output,
                        "stepTitle" to tool.stepTitle, "ok" to (tool.ok != false && !tool.isError), "partial" to tool.partial,
                        "clipped" to tool.clipped, "terminal" to tool.terminal,
                        "superBrain" to tool.superBrain?.let { brain ->
                            mapOf(
                                "phase" to brain.phase,
                                "triggeredBy" to brain.triggeredBy,
                                "checkpoint" to brain.checkpoint,
                                "delivery" to brain.delivery,
                                "mode" to brain.mode,
                                "roundsUsed" to brain.roundsUsed,
                                "elapsedMs" to brain.elapsedMs,
                                "decision" to brain.decision,
                                "fastPass" to brain.fastPass,
                                "antiPatternNote" to brain.antiPatternNote,
                                "startedAt" to brain.startedAt,
                                "terminals" to brain.terminals.map { terminal ->
                                    mapOf(
                                        "id" to terminal.id,
                                        "role" to terminal.role,
                                        "modelLabel" to terminal.modelLabel,
                                        "ok" to terminal.ok,
                                        "output" to terminal.output,
                                        "elapsedMs" to terminal.elapsedMs,
                                    )
                                },
                            )
                        })
                },
                "compaction" to message.compaction?.let { mapOf("summary" to it.summary,
                    "fresh" to it.fresh, "tokensBefore" to it.tokensBefore, "by" to it.by) },
                "card" to message.card?.let { mapOf("requestId" to it.requestId, "title" to it.title,
                    "subtitle" to it.subtitle, "tool" to it.tool, "answered" to it.answered,
                    "answeredText" to it.answeredText, "dismissed" to it.dismissed,
                    "expired" to it.expired, "stopped" to it.stopped, "options" to it.options,
                    "fixedOptions" to it.fixedOptions, "requestType" to it.requestType,
                    "questions" to jsonValue(it.questions), "detail" to it.detail,
                    "allowKey" to it.allowKey, "allowSession" to it.allowSession,
                    "commandAllowlistCommand" to it.commandAllowlistCommand,
                    "reviewedSha256" to it.reviewedSha256) },
                "app" to message.app?.let { app ->
                    mapOf(
                        "v" to app.v,
                        "source" to app.source,
                        "title" to app.title,
                        "doc" to app.doc,
                        "rev" to app.rev,
                        "bytes" to app.bytes,
                        "height" to app.height,
                        "border" to app.border,
                        "format" to app.format,
                        "live" to app.live,
                        "blocked" to app.blocked,
                        "mcp" to app.mcp,
                    )
                },
                "widget" to message.widget?.let { widget ->
                    val rawRoot = widget.root
                    val stored = rawRoot?.optString("widgetId")?.takeIf { it.isNotBlank() }?.let { com.openmausbot.android.WidgetStore(this).get(it) }
                    val payload = stored?.optJSONObject("widget") ?: stored?.optJSONObject("payload") ?: stored
                    val resolvedRoot = payload?.optJSONObject("root") ?: payload ?: rawRoot
                    mapOf("root" to jsonValue(resolvedRoot), "rev" to widget.rev,
                    "settledText" to widget.settledText) },
                "attachments" to message.attachments.map { mapOf("kind" to it.kind, "name" to it.name,
                    "mime" to it.mime, "path" to it.path, "size" to it.size) })
        } ?: emptyList()
        val current = threads.firstOrNull { it.threadId == threadId }
        val live = if (threadId.isBlank()) null else runCatching {
            NativeBridges.liveThreadState(this, botId, groupId, threadId)
        }.getOrNull()
        val botProfile = AppState.botsFlow.value.data?.bot(botId)?.let { profile ->
            mapOf("id" to profile.id, "name" to profile.name, "initials" to profile.initials,
                "color" to profile.colorName, "avatarUrl" to profile.avatarUrl,
                "mascotBody" to profile.mascotBody, "mascotExpression" to profile.mascotExpression,
                "mascotFaceColor" to profile.mascotFaceColor, "mascotBodyColor" to profile.mascotBodyColor,
                "mascotMaterial" to profile.mascotMaterial, "avatarCrop" to profile.avatarCrop,
                "avatarZoom" to profile.avatarZoom, "avatarFocusX" to profile.avatarFocusX,
                "avatarFocusY" to profile.avatarFocusY)
        }
        val phoneReadingAnchor = if (groupId.isBlank() && current != null &&
            RemoteComputerLink.activeComputerId(this) == null && !workspaceSwitching.get()) {
            MozePhoneRelayDomains.readAnchor(this, botId, threadId)?.takeIf { anchor -> messages.any { it["id"] == anchor } }
        } else null
        return mapOf("ownerName" to ownerName, "botId" to botId, "groupId" to groupId,
            "phoneReadingAnchor" to phoneReadingAnchor,
            "botProfile" to botProfile,
            "threadId" to threadId, "threads" to threads.map {
                buildMap<String, Any?> {
                    put("threadId", it.threadId)
                    put("title", it.title)
                    put("updatedAt", it.updatedAt)
                    put("busy", it.busy)
                    put("unread", it.unread)
                    put("pinned", it.pinned)
                    put("archived", it.archived)
                    if (it.originThreadId != null && it.originMessageId != null) {
                        put("origin", mapOf("threadId" to it.originThreadId, "messageId" to it.originMessageId))
                    }
                    if (it.incognito != null) {
                        put("incognito", it.incognito)
                    }
                }
            },
            "messages" to messages, "hasMore" to (page?.hasMore ?: false),
            "activeLeafId" to page?.activeLeafId,
            "busy" to (current?.busy ?: group?.busy ?: bot?.busy ?: false),
            "busySince" to live?.busySince,
            "activity" to (live?.activity ?: current?.activity.orEmpty()),
            "archived" to (live?.archived ?: (current?.archived == true)),
            "engine" to (current?.model?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: current?.instanceId?.takeIf { it.isNotBlank() } ?: bot?.modelLabel),
            "fusion" to current?.fusion, "contextTokens" to current?.contextTokens, "contextWindow" to current?.contextWindow,
            "modelInstanceId" to (current?.instanceId ?: bot?.instanceId),
            "modelId" to (current?.model ?: bot?.model),
            "modelVariant" to (current?.variant ?: bot?.variant),
            "modelEffort" to (current?.effort ?: bot?.effort),
            "showToolCalls" to (com.openmausbot.android.SettingsApi.config(this)?.optJSONObject("features")?.optBoolean("showToolCalls") == true))
    }

    /**
     * 509: a cold upgrade can take much longer than the old 5.6s Dart retry
     * window. Follow the real harness phase instead of guessing with sleeps;
     * the caller supplies the bounded wait so leaving the page cannot leave a
     * long-lived polling loop behind. ERROR/STOPPED return early and the normal
     * read path reports the failure.
     */
    private suspend fun awaitHarnessReadyForChat(waitMs: Long) {
        if (waitMs <= 0L) return
        val terminal = setOf(HarnessPhase.READY, HarnessPhase.ERROR, HarnessPhase.STOPPED)
        if (AppState.harnessFlow.value.phase in terminal) return
        try {
            withTimeout(waitMs) {
                AppState.harnessFlow.first { it.phase in terminal }
            }
        } catch (_: Throwable) {
            // The deadline is shared with Dart's open watchdog; let chatSnapshot
            // produce the real transport error or the caller's timeout.
        }
    }

    /** Waits for the shared bot snapshot a patch invalidated, so Home cannot
     * paint the previous list for one frame after hiding or restoring a bot. */
    private suspend fun awaitBotsSettled() {
        runCatching {
            withTimeout(6_000L) {
                AppState.botsFlow.first { it.data != null && !it.loading }
            }
        }
    }

    private fun welcomePending(): Boolean {
        val startup = getSharedPreferences("moze_startup", MODE_PRIVATE)
        if (!startup.contains("welcomePending")) {
            @Suppress("DEPRECATION")
            val info = packageManager.getPackageInfo(packageName, 0)
            startup.edit().putBoolean("welcomePending", info.firstInstallTime == info.lastUpdateTime).apply()
        }
        return startup.getBoolean("welcomePending", false)
    }

    private fun baseLaunchPayload(): Map<String, Any?> {
        val launchIntent = intent
        val chat = ShellIntentRouter.chatTargetOf(launchIntent)
        val workspaceId = MozeLaunchFields.cleanId(launchIntent?.getStringExtra(NotificationHelper.EXTRA_WORKSPACE_ID), 120)
        val workspaceMode = MozeLaunchFields.cleanMode(launchIntent?.getStringExtra(NotificationHelper.EXTRA_WORKSPACE_MODE))
        return mapOf(
            "showWelcome" to welcomePending(),
            "surface" to launchIntent?.getStringExtra(EXTRA_OPEN_SURFACE),
            "page" to launchIntent?.getStringExtra(EXTRA_OPEN_PAGE),
            "settingsPage" to launchIntent?.getStringExtra(EXTRA_OPEN_SETTINGS_PAGE),
            "newBot" to launchIntent?.getBooleanExtra(EXTRA_OPEN_NEW_BOT, false),
            "botId" to chat?.botId?.takeIf(String::isNotBlank),
            "groupId" to chat?.groupId?.takeIf(String::isNotBlank),
            "threadId" to chat?.threadId,
            "skin" to chat?.skin,
            "workspaceId" to workspaceId,
            "workspaceMode" to workspaceMode,
            "workspace" to MozeLaunchFields.workspaceScope(workspaceId, workspaceMode),
            "deviceId" to MozeLaunchFields.cleanId(launchIntent?.getStringExtra(NotificationHelper.EXTRA_DEVICE_ID), 80),
            "messageId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_MESSAGE_ID)),
            "turnId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_TURN_ID)),
            "runId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_RUN_ID)),
            "noticeId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_NOTICE_ID)),
            "reminderId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_REMINDER_ID)),
            "docId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_DOC_ID)),
            "docVersionId" to MozeLaunchFields.cleanRef(launchIntent?.getStringExtra(NotificationHelper.EXTRA_DOC_VERSION_ID)),
            // Notification intents carry the bot/thread extras; deep links use VIEW data.
            "fromNotification" to (launchIntent?.hasExtra(NotificationHelper.EXTRA_BOT_ID) == true ||
                launchIntent?.hasExtra(NotificationHelper.EXTRA_THREAD_ID) == true ||
                launchIntent?.hasExtra(NotificationHelper.EXTRA_REMINDER_ID) == true),
        )
    }

    private fun launchEventId(target: Intent?): String {
        if (target == null) return UUID.randomUUID().toString()
        val existing = MozeLaunchFields.cleanId(target.getStringExtra(NotificationHelper.EXTRA_LAUNCH_EVENT_ID), 120)
        if (existing != null) return existing
        val created = UUID.randomUUID().toString()
        target.putExtra(NotificationHelper.EXTRA_LAUNCH_EVENT_ID, created)
        return created
    }

    private fun publishLaunchEvent(target: Intent?): MozeLaunchEvent? =
        launchQueue.offer(launchEventId(target), baseLaunchPayload())

    private fun clearConsumedLaunchIntent() {
        val current = intent ?: return
        for (key in arrayOf(
            NotificationHelper.EXTRA_BOT_ID,
            NotificationHelper.EXTRA_THREAD_ID,
            NotificationHelper.EXTRA_WORKSPACE_ID,
            NotificationHelper.EXTRA_WORKSPACE_MODE,
            NotificationHelper.EXTRA_DEVICE_ID,
            NotificationHelper.EXTRA_MESSAGE_ID,
            NotificationHelper.EXTRA_TURN_ID,
            NotificationHelper.EXTRA_RUN_ID,
            NotificationHelper.EXTRA_NOTICE_ID,
            NotificationHelper.EXTRA_LAUNCH_EVENT_ID,
            NotificationHelper.EXTRA_REMINDER_ID,
            NotificationHelper.EXTRA_DOC_ID,
            NotificationHelper.EXTRA_DOC_VERSION_ID,
            NativeChatEntry.EXTRA_BOT_ID,
            NativeChatEntry.EXTRA_GROUP_ID,
            NativeChatEntry.EXTRA_THREAD_ID,
            NativeChatEntry.EXTRA_SKIN,
            EXTRA_OPEN_SURFACE,
            EXTRA_OPEN_PAGE,
            EXTRA_OPEN_SETTINGS_PAGE,
            EXTRA_OPEN_NEW_BOT,
        )) current.removeExtra(key)
        if (current.action == Intent.ACTION_VIEW) current.data = null
    }

    private fun launchTarget(): Map<String, Any?> {
        dartReady = true
        launchQueue.pending?.let { return it.payload }
        if (!launchEventSeeded) {
            launchEventSeeded = true
            publishLaunchEvent(intent)?.let { return it.payload }
        }
        // Acknowledged (or duplicate) events never replay their route; only
        // the onboarding preference stays readable on later polls.
        return mapOf(
            "showWelcome" to welcomePending(),
            "surface" to null,
            "page" to null,
            "settingsPage" to null,
            "newBot" to false,
            "botId" to null,
            "groupId" to null,
            "threadId" to null,
            "skin" to null,
            "workspaceId" to null,
            "workspaceMode" to null,
            "workspace" to null,
            "deviceId" to null,
            "messageId" to null,
            "turnId" to null,
            "runId" to null,
            "noticeId" to null,
            "reminderId" to null,
            "docId" to null,
            "docVersionId" to null,
            "fromNotification" to false,
            "eventId" to null,
        )
    }

    private fun jsonValue(value: Any?): Any? = when (value) {
        null, org.json.JSONObject.NULL -> null
        is org.json.JSONObject -> value.keys().asSequence().associateWith { key -> jsonValue(value.opt(key)) }
        is org.json.JSONArray -> (0 until value.length()).map { index -> jsonValue(value.opt(index)) }
        is Number, is String, is Boolean -> value
        else -> value.toString()
    }

    private fun MethodChannel.Result.failWith(failure: Throwable, code: String, fallback: String) {
        when (failure) {
            is BridgeFailure -> error(failure.code, failure.message ?: fallback, failure.details())
            is WorkspaceFileException -> error(failure.code, failure.message ?: fallback, null)
            else -> error(code, failure.message ?: fallback, null)
        }
    }

    private fun hasAllFilesAccess(): Boolean =
        Build.VERSION.SDK_INT >= 30 && Environment.isExternalStorageManager()

    private fun openAllFilesAccess(requestCode: Int? = null) {
        val packageUri = Uri.parse("package:$packageName")
        val settings = android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION
        fun open(intent: Intent) {
            if (requestCode == null) startActivity(intent)
            else startActivityForResult(intent, requestCode)
        }
        try {
            open(Intent(settings, packageUri))
        } catch (_: android.content.ActivityNotFoundException) {
            val fallback = if (Build.VERSION.SDK_INT >= 30) Intent(
                android.provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION,
            ) else Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri)
            open(fallback)
        }
    }

    private fun openRoute(route: String) {
        val normalized = route.trim().lowercase()
        when (normalized) {
            "all-files-access" -> openAllFilesAccess()
            "app-permissions" -> startActivity(
                Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName")),
            )
            "inbox", "rooms", "routines", "tasks", "files", "usage", "hub", "more" -> {
                val surface = when (normalized) { "tasks" -> "routines"; "more" -> "hub"; else -> normalized }
                startActivity(SurfacesActivity.intent(this, surface, fromHub = true))
            }
            "account", "account-plan", "plan", "settings", "devices", "devices-add", "appearance",
            "help", "about", "ai", "provider", "vault", "features", "advanced",
            "transfer", "app", "usage-traces", "usage-trace", "usage-settings" ->
                startActivity(SettingsActivity.intent(this, when (normalized) {
                    "settings" -> null
                    "usage-settings" -> "usage"
                    else -> normalized
                }))
            "home" -> Unit
            else -> startActivity(Intent(this, AppShellActivity::class.java).putExtra(EXTRA_OPEN_PAGE, normalized))
        }
    }

    private fun applyLanguage(language: String) {
        ShellLocale.apply(this, language)
    }

    private fun pairingOfferMap(offer: com.openmausbot.android.SettingsData.PairingOffer): Map<String, Any?> = mapOf(
        "id" to offer.id,
        "code" to offer.code,
        "url" to offer.url,
        "hint" to offer.hint,
        "expiresAt" to offer.expiresAt,
        "phoneSecrets" to offer.phoneSecrets,
    )

    private fun traceRootMap(root: com.openmausbot.android.SettingsData.TraceRootRow): Map<String, Any?> = mapOf(
        "id" to root.id,
        "title" to root.title,
        "source" to root.source,
        "startedAt" to root.startedAt,
        "endedAt" to root.endedAt,
        "durationMs" to root.durationMs,
        "timed" to root.timed,
        "running" to root.running,
        "botNames" to root.botNames,
        "tokens" to root.tokens,
        "input" to root.input,
        "output" to root.output,
        "errors" to root.errors,
        "costUsd" to root.costUsd,
        "usageStatus" to root.usageStatus,
    )

    private fun deviceBridgePort(): Int? = runCatching {
        val file = com.openmausbot.android.AppEnv(this).deviceBridgeFile
        if (!file.isFile) null else JSONObject(file.readText()).optInt("port", 0).takeIf { it > 0 }
    }.getOrNull()

    private fun webBridgePort(): Int? = runCatching {
        val file = java.io.File(filesDir, "web-bridge.json")
        if (!file.isFile) null else JSONObject(file.readText()).optInt("port", 0).takeIf { it > 0 }
    }.getOrNull()

    private companion object {
        val workspaceEpoch = java.util.concurrent.atomic.AtomicLong()
        val workspaceSwitching = java.util.concurrent.atomic.AtomicBoolean()
        const val CHANNEL = "com.openmausbot.android/frontend"
        const val CLI_TERMINAL_CHANNEL = "com.openmausbot.android/cli-tools"
        const val LANGUAGE_PREFS = "openmausbot-language"
        const val EXTRA_PAGE = "app.moze.android.PAGE"
        const val REQUEST_UPLOAD_PICKER = 7814
        const val REQUEST_VOICE_INPUT = 7815
        const val REQUEST_IMPORT_PICKER = 7816
        private const val REQUEST_CAMERA_PERMISSION = 7817
        private const val REQUEST_ALL_FILES_ACCESS = 7818
        private const val REQUEST_PAIRING_QR_PERMISSION = 7819
        const val REQUEST_LOCAL_MODEL_PICKER = 7821
        const val REQUEST_DESKTOP_FILES = 7822
        const val EXTRA_OPEN_SURFACE = "com.openmausbot.android.extra.OPEN_SURFACE"
        const val EXTRA_OPEN_PAGE = "com.openmausbot.android.extra.OPEN_PAGE"
        const val EXTRA_OPEN_NEW_BOT = "com.openmausbot.android.extra.OPEN_NEW_BOT"
        const val EXTRA_OPEN_SETTINGS_PAGE = "com.openmausbot.android.extra.OPEN_SETTINGS_PAGE"
    }
}

class FlutterPageActivity : FlutterHomeActivity()


private object BuildIdentityStreamHashes {
    private val lock = Any()
    private var cachedApkPath: String? = null
    private var cachedApkHash: String? = null
    @Volatile private var cachedRuntimeHash: String? = null
    private var cachedManifestHash: String? = null

    private fun digestBytes(readChunk: (ByteArray) -> Int): String {
        val md = java.security.MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(64 * 1024)
        while (true) {
            val n = readChunk(buf)
            if (n <= 0) break
            md.update(buf, 0, n)
        }
        return md.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    fun apkSha256(file: java.io.File): String? = synchronized(lock) {
        val path = file.absolutePath
        if (cachedApkPath == path && cachedApkHash != null) return@synchronized cachedApkHash
        val result = runCatching {
            java.io.FileInputStream(file).use { stream -> digestBytes { stream.read(it) } }
        }.getOrNull()
        cachedApkPath = path
        cachedApkHash = result
        result
    }

    fun runtimeEntrySha256(assets: android.content.res.AssetManager): String? {
        cachedRuntimeHash?.let { return it }
        return runCatching {
            assets.open("app/dist-server/index.js").use { input -> digestBytes { input.read(it) } }
        }.getOrNull().also { cachedRuntimeHash = it }
    }

    fun assetManifestHash(assets: android.content.res.AssetManager): String? {
        cachedManifestHash?.let { return it }
        return runCatching {
            assets.open("asset-manifest.json").bufferedReader().use { it.readText() }.let { text ->
                org.json.JSONObject(text).optString("assetHash").takeIf { it.isNotBlank() }
            }
        }.getOrNull().also { cachedManifestHash = it }
    }
}
