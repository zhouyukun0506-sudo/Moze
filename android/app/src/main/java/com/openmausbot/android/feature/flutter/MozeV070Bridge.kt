package com.openmausbot.android.feature.flutter

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.openmausbot.android.BackendClient
import com.openmausbot.android.RemoteComputerFailure
import com.openmausbot.android.RemoteComputerLink
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.lang.ref.WeakReference
import java.security.MessageDigest
import java.util.UUID

/**
 * Dispatcher for all v070 platform methods. Long I/O runs off the UI thread;
 * MethodChannel results are always delivered on the main thread.
 */
object MozeV070Bridge {
    const val REQUEST_V070_PICK = 7830
    const val REQUEST_V070_DIRECTORY = 7831
    const val REQUEST_V070_CALENDAR = 7832
    const val REQUEST_V070_SPEECH_PERMISSION = 7833
    const val REQUEST_V070_REMINDER_PERMISSION = 7834

    private var activityRef: WeakReference<FlutterHomeActivity>? = null
    private var eventSink: EventChannel.EventSink? = null
    private val pendingEvents = ArrayDeque<Map<String, Any?>>()
    private var pendingPick: MethodChannel.Result? = null
    private var pendingDir: MethodChannel.Result? = null
    private var pendingDirPurpose: String = "watch"
    var pendingSpeechPermission: MethodChannel.Result? = null
    private var pendingCalendar: MethodChannel.Result? = null
    private var pendingReminderPermission: MethodChannel.Result? = null
    private var audioReceiver: BroadcastReceiver? = null
    private var audioRegistered = false

    fun currentActivity(): FlutterHomeActivity? = activityRef?.get()

    fun attach(activity: FlutterHomeActivity) {
        activityRef = WeakReference(activity)
        registerAudioReceiver(activity)
    }

    fun onEventListen(sink: EventChannel.EventSink) {
        eventSink = sink
        while (pendingEvents.isNotEmpty()) {
            runCatching { sink.success(pendingEvents.removeFirst()) }
        }
    }

    fun onEventCancel() { eventSink = null }

    fun emitEvent(event: Map<String, Any?>) {
        val sink = eventSink
        if (sink != null) {
            runCatching { sink.success(event) }
            return
        }
        pendingEvents.addLast(event)
        while (pendingEvents.size > 256) pendingEvents.removeFirst()
    }

    private fun registerAudioReceiver(activity: FlutterHomeActivity) {
        if (audioRegistered) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    AudioManager.ACTION_AUDIO_BECOMING_NOISY ->
                        MozeV070Voice.onRouteLost(currentActivity(), "headset")
                    Intent.ACTION_SCREEN_OFF ->
                        MozeV070Voice.onRouteLost(currentActivity(), "lock")
                    Intent.ACTION_HEADSET_PLUG -> {
                        if (intent.getIntExtra("state", 1) == 0) {
                            MozeV070Voice.onRouteLost(currentActivity(), "headset")
                        }
                    }
                    android.bluetooth.BluetoothAdapter.ACTION_CONNECTION_STATE_CHANGED -> {
                        val state = intent.getIntExtra(
                            android.bluetooth.BluetoothProfile.EXTRA_STATE,
                            android.bluetooth.BluetoothProfile.STATE_CONNECTED,
                        )
                        if (state == android.bluetooth.BluetoothProfile.STATE_DISCONNECTED ||
                            state == android.bluetooth.BluetoothProfile.STATE_DISCONNECTING
                        ) {
                            MozeV070Voice.onRouteLost(currentActivity(), "bluetooth")
                        }
                    }
                    android.bluetooth.BluetoothAdapter.ACTION_STATE_CHANGED -> {
                        val state = intent.getIntExtra(
                            android.bluetooth.BluetoothAdapter.EXTRA_STATE,
                            android.bluetooth.BluetoothAdapter.STATE_ON,
                        )
                        if (state == android.bluetooth.BluetoothAdapter.STATE_TURNING_OFF ||
                            state == android.bluetooth.BluetoothAdapter.STATE_OFF
                        ) {
                            MozeV070Voice.onRouteLost(currentActivity(), "bluetooth")
                        }
                    }
                }
            }
        }
        try {
            ContextCompat.registerReceiver(
                activity, receiver,
                IntentFilter().apply {
                    addAction(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                    addAction(Intent.ACTION_HEADSET_PLUG)
                    addAction(Intent.ACTION_SCREEN_OFF)
                    addAction(android.bluetooth.BluetoothAdapter.ACTION_CONNECTION_STATE_CHANGED)
                    addAction(android.bluetooth.BluetoothAdapter.ACTION_STATE_CHANGED)
                },
                // These are protected system broadcasts (audio route, headset,
                // Bluetooth and screen-off). EXPORTED is required for system
                // delivery on Android 13+; other apps cannot send protected
                // broadcasts to this receiver.
                ContextCompat.RECEIVER_EXPORTED,
            )
            audioReceiver = receiver
            audioRegistered = true
        } catch (_: Throwable) { }
    }

    fun onHostBackground(activity: FlutterHomeActivity) {
        MozeV070Voice.onRouteLost(activity, "background")
    }

    fun shutdown(activity: FlutterHomeActivity) {
        MozeV070Voice.shutdown(activity)
        MozeV070Watch.shutdown(activity.applicationContext)
        val receiver = audioReceiver
        if (receiver != null) runCatching { activity.unregisterReceiver(receiver) }
        audioReceiver = null
        audioRegistered = false
        pendingPick?.success(mapOf("ok" to false, "files" to emptyList<Any?>(), "error" to "页面已关闭"))
        pendingPick = null
        pendingDir?.success(mapOf("ok" to false, "code" to "cancelled"))
        pendingDir = null
        pendingSpeechPermission?.success(mapOf("ok" to false, "code" to "cancelled"))
        pendingSpeechPermission = null
        pendingCalendar?.success(mapOf("ok" to false, "code" to "cancelled"))
        pendingCalendar = null
        pendingReminderPermission?.success(mapOf("ok" to false, "code" to "cancelled"))
        pendingReminderPermission = null
        activityRef = null
        eventSink = null
        pendingEvents.clear()
    }

    // ------------------------------------------------------------ share intake
    /** Called from FlutterHomeActivity onCreate/onNewIntent. */
    fun onShareIntent(activity: FlutterHomeActivity, intent: Intent) {
        val copy = Intent(intent)
        // Clear the consumed share extras so a later process recreation cannot
        // replay the same share; pending events are stored separately.
        intent.action = null
        intent.removeExtra(Intent.EXTRA_TEXT)
        intent.removeExtra(Intent.EXTRA_STREAM)
        intent.removeExtra(Intent.EXTRA_SUBJECT)
        intent.clipData = null
        Thread({
            val event = runCatching { MozeV070Intake.intakeShareIntent(activity.applicationContext, copy) }.getOrNull()
            if (event != null) {
                activity.runOnUiThread {
                    emitEvent(mapOf("type" to "share", "event" to jsonMap(event)))
                }
            }
        }, "moze-v070-share").apply { isDaemon = true; start() }
    }

    private fun jsonMap(obj: JSONObject): Map<String, Any?> {
        val out = linkedMapOf<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            out[key] = when (val v = obj.opt(key)) {
                null, JSONObject.NULL -> null
                is JSONObject -> jsonMap(v)
                is JSONArray -> jsonList(v)
                else -> v
            }
        }
        return out
    }

    private fun jsonList(arr: JSONArray): List<Any?> =
        (0 until arr.length()).map { i ->
            when (val v = arr.opt(i)) {
                null, JSONObject.NULL -> null
                is JSONObject -> jsonMap(v)
                is JSONArray -> jsonList(v)
                else -> v
            }
        }

    // ------------------------------------------------------------- dispatch
    fun handle(activity: FlutterHomeActivity, call: MethodCall, result: MethodChannel.Result): Boolean {
        val method = call.method
        if (!method.startsWith("v070")) return false
        activityRef = WeakReference(activity)
        val args = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
        when (method) {
            "v070TakePendingShare" -> {
                val arr = MozeV070Intake.takePending(activity.applicationContext)
                result.success(mapOf("ok" to true, "events" to jsonList(arr)))
            }
            "v070AckShare" -> {
                val id = (args["eventId"] as? String).orEmpty()
                result.success(mapOf("ok" to MozeV070Intake.ack(activity.applicationContext, id)))
            }
            "v070PickFiles" -> pickFiles(activity, args, result)
            "v070ContentAnalyze" -> analyze(activity, args, result)
            "v070PickDirectory" -> pickDirectory(activity, args, result)
            "v070WatchSnapshot" -> background(result) {
                val grantId = (args["grantId"] as? String).orEmpty()
                MozeV070Watch.snapshot(activity.applicationContext, grantId)
            }
            "v070WatchOpen" -> background(result) {
                val grantId = (args["grantId"] as? String).orEmpty()
                val relativePath = (args["relativePath"] as? String).orEmpty()
                MozeV070Watch.openOriginal(
                    activity.applicationContext,
                    grantId,
                    relativePath,
                )
            }
            "v070WatchRelease" -> background(result) {
                val grantId = (args["grantId"] as? String).orEmpty()
                mapOf("ok" to MozeV070Watch.release(activity.applicationContext, grantId))
            }
            "v070CalendarStatus" -> result.success(MozeV070Calendar.permissionState(activity))
            "v070RequestCalendarPermission" -> requestCalendarPermission(activity, result)
            "v070ListCalendars" -> background(result) { MozeV070Calendar.listCalendars(activity.applicationContext) }
            "v070ReadCalendar" -> background(result) {
                val from = (args["fromMs"] as? Number)?.toLong() ?: 0L
                val to = (args["toMs"] as? Number)?.toLong() ?: 0L
                @Suppress("UNCHECKED_CAST")
                val ids = (args["calendarIds"] as? List<*>)?.mapNotNull { (it as? String)?.takeIf { s -> s.isNotEmpty() } }
                MozeV070Calendar.readEvents(activity.applicationContext, from, to, ids)
            }
            "v070WriteCalendarEvent" -> background(result) {
                @Suppress("UNCHECKED_CAST")
                MozeV070Calendar.writeEvent(activity.applicationContext, args)
            }
            "v070FollowUpMail" -> background(result) { followUpMail(activity, args) }
            "v070DelegateList" -> delegateList(activity, args, result)
            "v070DelegateFetch" -> delegateFetch(activity, args, result)
            "v070DelegatePrepDoc" -> delegatePrepDoc(activity, args, result)
            "v070DelegateVerify" -> delegateVerify(activity, args, result)
            "v070ComputerCapabilities" -> computerCapabilities(activity, args, result)
            "v070FileAction" -> background(result) { fileAction(activity, args) }
            "v070SpeechPermission" -> {
                if (args["request"] == true) MozeV070Voice.requestPermission(activity, result)
                else result.success(MozeV070Voice.permissionState(activity))
            }
            "v070SpeechStart" -> MozeV070Voice.start(activity, args, result)
            "v070SpeechStop" -> {
                val reason = (args["reason"] as? String) ?: "user"
                MozeV070Voice.stop(activity, reason, emit = true)
                result.success(mapOf("ok" to true))
            }
            "v070Speak" -> MozeV070Voice.speak(activity, args, result)
            "v070StopSpeaking" -> MozeV070Voice.stopSpeaking(activity, args["sessionId"] as? String, result)
            "v070SyncReminders" -> background(result) {
                val items = (args["items"] as? List<*>) ?: emptyList<Any?>()
                MozeV070Reminders.sync(activity.applicationContext, items)
            }
            "v070ReminderPermission" -> requestReminderPermission(activity, args, result)
        }
        return true
    }

    private fun background(result: MethodChannel.Result, block: () -> Map<String, Any?>) {
        val activity = currentActivity()
        Thread({
            val reply = try { block() } catch (e: Throwable) {
                mapOf("ok" to false, "status" to "failed", "error" to (e.message ?: "操作失败"))
            }
            if (activity != null) activity.runOnUiThread { runCatching { result.success(reply) } }
            else runCatching { result.success(reply) }
        }, "moze-v070-bg").apply { isDaemon = true; start() }
    }

    // ------------------------------------------------------------- pick files
    private fun pickFiles(
        activity: FlutterHomeActivity,
        args: Map<*, *>,
        result: MethodChannel.Result,
    ) {
        val source = (args["source"] as? String).orEmpty()
        if (source == "clipboard") {
            Thread({
                val reply = runCatching {
                    val clipboard = activity.getSystemService(android.content.ClipboardManager::class.java)
                    val clip = clipboard?.primaryClip
                    val context = activity.applicationContext
                    val textParts = mutableListOf<String>()
                    val uris = mutableListOf<Uri>()
                    if (clip != null) {
                        for (i in 0 until minOf(clip.itemCount, 20)) {
                            val item = clip.getItemAt(i) ?: continue
                            val text = item.text?.toString()?.trim().orEmpty()
                            if (text.isNotEmpty()) textParts.add(text)
                            item.uri?.let { uris.add(it) }
                            item.intent?.data?.let { uris.add(it) }
                        }
                    }
                    val files = if (uris.isEmpty()) emptyList() else {
                        MozeV070Intake.stagePicked(context, uris.distinct())
                    }
                    if (uris.isNotEmpty() && files.isEmpty() && textParts.isEmpty()) {
                        mapOf(
                            "ok" to false,
                            "code" to "file_unreadable",
                            "error" to "剪贴板中的文件无法读取或过大",
                            "files" to emptyList<Any?>(),
                        )
                    } else if (files.isEmpty() && textParts.isEmpty()) {
                        mapOf(
                            "ok" to true,
                            "files" to emptyList<Any?>(),
                            "text" to "",
                            "cancelled" to true,
                        )
                    } else {
                        mapOf(
                            "ok" to true,
                            "files" to files,
                            "text" to textParts.joinToString("\n").take(20000),
                            "cancelled" to false,
                        )
                    }
                }.getOrElse { t ->
                    mapOf(
                        "ok" to false,
                        "code" to "clipboard_unavailable",
                        "error" to (t.message ?: "无法读取剪贴板"),
                        "files" to emptyList<Any?>(),
                    )
                }
                activity.runOnUiThread { result.success(reply) }
            }, "moze-v070-clipboard").apply { isDaemon = true; start() }
            return
        }
        if (pendingPick != null) {
            result.success(mapOf("ok" to false, "code" to "picker_busy", "files" to emptyList<Any?>()))
            return
        }
        try {
            pendingPick = result
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
            activity.startActivityForResult(intent, REQUEST_V070_PICK)
        } catch (t: Throwable) {
            pendingPick = null
            result.success(mapOf("ok" to false, "code" to "picker_unavailable", "files" to emptyList<Any?>(), "error" to (t.message ?: "无法打开文件选择器")))
        }
    }

    private fun pickDirectory(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannel.Result) {
        val purpose = (args["purpose"] as? String) ?: "watch"
        if (purpose != "watch") {
            result.success(mapOf("ok" to false, "code" to "unsupported", "error" to "Android 端仅支持监听目录；共享目录和清单目录请在 Mac 端选择"))
            return
        }
        if (pendingDir != null) {
            result.success(mapOf("ok" to false, "code" to "picker_busy", "error" to "目录选择器已打开"))
            return
        }
        try {
            pendingDir = result
            pendingDirPurpose = purpose
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            activity.startActivityForResult(intent, REQUEST_V070_DIRECTORY)
        } catch (t: Throwable) {
            pendingDir = null
            result.success(mapOf("ok" to false, "code" to "picker_unavailable", "error" to (t.message ?: "无法打开目录选择器")))
        }
    }

    fun onActivityResult(activity: FlutterHomeActivity, requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            REQUEST_V070_PICK -> {
                val result = pendingPick ?: return true
                pendingPick = null
                if (resultCode != android.app.Activity.RESULT_OK || data == null) {
                    result.success(mapOf("ok" to true, "files" to emptyList<Any?>(), "cancelled" to true))
                    return true
                }
                val uris = mutableListOf<Uri>()
                data.clipData?.let { clip ->
                    for (i in 0 until clip.itemCount) clip.getItemAt(i)?.uri?.let { uris.add(it) }
                }
                data.data?.let { if (uris.isEmpty()) uris.add(it) }
                Thread({
                    val files = MozeV070Intake.stagePicked(activity.applicationContext, uris)
                    activity.runOnUiThread {
                        if (uris.isNotEmpty() && files.isEmpty()) {
                            result.success(mapOf(
                                "ok" to false,
                                "code" to "file_unreadable",
                                "error" to "所选文件无法读取或过大",
                                "files" to emptyList<Any?>(),
                            ))
                        } else {
                            result.success(mapOf("ok" to true, "files" to files))
                        }
                    }
                }, "moze-v070-pick").apply { isDaemon = true; start() }
                return true
            }
            REQUEST_V070_DIRECTORY -> {
                val result = pendingDir ?: return true
                pendingDir = null
                val uri = data?.data
                if (resultCode != android.app.Activity.RESULT_OK || uri == null) {
                    result.success(mapOf("ok" to false, "code" to "cancelled"))
                    return true
                }
                Thread({
                    val reply = try {
                        MozeV070Watch.rememberGrant(activity.applicationContext, uri, pendingDirPurpose)
                    } catch (t: Throwable) {
                        mapOf("ok" to false, "code" to "grant_failed", "error" to (t.message ?: "保存目录授权失败"))
                    }
                    activity.runOnUiThread { result.success(reply) }
                }, "moze-v070-dir").apply { isDaemon = true; start() }
                return true
            }
        }
        return false
    }

    // ---------------------------------------------------------- permissions
    private fun requestCalendarPermission(activity: FlutterHomeActivity, result: MethodChannel.Result) {
        val state = MozeV070Calendar.permissionState(activity)
        if (state["readGranted"] == true && state["writeGranted"] == true) {
            result.success(state)
            return
        }
        if (pendingCalendar != null) {
            result.success(state + mapOf("busy" to true))
            return
        }
        pendingCalendar = result
        activity.requestPermissions(MozeV070Calendar.writePermissions(), REQUEST_V070_CALENDAR)
    }

    fun onRequestPermissionsResult(activity: FlutterHomeActivity, requestCode: Int, grantResults: IntArray): Boolean {
        when (requestCode) {
            REQUEST_V070_CALENDAR -> {
                val pending = pendingCalendar ?: return true
                pendingCalendar = null
                pending.success(MozeV070Calendar.permissionState(activity))
                return true
            }
            REQUEST_V070_SPEECH_PERMISSION -> {
                val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
                MozeV070Voice.onPermissionResult(activity, granted)
                return true
            }
            REQUEST_V070_REMINDER_PERMISSION -> {
                val pending = pendingReminderPermission ?: return true
                pendingReminderPermission = null
                pending.success(MozeV070Reminders.permissionState(activity))
                return true
            }
        }
        return false
    }

    private fun requestReminderPermission(
        activity: FlutterHomeActivity,
        args: Map<*, *>,
        result: MethodChannel.Result,
    ) {
        val state = MozeV070Reminders.permissionState(activity)
        if (args["request"] != true) {
            result.success(state)
            return
        }
        if (pendingReminderPermission != null) {
            result.success(state + mapOf("busy" to true))
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            pendingReminderPermission = result
            activity.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_V070_REMINDER_PERMISSION,
            )
            return
        }
        if (state["granted"] != true) {
            val opened = runCatching {
                activity.startActivity(
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName),
                )
            }.isSuccess
            result.success(state + mapOf("openedSettings" to opened, "needsSettings" to true))
            return
        }
        if (state["exactAlarmAllowed"] != true && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val opened = runCatching {
                activity.startActivity(
                    Intent(
                        Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                        Uri.parse("package:${activity.packageName}"),
                    ),
                )
            }.isSuccess
            result.success(state + mapOf("openedSettings" to opened, "needsSettings" to true))
            return
        }
        result.success(state)
    }

    // --------------------------------------------------------- OCR + content
    private fun analyze(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannel.Result) {
        val path = (args["path"] as? String).orEmpty()
        val name = (args["name"] as? String).orEmpty()
        val mime = (args["mime"] as? String).orEmpty()
        Thread({
            val base = try {
                MozeV070Intake.analyzeFile(activity.applicationContext, path, name, mime)
            } catch (e: Throwable) {
                mapOf("ok" to false, "kind" to "error", "errorCode" to "content_failed", "error" to (e.message ?: "读取文件失败"))
            }
            if (base["kind"] == "image_pending_ocr") {
                activity.runOnUiThread { runOcr(activity, path, base, result) }
            } else {
                activity.runOnUiThread { result.success(base) }
            }
        }, "moze-v070-analyze").apply { isDaemon = true; start() }
    }

    private fun runOcr(activity: FlutterHomeActivity, path: String, base: Map<String, Any?>, result: MethodChannel.Result) {
        val file = File(path)
        val fallback = LinkedHashMap<String, Any?>(base)
        fallback["kind"] = "image_no_text"
        fallback["text"] = ""
        fallback["errorCode"] = "ocr_unavailable"
        fallback["error"] = "无法离线识别图片文字，已保留原件供手动填写"
        if (!file.isFile || file.length() > 40L * 1024L * 1024L) {
            result.success(fallback)
            return
        }
        try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            var sample = 1
            while (bounds.outWidth / sample > 2048 || bounds.outHeight / sample > 2048) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            var bitmap = BitmapFactory.decodeFile(file.absolutePath, opts)
            if (bitmap == null) { result.success(fallback); return }
            // Respect EXIF rotation so screenshots/photos produce upright regions.
            val orientation = runCatching { ExifInterface(file.absolutePath).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }
                .getOrDefault(ExifInterface.ORIENTATION_NORMAL)
            val matrix = android.graphics.Matrix()
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            }
            if (!matrix.isIdentity) {
                val rotated = android.graphics.Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
                if (rotated !== bitmap) { bitmap.recycle(); bitmap = rotated }
            }
            val recognizer = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
            recognizer.process(InputImage.fromBitmap(bitmap, 0))
                .addOnSuccessListener { vision ->
                    val text = vision.text.trim()
                    val regions = mutableListOf<Map<String, Any?>>()
                    for (block in vision.textBlocks) {
                        val box = block.boundingBox
                        if (text.isNotEmpty()) {
                            regions.add(mapOf(
                                "text" to block.text,
                                "left" to (box?.left ?: 0).toDouble(), "top" to (box?.top ?: 0).toDouble(),
                                "right" to (box?.right ?: 0).toDouble(), "bottom" to (box?.bottom ?: 0).toDouble(),
                                "page" to 1,
                            ))
                        }
                    }
                    val out = LinkedHashMap<String, Any?>(base)
                    if (text.isNotEmpty() && text.any { it.isLetterOrDigit() || it.code > 0x2E80 }) {
                        out["kind"] = "image_ocr"; out["text"] = text; out["regions"] = regions
                        out["ocrEngine"] = "mlkit_chinese_on_device"
                        out["ocrWidth"] = bitmap.width; out["ocrHeight"] = bitmap.height
                    } else {
                        out["kind"] = "image_no_text"; out["text"] = ""
                        out["errorCode"] = "ocr_no_text"
                        out["error"] = "图片中未识别到可用文字，已保留原件供手动填写"
                    }
                    recognizer.close()
                    runCatching { bitmap.recycle() }
                    result.success(out)
                }
                .addOnFailureListener { error ->
                    recognizer.close()
                    runCatching { bitmap.recycle() }
                    fallback["error"] = error.message ?: "无法离线识别图片文字，已保留原件供手动填写"
                    result.success(fallback)
                }
        } catch (_: Throwable) {
            result.success(fallback)
        }
    }

    // ------------------------------------------------------------ delegation
    private fun safeLeaf(name: String): String? {
        val clean = name.trim()
        if (clean.isEmpty() || clean == "." || clean == ".." || clean.length > 120 ||
            clean.any { it == '/' || it == '\\' || it.code < 0x20 || it.code == 0x7f }) return null
        return clean
    }

    private fun delegateFailure(e: Throwable): Map<String, Any?> = when (e) {
        is RemoteComputerFailure -> mapOf("ok" to false, "status" to e.state, "code" to e.state, "error" to e.message)
        else -> mapOf("ok" to false, "status" to "failed", "code" to "failed", "error" to (e.message ?: "Mac 委托失败"))
    }

    /** Read-only evidence query for one explicitly bound mail account and thread. */
    private fun followUpMail(activity: FlutterHomeActivity, args: Map<*, *>): Map<String, Any?> {
        val service = (args["service"] as? String)?.trim()?.lowercase().orEmpty()
        val account = (args["accountId"] as? String)?.trim().orEmpty()
        val threadId = (args["threadId"] as? String)?.trim().orEmpty()
        val sinceMs = (args["sinceMs"] as? Number)?.toLong() ?: -1L
        if (service !in setOf("gmail", "outlook") ||
            !Regex("^[A-Za-z0-9_.@:+-]{1,200}$").matches(account) ||
            !Regex("^[A-Za-z0-9_.:=+@/-]{1,512}$").matches(threadId) ||
            sinceMs < 0L) {
            return mapOf("ok" to false, "code" to "invalid", "messages" to emptyList<Any?>())
        }
        return try {
            val body = JSONObject()
                .put("service", service)
                .put("account", account)
                .put("threadId", threadId)
                .put("sinceMs", sinceMs)
            val reply = BackendClient.request(
                "POST",
                "/api/moze/follow-up/mail",
                body = body.toString(),
                bearer = BackendClient.ensureToken(activity),
                timeoutMs = 45_000,
            )
            val decoded = runCatching { JSONObject(reply.body) }.getOrNull()
            if (reply.code !in 200..299 || decoded == null) {
                mapOf(
                    "ok" to false,
                    "code" to if (reply.code == 403) "denied" else "source_unavailable",
                    "messages" to emptyList<Any?>(),
                )
            } else {
                jsonMap(decoded)
            }
        } catch (_: Throwable) {
            mapOf("ok" to false, "code" to "source_unavailable", "messages" to emptyList<Any?>())
        }
    }

    private fun delegateList(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannel.Result) {
        val deviceId = (args["deviceId"] as? String).orEmpty()
        val name = (args["name"] as? String)?.trim()?.takeIf { it.isNotEmpty() && it.length <= 120 }
        background(result) {
            try {
                val body = JSONObject().put("action", "list")
                if (name != null) body.put("name", name)
                val reply = RemoteComputerLink.v070Delegate(activity.applicationContext, deviceId, body, 15_000)
                jsonMap(reply)
            } catch (e: Throwable) { delegateFailure(e) }
        }
    }

    private fun computerCapabilities(
        activity: FlutterHomeActivity,
        args: Map<*, *>,
        result: MethodChannel.Result,
    ) {
        val deviceId = (args["deviceId"] as? String)?.trim().orEmpty()
        if (deviceId.isEmpty() || deviceId.length > 120 ||
            !Regex("^[A-Za-z0-9_.:-]{1,120}$").matches(deviceId)) {
            result.success(
                mapOf(
                    "ok" to false,
                    "status" to "invalid",
                    "error" to "无效的已配对电脑编号",
                ),
            )
            return
        }
        background(result) {
            try {
                jsonMap(RemoteComputerLink.v070Capabilities(activity.applicationContext, deviceId))
            } catch (e: Throwable) {
                delegateFailure(e)
            }
        }
    }

    private fun delegateFetch(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannel.Result) {
        background(result) {
            val deviceId = (args["deviceId"] as? String).orEmpty()
            val planId = (args["planId"] as? String).orEmpty().takeIf { Regex("^[A-Za-z0-9_.:-]{4,64}$").matches(it) }
            val candidateId = (args["candidateId"] as? String).orEmpty().takeIf { Regex("^[A-Za-z0-9_.:-]{4,120}$").matches(it) }
            val name = safeLeaf((args["name"] as? String).orEmpty())
            val size = (args["size"] as? Number)?.toLong() ?: -1L
            val sha = (args["sha256"] as? String)?.lowercase()?.takeIf { Regex("^[a-f0-9]{64}$").matches(it) }
            val transferId = (args["transferId"] as? String).orEmpty().takeIf { Regex("^[A-Za-z0-9_.-]{8,80}$").matches(it) }
            val verifyOnly = args["verifyOnly"] == true
            if (planId == null || candidateId == null || name == null || size < 0 || size > 200L * 1024L * 1024L ||
                sha == null || transferId == null) {
                return@background mapOf("ok" to false, "status" to "invalid", "error" to "文件身份参数不完整")
            }
            val destination = (args["destination"] as? String)?.trim()?.lowercase()
            val dir = if (destination == "inbox") {
                File(activity.filesDir, "v070_inbox/v070_delegate/$planId")
            } else {
                File(activity.filesDir, "v070_delegate/$planId")
            }
            val target = File(dir, name)
            try {
                // Idempotent: an existing completed file matching identity is reused.
                if (target.isFile) {
                    val existingDigest = MozeV070Intake.sha256File(target)
                    if (target.length() == size && existingDigest == sha) {
                        return@background mapOf("ok" to true, "status" to "received", "reused" to true,
                            "path" to target.absolutePath, "name" to name, "bytes" to size, "sha256" to sha,
                            "transferId" to transferId)
                    }
                    // Never overwrite a previously delivered file whose bytes no
                    // longer match the confirmed identity. The caller must stop
                    // at "needs verification" and ask the person to choose again.
                    return@background mapOf(
                        "ok" to false,
                        "status" to "changed",
                        "code" to "target_changed",
                        "error" to "接收目录中已有同名文件，但大小或摘要不同，未覆盖；请重新核对版本",
                        "path" to target.absolutePath,
                        "existingSha256" to (existingDigest ?: ""),
                        "transferId" to transferId,
                    )
                }
                if (verifyOnly) {
                    return@background mapOf(
                        "ok" to false,
                        "status" to "not_found",
                        "error" to "本机尚未发现已到达且摘要一致的文件，继续停在待核对",
                        "transferId" to transferId,
                    )
                }
                if (!dir.mkdirs() && !dir.isDirectory) return@background mapOf("ok" to false, "status" to "failed", "error" to "无法创建接收目录")
                val part = File(dir, name + ".part")
                val md = MessageDigest.getInstance("SHA-256")
                var offset = 0L
                var total = 0L
                FileOutputStream(part).use { out ->
                    while (offset < size) {
                        val body = JSONObject()
                            .put("action", "read").put("candidateId", candidateId)
                            .put("transferId", transferId).put("offset", offset).put("maxBytes", 262144)
                        val reply = RemoteComputerLink.v070Delegate(activity.applicationContext, deviceId, body, 20_000)
                        if (reply.optBoolean("ok") != true) {
                            part.delete()
                            val status = reply.optString("status").ifBlank { reply.optString("code", "failed") }
                            return@background mapOf("ok" to false, "status" to status,
                                "error" to reply.optString("error").ifBlank { "Mac 读取文件失败" })
                        }
                        if (reply.optString("name") != name || reply.optLong("size", -1L) != size ||
                            reply.optString("sha256").lowercase() != sha) {
                            part.delete()
                            return@background mapOf("ok" to false, "status" to "changed", "error" to "文件在传输前或传输中发生变化，旧确认已失效")
                        }
                        val chunkB64 = reply.optString("chunkBase64")
                        val chunk = runCatching { android.util.Base64.decode(chunkB64, android.util.Base64.DEFAULT) }.getOrNull()
                            ?: run { part.delete(); return@background mapOf("ok" to false, "status" to "failed", "error" to "分块数据损坏") }
                        if (chunk.isEmpty()) { part.delete(); return@background mapOf("ok" to false, "status" to "failed", "error" to "Mac 返回空分块") }
                        out.write(chunk)
                        md.update(chunk)
                        offset = reply.optLong("nextOffset", offset + chunk.size)
                        total += chunk.size
                        if (total > size || total > 200L * 1024L * 1024L) {
                            part.delete(); return@background mapOf("ok" to false, "status" to "changed", "error" to "文件长度超过确认值")
                        }
                    }
                }
                val digest = md.digest().joinToString("") { "%02x".format(it) }
                if (total != size || digest != sha) {
                    part.delete()
                    return@background mapOf("ok" to false, "status" to "changed", "error" to "回读摘要不一致，已丢弃临时文件")
                }
                if (!part.renameTo(target)) {
                    part.delete(); return@background mapOf("ok" to false, "status" to "failed", "error" to "保存接收文件失败")
                }
                mapOf("ok" to true, "status" to "received", "path" to target.absolutePath, "name" to name,
                    "bytes" to size, "sha256" to sha, "transferId" to transferId)
            } catch (e: Throwable) {
                runCatching { File(dir, name + ".part").delete() }
                delegateFailure(e)
            }
        }
    }

    private fun delegatePrepDoc(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannel.Result) {
        background(result) {
            val deviceId = (args["deviceId"] as? String).orEmpty()
            val planId = (args["planId"] as? String).orEmpty().takeIf { Regex("^[A-Za-z0-9_.:-]{4,64}$").matches(it) }
            val title = (args["title"] as? String)?.trim().orEmpty()
            val content = (args["content"] as? String).orEmpty()
            val fileName = safeLeaf((args["fileName"] as? String).orEmpty())
            if (planId == null || title.isEmpty() || title.length > 200 || content.isEmpty() ||
                content.toByteArray().size > 300 * 1024 || fileName == null) {
                return@background mapOf("ok" to false, "status" to "invalid", "error" to "会前清单参数无效")
            }
            try {
                val body = JSONObject()
                    .put("action", "createPrepDoc").put("planId", planId)
                    .put("title", title).put("content", content).put("fileName", fileName)
                for (key in listOf("startAtMs", "location", "materials", "missingFields")) {
                    val v = args[key]
                    if (v != null) body.put(key, v)
                }
                val reply = RemoteComputerLink.v070Delegate(activity.applicationContext, deviceId, body, 20_000)
                jsonMap(reply)
            } catch (e: Throwable) { delegateFailure(e) }
        }
    }

    /** Read-only verification for a Mac-created checklist. This never writes
     * or sends document content; it only asks the selected Mac to re-hash its
     * recorded output for this plan. */
    private fun delegateVerify(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannel.Result) {
        background(result) {
            val deviceId = (args["deviceId"] as? String).orEmpty()
            val planId = (args["planId"] as? String).orEmpty()
                .takeIf { Regex("^[A-Za-z0-9_.:-]{4,64}$").matches(it) }
                ?: return@background mapOf(
                    "ok" to false,
                    "status" to "invalid",
                    "error" to "委托编号无效",
                )
            try {
                val body = JSONObject()
                    .put("action", "verify")
                    .put("planId", planId)
                jsonMap(RemoteComputerLink.v070Delegate(
                    activity.applicationContext, deviceId, body, 12_000,
                ))
            } catch (e: Throwable) {
                delegateFailure(e)
            }
        }
    }

    // --------------------------------------------------------- local file UI
    private fun fileAction(activity: FlutterHomeActivity, args: Map<*, *>): Map<String, Any?> {
        val action = (args["action"] as? String) ?: "open"
        val rawPath = (args["path"] as? String).orEmpty()
        val file = File(rawPath)
        val root = activity.filesDir.canonicalFile
        val canonical = runCatching { file.canonicalFile }.getOrNull()
            ?: return mapOf("ok" to false, "status" to "invalid")
        val allowedRoots = listOf(
            File(root, "v070_delegate").canonicalPath + File.separator,
            File(root, "v070_inbox").canonicalPath + File.separator,
        )
        if (!canonical.isFile || allowedRoots.none { canonical.path.startsWith(it) }) {
            return mapOf("ok" to false, "status" to "invalid", "error" to "文件不在此功能可打开的目录内")
        }
        if (action == "locate") {
            return mapOf("ok" to true, "status" to "located_in_app", "name" to canonical.name)
        }
        if (action != "open") return mapOf("ok" to false, "status" to "unsupported")
        val uri = runCatching { FileProvider.getUriForFile(activity, activity.packageName + ".files", canonical) }.getOrNull()
            ?: return mapOf("ok" to false, "status" to "failed", "error" to "无法生成文件 URI")
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(canonical.extension.lowercase()) ?: "application/octet-stream"
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime).apply {
            clipData = ClipData.newUri(activity.contentResolver, canonical.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return try {
            val chooser = Intent.createChooser(view, canonical.name).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            activity.startActivity(chooser)
            mapOf("ok" to true, "status" to "opened", "name" to canonical.name)
        } catch (_: ActivityNotFoundException) {
            mapOf("ok" to false, "status" to "no_app", "error" to "没有可打开此文件的应用")
        } catch (e: Throwable) {
            mapOf("ok" to false, "status" to "failed", "error" to (e.message ?: "无法打开文件"))
        }
    }
}
