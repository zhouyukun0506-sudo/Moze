package com.openmausbot.android

import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.dynamicanimation.animation.DynamicAnimation
import androidx.dynamicanimation.animation.SpringAnimation
import androidx.dynamicanimation.animation.SpringForce

/**
 * The composer's attachment sheet: the three places a photo or a file can come
 * from. It opens where the WebView's file chooser used to hand over to the OS
 * picker, so "Attach files" stays inside OpenMausBot's own dark surface. Every
 * glyph is a monochrome vector drawable; no emoji reaches this sheet.
 */
internal class AttachmentSheet(
    private val activity: Activity,
    private val onPick: (Mode) -> Unit,
) : PredictiveSheetDialog(activity) {

    enum class Mode { CAMERA, GALLERY, FILES }

    private val density = activity.resources.displayMetrics.density
    private fun dp(value: Int): Int = (value * density).toInt()

    private lateinit var card: LinearLayout
    private lateinit var scrim: View
    private var answered = false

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
            setPadding(dp(18), dp(10), dp(18), dp(22))
            elevation = dp(18).toFloat()
        }
        root.addView(card, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.BOTTOM
        })
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            root.setPadding(0, bars.top, 0, bars.bottom)
            insets
        }

        buildCard()
        setContentView(root)
        animateSheetIn(card, scrim, dp(420).toFloat(), ::dismissAnimated)
    }

    private fun buildCard() {
        card.addView(View(activity).apply {
            background = GradientDrawable().apply {
                setColor(Color.rgb(92, 92, 100))
                cornerRadius = dp(2).toFloat()
            }
        }, LinearLayout.LayoutParams(dp(38), dp(4)).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(12)
        })

        val header = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), 0, dp(2), dp(6))
        }
        header.addView(TextView(activity).apply {
            text = activity.getString(R.string.attach_sheet_title)
            setTextColor(Color.rgb(244, 244, 246))
            textSize = 17f
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        header.addView(ImageView(activity).apply {
            setImageResource(R.drawable.ic_close)
            setColorFilter(Color.rgb(154, 154, 165))
            setPadding(dp(9), dp(9), dp(9), dp(9))
            background = ripple(dp(18).toFloat())
            contentDescription = activity.getString(R.string.attach_sheet_close)
            setOnClickListener { dismissAnimated() }
        }, LinearLayout.LayoutParams(dp(38), dp(38)))
        card.addView(header, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        val cameraResolves = try {
            activity.packageManager
                .queryIntentActivities(android.content.Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE), 0)
                .isNotEmpty()
        } catch (_: Throwable) {
            true
        }
        if (cameraResolves) {
            card.addView(row(
                R.drawable.ic_camera,
                activity.getString(R.string.attach_camera),
                activity.getString(R.string.attach_camera_hint),
                Mode.CAMERA,
            ))
        }
        card.addView(row(
            R.drawable.ic_photo,
            activity.getString(R.string.attach_gallery),
            activity.getString(R.string.attach_gallery_hint),
            Mode.GALLERY,
        ))
        card.addView(row(
            R.drawable.ic_folder,
            activity.getString(R.string.attach_files),
            activity.getString(R.string.attach_files_hint),
            Mode.FILES,
        ))
    }

    private fun row(icon: Int, title: String, hint: String, mode: Mode): View {
        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(13), dp(10), dp(13))
            background = ripple(dp(14).toFloat())
            isClickable = true
            isFocusable = true
        }
        row.addView(ImageView(activity).apply {
            setImageResource(icon)
            setColorFilter(Color.rgb(226, 226, 234))
        }, LinearLayout.LayoutParams(dp(23), dp(23)).apply { marginEnd = dp(14) })
        val text = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
        }
        text.addView(TextView(activity).apply {
            this.text = title
            setTextColor(Color.rgb(244, 244, 246))
            textSize = 15f
            setTypeface(typeface, Typeface.NORMAL)
        })
        text.addView(TextView(activity).apply {
            this.text = hint
            setTextColor(Color.rgb(154, 154, 165))
            textSize = 11.5f
            setPadding(0, dp(2), 0, 0)
        })
        row.addView(text, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        row.setOnClickListener { choose(mode) }
        return row
    }

    private fun ripple(radius: Float): RippleDrawable {
        val content = GradientDrawable().apply {
            setColor(Color.TRANSPARENT)
            cornerRadius = radius
        }
        val mask = GradientDrawable().apply { cornerRadius = radius }
        return RippleDrawable(ColorStateList.valueOf(Color.argb(38, 255, 255, 255)), content, mask)
    }

    private fun choose(mode: Mode) {
        if (answered) return
        answered = true
        onPick(mode)
        dismissAnimated()
    }

    fun dismissAnimated() {
        if (!isShowing) return
        stopSheetEntrance()
        card.animate().cancel()
        SpringAnimation(card, DynamicAnimation.TRANSLATION_Y, dp(520).toFloat()).apply {
            spring = SpringForce(dp(520).toFloat()).apply {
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
        if (!answered) answered = true
        super.dismiss()
    }
}
