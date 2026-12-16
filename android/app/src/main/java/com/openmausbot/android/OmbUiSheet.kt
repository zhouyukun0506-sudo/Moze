package com.openmausbot.android

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.button.MaterialButton

/** The two detents of an OmbUi sheet, the FlClash `snapSheetDetents` pair. */
enum class OmbSheetDetent(val fraction: Float) {
    /** 55% of the usable window: a half sheet for a short form / option list. */
    HALF(0.55f),

    /** 90% of the usable window: a nearly-full sheet for a long list / page. */
    FULL(0.90f),
}

/** Configuration for one sheet instance. */
class OmbSheetConfig(
    var title: CharSequence,
    var detent: OmbSheetDetent = OmbSheetDetent.HALF,
    var dismissible: Boolean = true,
)

/**
 * The bottom-sheet layer — FlClash's `nested_sheet.dart` (`showNestedSheet`,
 * `SheetProps`, `PagedSheetRoute`, `snapSheetDetents`, `isSheetPage`) ported to
 * a View overlay.
 *
 * Why an overlay instead of a Dialog: the sheet must be one navigation level
 * inside the owning page's back stack. A dialog window would swallow the system
 * back gesture before the activity's OnBackPressedCallback sees it. As a view
 * overlay in `android.R.id.content`, back is dispatched by the activity exactly
 * like any page state, and the sheet exposes [handleBack] so the owner can pop
 * first, then close.
 *
 * Behaviour:
 *  - rounded top corners at [OmbRadius.SHEET] (24dp), a drag handle, a header
 *    with title + close (and a back arrow once a nested page is pushed);
 *  - [OmbSheetDetent.HALF] / [OmbSheetDetent.FULL] detents, drag to resize and
 *    drag down to dismiss (220ms sheet motion);
 *  - nested-page semantics: [pushPage] / [popPage]; back pops one nested page
 *    before it closes the sheet, so a sheet flow never kicks the person out of
 *    the page beneath it;
 *  - scrim tap dismisses when [OmbSheetConfig.dismissible].
 */
class OmbSheetController internal constructor(
    private val activity: Activity,
    theme: OmbTheme,
    private val config: OmbSheetConfig,
    private val onDismissed: (() -> Unit)? = null,
) {

    var theme: OmbTheme = theme
        private set

    private val ui = OmbUi(activity, theme)

    private data class SheetPage(val view: View, val title: CharSequence)

    private val pages = ArrayDeque<SheetPage>()
    private var overlay: FrameLayout? = null
    private var scrim: View? = null
    private var panel: LinearLayout? = null
    private var pageHost: FrameLayout? = null
    private var titleView: TextView? = null
    private var backButton: MaterialButton? = null
    private var handle: View? = null
    private var bottomInset = 0
    private var currentDetent: OmbSheetDetent = config.detent
    private var listening = true

    var isShowing: Boolean = false
        private set

    // ------------------------------------------------------------------- mount

    internal fun mount(content: (OmbSheetController) -> View) {
        if (isShowing) return
        val contentRoot = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        val dm = activity.resources.displayMetrics

        overlay = FrameLayout(activity).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            isClickable = true
            isFocusable = true
            alpha = 0f
        }
        val scrimView = View(activity).apply {
            setBackgroundColor(theme.colors.scrim)
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            isClickable = true
            setOnClickListener { if (config.dismissible) close() }
        }
        scrim = scrimView
        overlay?.addView(scrimView)

        val sheetPanel = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = OmbM3Components.sheetSurface(activity, theme.colors.surfaceRaised, OmbRadius.SHEET)
            elevation = ui.dp(18).toFloat()
            clipToOutline = false
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                detentHeightPx(currentDetent, dm.heightPixels),
                Gravity.BOTTOM,
            )
        }
        panel = sheetPanel

        // Drag handle: the 22dp band every sheet owns.
        val handleBand = FrameLayout(activity).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ui.dp(22))
            setOnTouchListener(dragListener())
        }
        handleBand.addView(
            View(activity).apply {
                background = ui.rounded(theme.withAlpha(theme.colors.label, 0.22f), OmbRadius.PILL / 2)
                layoutParams = FrameLayout.LayoutParams(ui.dp(36), ui.dp(4), Gravity.CENTER)
            },
        )
        handle = handleBand
        sheetPanel.addView(handleBand)

        val header = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.S), 0, ui.dp(OmbSpace.S), 0)
            minimumHeight = ui.dp(48)
        }
        backButton = OmbM3Components.iconButton(
            activity,
            theme,
            R.drawable.ic_chevron_left,
            "Back",
            tone = OmbButtonTone.TEXT,
            sizeDp = 48,
            onClick = { popPage() },
        ).apply { visibility = View.GONE }
        val headerTitle = ui.text(config.title, theme.type.titleSmall, theme.colors.label).apply {
            setPadding(ui.dp(OmbSpace.S), 0, ui.dp(OmbSpace.S), 0)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        titleView = headerTitle
        val close = OmbM3Components.iconButton(
            activity,
            theme,
            R.drawable.ic_close,
            "Close",
            tone = OmbButtonTone.TEXT,
            sizeDp = 48,
            onClick = { this@OmbSheetController.close() },
        )
        header.addView(backButton)
        header.addView(headerTitle)
        header.addView(close)
        sheetPanel.addView(header)

        val host = FrameLayout(activity).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
        }
        pageHost = host
        sheetPanel.addView(host)

        overlay?.addView(sheetPanel)
        overlay?.let { frame ->
            androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(frame) { view, insets ->
                bottomInset = insets.getInsets(
                    androidx.core.view.WindowInsetsCompat.Type.navigationBars() or
                        androidx.core.view.WindowInsetsCompat.Type.displayCutout() or
                        androidx.core.view.WindowInsetsCompat.Type.ime(),
                ).bottom
                view.setPadding(0, 0, 0, 0)
                sheetPanel.setPadding(0, 0, 0, bottomInset)
                insets
            }
        }

        isShowing = true
        contentRoot.addView(overlay)
        setContent(content(this), config.title)
        animateIn()
    }

    /** Adds a full-height page inside the sheet (a "nested page" in FlClash terms). */
    fun pushPage(view: View, title: CharSequence) {
        pages.addLast(SheetPage(view, title))
        renderPage(forward = true)
    }

    /** Pops the top nested page; false when the sheet has no page above its root. */
    fun popPage(): Boolean {
        if (pages.size <= 1) return false
        pages.removeLast()
        renderPage(forward = false)
        return true
    }

    /** Replaces the root content of the sheet. */
    fun setContent(view: View, title: CharSequence? = null) {
        pages.clear()
        pages.addLast(SheetPage(view, title ?: config.title))
        renderPage(forward = true, instant = true)
    }

    fun setTitle(title: CharSequence) {
        pages.lastOrNull()?.let { pages.removeLast(); pages.addLast(it.copy(title = title)) }
        config.title = title
        titleView?.text = title
    }

    fun expand() {
        if (currentDetent == OmbSheetDetent.FULL) return
        animateDetent(OmbSheetDetent.FULL)
    }

    fun collapse() {
        if (currentDetent == OmbSheetDetent.HALF) return
        animateDetent(OmbSheetDetent.HALF)
    }

    /** Preview the level handleBack() will dismiss; never move the activity behind it. */
    internal fun backPreviewLayer(): NativeBackLayer? {
        if (!isShowing || overlay?.alpha != 1f) return null
        if (pages.size > 1) return NativeBackLayer(pages.last().view, retiring = true)
        val dim = scrim ?: return null
        return panel?.let { NativeBackLayer(it, scrim = dim, retiring = true) }
    }

    /**
     * Back handling for the owner: pops one nested page, else closes the sheet.
     * Returns false when no sheet is showing so the owner falls through to its
     * own page stack.
     */
    fun handleBack(): Boolean {
        if (!isShowing) return false
        if (pages.size > 1) {
            popPage()
            return true
        }
        close()
        return true
    }

    fun close() {
        if (!isShowing) return
        isShowing = false
        val view = overlay ?: return
        val sheet = panel
        if (sheet == null || !animationsEnabled()) {
            removeOverlay(view)
            return
        }
        view.animate().alpha(0f).setDuration(OmbMotion.SHEET_MS).start()
        sheet.animate().translationY(sheet.height.toFloat())
            .setDuration(OmbMotion.SHEET_MS)
            .setInterpolator(OmbMotion.sheet())
            .withEndAction { removeOverlay(view) }
            .start()
    }

    private fun removeOverlay(view: FrameLayout) {
        try {
            (view.parent as? ViewGroup)?.removeView(view)
        } catch (_: Throwable) {
        }
        overlay = null
        onDismissed?.invoke()
    }

    fun retheme(next: OmbTheme) {
        theme = next
        ui.theme = next
        panel?.background = OmbM3Components.sheetSurface(activity, next.colors.surfaceRaised, OmbRadius.SHEET)
        scrim?.setBackgroundColor(next.colors.scrim)
        panel?.elevation = ui.dp(18).toFloat()
        titleView?.setTextColor(next.colors.label)
        backButton?.iconTint = ColorStateList.valueOf(next.colors.label)
        handle?.let { band ->
            ((band as? ViewGroup)?.getChildAt(0)?.background as? GradientDrawable)?.setColor(
                next.withAlpha(next.colors.label, 0.22f),
            )
        }
    }

    // ------------------------------------------------------------------ layout

    private fun renderPage(forward: Boolean, instant: Boolean = false) {
        val host = pageHost ?: return
        val page = pages.lastOrNull() ?: return
        val previous = (0 until host.childCount).map { host.getChildAt(it) }
        host.addView(page.view)
        titleView?.text = page.title
        backButton?.visibility = if (pages.size > 1) View.VISIBLE else View.GONE
        if (instant || !animationsEnabled()) {
            previous.forEach { host.removeView(it) }
            return
        }
        val offset = ui.dp(OmbMotion.PAGE_RISE_DP)
        page.view.alpha = 0f
        page.view.translationY = if (forward) offset.toFloat() else -offset.toFloat()
        page.view.animate()
            .alpha(1f)
            .translationY(0f)
            .setDuration(OmbMotion.PAGE_MS)
            .setInterpolator(OmbMotion.standard())
            .withEndAction { previous.forEach { host.removeView(it) } }
            .start()
    }

    private fun animateIn() {
        val view = overlay ?: return
        val sheet = panel ?: return
        if (!animationsEnabled()) {
            view.alpha = 1f
            return
        }
        val from = sheet.height.coerceAtLeast(1).toFloat()
        sheet.translationY = from
        view.animate().alpha(1f).setDuration(OmbMotion.SHEET_MS).start()
        sheet.animate().translationY(0f)
            .setDuration(OmbMotion.SHEET_MS)
            .setInterpolator(OmbMotion.sheet())
            .start()
    }

    private fun animateDetent(target: OmbSheetDetent) {
        currentDetent = target
        val sheet = panel ?: return
        val dm = activity.resources.displayMetrics
        val targetHeight = detentHeightPx(target, dm.heightPixels)
        if (!animationsEnabled()) {
            sheet.layoutParams = (sheet.layoutParams as FrameLayout.LayoutParams).apply { height = targetHeight }
            sheet.requestLayout()
            return
        }
        val fromHeight = sheet.height
        ValueAnimator.ofInt(fromHeight, targetHeight).apply {
            duration = OmbMotion.SHEET_MS
            addUpdateListener { anim ->
                sheet.layoutParams = (sheet.layoutParams as FrameLayout.LayoutParams).apply {
                    height = anim.animatedValue as Int
                }
                sheet.requestLayout()
            }
            start()
        }
        sheet.animate().translationY(0f)
            .setDuration(OmbMotion.SHEET_MS)
            .setInterpolator(OmbMotion.sheet())
            .start()
    }

    private fun detentHeightPx(detent: OmbSheetDetent, displayHeightPx: Int): Int =
        (displayHeightPx * detent.fraction).toInt().coerceAtLeast(ui.dp(240))

    private fun animationsEnabled(): Boolean = ui.animationsEnabled()

    private fun topRounded(fill: Int, radiusDp: Int): GradientDrawable {
        val radius = ui.dp(radiusDp).toFloat()
        return GradientDrawable().apply {
            cornerRadii = floatArrayOf(radius, radius, radius, radius, 0f, 0f, 0f, 0f)
            setColor(fill)
        }
    }

    // -------------------------------------------------------------------- drag

    private var dragStartRawY = 0f
    private var dragBaseTranslation = 0f

    private fun dragListener(): View.OnTouchListener = View.OnTouchListener { _, event ->
        val sheet = panel ?: return@OnTouchListener false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                dragStartRawY = event.rawY
                dragBaseTranslation = sheet.translationY
                true
            }

            MotionEvent.ACTION_MOVE -> {
                val dy = event.rawY - dragStartRawY
                val expandRoom = if (currentDetent == OmbSheetDetent.HALF) {
                    -(detentHeightPx(OmbSheetDetent.FULL, activity.resources.displayMetrics.heightPixels) - sheet.height).toFloat()
                } else {
                    0f
                }
                sheet.translationY = (dragBaseTranslation + dy)
                    .coerceIn(expandRoom, sheet.height * 0.45f)
                true
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                settleDrag(sheet)
                true
            }

            else -> false
        }
    }

    private fun settleDrag(sheet: LinearLayout) {
        if (config.dismissible && sheet.translationY > sheet.height * 0.16f) {
            close()
            return
        }
        if (currentDetent == OmbSheetDetent.HALF && sheet.translationY < -ui.dp(20)) {
            animateDetent(OmbSheetDetent.FULL)
            return
        }
        sheet.animate().translationY(0f)
            .setDuration(OmbMotion.SHEET_MS)
            .setInterpolator(OmbMotion.sheet())
            .start()
    }
}

/**
 * Entry point for a sheet, mirroring FlClash's `showNestedSheet`:
 *
 *     OmbSheet.show(this, theme, OmbSheetConfig("Choose")) { sheet ->
 *         val column = ... // build with ui rows
 *         column
 *     }
 *
 * The lambda receives the controller so it can [OmbSheetController.pushPage]
 * while the sheet is open.
 */
object OmbSheet {

    fun show(
        activity: Activity,
        theme: OmbTheme,
        config: OmbSheetConfig,
        onDismissed: (() -> Unit)? = null,
        content: (OmbSheetController) -> View,
    ): OmbSheetController {
        val controller = OmbSheetController(activity, theme, config, onDismissed)
        controller.mount(content)
        return controller
    }

    /** The sheet content column every OmbUi sheet uses: 16dp gutters, bottom breathing room. */
    fun page(ui: OmbUi, block: (android.widget.LinearLayout) -> Unit): View {
        val column = LinearLayout(ui.context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(
                ui.dp(OmbSpace.GUTTER),
                ui.dp(OmbSpace.XS),
                ui.dp(OmbSpace.GUTTER),
                ui.dp(OmbSpace.PAGE_BOTTOM),
            )
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        block(column)
        return ScrollViewCompat.wrap(ui, column)
    }

    /** Wraps sheet content in the standard scroll host. */
    object ScrollViewCompat {
        fun wrap(ui: OmbUi, view: View): View = android.widget.ScrollView(ui.context).apply {
            isFillViewport = true
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            addView(view)
        }
    }
}
