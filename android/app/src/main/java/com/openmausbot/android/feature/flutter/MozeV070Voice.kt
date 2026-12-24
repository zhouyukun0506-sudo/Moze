package com.openmausbot.android.feature.flutter

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/**
 * Moze 0.7.0 F8: on-device system speech recognition (no system dialog loop)
 * with partial results + real RMS level, plus system TTS. Prefers the
 * on-device recognizer; a network-capable system recognizer is only used when
 * the caller passes explicit allowNetwork=true. Raw audio is never recorded.
 */
object MozeV070Voice {
    private var recognizer: SpeechRecognizer? = null
    private var sessionId: String? = null
    private var textOnly = false
    private var listening = false
    private var generation = 0
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsLocale: Locale? = null
    private val utteranceSeq = AtomicInteger(0)
    @Volatile
    private var speaking = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private var audioManager: AudioManager? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var audioFocusHeld = false
    @Volatile
    private var activeUtteranceId: String? = null
    @Volatile
    private var activeUtteranceSessionId: String? = null

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        if (focusChange == AudioManager.AUDIOFOCUS_LOSS ||
            focusChange == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT ||
            focusChange == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK
        ) {
            onRouteLost(MozeV070Bridge.currentActivity(), "audio_focus")
        }
    }

    fun permissionState(context: Context): Map<String, Any?> {
        val mic = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val available = SpeechRecognizer.isRecognitionAvailable(context)
        val onDevice = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            SpeechRecognizer.isOnDeviceRecognitionAvailable(context)
        return mapOf(
            "platform" to "android",
            "micGranted" to mic,
            "speechAvailable" to available,
            "onDeviceAvailable" to onDevice,
            "requiresNetworkConsent" to (available && !onDevice),
            "engine" to if (onDevice) "android_on_device" else if (available) "android_system" else "unavailable",
            "supportsButtonBargeIn" to true,
            "supportsNaturalBargeIn" to false,
            "localTtsOnly" to true,
            "reason" to when {
                !mic -> "microphone_permission_missing"
                !available -> "speech_engine_unavailable"
                !onDevice -> "network_engine_consent_required"
                else -> null
            },
        )
    }

    fun requestPermission(activity: FlutterHomeActivity, result: MethodChannelResult) {
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            result.success(permissionState(activity))
            return
        }
        MozeV070Bridge.pendingSpeechPermission = result
        activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MozeV070Bridge.REQUEST_V070_SPEECH_PERMISSION)
    }

    fun onPermissionResult(activity: FlutterHomeActivity, granted: Boolean) {
        val pending = MozeV070Bridge.pendingSpeechPermission ?: return
        MozeV070Bridge.pendingSpeechPermission = null
        pending.success(permissionState(activity))
    }

    fun start(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannelResult) {
        val sid = (args["sessionId"] as? String)?.takeIf { it.isNotBlank() && it.length <= 80 } ?: UUID.randomUUID().toString()
        val localeTag = (args["locale"] as? String)?.takeIf { it.isNotBlank() && it.length <= 24 } ?: Locale.getDefault().toLanguageTag()
        val allowNetwork = args["allowNetwork"] == true
        textOnly = args["textOnly"] == true
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            result.success(mapOf("ok" to false, "code" to "permission_denied", "error" to "未授予麦克风权限"))
            return
        }
        val onDevice = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)
        if (!onDevice) {
            if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
                result.success(mapOf("ok" to false, "code" to "engine_unavailable", "error" to "本机没有可用的语音识别服务，请改用文字输入"))
                return
            }
            if (!allowNetwork) {
                result.success(mapOf("ok" to false, "code" to "network_consent_required",
                    "error" to "本机离线语音识别不可用；系统识别服务可能联网。请先明确同意，或改用文字输入。"))
                return
            }
        }
        stopInternal(activity, "replaced", emit = true)
        if (!requestAudioFocus(activity)) {
            result.success(mapOf(
                "ok" to false, "code" to "audio_unavailable",
                "error" to "当前有通话或其他音频占用，未开始语音",
            ))
            return
        }
        sessionId = sid
        listening = true
        val startToken = ++generation
        activity.runOnUiThread {
            try {
                val rec = if (onDevice) SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
                else SpeechRecognizer.createSpeechRecognizer(activity)
                recognizer = rec
                rec.setRecognitionListener(object : RecognitionListener {
                    private fun current(): Boolean = listening && sessionId == sid && generation == startToken
                    override fun onReadyForSpeech(params: Bundle?) {
                        if (current()) MozeV070Bridge.emitEvent(mapOf("type" to "speech", "sessionId" to sid, "event" to "ready"))
                    }
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {
                        if (!current()) return
                        val level = ((rmsdB + 2f) / 12f).coerceIn(0f, 1f)
                        MozeV070Bridge.emitEvent(mapOf("type" to "speech", "sessionId" to sid, "event" to "level", "level" to level.toDouble()))
                    }
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {
                        if (current()) MozeV070Bridge.emitEvent(mapOf("type" to "speech", "sessionId" to sid, "event" to "end"))
                    }
                    override fun onError(error: Int) {
                        if (!current()) return
                        val code = when (error) {
                            SpeechRecognizer.ERROR_NO_MATCH -> "no_match"
                            SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "speech_timeout"
                            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "permission_denied"
                            SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network_error"
                            SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
                            SpeechRecognizer.ERROR_AUDIO -> "audio_error"
                            SpeechRecognizer.ERROR_SERVER, SpeechRecognizer.ERROR_SERVER_DISCONNECTED -> "server_error"
                            else -> "speech_error_$error"
                        }
                        val recoverable = code == "no_match" || code == "speech_timeout"
                        MozeV070Bridge.emitEvent(mapOf(
                            "type" to "speech", "sessionId" to sid, "event" to "error",
                            "error" to code, "recoverable" to recoverable,
                        ))
                        if (!recoverable) {
                            cleanupRecognizer()
                            abandonAudioFocus()
                        }
                    }
                    override fun onResults(results: Bundle?) {
                        if (!current()) return
                        val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
                        cleanupRecognizer()
                        MozeV070Bridge.emitEvent(mapOf(
                            "type" to "speech", "sessionId" to sid, "event" to "final",
                            "text" to text, "textOnly" to textOnly,
                        ))
                    }
                    override fun onPartialResults(partialResults: Bundle?) {
                        if (!current()) return
                        val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
                        if (text.isNotEmpty()) {
                            MozeV070Bridge.emitEvent(mapOf(
                                "type" to "speech", "sessionId" to sid, "event" to "partial", "text" to text,
                            ))
                        }
                    }
                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })
                val intent = android.content.Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, localeTag)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, localeTag)
                    putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, onDevice)
                    putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                }
                rec.startListening(intent)
                result.success(mapOf(
                    "ok" to true, "sessionId" to sid,
                    "engine" to if (onDevice) "android_on_device" else "android_system",
                    "onDevice" to onDevice, "textOnly" to textOnly,
                ))
            } catch (e: Throwable) {
                cleanupRecognizer()
                abandonAudioFocus()
                listening = false
                sessionId = null
                result.success(mapOf("ok" to false, "code" to "engine_unavailable", "error" to (e.message ?: "无法启动语音识别")))
            }
        }
    }

    private fun cleanupRecognizer() {
        listening = false
        generation++
        val rec = recognizer
        recognizer = null
        try { rec?.cancel() } catch (_: Throwable) { }
        try { rec?.destroy() } catch (_: Throwable) { }
    }

    fun stop(activity: FlutterHomeActivity?, reason: String, emit: Boolean = true) {
        stopInternal(activity, reason, emit)
    }

    private fun stopInternal(activity: Context?, reason: String, emit: Boolean) {
        val sid = sessionId
        val wasActive = sid != null
        cleanupRecognizer()
        stopTts()
        speaking = false
        abandonAudioFocus()
        if (wasActive && emit && sid != null) {
            MozeV070Bridge.emitEvent(mapOf(
                "type" to "speech", "sessionId" to sid, "event" to "stopped", "reason" to reason,
            ))
        }
        // Keep sessionId null after explicit stop so stale callbacks cannot write.
        sessionId = null
    }

    fun speak(activity: FlutterHomeActivity, args: Map<*, *>, result: MethodChannelResult) {
        val sid = (args["sessionId"] as? String)?.takeIf { it.isNotBlank() } ?: sessionId.orEmpty()
        val text = (args["text"] as? String)?.trim().orEmpty()
        val localeTag = (args["locale"] as? String)?.takeIf { it.isNotBlank() } ?: Locale.getDefault().toLanguageTag()
        if (text.isEmpty()) {
            result.success(mapOf("ok" to false, "code" to "empty_text", "error" to "没有可朗读内容"))
            return
        }
        if (sessionId == null || sid != sessionId) {
            result.success(mapOf("ok" to false, "code" to "stale_session", "error" to "语音会话已结束"))
            return
        }
        val safeText = text.take(4000)
        activity.runOnUiThread {
            if (!requestAudioFocus(activity)) {
                result.success(mapOf("ok" to false, "code" to "audio_unavailable", "error" to "当前有通话或其他音频占用，未开始朗读"))
                return@runOnUiThread
            }
            try {
                val engine = ensureTts(activity)
                if (ttsReady && engine != null) {
                    if (!configureLocalTtsVoice(engine, localeTag)) {
                        speaking = false
                        abandonAudioFocus()
                        result.success(mapOf(
                            "ok" to false, "code" to "tts_unavailable",
                            "error" to "没有本机可用的朗读语音，未上传文本；可改用文字继续",
                        ))
                        return@runOnUiThread
                    }
                    val utteranceId = "v070_${sid}_${utteranceSeq.incrementAndGet()}"
                    activeUtteranceId = utteranceId
                    activeUtteranceSessionId = sid
                    speaking = true
                    val speakStatus = engine.speak(safeText, TextToSpeech.QUEUE_FLUSH, null, utteranceId)
                    if (speakStatus == TextToSpeech.ERROR) {
                        activeUtteranceId = null
                        activeUtteranceSessionId = null
                        speaking = false
                        abandonAudioFocus()
                        result.success(mapOf("ok" to false, "code" to "tts_error", "error" to "系统朗读启动失败"))
                        return@runOnUiThread
                    }
                    result.success(mapOf("ok" to true, "engine" to "android_tts", "sessionId" to sid, "local" to true))
                } else {
                    // Init in progress: remember the request and speak when ready.
                    pendingSpeak = Triple(sid, safeText, localeTag)
                    pendingSpeakResult = result
                }
            } catch (e: Throwable) {
                activeUtteranceId = null
                activeUtteranceSessionId = null
                speaking = false
                abandonAudioFocus()
                result.success(mapOf("ok" to false, "code" to "tts_unavailable", "error" to (e.message ?: "系统朗读不可用")))
            }
        }
    }

    private var pendingSpeak: Triple<String, String, String>? = null
    private var pendingSpeakResult: MethodChannelResult? = null

    private fun configureLocalTtsVoice(engine: TextToSpeech, localeTag: String): Boolean {
        val requested = Locale.forLanguageTag(localeTag).takeIf { it.language.isNotBlank() } ?: Locale.getDefault()
        val voices = runCatching { engine.voices }.getOrNull()
        if (voices.isNullOrEmpty()) return false
        val local = voices.filter { !it.isNetworkConnectionRequired }
        val matching = local.filter { it.locale.language == requested.language }
            .sortedWith(
                compareByDescending<Voice> { it.locale.country == requested.country }
                    .thenByDescending { it.quality }
                    .thenBy { it.latency }
            )
        val chosen = matching.firstOrNull() ?: return false
        return runCatching { engine.setVoice(chosen) == TextToSpeech.SUCCESS }.getOrDefault(false)
    }

    private fun isActiveUtterance(utteranceId: String?): Boolean =
        utteranceId != null && activeUtteranceId == utteranceId

    private fun emitFromTts(event: Map<String, Any?>) {
        mainHandler.post { MozeV070Bridge.emitEvent(event) }
    }

    private fun ensureTts(activity: FlutterHomeActivity): TextToSpeech? {
        if (tts != null) return tts
        val engine = TextToSpeech(activity.applicationContext) { status ->
            if (status == TextToSpeech.SUCCESS) {
                ttsReady = true
                tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) {
                        if (!isActiveUtterance(utteranceId)) return
                        val activeSid = activeUtteranceSessionId ?: return
                        emitFromTts(mapOf(
                            "type" to "speech", "sessionId" to activeSid,
                            "event" to "speakStart", "utteranceId" to utteranceId.orEmpty(),
                        ))
                    }
                    override fun onDone(utteranceId: String?) {
                        if (!isActiveUtterance(utteranceId)) return
                        val activeSid = activeUtteranceSessionId ?: return
                        activeUtteranceId = null
                        activeUtteranceSessionId = null
                        speaking = false
                        emitFromTts(mapOf(
                            "type" to "speech", "sessionId" to activeSid,
                            "event" to "speakDone", "utteranceId" to utteranceId.orEmpty(),
                        ))
                    }
                    @Deprecated("Deprecated in Java")
                    override fun onError(utteranceId: String?) {
                        if (!isActiveUtterance(utteranceId)) return
                        val activeSid = activeUtteranceSessionId ?: return
                        activeUtteranceId = null
                        activeUtteranceSessionId = null
                        speaking = false
                        emitFromTts(mapOf(
                            "type" to "speech", "sessionId" to activeSid,
                            "event" to "error", "error" to "tts_error",
                        ))
                    }
                    override fun onError(utteranceId: String?, errorCode: Int) {
                        if (!isActiveUtterance(utteranceId)) return
                        val activeSid = activeUtteranceSessionId ?: return
                        activeUtteranceId = null
                        activeUtteranceSessionId = null
                        speaking = false
                        emitFromTts(mapOf(
                            "type" to "speech", "sessionId" to activeSid,
                            "event" to "error", "error" to "tts_error_$errorCode",
                        ))
                    }
                })
                val request = pendingSpeak
                val pending = pendingSpeakResult
                pendingSpeak = null
                pendingSpeakResult = null
                if (request != null) {
                    val (sid, text, localeTag) = request
                    val activeEngine = tts
                    if (activeEngine == null || sessionId != sid || !configureLocalTtsVoice(activeEngine, localeTag)) {
                        speaking = false
                        abandonAudioFocus()
                        pending?.success(mapOf(
                            "ok" to false, "code" to "tts_unavailable",
                            "error" to "没有本机可用的朗读语音，未上传文本；可改用文字继续",
                        ))
                        return@TextToSpeech
                    }
                    val uttId = "v070_${sid}_${utteranceSeq.incrementAndGet()}"
                    activeUtteranceId = uttId
                    activeUtteranceSessionId = sid
                    speaking = true
                    val status = activeEngine.speak(text, TextToSpeech.QUEUE_FLUSH, null, uttId)
                    if (status == TextToSpeech.ERROR) {
                        activeUtteranceId = null
                        activeUtteranceSessionId = null
                        speaking = false
                        abandonAudioFocus()
                        pending?.success(mapOf("ok" to false, "code" to "tts_error", "error" to "系统朗读启动失败"))
                        return@TextToSpeech
                    }
                    pending?.success(mapOf("ok" to true, "engine" to "android_tts", "sessionId" to sid, "local" to true))
                }
            } else {
                ttsReady = false
                speaking = false
                abandonAudioFocus()
                pendingSpeakResult?.success(mapOf("ok" to false, "code" to "tts_unavailable", "error" to "系统朗读初始化失败"))
                pendingSpeakResult = null
                pendingSpeak = null
            }
        }
        tts = engine
        return engine
    }

    fun stopSpeaking(activity: FlutterHomeActivity?, sessionIdArg: String?, result: MethodChannelResult) {
        if (sessionIdArg != null && sessionIdArg.isNotEmpty() && sessionId != null && sessionIdArg != sessionId) {
            result.success(mapOf("ok" to true, "stopped" to false, "stale" to true))
            return
        }
        activity?.runOnUiThread {
            stopTts()
            speaking = false
            abandonAudioFocus()
            result.success(mapOf("ok" to true, "stopped" to true))
        }
        if (activity == null) {
            stopTts()
            speaking = false
            abandonAudioFocus()
            result.success(mapOf("ok" to true, "stopped" to true))
        }
    }

    private fun stopTts() {
        activeUtteranceId = null
        activeUtteranceSessionId = null
        try { tts?.stop() } catch (_: Throwable) { }
        pendingSpeak = null
        pendingSpeakResult?.success(mapOf("ok" to false, "code" to "stopped", "error" to "已停止朗读"))
        pendingSpeakResult = null
    }

    fun onRouteLost(activity: FlutterHomeActivity?, reason: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            val current = activity ?: MozeV070Bridge.currentActivity()
            mainHandler.post { onRouteLost(current, reason) }
            return
        }
        if (listening || speaking || recognizer != null || tts?.isSpeaking == true) {
            stopInternal(activity, reason, emit = true)
        }
    }

    private fun requestAudioFocus(activity: Context): Boolean {
        if (audioFocusHeld) return true
        val manager = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
        audioManager = manager
        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANT)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attributes)
                .setAcceptsDelayedFocusGain(false)
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(audioFocusListener)
                .build()
            audioFocusRequest = request
            manager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            manager.requestAudioFocus(
                audioFocusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
            )
        }
        audioFocusHeld = granted == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (!audioFocusHeld) audioFocusRequest = null
        return audioFocusHeld
    }

    private fun abandonAudioFocus() {
        if (!audioFocusHeld) {
            audioFocusRequest = null
            audioManager = null
            return
        }
        val manager = audioManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { manager?.abandonAudioFocusRequest(it) }
        } else {
            @Suppress("DEPRECATION")
            manager?.abandonAudioFocus(audioFocusListener)
        }
        audioFocusHeld = false
        audioFocusRequest = null
        audioManager = null
    }

    fun shutdown(activity: FlutterHomeActivity?) {
        stopInternal(activity, "shutdown", emit = false)
        try { tts?.shutdown() } catch (_: Throwable) { }
        tts = null
        ttsReady = false
    }
}

typealias MethodChannelResult = io.flutter.plugin.common.MethodChannel.Result
