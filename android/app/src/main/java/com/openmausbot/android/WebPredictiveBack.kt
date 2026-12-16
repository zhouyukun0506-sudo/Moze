package com.openmausbot.android

import android.webkit.WebView
import androidx.activity.BackEventCompat
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.lifecycle.Lifecycle

internal class WebPredictiveBack(
    private val activity: ComponentActivity,
    private val webView: WebView,
) : OnBackPressedCallback(false) {
    private var previewing = false
    private var inAppBackAvailable = false
    private val previewProgress = BackPreviewProgress(webView) { progress ->
        webView.evaluateJavascript("window.__ombBackPreviewProgress?.($progress)", null)
    }

    init {
        activity.onBackPressedDispatcher.addCallback(activity, this)
    }

    fun setAvailable(available: Boolean) {
        inAppBackAvailable = available
        // At the root the system owns the back-to-launcher transition.
        if (!previewing) isEnabled = available
    }

    fun trackEdgeTouch(touchX: Float) {
        previewProgress.updateTouchPosition(touchX)
    }

    override fun handleOnBackStarted(backEvent: BackEventCompat) {
        previewing = true
        val direction = when (backEvent.swipeEdge) {
            BackEventCompat.EDGE_LEFT -> 1
            BackEventCompat.EDGE_RIGHT -> -1
            else -> 0
        }
        webView.evaluateJavascript("window.__ombBackPreviewStart?.($direction)", null)
        previewProgress.start(backEvent.touchX, direction)
    }

    override fun handleOnBackProgressed(backEvent: BackEventCompat) {
        if (!previewing) return
        previewProgress.update(backEvent.touchX, backEvent.progress)
    }

    override fun handleOnBackCancelled() {
        if (!previewing) return
        previewing = false
        previewProgress.stop()
        webView.evaluateJavascript("window.__ombBackPreviewCancel?.()", null)
        isEnabled = inAppBackAvailable
    }

    override fun handleOnBackPressed() {
        previewing = false
        previewProgress.stop()
        isEnabled = inAppBackAvailable
        webView.evaluateJavascript("window.__ombHandleBack?.() === true") { result ->
            if (result == "true" || !activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                return@evaluateJavascript
            }
            // The page may have reached the root since the callback was enabled.
            isEnabled = false
            activity.onBackPressedDispatcher.onBackPressed()
        }
    }

}
