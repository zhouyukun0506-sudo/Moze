package com.openmausbot.android

import android.accessibilityservice.AccessibilityService
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager

/**
 * Owns the AI overlay layer while [MausBotAccessibilityService] runs.
 *
 * Everything lives in one TYPE_ACCESSIBILITY_OVERLAY window that is
 * NOT_FOCUSABLE + NOT_TOUCHABLE: human touches pass straight through, the
 * overlay never steals input, and it draws over other apps and ColorOS
 * split-screen panes. Two children: the Apple Intelligence edge glow and the
 * virtual cursor.
 *
 * The glow is continuous, not per-gesture: [touchActivity] keeps it fully
 * lit across multi-step agent tasks and schedules a smooth 450ms fade-out
 * after ~1800ms of inactivity; [pulse] adds the gesture surge. Nothing is
 * shown while the AI is idle.
 */
class AiOverlayController(private val service: AccessibilityService) {

    private var aura: AiAuraBorderView? = null
    private var cursor: VirtualCursorView? = null
    private var auraWindow: View? = null
    private var cursorWindow: View? = null

    private val handler = Handler(Looper.getMainLooper())
    private val auraIdle = Runnable { aura?.stop() }

    private val manager: WindowManager?
        get() = service.getSystemService(WindowManager::class.java)

    /** Shows the aura only (background agent thinking / organizing). */
    fun showAura() {
        val view = aura ?: AiAuraBorderView(service).also { aura = it }
        attachIfMissing(view, "aura")
        view.start()
    }

    fun hideAura() {
        aura?.stop()
        if (cursorWindow == null) detachIfFaded()
    }

    /**
     * Keeps the glow continuously illuminated for the next [holdMs] of agent
     * activity. Called on every tap/swipe/type/step, so a multi-step task
     * never sees the glow blink; [holdMs] of quiet fades it out smoothly.
     * Safe from any thread: the view work hops to the main Looper (animator
     * and window-management calls are main-thread only).
     */
    fun touchActivity(holdMs: Long = IDLE_HOLD_MS) {
        handler.removeCallbacks(auraIdle)
        handler.post {
            val view = aura ?: AiAuraBorderView(service).also { aura = it }
            attachIfMissing(view, "aura")
            view.start()
        }
        handler.postDelayed(auraIdle, holdMs)
    }

    /** Gesture surge on the glow + cursor halo (taps, swipes, keystrokes). */
    fun pulse() {
        aura?.pulse()
        cursor?.pulse()
    }

    /**
     * Shows aura + cursor for a phone-control gesture sequence. The cursor
     * glides to (x, y) first; the caller performs the real dispatchGesture
     * after the glide budget (~105ms). Main-thread callers only.
     */
    fun showCursor(x: Float, y: Float, label: String) {
        touchActivity()
        val view = cursor ?: VirtualCursorView(service).also { cursor = it }
        attachIfMissing(view, "cursor")
        if (view.curX <= 0f && view.curY <= 0f) view.snap(x, y) else view.glide(x, y, label)
        view.scheduleIdleFade()
    }

    fun tapRipple(x: Float, y: Float, longPress: Boolean = false) {
        cursor?.tap(x, y, longPress)
    }

    fun swipeTrail(x1: Float, y1: Float, x2: Float, y2: Float) {
        cursor?.swipeTrail(x1, y1, x2, y2)
    }

    fun hideCursor() {
        cursor?.hideLabel()
    }

    /**
     * Schedules the whole cursor (arrow + pill) to fade out shortly, so a
     * finished sequence or a task that left active phone control never leaves
     * the arrow painted over the screen. The glow keeps its own idle timer.
     */
    fun fadeCursorSoon(delayMs: Long = 250L) {
        handler.postDelayed({
            cursor?.fadeCursorOut()
        }, delayMs.coerceAtLeast(0L))
    }

    /** Immediate smooth fade of everything (task ended / paused / safety stop). */
    fun fadeAll() {
        handler.removeCallbacks(auraIdle)
        handler.post {
            aura?.stop()
            cursor?.fadeCursorOut()
        }
    }

    /** Legacy name kept for the safety stop path; detaches the windows outright. */
    fun detachAll() {
        handler.removeCallbacks(auraIdle)
        try {
            auraWindow?.let { manager?.removeView(it) }
            cursorWindow?.let { manager?.removeView(it) }
        } catch (_: Throwable) {
        }
        auraWindow = null
        cursorWindow = null
        aura = null
        cursor = null
    }

    private fun detachIfFaded() {
        // The cursor window is kept attached (re-adding windows on every
        // gesture costs latency on ColorOS); only a fully detached task
        // (service stopping) tears the windows down.
    }

    private fun attachIfMissing(view: View, tag: String) {
        val windowManager = manager ?: return
        if (view.parent != null) return
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                // Follow the display the service is bound to (works across
                // ColorOS split-screen and floating windows).
                fitInsetsTypes = 0
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                // Draw over every cutout: the Apple Intelligence glow must
                // hug pixel 0 of the physical display edge, including the
                // status bar top edge and both side cutouts. ALWAYS also
                // covers bottom cutouts on devices that have them.
                layoutInDisplayCutoutMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                } else {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
            }
        }
        try {
            windowManager.addView(view, params)
            if (tag == "aura") auraWindow = view else cursorWindow = view
            // Force an insets pass right away: rootWindowInsets (and the real
            // per-corner RoundedCorner radii the aura reads) must be correct
            // on the very first frame instead of one traversal later.
            view.requestApplyInsets()
        } catch (_: Throwable) {
        }
    }

    companion object {
        /** Glow fade-out begins after this much agent inactivity. */
        const val IDLE_HOLD_MS = 1_800L
    }
}
