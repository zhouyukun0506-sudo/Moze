package com.openmausbot.android

import android.animation.ValueAnimator
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.button.MaterialButton
import com.google.android.material.divider.MaterialDivider
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout

/** One action in the scaffold bar (FlClash's scaffold actions delegate to these). */
class OmbScaffoldAction(
    val iconRes: Int,
    val description: String,
    val onClick: () -> Unit,
)

/**
 * The one page chrome for OmbUi screens — the Android-View port of FlClash's
 * `BaseScaffold`.
 *
 * Every page gets the same 56dp title bar (back + title + at most two actions),
 * the same hairline under it, the same optional under-bar search field, the same
 * edge-to-edge inset handling, and the same 180ms fade + 8dp rise when the
 * content changes. Pages do not build their own top bar.
 *
 * The view fields are public on purpose: existing screens that already own their
 * navigation (SettingsActivity) can adopt the scaffold without rewriting their
 * logic — they keep their `titleView` / `actionButton` references and hand the
 * content to [show]. New screens should use [setTitle] / [setAction] /
 * [setActions] instead.
 *
 * Back is delegated: tapping the back button calls [onBack] when provided, and
 * the system back gesture stays with the activity's OnBackPressedCallback. The
 * scaffold never installs its own back dispatcher, so an activity keeps exactly
 * one page stack.
 */
class OmbScaffoldHost(
    private val activity: ComponentActivity,
    theme: OmbTheme,
    private val onBack: (() -> Unit)? = null,
    private val applyInsets: Boolean = true,
    backDescription: String = "Back",
) {

    var theme: OmbTheme = theme
        private set

    private val ui = OmbUi(activity, theme)

    val root: LinearLayout
    val bar: MaterialToolbar
    private val barRow: LinearLayout
    val backButton: MaterialButton
    val titleView: TextView
    val actionsHost: LinearLayout
    val actionButton: MaterialButton
    val menuButton: MaterialButton
    val hairline: MaterialDivider
    val searchHost: FrameLayout
    val content: FrameLayout
    val scrollHost: FrameLayout
    val overlayHost: FrameLayout

    private var searchContainer: LinearLayout? = null
    private var searchLayout: TextInputLayout? = null
    private var searchField: TextInputEditText? = null
    private var searchVisible = false
    private var searchAnimator: ValueAnimator? = null
    private var leadingView: View? = null

    init {
        root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(theme.colors.surface)
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }

        bar = MaterialToolbar(activity).apply {
            setContentInsetsAbsolute(0, 0)
            setContentInsetsRelative(0, 0)
            setPadding(ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS), 0)
            minimumHeight = ui.dp(56)
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ui.dp(56),
            )
        }
        barRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
        backButton = OmbM3Components.iconButton(
            activity,
            theme,
            R.drawable.ic_chevron_left,
            backDescription,
            tone = OmbButtonTone.TEXT,
            sizeDp = 48,
        ) {
            val handler = onBack
            if (handler != null) handler() else activity.onBackPressedDispatcher.onBackPressed()
        }
        titleView = ui.text("", theme.type.title, theme.colors.label).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.S), 0, ui.dp(OmbSpace.S), 0)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        actionsHost = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        actionButton = barIcon(R.drawable.ic_settings_advanced)
        menuButton = barIcon(R.drawable.ic_more)
        actionButton.visibility = View.GONE
        menuButton.visibility = View.GONE
        actionsHost.addView(actionButton)
        actionsHost.addView(menuButton)
        barRow.addView(backButton)
        barRow.addView(titleView)
        barRow.addView(actionsHost)
        bar.addView(barRow)
        root.addView(bar)

        hairline = OmbM3Components.divider(activity, theme, insetStartDp = 0, insetEndDp = 0)
        root.addView(hairline)

        searchHost = FrameLayout(activity).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0)
            visibility = View.GONE
        }
        root.addView(searchHost)

        content = FrameLayout(activity).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        }
        scrollHost = FrameLayout(activity).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
        content.addView(scrollHost)
        overlayHost = FrameLayout(activity).apply {
            layoutParams = ViewGroup.LayoutParams(ui.dp(1), ui.dp(1))
            alpha = 0f
        }
        content.addView(overlayHost)
        root.addView(content)

        if (applyInsets) {
            ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
                val bars = insets.getInsets(
                    WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
                )
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
                insets
            }
        }
        applyWindowBackground()
        applySystemBars()
    }

    private fun barIcon(iconRes: Int): MaterialButton = OmbM3Components.iconButton(
        activity,
        theme,
        iconRes,
        activity.getString(R.string.shell_more),
        tone = OmbButtonTone.TONAL,
        sizeDp = 48,
    )

    // ------------------------------------------------------------------- chrome

    fun setTitle(title: CharSequence) {
        titleView.text = title
    }

    fun setBackVisible(visible: Boolean) {
        backButton.visibility = if (visible) View.VISIBLE else View.GONE
    }

    /** Optional brand mark ahead of the title. Existing pages keep no leading view. */
    fun setLeading(view: View?) {
        leadingView?.let { barRow.removeView(it) }
        leadingView = view
        if (view != null) {
            actionsHost.setPadding(0, 0, ui.dp(12), 0)
            if (view.layoutParams == null) {
                view.layoutParams = LinearLayout.LayoutParams(ui.dp(40), ui.dp(40))
            }
            barRow.addView(view, 0)
        }
    }

    fun setHairlineVisible(visible: Boolean) {
        hairline.visibility = if (visible) View.VISIBLE else View.GONE
    }

    fun isSearchVisible(): Boolean = searchVisible

    /** Configure the single primary bar action (the legacy Settings toolbar shape). */
    fun setAction(iconRes: Int, description: String, onClick: () -> Unit) {
        actionButton.setIconResource(iconRes)
        actionButton.contentDescription = description
        actionButton.visibility = View.VISIBLE
        actionButton.isEnabled = true
        actionButton.alpha = 1f
        actionButton.iconTint = ColorStateList.valueOf(theme.colors.label)
        actionButton.setOnClickListener { onClick() }
    }

    fun clearAction() {
        actionButton.animate().cancel()
        actionButton.rotation = 0f
        actionButton.visibility = View.GONE
        actionButton.setOnClickListener(null)
    }

    /** Dim the primary action while it is working (used by the AI refresh button). */
    fun setActionBusy(busy: Boolean) {
        if (actionButton.visibility != View.VISIBLE) return
        actionButton.isEnabled = !busy
        actionButton.iconTint = ColorStateList.valueOf(
            if (busy) theme.colors.faint else theme.colors.label,
        )
    }

    /** Install up to two bar actions: primary then overflow-style menu. */
    fun setActions(actions: List<OmbScaffoldAction>) {
        val slots = listOf(actionButton, menuButton)
        slots.forEachIndexed { index, button ->
            val action = actions.getOrNull(index)
            if (action == null) {
                button.visibility = View.GONE
                button.setOnClickListener(null)
            } else {
                button.setIconResource(action.iconRes)
                button.contentDescription = action.description
                button.visibility = View.VISIBLE
                button.isEnabled = true
                button.alpha = 1f
                button.iconTint = ColorStateList.valueOf(theme.colors.label)
                button.setOnClickListener { action.onClick() }
            }
        }
    }

    // ------------------------------------------------------------------ content

    /**
     * Replaces the page content with a 180ms fade + 8dp rise. The outgoing page
     * is only detached after the new one is fully painted, so back/forward never
     * flashes the bare window background. Reduced motion swaps instantly.
     */
    fun show(view: View) {
        val previous = (0 until scrollHost.childCount).map { scrollHost.getChildAt(it) }
        scrollHost.addView(view)
        if (!ui.animationsEnabled()) {
            previous.forEach { scrollHost.removeView(it) }
            return
        }
        view.alpha = 0f
        view.translationY = ui.dp(OmbMotion.PAGE_RISE_DP).toFloat()
        view.animate()
            .alpha(1f)
            .translationY(0f)
            .setDuration(OmbMotion.PAGE_MS)
            .setInterpolator(OmbMotion.standard())
            .withEndAction { previous.forEach { scrollHost.removeView(it) } }
            .start()
    }

    // ------------------------------------------------------------------- search

    /**
     * Shows the under-bar search field (FlClash's morphing search bar).
     *
     * The bar sits between the title hairline and the content, grows from 0 to
     * 56dp with the sheet motion and fades in; while it is open the screen title
     * dims so the eye moves to the query. [onQuery] fires on every keystroke;
     * the page owns the filtering. [hideSearch] reverses the animation.
     */
    fun setSearch(hint: CharSequence, onQuery: (String) -> Unit, autoFocus: Boolean = false) {
        val container = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.GUTTER), 0, ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.S))
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
        val input = OmbM3Components.textField(
            context = activity,
            theme = theme,
            label = hint,
            startIconRes = R.drawable.ic_settings_search,
            clearable = true,
            onChanged = { value -> onQuery(value) },
        )
        // The container holds the TextInputLayout, not its EditText: adding the
        // edit text directly throws "The specified child already has a parent"
        // the first time the search bar opens.
        input.layout.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        searchLayout = input.layout
        searchField = input.editText
        val field = input.editText
        searchContainer = container
        container.addView(input.layout)
        searchHost.removeAllViews()
        searchHost.addView(container)
        searchVisible = true
        animateSearch(open = true)
        if (autoFocus) {
            field.requestFocus()
            field.post {
                try {
                    val imm = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE)
                        as? android.view.inputmethod.InputMethodManager
                    imm?.showSoftInput(field, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
                } catch (_: Throwable) {
                }
            }
        }
    }

    /** Text currently in the search field (empty when the field is closed). */
    fun searchQuery(): String = searchField?.text?.toString().orEmpty()

    fun setSearchQuery(value: String) {
        searchField?.setText(value)
        searchField?.setSelection(value.length)
    }

    fun hideSearch() {
        if (!searchVisible) return
        searchVisible = false
        searchField?.let { field ->
            try {
                val imm = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE)
                    as? android.view.inputmethod.InputMethodManager
                imm?.hideSoftInputFromWindow(field.windowToken, 0)
            } catch (_: Throwable) {
            }
        }
        animateSearch(open = false)
    }

    private fun animateSearch(open: Boolean) {
        searchAnimator?.cancel()
        val from = searchHost.layoutParams.height.coerceAtLeast(0)
        val to = if (open) ui.dp(72) else 0
        if (open) searchHost.visibility = View.VISIBLE
        val openingAlphaFrom = if (open) 0f else 1f
        val openingAlphaTo = if (open) 1f else 0f
        if (!ui.animationsEnabled()) {
            searchHost.layoutParams = (searchHost.layoutParams as LinearLayout.LayoutParams).apply { height = to }
            searchHost.alpha = openingAlphaTo
            if (!open) searchHost.visibility = View.GONE
            titleView.alpha = if (open) 0.6f else 1f
            return
        }
        searchHost.layoutParams = (searchHost.layoutParams as LinearLayout.LayoutParams).apply { height = from }
        searchHost.requestLayout()
        val animator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OmbMotion.SHEET_MS
            addUpdateListener { anim ->
                val fraction = anim.animatedValue as Float
                val height = (from + (to - from) * fraction).toInt()
                searchHost.layoutParams = (searchHost.layoutParams as LinearLayout.LayoutParams).apply {
                    this.height = height
                }
                searchHost.requestLayout()
                searchHost.alpha = openingAlphaFrom + (openingAlphaTo - openingAlphaFrom) * fraction
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (!open) searchHost.visibility = View.GONE
                }
            })
            start()
        }
        searchAnimator = animator
        titleView.animate().alpha(if (open) 0.6f else 1f)
            .setDuration(OmbMotion.SHEET_MS).start()
    }

    // ------------------------------------------------------------------- theming

    /** Swaps every token in the chrome; content is rebuilt by the page owner. */
    fun retheme(next: OmbTheme) {
        theme = next
        ui.theme = next
        root.setBackgroundColor(next.colors.surface)
        titleView.setTextColor(next.colors.label)
        backButton.iconTint = ColorStateList.valueOf(next.colors.label)
        actionButton.iconTint = ColorStateList.valueOf(next.colors.label)
        menuButton.iconTint = ColorStateList.valueOf(next.colors.label)
        hairline.dividerColor = next.colors.divider
        searchField?.let { field ->
            field.setTextColor(next.colors.label)
            field.setHintTextColor(next.colors.faint)
        }
        searchLayout?.let { layout ->
            layout.boxBackgroundColor = next.colors.surfaceInset
            layout.defaultHintTextColor = ColorStateList.valueOf(next.colors.accentText)
            layout.setBoxStrokeColorStateList(
                ColorStateList(
                    arrayOf(
                        intArrayOf(android.R.attr.state_focused),
                        intArrayOf(android.R.attr.state_enabled),
                        intArrayOf(-android.R.attr.state_enabled),
                    ),
                    intArrayOf(next.colors.accent, next.colors.hairline, next.withAlpha(next.colors.label, 0.12f)),
                ),
            )
            layout.setStartIconTintList(ColorStateList.valueOf(next.colors.faint))
            layout.setEndIconTintList(ColorStateList.valueOf(next.colors.sublabel))
        }
        applyWindowBackground()
        applySystemBars()
    }

    /** Keeps the window behind the first frame on the token background (no flash). */
    fun applyWindowBackground() {
        try {
            activity.window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(theme.colors.surface))
        } catch (_: Throwable) {
        }
    }

    /** Dark-or-light system bar icons to match the palette. */
    fun applySystemBars() {
        try {
            val controller = WindowInsetsControllerCompat(activity.window, root)
            controller.isAppearanceLightStatusBars = !theme.dark
            controller.isAppearanceLightNavigationBars = !theme.dark
            activity.window.navigationBarColor = Color.TRANSPARENT
        } catch (_: Throwable) {
        }
    }
}

/**
 * The grouped page body of an OmbUi screen (FlClash's settings-style list):
 * 16dp gutters, optional uppercase section labels, one card per group, hairline
 * separators between rows, captions under cards, all in a scroll view.
 *
 *     val page = OmbScaffold.page(ui) {
 *         section("Account") { ui.navigationRow(...); ui.toggleRow(...) }
 *         caption("Signed in on this device")
 *     }
 *     scaffold.show(page)
 */
object OmbScaffold {

    data class LayoutRow(val id: String, val title: String, val visible: Boolean)
    data class LayoutSection(val id: String, val title: String, val view: View)

    /** Active native settings page layout, installed by SettingsActivity before rendering. */
    var activeLayoutPage: String? = null
        private set
    private var activeLayoutRows: List<LayoutRow> = emptyList()
    val activeLayoutSections = mutableListOf<LayoutSection>()

    fun beginLayout(pageId: String, rows: List<LayoutRow>) {
        activeLayoutPage = pageId
        activeLayoutRows = rows
        activeLayoutSections.clear()
    }

    fun endLayout() {
        activeLayoutPage = null
        activeLayoutRows = emptyList()
    }

    class PageBuilder internal constructor(private val ui: OmbUi) {
        private val context = ui.context
        private val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(
                ui.dp(OmbSpace.GUTTER),
                ui.dp(OmbSpace.S),
                ui.dp(OmbSpace.GUTTER),
                ui.dp(OmbSpace.PAGE_BOTTOM),
            )
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        private var hasContent = false
        private var sectionIndex = 0

        /**
         * One grouped card. [label] draws the uppercase section label above it;
         * an unlabelled first section starts at the very top of the page.
         */
        fun section(label: String?, vararg rows: View): PageBuilder = section(label, rows.toList())

        fun section(label: String?, rows: List<View>): PageBuilder {
            if (rows.isEmpty()) return this
            val layoutId = "section-${sectionIndex++}"
            val pageId = activeLayoutPage
            val saved = activeLayoutRows.firstOrNull { it.id == layoutId }
            if (!label.isNullOrBlank()) {
                // The wrapper preserves the existing label/card sequence while
                // giving SettingsActivity one safe, addressable layout unit.
            }
            val card = ui.card(if (hasContent && label.isNullOrBlank()) OmbSpace.L else 0)
            rows.forEachIndexed { index, row ->
                if (index > 0) card.addView(ui.rowDivider())
                card.addView(row)
            }
            val section = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                tag = if (pageId == null) null else "moze-layout:$pageId:$layoutId"
                if (!label.isNullOrBlank()) addView(ui.sectionLabel(label, firstSection = !hasContent))
                addView(card)
                if (saved?.visible == false) visibility = View.GONE
            }
            column.addView(section)
            if (pageId != null) {
                OmbScaffold.activeLayoutSections.add(
                    LayoutSection(layoutId, label ?: "Section ${sectionIndex}", section),
                )
            }
            hasContent = true
            return this
        }

        /** A card built by hand (swatches, grids, hero blocks). */
        fun card(gapTopDp: Int = if (hasContent) OmbSpace.L else 0, block: (LinearLayout) -> Unit): PageBuilder {
            val card = ui.card(gapTopDp)
            block(card.body)
            column.addView(card)
            hasContent = true
            return this
        }

        fun caption(text: CharSequence): PageBuilder {
            column.addView(ui.caption(text))
            return this
        }

        fun spacer(heightDp: Int): PageBuilder {
            column.addView(ui.spacer(heightDp))
            return this
        }

        fun raw(view: View): PageBuilder {
            column.addView(view)
            hasContent = true
            return this
        }

        fun build(): View {
            val pageId = activeLayoutPage
            if (pageId != null && OmbScaffold.activeLayoutSections.isNotEmpty()) {
                val sections = OmbScaffold.activeLayoutSections
                    .filter { it.view.parent === column }
                    .let { current ->
                        val order = activeLayoutRows.mapIndexed { index, row -> row.id to index }.toMap()
                        current.sortedBy { order[it.id] ?: Int.MAX_VALUE }
                    }
                val slots = (0 until column.childCount).filter { index ->
                    column.getChildAt(index).tag?.toString()?.startsWith("moze-layout:$pageId:") == true
                }
                val original = (0 until column.childCount).map { column.getChildAt(it) }
                column.removeAllViews()
                var sectionIndex = 0
                original.forEach { child ->
                    val isSection = child.tag?.toString()?.startsWith("moze-layout:$pageId:") == true
                    if (isSection) {
                        if (sectionIndex < sections.size) column.addView(sections[sectionIndex++].view)
                    } else {
                        column.addView(child)
                    }
                }
                // Keep the number of section slots when a stale config omits rows.
                while (sectionIndex < sections.size) column.addView(sections[sectionIndex++].view)
            }
            for (section in OmbScaffold.activeLayoutSections) {
                if (activeLayoutRows.none { it.id == section.id }) {
                    activeLayoutRows = activeLayoutRows + LayoutRow(section.id, section.title, true)
                }
            }
            return ScrollView(context).apply {
            isFillViewport = true
            setBackgroundColor(ui.theme.colors.surface)
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            addView(column)
        }
        }
    }

    /** Builds one page body; the caller hands it to [OmbScaffoldHost.show]. */
    fun page(ui: OmbUi, block: PageBuilder.() -> Unit): View =
        PageBuilder(ui).apply(block).build()
}
