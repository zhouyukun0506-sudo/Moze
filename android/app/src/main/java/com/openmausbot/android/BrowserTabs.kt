package com.openmausbot.android

import android.annotation.SuppressLint
import android.content.Context
import android.os.SystemClock
import android.view.MotionEvent
import android.webkit.WebView
import org.json.JSONObject

/**
 * One tab of the Android virtual browser.
 *
 * A tab owns one [WebView] and the small amount of state the native chrome and
 * the bridge need to describe it. The activity keeps the tab list, the tab
 * strip, and which tab is active; this class stays plain data so snapshotting
 * from any thread is cheap (the activity is on the main thread when it builds
 * a snapshot).
 */
internal class BrowserTab(
    val id: String,
    var webView: WebView,
) {
    var title: String? = null
    var url: String? = null
    var loading = false
    var progress = 0
    var error: JSONObject? = null
    var rendererGone = false
    var findQuery = ""
    var findMatches = 0
    var findActive = 0
    var startedAt = System.currentTimeMillis()

    fun snapshot(active: Boolean): JSONObject = JSONObject().apply {
        put("tabId", id)
        put("title", title ?: "")
        put("url", url ?: "")
        put("loading", loading)
        put("progress", progress)
        put("active", active)
        put("error", error ?: JSONObject.NULL)
    }
}

/**
 * A [WebView] with a pull-to-refresh affordance.
 *
 * The phone's browser has no pull-to-refresh gesture built in; a person who
 * pulls down at the top of a page expects the page to reload. The gesture is
 * only recognised while the page is scrolled to its top, so normal scrolling
 * and link taps are untouched. [onPull] runs on the UI thread.
 */
internal class BrowserPullWebView(
    context: Context,
    private val onPull: () -> Unit,
) : WebView(context) {

    private var pullStartY = 0f
    private var pulling = false
    private var triggered = false

    /** Set false while the WebView is being reattached or torn down. */
    var pullEnabled = true

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (pullEnabled) {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pullStartY = event.y
                    pulling = !canScrollVertically(-1)
                    triggered = false
                }
                MotionEvent.ACTION_MOVE -> {
                    if (pulling && !triggered && event.y - pullStartY > PULL_THRESHOLD_DP * resources.displayMetrics.density) {
                        triggered = true
                        onPull()
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    pulling = false
                    triggered = false
                }
            }
        }
        return super.onTouchEvent(event)
    }

    private companion object {
        const val PULL_THRESHOLD_DP = 84
    }
}
