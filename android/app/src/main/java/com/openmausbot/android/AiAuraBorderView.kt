package com.openmausbot.android

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.RuntimeShader
import android.graphics.BlurMaskFilter
import android.graphics.SweepGradient
import android.os.Build
import android.os.SystemClock
import android.view.RoundedCorner
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.animation.ValueAnimator
import android.content.Context
import android.view.View

/**
 * Apple Intelligence (Siri 2.0) style edge glow.
 *
 * API 33+ renders with an AGSL [RuntimeShader]: a rounded-rectangle signed
 * distance field measured inward from the physical display edge (bezel = 0)
 * drives three optical zones (a razor-thin specular glass rim, an iridescent
 * pastel mid bloom, and a whisper-soft ambient wash). Each of the four screen
 * corners gets its own reported RoundedCorner radius, so the glow hugs the
 * real hardware silhouette on asymmetric-corner devices. The glow width
 * breathes with three travelling harmonics around the perimeter and surges
 * with [pulse] on every tap, swipe or keystroke. Pixels deeper than ~6.5% of
 * the screen's short side return exact zero, so the center of the phone stays
 * 100% crisp while the status bar top edge, both side bezels and the bottom
 * gesture edge are covered uniformly.
 *
 * API 26-32 falls back to a clean pastel multi-blur ring (three blurred
 * strokes of the same palette hugging the real rounded corners).
 *
 * The view is a NOT_TOUCHABLE TYPE_ACCESSIBILITY_OVERLAY child: human input
 * passes straight through, and the glow fades in/out smoothly instead of
 * blinking at the end of every gesture (see [AiOverlayController]).
 */
class AiAuraBorderView(context: Context) : View(context) {

    private var shader: RuntimeShader? = null
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    // Fallback (API 26-32): rotating pastel sweep + blurred strokes.
    private val fallbackSweep = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        isDither = true
    }
    private val fallbackSoft = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        isDither = true
        maskFilter = BlurMaskFilter(dp(9f), BlurMaskFilter.Blur.NORMAL)
    }
    private val fallbackCore = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        isDither = true
        maskFilter = BlurMaskFilter(dp(3f), BlurMaskFilter.Blur.NORMAL)
    }

    /** Per-corner rounded-corner radii, px: TL, TR, BR, BL (physical display). */
    private val radii = floatArrayOf(dp(38f), dp(38f), dp(38f), dp(38f))
    private var frame = RectF()
    private var fallbackGradient: SweepGradient? = null
    private var rotation = 0f
    private var pulseStartMs = -10_000L
    private var startedAtMs = 0L

    private var targetAlpha = 0f

    private val animator = ValueAnimator.ofFloat(0f, 360f).apply {
        duration = 4_200L
        interpolator = LinearInterpolator()
        repeatCount = ValueAnimator.INFINITE
        addUpdateListener { animation ->
            rotation = animation.animatedValue as Float
            if (alpha > 0.01f) invalidate()
        }
    }

    init {
        alpha = 0f
    }

    /** Turns the glow on (fade-in). The overlay keeps it lit while the agent works. */
    fun start() {
        targetAlpha = 1f
        startedAtMs = SystemClock.uptimeMillis()
        if (!animator.isRunning) animator.start()
        animate().alpha(1f).setDuration(300).start()
    }

    /** Smooth 450ms fade-out; the animator stops once the glow is fully dark. */
    fun stop() {
        targetAlpha = 0f
        animate().alpha(0f).setDuration(450).withEndAction {
            if (targetAlpha <= 0f) animator.cancel()
        }.start()
    }

    /** A gesture surge (0..1) that temporarily thickens and brightens the bloom. */
    fun pulse() {
        pulseStartMs = SystemClock.uptimeMillis()
        postInvalidateOnAnimation()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        resolveCornerRadii()
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        super.onSizeChanged(width, height, oldWidth, oldHeight)
        if (width <= 0 || height <= 0) return
        frame = RectF(0f, 0f, width.toFloat(), height.toFloat())
        resolveCornerRadii()
        if (Build.VERSION.SDK_INT >= 33) {
            shader = RuntimeShader(SHADER_SRC)
        } else {
            // Pastel sweep for the pre-AGSL fallback (wraps seamlessly).
            fallbackGradient = SweepGradient(
                width / 2f, height / 2f,
                intArrayOf(
                    0xFFBC82F3.toInt(), 0xFFF5B9EA.toInt(), 0xFFFF6778.toInt(),
                    0xFFFF9E68.toInt(), 0xFF8D99FF.toInt(), 0xFF5CE1FF.toInt(),
                    0xFFBC82F3.toInt(),
                ),
                floatArrayOf(0f, 0.17f, 0.33f, 0.5f, 0.67f, 0.84f, 1f),
            )
        }
    }

    /**
     * Samples the physical display's four independent RoundedCorner radii from
     * the overlay's own rootWindowInsets (the window was added with
     * requestApplyInsets right after addView, so the values are real on the
     * first frame). Sensible fallback when the platform reports nothing:
     * a generous radius on a full-screen window, a smaller one for a compact
     * split-screen pane.
     */
    private fun resolveCornerRadii() {
        val fallback = if (width > 0 && width < displayRealWidth() * 0.6f) dp(14f) else dp(38f)
        var found = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val insets = rootWindowInsets
            if (insets != null) {
                val positions = intArrayOf(
                    RoundedCorner.POSITION_TOP_LEFT,
                    RoundedCorner.POSITION_TOP_RIGHT,
                    RoundedCorner.POSITION_BOTTOM_RIGHT,
                    RoundedCorner.POSITION_BOTTOM_LEFT,
                )
                for (index in positions.indices) {
                    val radius = insets.getRoundedCorner(positions[index])?.radius ?: 0
                    radii[index] = if (radius > 0) {
                        found = true
                        radius.toFloat()
                    } else {
                        fallback
                    }
                }
            }
        }
        if (!found) {
            for (index in radii.indices) radii[index] = fallback
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (width <= 0 || height <= 0 || alpha <= 0.01f) return
        val now = SystemClock.uptimeMillis()
        val time = (now - startedAtMs) / 1000f
        val surge = Math.exp(-((now - pulseStartMs).coerceAtLeast(0L)) / 380.0).toFloat()
        if (Build.VERSION.SDK_INT >= 33) {
            drawAgsl(canvas, time, surge)
        } else {
            drawFallback(canvas, time, surge)
        }
        // Keep animating while visible (the glow is a continuously flowing
        // effect; invalidation stops the moment the view is faded out).
        if (targetAlpha > 0f || surge > 0.02f) postInvalidateOnAnimation()
    }

    private fun drawAgsl(canvas: Canvas, time: Float, surge: Float) {
        val compiled = shader ?: return
        val short = minOf(width, height).toFloat()
        compiled.setFloatUniform("uSize", width.toFloat(), height.toFloat())
        compiled.setFloatUniform("uTime", time)
        compiled.setFloatUniform("uPulse", surge.coerceIn(0f, 1f))
        compiled.setFloatUniform("uRadii", radii[0], radii[1], radii[2], radii[3])
        compiled.setFloatUniform("uBezel", 0f)
        compiled.setFloatUniform("uMaxGlow", short * MAX_GLOW_FRACTION)
        compiled.setFloatUniform("uRimW", dp(2.2f))
        compiled.setFloatUniform("uMidW", dp(14f))
        compiled.setFloatUniform("uAmbW", dp(26f))
        paint.shader = compiled
        // One full-view draw: AGSL computes the rounded-rectangle SDF with
        // sub-pixel anti-aliasing itself, so clipping the canvas with
        // drawRoundRect (double AA + a visible straight-edge ring on
        // asymmetric corners) would only fight the shader.
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
    }

    /** API 26-32: pastel multi-blur ring following the real rounded corners. */
    private fun drawFallback(canvas: Canvas, time: Float, surge: Float) {
        val gradient = fallbackGradient ?: return
        val matrix = android.graphics.Matrix()
        matrix.setRotate(rotation, frame.centerX(), frame.centerY())
        gradient.setLocalMatrix(matrix)
        val breathe = 1f + 0.28f * Math.sin(time * 1.7).toFloat() + 0.35f * surge
        val ring = RectF(frame)
        val base = dp(6f)
        fallbackSweep.shader = gradient
        fallbackSoft.shader = gradient
        fallbackCore.shader = gradient
        fallbackSweep.strokeWidth = base * 2.6f * breathe
        fallbackSoft.strokeWidth = base * 1.5f * breathe
        fallbackCore.strokeWidth = base * 0.55f
        val save = (0.42f + 0.2f * surge).coerceIn(0f, 1f)
        fallbackSweep.alpha = (255 * save * 0.55f).toInt()
        fallbackSoft.alpha = (255 * save).toInt()
        fallbackCore.alpha = (255 * (0.62f + 0.25f * surge).coerceIn(0f, 1f)).toInt()
        val radius = maxOf(radii[0], radii[1], radii[2], radii[3])
        canvas.drawRoundRect(ring, radius, radius, fallbackSweep)
        canvas.drawRoundRect(ring, radius, radius, fallbackSoft)
        canvas.drawRoundRect(ring, radius, radius, fallbackCore)
    }

    private fun displayRealWidth(): Float = try {
        val manager = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            manager.maximumWindowMetrics.bounds.width().toFloat()
        } else {
            val metrics = android.util.DisplayMetrics()
            @Suppress("DEPRECATION")
            manager.defaultDisplay.getRealMetrics(metrics)
            metrics.widthPixels.toFloat()
        }
    } catch (t: Throwable) {
        resources.displayMetrics.widthPixels.toFloat()
    }

    private fun dp(value: Float): Float = value * resources.displayMetrics.density

    /**
     * AGSL source (API 33+). Coordinates are physical pixels.
     *
     * The glow lives inside a signed distance field of the screen's rounded
     * rectangle: `d` is the depth measured inward from the bezel (uBezel is
     * 0, so depth 0 sits exactly on the physical display edge), everything
     * outside or deeper than uMaxGlow returns exact zero so the center of the
     * screen is never touched.
     */
    internal companion object {
        /** ~6.5% of the screen's short side: the glow's hard outer boundary. */
        const val MAX_GLOW_FRACTION = 0.065f

        private const val SHADER_SRC = """
uniform float2 uSize;      // view size, px
uniform float uTime;       // seconds since the glow started
uniform float uPulse;      // 0..1 gesture surge
uniform float4 uRadii;     // per-corner screen radius, px (TL, TR, BR, BL)
uniform float uBezel;      // inset from the view edge, px (0: flush bezel)
uniform float uMaxGlow;    // hard cutoff depth, px
uniform float uRimW;       // specular rim width, px
uniform float uMidW;       // mid bloom base width, px
uniform float uAmbW;       // ambient wash width, px

const float TAU = 6.28318530718;

float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float ease(float x) { return x * x * (3.0 - 2.0 * x); }

// Apple Intelligence pastel-iridescent palette, wrapped around the perimeter.
float3 palette(float t) {
    float x = fract(t) * 6.0;
    float3 c = float3(0.737, 0.510, 0.953);                              // BC82F3 soft violet
    c = mix(c, float3(0.961, 0.725, 0.918), ease(clamp(x, 0.0, 1.0)));   // F5B9EA apple rose
    c = mix(c, float3(1.000, 0.404, 0.471), ease(clamp(x - 1.0, 0.0, 1.0))); // FF6778 warm coral
    c = mix(c, float3(1.000, 0.620, 0.408), ease(clamp(x - 2.0, 0.0, 1.0))); // FF9E68 apricot peach
    c = mix(c, float3(0.553, 0.600, 1.000), ease(clamp(x - 3.0, 0.0, 1.0))); // 8D99FF periwinkle
    c = mix(c, float3(0.361, 0.882, 1.000), ease(clamp(x - 4.0, 0.0, 1.0))); // 5CE1FF ice cyan
    c = mix(c, float3(0.737, 0.510, 0.953), ease(clamp(x - 5.0, 0.0, 1.0))); // wrap to violet
    return c;
}

half4 main(float2 fragCoord) {
    float2 center = uSize * 0.5;
    float2 q = fragCoord - center;
    float ang = atan(q.y, q.x) / TAU + 0.5;

    // Organic flowing thickness: three overlapping travelling harmonics that
    // wrap seamlessly around the perimeter (integer multipliers: no seam).
    float wave = 0.50 * sin(TAU * (ang * 3.0) - uTime * 1.55)
               + 0.32 * sin(TAU * (ang * 5.0) + uTime * 2.15)
               + 0.18 * cos(TAU * (ang * 8.0) - uTime * 2.85);

    // Per-corner radius: pick the reported RoundedCorner radius of the
    // quadrant this pixel belongs to (q.x<0 => left, q.y<0 => top).
    float r = q.x < 0.0
        ? (q.y < 0.0 ? uRadii.x : uRadii.w)
        : (q.y < 0.0 ? uRadii.y : uRadii.z);

    // Rounded-rectangle SDF measured inward from the bezel.
    float sd = sdRoundBox(q, center - float2(uBezel), r);
    float d = max(0.0, -sd);
    if (d <= 0.0 || d >= uMaxGlow) return half4(0.0);

    // Colors drift slowly and shimmer counter-phase to the width wave.
    float t = ang + 0.045 * sin(TAU * ang * 2.0 - uTime * 0.85) + uTime * 0.015;
    float3 tint = palette(t);

    // Zone 1: razor-smooth thin inner specular glass rim, flush with pixel 0.
    float rim = 1.0 - smoothstep(0.0, uRimW, d);
    rim *= rim;
    // Zone 2: iridescent pastel mid bloom, breathing with wave + surge.
    float midW = max(uMidW * (1.0 + 0.42 * wave) * (1.0 + 0.35 * uPulse), 1.0);
    float mid = exp(-d / midW) * (0.40 + 0.22 * uPulse);
    // Zone 3: whisper-soft ambient inner wash feathering to exact 0.
    float amb = exp(-d / uAmbW) * 0.13;
    // Feather everything to exact zero approaching the cutoff (no ring edge).
    float envelope = 1.0 - smoothstep(uMaxGlow * 0.72, uMaxGlow, d);

    float glow = rim * (0.85 + 0.15 * uPulse) + mid + amb;
    glow *= envelope;
    if (glow <= 0.004) return half4(0.0);

    // The rim reads as glass (blended toward white); the bloom carries pastel.
    float3 color = mix(tint, float3(1.0), rim * 0.55);
    return half4(color * glow, glow);
}
"""
    }
}
