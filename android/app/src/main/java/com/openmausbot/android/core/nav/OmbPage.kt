package com.openmausbot.android.core.nav

import android.content.res.Configuration
import android.view.View
import androidx.activity.ComponentActivity
import androidx.annotation.StringRes
import com.openmausbot.android.OmbScaffoldAction
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbTheme
import com.openmausbot.android.OmbUi

/**
 * What a page can reach through its host: the activity, the one page stack, the
 * design-system factory and the sheet host. Pages get this in [OmbPage.createView]
 * and never hold the activity themselves, so a page can be rebuilt on a theme
 * change without leaking the old activity.
 */
interface OmbPageHost {
    val activity: ComponentActivity
    val navigator: OmbNavigator

    /** The design-system component factory, bound to [theme]. */
    val ui: OmbUi

    /** The current OmbUi palette; pages pass it to their scaffold. */
    val theme: OmbTheme

    /** Shows a bottom sheet over the page; back closes it before anything else. */
    fun openSheet(config: OmbSheetConfig, content: (OmbSheetController) -> View): OmbSheetController

    /**
     * Re-resolves the appearance from storage, swaps the design tokens and
     * rebuilds every page in place. The appearance sheet calls this after a
     * choice so the change is visible on the page behind it immediately.
     */
    fun onAppearanceChanged()

    fun toast(message: CharSequence)
}

/** `context.getString` analogue for pages. */
fun OmbPageHost.str(@StringRes id: Int): String = activity.getString(id)

/**
 * One native page in the shell's stack.
 *
 * This is the FlClash page contract: a page declares its identity and title,
 * builds its content once, and the shell owns navigation, animation and back.
 * A page does not know which page opened it and does not manage an activity —
 * which is what makes every feature module a drop-in.
 *
 * Lifecycle, in stack order:
 *   createView  once, when pushed
 *   onShown     when it becomes the top page (initial push included)
 *   onHidden    when another page is pushed above it
 *   onDestroy   after it is popped (its view is detached)
 */
abstract class OmbPage {

    /** Stable identifier; also used as the single-instance key for sheets. */
    abstract val id: String

    /** Top-bar title. `null` for pages that draw their own brand title. */
    open val title: CharSequence? get() = null

    /** Root pages hide the back arrow; every pushed page shows it. */
    open val showBack: Boolean get() = true

    /** Bar actions, at most two (primary then overflow). */
    open val actions: List<OmbScaffoldAction> get() = emptyList()

    /** Builds the page view; called exactly once per push. */
    abstract fun createView(host: OmbPageHost): View

    open fun onShown(host: OmbPageHost) = Unit

    open fun onHidden() = Unit

    /** The page's view is gone; cancel timers/collectors here. */
    open fun onDestroy() = Unit

    /**
     * Page-local back handling (for example "close this page's own sheet").
     * Return true to consume the event; the navigator then does nothing.
     */
    open fun onBack(host: OmbPageHost): Boolean = false
}

/**
 * The breakpoints FlClash uses to choose mobile vs wide layouts.
 *
 * The shell is a phone-first UI, so pages default to the single-column mobile
 * layout; widening the window (foldable, tablet, free-window) switches to the
 * two-column variant where a page offers one. Keeping the decision in one
 * object means every page agrees on where the boundary is.
 */
object OmbBreakpoints {

    /** FlClash's mobile cut-off: below this the layout is a single column. */
    const val MOBILE_MAX_WIDTH_DP = 600

    /** Content never stretches wider than this on a large screen. */
    const val CONTENT_MAX_WIDTH_DP = 720

    fun widthDp(activity: ComponentActivity): Int =
        activity.resources.configuration.screenWidthDp

    fun isMobileView(activity: ComponentActivity): Boolean =
        widthDp(activity) < MOBILE_MAX_WIDTH_DP

    fun isLandscape(activity: ComponentActivity): Boolean =
        activity.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    /** True when the window is wide enough for a side-by-side layout. */
    fun isWide(activity: ComponentActivity): Boolean = !isMobileView(activity)
}
