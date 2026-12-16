package com.openmausbot.android

import android.app.Activity
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import org.json.JSONObject
import org.json.JSONTokener

/**
 * Phase 1 of the native shell: a 56dp top bar above the WebView that replaces
 * the web app's own chat header on chat threads.
 *
 * The WebView keeps the whole window. Predictive back and [WebBackWindows] move
 * the live WebView between native windows, so its parent must stay the root
 * FrameLayout; the bar floats above it instead of changing the WebView layout.
 * When the WebView is hosted by another window (a chat thread opened as a
 * [WebBackActivity]), the same bar moves along with it. The page reserves the
 * bar's height in CSS ([ogb-shim.js]) and stops at the bar's bottom edge, so
 * nothing hides under it. Screens without a chat hide the bar and the page gets
 * its full height back.
 *
 * State is pulled from the page: `window.__ombShellState()` reports the thread
 * title, whether the bar belongs on this screen and whether the header has an
 * overflow button. Back calls `window.__ombShowHome()`; More calls
 * `window.__ombShellMore()`, which clicks the web header's own overflow button.
 */
internal class NativeShell(
    private val activity: Activity,
    private val webView: WebView,
    private val mainRoot: FrameLayout,
) {
    private val density = activity.resources.displayMetrics.density
    private val handler = Handler(Looper.getMainLooper())

    /** Header + status-bar strip; MainActivity adds it to the root above the WebView. */
    val view: LinearLayout = LinearLayout(activity)

    private val backButton = ImageButton(activity)
    private val moreButton = ImageButton(activity)
    private val titleView = TextView(activity)

    private var destroyed = false
    private var lastTitle = ""
    private var lastVisible = false
    private var lastHasOverflow = false

    private val poll = object : Runnable {
        override fun run() {
            if (destroyed) return
            syncHost()
            val state = (activity as? LifecycleOwner)?.lifecycle?.currentState
            if (state == null || state.isAtLeast(Lifecycle.State.RESUMED)) refresh()
            handler.postDelayed(this, POLL_MS)
        }
    }

    init {
        view.orientation = LinearLayout.HORIZONTAL
        view.gravity = Gravity.CENTER_VERTICAL
        view.visibility = View.GONE
        view.setBackgroundColor(DEFAULT_BACKGROUND)
        view.elevation = dp(3).toFloat()
        view.setPadding(dp(4), 0, dp(4), 0)
        view.layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            dp(BAR_DP),
            Gravity.TOP,
        )
        ViewCompat.setOnApplyWindowInsetsListener(view) { _, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
            )
            setInsets(bars.left, bars.top, bars.right)
            insets
        }

        backButton.apply {
            setImageResource(R.drawable.ic_chevron_left)
            imageTintList = ColorStateList.valueOf(TEXT_DARK)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(12), dp(12), dp(12), dp(12))
            background = ripple(dp(24).toFloat())
            contentDescription = activity.getString(R.string.shell_back)
            setOnClickListener { backToBotList() }
        }
        moreButton.apply {
            setImageResource(R.drawable.ic_more)
            imageTintList = ColorStateList.valueOf(TEXT_DARK)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(12), dp(12), dp(12), dp(12))
            background = ripple(dp(24).toFloat())
            contentDescription = activity.getString(R.string.shell_more)
            visibility = View.INVISIBLE
            setOnClickListener { openMore() }
        }
        titleView.apply {
            setTextColor(TEXT_DARK)
            textSize = 16f
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            gravity = Gravity.CENTER
            setSingleLine(true)
            setIncludeFontPadding(false)
        }

        view.addView(backButton, LinearLayout.LayoutParams(dp(BUTTON_DP), dp(BUTTON_DP)))
        view.addView(
            titleView,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f).apply {
                marginStart = dp(4)
                marginEnd = dp(4)
            },
        )
        view.addView(moreButton, LinearLayout.LayoutParams(dp(BUTTON_DP), dp(BUTTON_DP)))

        handler.postDelayed(poll, POLL_MS)
    }

    /**
     * Keeps the bar on the window that currently hosts the WebView: the main
     * activity normally, or the [WebBackActivity] a chat thread opens in.
     */
    private fun syncHost() {
        val bar = view
        val hostRoot = try {
            webView.rootView
        } catch (_: Throwable) {
            return
        }
        if (hostRoot === mainRoot.rootView) {
            if (bar.parent !== mainRoot) {
                (bar.parent as? ViewGroup)?.removeView(bar)
                mainRoot.addView(bar, 1.coerceAtMost(mainRoot.childCount))
                ViewCompat.requestApplyInsets(bar)
            }
            return
        }
        val hostContent = try {
            hostRoot.findViewById<ViewGroup>(android.R.id.content) as? FrameLayout
        } catch (_: Throwable) {
            null
        } ?: return
        if (bar.parent !== hostContent) {
            (bar.parent as? ViewGroup)?.removeView(bar)
            hostContent.addView(bar)
            ViewCompat.requestApplyInsets(bar)
        }
    }

    /** System-bar insets in px; the bar pads the status bar and stays 56dp tall. */
    fun setInsets(left: Int, top: Int, right: Int) {
        if (destroyed) return
        view.setPadding(dp(4) + left, top, dp(4) + right, 0)
        val params = view.layoutParams as? FrameLayout.LayoutParams ?: return
        val height = top + dp(BAR_DP)
        if (params.height != height) {
            params.height = height
            view.layoutParams = params
        }
    }

    /** The page's own surface colour, so the bar blends into the app background. */
    fun setPageColors(background: Int, light: Boolean) {
        if (destroyed) return
        // Trust the actual colour over the page's theme flag: a wrong flag made
        // the title invisible (dark text on a dark bar) on some devices.
        val luminance = (0.2126 * Color.red(background) + 0.7152 * Color.green(background) +
            0.0722 * Color.blue(background)) / 255.0
        val darkSurface = luminance < 0.55
        val text = if (darkSurface) Color.WHITE else Color.rgb(24, 24, 27)
        view.setBackgroundColor(background)
        view.elevation = dp(3).toFloat()
        titleView.setTextColor(text)
        backButton.imageTintList = ColorStateList.valueOf(text)
        moreButton.imageTintList = ColorStateList.valueOf(text)
    }

    /** Re-read the page state now; called on back-state changes and from a poll. */
    fun refresh() {
        if (destroyed) return
        if (webView.visibility != View.VISIBLE) {
            apply("", false, false)
            return
        }
        try {
            webView.evaluateJavascript(STATE_JS) { raw -> parseState(raw) }
        } catch (_: Throwable) {
        }
    }

    fun destroy() {
        destroyed = true
        handler.removeCallbacksAndMessages(null)
        (view.parent as? ViewGroup)?.removeView(view)
    }

    private fun parseState(raw: String?) {
        if (destroyed || raw.isNullOrBlank() || raw == "null") {
            apply("", false, false)
            return
        }
        val json = try {
            val decoded = JSONTokener(raw).nextValue() as? String
            if (decoded.isNullOrEmpty()) null else JSONObject(decoded)
        } catch (_: Throwable) {
            null
        }
        if (json == null) {
            apply("", false, false)
            return
        }
        val title = json.optString("title").ifBlank {
            try { webView.title.orEmpty() } catch (_: Throwable) { "" }
        }
        apply(title, json.optBoolean("visible", false), json.optBoolean("hasOverflow", false))
    }

    private fun apply(title: String, visible: Boolean, hasOverflow: Boolean) {
        if (destroyed) return
        if (!visible) {
            if (lastVisible) {
                lastVisible = false
                lastTitle = ""
                view.visibility = View.GONE
                // The bar was covering the WebView's status-bar strip; repaint it
                // so no stale pixels from the previous screen stay visible.
                webView.invalidate()
            }
            return
        }
        if (!lastVisible) {
            lastVisible = true
            view.visibility = View.VISIBLE
            ViewCompat.requestApplyInsets(view)
        }
        if (title != lastTitle) {
            lastTitle = title
            titleView.text = title
        }
        if (hasOverflow != lastHasOverflow) {
            lastHasOverflow = hasOverflow
            moreButton.visibility = if (hasOverflow) View.VISIBLE else View.INVISIBLE
        }
    }

    private fun backToBotList() {
        try {
            webView.evaluateJavascript(BACK_JS, null)
        } catch (_: Throwable) {
        }
    }

    private fun openMore() {
        try {
            webView.evaluateJavascript("window.__ombShellMore&&window.__ombShellMore();", null)
        } catch (_: Throwable) {
        }
    }

    private fun ripple(radius: Float): RippleDrawable {
        val content = GradientDrawable().apply {
            setColor(Color.TRANSPARENT)
            cornerRadius = radius
        }
        val mask = GradientDrawable().apply { cornerRadius = radius }
        return RippleDrawable(ColorStateList.valueOf(Color.argb(38, 255, 255, 255)), content, mask)
    }

    private fun dp(value: Int): Int = (value * density).toInt()

    private companion object {
        const val BAR_DP = 56
        const val BUTTON_DP = 48
        const val POLL_MS = 250L
        val DEFAULT_BACKGROUND: Int = Color.rgb(20, 20, 20)
        val TEXT_DARK: Int = Color.rgb(244, 244, 246)
        val TEXT_LIGHT: Int = Color.rgb(20, 20, 20)
        const val STATE_JS = "(function(){try{var s=window.__ombShellState&&window.__ombShellState();" +
            "return s?JSON.stringify(s):''}catch(e){return ''}})()"
        const val BACK_JS = "(function(){try{if(window.__ombShowHome&&window.__ombShowHome())return true;" +
            "return window.__ombOpenSidebar?window.__ombOpenSidebar():false}catch(e){return false}})()"
    }
}
