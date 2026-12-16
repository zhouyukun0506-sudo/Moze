package com.openmausbot.android

import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.LinearLayout

/**
 * The browser's page region: one or more [WebView] pages shown side by side with
 * a draggable divider between them.
 *
 * It is deliberately dumb: it does not know about tabs, profiles or URLs. The
 * owner ([BrowserSurface]) hands it the pages that should be visible and gets
 * callbacks for ratio changes and which pane the person tapped. That makes the
 * same view usable full-screen inside [BrowserActivity] and embedded next to
 * the chat by the split-layout host.
 *
 * Split ratios snap to useful presets on release (50/50, 90/10, equal thirds),
 * so two pages cannot end up at an unusable 99/1 split.
 */
internal class BrowserPaneView(context: Context) : FrameLayout(context) {

    data class Page(val tabId: String, val webView: WebView, val title: String)

    private val row = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT)
    }

    private val pages = ArrayList<Page>()
    private val slots = ArrayList<Slot>()
    private var ratios = floatArrayOf(1f)

    /** Called after a divider drag snaps with the final ratios (sums to 1). */
    var onRatiosChanged: ((FloatArray) -> Unit)? = null

    /** Called when the person taps a pane, with that pane's tab id. */
    var onPaneActivated: ((String) -> Unit)? = null

    /** Called when the person pulls down at the top of a page. */
    var onPullRefresh: ((String) -> Unit)? = null

    private val density = context.resources.displayMetrics.density
    private fun dp(value: Int): Int = (value * density).toInt()

    init {
        setBackgroundColor(Color.WHITE)
        addView(row)
    }

    /** Replaces the visible page set, keeping WebView instances alive across updates. */
    fun showPages(visible: List<Page>, wantedRatios: FloatArray? = null) {
        val sameSet = visible.size == pages.size && visible.indices.all { visible[it].tabId == pages[it].tabId }
        if (wantedRatios != null && wantedRatios.size == visible.size) ratios = normalise(wantedRatios)
        if (sameSet) {
            for (index in visible.indices) {
                val page = visible[index]
                pages[index] = page
                val slot = slots[index]
                if (page.webView.parent !== slot.frame) {
                    (page.webView.parent as? ViewGroup)?.removeView(page.webView)
                    slot.frame.addView(page.webView, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
                }
                page.webView.visibility = View.VISIBLE
            }
            applyWeights()
            return
        }
        // Different set: detach the old panes (WebViews stay owned by the surface).
        for (slot in slots) {
            for (index in 0 until slot.frame.childCount) {
                (slot.frame.getChildAt(index) as? WebView)?.let { slot.frame.removeView(it) }
            }
            row.removeView(slot.frame)
            (slot.frame.parent as? ViewGroup)?.removeView(slot.frame)
        }
        slots.clear()
        pages.clear()
        pages.addAll(visible)
        if (ratios.size != visible.size) ratios = normalise(FloatArray(visible.size) { 1f })
        for ((index, page) in visible.withIndex()) {
            val frame = FrameLayout(context).apply {
                setBackgroundColor(Color.WHITE)
                isClickable = true
                setOnTouchListener { _, event ->
                    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
                        onPaneActivated?.invoke(page.tabId)
                    }
                    false
                }
            }
            val web = page.webView
            (web.parent as? ViewGroup)?.removeView(web)
            frame.addView(web, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            web.visibility = View.VISIBLE
            web.setOnLongClickListener(null)
            val slot = Slot(page.tabId, frame)
            slots.add(slot)
            row.addView(frame, LinearLayout.LayoutParams(0, LayoutParams.MATCH_PARENT, ratios[index]))
            if (index < visible.size - 1) {
                val divider = makeDivider(index)
                row.addView(divider, LinearLayout.LayoutParams(dp(7), LayoutParams.MATCH_PARENT))
            }
        }
        applyWeights()
    }

    /** Current split ratios (sums to 1). */
    fun ratios(): FloatArray = ratios.copyOf()

    fun setRatios(values: FloatArray) {
        if (values.size != pages.size || pages.isEmpty()) return
        ratios = normalise(values)
        applyWeights()
        onRatiosChanged?.invoke(ratios.copyOf())
    }

    /** The tab id of the pane under [x] in view coordinates, or null. */
    fun tabAt(x: Float): String? {
        var left = 0f
        for (slot in slots) {
            val width = slot.frame.width.toFloat()
            if (x >= left && x <= left + width) return slot.tabId
            left += width + dp(7)
        }
        return null
    }

    private fun applyWeights() {
        for ((index, slot) in slots.withIndex()) {
            val params = slot.frame.layoutParams as? LinearLayout.LayoutParams ?: continue
            params.weight = ratios.getOrElse(index) { 1f / slots.size }
            slot.frame.layoutParams = params
        }
        row.requestLayout()
    }

    private fun makeDivider(index: Int): View {
        return View(context).apply {
            setBackgroundColor(Color.rgb(42, 42, 49))
            setOnTouchListener(DividerTouch(index))
        }
    }

    private inner class DividerTouch(private val index: Int) : OnTouchListener {
        private var downX = 0f
        private var start = floatArrayOf()

        override fun onTouch(view: View, event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    start = ratios.copyOf()
                    return true
                }
                MotionEvent.ACTION_MOVE -> {
                    if (start.size < 2) return true
                    val total = row.width.toFloat().coerceAtLeast(1f)
                    val delta = (event.rawX - downX) / total
                    val next = start.copyOf()
                    val left = (start[index] + delta).coerceIn(MIN_SHARE, 1f - MIN_SHARE * (next.size - 1))
                    next[index] = left
                    // Give the rest of the freed space to the neighbour on the right,
                    // so the other panes stay where they are.
                    var remaining = 1f - left
                    val tailCount = next.size - index - 1
                    for (position in index + 1 until next.size) {
                        next[position] = if (position == next.size - 1) remaining else remaining / tailCount
                        remaining -= next[position]
                    }
                    ratios = normalise(next)
                    applyWeights()
                    return true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    ratios = snap(ratios)
                    applyWeights()
                    onRatiosChanged?.invoke(ratios.copyOf())
                    return true
                }
            }
            return false
        }
    }

    private fun snap(values: FloatArray): FloatArray {
        if (values.size == 2) {
            val presets = listOf(
                floatArrayOf(0.5f, 0.5f),
                floatArrayOf(0.9f, 0.1f),
                floatArrayOf(0.1f, 0.9f),
                floatArrayOf(0.67f, 0.33f),
                floatArrayOf(0.33f, 0.67f),
            )
            val best = presets.minByOrNull { preset ->
                kotlin.math.abs(preset[0] - values[0]) + kotlin.math.abs(preset[1] - values[1])
            }
            return if (best != null && kotlin.math.abs(best[0] - values[0]) < SNAP_DISTANCE) best.copyOf() else normalise(values)
        }
        if (values.size == 3) {
            val equal = floatArrayOf(1f / 3, 1f / 3, 1f / 3)
            val drift = values.indices.sumOf { kotlin.math.abs(values[it] - equal[it]).toDouble() }
            if (drift < SNAP_DISTANCE * 2) return equal
        }
        return normalise(values)
    }

    private fun normalise(values: FloatArray): FloatArray {
        if (values.isEmpty()) return floatArrayOf(1f)
        val safe = values.map { if (it.isFinite() && it > 0f) it else 0.01f }
        val sum = safe.sum()
        if (sum <= 0f) return FloatArray(values.size) { 1f / values.size }
        return FloatArray(values.size) { safe[it] / sum }
    }

    private data class Slot(val tabId: String, val frame: FrameLayout)

    private companion object {
        const val MIN_SHARE = 0.12f
        const val SNAP_DISTANCE = 0.09f
    }
}
