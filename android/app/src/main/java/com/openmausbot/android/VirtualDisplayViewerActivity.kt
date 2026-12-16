package com.openmausbot.android

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.View
import android.widget.Button
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast

/**
 * Milestone 12 Part 4: live viewer for the shell-hosted controlled
 * VirtualDisplay.
 *
 * Pulls PNG frames from [ShellDisplayDaemon]'s loopback socket a few times a
 * second into an ImageView, translates taps and swipes onto the virtual
 * display's coordinate space, and offers "Close Virtual Screen" and
 * "Bring App to Main Screen". Opened from the Control Center (or the Live
 * Update affordance) once a display exists.
 */
class VirtualDisplayViewerActivity : Activity() {

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var imageView: ImageView
    private lateinit var badge: TextView
    @Volatile private var streaming = false
    @Volatile private var busy = false

    private val streamLoop = object : Runnable {
        override fun run() {
            if (!streaming) return
            Thread({
                var frame: Bitmap? = null
                var error = ""
                try {
                    val png = ShellDisplayClient.screenshotPng(applicationContext)
                    if (png != null) frame = BitmapFactory.decodeByteArray(png, 0, png.size)
                } catch (t: Throwable) {
                    error = t.message ?: t.javaClass.simpleName
                }
                handler.post {
                    if (streaming) {
                        val bitmap = frame
                        if (bitmap != null) {
                            imageView.setImageBitmap(bitmap)
                            badge.text = "Virtual Display live"
                        } else {
                            badge.text = "No frame yet${if (error.isBlank()) "" else " ($error)"}"
                        }
                        handler.postDelayed(this, 250)
                    }
                }
            }, "omb-vdisplay-frame").start()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(14, 14, 18))
        }
        badge = TextView(this).apply {
            text = "Virtual Display"
            setTextColor(Color.WHITE)
            setPadding(dp(14), dp(10), dp(14), dp(10))
        }
        root.addView(
            badge,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )
        imageView = ImageView(this).apply {
            adjustViewBounds = true
            setBackgroundColor(Color.BLACK)
            scaleType = ImageView.ScaleType.FIT_CENTER
        }
        // Tap-through: translate viewer taps onto the virtual display.
        imageView.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_UP -> {
                    if (!busy) {
                        busy = true
                        Thread({
                            try {
                                val drawable = imageView.drawable ?: return@Thread
                                val displayed = drawable.bounds
                                val viewW = imageView.width.toFloat()
                                val viewH = imageView.height.toFloat()
                                val bitmapW = drawable.intrinsicWidth.toFloat().coerceAtLeast(1f)
                                val bitmapH = drawable.intrinsicHeight.toFloat().coerceAtLeast(1f)
                                // FIT_CENTER letterboxing.
                                val scale = minOf(viewW / bitmapW, viewH / bitmapH)
                                val offsetX = (viewW - bitmapW * scale) / 2f
                                val offsetY = (viewH - bitmapH * scale) / 2f
                                val vx = ((event.x - offsetX) / scale).toInt()
                                val vy = ((event.y - offsetY) / scale).toInt()
                                if (vx >= 0 && vy >= 0) {
                                    ShellDisplayClient.command(applicationContext, "tap $vx $vy", 5_000)
                                }
                            } catch (_: Throwable) {
                            } finally {
                                busy = false
                            }
                        }, "omb-vdisplay-tap").start()
                    }
                    true
                }
                else -> true
            }
        }
        root.addView(
            imageView,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f,
            ),
        )
        val buttons = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val bringButton = Button(this).apply { text = "Bring App to Main Screen" }
        bringButton.setOnClickListener {
            Thread({
                try {
                    ShellDisplayClient.command(applicationContext, "bring", 20_000)
                    runOnUiThread { Toast.makeText(this, "App brought to the main screen", Toast.LENGTH_SHORT).show() }
                } catch (t: Throwable) {
                    runOnUiThread { Toast.makeText(this, "Bring failed: ${t.message}", Toast.LENGTH_SHORT).show() }
                }
            }, "omb-vdisplay-bring").start()
        }
        val closeButton = Button(this).apply { text = "Close Virtual Screen" }
        closeButton.setOnClickListener {
            Thread({
                try {
                    ShellDisplayClient.close(applicationContext)
                    runOnUiThread { finish() }
                } catch (t: Throwable) {
                    runOnUiThread { Toast.makeText(this, "Close failed: ${t.message}", Toast.LENGTH_SHORT).show() }
                }
            }, "omb-vdisplay-close").start()
        }
        buttons.addView(
            bringButton,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f),
        )
        buttons.addView(
            closeButton,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f),
        )
        root.addView(
            buttons,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )
        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        streaming = true
        handler.post(streamLoop)
    }

    override fun onPause() {
        streaming = false
        handler.removeCallbacks(streamLoop)
        super.onPause()
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
