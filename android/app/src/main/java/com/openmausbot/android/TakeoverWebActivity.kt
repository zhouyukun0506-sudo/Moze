package com.openmausbot.android

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.view.Gravity
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Milestone 12 Part 3: the human takeover (or Control Center peek) window for
 * the virtual browser.
 *
 * The live [VirtualWebController] stage (one WebView) is reparented from
 * MainActivity's off-screen corner into this full-screen layout so the person
 * can type the login / 2FA / captcha / payment step the AI must not touch.
 * "Done / Hand back to AI" moves the stage straight back off-screen and
 * finishes the activity. While the takeover is open, agent screenshots of the
 * virtual browser are paused (VirtualWebController.takeoverActive).
 */
class TakeoverWebActivity : Activity() {

    private var handingBack = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val reason = intent.getStringExtra(EXTRA_REASON) ?: ""
        val peek = intent.getBooleanExtra(EXTRA_PEEK, false)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(16, 16, 20))
        }

        val banner = TextView(this).apply {
            text = if (peek) {
                "Virtual Browser (live view)"
            } else {
                "Human Takeover Required: $reason"
            }
            textSize = 16f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.WHITE)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setBackgroundColor(Color.rgb(38, 32, 52))
        }
        root.addView(
            banner,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )

        // The live virtual browser stage fills the rest of the screen.
        val stageSlot = FrameLayout(this)
        root.addView(
            stageSlot,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f,
            ),
        )

        val buttonBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
            setPadding(dp(12), dp(10), dp(12), dp(12))
        }
        val handBack = Button(this).apply {
            text = if (peek) "Close" else "Done / Hand back to AI"
        }
        handBack.setOnClickListener { finishAndHandBack() }
        buttonBar.addView(
            handBack,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )
        root.addView(
            buttonBar,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )

        setContentView(root)

        // Reparent the live stage into this window (both are plain posts, in
        // order: create the stage first if needed, then reparent).
        VirtualWebController.prepareStage()
        VirtualWebController.takeoverForActivity(this, stageSlot)
    }

    override fun onDestroy() {
        if (!handingBack) {
            // Back press / swipe away also hands back.
            handingBack = true
            VirtualWebController.onTakeoverActivityDestroyed(this)
        }
        super.onDestroy()
    }

    /** The Done button path: return the stage to the off-screen slot. */
    fun finishAndHandBack() {
        handingBack = true
        VirtualWebController.onTakeoverActivityDestroyed(this)
        finish()
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    companion object {
        const val EXTRA_REASON = "reason"
        const val EXTRA_PEEK = "peek"

        /** Peek entry from the Control Center: same window, neutral banner. */
        fun peek(context: android.content.Context) {
            val intent = Intent(context, TakeoverWebActivity::class.java)
                .putExtra(EXTRA_PEEK, true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        }
    }
}
