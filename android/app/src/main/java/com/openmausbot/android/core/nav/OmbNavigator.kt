package com.openmausbot.android.core.nav

import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.core.view.ViewCompat
import com.openmausbot.android.OmbMotion

/**
 * The shell's page stack — the Android-View port of FlClash's `Navigator`.
 *
 * One [FrameLayout] hosts one view per page. Only the top page receives input;
 * the pages beneath stay attached so popping is a pure animation (no rebuild,
 * no reload, no scroll-position loss).
 *
 * Transitions are the shared motion spec from [OmbMotion]:
 *   push  180ms fade in + 8dp rise (decelerate) over the page beneath
 *   pop   180ms fade out + 8dp fall, revealing the page beneath untouched
 *
 * There is deliberately no slide-in-from-the-side: FlClash's mobile pages fade
 * and rise, and the sheet layer owns the "slide" gesture.
 *
 * Back is not handled here; [AppShellActivity] owns the single
 * OnBackPressedCallback and calls [handleBack], so there is exactly one back
 * dispatcher in the activity and predictive back keeps working.
 */
class OmbNavigator(private val container: FrameLayout) {

    private class Entry(val page: OmbPage, var view: View)

    private val entries = ArrayList<Entry>()

    /** Fired after every stack change; the activity refreshes its back state. */
    var onStackChanged: (() -> Unit)? = null

    val depth: Int get() = entries.size

    val canGoBack: Boolean get() = entries.size > 1

    val currentPage: OmbPage? get() = entries.lastOrNull()?.page

    val currentView: View? get() = entries.lastOrNull()?.view

    /** Installs the root page; replaces whatever was there (used on first show). */
    fun setRoot(page: OmbPage, host: OmbPageHost) {
        entries.forEach { entry ->
            container.removeView(entry.view)
            entry.page.onDestroy()
        }
        entries.clear()
        add(page, host, animate = false)
        page.onShown(host)
        onStackChanged?.invoke()
    }

    /** Pushes [page] above the current one. */
    fun push(page: OmbPage, host: OmbPageHost) {
        val previous = entries.lastOrNull()
        previous?.page?.onHidden()
        previous?.view?.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        add(page, host, animate = true)
        page.onShown(host)
        onStackChanged?.invoke()
    }

    /** Pops the top page; returns false at the root (the activity then exits). */
    fun pop(host: OmbPageHost): Boolean {
        if (entries.size <= 1) return false
        val top = entries.removeAt(entries.lastIndex)
        top.page.onDestroy()
        animateOut(top.view) { container.removeView(top.view) }
        val previous = entries.lastOrNull() ?: return true
        previous.view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
        previous.page.onShown(host)
        onStackChanged?.invoke()
        return true
    }

    /** Rebuilds every page's view for a theme swap, preserving stack order. */
    fun rebuild(host: OmbPageHost) {
        val pages = entries.map { it.page }
        entries.forEach { entry ->
            container.removeView(entry.view)
            entry.page.onDestroy()
        }
        entries.clear()
        pages.forEachIndexed { index, page ->
            add(page, host, animate = false)
            if (index == pages.lastIndex) {
                entries.lastOrNull()?.view?.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
                page.onShown(host)
            } else {
                entries.lastOrNull()?.view?.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        onStackChanged?.invoke()
    }

    /**
     * Handles a back press at the page level: page-local first, then stack pop.
     * Returns false only when the root page is showing.
     */
    fun handleBack(host: OmbPageHost): Boolean {
        val page = entries.lastOrNull()?.page
        if (page != null && page.onBack(host)) return true
        return pop(host)
    }

    /** Detaches every page and releases their resources (activity teardown). */
    fun dispose() {
        entries.forEach { entry ->
            entry.view.animate().cancel()
            container.removeView(entry.view)
            entry.page.onDestroy()
        }
        entries.clear()
        onStackChanged = null
    }

    // ------------------------------------------------------------------ internals

    private fun add(page: OmbPage, host: OmbPageHost, animate: Boolean) {
        val view = page.createView(host)
        view.layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        container.addView(view)
        entries.add(Entry(page, view))
        // A view added after the first window traversal does not receive the
        // window insets again on its own: without this request the second page's
        // OmbScaffoldHost would draw under the status bar (the root page gets its
        // insets from setContentView's first dispatch).
        ViewCompat.requestApplyInsets(view)
        if (animate) animateIn(view) else view.alpha = 1f
    }

    private fun animateIn(view: View) {
        val rise = (OmbMotion.PAGE_RISE_DP * view.resources.displayMetrics.density).toInt()
        view.alpha = 0f
        view.translationY = rise.toFloat()
        view.animate()
            .alpha(1f)
            .translationY(0f)
            .setDuration(OmbMotion.PAGE_MS)
            .setInterpolator(OmbMotion.standard())
            .start()
    }

    private fun animateOut(view: View, onDone: () -> Unit) {
        val rise = (OmbMotion.PAGE_RISE_DP * view.resources.displayMetrics.density).toInt()
        view.animate().cancel()
        view.animate()
            .alpha(0f)
            .translationY(rise.toFloat())
            .setDuration(OmbMotion.PAGE_MS)
            .setInterpolator(OmbMotion.standard())
            .withEndAction(onDone)
            .start()
    }
}
