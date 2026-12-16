package com.openmausbot.android.feature.chat

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import com.openmausbot.android.BuildConfig
import com.openmausbot.android.R
import java.util.Locale

/**
 * Voice dictation for the native composer.
 *
 * It uses the same Android speech recognition the WebView's speech bridge
 * (`speech.start` / `speech.stop` -> MainActivity's recognizer) drives, with
 * partial results so words appear in the field while the person speaks. The
 * bridge itself is owned by the WebView activity, so the native window speaks
 * to the platform recognizer directly; the turn's transcript still arrives as
 * composer text, exactly as if it had been typed.
 */
internal class ChatSpeech(private val context: Context) {

    interface Listener {
        /** Interim words; replace the field's dictation segment with this. */
        fun onPartial(text: String)

        /** Final words for this dictation. */
        fun onResult(text: String)

        /** No transcript: permission, no service, or a recognition failure (a plain-language reason). */
        fun onError(message: String?)

        fun onFinished()
    }

    var listener: Listener? = null

    /**
     * Debug-build verification hook: the emulator images this app runs on have
     * no speech service, so `staging-check/chat-w5-smoke.sh` can inject the
     * recognizer's partial/final/error callbacks through the same [Listener]
     * path the platform recognizer drives. Compiled out of release builds.
     */
    var fakePartial: String? = null
    var fakeFinal: String? = null
    var fakeError: String? = null

    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var listening = false

    val isListening: Boolean get() = listening

    fun isAvailable(): Boolean = try {
        SpeechRecognizer.isRecognitionAvailable(context)
    } catch (_: Throwable) {
        false
    }

    fun start() {
        if (listening) return
        stop(notifyFinished = false)
        if (BuildConfig.DEBUG && (fakePartial != null || fakeFinal != null || fakeError != null)) {
            startFake()
            return
        }
        val speech = try {
            SpeechRecognizer.createSpeechRecognizer(context)
        } catch (_: Throwable) {
            listener?.onError(null)
            listener?.onFinished()
            return
        }
        recognizer = speech
        listening = true
        speech.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) = Unit
            override fun onBeginningOfSpeech() = Unit
            override fun onRmsChanged(rmsdB: Float) = Unit
            override fun onBufferReceived(buffer: ByteArray?) = Unit
            override fun onEndOfSpeech() = Unit
            override fun onEvent(eventType: Int, params: Bundle?) = Unit

            override fun onPartialResults(partialResults: Bundle?) {
                val text = firstResult(partialResults)
                if (text.isNotBlank()) listener?.onPartial(text)
            }

            override fun onResults(results: Bundle?) {
                val text = firstResult(results)
                if (text.isNotBlank()) {
                    listener?.onResult(text)
                } else {
                    listener?.onError(context.getString(R.string.chat_voice_error_no_match))
                }
                finish()
            }

            override fun onError(error: Int) {
                listener?.onError(errorReason(error))
                finish()
            }
        })
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
        }
        try {
            speech.startListening(intent)
        } catch (_: Throwable) {
            listener?.onError(null)
            finish()
        }
    }

    /** The debug hook's recognizer: partial, then final (or the injected error). */
    private fun startFake() {
        listening = true
        main.postDelayed({
            if (!listening) return@postDelayed
            fakePartial?.takeIf { it.isNotBlank() }?.let { listener?.onPartial(it) }
            if (!listening) return@postDelayed
            val final = fakeFinal
            val error = fakeError
            listening = false
            when {
                error != null -> listener?.onError(error)
                final != null -> {
                    if (final.isNotBlank()) listener?.onResult(final) else listener?.onError(null)
                }
            }
            listener?.onFinished()
        }, 400)
    }

    /** Stop listening; the running recognizer still delivers its best result. */
    fun stop(notifyFinished: Boolean = true) {
        val speech = recognizer
        listening = false
        if (speech != null) {
            try {
                speech.stopListening()
            } catch (_: Throwable) {
            }
        }
        if (speech == null && notifyFinished) listener?.onFinished()
    }

    fun cancel() {
        val speech = recognizer
        listening = false
        recognizer = null
        if (speech != null) {
            try {
                speech.cancel()
                speech.destroy()
            } catch (_: Throwable) {
            }
        }
        listener?.onFinished()
    }

    fun destroy() {
        listening = false
        recognizer?.let {
            try {
                it.cancel()
                it.destroy()
            } catch (_: Throwable) {
            }
        }
        recognizer = null
    }

    private fun finish() {
        listening = false
        recognizer?.let {
            try {
                it.destroy()
            } catch (_: Throwable) {
            }
        }
        recognizer = null
        listener?.onFinished()
    }

    private fun firstResult(bundle: Bundle?): String =
        bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty().trim()

    /** The platform recognizer's error code as the person-facing reason the toast shows. */
    private fun errorReason(error: Int): String = context.getString(
        when (error) {
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> R.string.chat_voice_permission
            SpeechRecognizer.ERROR_NETWORK,
            SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> R.string.chat_voice_error_network
            SpeechRecognizer.ERROR_AUDIO -> R.string.chat_voice_error_audio
            SpeechRecognizer.ERROR_SERVER,
            SpeechRecognizer.ERROR_SERVER_DISCONNECTED -> R.string.chat_voice_error_server
            SpeechRecognizer.ERROR_CLIENT -> R.string.chat_voice_error_client
            SpeechRecognizer.ERROR_SPEECH_TIMEOUT,
            SpeechRecognizer.ERROR_NO_MATCH -> R.string.chat_voice_error_no_match
            SpeechRecognizer.ERROR_RECOGNIZER_BUSY,
            SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> R.string.chat_voice_error_busy
            else -> R.string.chat_voice_failed
        },
    )
}
