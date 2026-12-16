package com.openmausbot.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.RectF
import android.os.SystemClock
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * The host-side contract the [WorkspaceCanvasView] implements for one window.
 *
 * The panel owns chrome and gesture recognition only; every geometry change is
 * computed by the canvas so snapping, panorama clamping and persistence stay in
 * one place.
 */
internal interface WorkspacePanelHost {
    fun onPanelTouchDown(panel: WorkspacePanelView)
    fun onPanelDrag(panel: WorkspacePanelView, dx: Float, dy: Float)
    fun onPanelDragEnd(panel: WorkspacePanelView)
    fun onPanelResize(panel: WorkspacePanelView, anchor: Int, dx: Float, dy: Float)
    fun onPanelResizeEnd(panel: WorkspacePanelView)
    fun onPanelFocused(panel: WorkspacePanelView)
    fun onPanelMaximize(panel: WorkspacePanelView)
    fun onPanelClose(panel: WorkspacePanelView)
}

/**
 * One free window: a rounded card with a title bar, a 44dp drag surface, four
 * corner resize handles and a content slot.
 *
 * This is deliberately a plain ViewGroup rather than an Activity: the canvas
 * pans behind it, a window can straddle the screen edge, and the chat window
 * holds the app's single live WebView (the same instance the rest of the shell
 * uses), which an Activity-embedding API could not do.
 */
internal class WorkspacePanelView(
    context: Context,
    val panelId: String,
    private val ui: SettingsUi,
    title: String,
    iconRes: Int,
    private val panelHost: WorkspacePanelHost,
) : FrameLayout(context) {

    companion object {
        const val ANCHOR_LEFT = 1
        const val ANCHOR_TOP = 2
        const val ANCHOR_RIGHT = 4
        const val ANCHOR_BOTTOM = 8

        private const val TITLE_BAR_DP = 44
        private const val CORNER_TOUCH_DP = 30
        private const val MIN_WIDTH_DP = 236
        private const val MIN_HEIGHT_DP = 168
        private const val TAP_WINDOW_MS = 320L
    }

    /** Position and size on the canvas, in canvas/world pixels. The canvas owns writes. */
    val bounds = RectF()

    /** Bounds to return to when this window stops being full-screen. */
    var restoreBounds: RectF? = null

    var maximized = false
        private set

    var focused = false
        private set

    val contentHost = FrameLayout(context)
    private val titleView: TextView
    private val card: GradientDrawable
    private val iconView: ImageView
    private val maximizeButton: ImageView
    private lateinit var theme: SettingsTheme
    private var lastRawX = 0f
    private var lastRawY = 0f
    private var dragging = false
    private var lastTapAt = 0L
    private val touchSlop = (8 * resources.displayMetrics.density).roundToInt().coerceAtLeast(8)
    private val hairline = (resources.displayMetrics.density * 0.5f).roundToInt().coerceAtLeast(1)

    val minWidthPx: Int get() = (MIN_WIDTH_DP * resources.displayMetrics.density).roundToInt()
    val minHeightPx: Int get() = (MIN_HEIGHT_DP * resources.displayMetrics.density).roundToInt()

    init {
        theme = ui.theme
        clipToOutline = true
        elevation = ui.dp(10).toFloat()
        isClickable = true
        card = GradientDrawable().apply {
            cornerRadius = ui.dp(18).toFloat()
            setColor(theme.surface)
            setStroke(hairline, theme.hairline)
        }
        background = card

        // ---- title bar -----------------------------------------------------
        val titleBar = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(12), 0, ui.dp(6), 0)
            isClickable = true
            isFocusable = true
            setOnTouchListener { _, event -> handleTitleTouch(event) }
        }
        iconView = ImageView(context).apply {
            setImageResource(iconRes)
            imageTintList = ColorStateList.valueOf(theme.sublabel)
            scaleType = ImageView.ScaleType.FIT_CENTER
            layoutParams = LinearLayout.LayoutParams(ui.dp(17), ui.dp(17))
        }
        titleView = ui.text(title, 13f, theme.label, 600).apply {
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            setPadding(ui.dp(8), 0, ui.dp(8), 0)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        maximizeButton = actionButton(R.drawable.ic_workspace_maximize, context.getString(R.string.workspace_maximize)) {
            panelHost.onPanelMaximize(this@WorkspacePanelView)
        }
        val closeButton = actionButton(R.drawable.ic_close, context.getString(R.string.workspace_close_panel)) {
            panelHost.onPanelClose(this@WorkspacePanelView)
        }
        titleBar.addView(iconView)
        titleBar.addView(titleView)
        titleBar.addView(maximizeButton)
        titleBar.addView(closeButton)
        addView(
            titleBar,
            LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ui.dp(TITLE_BAR_DP),
                Gravity.TOP or Gravity.START,
            ),
        )
        val divider = View(context).apply { setBackgroundColor(theme.divider) }
        addView(
            divider,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1, Gravity.TOP or Gravity.START).apply {
                topMargin = ui.dp(TITLE_BAR_DP)
            },
        )

        // ---- content slot --------------------------------------------------
        contentHost.id = View.generateViewId()
        contentHost.setBackgroundColor(theme.surface)
        addView(
            contentHost,
            LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.TOP or Gravity.START).apply {
                topMargin = ui.dp(TITLE_BAR_DP) + 1
            },
        )

        // ---- corner resize handles ----------------------------------------
        addView(cornerHandle(ANCHOR_LEFT or ANCHOR_TOP, Gravity.TOP or Gravity.START))
        addView(cornerHandle(ANCHOR_RIGHT or ANCHOR_TOP, Gravity.TOP or Gravity.END))
        addView(cornerHandle(ANCHOR_LEFT or ANCHOR_BOTTOM, Gravity.BOTTOM or Gravity.START))
        addView(cornerHandle(ANCHOR_RIGHT or ANCHOR_BOTTOM, Gravity.BOTTOM or Gravity.END))

        addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> clipToOutline = true }
    }

    private fun actionButton(icon: Int, description: String, onClick: () -> Unit): ImageView =
        ImageView(context).apply {
            setImageResource(icon)
            imageTintList = ColorStateList.valueOf(theme.sublabel)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = description
            setPadding(ui.dp(7), ui.dp(7), ui.dp(7), ui.dp(7))
            background = ui.rippleCircle()
            layoutParams = LinearLayout.LayoutParams(ui.dp(34), ui.dp(34)).apply {
                marginEnd = ui.dp(2)
            }
            isClickable = true
            isFocusable = true
            setOnClickListener {
                it.performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                onClick()
            }
        }

    private fun cornerHandle(anchor: Int, gravity: Int): FrameLayout {
        val dot = View(context).apply {
            background = resources.getDrawable(R.drawable.bg_workspace_corner, context.theme)
            alpha = 0.55f
            layoutParams = FrameLayout.LayoutParams(ui.dp(9), ui.dp(9), Gravity.CENTER)
        }
        return FrameLayout(context).apply {
            layoutParams = LayoutParams(ui.dp(CORNER_TOUCH_DP), ui.dp(CORNER_TOUCH_DP), gravity)
            isClickable = true
            addView(dot)
            setOnTouchListener { _, event -> handleCornerTouch(event, anchor) }
        }
    }

    // ------------------------------------------------------------------ touches

    private fun handleTitleTouch(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastRawX = event.rawX
                lastRawY = event.rawY
                dragging = false
                panelHost.onPanelTouchDown(this)
                return true
            }

            MotionEvent.ACTION_MOVE -> {
                val dx = event.rawX - lastRawX
                val dy = event.rawY - lastRawY
                if (!dragging && (abs(event.rawX - lastRawX) > touchSlop || abs(event.rawY - lastRawY) > touchSlop)) {
                    dragging = true
                }
                if (dragging) {
                    lastRawX = event.rawX
                    lastRawY = event.rawY
                    panelHost.onPanelDrag(this, dx, dy)
                }
                return true
            }

            MotionEvent.ACTION_UP -> {
                if (dragging) {
                    panelHost.onPanelDragEnd(this)
                } else {
                    val now = SystemClock.uptimeMillis()
                    if (now - lastTapAt < TAP_WINDOW_MS) {
                        lastTapAt = 0L
                        panelHost.onPanelMaximize(this)
                    } else {
                        lastTapAt = now
                        panelHost.onPanelFocused(this)
                    }
                }
                dragging = false
                return true
            }

            MotionEvent.ACTION_CANCEL -> {
                if (dragging) panelHost.onPanelDragEnd(this)
                dragging = false
                return true
            }
        }
        return false
    }

    private fun handleCornerTouch(event: MotionEvent, anchor: Int): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastRawX = event.rawX
                lastRawY = event.rawY
                panelHost.onPanelTouchDown(this)
                return true
            }

            MotionEvent.ACTION_MOVE -> {
                val dx = event.rawX - lastRawX
                val dy = event.rawY - lastRawY
                lastRawX = event.rawX
                lastRawY = event.rawY
                panelHost.onPanelResize(this, anchor, dx, dy)
                return true
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                panelHost.onPanelResizeEnd(this)
                return true
            }
        }
        return false
    }

    // ------------------------------------------------------------------- look

    fun setTitle(text: String) {
        if (titleView.text != text) titleView.text = text
    }

    fun setFocused(next: Boolean) {
        if (focused == next) return
        focused = next
        card.setStroke(if (next) ui.dp(2) else hairline, if (next) theme.accent else theme.hairline)
        card.setColor(if (next) theme.surface else theme.surface)
        if (next) {
            iconView.imageTintList = ColorStateList.valueOf(theme.accentText)
            titleView.setTextColor(theme.label)
        } else {
            iconView.imageTintList = ColorStateList.valueOf(theme.sublabel)
            titleView.setTextColor(theme.label)
        }
    }

    fun setMaximized(next: Boolean) {
        maximized = next
        maximizeButton.setImageResource(
            if (next) R.drawable.ic_workspace_restore else R.drawable.ic_workspace_maximize,
        )
        maximizeButton.contentDescription = context.getString(
            if (next) R.string.workspace_restore else R.string.workspace_maximize,
        )
    }

    fun applyTheme(next: SettingsTheme) {
        theme = next
        card.setColor(theme.surface)
        card.setStroke(if (focused) ui.dp(2) else hairline, if (focused) theme.accent else theme.hairline)
        contentHost.setBackgroundColor(theme.surface)
        titleView.setTextColor(theme.label)
        iconView.imageTintList = ColorStateList.valueOf(if (focused) theme.accentText else theme.sublabel)
    }

    // ------------------------------------------------------------- animation

    /** Enter motion shared with the rest of the app: fade + a small rise. */
    fun animateIn(delay: Long = 0L) {
        if (!ui.animationsEnabled()) return
        alpha = 0f
        scaleX = 0.94f
        scaleY = 0.94f
        translationY = ui.dp(10).toFloat()
        animate()
            .alpha(1f)
            .scaleX(1f)
            .scaleY(1f)
            .translationY(0f)
            .setStartDelay(delay)
            .setDuration(SettingsTheme.Motion.pageMs)
            .setInterpolator(android.view.animation.DecelerateInterpolator())
            .start()
    }

    /** Exit motion for a closed window (the canvas removes the view in the end action). */
    fun animateOut(onEnd: () -> Unit) {
        if (!ui.animationsEnabled()) {
            onEnd()
            return
        }
        animate()
            .alpha(0f)
            .scaleX(0.9f)
            .scaleY(0.9f)
            .setDuration(160L)
            .setInterpolator(android.view.animation.AccelerateInterpolator(1.6f))
            .withEndAction(onEnd)
            .start()
    }

    /** Test seam: places the window without an animation. */
    fun snapBounds(left: Float, top: Float, right: Float, bottom: Float) {
        bounds.set(left, top, right, bottom)
    }

    override fun toString(): String = "WorkspacePanel($panelId ${bounds.toShortString()})"
}
