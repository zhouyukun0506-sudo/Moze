package com.openmausbot.android

import android.animation.ValueAnimator
import android.graphics.Outline
import android.view.View
import android.view.ViewOutlineProvider
import androidx.activity.BackEventCompat
import androidx.activity.OnBackPressedCallback
import androidx.dynamicanimation.animation.FloatValueHolder
import androidx.dynamicanimation.animation.SpringAnimation
import androidx.dynamicanimation.animation.SpringForce

/** An existing top layer, never a second Activity, WebView, page or screenshot. */
internal data class NativeBackLayer(
    val view: View,
    val scrim: View? = null,
    val retiring: Boolean = false,
)

/**
 * Adds a preview to an existing AndroidX callback. No new dispatcher or
 * OnBackInvoked priority: a key, an accessibility back and a gesture still
 * commit through the exact same sheet → local page → stack → system handler.
 * FlutterActivity hosts deliberately do not use this class.
 */
internal abstract class NativePredictivePreview(
    private val layer: () -> NativeBackLayer?,
) : OnBackPressedCallback(true) {
    private var active: Preview? = null
    private var sweep: Sweep? = null

    // Dispatch identity is independent of animation. Even reduced motion or
    // a root without a preview must not dismiss a newly presented sheet.
    // Retain invalidation across A → B → A and detach/reattach until release.
    private class Sweep(private val origin: NativeBackLayer?) {
        private var stale = false

        fun invalidate() { stale = true }

        fun accepts(current: NativeBackLayer?): Boolean {
            if (origin != current || origin?.view?.isShown == false) invalidate()
            return !stale
        }
    }

    protected abstract fun commitBack()

    final override fun handleOnBackStarted(backEvent: BackEventCompat) {
        val direction = when (backEvent.swipeEdge) {
            BackEventCompat.EDGE_LEFT -> 1
            BackEventCompat.EDGE_RIGHT -> -1
            else -> 0
        }
        val current = layer()
        sweep = Sweep(current)
        if (direction == 0 || current == null || !current.view.isShown ||
            current.view.width <= 0 || current.view.height <= 0 ||
            !ValueAnimator.areAnimatorsEnabled()) {
            active?.restore()
            return
        }
        if (active?.layer != current) active?.restore()
        val preview = active ?: Preview(current, direction).also { active = it }
        preview.begin(backEvent)
    }

    final override fun handleOnBackProgressed(backEvent: BackEventCompat) {
        if (sweep?.accepts(layer()) != true || !ValueAnimator.areAnimatorsEnabled()) {
            active?.restore()
            return
        }
        val preview = active ?: return
        if (backEvent.progress.isFinite()) {
            preview.progress.update(backEvent.touchX, backEvent.progress)
        }
    }

    final override fun handleOnBackCancelled() {
        sweep = null
        active?.springHome()
    }

    final override fun handleOnBackPressed() {
        val gesture = sweep
        sweep = null
        if (gesture != null && !gesture.accepts(layer())) {
            active?.restore()
            return
        }
        // Hardware/accessibility backs without a start event dispatch normally.
        val preview = active
        preview?.stop()
        try {
            commitBack()
        } finally {
            // The shell and sheet already animate the retiring view out.
            // Leave their current pose intact until it detaches. Views used
            // in-place (settings, tab and browser content) reset immediately.
            if (preview != null && preview.layer.retiring && preview.layer != layer()) {
                if (active === preview) active = null
            } else {
                preview?.restore()
            }
        }
    }

    private inner class Preview(val layer: NativeBackLayer, val direction: Int) :
        View.OnAttachStateChangeListener {
        private val view = layer.view
        private val x = view.translationX
        private val y = view.translationY
        private val sx = view.scaleX
        private val sy = view.scaleY
        private val outline = view.outlineProvider
        private val clip = view.clipToOutline
        private val alpha = layer.scrim?.alpha ?: 1f
        private val radius = 32f * view.resources.displayMetrics.density
        private var value = 0f
        private var from = 0f
        private var spring: SpringAnimation? = null
        private var restored = false
        private val rounded = object : ViewOutlineProvider() {
            override fun getOutline(v: View, result: Outline) {
                val r = 1f - value
                result.setRoundRect(0, 0, v.width, v.height, radius * (1f - r * r * r))
            }
        }
        val progress = BackPreviewProgress(view) { apply(from + (1f - from) * it) }

        init {
            view.addOnAttachStateChangeListener(this)
        }

        fun begin(event: BackEventCompat) {
            stop()
            from = value
            progress.start(event.touchX, direction)
            if (event.progress.isFinite()) progress.update(event.touchX, event.progress)
        }

        private fun apply(position: Float) {
            value = position.coerceIn(0f, 1f)
            if (layer.scrim != null) {
                view.translationY = y + (view.height - y) * value
                layer.scrim.alpha = alpha * (1f - value)
            } else {
                view.translationX = x + direction * view.width * .041f * value
                view.scaleX = sx * (1 - .095f * value)
                view.scaleY = sy * (1 - .095f * value)
                if (view.outlineProvider !== rounded) {
                    view.outlineProvider = rounded
                    view.clipToOutline = true
                }
                view.invalidateOutline()
            }
        }

        fun stop() {
            progress.stop()
            val returning = spring
            spring = null
            returning?.cancel()
        }

        fun springHome() {
            stop()
            if (value <= 0f || !ValueAnimator.areAnimatorsEnabled()) {
                restore()
                return
            }
            val returning = SpringAnimation(FloatValueHolder(value))
            spring = returning
            returning.spring = SpringForce(0f).setStiffness(420f).setDampingRatio(.976f)
            returning.setMinimumVisibleChange(.0005f)
            returning.addUpdateListener { _, position, _ -> if (spring === returning) apply(position) }
            returning.addEndListener { _, cancelled, _, _ ->
                if (!cancelled && spring === returning) restore()
            }
            returning.start()
        }

        fun restore() {
            if (restored) return
            restored = true
            if (active === this) active = null
            stop()
            view.removeOnAttachStateChangeListener(this)
            if (layer.scrim != null) {
                view.translationY = y
                layer.scrim.alpha = alpha
            } else {
                view.translationX = x
                view.scaleX = sx
                view.scaleY = sy
                if (view.outlineProvider === rounded) {
                    view.outlineProvider = outline
                    view.clipToOutline = clip
                }
            }
        }

        override fun onViewDetachedFromWindow(v: View) {
            if (active === this) sweep?.invalidate()
            restore()
        }
        override fun onViewAttachedToWindow(v: View) = Unit
    }
}
