package com.openmausbot.android

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.widget.OverScroller
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The pannable canvas behind the workspace.
 *
 * It is deliberately not a scroll view: a free-window workspace must be able
 * to park a window past the screen edge ("panoramic"), show it partially while
 * panning, and snap back when the person lets go. This ViewGroup keeps a world
 * larger than the viewport, lays four live panel views out inside it, and owns
 * every geometry rule so panel chrome and the controller stay dumb:
 *
 *  - drag a title bar to move, corner handles to resize (free ratio, minimum size);
 *  - drag the empty background to pan the panorama, with fling + spring-back;
 *  - drop a window on a screen edge for a 50/50 or stacked split preview;
 *  - four-finger pinch (or the toolbar toggle) swaps split and floating modes;
 *  - double-tap the background to open the add-window sheet;
 *  - split arrangements: main+side, 50/50, 90/10 (tap the 10% strip to promote
 *    it to the main side) and stacked rows.
 */
internal class WorkspaceCanvasView(
    context: Context,
    private val ui: SettingsUi,
    private val listener: Listener,
) : ViewGroup(context), WorkspacePanelHost {

    internal interface Listener {
        fun onCanvasModeChanged(mode: WorkspaceMode, split: WorkspaceSplit?)
        fun onCanvasFocusChanged(panel: WorkspacePanelView?)
        fun onCanvasAddRequested()
        fun onCanvasCloseRequested(panel: WorkspacePanelView)
        fun onCanvasGestureChanged()
    }

    private enum class SnapZone { LEFT, RIGHT, TOP, BOTTOM }

    private val panels = ArrayList<WorkspacePanelView>()
    private val floatingFrames = HashMap<String, RectF>()
    private val scroller = OverScroller(context)
    private val spring = android.view.animation.OvershootInterpolator(0.85f)

    private var worldW = 0f
    private var worldH = 0f
    private var panX = 0f
    private var panY = 0f
    private var layoutReady = false
    private var theme: SettingsTheme = ui.theme

    private var focusedPanel: WorkspacePanelView? = null
    private var dragPanel: WorkspacePanelView? = null
    private var snapPreview: RectF? = null
    private var snapZone: SnapZone? = null

    private var mode = WorkspaceMode.FLOATING
    private var split: WorkspaceSplit? = null

    private var panPointerId = -1
    private var panLastX = 0f
    private var panLastY = 0f
    private var panDragging = false
    private var panVelocity: VelocityTracker? = null
    private var lastBackgroundTapAt = 0L

    private var pinchActive = false
    private var pinchTriggered = false
    private var pinchStartSpread = 0f

    private val dotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = theme.hairline }
    private val previewFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = withAlpha(theme.accent, 30) }
    private val previewStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        color = withAlpha(theme.accent, 220)
        pathEffect = DashPathEffect(floatArrayOf(ui.dp(9).toFloat(), ui.dp(6).toFloat()), 0f)
    }
    private val scrimPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val scrimPath = Path()

    private val gridStep = ui.dp(26).toFloat()
    private val edgeGap = ui.dp(8).toFloat()
    private val splitGap = ui.dp(6).toFloat()

    init {
        clipChildren = false
        clipToPadding = false
        isClickable = true
        isFocusable = true
        setWillNotDraw(false)
        setBackgroundColor(theme.background)
    }

    // ------------------------------------------------------------------ theme

    fun applyTheme(next: SettingsTheme) {
        theme = next
        setBackgroundColor(theme.background)
        dotPaint.color = withAlpha(theme.hairline, 120)
        previewFill.color = withAlpha(theme.accent, 30)
        previewStroke.color = withAlpha(theme.accent, 220)
        panels.forEach { it.applyTheme(next) }
        rebuildScrim()
        invalidate()
    }

    private fun withAlpha(color: Int, alpha: Int): Int =
        Color.argb(alpha.coerceIn(0, 255), Color.red(color), Color.green(color), Color.blue(color))

    private fun rebuildScrim() {
        val height = dp(96f).coerceAtLeast(1f)
        scrimPaint.shader = LinearGradient(
            0f,
            0f,
            0f,
            height,
            withAlpha(theme.background, 220),
            withAlpha(theme.background, 0),
            Shader.TileMode.CLAMP,
        )
    }

    // ------------------------------------------------------------------ world

    private fun dp(value: Float): Float = value * resources.displayMetrics.density

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        recomputeWorld(w.toFloat(), h.toFloat())
        rebuildScrim()
        if (!layoutReady && w > 0 && h > 0) {
            layoutReady = true
            listener.onCanvasGestureChanged()
        }
    }

    fun viewportWidth(): Int = width
    fun viewportHeight(): Int = height
    fun worldWidth(): Float = worldW
    fun worldHeight(): Float = worldH
    fun currentPanX(): Float = panX
    fun currentPanY(): Float = panY
    fun currentMode(): WorkspaceMode = mode
    fun currentSplit(): WorkspaceSplit? = split
    fun focused(): WorkspacePanelView? = focusedPanel
    fun panels(): List<WorkspacePanelView> = panels
    fun hasPanel(id: String): Boolean = panels.any { it.panelId == id }

    /** The visible viewport rectangle in world coordinates. */
    fun viewportWorldRect(): RectF = RectF(
        -panX,
        -panY,
        -panX + max(1, width),
        -panY + max(1, height),
    )

    /** How far the panorama can be panned in each direction (negative because it is a pan offset). */
    private fun panMinX(): Float = min(0f, width - worldW)
    private fun panMinY(): Float = min(0f, height - worldH)

    private fun recomputeWorld(w: Float, h: Float) {
        val oldW = worldW
        val oldH = worldH
        worldW = max(w * 1.6f, w + dp(520f))
        worldH = max(h * 1.35f, h + dp(420f))
        if (oldW > 0f && oldH > 0f && abs(oldW - worldW) < 1f && abs(oldH - worldH) < 1f) return
        panX = panX.coerceIn(panMinX(), 0f)
        panY = panY.coerceIn(panMinY(), 0f)
        panels.forEach { clampToWorld(it) }
    }

    /** Called by the controller after a rotation / window-size change. */
    fun onViewportChanged() {
        recomputeWorld(width.toFloat(), height.toFloat())
        panX = panX.coerceIn(panMinX(), 0f)
        panY = panY.coerceIn(panMinY(), 0f)
        panels.forEach { clampToWorld(it) }
        if (mode == WorkspaceMode.SPLIT) applySplit(split ?: WorkspaceSplit.MAIN_SIDE, saveFloating = false, animate = false)
        requestLayout()
        invalidate()
    }

    // ------------------------------------------------------------- panel mgmt

    fun addPanel(panel: WorkspacePanelView, frame: RectF, animate: Boolean) {
        panel.snapBounds(frame.left, frame.top, frame.right, frame.bottom)
        panels.add(panel)
        addView(panel)
        focus(panel)
        if (animate) panel.animateIn()
        requestLayout()
        ensureVisible(panel, animate)
    }

    fun removePanel(panel: WorkspacePanelView) {
        if (focusedPanel === panel) focusedPanel = null
        panels.remove(panel)
        removeView(panel)
        if (focusedPanel == null && panels.isNotEmpty()) focus(panels.last())
        requestLayout()
        invalidate()
    }

    fun panelById(id: String): WorkspacePanelView? = panels.firstOrNull { it.panelId == id }

    /** The default frame for a window added from the sheet: cascade from the viewport corner. */
    fun suggestFrame(index: Int): RectF {
        val viewport = viewportWorldRect()
        val phone = resources.configuration.screenWidthDp < 600
        val widthFraction = if (phone) 0.9f else 0.52f
        val heightFraction = if (phone) 0.66f else 0.6f
        val w = min(viewport.width() * widthFraction, max(dp(320f), viewport.width() - dp(36f)))
        val h = min(viewport.height() * heightFraction, max(dp(260f), viewport.height() - dp(56f)))
        val offset = dp(18f) + index * dp(24f)
        var left = viewport.left + offset
        var top = viewport.top + dp(64f) + offset
        if (left + w > viewport.right - dp(8f)) left = viewport.right - dp(8f) - w
        if (top + h > viewport.bottom - dp(8f)) top = viewport.bottom - dp(8f) - h
        left = left.coerceIn(viewport.left - w + dp(120f), max(viewport.left, worldW - dp(120f)))
        top = top.coerceIn(viewport.top - h + dp(80f), max(viewport.top, worldH - dp(80f)))
        return RectF(left, top, left + w, top + h)
    }

    private fun clampToWorld(panel: WorkspacePanelView) {
        val b = panel.bounds
        if (worldW <= 0f || worldH <= 0f) return
        val minLeft = -b.width() + dp(120f)
        val maxLeft = worldW - dp(120f)
        val minTop = -b.height() + dp(80f)
        val maxTop = worldH - dp(80f)
        val left = b.left.coerceIn(minLeft, max(minLeft, maxLeft))
        val top = b.top.coerceIn(minTop, max(minTop, maxTop))
        if (left != b.left || top != b.top) b.offsetTo(left, top)
    }

    private fun ensureVisible(panel: WorkspacePanelView, animate: Boolean) {
        val b = panel.bounds
        val viewport = viewportWorldRect()
        val visibleW = min(b.right, viewport.right) - max(b.left, viewport.left)
        val visibleH = min(b.bottom, viewport.bottom) - max(b.top, viewport.top)
        val area = max(1f, b.width() * b.height())
        val titleVisible = b.top >= viewport.top - 1f && b.top <= viewport.bottom - dp(64f)
        // A window that is already comfortably on screen (title bar reachable and
        // at least a third of it visible) must not make the canvas jump; a new
        // window parked off the panorama is centred instead.
        if (titleVisible && visibleW > 0f && visibleH > 0f && (visibleW * visibleH) / area >= 0.34f) return
        val targetPanX = (width / 2f - b.centerX()).coerceIn(panMinX(), 0f)
        val targetPanY = (height / 2f - b.centerY()).coerceIn(panMinY(), 0f)
        if (abs(targetPanX - panX) < 1f && abs(targetPanY - panY) < 1f) return
        animatePan(targetPanX, targetPanY, if (animate) 240L else 0L)
    }

    private fun animatePan(targetX: Float, targetY: Float, duration: Long) {
        if (duration <= 0L) {
            panX = targetX
            panY = targetY
            requestLayout()
            return
        }
        val startX = panX
        val startY = panY
        android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            this.duration = duration
            interpolator = DecelerateInterpolator()
            addUpdateListener { animator ->
                val t = animator.animatedValue as Float
                panX = startX + (targetX - startX) * t
                panY = startY + (targetY - startY) * t
                requestLayout()
            }
            start()
        }
    }

    fun setPan(panXF: Float, panYF: Float) {
        panX = (panXF * max(1, width)).coerceIn(panMinX(), 0f)
        panY = (panYF * max(1, height)).coerceIn(panMinY(), 0f)
        requestLayout()
        invalidate()
    }

    // ------------------------------------------------------------------ focus

    private fun focus(panel: WorkspacePanelView) {
        if (focusedPanel === panel) {
            panel.bringToFront()
            return
        }
        focusedPanel?.setFocused(false)
        focusedPanel = panel
        panel.setFocused(true)
        panel.bringToFront()
        listener.onCanvasFocusChanged(panel)
    }

    /** Public focus entry for the controller (e.g. focus the chat window on restore). */
    fun focusPanel(panel: WorkspacePanelView) = focus(panel)

    /**
     * Keeps every window's title bar reachable after a restore or a resize:
     * the canvas may extend past the screen, but a saved layout from another
     * window size must never park a window with no visible handle.
     */
    fun clampPanelsToViewport() {
        val viewport = viewportWorldRect()
        panels.forEach { panel ->
            val b = panel.bounds
            var left = b.left
            var top = b.top
            val titleTop = viewport.top + dp(30f)
            val titleBottom = viewport.bottom - dp(56f)
            if (top < titleTop) top = titleTop
            if (top > titleBottom) top = titleBottom
            val rightmost = viewport.right - dp(120f)
            val leftmost = viewport.left - b.width() + dp(120f)
            if (left > rightmost) left = rightmost
            if (left < leftmost) left = leftmost
            if (left != b.left || top != b.top) b.offsetTo(left, top)
        }
        requestLayout()
        invalidate()
    }

    fun clearFocusFromCanvas() {
        focusedPanel?.setFocused(false)
        focusedPanel = null
        listener.onCanvasFocusChanged(null)
    }

    // ----------------------------------------------------------- panel host API

    override fun onPanelTouchDown(panel: WorkspacePanelView) {
        dragPanel = panel
        if (mode == WorkspaceMode.SPLIT && split == WorkspaceSplit.NINETY_TEN &&
            panel !== panels.firstOrNull() && panel.bounds.width() < width / 4f
        ) {
            // Tapping the 10% strip promotes that window to the main side, the
            // same "swap" gesture Android 16's 90:10 split offers.
            panels.remove(panel)
            panels.add(0, panel)
            focus(panel)
            applySplit(WorkspaceSplit.NINETY_TEN, saveFloating = false)
            dragPanel = panel
            return
        }
        focus(panel)
    }

    override fun onPanelDrag(panel: WorkspacePanelView, dx: Float, dy: Float) {
        if (panel.maximized) return
        val b = panel.bounds
        val left = (b.left + dx).coerceIn(-b.width() + dp(120f), max(-b.width() + dp(120f), worldW - dp(120f)))
        val top = (b.top + dy).coerceIn(-b.height() + dp(80f), max(-b.height() + dp(80f), worldH - dp(80f)))
        b.offsetTo(left, top)
        updateSnapPreview(panel)
        requestLayout()
        invalidate()
    }

    override fun onPanelDragEnd(panel: WorkspacePanelView) {
        val zone = snapZone
        val preview = snapPreview
        dragPanel = null
        snapZone = null
        snapPreview = null
        if (zone != null && preview != null) {
            applyEdgeDrop(panel, zone, preview)
        } else {
            clampToWorld(panel)
            requestLayout()
        }
        listener.onCanvasGestureChanged()
    }

    override fun onPanelResize(panel: WorkspacePanelView, anchor: Int, dx: Float, dy: Float) {
        if (panel.maximized) return
        val b = panel.bounds
        var left = b.left
        var top = b.top
        var right = b.right
        var bottom = b.bottom
        if (anchor and WorkspacePanelView.ANCHOR_LEFT != 0) left += dx
        if (anchor and WorkspacePanelView.ANCHOR_RIGHT != 0) right += dx
        if (anchor and WorkspacePanelView.ANCHOR_TOP != 0) top += dy
        if (anchor and WorkspacePanelView.ANCHOR_BOTTOM != 0) bottom += dy
        // Free ratio but never below the minimum usable window.
        if (right - left < panel.minWidthPx) {
            if (anchor and WorkspacePanelView.ANCHOR_LEFT != 0) left = right - panel.minWidthPx
            else right = left + panel.minWidthPx
        }
        if (bottom - top < panel.minHeightPx) {
            if (anchor and WorkspacePanelView.ANCHOR_TOP != 0) top = bottom - panel.minHeightPx
            else bottom = top + panel.minHeightPx
        }
        b.set(left, top, right, bottom)
        requestLayout()
        invalidate()
    }

    override fun onPanelResizeEnd(panel: WorkspacePanelView) {
        getSharedPanelsChanged()
    }

    override fun onPanelFocused(panel: WorkspacePanelView) {
        focus(panel)
    }

    override fun onPanelMaximize(panel: WorkspacePanelView) {
        toggleMaximize(panel)
    }

    override fun onPanelClose(panel: WorkspacePanelView) {
        listener.onCanvasCloseRequested(panel)
    }

    private fun getSharedPanelsChanged() {
        listener.onCanvasGestureChanged()
        invalidate()
    }

    // ---------------------------------------------------------------- maximize

    fun toggleMaximize(panel: WorkspacePanelView) {
        if (panel.maximized) {
            val target = panel.restoreBounds ?: suggestFrame(indexOf(panel))
            panel.restoreBounds = null
            panel.setMaximized(false)
            animateBounds(panel, target, 240L, spring = true)
            focus(panel)
            listener.onCanvasGestureChanged()
            return
        }
        panels.forEach { other ->
            if (other !== panel && other.maximized) {
                other.setMaximized(false)
                other.restoreBounds?.let { animateBounds(other, it, 240L, spring = true) }
                other.restoreBounds = null
            }
        }
        panel.restoreBounds = RectF(panel.bounds)
        panel.setMaximized(true)
        val viewport = viewportWorldRect()
        val target = RectF(
            viewport.left + edgeGap,
            viewport.top + edgeGap,
            viewport.right - edgeGap,
            viewport.bottom - edgeGap,
        )
        animateBounds(panel, target, 260L, spring = true)
        focus(panel)
        panel.bringToFront()
        listener.onCanvasGestureChanged()
    }

    private fun indexOf(panel: WorkspacePanelView): Int = panels.indexOf(panel).coerceAtLeast(0)

    // --------------------------------------------------------------- split API

    /**
     * Applies one of the split arrangements to every open window. The first
     * window (the chat window when it is open) is the main window for
     * MAIN_SIDE and NINETY_TEN.
     */
    fun applySplit(kind: WorkspaceSplit, saveFloating: Boolean = true, animate: Boolean = true) {
        if (panels.isEmpty()) return
        if (saveFloating && mode == WorkspaceMode.FLOATING) {
            floatingFrames.clear()
            panels.forEach { floatingFrames[it.panelId] = RectF(it.bounds) }
        }
        panels.forEach {
            if (it.maximized) {
                it.setMaximized(false)
                it.restoreBounds = null
            }
        }
        mode = WorkspaceMode.SPLIT
        split = kind
        val viewport = viewportWorldRect()
        val gap = splitGap
        val left = viewport.left + gap
        val top = viewport.top + gap + dp(60f)
        val right = viewport.right - gap
        val bottom = viewport.bottom - gap
        val width = max(dp(80f), right - left)
        val height = max(dp(80f), bottom - top)
        val targets = HashMap<String, RectF>()
        when (kind) {
            WorkspaceSplit.MAIN_SIDE -> {
                if (panels.size == 1) {
                    targets[panels[0].panelId] = RectF(left, top, right, bottom)
                } else {
                    val mainWidth = width * 0.66f
                    targets[panels[0].panelId] = RectF(left, top, left + mainWidth - gap / 2f, bottom)
                    val sideLeft = left + mainWidth + gap / 2f
                    val sideHeight = (height - gap * (panels.size - 2)) / (panels.size - 1)
                    for (index in 1 until panels.size) {
                        val rowTop = top + (index - 1) * (sideHeight + gap)
                        targets[panels[index].panelId] = RectF(sideLeft, rowTop, right, rowTop + sideHeight)
                    }
                }
            }

            WorkspaceSplit.HALF -> {
                when (panels.size) {
                    1 -> targets[panels[0].panelId] = RectF(left, top, right, bottom)
                    2 -> {
                        val half = width / 2f
                        targets[panels[0].panelId] = RectF(left, top, left + half - gap / 2f, bottom)
                        targets[panels[1].panelId] = RectF(left + half + gap / 2f, top, right, bottom)
                    }

                    else -> {
                        val half = width / 2f
                        targets[panels[0].panelId] = RectF(left, top, left + half - gap / 2f, bottom)
                        val sideHeight = (height - gap * (panels.size - 2)) / (panels.size - 1)
                        val sideLeft = left + half + gap / 2f
                        for (index in 1 until panels.size) {
                            val rowTop = top + (index - 1) * (sideHeight + gap)
                            targets[panels[index].panelId] = RectF(sideLeft, rowTop, right, rowTop + sideHeight)
                        }
                    }
                }
            }

            WorkspaceSplit.NINETY_TEN -> {
                if (panels.size == 1) {
                    targets[panels[0].panelId] = RectF(left, top, right, bottom)
                } else {
                    val mainWidth = width * 0.88f
                    targets[panels[0].panelId] = RectF(left, top, left + mainWidth - gap / 2f, bottom)
                    val stripLeft = left + mainWidth + gap / 2f
                    val stripHeight = (height - gap * (panels.size - 2)) / (panels.size - 1)
                    for (index in 1 until panels.size) {
                        val rowTop = top + (index - 1) * (stripHeight + gap)
                        targets[panels[index].panelId] = RectF(stripLeft, rowTop, right, rowTop + stripHeight)
                    }
                }
            }

            WorkspaceSplit.STACKED -> {
                val rowHeight = (height - gap * (panels.size - 1)) / panels.size
                panels.forEachIndexed { index, panel ->
                    val rowTop = top + index * (rowHeight + gap)
                    targets[panel.panelId] = RectF(left, rowTop, right, rowTop + rowHeight)
                }
            }
        }
        panels.forEach { panel ->
            targets[panel.panelId]?.let { animateBounds(panel, it, if (animate) 260L else 0L, spring = true) }
        }
        listener.onCanvasModeChanged(mode, split)
        listener.onCanvasGestureChanged()
    }

    /** Toolbar/pinch toggle: split the windows out, or float them back where they were. */
    fun toggleSplitFloating() {
        if (mode == WorkspaceMode.SPLIT) {
            mode = WorkspaceMode.FLOATING
            val saved = HashMap(floatingFrames)
            val viewport = viewportWorldRect()
            panels.forEachIndexed { index, panel ->
                val target = saved[panel.panelId]?.let { RectF(it) }
                    ?: RectF(viewport.left + dp(24f) + index * dp(26f), viewport.top + dp(88f) + index * dp(26f),
                        viewport.left + dp(24f) + index * dp(26f) + min(viewport.width() * 0.62f, dp(520f)),
                        viewport.top + dp(88f) + index * dp(26f) + min(viewport.height() * 0.58f, dp(560f)))
                val clamped = clampRectToWorld(target)
                animateBounds(panel, clamped, 280L, spring = true)
            }
            split = null
            listener.onCanvasModeChanged(mode, null)
        } else {
            applySplit(split ?: WorkspaceSplit.MAIN_SIDE)
            return
        }
        listener.onCanvasGestureChanged()
    }

    fun setMode(next: WorkspaceMode, nextSplit: WorkspaceSplit?, animate: Boolean = true) {
        if (next == WorkspaceMode.SPLIT) {
            split = nextSplit ?: WorkspaceSplit.MAIN_SIDE
            if (!animate) {
                mode = WorkspaceMode.SPLIT
                layoutSplitInstantly(split ?: WorkspaceSplit.MAIN_SIDE)
            } else {
                applySplit(split ?: WorkspaceSplit.MAIN_SIDE, saveFloating = false)
            }
        } else {
            mode = WorkspaceMode.FLOATING
            split = null
        }
    }

    private fun layoutSplitInstantly(kind: WorkspaceSplit) {
        val save = HashMap(floatingFrames)
        applySplit(kind, saveFloating = false, animate = false)
        floatingFrames.clear()
        floatingFrames.putAll(save)
    }

    private fun clampRectToWorld(source: RectF): RectF {
        val result = RectF(source)
        val minLeft = -result.width() + dp(120f)
        val maxLeft = max(minLeft, worldW - dp(120f))
        result.offsetTo(result.left.coerceIn(minLeft, maxLeft), result.top.coerceIn(-result.height() + dp(80f), max(-result.height() + dp(80f), worldH - dp(80f))))
        return result
    }

    private fun animateBounds(panel: WorkspacePanelView, target: RectF, duration: Long, spring: Boolean) {
        if (!ui.animationsEnabled() || duration <= 0L) {
            panel.bounds.set(target)
            requestLayout()
            return
        }
        val start = RectF(panel.bounds)
        android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            this.duration = duration
            interpolator = if (spring) this@WorkspaceCanvasView.spring else DecelerateInterpolator()
            addUpdateListener { animator ->
                val t = animator.animatedValue as Float
                panel.bounds.set(
                    start.left + (target.left - start.left) * t,
                    start.top + (target.top - start.top) * t,
                    start.right + (target.right - start.right) * t,
                    start.bottom + (target.bottom - start.bottom) * t,
                )
                requestLayout()
            }
            start()
        }
    }

    fun setStoredFrames(frames: Map<String, RectF>, storedMode: WorkspaceMode, storedSplit: WorkspaceSplit?) {
        panels.forEach { panel ->
            frames[panel.panelId]?.let { panel.bounds.set(it) }
        }
        mode = storedMode
        split = storedSplit
        if (storedMode == WorkspaceMode.SPLIT && storedSplit != null) {
            // Apply the arrangement after the first real layout pass so it fits
            // the actual viewport; no animation on restore.
            post { layoutSplitInstantly(storedSplit) }
        }
        requestLayout()
        invalidate()
    }

    // ------------------------------------------------------------- edge snap

    private fun updateSnapPreview(panel: WorkspacePanelView) {
        if (panels.size < 2) {
            snapPreview = null
            snapZone = null
            return
        }
        val viewport = viewportWorldRect()
        val screenCenterX = panel.bounds.centerX() + panX
        val screenCenterY = panel.bounds.centerY() + panY
        val zone = when {
            screenCenterX < width * 0.2f -> SnapZone.LEFT
            screenCenterX > width * 0.8f -> SnapZone.RIGHT
            screenCenterY < height * 0.16f -> SnapZone.TOP
            screenCenterY > height * 0.84f -> SnapZone.BOTTOM
            else -> null
        }
        if (zone == null) {
            snapZone = null
            snapPreview = null
            return
        }
        val halfW = (viewport.width() - splitGap * 2f) / 2f
        val halfH = (viewport.height() - splitGap * 2f) / 2f
        val preview = when (zone) {
            SnapZone.LEFT -> RectF(
                viewport.left + splitGap,
                viewport.top + splitGap,
                viewport.left + splitGap + halfW,
                viewport.bottom - splitGap,
            )

            SnapZone.RIGHT -> RectF(
                viewport.right - splitGap - halfW,
                viewport.top + splitGap,
                viewport.right - splitGap,
                viewport.bottom - splitGap,
            )

            SnapZone.TOP -> RectF(
                viewport.left + splitGap,
                viewport.top + splitGap,
                viewport.right - splitGap,
                viewport.top + splitGap + halfH,
            )

            SnapZone.BOTTOM -> RectF(
                viewport.left + splitGap,
                viewport.bottom - splitGap - halfH,
                viewport.right - splitGap,
                viewport.bottom - splitGap,
            )
        }
        snapZone = zone
        snapPreview = preview
    }

    private fun applyEdgeDrop(panel: WorkspacePanelView, zone: SnapZone, preview: RectF) {
        mode = WorkspaceMode.SPLIT
        split = if (zone == SnapZone.LEFT || zone == SnapZone.RIGHT) WorkspaceSplit.HALF else WorkspaceSplit.STACKED
        panel.bounds.set(preview)
        val other = panels.filter { it !== panel }
        val viewport = viewportWorldRect()
        val gap = splitGap
        val left = viewport.left + gap
        val top = viewport.top + gap
        val right = viewport.right - gap
        val bottom = viewport.bottom - gap
        // The other windows fill the half of the screen the dropped window is not in.
        val areaLeft = when (zone) {
            SnapZone.LEFT -> preview.right + gap
            SnapZone.RIGHT -> left
            else -> left
        }
        val areaTop = when (zone) {
            SnapZone.TOP -> preview.bottom + gap
            SnapZone.BOTTOM -> top
            else -> top
        }
        val areaRight = when (zone) {
            SnapZone.LEFT -> right
            SnapZone.RIGHT -> preview.left - gap
            else -> right
        }
        val areaBottom = when (zone) {
            SnapZone.TOP -> bottom
            SnapZone.BOTTOM -> preview.top - gap
            else -> bottom
        }
        val areaHeight = max(dp(80f), areaBottom - areaTop)
        val stackHeight = (areaHeight - gap * (other.size - 1)) / max(1, other.size)
        other.forEachIndexed { index, window ->
            val rowTop = areaTop + index * (stackHeight + gap)
            val target = RectF(areaLeft, rowTop, areaRight, rowTop + stackHeight)
            animateBounds(window, target, 240L, spring = true)
        }
        focus(panel)
        listener.onCanvasModeChanged(mode, split)
        listener.onCanvasGestureChanged()
    }

    // ------------------------------------------------------------- background

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                scroller.forceFinished(true)
                panPointerId = event.getPointerId(0)
                panLastX = event.rawX
                panLastY = event.rawY
                panDragging = false
                panVelocity?.recycle()
                panVelocity = VelocityTracker.obtain().also { it.addMovement(event) }
                clearFocusFromCanvas()
                return true
            }

            MotionEvent.ACTION_MOVE -> {
                if (event.getPointerId(0) != panPointerId) return true
                val dx = event.rawX - panLastX
                val dy = event.rawY - panLastY
                if (!panDragging && (abs(dx) > dp(4f) || abs(dy) > dp(4f))) panDragging = true
                if (panDragging) {
                    panLastX = event.rawX
                    panLastY = event.rawY
                    panVelocity?.addMovement(event)
                    dragPan(dx, dy)
                }
                return true
            }

            MotionEvent.ACTION_UP -> {
                if (panDragging) {
                    panVelocity?.addMovement(event)
                    panVelocity?.computeCurrentVelocity(1000)
                    val vx = panVelocity?.xVelocity ?: 0f
                    val vy = panVelocity?.yVelocity ?: 0f
                    if (abs(vx) > dp(420f) || abs(vy) > dp(420f)) {
                        flingPan(vx, vy)
                    } else {
                        springBackPan()
                    }
                } else {
                    val now = android.os.SystemClock.uptimeMillis()
                    if (now - lastBackgroundTapAt < 320L) {
                        lastBackgroundTapAt = 0L
                        listener.onCanvasAddRequested()
                    } else {
                        lastBackgroundTapAt = now
                    }
                }
                panDragging = false
                panVelocity?.recycle()
                panVelocity = null
                panPointerId = -1
                return true
            }

            MotionEvent.ACTION_CANCEL -> {
                panDragging = false
                panVelocity?.recycle()
                panVelocity = null
                panPointerId = -1
                springBackPan()
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    private fun dragPan(dx: Float, dy: Float) {
        val minX = panMinX()
        val minY = panMinY()
        val nextX = panX + dx
        val nextY = panY + dy
        // A little rubber-banding past the panorama edge, then spring back.
        panX = if (nextX < minX) minX + (nextX - minX) * 0.32f else if (nextX > 0f) nextX * 0.32f else nextX
        panY = if (nextY < minY) minY + (nextY - minY) * 0.32f else if (nextY > 0f) nextY * 0.32f else nextY
        requestLayout()
        invalidate()
    }

    private fun flingPan(vx: Float, vy: Float) {
        scroller.fling(
            panX.roundToInt(),
            panY.roundToInt(),
            -vx.roundToInt(),
            -vy.roundToInt(),
            panMinX().roundToInt(),
            0,
            panMinY().roundToInt(),
            0,
        )
        postInvalidateOnAnimation()
    }

    private fun springBackPan() {
        val minX = panMinX().roundToInt()
        val minY = panMinY().roundToInt()
        val x = panX.roundToInt()
        val y = panY.roundToInt()
        if (x in minX..0 && y in minY..0) return
        scroller.springBack(x, y, minX, 0, minY, 0)
        postInvalidateOnAnimation()
    }

    override fun computeScroll() {
        super.computeScroll()
        if (!scroller.computeScrollOffset()) return
        panX = scroller.currX.toFloat()
        panY = scroller.currY.toFloat()
        requestLayout()
        invalidate()
    }

    // -------------------------------------------------------- four-finger pinch

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (ev.pointerCount >= 4) {
            return handlePinch(ev)
        }
        if (pinchActive) {
            val consumed = handlePinch(ev)
            if (consumed) return true
        }
        return super.dispatchTouchEvent(ev)
    }

    private fun handlePinch(ev: MotionEvent): Boolean {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (ev.pointerCount >= 4) {
                    pinchActive = true
                    pinchTriggered = false
                    pinchStartSpread = spreadOf(ev)
                }
                return pinchActive
            }

            MotionEvent.ACTION_MOVE -> {
                if (!pinchActive) return false
                val spread = spreadOf(ev)
                if (!pinchTriggered && pinchStartSpread > 0f) {
                    val ratio = spread / pinchStartSpread
                    if (ratio > 1.35f || ratio < 0.72f) {
                        pinchTriggered = true
                        toggleSplitFloating()
                    }
                }
                return true
            }

            MotionEvent.ACTION_POINTER_UP -> return true
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (pinchActive) {
                    pinchActive = false
                    pinchTriggered = false
                    return true
                }
            }
        }
        return pinchActive
    }

    private fun spreadOf(ev: MotionEvent): Float {
        var maxDistance = 0f
        val count = ev.pointerCount.coerceAtMost(4)
        for (a in 0 until count) {
            for (b in a + 1 until count) {
                val distance = hypot(ev.getX(a) - ev.getX(b), ev.getY(a) - ev.getY(b))
                if (distance > maxDistance) maxDistance = distance
            }
        }
        return maxDistance
    }

    // ------------------------------------------------------------- draw/layout

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        // Dot grid: gives the panorama a sense of space without a visible page.
        val step = gridStep
        val startX = ((panX % step) + step) % step
        val startY = ((panY % step) + step) % step
        var y = startY
        val radius = dp(1.4f)
        while (y < height) {
            var x = startX
            while (x < width) {
                canvas.drawCircle(x, y, radius, dotPaint)
                x += step
            }
            y += step
        }
        // Top scrim keeps the floating toolbar legible over any window.
        if (scrimPaint.shader != null) {
            canvas.drawRect(0f, 0f, width.toFloat(), dp(96f).coerceAtMost(height / 2f), scrimPaint)
        }
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        snapPreview?.let { preview ->
            val radius = dp(16f)
            previewFill.color = withAlpha(theme.accent, 26)
            canvas.drawRoundRect(preview, radius, radius, previewFill)
            previewStroke.strokeWidth = dp(2f)
            canvas.drawRoundRect(preview, radius, radius, previewStroke)
            // Small label chip so the drop target reads before release.
            val chip = RectF(preview.left + dp(14f), preview.top + dp(14f), preview.left + dp(96f), preview.top + dp(42f))
            previewFill.color = withAlpha(theme.accent, 54)
            canvas.drawRoundRect(chip, dp(8f), dp(8f), previewFill)
            val label = ui.text(
                if (snapZone == SnapZone.TOP || snapZone == SnapZone.BOTTOM) {
                    context.getString(R.string.workspace_split_stacked)
                } else {
                    context.getString(R.string.workspace_split_half)
                },
                11f,
                theme.accentText,
                600,
            )
            label.measure(
                View.MeasureSpec.makeMeasureSpec(ui.dp(140), View.MeasureSpec.AT_MOST),
                View.MeasureSpec.makeMeasureSpec(ui.dp(40), View.MeasureSpec.AT_MOST),
            )
            label.layout(0, 0, label.measuredWidth, label.measuredHeight)
            canvas.save()
            canvas.translate(chip.left + dp(8f), chip.centerY() - label.height / 2f)
            label.draw(canvas)
            canvas.restore()
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val height = MeasureSpec.getSize(heightMeasureSpec)
        panels.forEach { panel ->
            val w = max(1, panel.bounds.width().roundToInt())
            val h = max(1, panel.bounds.height().roundToInt())
            panel.measure(
                MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY),
            )
        }
        setMeasuredDimension(width, height)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        panels.forEach { panel ->
            val left = (panel.bounds.left + panX).roundToInt()
            val top = (panel.bounds.top + panY).roundToInt()
            val right = left + max(1, panel.bounds.width().roundToInt())
            val bottom = top + max(1, panel.bounds.height().roundToInt())
            panel.layout(left, top, right, bottom)
        }
    }

    // ------------------------------------------------------------- persistence

    /** The viewport-relative frames for persistence; the chat window is always included. */
    fun storedFrames(): List<Pair<String, RectF>> {
        val viewport = viewportWorldRect()
        val w = max(1f, viewport.width())
        val h = max(1f, viewport.height())
        return panels.map { panel ->
            val b = panel.bounds
            panel.panelId to RectF(
                (b.left - viewport.left) / w,
                (b.top - viewport.top) / h,
                (b.right - viewport.left) / w,
                (b.bottom - viewport.top) / h,
            )
        }
    }

    fun storedPanX(): Float = panX / max(1f, width.toFloat())
    fun storedPanY(): Float = panY / max(1f, height.toFloat())
    fun isLayoutReady(): Boolean = layoutReady
}
