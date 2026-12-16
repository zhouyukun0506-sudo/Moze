package com.openmausbot.android

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.dynamicanimation.animation.DynamicAnimation
import androidx.dynamicanimation.animation.SpringAnimation
import androidx.dynamicanimation.animation.SpringForce
import java.io.File
import java.util.Locale

/**
 * The native "拍照问助手" bottom sheet: photo preview, one-tap prompt chips,
 * a prompt field with voice input, and the two send modes. It hands the chosen
 * text back to MainActivity, which injects the JPEG + prompt into the real
 * React composer DOM.
 */
internal class SnapAskSheet(
    private val activity: Activity,
    private val photo: File,
    private val requestMicPermission: ((Boolean) -> Unit) -> Unit,
    private val onAction: (prompt: String, send: Boolean) -> Unit,
) : PredictiveSheetDialog(activity) {

    private val density = activity.resources.displayMetrics.density
    private fun dp(value: Int): Int = (value * density).toInt()

    private lateinit var card: LinearLayout
    private lateinit var promptField: EditText
    private lateinit var scrim: View
    private lateinit var voiceIcon: ImageView
    private lateinit var voiceLabel: TextView
    private var recognizer: SpeechRecognizer? = null
    private var listening = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestWindowFeature(Window.FEATURE_NO_TITLE)
        window?.apply {
            setBackgroundDrawableResource(android.R.color.transparent)
            setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            setGravity(Gravity.BOTTOM)
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(0.05f)
            if (android.os.Build.VERSION.SDK_INT >= 29) {
                isNavigationBarContrastEnforced = false
            }
        }
        WindowCompat.setDecorFitsSystemWindows(window!!, false)

        val root = FrameLayout(activity)
        scrim = View(activity).apply {
            setBackgroundColor(Color.argb(170, 0, 0, 0))
            alpha = 0f
            setOnClickListener { dismissAnimated() }
        }
        root.addView(scrim, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

        card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(Color.rgb(20, 20, 22))
                cornerRadii = floatArrayOf(dp(26).toFloat(), dp(26).toFloat(), dp(26).toFloat(), dp(26).toFloat(), 0f, 0f, 0f, 0f)
                setStroke(dp(1), Color.rgb(48, 48, 55))
            }
            setPadding(dp(20), dp(10), dp(20), dp(22))
            elevation = dp(18).toFloat()
        }
        val cardParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.BOTTOM
        }
        root.addView(card, cardParams)
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            root.setPadding(0, bars.top, 0, bars.bottom)
            insets
        }

        buildCard()
        setContentView(root)
        animateSheetIn(card, scrim, dp(520).toFloat(), ::dismissAnimated)
    }

    private fun buildCard() {
        card.addView(View(activity).apply {
            background = GradientDrawable().apply {
                setColor(Color.rgb(92, 92, 100))
                cornerRadius = dp(2).toFloat()
            }
        }, LinearLayout.LayoutParams(dp(38), dp(4)).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(14)
        })

        val header = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        header.addView(TextView(activity).apply {
            text = activity.getString(R.string.snap_sheet_title)
            setTextColor(Color.rgb(244, 244, 246))
            textSize = 17f
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        header.addView(ImageView(activity).apply {
            setImageResource(R.drawable.ic_close)
            setColorFilter(Color.rgb(154, 154, 165))
            setPadding(dp(9), dp(9), dp(9), dp(9))
            contentDescription = activity.getString(R.string.attach_sheet_close)
            setOnClickListener { dismissAnimated() }
        }, LinearLayout.LayoutParams(dp(38), dp(38)))
        card.addView(header, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        val photoRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(14), 0, dp(4))
        }
        val thumb = ImageView(activity).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            setBackgroundColor(Color.rgb(36, 36, 40))
            clipToOutline = true
            outlineProvider = object : android.view.ViewOutlineProvider() {
                override fun getOutline(view: View, outline: android.graphics.Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, dp(12).toFloat())
                }
            }
        }
        loadThumbnail(thumb)
        photoRow.addView(thumb, LinearLayout.LayoutParams(dp(62), dp(62)))
        val meta = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), 0, 0, 0)
        }
        meta.addView(TextView(activity).apply {
            text = photo.name
            setTextColor(Color.rgb(226, 226, 234))
            textSize = 13f
            maxLines = 1
        })
        meta.addView(TextView(activity).apply {
            val kb = (photo.length() / 1024).coerceAtLeast(1)
            text = "$kb KB · 已压缩至 1600px / JPEG 85%"
            setTextColor(Color.rgb(154, 154, 165))
            textSize = 11f
            setPadding(0, dp(3), 0, 0)
        })
        photoRow.addView(meta, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(photoRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        val chipRows = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(12), 0, 0)
        }
        val prompts = listOf(
            "帮我分析这张图",
            "提取并翻译图中文字",
            "解答这道题",
            "检查代码或报错",
        )
        fun chip(text: String, weight: Float): TextView = TextView(activity).apply {
            this.text = text
            setTextColor(Color.rgb(238, 238, 244))
            textSize = 12f
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(9), dp(8), dp(9))
            background = GradientDrawable().apply {
                setColor(Color.rgb(38, 38, 44))
                cornerRadius = dp(16).toFloat()
                setStroke(dp(1), Color.rgb(64, 64, 74))
            }
            setOnClickListener {
                promptField.setText(text)
                promptField.setSelection(text.length)
            }
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, weight).apply {
                marginEnd = dp(8)
            }
        }
        var row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        for ((index, prompt) in prompts.withIndex()) {
            row.addView(chip(prompt, 1f))
            if (index % 2 == 1) {
                chipRows.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    bottomMargin = dp(8)
                })
                row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
            }
        }
        card.addView(chipRows, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        promptField = EditText(activity).apply {
            hint = activity.getString(R.string.snap_prompt_hint)
            setHintTextColor(Color.rgb(120, 120, 132))
            setTextColor(Color.rgb(244, 244, 246))
            textSize = 14f
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            background = GradientDrawable().apply {
                setColor(Color.rgb(30, 30, 34))
                cornerRadius = dp(16).toFloat()
                setStroke(dp(1), Color.rgb(58, 58, 66))
            }
            setPadding(dp(14), dp(11), dp(14), dp(11))
            minLines = 2
            maxLines = 4
        }
        card.addView(promptField, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(12)
        })

        val voiceRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(10), 0, 0)
        }
        val voice = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(8), dp(14), dp(8))
            background = GradientDrawable().apply {
                setColor(Color.rgb(34, 34, 39))
                cornerRadius = dp(14).toFloat()
                setStroke(dp(1), Color.rgb(58, 58, 66))
            }
            isClickable = true
            isFocusable = true
            setOnClickListener { toggleVoice() }
        }
        voiceIcon = ImageView(activity).apply {
            setImageResource(R.drawable.ic_mic)
            setColorFilter(Color.rgb(200, 200, 210))
        }
        voice.addView(voiceIcon, LinearLayout.LayoutParams(dp(16), dp(16)).apply { marginEnd = dp(7) })
        voiceLabel = TextView(activity).apply {
            text = activity.getString(R.string.snap_voice)
            setTextColor(Color.rgb(200, 200, 210))
            textSize = 12f
        }
        voice.addView(voiceLabel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        voiceRow.addView(voice)
        card.addView(voiceRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        val actions = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(14), 0, 0)
        }
        actions.addView(TextView(activity).apply {
            text = activity.getString(R.string.snap_fill)
            setTextColor(Color.rgb(230, 230, 238))
            textSize = 13f
            gravity = Gravity.CENTER
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = GradientDrawable().apply {
                setColor(Color.rgb(36, 36, 42))
                cornerRadius = dp(16).toFloat()
                setStroke(dp(1), Color.rgb(70, 70, 82))
            }
            setOnClickListener { submit(send = false) }
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = dp(10) })
        actions.addView(TextView(activity).apply {
            text = activity.getString(R.string.snap_send)
            setTextColor(Color.rgb(20, 18, 30))
            textSize = 13f
            setTypeface(typeface, Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = GradientDrawable().apply {
                setColor(Color.rgb(139, 124, 255))
                cornerRadius = dp(16).toFloat()
            }
            setOnClickListener { submit(send = true) }
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(actions, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    }

    private fun loadThumbnail(view: ImageView) {
        try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(photo.absolutePath, bounds)
            var sample = 1
            while (bounds.outWidth / sample > 320 || bounds.outHeight / sample > 320) sample *= 2
            val options = BitmapFactory.Options().apply { inSampleSize = sample }
            val bitmap: Bitmap? = BitmapFactory.decodeFile(photo.absolutePath, options)
            view.setImageBitmap(bitmap)
        } catch (_: Throwable) {
        }
    }

    private fun submit(send: Boolean) {
        val prompt = promptField.text?.toString()?.trim().orEmpty()
        onAction(prompt, send)
        dismissAnimated()
    }

    private fun toggleVoice() {
        if (listening) {
            stopVoice()
            resetVoice()
            return
        }
        requestMicPermission { granted ->
            if (!granted) {
                Toast.makeText(activity, "Allow microphone access to dictate.", Toast.LENGTH_SHORT).show()
                return@requestMicPermission
            }
            if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
                Toast.makeText(activity, "Speech recognition is not available.", Toast.LENGTH_SHORT).show()
                return@requestMicPermission
            }
            startVoice()
        }
    }

    private fun startVoice() {
        stopVoice()
        val speech = SpeechRecognizer.createSpeechRecognizer(activity)
        recognizer = speech
        listening = true
        voiceLabel.text = activity.getString(R.string.snap_listening)
        voiceLabel.setTextColor(Color.rgb(255, 120, 140))
        voiceIcon.setColorFilter(Color.rgb(255, 120, 140))
        speech.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onPartialResults(partialResults: Bundle?) {}
            override fun onEvent(eventType: Int, params: Bundle?) {}
            override fun onError(error: Int) {
                stopVoice()
                resetVoice()
            }

            override fun onResults(results: Bundle?) {
                val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
                if (text.isNotBlank()) {
                    val existing = promptField.text?.toString()?.trim().orEmpty()
                    val combined = if (existing.isBlank()) text else "$existing $text"
                    promptField.setText(combined)
                    promptField.setSelection(combined.length)
                }
                stopVoice()
                resetVoice()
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
            stopVoice()
            resetVoice()
        }
    }

    private fun resetVoice() {
        if (::voiceLabel.isInitialized) {
            voiceLabel.text = activity.getString(R.string.snap_voice)
            voiceLabel.setTextColor(Color.rgb(200, 200, 210))
        }
        if (::voiceIcon.isInitialized) {
            voiceIcon.setColorFilter(Color.rgb(200, 200, 210))
        }
    }

    private fun stopVoice() {
        listening = false
        recognizer?.let {
            try {
                it.stopListening()
                it.cancel()
                it.destroy()
            } catch (_: Throwable) {
            }
        }
        recognizer = null
    }

    fun dismissAnimated() {
        if (!isShowing) return
        stopSheetEntrance()
        card.animate().cancel()
        stopVoice()
        SpringAnimation(card, DynamicAnimation.TRANSLATION_Y, dp(620).toFloat()).apply {
            spring = SpringForce(dp(620).toFloat()).apply {
                dampingRatio = SpringForce.DAMPING_RATIO_NO_BOUNCY
                stiffness = SpringForce.STIFFNESS_MEDIUM
            }
            start()
        }
        scrim.animate().alpha(0f).setDuration(160).withEndAction {
            try {
                dismiss()
            } catch (_: Throwable) {
            }
        }.start()
    }

    override fun dismiss() {
        stopVoice()
        super.dismiss()
    }
}
