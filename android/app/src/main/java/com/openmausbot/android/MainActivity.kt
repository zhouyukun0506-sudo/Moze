package com.openmausbot.android

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.DownloadManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Rect
import android.net.Uri
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import android.util.DisplayMetrics
import android.util.Log
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.PermissionRequest
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import com.openmausbot.android.feature.chat.NativeChatEntry
import com.openmausbot.android.feature.chat.NativeChatFlags
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsAnimationCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import kotlin.math.abs
import com.openmausbot.android.app.AppFlags
import com.openmausbot.android.app.AppShellActivity
import com.openmausbot.android.feature.flutter.FlutterHomeActivity
import com.openmausbot.android.app.CutoverSelfTest
import com.openmausbot.android.app.ShellIntentRouter

/**
 * The `:app` process: a WebView on the loopback server plus a startup overlay
 * that follows the `:harness` process through [HarnessStatusBus].
 */
class MainActivity : ComponentActivity() {

    private lateinit var webView: WebView
    private lateinit var bridge: AndroidOgbBridge
    private lateinit var rootView: View
    private lateinit var startupPanel: View
    private lateinit var startupStatus: TextView
    private lateinit var startupLog: TextView
    private lateinit var startupLogScroll: ScrollView
    private lateinit var startupProgress: ProgressBar
    private lateinit var startupRetry: Button
    private lateinit var shimScript: String
    private lateinit var predictiveBack: WebPredictiveBack
    private var nativeShell: NativeShell? = null

    /** Chat + right-hand browser split (foldable / large-screen friendly). */
    private var chatBrowserSplit: ChatBrowserSplit? = null

    internal lateinit var webBackWindows: WebBackWindows
        private set

    /** The free-window workspace overlay; null until onCreate wires it. */
    internal var workspace: WorkspaceController? = null
    /** Last back availability the page reported, restored when the workspace closes. */
    private var lastInAppBackAvailable = false

    private var loaded = false
    private var connecting = false
    private var reauthing = false
    private var receiverRegistered = false

    private var folderCallback: ((String?) -> Unit)? = null
    private var fileCallback: ValueCallback<Array<Uri>>? = null
    // A native back window (chat thread) is a different, resumed activity: a
    // picker launched from Main's registry would park its result until Main
    // resumes again (after the window closes). While the WebView is hosted
    // elsewhere the picker is launched from that activity's registry instead.
    private var hostFilePicker: ActivityResultLauncher<Intent>? = null
    private var hostFilePickerSeq = 0
    private var micCallback: ((Boolean) -> Unit)? = null
    private var pendingPermission: PermissionRequest? = null
    private var pendingBotId: String? = null
    private var pendingThreadId: String? = null

    private var pendingShare: JSONObject? = null

    /**
     * Delivers a launch's conversation target into the page. The React app
     * registers its notification listener after the document finishes, so a cold
     * WebView (the shell's fallback conversation, a notification-tap launch) can
     * reach onPageFinished before the target is actionable. The handler is a
     * plain "open this conversation" navigation, so a bounded retry is safe and
     * makes the deep-link/notification path deterministic instead of racy.
     */
    private fun deliverNotificationOpenRetrying(botId: String?, threadId: String?) {
        bridge.deliverNotificationOpen(botId, threadId)
        for (delay in NOTIFICATION_RETRY_MS) {
            webView.postDelayed({
                if (!isFinishing && !isDestroyed) bridge.deliverNotificationOpen(botId, threadId)
            }, delay)
        }
    }
    private var pendingSave: ((String?) -> Unit)? = null
    private var pendingImport: ((JSONObject) -> Unit)? = null
    private var cameraFile: File? = null

    private var attachmentSheet: AttachmentSheet? = null
    private var attachAllowMultiple = false

    private var snapTargetFile: File? = null
    private var snapBusy = false
    private var snapSheet: SnapAskSheet? = null
    private var imeAnimating = false
    private var lastBars: androidx.core.graphics.Insets = androidx.core.graphics.Insets.NONE
    private var lastIme: androidx.core.graphics.Insets = androidx.core.graphics.Insets.NONE

    private var speechRecognizer: SpeechRecognizer? = null
    private var speechEndpointMs = 0L
    private var speechFinal = false

    /** Live multi-window state (ColorOS split-screen / floating window). */
    private var multiWindowActive = false
    private var lastPushedWinW = -1
    private var lastPushedWinH = -1

    // The live WebView can be hosted by another activity while the result is
    // delivered to Main. Keep the callbacks registered for Main's lifetime.
    private fun <I, O> registerWebResult(key: String, contract: ActivityResultContract<I, O>, callback: (O) -> Unit) =
        activityResultRegistry.register("omb.web.$key", contract) { result -> callback(result) }

    private val folderLauncher = registerWebResult("folder", ActivityResultContracts.OpenDocumentTree()) { uri ->
        val callback = folderCallback
        folderCallback = null
        callback?.invoke(uri?.let(::treeUriToPath))
    }

    private val fileLauncher = registerWebResult("file", ActivityResultContracts.StartActivityForResult()) { result ->
        deliverPickedResult(result.resultCode, result.data)
    }

    /**
     * A chat thread runs in its own WebBackActivity window; the file chooser was
     * launched from MainActivity there, so the result was delivered to a stopped
     * activity and the page never received the picked file ("adding attachments
     * always fails"). Launch the picker from whichever activity is on top and
     * hand the result to the same handler.
     */
    private fun launchFilePicker(intent: Intent) {
        val current = if (::webBackWindows.isInitialized) webBackWindows.currentActivity else this
        if (current is WebBackActivity) {
            current.pickFile(intent) { code, data -> deliverPickedResult(code, data) }
            return
        }
        fileLauncher.launch(intent)
    }

    private fun deliverPickedResult(resultCode: Int, data: Intent?) {
        val callback = fileCallback
        fileCallback = null
        if (callback == null) return
        val uris = mutableListOf<Uri>()
        data?.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) clip.getItemAt(index)?.uri?.let(uris::add)
        }
        data?.data?.let(uris::add)
        val captured = cameraFile
        cameraFile = null
        if (uris.isNotEmpty() || resultCode != Activity.RESULT_OK ||
            captured == null || !captured.isFile || captured.length() == 0L
        ) {
            callback.onReceiveValue(if (uris.isEmpty()) null else uris.toTypedArray())
            return
        }
        // A camera result is a full-size JPEG. Normalise it (EXIF rotation,
        // 1600px longest edge, q85) before the page ever reads it.
        Thread({
            val ready = try {
                val temp = File(captured.parentFile, "${captured.name}.tmp")
                val normalized = FileInputStream(captured).use { input ->
                    SnapImages.compress(input, temp, captured)
                }
                if (normalized && temp.length() > 0) {
                    captured.delete()
                    if (!temp.renameTo(captured)) temp.copyTo(captured, overwrite = true)
                    true
                } else {
                    temp.delete()
                    captured.length() > 0
                }
            } catch (t: Throwable) {
                Log.w(TAG, "attachment photo compression failed", t)
                captured.length() > 0
            }
            runOnUiThread {
                val uri = if (ready) {
                    try {
                        FileProvider.getUriForFile(this, DiagnosticsExporter.AUTHORITY, captured)
                    } catch (_: Throwable) {
                        null
                    }
                } else {
                    null
                }
                callback.onReceiveValue(if (uri == null) null else arrayOf(uri))
            }
        }, "omb-attach-photo").start()
    }

    private val micLauncher = registerWebResult("mic", ActivityResultContracts.RequestPermission()) { granted ->
        val request = pendingPermission
        pendingPermission = null
        if (request != null) {
            if (granted) request.grant(arrayOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE)) else request.deny()
        }
        val callback = micCallback
        micCallback = null
        callback?.invoke(granted)
    }

    private val snapLauncher = registerWebResult("snap", ActivityResultContracts.StartActivityForResult()) { result ->
        val target = snapTargetFile
        snapTargetFile = null
        if (target == null) {
            snapBusy = false
            return@registerWebResult
        }
        if (result.resultCode != Activity.RESULT_OK) {
            snapBusy = false
            if (target.isFile && target.length() == 0L) target.delete()
            return@registerWebResult
        }
        val picked = result.data?.data
        Thread({
            val ok = try {
                if (picked != null) {
                    contentResolver.openInputStream(picked)?.use { input ->
                        SnapImages.compress(input, target, null)
                    } ?: false
                } else if (target.isFile && target.length() > 0) {
                    val temp = File(target.parentFile, "${target.name}.tmp")
                    val normalized = FileInputStream(target).use { input ->
                        SnapImages.compress(input, temp, target)
                    }
                    if (normalized && temp.length() > 0) {
                        target.delete()
                        temp.renameTo(target)
                        true
                    } else {
                        temp.delete()
                        target.length() > 0
                    }
                } else {
                    false
                }
            } catch (t: Throwable) {
                Log.w(TAG, "capture failed", t)
                false
            }
            runOnUiThread {
                snapBusy = false
                if (ok && target.isFile && target.length() > 0) {
                    showSnapSheet(target)
                } else {
                    Toast.makeText(this, "The photo could not be prepared.", Toast.LENGTH_SHORT).show()
                }
            }
        }, "omb-snap").start()
    }

    private val notificationLauncher = registerWebResult("notification", ActivityResultContracts.RequestPermission()) { /* optional */ }

    private val importLauncher = registerWebResult("import", ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val callback = pendingImport
        pendingImport = null
        if (callback == null) return@registerWebResult
        Thread({
            val result = if (uris.isEmpty()) JSONObject().put("count", 0) else WorkspaceStore(this).importUris(uris)
            runOnUiThread { callback(result) }
        }, "omb-import").start()
    }

    private val saveLauncher = registerWebResult("save", ActivityResultContracts.CreateDocument("*/*")) { uri ->
        val callback = pendingSave
        pendingSave = null
        val source = pendingSaveSource
        pendingSaveSource = null
        if (callback == null) return@registerWebResult
        if (uri == null || source == null) {
            callback(null)
            return@registerWebResult
        }
        Thread({
            val saved = try {
                contentResolver.openOutputStream(uri)?.use { output -> source.inputStream().use { it.copyTo(output) } }
                uri.toString()
            } catch (_: Throwable) {
                null
            }
            runOnUiThread { callback(saved) }
        }, "omb-save").start()
    }
    private var pendingSaveSource: File? = null

    /**
     * Hands this launch to the native shell. Runs before the WebView is created
     * so a shell launch never spins up a page it will immediately discard; the
     * server itself is started by AppShellActivity exactly like here.
     *
     * Cutover forwarding: once the shell is the default surface, this activity is
     * only a trampoline and the shell is the app's real router. Everything the
     * launch carries therefore has to cross with it: the VIEW data of an
     * `ombnative://chat` deep link, the notification bot/thread extras, a share
     * action with its text/file extras (the shell forwards it to the WebView
     * fallback), and the debug native-chat opt-in. Dropping any of these here is
     * exactly the cutover bug wave 4 fixes.
     */
    private fun launchNativeShell() {
        NotificationHelper.ensureChannels(this)
        val source = intent
        val target = android.content.Intent(this, FlutterHomeActivity::class.java)
        if (source != null) copyLaunchToShell(source, target)
        val forwarded = if (source != null) ShellIntentRouter.chatTargetOf(source) else null
        Log.i(
            TAG,
            "cutover: shell trampoline: action=${target.action} data=${target.data} " +
                "bot=${forwarded?.botId.orEmpty()} thread=${forwarded?.threadId.orEmpty()} " +
                "source=${forwarded?.source ?: "none"} share=${ShellIntentRouter.isShare(source)}",
        )
        try {
            startActivity(target)
            overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
        } catch (_: Throwable) {
            // If the shell cannot start, fall through to the normal WebView path
            // instead of leaving the person on a blank screen.
            return
        }
        finish()
    }

    /** Copies the launch contract (action, data, share streams, target extras) to the shell. */
    private fun copyLaunchToShell(source: Intent, target: Intent) {
        if (!source.action.isNullOrBlank()) target.action = source.action
        // Order matters: Intent.setType() clears the data URI, so the MIME type
        // must be set before the VIEW data (a deep link has data and no type).
        if (source.type != null) target.type = source.type
        if (source.data != null) target.data = source.data
        target.clipData = source.clipData
        target.addFlags(
            source.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION),
        )
        // Android shares commonly carry their payload in extras rather than
        // clipData. Losing these on the trampoline would turn a cold system
        // share into an empty launch before the v070 intake ever sees it.
        source.getCharSequenceExtra(Intent.EXTRA_TEXT)?.let {
            target.putExtra(Intent.EXTRA_TEXT, it)
        }
        source.getStringExtra(Intent.EXTRA_SUBJECT)?.let {
            target.putExtra(Intent.EXTRA_SUBJECT, it)
        }
        source.getStringExtra(Intent.EXTRA_TITLE)?.let {
            target.putExtra(Intent.EXTRA_TITLE, it)
        }
        if (source.action == Intent.ACTION_SEND_MULTIPLE) {
            @Suppress("DEPRECATION")
            source.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let {
                target.putParcelableArrayListExtra(Intent.EXTRA_STREAM, it)
            }
        } else {
            @Suppress("DEPRECATION")
            source.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let {
                target.putExtra(Intent.EXTRA_STREAM, it)
            }
        }
        source.getStringExtra(NotificationHelper.EXTRA_BOT_ID)?.let {
            target.putExtra(NotificationHelper.EXTRA_BOT_ID, it)
        }
        source.getStringExtra(NotificationHelper.EXTRA_THREAD_ID)?.let {
            target.putExtra(NotificationHelper.EXTRA_THREAD_ID, it)
        }
        // Workspace/device/conversation/message identity and the per-tap launch
        // event id must cross the trampoline intact so warm notification taps
        // land in the right workspace and duplicates stay deduplicated.
        for (key in arrayOf(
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
        )) {
            source.getStringExtra(key)?.let { target.putExtra(key, it) }
        }
        source.getStringExtra(NativeChatEntry.EXTRA_BOT_ID)?.let {
            target.putExtra(NativeChatEntry.EXTRA_BOT_ID, it)
        }
        source.getStringExtra(NativeChatEntry.EXTRA_GROUP_ID)?.let {
            target.putExtra(NativeChatEntry.EXTRA_GROUP_ID, it)
        }
        source.getStringExtra(NativeChatEntry.EXTRA_THREAD_ID)?.let {
            target.putExtra(NativeChatEntry.EXTRA_THREAD_ID, it)
        }
        source.getStringExtra(NativeChatEntry.EXTRA_SKIN)?.let {
            target.putExtra(NativeChatEntry.EXTRA_SKIN, it)
        }
        val internalCaller = callingPackage == packageName ||
            callingActivity?.packageName == packageName ||
            (BuildConfig.DEBUG && callingPackage == null && callingActivity == null)
        if (internalCaller) {
            source.getStringExtra("com.openmausbot.android.extra.OPEN_PAGE")?.let {
                target.putExtra("com.openmausbot.android.extra.OPEN_PAGE", it)
            }
            if (source.getBooleanExtra("com.openmausbot.android.extra.OPEN_MENU", false)) {
                target.putExtra("com.openmausbot.android.extra.OPEN_MENU", true)
            }
            source.getStringExtra("com.openmausbot.android.extra.NEW_BOT_NAME")?.let {
                target.putExtra("com.openmausbot.android.extra.NEW_BOT_NAME", it)
            }
            if (source.getBooleanExtra("com.openmausbot.android.extra.DELETE_BOT", false)) {
                target.putExtra("com.openmausbot.android.extra.DELETE_BOT", true)
            }
            source.getStringExtra("com.openmausbot.android.extra.OPEN_NEW_BOT")?.let {
                target.putExtra("com.openmausbot.android.extra.OPEN_NEW_BOT", it)
            }
            if (source.getBooleanExtra("com.openmausbot.android.extra.OPEN_NEW_BOT", false)) {
                target.putExtra("com.openmausbot.android.extra.OPEN_NEW_BOT", true)
            }
            // Deterministic debug/deep-link routes (see AppShellActivity).
            source.getStringExtra("com.openmausbot.android.extra.OPEN_SURFACE")?.let {
                target.putExtra("com.openmausbot.android.extra.OPEN_SURFACE", it)
            }
            source.getStringExtra("com.openmausbot.android.extra.OPEN_SETTINGS_PAGE")?.let {
                target.putExtra("com.openmausbot.android.extra.OPEN_SETTINGS_PAGE", it)
            }
            if (source.getBooleanExtra(NativeChatFlags.EXTRA_FORCE_CHAT, false)) {
                target.putExtra(NativeChatFlags.EXTRA_FORCE_CHAT, true)
            }
        }
        // Share/save payloads: the shell forwards these to the WebView fallback.
        source.getStringExtra(Intent.EXTRA_TEXT)?.let { target.putExtra(Intent.EXTRA_TEXT, it) }
        source.getStringExtra(Intent.EXTRA_SUBJECT)?.let { target.putExtra(Intent.EXTRA_SUBJECT, it) }
        @Suppress("DEPRECATION")
        source.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { target.putExtra(Intent.EXTRA_STREAM, it) }
        source.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let {
            target.putParcelableArrayListExtra(Intent.EXTRA_STREAM, it)
        }
    }

    /**
     * Routes a conversation launch on the WebView path (shell not enabled: the
     * shipped default and the fallback WebView page). Native chat keeps its
     * existing flag/opt-in behaviour; when it is off the WebView still owns
     * conversations, so an `ombnative://chat` deep link is handed to the same
     * notification-open path instead of being dropped.
     */
    private fun routeChatLaunch(intent: Intent?): Boolean {
        if (intent == null) return false
        if (NativeChatEntry.handleIntent(this, intent)) {
            Log.i(TAG, "cutover: web route: action=${intent.action} data=${intent.data} -> surface=native_chat")
            return true
        }
        val target = ShellIntentRouter.chatTargetOf(intent) ?: return false
        val botId = target.botId.ifBlank { null }
        val threadId = target.threadId
        if (botId == null && threadId == null) return false
        Log.i(
            TAG,
            "cutover: web route: source=${target.source} bot=${botId.orEmpty()} " +
                "thread=${threadId.orEmpty()} -> surface=web_thread",
        )
        if (botId != null) intent.putExtra(NotificationHelper.EXTRA_BOT_ID, botId)
        if (threadId != null) intent.putExtra(NotificationHelper.EXTRA_THREAD_ID, threadId)
        deliverNotificationTarget(intent)
        return true
    }

    private val statusReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val raw = intent?.getStringExtra(HarnessStatusBus.EXTRA_STATUS) ?: return
            HarnessStatus.fromJson(raw)?.let(::render)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Debug-only on-device unit test for the cutover rules (deep-link parser,
        // share detection, stage -> default resolution). Runs before any routing
        // so the cutover smoke can assert it without depending on the stage.
        if (BuildConfig.DEBUG && intent?.getBooleanExtra(CutoverSelfTest.EXTRA, false) == true) {
            CutoverSelfTest.run(this)
            intent.removeExtra(CutoverSelfTest.EXTRA)
        }
        // Native shell (AppFlags.NATIVE_DEFAULT_STAGE, shipped stage WEBVIEW):
        // this activity becomes a trampoline that hands the launch to
        // AppShellActivity and finishes. The WebView path below is untouched and
        // still runs for every launch while the stage is WEBVIEW / SHELL_OPT_IN
        // (and always for the shell's fallback WebView page, which sets
        // AppFlags.EXTRA_WEB_FALLBACK).
        if (AppFlags.shellEnabled(this)) {
            launchNativeShell()
            return
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        setContentView(R.layout.activity_main)
        NotificationHelper.ensureChannels(this)
        bindViews()
        applyInsets()
        installResizeWatcher()
        multiWindowActive = isInMultiWindowMode
        setupWebView()
        predictiveBack = WebPredictiveBack(this, webView)
        webBackWindows = WebBackWindows(this, webView)
        // Native shell phase 1: a 56dp bar above the WebView on chat threads; the
        // page reserves its height through the shim and hides its own chat header.
        val shellRoot = rootView as? FrameLayout
        if (shellRoot != null) {
            // Native shell phase 1 replaced a richer web header with a plain
            // bar; disabled until it matches the header's look and controls.
            if (NATIVE_SHELL_ENABLED) {
                nativeShell = NativeShell(this, webView, shellRoot).also { shellRoot.addView(it.view, 1) }
            }
            ViewCompat.requestApplyInsets(shellRoot)
        }
        installEdgeSwipe()
        // Free-window workspace ("全景虚拟屏"): an overlay on this activity's
        // root that can hold the live WebView plus native windows on a
        // pannable canvas (WorkspaceController).
        // The generic free-window workspace (Settings/Inbox/Files panels) was
        // not the product: the requested split is chat on the left plus
        // browser pages on the right. Keep the workspace off until the
        // chat+browser split replaces it.
        if (WORKSPACE_ENABLED) {
            (rootView as? FrameLayout)?.let { workspace = WorkspaceController(this, it).also { controller -> controller.install() } }
        }
        // Chat + browser curtain: still experimental (black screen / crash
        // reports from the phone). Off in shipped builds until the reparenting
        // and the entry point are solid; the implementation stays behind this
        // flag for the next iteration.
        if (CURTAIN_ENABLED) {
            (rootView as? FrameLayout)?.let { host ->
                chatBrowserSplit = ChatBrowserSplit(this, host, webView).also { it.install() }
            }
        }
        // The :app process hosts the virtual browser (Milestone 12 Part 3).
        VirtualWebController.attach(this)
        HarnessService.start(this)
        HarnessStatusStore.read(this)?.let(::render)
        probeHealthInBackground()
        maybeRequestNotificationPermission()
        handleShareIntent(intent)
        handleActionIntent(intent)
        handleWorkspaceIntent(intent)
        // Conversation launch routing (cutover wave 4): native chat keeps its
        // flag/opt-in behaviour; with native chat off an `ombnative://chat` deep
        // link is handed to the WebView at the requested bot/thread instead of
        // being dropped.
        routeChatLaunch(intent)
    }

    override fun onStart() {
        super.onStart()
        if (!receiverRegistered) {
            ContextCompat.registerReceiver(
                this,
                statusReceiver,
                IntentFilter(HarnessStatusBus.ACTION),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            receiverRegistered = true
        }
        // A cold start renders in onCreate; after a Stop or a background trip
        // the last file snapshot is the truth until the next broadcast.
        val snapshot = HarnessStatusStore.read(this)
        if (snapshot != null) render(snapshot)
        if (snapshot == null || snapshot.phase == HarnessPhase.STOPPED) {
            HarnessService.start(this)
        }
    }

    override fun onStop() {
        if (receiverRegistered) {
            try {
                unregisterReceiver(statusReceiver)
            } catch (_: Throwable) {
            }
            receiverRegistered = false
        }
        super.onStop()
    }

    private var lastPausedAt = 0L
    private var resumedOnce = false

    /**
     * Set while one of this app's own native surfaces (Settings, screens,
     * Control Center) is on top. Their Back returns to the same chat the person
     * opened them from; treating that as a launcher return used to drive the
     * "go home" navigation 600ms later, which looked like a second, random flash.
     */
    private var returningFromNativeSurface = false

    override fun onResume() {
        super.onResume()
        AccessibilityShortcut.notifyIfDisabled(this)
        deliverNotificationTarget(intent)
        // "Open from the launcher -> home list first": when the app comes back
        // after being away (cold start or long background), show the bot list
        // instead of dropping the person back into the last chat.
        val now = System.currentTimeMillis()
        val cameBack = (!resumedOnce || now - lastPausedAt > 20_000L) &&
            !returningFromNativeSurface
        returningFromNativeSurface = false
        resumedOnce = true
        if (cameBack && webBackWindows.currentActivity === this) {
            webView.postDelayed({ showHomeWhenReady(0) }, 600)
        }
    }

    override fun onPause() {
        lastPausedAt = System.currentTimeMillis()
        super.onPause()
    }

    /** The SPA renders asynchronously; poll until the home list is shown. */
    private fun showHomeWhenReady(attempt: Int) {
        if (attempt > 14) return
        webView.evaluateJavascript(
            "(function(){try{if(!window.__ombShowHome)return 'loading';" +
                "if(window.__ombAtHome&&window.__ombAtHome())return 'home';" +
                "return window.__ombShowHome()?'shown':'wait'}catch(e){return 'err'}})()",
        ) { result ->
            if (result != "\"home\"" && result != "\"shown\"" && !isFinishing && !isDestroyed) {
                webView.postDelayed({ showHomeWhenReady(attempt + 1) }, 450)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Native shell opt-in on a warm launch: `adb shell am start
        // -n .../.MainActivity --ez native_shell true` hands this activity over to
        // AppShellActivity exactly like a cold start. A fallback WebView instance
        // that receives the opt-in also hands over (instead of closing and
        // dropping the intent) so a deep link/share carried by that launch is not
        // lost; starting the shell is safe from any instance because the shell's
        // own fallback page carries EXTRA_WEB_FALLBACK and never bounces back.
        if (AppFlags.requested(intent) &&
            !intent.getBooleanExtra(AppFlags.EXTRA_WEB_FALLBACK, false)
        ) {
            setIntent(intent)
            launchNativeShell()
            return
        }
        // When the Flutter shell is the launch surface, a warm notification tap
        // delivered to this singleTask trampoline must cross to FlutterHomeActivity
        // with every identity extra intact instead of falling into the WebView path.
        if (!intent.getBooleanExtra(AppFlags.EXTRA_WEB_FALLBACK, false) &&
            AppFlags.resolveShell(AppFlags.NATIVE_DEFAULT_STAGE, AppFlags.requested(intent), false)
        ) {
            setIntent(intent)
            launchNativeShell()
            return
        }
        setIntent(intent)
        deliverNotificationTarget(intent)
        handleShareIntent(intent)
        handleActionIntent(intent)
        handleWorkspaceIntent(intent)
        routeChatLaunch(intent)
    }

    override fun onDestroy() {
        // Hand the live WebView back to the activity root before it is destroyed.
        workspace?.dispose()
        workspace = null
        nativeShell?.destroy()
        nativeShell = null
        if (::webBackWindows.isInitialized) webBackWindows.dispose()
        listOf(folderLauncher, fileLauncher, micLauncher, snapLauncher, notificationLauncher, importLauncher, saveLauncher)
            .forEach { it.unregister() }
        VirtualWebController.detach(this)
        speechStop()
        try {
            webView.stopLoading()
            webView.destroy()
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        rootView.post { pushInsetsNow() }
        workspace?.onConfigurationChanged()
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        multiWindowActive = isInMultiWindowMode
        Log.i(TAG, "multi-window mode=$isInMultiWindowMode")
        rootView.post { pushInsetsNow(false) }
    }

    // ------------------------------------------------------------- view wiring

    private fun bindViews() {
        rootView = findViewById(R.id.root)
        webView = findViewById(R.id.web_view)
        startupPanel = findViewById(R.id.startup_panel)
        startupStatus = findViewById(R.id.startup_status)
        startupLog = findViewById(R.id.startup_log)
        startupLogScroll = findViewById(R.id.startup_log_scroll)
        startupProgress = findViewById(R.id.startup_progress)
        startupRetry = findViewById(R.id.startup_retry)
        startupRetry.setOnClickListener {
            connecting = false
            loaded = false
            webView.visibility = View.INVISIBLE
            startupPanel.visibility = View.VISIBLE
            HarnessService.restart(this)
        }
    }

    fun setDockEnabled(enabled: Boolean) {
        getSharedPreferences(UI_PREFS, Context.MODE_PRIVATE).edit().putBoolean(PREF_DOCK, enabled).apply()
    }

    fun setDockAutoDim(enabled: Boolean) {
        getSharedPreferences(UI_PREFS, Context.MODE_PRIVATE).edit().putBoolean(PREF_DOCK_AUTODIM, enabled).apply()
    }

    fun setControlPillEnabled(enabled: Boolean) {
        setDockEnabled(enabled)
    }

    // --------------------------------------------------------------- insets

    private fun applyInsets() {
        installWebWindowInsets(rootView)
    }

    internal fun installWebWindowInsets(content: View) {
        ViewCompat.setOnApplyWindowInsetsListener(content) { _, insets ->
            if (webView.parent !== content) return@setOnApplyWindowInsetsListener insets
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            lastBars = bars
            lastIme = ime
            nativeShell?.setInsets(bars.left, bars.top, bars.right)
            pushInsets(bars, ime)
            if (!imeAnimating) setWebViewBottomInset(ime.bottom)
            insets
        }
        ViewCompat.setWindowInsetsAnimationCallback(
            content,
            object : WindowInsetsAnimationCompat.Callback(
                WindowInsetsAnimationCompat.Callback.DISPATCH_MODE_CONTINUE_ON_SUBTREE,
            ) {
                override fun onPrepare(animation: WindowInsetsAnimationCompat) {
                    if (webView.parent !== content) return
                    if ((animation.typeMask and WindowInsetsCompat.Type.ime()) != 0) {
                        imeAnimating = true
                    }
                    super.onPrepare(animation)
                }

                override fun onProgress(
                    insets: WindowInsetsCompat,
                    runningAnimations: MutableList<WindowInsetsAnimationCompat>,
                ): WindowInsetsCompat {
                    if (webView.parent === content) {
                        val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
                        setWebViewBottomInset(ime.bottom)
                    }
                    return insets
                }

                override fun onEnd(animation: WindowInsetsAnimationCompat) {
                    if (webView.parent !== content) return
                    if ((animation.typeMask and WindowInsetsCompat.Type.ime()) != 0) {
                        imeAnimating = false
                        val bottom = ViewCompat.getRootWindowInsets(content)
                            ?.getInsets(WindowInsetsCompat.Type.ime())
                            ?.bottom ?: 0
                        setWebViewBottomInset(bottom)
                        pushInsets(lastBars, lastIme)
                    }
                    super.onEnd(animation)
                }
            },
        )
        ViewCompat.requestApplyInsets(content)
    }

    private fun installResizeWatcher() {
        rootView.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            if (left != oldLeft || right != oldRight || top != oldTop || bottom != oldBottom) {
                pushInsetsNow(false)
            }
        }
    }

    private fun setWebViewBottomInset(bottomPx: Int) {
        try {
            val params = webView.layoutParams as? FrameLayout.LayoutParams ?: return
            val value = bottomPx.coerceAtLeast(0)
            if (params.bottomMargin == value) return
            params.bottomMargin = value
            webView.layoutParams = params
        } catch (_: Throwable) {
        }
    }

    private fun pushInsets(
        bars: androidx.core.graphics.Insets,
        ime: androidx.core.graphics.Insets,
        force: Boolean = false,
    ) {
        if (!loaded) return
        val density = resources.displayMetrics.density.coerceAtLeast(1f)
        val winW = winWidthDp(density)
        val winH = winHeightDp(density)
        if (!force && winW == lastPushedWinW && winH == lastPushedWinH &&
            lastBars == bars && lastIme == ime
        ) {
            return
        }
        lastPushedWinW = winW
        lastPushedWinH = winH
        val js = "window.__ombSetInsets&&window.__ombSetInsets({top:${bars.top / density}," +
            "bottom:${bars.bottom / density},left:${bars.left / density}," +
            "right:${bars.right / density},ime:${ime.bottom / density},dpr:$density," +
            "winW:$winW,winH:$winH,mw:$multiWindowActive});"
        try {
            webView.evaluateJavascript(js, null)
        } catch (_: Throwable) {
        }
    }

    private fun windowBoundsPx(): Rect {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                return windowManager.currentWindowMetrics.bounds
            } catch (_: Throwable) {
            }
        }
        val metrics = DisplayMetrics()
        windowManager.defaultDisplay.getRealMetrics(metrics)
        return Rect(0, 0, metrics.widthPixels, metrics.heightPixels)
    }

    private fun winWidthDp(density: Float): Int {
        val bars = ViewCompat.getRootWindowInsets(rootView)?.getInsets(
            WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
        )
        val left = bars?.left ?: 0
        val right = bars?.right ?: 0
        return (((windowBoundsPx().width() - left) - right) / density).toInt().coerceAtLeast(0)
    }

    private fun winHeightDp(density: Float): Int {
        val bars = ViewCompat.getRootWindowInsets(rootView)?.getInsets(
            WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
        )
        val top = bars?.top ?: 0
        val bottom = bars?.bottom ?: 0
        return (((windowBoundsPx().height() - top) - bottom) / density).toInt().coerceAtLeast(0)
    }

    private fun pushInsetsNow(force: Boolean = true) {
        val root = ViewCompat.getRootWindowInsets(webView) ?: return
        val insets = root.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
        val ime = root.getInsets(WindowInsetsCompat.Type.ime())
        pushInsets(insets, ime, force)
    }

    // ------------------------------------------------------------------ WebView

    private fun setupWebView() {
        WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG)
        shimScript = OmbApplication.readShimSync(application)
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            mediaPlaybackRequiresUserGesture = false
            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
            builtInZoomControls = false
            displayZoomControls = false
            textZoom = 100
            cacheMode = android.webkit.WebSettings.LOAD_DEFAULT
            userAgentString = "$userAgentString OpenMausBotAndroid/${BuildConfig.VERSION_NAME}"
        }
        webView.setBackgroundColor(ContextCompat.getColor(this, R.color.omb_background))
        webView.setScrollbarFadingEnabled(true)
        bridge = AndroidOgbBridge(this, webView)
        webView.addJavascriptInterface(bridge, "OgbAndroid")
        // Native Settings entry point: window.OmbNative.openSettings(page) plus the
        // document-start redirect of the avatar menu's Settings row (see NativeSettingsEntry).
        webView.addJavascriptInterface(NativeSettingsEntry.JsInterface(this), "OmbNative")
        NativeSettingsEntry.attach(webView)
        // Native screens entry points: window.OmbScreens.open(surface) plus the
        // document-start redirect of Inbox / Automations / Plan and the injected
        // "All screens" avatar-menu row (see SurfacesEntry).
        webView.addJavascriptInterface(SurfacesEntry.JsInterface(this), "OmbScreens")
        // Free-window workspace entry: window.OmbWorkspace.open() plus the
        // injected avatar-menu row (see WorkspaceEntry).
        webView.addJavascriptInterface(WorkspaceEntry.JsInterface(this), "OmbWorkspace")
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val url = request.url
                val raw = url.toString()
                // Only the exact app backend origin may load inside this
                // authenticated WebView; every other http(s) opens externally.
                if (SandboxUrlPolicy.isExactBackendOrigin(raw, BackendClient.origins)) return false
                return when (url.scheme?.lowercase(Locale.ROOT)) {
                    "http", "https" -> {
                        openExternalUrl(raw)
                        true
                    }
                    "openmausbot", "mailto" -> try {
                        startActivity(Intent(Intent.ACTION_VIEW, url))
                        true
                    } catch (_: Throwable) {
                        true
                    }
                    else -> true // block content:, file:, intent:, data:, javascript: and unknown schemes
                }
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                super.onPageStarted(view, url, favicon)
                if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                    if (shimScript.isNotEmpty() && view != null) view.evaluateJavascript(shimScript, null)
                    // Same fallback for the native Settings entry: on WebView
                    // versions without document-start support the avatar menu's
                    // Settings row is intercepted here instead.
                    if (view != null) view.evaluateJavascript(NativeSettingsEntry.DOCUMENT_START_SCRIPT, null)
                    if (view != null) view.evaluateJavascript(SurfacesEntry.DOCUMENT_START_SCRIPT, null)
                    if (view != null) view.evaluateJavascript(WorkspaceEntry.DOCUMENT_START_SCRIPT, null)
                }
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                pushInsetsNow()
                syncSystemBarsFromPage()
                if (loaded) {
                    if (startupPanel.visibility == View.VISIBLE) {
                        startupPanel.animate().alpha(0f).setDuration(180L).withEndAction {
                            startupPanel.visibility = View.GONE
                            startupPanel.alpha = 1f
                        }.start()
                    }
                    val botId = pendingBotId
                    val threadId = pendingThreadId
                    if (botId != null || threadId != null) {
                        pendingBotId = null
                        pendingThreadId = null
                        deliverNotificationOpenRetrying(botId, threadId)
                    }
                    val share = pendingShare
                    if (share != null) {
                        pendingShare = null
                        bridge.deliverShared(share.toString())
                    }
                    workspace?.onAppPageReady()
                }
            }

            override fun onReceivedHttpError(
                view: WebView?,
                request: WebResourceRequest?,
                response: android.webkit.WebResourceResponse?,
            ) {
                if (request != null && request.isForMainFrame) {
                    if (response != null && response.statusCode == 401 && !reauthing) {
                        reauthenticate()
                    }
                }
            }

            override fun onRenderProcessGone(
                view: WebView?,
                detail: android.webkit.RenderProcessGoneDetail?,
            ): Boolean {
                Log.e(TAG, "WebView renderer gone (crashed=${detail?.didCrash()})")
                recreate()
                return true
            }
        }
        webView.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                Log.i(
                    "OMB-WebView",
                    "${message.messageLevel()} ${message.sourceId()}:${message.lineNumber()} ${message.message()}",
                )
                return true
            }

            override fun onPermissionRequest(request: PermissionRequest) {
                val wantsAudio = request.resources.contains(PermissionRequest.RESOURCE_AUDIO_CAPTURE)
                val wantsVideo = request.resources.contains(PermissionRequest.RESOURCE_VIDEO_CAPTURE)
                if (!wantsAudio || wantsVideo) {
                    request.deny()
                } else if (!hasMicPermission()) {
                    pendingPermission = request
                    micLauncher.launch(Manifest.permission.RECORD_AUDIO)
                } else {
                    request.grant(arrayOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE))
                }
            }

            override fun onShowFileChooser(
                webView: WebView,
                callback: ValueCallback<Array<Uri>>,
                params: WebChromeClient.FileChooserParams,
            ): Boolean {
                fileCallback?.onReceiveValue(null)
                fileCallback = callback
                cameraFile = null
                attachAllowMultiple = params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE
                return try {
                    showAttachmentSheet()
                    true
                } catch (t: Throwable) {
                    Log.w(TAG, "attachment sheet failed", t)
                    fileCallback = null
                    false
                }
            }
        }
        webView.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            enqueueDownload(url, userAgent, contentDisposition, mimeType)
        }
        installDocumentStartScript()
    }

    private fun showAttachmentSheet() {
        attachmentSheet?.dismiss()
        var picked = false
        val sheet = AttachmentSheet(webBackWindows.currentActivity) { mode ->
            picked = true
            pickAttachment(mode)
        }
        sheet.setOnDismissListener {
            if (attachmentSheet === sheet) {
                attachmentSheet = null
                if (!picked) {
                    fileCallback?.onReceiveValue(null)
                    fileCallback = null
                }
            }
        }
        attachmentSheet = sheet
        sheet.show()
    }

    private fun pickAttachment(mode: AttachmentSheet.Mode) {
        try {
            when (mode) {
                AttachmentSheet.Mode.CAMERA -> {
                    val intent = cameraCaptureIntent()
                    if (intent != null) {
                        launchFilePicker(intent)
                        return
                    }
                    cameraFile = null
                    launchGalleryIntent()
                }
                AttachmentSheet.Mode.GALLERY -> {
                    cameraFile = null
                    launchGalleryIntent()
                }
                AttachmentSheet.Mode.FILES -> {
                    cameraFile = null
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                    intent.addCategory(Intent.CATEGORY_OPENABLE)
                    intent.type = "*/*"
                    if (attachAllowMultiple) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    launchFilePicker(intent)
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "attachment picker failed", t)
            fileCallback?.onReceiveValue(null)
            fileCallback = null
            Toast.makeText(this, "This phone has no picker for that source.", Toast.LENGTH_SHORT).show()
        }
    }

    private fun launchGalleryIntent() {
        val intent = Intent(Intent.ACTION_GET_CONTENT)
        intent.addCategory(Intent.CATEGORY_OPENABLE)
        intent.type = "image/*"
        if (attachAllowMultiple) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        launchFilePicker(intent)
    }

    private fun cameraCaptureIntent(): Intent? {
        val resolves = try {
            packageManager.queryIntentActivities(Intent(MediaStore.ACTION_IMAGE_CAPTURE), 0).isNotEmpty()
        } catch (_: Throwable) {
            false
        }
        if (!resolves) return null
        return try {
            val folder = File(cacheDir, "captures")
            if (!folder.isDirectory) folder.mkdirs()
            val file = File(folder, "photo-${System.currentTimeMillis()}.jpg")
            cameraFile = file
            val uri = FileProvider.getUriForFile(this, DiagnosticsExporter.AUTHORITY, file)
            Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun installDocumentStartScript() {
        if (shimScript.isEmpty()) return
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            try {
                WebViewCompat.addDocumentStartJavaScript(
                    webView,
                    shimScript,
                    BackendClient.origins,
                )
            } catch (t: Throwable) {
                Log.e(TAG, "addDocumentStartJavaScript failed", t)
            }
        } else {
            Log.w(TAG, "DOCUMENT_START_SCRIPT unsupported; window.ogb will be injected on page start")
        }
        NativeSettingsEntry.installDocumentStart(webView)
        NativeChatEntry.installDocumentStart(webView)
        SurfacesEntry.installDocumentStart(webView)
        WorkspaceEntry.installDocumentStart(webView)
    }

    // ------------------------------------------------------------------- status

    private fun render(status: HarnessStatus) {
        startupStatus.text = if (status.message.isBlank()) status.phase.wire else status.message
        startupLog.text = status.logs.takeLast(7).joinToString("\n")
        startupLogScroll.post { startupLogScroll.fullScroll(View.FOCUS_DOWN) }
        when (status.phase) {
            HarnessPhase.EXTRACTING -> {
                startupProgress.visibility = View.VISIBLE
                startupProgress.isIndeterminate = status.progress < 0
                if (status.progress >= 0) startupProgress.progress = status.progress
                startupRetry.visibility = View.GONE
            }
            HarnessPhase.STARTING, HarnessPhase.STARTING_SERVER -> {
                startupProgress.visibility = View.VISIBLE
                startupProgress.isIndeterminate = true
                startupRetry.visibility = if (status.retryable) View.VISIBLE else View.GONE
            }
            HarnessPhase.READY -> {
                startupProgress.visibility = View.GONE
                startupRetry.visibility = View.GONE
                if (!loaded && !connecting) {
                    connecting = true
                    connect()
                }
            }
            HarnessPhase.ERROR -> {
                connecting = false
                startupPanel.visibility = View.VISIBLE
                startupProgress.visibility = View.GONE
                startupRetry.visibility = View.VISIBLE
            }
            HarnessPhase.STOPPED -> {
                startupPanel.visibility = View.VISIBLE
                startupProgress.visibility = View.GONE
                startupRetry.visibility = View.VISIBLE
            }
        }
    }

    private fun connect() {
        Thread({
            try {
                val token = BackendClient.ensureToken(this)
                runOnUiThread {
                    BackendClient.applyWebCookie(this, token)
                    startupStatus.text = "Loading interface…"
                    loadApp()
                }
            } catch (t: Throwable) {
                Log.e(TAG, "loopback sign-in failed", t)
                runOnUiThread {
                    connecting = false
                    startupStatus.text = "Could not sign this page in: ${t.message}"
                    startupRetry.visibility = View.VISIBLE
                }
            }
        }, "omb-signin").start()
    }

    private fun probeHealthInBackground() {
        Thread({
            try {
                val health = BackendClient.health()
                if (health?.optString("app") == "openmausbot") {
                    HarnessStatusBus.publish(
                        this,
                        HarnessStatus(
                            phase = HarnessPhase.READY,
                            message = "Ready · 127.0.0.1:${BackendClient.PORT}",
                            pid = health.optInt("pid", -1),
                        ),
                    )
                }
            } catch (_: Throwable) {
            }
        }, "omb-health-probe").start()
    }

    private fun reauthenticate() {
        reauthing = true
        Thread({
            try {
                val token = BackendClient.ensureToken(this, true)
                runOnUiThread {
                    BackendClient.applyWebCookie(this, token)
                    webView.reload()
                }
            } catch (t: Throwable) {
                Log.e(TAG, "re-sign-in failed", t)
            } finally {
                reauthing = false
            }
        }, "omb-reauth").start()
    }

    private fun loadApp() {
        if (loaded) return
        loaded = true
        webView.visibility = View.VISIBLE
        nativeShell?.refresh()
        webView.loadUrl("${BackendClient.BASE}/")
    }

    // -------------------------------------------------------- predictive back

    fun setInAppBackAvailable(available: Boolean) {
        lastInAppBackAvailable = available
        // While a workspace panel owns the screen its own back callback handles
        // the gesture; the page's predictive preview would otherwise animate a
        // snapshot of a surface that is not the topmost one.
        val effective = available && workspace?.isOpen != true
        if (::predictiveBack.isInitialized) predictiveBack.setAvailable(effective)
        nativeShell?.refresh()
    }

    internal fun refreshWebWindowBars() = syncSystemBarsFromPage()

    private fun installEdgeSwipe() {
        var downX = 0f
        var downY = 0f
        var trackingDrawer = false
        var systemEdgeTouch = false
        webView.setOnTouchListener { view, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    val edges = ViewCompat.getRootWindowInsets(view)
                        ?.getInsets(WindowInsetsCompat.Type.systemGestures()) ?: androidx.core.graphics.Insets.NONE
                    // Let the system decide the edge gesture before the WebView
                    // can dismiss a popover through its outside-pointer handler.
                    systemEdgeTouch = predictiveBack.isEnabled &&
                        (event.x < edges.left || event.x >= view.width - edges.right)
                    trackingDrawer = !systemEdgeTouch && event.x >= edges.left && event.x <= dpToPx(24)
                    downX = event.x
                    downY = event.y
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    trackingDrawer = false
                    systemEdgeTouch = false
                    // Never swallow the gesture: consuming edge touches here made
                    // taps near the left/right screen edge need several tries.
                    // The system still gets the edge gesture; the WebView keeps
                    // getting normal taps.
                    return@setOnTouchListener false
                }
                MotionEvent.ACTION_MOVE -> {
                    if (systemEdgeTouch) predictiveBack.trackEdgeTouch(event.rawX)
                    if (trackingDrawer && event.x - downX > dpToPx(54) && abs(event.y - downY) < dpToPx(70)) {
                        trackingDrawer = false
                        haptic("tap")
                        webView.evaluateJavascript("window.__ombOpenSidebar?.()", null)
                    }
                }
            }
            // Always let the WebView handle the touch stream. Consuming it here
            // (to protect popovers during edge swipes) also ate taps in the edge
            // strip, which felt like buttons needing multiple taps.
            false
        }
    }

    private fun dpToPx(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    // ----------------------------------------------------------- system bars

    private fun syncSystemBarsFromPage() {
        try {
            webView.evaluateJavascript(
                "(function(){try{var cs=getComputedStyle(document.documentElement);" +
                    "var body=getComputedStyle(document.body);" +
                    "var app=(cs.getPropertyValue('--color-app')||'').trim()||body.backgroundColor;" +
                    "var light=((cs.getPropertyValue('--code-color-scheme')||'').toLowerCase().indexOf('light')>=0);" +
                    "var m=/rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)/i.exec(app);" +
                    "var hex='#141414';if(m){hex='#';for(var i=1;i<=3;i++){var v=parseInt(m[i],10).toString(16);" +
                    "hex+=(v.length<2?'0':'')+v}}return {bg:hex,light:light};}catch(e){return null}})()",
            ) { raw ->
                if (raw != null) {
                    try {
                        if (raw != "null") {
                            val json = JSONObject(raw)
                            applySystemBars(json.optString("bg"), json.optBoolean("light", false))
                        }
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (_: Throwable) {
        }
    }

    fun applySystemBars(background: String?, light: Boolean) {
        val color = parseCssColor(background) ?: Color.rgb(20, 20, 20)
        try {
            val window = if (::webBackWindows.isInitialized) webBackWindows.currentActivity.window else this.window
            // The window background is what the system draws for the frame
            // before the WebView (or a re-attached WebView) paints; leaving the
            // manifest's fixed ink there flashed black on a light skin.
            window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(color))
            window.statusBarColor = color
            window.navigationBarColor = color
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                window.isNavigationBarContrastEnforced = false
            }
            val controller = WindowInsetsControllerCompat(window, webView)
            controller.isAppearanceLightStatusBars = light
            controller.isAppearanceLightNavigationBars = light
            nativeShell?.setPageColors(color, light)
        } catch (_: Throwable) {
        }
    }

    private fun parseCssColor(value: String?): Int? {
        val text = value?.trim() ?: ""
        if (text.isEmpty()) return null
        return try {
            if (text.startsWith("#")) {
                Color.parseColor(text)
            } else {
                val match = Regex("rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)").find(text)
                if (match == null) {
                    null
                } else {
                    Color.rgb(
                        match.groupValues[1].toInt(),
                        match.groupValues[2].toInt(),
                        match.groupValues[3].toInt(),
                    )
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    // ------------------------------------------------------------ snap & ask

    fun snapAndAsk(fromGallery: Boolean = false) {
        if (snapBusy) return
        val workspace = WorkspaceStore(this).active()
        val folder = File(workspace.dir, "captures")
        if (!folder.isDirectory && !folder.mkdirs()) {
            Toast.makeText(this, "Could not create the capture folder.", Toast.LENGTH_SHORT).show()
            return
        }
        val target = File(folder, "snap-${System.currentTimeMillis()}.jpg")
        snapTargetFile = target
        snapBusy = true
        val intent = if (fromGallery) null else cameraIntentFor(target)
        if (intent != null) {
            try {
                snapLauncher.launch(intent)
                haptic("tap")
                return
            } catch (t: Throwable) {
                Log.w(TAG, "camera launch failed", t)
            }
        }
        val gallery = Intent(Intent.ACTION_GET_CONTENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
        }
        try {
            snapLauncher.launch(Intent.createChooser(gallery, getString(R.string.snap_sheet_title)))
            haptic("tap")
        } catch (t: Throwable) {
            Log.w(TAG, "gallery launch failed", t)
            snapBusy = false
            snapTargetFile = null
            Toast.makeText(this, "Neither Camera nor Photos is available.", Toast.LENGTH_SHORT).show()
        }
    }

    private fun cameraIntentFor(target: File): Intent? {
        val resolves = try {
            packageManager.queryIntentActivities(Intent(MediaStore.ACTION_IMAGE_CAPTURE), 0).isNotEmpty()
        } catch (_: Throwable) {
            false
        }
        if (!resolves) return null
        return try {
            val uri = FileProvider.getUriForFile(this, DiagnosticsExporter.AUTHORITY, target)
            Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "camera intent failed", t)
            null
        }
    }

    private fun showSnapSheet(photo: File) {
        snapSheet?.dismiss()
        val sheet = SnapAskSheet(webBackWindows.currentActivity, photo, ::requestMicPermission) { prompt, send -> injectSnap(photo, prompt, send) }
        sheet.setOnDismissListener {
            if (snapSheet === sheet) snapSheet = null
        }
        snapSheet = sheet
        try {
            sheet.show()
        } catch (t: Throwable) {
            Log.w(TAG, "snap sheet failed", t)
            snapSheet = null
        }
    }

    private fun injectSnap(photo: File, prompt: String, send: Boolean) {
        Thread({
            val base64 = try {
                Base64.encodeToString(photo.readBytes(), Base64.NO_WRAP)
            } catch (t: Throwable) {
                Log.w(TAG, "photo encode failed", t)
                null
            }
            if (base64 == null) {
                runOnUiThread {
                    Toast.makeText(this, "Could not read the photo.", Toast.LENGTH_SHORT).show()
                }
            } else {
                val script = "(function(){try{if(!window.__ombAttachSnap){" +
                    "OgbAndroid.snapResult(false,'bridge missing');return false}" +
                    "Promise.resolve(window.__ombAttachSnap(" + JSONObject.quote(base64) +
                    ",'image/jpeg'," + JSONObject.quote(photo.name) +
                    "," + JSONObject.quote(prompt) + "," + send + ")).then(function(r){" +
                    "OgbAndroid.snapResult(true,r||" +
                    JSONObject.quote(if (send) "Photo and prompt sent" else "Photo attached · prompt filled") +
                    ")}).catch(function(e){OgbAndroid.snapResult(false,String(e&&e.message||e))});" +
                    "return true}catch(e){OgbAndroid.snapResult(false,String(e&&e.message||e));" +
                    "return false}})()"
                runOnUiThread {
                    try {
                        webView.evaluateJavascript(script, null)
                    } catch (_: Throwable) {
                    }
                }
            }
        }, "omb-snap-inject").start()
    }

    fun startDockDictation() {
        haptic("tap")
        try {
            webView.evaluateJavascript("window.__ombStartDictation&&window.__ombStartDictation();", null)
        } catch (_: Throwable) {
        }
    }

    private fun handleActionIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.getStringExtra(EXTRA_ACTION)
        if (action != null) {
            intent.removeExtra(EXTRA_ACTION)
            if (action == "snap_and_ask") {
                rootView.post { snapAndAsk(false) }
            } else if (action == SurfacesActivity.ACTION_OPEN_WEB_SURFACE) {
                val surface = intent.getStringExtra(SurfacesActivity.EXTRA_WEB_SURFACE)
                intent.removeExtra(SurfacesActivity.EXTRA_WEB_SURFACE)
                rootView.post { openWebSurface(surface) }
            }
        }
        if (BuildConfig.DEBUG) {
            val test = intent.getStringExtra(EXTRA_TEST_SNAP)
            if (test != null) {
                intent.removeExtra(EXTRA_TEST_SNAP)
                val file = File(filesDir, test)
                if (file.isFile) {
                    rootView.post { showSnapSheet(file) }
                }
            }
        }
    }

    // ------------------------------------------------------- bridge helpers

    fun pickFolder(callback: (String?) -> Unit) {
        folderCallback?.invoke(null)
        folderCallback = callback
        try {
            folderLauncher.launch(null)
        } catch (_: Throwable) {
            folderCallback = null
            callback(null)
        }
    }

    fun importFiles(callback: (JSONObject) -> Unit) {
        pendingImport?.invoke(JSONObject().put("count", 0))
        pendingImport = callback
        try {
            importLauncher.launch(arrayOf("*/*"))
        } catch (_: Throwable) {
            pendingImport = null
            callback(JSONObject().put("count", 0).put("error", "The file picker is unavailable."))
        }
    }

    fun saveFile(sourcePath: String, callback: (String?) -> Unit) {
        val file = File(sourcePath)
        if (!file.isFile) {
            callback(null)
            return
        }
        pendingSave?.invoke(null)
        pendingSave = callback
        pendingSaveSource = file
        try {
            saveLauncher.launch(file.name)
        } catch (_: Throwable) {
            pendingSave = null
            pendingSaveSource = null
            callback(null)
        }
    }

    fun exportDiagnostics(callback: (String?) -> Unit) {
        Thread({
            val path = DiagnosticsExporter.exportAndShare(this)
            runOnUiThread { callback(path) }
        }, "omb-diagnostics").start()
    }

    fun confirm(message: String, callback: (Boolean) -> Unit) {
        var answered = false
        com.google.android.material.dialog.MaterialAlertDialogBuilder(webBackWindows.currentActivity)
            .setMessage(message)
            .setPositiveButton(android.R.string.ok) { _, _ ->
                if (!answered) {
                    answered = true
                    callback(true)
                }
            }
            .setNegativeButton(android.R.string.cancel) { _, _ ->
                if (!answered) {
                    answered = true
                    callback(false)
                }
            }
            .setOnCancelListener {
                if (!answered) {
                    answered = true
                    callback(false)
                }
            }
            .show()
            .enablePredictiveDismiss()
    }

    fun copyText(text: String): Boolean = try {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(ClipData.newPlainText("OpenMausBot", text))
        true
    } catch (_: Throwable) {
        false
    }

    fun openExternalUrl(url: String): Boolean {
        return try {
            if (!SandboxUrlPolicy.isHttpUrl(url)) return false
            // Hand only ordinary public links to the system browser: never
            // loopback/own services or metadata addresses from a page/card.
            if (SandboxUrlPolicy.virtualWebRefusal(url, BrowserBridge.ownPorts()) != null) return false
            val uri = Uri.parse(url)
            startActivity(Intent(Intent.ACTION_VIEW, uri))
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun hasMicPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    fun requestMicPermission(callback: (Boolean) -> Unit) {
        if (hasMicPermission()) {
            callback(true)
            return
        }
        micCallback?.invoke(false)
        micCallback = callback
        // A chat thread runs in its own WebBackActivity window; a permission
        // dialog requested from the stopped MainActivity never shows and its
        // result is lost, which left dictation stuck on "unavailable".
        val current = if (::webBackWindows.isInitialized) webBackWindows.currentActivity else this
        if (current is WebBackActivity) {
            current.requestMicPermission { granted ->
                val pending = micCallback
                micCallback = null
                pending?.invoke(granted)
            }
            // Safety net: never leave dictation waiting forever.
            webView.postDelayed({
                val pending = micCallback
                if (pending === callback) {
                    micCallback = null
                    pending.invoke(false)
                }
            }, 20_000)
            return
        }
        micLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    fun openChatBrowserPanes(urls: List<String>): Boolean {
        return chatBrowserSplit?.openPanes(urls) ?: false
    }

    fun openAppSettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (t: Throwable) {
            Log.w(TAG, "cannot open app settings", t)
        }
    }

    fun openControlPanel() {
        try {
            returningFromNativeSurface = true
            val source = webBackWindows.currentActivity
            source.startActivity(
                Intent(source, ControlCenterActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP),
            )
            source.overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
        } catch (t: Throwable) {
            Log.w(TAG, "cannot open the control panel", t)
        }
    }

    /** Opens the native Settings shell; the web avatar menu and the bridge call this. */
    internal fun openNativeSettings(page: String? = null) {
        try {
            returningFromNativeSurface = true
            val source = if (::webBackWindows.isInitialized) webBackWindows.currentActivity else this
            source.startActivity(SettingsActivity.intent(source, page))
            source.overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
        } catch (t: Throwable) {
            Log.w(TAG, "cannot open native settings", t)
        }
    }

    /** Opens one of the native screens; the web page and bridge call this. */
    internal fun openNativeSurface(surface: String? = null) {
        try {
            returningFromNativeSurface = true
            val source = if (::webBackWindows.isInitialized) webBackWindows.currentActivity else this
            source.startActivity(SurfacesActivity.intent(source, surface))
            source.overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
        } catch (t: Throwable) {
            Log.w(TAG, "cannot open native screens", t)
        }
    }

    // ------------------------------------------------------------- workspace

    /** Opens the free-window workspace (the OmbWorkspace JS hook and large-screen trigger). */
    fun openWorkspace() {
        if (workspace == null) {
            Toast.makeText(this, getString(R.string.workspace_unavailable), Toast.LENGTH_SHORT).show()
            return
        }
        workspace?.requestOpen()
    }

    fun closeWorkspace() {
        workspace?.requestClose()
    }

    internal fun isWorkspaceOpen(): Boolean = workspace?.isOpen == true

    /** True while a workspace window may safely paint async content. */
    internal fun isWorkspaceContentVisible(): Boolean = workspace?.isOpen == true

    internal fun workspaceWebView(): WebView = webView

    internal fun isWorkspaceLoaded(): Boolean = loaded

    internal fun lastInAppBackAvailable(): Boolean = lastInAppBackAvailable

    /** The activity that currently owns the live WebView (a native back window can take it). */
    internal fun workspaceForegroundActivity(): Activity =
        if (::webBackWindows.isInitialized) webBackWindows.currentActivity else this

    /** Opens a chat thread in the live app; used by the Inbox window. */
    internal fun openThreadTarget(botId: String?, threadId: String?) {
        if (botId.isNullOrBlank() && threadId.isNullOrBlank()) return
        if (loaded) {
            bridge.deliverNotificationOpen(botId, threadId)
        } else {
            pendingBotId = botId
            pendingThreadId = threadId
        }
    }

    private fun handleWorkspaceIntent(intent: Intent?) {
        if (intent == null) return
        if (!intent.getBooleanExtra(EXTRA_WORKSPACE, false)) return
        intent.removeExtra(EXTRA_WORKSPACE)
        rootView.post { workspace?.requestOpen() }
    }

    /**
     * Returns to the live WebView and opens a surface that only exists there.
     * Today that is the Automations editor; the web app has no public route, so
     * this clicks the same avatar-menu row a person would use.
     */
    internal fun openWebSurface(surface: String?) {
        val key = surface?.trim().orEmpty()
        if (key.isEmpty()) return
        val script = when (key) {
            "routines", "automations" -> """
                (function () {
                  try {
                    if (!window.__ombOpenWebRoutines) {
                      window.__ombOpenWebRoutines = true;
                      window.__ombAllowWebSurfaces = true;
                      setTimeout(function () { window.__ombAllowWebSurfaces = false; }, 2500);
                      var tries = 0;
                      function step() {
                        try {
                          var item = document.querySelector('[role="menu"][aria-label="You"] [data-menu-key="automations"]');
                          if (item) { item.click(); window.__ombOpenWebRoutines = false; return; }
                          var you = null;
                          var buttons = document.querySelectorAll('button[aria-label]');
                          for (var i = 0; i < buttons.length; i += 1) {
                            var label = (buttons[i].getAttribute('aria-label') || '').trim();
                            if (label === 'You' || label === '你') { you = buttons[i]; break; }
                          }
                          if (you) you.click();
                        } catch (e) {}
                        if (tries < 12) { tries += 1; setTimeout(step, 220); }
                        else { window.__ombOpenWebRoutines = false; }
                      }
                      step();
                    }
                    return 'ok';
                  } catch (e) { return 'err'; }
                })()
            """.trimIndent()
            else -> """
                (function () { try { window.__ombShowHome && window.__ombShowHome(); return 'ok'; } catch (e) { return 'err'; } })()
            """.trimIndent()
        }
        try {
            webView.evaluateJavascript(script, null)
        } catch (_: Throwable) {
        }
    }

    fun haptic(kind: String?): Boolean {
        return try {
            val constant = when (kind) {
                "reject" -> HapticFeedbackConstants.REJECT
                "long" -> HapticFeedbackConstants.LONG_PRESS
                "keyboard" -> HapticFeedbackConstants.KEYBOARD_TAP
                "confirm" -> HapticFeedbackConstants.CONFIRM
                else -> HapticFeedbackConstants.VIRTUAL_KEY
            }
            rootView.performHapticFeedback(constant)
        } catch (_: Throwable) {
            false
        }
    }

    fun applySkin(skin: String?): Boolean {
        val name = skin?.trim()?.lowercase(Locale.US) ?: return false
        val lightSkins = setOf(
            "atelier", "lagoon", "linen", "daylight", "meadow", "pop", "light", "paper", "day", "white",
        )
        val dark = if (lightSkins.contains(name)) {
            false
        } else {
            val skinColor = parseSkinColor(name)
            val light = skinColor != null && Color.luminance(skinColor) >= 0.45f
            !light
        }
        val color = parseSkinColor(name) ?: when (name) {
            "halloween" -> Color.rgb(23, 15, 26)
            "aurora" -> Color.rgb(5, 8, 10)
            "diwali" -> Color.rgb(15, 16, 32)
            "lagoon" -> Color.rgb(242, 245, 246)
            "meadow" -> Color.rgb(245, 249, 243)
            "purple" -> Color.rgb(24, 14, 38)
            "atelier" -> Color.rgb(244, 240, 232)
            "foundry" -> Color.rgb(20, 16, 13)
            "pop" -> Color.rgb(255, 248, 231)
            "red" -> Color.rgb(36, 14, 18)
            "blue" -> Color.rgb(14, 26, 43)
            "dusk" -> Color.rgb(22, 16, 26)
            "green" -> Color.rgb(10, 32, 24)
            "graphite" -> Color.rgb(20, 21, 24)
            "linen" -> Color.rgb(246, 244, 239)
            "daylight" -> Color.rgb(250, 250, 250)
            else -> Color.rgb(11, 11, 13)
        }
        return try {
            window.statusBarColor = color
            window.navigationBarColor = color
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                window.isNavigationBarContrastEnforced = false
            }
            val controller = WindowInsetsControllerCompat(window, rootView)
            controller.isAppearanceLightStatusBars = !dark
            controller.isAppearanceLightNavigationBars = !dark
            nativeShell?.setPageColors(color, !dark)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun parseSkinColor(value: String): Int? = try {
        if (value.startsWith("#") && (value.length == 7 || value.length == 9)) {
            Color.parseColor(value)
        } else {
            null
        }
    } catch (_: Throwable) {
        null
    }

    // --------------------------------------------------------------- speech

    fun speechStart(endpointMs: Long, done: (Boolean) -> Unit) {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            bridge.emitSpeechEnd(JSONObject().put("code", 1).put("reason", "dictation-disabled").toString())
            done(false)
            return
        }
        requestMicPermission { granted ->
            if (!granted) {
                bridge.emitSpeechEnd(
                    JSONObject().put("code", 1).put("reason", "speech-not-authorized").toString(),
                )
                done(false)
                return@requestMicPermission
            }
            runOnUiThread {
                speechStopInternal(false)
                speechEndpointMs = endpointMs
                speechFinal = false
                val recognizer = SpeechRecognizer.createSpeechRecognizer(this)
                speechRecognizer = recognizer
                recognizer.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) = Unit

                    override fun onBeginningOfSpeech() = Unit

                    override fun onRmsChanged(rmsdB: Float) = Unit

                    override fun onBufferReceived(buffer: ByteArray?) = Unit

                    override fun onEndOfSpeech() = Unit

                    override fun onPartialResults(partialResults: Bundle?) {
                        val text = firstResult(partialResults) ?: return
                        bridge.emitSpeechTranscript(
                            JSONObject().put("partial", true).put("text", text).toString(),
                        )
                    }

                    override fun onResults(results: Bundle?) {
                        val text = firstResult(results)
                        if (!text.isNullOrBlank()) {
                            bridge.emitSpeechTranscript(
                                JSONObject().put("partial", false).put("text", text).toString(),
                            )
                        }
                        if (speechEndpointMs > 0 && !speechFinal) {
                            speechFinal = true
                            speechStopInternal(true)
                        }
                    }

                    override fun onError(error: Int) {
                        if (speechFinal) return
                        speechFinal = true
                        speechStopInternal(false)
                        bridge.emitSpeechEnd(
                            JSONObject()
                                .put("code", 1)
                                .put("reason", reasonOf(error))
                                .put("message", messageOf(error))
                                .toString(),
                        )
                    }

                    override fun onEvent(eventType: Int, params: Bundle?) = Unit
                })
                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
                if (endpointMs > 0) {
                    intent.putExtra("android.speech.extras.SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS", endpointMs)
                    intent.putExtra("android.speech.extras.SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS", endpointMs)
                }
                try {
                    recognizer.startListening(intent)
                    done(true)
                } catch (t: Throwable) {
                    Log.w(TAG, "speech recognizer refused to start", t)
                    speechStopInternal(false)
                    bridge.emitSpeechEnd(
                        JSONObject().put("code", 1).put("reason", "dictation-disabled").toString(),
                    )
                    done(false)
                }
            }
        }
    }

    fun speechStop() {
        runOnUiThread { speechStopInternal(false) }
    }

    fun speechFinish() {
        runOnUiThread {
            try {
                speechRecognizer?.stopListening()
            } catch (_: Throwable) {
            }
        }
    }

    private fun speechStopInternal(emitEnd: Boolean) {
        val recognizer = speechRecognizer
        speechRecognizer = null
        if (recognizer != null) {
            try {
                recognizer.stopListening()
                recognizer.cancel()
                recognizer.destroy()
            } catch (_: Throwable) {
            }
        }
        if (emitEnd && !speechFinal) {
            speechFinal = true
            bridge.emitSpeechEnd(JSONObject().put("code", 0).put("reason", "end").toString())
        }
    }

    private fun firstResult(bundle: Bundle?): String? =
        bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()

    private fun reasonOf(error: Int): String = when (error) {
        1, 2 -> "network"
        3 -> "audio"
        4 -> "server"
        5 -> "client"
        6 -> "speech-timeout"
        7 -> "no-match"
        8 -> "busy"
        9 -> "speech-not-authorized"
        else -> "recognition-error"
    }

    private fun messageOf(error: Int): String = when (error) {
        1, 2 -> "Speech recognition needs a network connection."
        3 -> "The microphone could not be read."
        4, 5 -> "Speech recognition stopped."
        6 -> "No speech was heard."
        7 -> "No speech was recognised."
        8 -> "The recognizer is busy; try again."
        9 -> "Allow microphone access in Settings to dictate."
        else -> "Speech recognition stopped."
    }

    private fun deliverNotificationTarget(intent: Intent?) {
        if (intent == null) return
        val botId = intent.getStringExtra(NotificationHelper.EXTRA_BOT_ID)
        val threadId = intent.getStringExtra(NotificationHelper.EXTRA_THREAD_ID)
        if (botId == null && threadId == null) return
        intent.removeExtra(NotificationHelper.EXTRA_BOT_ID)
        intent.removeExtra(NotificationHelper.EXTRA_THREAD_ID)
        pendingBotId = botId
        pendingThreadId = threadId
        if (loaded) {
            bridge.deliverNotificationOpen(pendingBotId, pendingThreadId)
            pendingBotId = null
            pendingThreadId = null
        }
    }

    /** ACTION_SEND / ACTION_SEND_MULTIPLE: copy files into the active workspace and hand text to the page. */
    private fun handleShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        val text = intent.getStringExtra(Intent.EXTRA_TEXT).orEmpty()
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty()
        val uris = mutableListOf<Uri>()
        if (action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::addAll)
            intent.clipData?.let { clip ->
                for (index in 0 until clip.itemCount) clip.getItemAt(index)?.uri?.let(uris::add)
            }
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::add)
            intent.clipData?.let { clip ->
                for (index in 0 until clip.itemCount) clip.getItemAt(index)?.uri?.let(uris::add)
            }
        }
        intent.action = null
        intent.removeExtra(Intent.EXTRA_TEXT)
        intent.removeExtra(Intent.EXTRA_STREAM)

        Thread({
            val imported = if (uris.isEmpty()) JSONObject().put("count", 0) else WorkspaceStore(this).importShared(uris)
            val payload = JSONObject().apply {
                put("text", text)
                put("subject", subject)
                put("files", imported.optJSONArray("paths") ?: org.json.JSONArray())
            }
            runOnUiThread {
                Toast.makeText(this, if (imported.optInt("count") > 0) "Saved to the shared inbox" else "Shared with OpenMausBot", Toast.LENGTH_SHORT).show()
                if (loaded) bridge.deliverShared(payload.toString()) else pendingShare = payload
            }
        }, "omb-share").start()
    }

    private fun maybeRequestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        notificationLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    // ------------------------------------------------------------- downloads

    private fun enqueueDownload(url: String, userAgent: String, contentDisposition: String, mimeType: String) {
        if (!SandboxUrlPolicy.isHttpUrl(url)) {
            Toast.makeText(this, "This download is not supported on Android.", Toast.LENGTH_SHORT).show()
            return
        }
        // The loopback owner cookie is attached only to the exact backend
        // origin. It is fetched without following redirects so a hosting
        // redirect can never carry the cookie to another origin.
        val backendOrigin = SandboxUrlPolicy.isLoopbackBackendOrigin(url, BackendClient.PORT) &&
            SandboxUrlPolicy.downloadCookieAllowed(url, BackendClient.origins)
        if (backendOrigin) {
            startLoopbackDownload(url, userAgent, contentDisposition, mimeType)
            return
        }
        try {
            val name = android.webkit.URLUtil.guessFileName(url, contentDisposition, mimeType)
            val request = DownloadManager.Request(Uri.parse(url))
                .setTitle(name)
                .setMimeType(mimeType)
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name)
            if (userAgent.isNotBlank()) request.addRequestHeader("User-Agent", userAgent)
            // Never attach the app's loopback owner session to external URLs.
            val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
            manager.enqueue(request)
            Toast.makeText(this, "Downloading $name", Toast.LENGTH_SHORT).show()
        } catch (t: Throwable) {
            Log.w(TAG, "download failed", t)
            Toast.makeText(this, "Could not start the download.", Toast.LENGTH_SHORT).show()
        }
    }

    /** Authenticated backend download: exact loopback origin, no redirects. */
    private fun startLoopbackDownload(url: String, userAgent: String, contentDisposition: String, mimeType: String) {
        if (!SandboxUrlPolicy.isExactBackendOrigin(url, BackendClient.origins)) {
            Toast.makeText(this, "Could not start the download.", Toast.LENGTH_SHORT).show()
            return
        }
        val cookie = BackendClient.cookieHeader(this)
        val name = android.webkit.URLUtil.guessFileName(url, contentDisposition, mimeType)
        Toast.makeText(this, "Downloading $name", Toast.LENGTH_SHORT).show()
        Thread({
            var connection: HttpURLConnection? = null
            try {
                connection = (URL(url).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 15_000
                    readTimeout = 60_000
                    useCaches = false
                    if (!cookie.isNullOrBlank()) setRequestProperty("Cookie", cookie)
                    if (userAgent.isNotBlank()) setRequestProperty("User-Agent", userAgent)
                }
                val code = connection.responseCode
                if (code !in 200..299) throw IOException("HTTP $code")
                val resolvedMime = connection.contentType?.substringBefore(';')?.trim()?.takeIf { it.isNotBlank() } ?: mimeType
                connection.inputStream.use { input ->
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val values = ContentValues().apply {
                            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                            put(MediaStore.MediaColumns.MIME_TYPE, resolvedMime)
                            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                            put(MediaStore.MediaColumns.IS_PENDING, 1)
                        }
                        val target = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                            ?: throw IOException("cannot create download entry")
                        try {
                            val output = contentResolver.openOutputStream(target) ?: throw IOException("cannot open download output")
                            output.use { input.copyTo(it) }
                            val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                            contentResolver.update(target, done, null, null)
                        } catch (t: Throwable) {
                            runCatching { contentResolver.delete(target, null, null) }
                            throw t
                        }
                    } else {
                        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).apply { mkdirs() }
                        val file = File(dir, name)
                        file.outputStream().use { input.copyTo(it) }
                        MediaScannerConnection.scanFile(applicationContext, arrayOf(file.absolutePath), arrayOf(resolvedMime), null)
                    }
                }
                runOnUiThread { Toast.makeText(this, "Downloaded $name", Toast.LENGTH_SHORT).show() }
            } catch (t: Throwable) {
                Log.w(TAG, "loopback download failed", t)
                runOnUiThread { Toast.makeText(this, "Could not start the download.", Toast.LENGTH_SHORT).show() }
            } finally {
                connection?.disconnect()
            }
        }, "omb-loopback-download").start()
    }

    // ----------------------------------------------------------- folder URIs

    /** SAF tree URI -> a real path the server's file tools can use; null for providers with no filesystem path. */
    private fun treeUriToPath(uri: Uri): String? {
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: Throwable) {
        }
        if (uri.authority != "com.android.externalstorage.documents") {
            Log.w(TAG, "folder provider ${uri.authority} has no filesystem path")
            return null
        }
        val documentId = try {
            DocumentsContract.getTreeDocumentId(uri)
        } catch (_: Throwable) {
            return null
        }
        val parts = documentId.split(":", limit = 2)
        val volume = parts[0]
        val relative = parts.getOrElse(1) { "" }
        val base = when (volume) {
            "primary" -> Environment.getExternalStorageDirectory()
            "home" -> Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
            else -> File("/storage/$volume")
        }
        val folder = if (relative.isBlank()) base else File(base, relative)
        return if (folder.isDirectory) folder.absolutePath else null
    }

    companion object {
        /** Flip to true once the native bar matches the web header (look and controls). */
        internal const val NATIVE_SHELL_ENABLED = false

        /** The old all-surfaces workspace; replaced by the chat + browser split. */
        internal const val WORKSPACE_ENABLED = false

        /** Chat + browser curtain; disabled after phone black-screen/crash reports. */
        internal const val CURTAIN_ENABLED = false

        const val TAG = "OMB-Main"
        const val UI_PREFS = "omb_ui"
        const val PREF_CONTROL_PILL = "control_pill"
        const val PREF_DOCK = "edge_dock"
        const val PREF_DOCK_AUTODIM = "edge_dock_autodim"
        const val EXTRA_ACTION = "omb_action"

        /** A cold page can miss the first notification-open delivery (see above). */
        internal val NOTIFICATION_RETRY_MS = longArrayOf(800L, 2_500L)
        const val EXTRA_TEST_SNAP = "omb_snap_image"
        const val EXTRA_WORKSPACE = "omb_workspace"
    }
}
