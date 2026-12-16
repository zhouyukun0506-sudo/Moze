package com.openmausbot.android

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import org.json.JSONObject

/**
 * The horizontal "curtain": the chat and browser pages live in one long strip
 * that can be dragged sideways. Tapping a column snaps it to the centre and the
 * others dim and scale down slightly, so the page you are reading is always the
 * readable one. On wide screens two columns are visible at once, on phones one.
 *
 * The chat column hosts the app's live WebView (reparented, never reloaded).
 * Browser columns are real WebViews with the same safe-scheme policy; the
 * first column is always the chat, the rest are browser pages in opening order.
 */
internal class ChatBrowserSplit(
    private val activity: Activity,
    private val root: FrameLayout,
    private val webView: WebView,
) : BrowserPanes.SplitHost {

    private val density = activity.resources.displayMetrics.density
    private fun dp(value: Int): Int = (value * density).toInt()

    private var active = false
    private var installed = false
    private var originalParams: FrameLayout.LayoutParams? = null
    private var webParent: ViewGroup? = null

    private val dim = View(activity).apply {
        setBackgroundColor(Color.argb(168, 8, 9, 10))
        visibility = View.GONE
    }
    private val container = FrameLayout(activity).apply {
        visibility = View.GONE
        setBackgroundColor(Color.rgb(10, 10, 11))
    }
    private val strip = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
    private var snapAnimator: android.animation.ValueAnimator? = null

    private val scroller = object : HorizontalScrollView(activity) {
        override fun onTouchEvent(event: android.view.MotionEvent): Boolean {
            if (event.actionMasked == android.view.MotionEvent.ACTION_DOWN) {
                snapAnimator?.cancel()
            }
            val handled = super.onTouchEvent(event)
            if (event.actionMasked == android.view.MotionEvent.ACTION_UP ||
                event.actionMasked == android.view.MotionEvent.ACTION_CANCEL
            ) {
                snapToNearestColumn()
            }
            return handled
        }

        // The system fling fights our snap animator and leaves the strip at an
        // arbitrary offset. Every release goes through the snap instead.
        override fun fling(velocityX: Int) {
            snapToNearestColumn()
        }

        override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
            super.onScrollChanged(l, t, oldl, oldt)
            updateFocusTransforms()
        }
    }.apply {
        isHorizontalScrollBarEnabled = false
        isFillViewport = true
        addView(strip, ViewGroup.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    /** Column index whose centre is closest to the viewport centre. */
    private fun snapToNearestColumn() {
        val column = columnWidth()
        if (column < 1) return
        val step = column + 2 * dp(8)
        val index = ((scroller.scrollX + step / 2) / step)
            .coerceIn(0, (strip.childCount - 1).coerceAtLeast(0))
        animateSnapTo(index * step + dp(8))
    }

    /** OPPO-style follow: the column under the viewport centre grows and brightens continuously. */
    private fun updateFocusTransforms() {
        val column = columnWidth()
        if (column < 1) return
        val viewport = if (root.width > 0) root.width else activity.resources.displayMetrics.widthPixels
        val step = column + 2 * dp(8)
        val centre = scroller.scrollX + viewport / 2f
        for (index in 0 until strip.childCount) {
            val child = strip.getChildAt(index)
            val columnCentre = strip.paddingLeft + index * step + column / 2f
            val distance = kotlin.math.abs(centre - columnCentre) / column
            val k = distance.coerceIn(0f, 1f)
            child.scaleX = 1f - 0.14f * k
            child.scaleY = 1f - 0.14f * k
            child.alpha = 1f - 0.5f * k
            child.elevation = dp(10).toFloat() * (1f - k)
        }
    }

    private fun animateSnapTo(target: Int) {
        val clamped = target.coerceAtLeast(0)
        if (kotlin.math.abs(scroller.scrollX - clamped) < 2) return
        snapAnimator?.cancel()
        snapAnimator = android.animation.ValueAnimator.ofInt(scroller.scrollX, clamped).apply {
            duration = 260L
            interpolator = android.view.animation.DecelerateInterpolator(1.6f)
            addUpdateListener { animation -> scroller.scrollTo(animation.animatedValue as Int, 0) }
            start()
        }
    }
    private val chatColumn = FrameLayout(activity)
    private val browserColumns = ArrayList<WebView>()
    private val columnTitles = ArrayList<TextView>()
    private val pill = TextView(activity).apply {
        text = "Browser"
        setTextColor(Color.WHITE)
        textSize = 13f
        setPadding(dp(16), dp(9), dp(16), dp(9))
        elevation = dp(8).toFloat()
        background = GradientDrawable().apply {
            cornerRadius = dp(22).toFloat()
            setColor(Color.rgb(0, 153, 87))
        }
        setOnClickListener { toggle() }
    }

    private val roundedOutline = object : android.view.ViewOutlineProvider() {
        override fun getOutline(view: View, outline: android.graphics.Outline) {
            outline.setRoundRect(0, 0, view.width, view.height, dp(20).toFloat())
        }
    }

    private fun styleColumn(view: View) {
        view.clipToOutline = true
        view.outlineProvider = roundedOutline
        view.elevation = dp(2).toFloat()
    }

    /**
     * WebView claims horizontal gestures for itself once it starts scrolling, so
     * the curtain could not be dragged from inside a page. This relay detects a
     * horizontal gesture before the WebView does, intercepts it and drives the
     * scroller directly; taps still reach the page.
     */
    private inner class DragRelay(context: android.content.Context) : FrameLayout(context) {
        private var downX = 0f
        private var downY = 0f
        private var dragging = false

        // A WebView calls requestDisallowInterceptTouchEvent(true) as soon as it
        // sees a touch, which would stop the relay (and the curtain) from ever
        // seeing the gesture. Swallow that request: taps still reach the page,
        // horizontal moves are claimed here.
        override fun requestDisallowInterceptTouchEvent(disallowIntercept: Boolean) {
            super.requestDisallowInterceptTouchEvent(false)
        }

        override fun onInterceptTouchEvent(ev: android.view.MotionEvent): Boolean {
            when (ev.actionMasked) {
                android.view.MotionEvent.ACTION_DOWN -> {
                    downX = ev.x
                    downY = ev.y
                    dragging = false
                }
                android.view.MotionEvent.ACTION_MOVE -> {
                    val dx = ev.x - downX
                    val dy = ev.y - downY
                    if (!dragging && kotlin.math.abs(dx) > kotlin.math.abs(dy) + dp(6) &&
                        kotlin.math.abs(dx) > dp(12)
                    ) {
                        dragging = true
                    }
                    if (dragging) return true
                }
                android.view.MotionEvent.ACTION_UP,
                android.view.MotionEvent.ACTION_CANCEL -> dragging = false
            }
            return false
        }

        override fun onTouchEvent(ev: android.view.MotionEvent): Boolean {
            when (ev.actionMasked) {
                android.view.MotionEvent.ACTION_DOWN -> {
                    downX = ev.x
                }
                android.view.MotionEvent.ACTION_MOVE -> {
                    val dx = downX - ev.x
                    scroller.scrollBy(dx.toInt(), 0)
                    downX = ev.x
                }
                android.view.MotionEvent.ACTION_UP,
                android.view.MotionEvent.ACTION_CANCEL -> {
                    dragging = false
                    snapToNearestColumn()
                }
            }
            return true
        }
    }

    fun install() {
        if (installed) return
        installed = true
        root.addView(
            dim,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        container.addView(
            scroller,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        root.addView(
            container,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        ViewCompat.setOnApplyWindowInsetsListener(container) { view, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
            )
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        chatColumn.setBackgroundColor(Color.rgb(14, 14, 15))
        styleColumn(chatColumn)
        strip.addView(chatColumn, LinearLayout.LayoutParams(dp(320), LinearLayout.LayoutParams.MATCH_PARENT))
        val pillParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.END or Gravity.BOTTOM,
        )
        pillParams.setMargins(0, 0, dp(16), dp(132))
        root.addView(pill, pillParams)
    }

    fun toggle() {
        if (active) close() else open(null)
    }

    fun open(url: String?) {
        if (!active) show()
        if (url != null) {
            addBrowserColumn(url, focus = true)
        } else if (browserColumns.isNotEmpty()) {
            centerOn(strip.indexOfChild(browserColumns.last().parent as View))
        }
    }

    fun openPanes(urls: List<String>): Boolean {
        if (!active) show()
        if (urls.isEmpty()) return false
        urls.forEachIndexed { index, url -> addBrowserColumn(url, focus = index == urls.lastIndex) }
        return true
    }

    fun close() {
        if (!active) return
        active = false
        BrowserPanes.registerSplitHost(null)
        container.animate().alpha(0f).setDuration(180).withEndAction {
            container.visibility = View.GONE
            container.alpha = 1f
            dim.visibility = View.GONE
        }.start()
        pill.text = "Browser"
        webView.postDelayed({ restoreChat() }, 190)
    }

    private fun restoreChat() {
        if (chatColumn.childCount == 0) return
        (chatColumn.getChildAt(0) as? FrameLayout)?.let { relay ->
            if (relay.childCount > 0) {
                val page = relay.getChildAt(0)
                relay.removeView(page)
                (webView.parent as? ViewGroup)?.removeView(webView)
                originalParams?.let { params ->
                    webParent?.addView(page, params)
                }
            }
        }
        strip.removeView(chatColumn)
        originalParams?.let { params ->
            webParent?.let { parent ->
                if (webView.parent !== parent) {
                    (webView.parent as? ViewGroup)?.removeView(webView)
                    parent.addView(webView, params)
                }
            }
        }
        webView.post {
            webView.requestLayout()
            webView.invalidate()
        }
    }

    private fun show() {
        active = true
        originalParams = webView.layoutParams as? FrameLayout.LayoutParams
        webParent = webView.parent as? ViewGroup
        (webView.parent as? ViewGroup)?.removeView(webView)
        val chatRelay = DragRelay(activity).apply {
            addView(
                webView,
                FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT,
                ),
            )
        }
        chatColumn.addView(
            chatRelay,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        container.visibility = View.VISIBLE
        dim.visibility = View.VISIBLE
        layoutColumns(focus = 0, animate = false)
        container.alpha = 0f
        strip.scaleX = 0.94f
        strip.scaleY = 0.94f
        container.animate().alpha(1f).setDuration(200).start()
        strip.animate().scaleX(1f).scaleY(1f).setDuration(240)
            .setInterpolator(android.view.animation.DecelerateInterpolator(1.4f)).start()
        BrowserPanes.registerSplitHost(this)
        pill.text = "Close"
    }

    private fun addBrowserColumn(url: String?, focus: Boolean) {
        val column = FrameLayout(activity).apply {
            setBackgroundColor(Color.rgb(18, 18, 20))
            clipToOutline = true
            outlineProvider = object : android.view.ViewOutlineProvider() {
                override fun getOutline(view: View, outline: android.graphics.Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, dp(18).toFloat())
                }
            }
        }
        val bar = TextView(activity).apply {
            text = url ?: "Browser"
            setTextColor(Color.rgb(232, 232, 236))
            textSize = 13f
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.MIDDLE
            setPadding(dp(16), 0, dp(16), 0)
            gravity = Gravity.CENTER_VERTICAL
        }
        val chrome = FrameLayout(activity).apply {
            setBackgroundColor(Color.rgb(23, 23, 26))
            addView(
                bar,
                FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, dp(44)),
            )
            val close = TextView(activity).apply {
                text = "\u00D7"
                setTextColor(Color.rgb(200, 200, 205))
                textSize = 18f
                gravity = Gravity.CENTER
                setPadding(0, 0, 0, 0)
                val lp = FrameLayout.LayoutParams(dp(44), dp(44), Gravity.END)
                addView(this, lp)
                setOnClickListener {
                    val index = strip.indexOfChild(column)
                    removeColumn(index)
                }
            }
            setOnClickListener { centerOn(strip.indexOfChild(column)) }
        }
        column.addView(chrome, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, dp(44)))
        val page = buildWebView()
        page.setPadding(0, 0, 0, 0)
        val relay = DragRelay(activity).apply {
            addView(
                page,
                FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT,
                ),
            )
        }
        column.addView(
            relay,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ).apply { topMargin = dp(44) },
        )
        page.loadUrl(url ?: BROWSER_HOME)
        styleColumn(column)
        browserColumns.add(page)
        columnTitles.add(bar)
        strip.addView(column, strip.childCount, LinearLayout.LayoutParams(columnWidth(), LinearLayout.LayoutParams.MATCH_PARENT))
        page.setOnTouchListener { _, e ->
            if (e.actionMasked == android.view.MotionEvent.ACTION_UP) centerOn(strip.indexOfChild(column))
            false
        }
        layoutColumns(focus = if (focus) browserColumns.size else strip.indexOfChild(column), animate = true)
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun buildWebView(): WebView {
        return WebView(activity).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.loadWithOverviewMode = true
            settings.useWideViewPort = true
            settings.setSupportZoom(true)
            setBackgroundColor(Color.rgb(16, 16, 18))
            webViewClient = WebViewClient()
        }
    }

    private fun columnWidth(): Int {
        val width = root.width.takeIf { it > 0 } ?: activity.resources.displayMetrics.widthPixels
        return if (isWide()) (width * 0.62f).toInt() else (width * 0.92f).toInt()
    }

    private fun isWide(): Boolean {
        val metrics = activity.resources.displayMetrics
        val width = root.width.takeIf { it > 0 } ?: metrics.widthPixels
        return (width / metrics.density) >= WIDE_WIDTH_DP
    }

    private fun layoutColumns(focus: Int, animate: Boolean) {
        val column = columnWidth()
        val viewport = root.width.takeIf { it > 0 } ?: activity.resources.displayMetrics.widthPixels
        val side = if (isWide()) 0 else ((viewport - column) / 2).coerceAtLeast(0)
        strip.setPadding(side, 0, side, 0)
        for (index in 0 until strip.childCount) {
            val child = strip.getChildAt(index)
            child.layoutParams = (child.layoutParams as LinearLayout.LayoutParams).apply {
                width = column
                height = LinearLayout.LayoutParams.MATCH_PARENT
                val gap = dp(8)
                setMargins(gap, dp(10), gap, dp(10))
            }
            child.clipToOutline = true
            child.outlineProvider = roundedOutline
        }
        val target = (focus * (column + 2 * dp(8))).coerceAtLeast(0)
        if (animate) {
            animateSnapTo(target)
        } else {
            scroller.scrollTo(target, 0)
        }
        updateFocusTransforms()
    }

    private fun removeColumn(index: Int) {
        if (index <= 0 || index >= strip.childCount) return
        val view = strip.getChildAt(index)
        val page = browserColumns.firstOrNull { it.parent?.parent === view }
        if (page != null) {
            browserColumns.remove(page)
            page.destroy()
        }
        strip.removeViewAt(index)
        layoutColumns(focus = (index - 1).coerceAtLeast(0), animate = true)
    }

    private fun centerOn(index: Int) {
        if (index < 0) return
        val column = columnWidth()
        if (column < 1) return
        animateSnapTo(index * (column + 2 * dp(8)) + dp(8))
    }

    // ------------------------------------------------------- BrowserPanes.SplitHost

    override fun isSplitActive(): Boolean = active

    override fun openInSplit(url: String?, botId: String?, threadId: String?): Boolean {
        open(url)
        return active
    }

    override fun openSplit(url: String?, botId: String?, threadId: String?): Boolean {
        open(url)
        return active
    }

    override fun paneState(): JSONObject = JSONObject()
        .put("open", active)
        .put("columns", strip.childCount)
        .put("url", browserColumns.lastOrNull()?.url)

    private companion object {
        const val WIDE_WIDTH_DP = 700
        const val BROWSER_HOME = "about:blank"
    }
}
