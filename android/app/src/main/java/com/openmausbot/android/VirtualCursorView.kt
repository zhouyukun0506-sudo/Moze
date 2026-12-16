package com.openmausbot.android

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.SystemClock
import android.view.View
import android.view.animation.PathInterpolator
import android.os.Handler
import android.os.Looper
import androidx.dynamicanimation.animation.FloatPropertyCompat
import androidx.dynamicanimation.animation.SpringAnimation
import androidx.dynamicanimation.animation.SpringForce

/**
 * The AI's virtual touch pointer: a crisp pure-white cursor arrow with a
 * translucent hairline outline (reads on light and dark apps alike), a soft
 * pastel Apple Intelligence halo that surges in sync with the edge glow,
 * expanding tap ripples, a smooth fading swipe trail, and a compact frosted
 * pill tag (Tap / Swipe / Input / Scroll). After ~850ms of inactivity the
 * whole pointer (arrow + pill) fades out over ~220ms and the view goes GONE,
 * so an idle screen carries zero cursor pixels and zero frame invalidations.
 * Purely visual: the view is in a touch-pass-through overlay and never
 * intercepts a human finger.
 */
class VirtualCursorView(context: Context) : View(context) {

    /** Where the pointer currently glides (px, in overlay coordinates). */
    var curX = 0f
        private set
    var curY = 0f
        private set

    private var springX: SpringAnimation? = null
    private var springY: SpringAnimation? = null

    private val handler = Handler(Looper.getMainLooper())
    private val idleFade = Runnable { fadeCursorOut() }

    data class Ripple(var x: Float, var y: Float, var start: Long, val radius: Float, val longPress: Boolean)
    data class Trail(val path: Path, var start: Long)

    private val ripples = mutableListOf<Ripple>()
    private val trails = mutableListOf<Trail>()
    private var label: String = ""
    private var labelAlpha = 0f
    private var labelFading = false
    private var pulseStartMs = -10_000L

    /** Overall arrow visibility 0..1: driven by the idle fade-out. */
    private var cursorAlpha = 1f
    private var cursorFading = false
    private var fadeAnimator: ValueAnimator? = null

    // Crisp pure-white pointer with a subtle dark hairline: effortless on
    // both white (Pinduoduo, WeChat, Settings) and dark apps.
    private val cursorPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = 0xFFFFFFFF.toInt()
    }
    private val outlinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(1.2f)
        color = 0x55000000.toInt()
        strokeJoin = Paint.Join.ROUND
    }
    // Soft pastel Apple Intelligence halo, synced with AiAuraBorderView.pulse().
    private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = 0x55BC82F3.toInt()
        maskFilter = BlurMaskFilter(dp(8f), BlurMaskFilter.Blur.NORMAL)
    }
    private val ripplePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(2)
        color = 0xB3BC82F3.toInt()
    }
    private val trailPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(3.5f)
        strokeCap = Paint.Cap.ROUND
        color = 0x8CBC82F3.toInt()
    }
    // Sleek compact frosted pill with a hairline stroke.
    private val pillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = 0xD916161C.toInt()
    }
    private val pillStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(0.75f)
        color = 0x33FFFFFF.toInt()
    }
    private val pillTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFFF2F2F7.toInt()
        textSize = dp(11).toFloat()
        textAlign = Paint.Align.CENTER
        isFakeBoldText = true
    }

    private val cursorPath = cursorArrowPath()
    private val cursorOutlinePath = cursorPath

    init {
        setLayerType(LAYER_TYPE_HARDWARE, null)
        visibility = View.GONE
    }

    /** Restores full visibility for the next action (clean, no half-faded state). */
    private fun restore() {
        fadeAnimator?.cancel()
        fadeAnimator = null
        cursorFading = false
        cursorAlpha = 1f
        visibility = View.VISIBLE
    }

    fun snap(x: Float, y: Float) {
        restore()
        curX = x
        curY = y
        springX?.cancel()
        springY?.cancel()
        invalidate()
    }

    fun glide(x: Float, y: Float, label: String) {
        restore()
        this.label = label
        showLabel()
        val holder = this
        val propertyX = object : FloatPropertyCompat<VirtualCursorView>("cx") {
            override fun setValue(view: VirtualCursorView, value: Float) {
                view.curX = value
                view.invalidate()
            }

            override fun getValue(view: VirtualCursorView): Float = view.curX
        }
        val propertyY = object : FloatPropertyCompat<VirtualCursorView>("cy") {
            override fun setValue(view: VirtualCursorView, value: Float) {
                view.curY = value
                view.invalidate()
            }

            override fun getValue(view: VirtualCursorView): Float = view.curY
        }
        springX?.cancel()
        springY?.cancel()
        // Fast crisp spring: ~95-125ms glide, no overshoot.
        springX = SpringAnimation(holder, propertyX, x).apply {
            spring = SpringForce(x).apply {
                dampingRatio = SpringForce.DAMPING_RATIO_NO_BOUNCY
                stiffness = GLIDE_STIFFNESS
            }
            start()
        }
        springY = SpringAnimation(holder, propertyY, y).apply {
            spring = SpringForce(y).apply {
                dampingRatio = SpringForce.DAMPING_RATIO_NO_BOUNCY
                stiffness = GLIDE_STIFFNESS
            }
            start()
        }
        invalidate()
    }

    /** Halo surge in sync with the Apple Intelligence edge glow. */
    fun pulse() {
        pulseStartMs = SystemClock.uptimeMillis()
        postInvalidateOnAnimation()
    }

    fun tap(x: Float, y: Float, longPress: Boolean = false) {
        restore()
        ripples.add(Ripple(x, y, System.currentTimeMillis(), dp(if (longPress) 26f else 18f), longPress))
        postInvalidateOnAnimation()
    }

    fun swipeTrail(fromX: Float, fromY: Float, toX: Float, toY: Float) {
        restore()
        val path = Path()
        path.moveTo(fromX, fromY)
        // Slight quadratic ease makes the trail read as a natural swipe arc.
        path.quadTo((fromX + toX) / 2f, (fromY + toY) / 2f - dp(8), toX, toY)
        trails.add(Trail(path, System.currentTimeMillis()))
        if (trails.size > 3) trails.removeAt(0)
        postInvalidateOnAnimation()
    }

    fun hideLabel() {
        label = ""
        labelAlpha = 0f
        invalidate()
    }

    /** The pill stays up during active actions; the pointer fades after ~850ms idle. */
    fun scheduleIdleFade() {
        handler.removeCallbacks(idleFade)
        handler.postDelayed(idleFade, IDLE_MS)
    }

    private fun showLabel() {
        if (labelAlpha >= 1f && !labelFading) return
        labelFading = false
        labelAlpha = 1f
        invalidate()
    }

    /**
     * Smoothly fades BOTH the white arrow and the action pill out over
     * ~220ms, then parks the view: visibility = GONE, label cleared, no
     * pending invalidations. An idle cursor must cost zero GPU/CPU work.
     */
    fun fadeCursorOut() {
        handler.removeCallbacks(idleFade)
        if (visibility != View.VISIBLE) {
            cursorAlpha = 0f
            label = ""
            labelAlpha = 0f
            cursorFading = false
            return
        }
        if (cursorFading) return
        cursorFading = true
        fadeAnimator?.cancel()
        fadeAnimator = ValueAnimator.ofFloat(cursorAlpha, 0f).apply {
            duration = CURSOR_FADE_MS
            addUpdateListener { animation ->
                val value = animation.animatedValue as Float
                cursorAlpha = value
                labelAlpha = value
                invalidate()
            }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    if (cursorFading && cursorAlpha <= 0f) {
                        // Fully parked: nothing draws, nothing invalidates.
                        cursorFading = false
                        cursorAlpha = 0f
                        label = ""
                        labelAlpha = 0f
                        visibility = View.GONE
                        invalidate()
                    }
                }
            })
            start()
        }
    }

    private fun springRunning(): Boolean = springX?.isRunning == true || springY?.isRunning == true

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val now = System.currentTimeMillis()
        // Swipe trails fade over 700ms.
        val trailIterator = trails.iterator()
        while (trailIterator.hasNext()) {
            val trail = trailIterator.next()
            val age = now - trail.start
            if (age > TRAIL_MS) {
                trailIterator.remove()
                continue
            }
            val alpha = (1f - age.toFloat() / TRAIL_MS).coerceIn(0f, 1f)
            trailPaint.alpha = (140 * alpha).toInt()
            canvas.drawPath(trail.path, trailPaint)
        }
        // Ripples expand and fade over 520ms.
        val rippleIterator = ripples.iterator()
        while (rippleIterator.hasNext()) {
            val ripple = rippleIterator.next()
            val age = now - ripple.start
            val life = if (ripple.longPress) 900f else 520f
            if (age > life) {
                rippleIterator.remove()
                continue
            }
            val progress = age / life
            val radius = dp(6) + ripple.radius * progress
            ripplePaint.alpha = (200 * (1f - progress)).toInt()
            canvas.drawCircle(ripple.x, ripple.y, radius, ripplePaint)
        }
        if (cursorAlpha > 0f && (curX > 0f || curY > 0f)) drawCursor(canvas)
        // Animate only while something actually moves/fades; a faded-out
        // cursor must never keep the GPU at 120Hz (visibility is GONE then,
        // so onDraw is not even reached).
        if (trails.isNotEmpty() || ripples.isNotEmpty() || springRunning() || labelAlpha > 0f) {
            postInvalidateOnAnimation()
        }
    }

    private fun drawCursor(canvas: Canvas) {
        canvas.save()
        canvas.translate(curX, curY)
        // Halo (pastel, surging with the edge glow pulse).
        val surge = Math.exp(-((SystemClock.uptimeMillis() - pulseStartMs).coerceAtLeast(0L)) / 380.0).toFloat()
        haloPaint.alpha = ((0x55 + (0x55 * surge * 0.9f).toInt()).coerceAtMost(0x99) * cursorAlpha).toInt()
        outlinePaint.alpha = (255 * cursorAlpha).toInt()
        cursorPaint.alpha = (255 * cursorAlpha).toInt()
        canvas.drawPath(cursorOutlinePath, haloPaint)
        // Crisp arrow, always upright: hairline outline under the white fill.
        canvas.drawPath(cursorOutlinePath, outlinePaint)
        canvas.drawPath(cursorPath, cursorPaint)
        canvas.restore()
        if (label.isNotBlank() && labelAlpha > 0f) {
            if (labelFading) {
                labelAlpha = (labelAlpha - 1f / LABEL_FADE_FRAMES).coerceIn(0f, 1f)
                if (labelAlpha <= 0f) labelFading = false
            }
            if (labelAlpha > 0f) {
                val textWidth = pillTextPaint.measureText(label)
                val padH = dp(8)
                val pillHeight = dp(18)
                val pillLeft = curX + dp(14)
                val pillTop = curY - pillHeight / 2f
                val pill = RectF(pillLeft, pillTop, pillLeft + textWidth + padH * 2, pillTop + pillHeight)
                if (pill.right > width - dp(4)) {
                    pill.offset(width - dp(4) - pill.right, 0f)
                }
                val alpha = (labelAlpha * 255f).toInt()
                pillPaint.alpha = (0xD9 * labelAlpha).toInt().coerceIn(0, 255)
                pillStrokePaint.alpha = (0x33 * labelAlpha).toInt().coerceIn(0, 255)
                pillTextPaint.alpha = alpha.coerceIn(0, 255)
                canvas.drawRoundRect(pill, pillHeight / 2f, pillHeight / 2f, pillPaint)
                canvas.drawRoundRect(pill, pillHeight / 2f, pillHeight / 2f, pillStrokePaint)
                canvas.drawText(label, pill.centerX(), pill.centerY() + dp(4), pillTextPaint)
            }
        }
    }

    private fun cursorArrowPath(): Path {
        // 24x24 pointer arrow, scaled to density.
        val scale = resources.displayMetrics.density
        val path = Path()
        path.moveTo(2f * scale, 2f * scale)
        path.lineTo(2f * scale, 20f * scale)
        path.lineTo(7.4f * scale, 14.6f * scale)
        path.lineTo(11f * scale, 22f * scale)
        path.lineTo(13.6f * scale, 20.7f * scale)
        path.lineTo(10f * scale, 13.4f * scale)
        path.lineTo(18f * scale, 13.4f * scale)
        path.close()
        return path
    }

    private fun dp(value: Float): Float = value * resources.displayMetrics.density
    private fun dp(value: Int): Float = value * resources.displayMetrics.density

    companion object {
        private const val TRAIL_MS = 700f

        /** Idle budget before the whole pointer fades (arrow + pill). */
        private const val IDLE_MS = 850L

        /** Whole-pointer fade-out duration. */
        private const val CURSOR_FADE_MS = 220L
        private const val LABEL_FADE_FRAMES = 10f

        /** Fast crisp glide (~95-125ms, critically damped). */
        private const val GLIDE_STIFFNESS = 1200f

        val SWIPE_INTERPOLATOR = PathInterpolator(0.22f, 1f, 0.36f, 1f)
    }
}
