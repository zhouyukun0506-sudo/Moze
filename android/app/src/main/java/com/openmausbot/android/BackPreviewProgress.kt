package com.openmausbot.android

import android.view.View
import android.view.ViewConfiguration

/** Uses actual touch displacement when a device omits normalized back progress. */
internal class BackPreviewProgress(
    private val view: View,
    private val showProgress: (Float) -> Unit,
) {
    private var startX = 0f
    private var direction = 0
    private var usingSystemProgress = false
    private var usingTouchPosition = false
    private var active = false
    private val touchSlop = ViewConfiguration.get(view.context).scaledTouchSlop

    fun start(touchX: Float, swipeDirection: Int) {
        startX = touchX
        direction = swipeDirection
        usingSystemProgress = false
        usingTouchPosition = false
        active = true
    }

    fun update(touchX: Float, systemProgress: Float) {
        if (!active) return
        if (usingSystemProgress || systemProgress > 0f) {
            usingSystemProgress = true
            showProgress(systemProgress.coerceIn(0f, 1f))
            return
        }

        updateTouchPosition(touchX)
    }

    fun updateTouchPosition(touchX: Float) {
        if (!active || usingSystemProgress) return
        val distance = direction * (touchX - startX)
        if (distance.isFinite() && (usingTouchPosition || distance > touchSlop)) {
            usingTouchPosition = true
            showProgress((distance / (view.width * 0.5f).coerceAtLeast(1f)).coerceIn(0f, 1f))
        }
    }

    fun stop() {
        active = false
    }
}
