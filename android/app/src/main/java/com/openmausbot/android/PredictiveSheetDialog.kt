package com.openmausbot.android

import android.content.Context
import android.view.View
import androidx.activity.BackEventCompat
import androidx.activity.ComponentDialog
import androidx.activity.OnBackPressedCallback
import androidx.dynamicanimation.animation.DynamicAnimation
import androidx.dynamicanimation.animation.SpringAnimation
import androidx.dynamicanimation.animation.SpringForce

internal open class PredictiveSheetDialog(context: Context) : ComponentDialog(context, R.style.SnapAskSheet) {
    private var openingSpring: SpringAnimation? = null

    protected fun animateSheetIn(card: View, scrim: View, initialOffset: Float, onBack: () -> Unit) {
        val previewProgress = BackPreviewProgress(card) { progress ->
            card.translationY = card.height * progress
            scrim.alpha = 1f - progress
        }
        onBackPressedDispatcher.addCallback(object : OnBackPressedCallback(true) {
            override fun handleOnBackStarted(backEvent: BackEventCompat) {
                openingSpring?.cancel()
                card.animate().cancel()
                scrim.animate().cancel()
                val direction = when (backEvent.swipeEdge) {
                    BackEventCompat.EDGE_LEFT -> 1
                    BackEventCompat.EDGE_RIGHT -> -1
                    else -> 0
                }
                previewProgress.start(backEvent.touchX, direction)
            }

            override fun handleOnBackProgressed(backEvent: BackEventCompat) {
                previewProgress.update(backEvent.touchX, backEvent.progress)
            }

            override fun handleOnBackCancelled() {
                previewProgress.stop()
                card.animate().translationY(0f).setDuration(160).start()
                scrim.animate().alpha(1f).setDuration(160).start()
            }

            override fun handleOnBackPressed() {
                previewProgress.stop()
                onBack()
            }
        })
        card.translationY = initialOffset
        openingSpring = SpringAnimation(card, DynamicAnimation.TRANSLATION_Y, 0f).apply {
            spring = SpringForce(0f).apply {
                dampingRatio = SpringForce.DAMPING_RATIO_MEDIUM_BOUNCY
                stiffness = SpringForce.STIFFNESS_LOW
            }
            start()
        }
        scrim.animate().alpha(1f).setDuration(180).start()
    }

    protected fun stopSheetEntrance() {
        openingSpring?.cancel()
    }
}
