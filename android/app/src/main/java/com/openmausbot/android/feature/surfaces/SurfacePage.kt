package com.openmausbot.android.feature.surfaces

import android.net.Uri
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import androidx.annotation.StringRes
import com.openmausbot.android.OmbScaffoldAction
import com.openmausbot.android.OmbScaffoldHost
import com.openmausbot.android.OmbSheet
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbSheetDetent
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.R
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * What a surface page may ask its hosting activity to do.
 *
 * The page contract itself (`OmbPage`/`OmbPageHost`) is owned by `core/nav` and
 * is deliberately not edited by this wave, so the activity exposes this small
 * typed seam next to it. A page casts `host.activity` to [SurfaceHost]; the cast
 * is checked and a missing host simply disables navigation instead of crashing.
 */
interface SurfaceHost {
    /** Pushes another surface page on top of the current one. */
    fun openSurface(surfaceId: String)

    /** Opens a conversation: native chat when the flag is on, the WebView otherwise. */
    fun openThread(botId: String?, threadId: String?, groupId: String? = null)

    /** Opens a web-only surface (the Automations page today) in the live WebView. */
    fun openWebSurface(surface: String)

    /** Opens the full web app. */
    fun openWebApp()

    /** Shares one file through the FileProvider sheet. */
    fun shareFile(entry: SurfacesApi.FileEntry)

    /** Opens the system document picker and returns the chosen content URIs. */
    fun pickFiles(onPicked: (List<Uri>) -> Unit)

    fun toast(text: CharSequence)
}

internal val OmbPageHost.surfaceHost: SurfaceHost?
    get() = activity as? SurfaceHost

/**
 * Shared plumbing for the seven surface pages.
 *
 * Every page builds exactly one [OmbScaffoldHost], hands its body to it and
 * owns no back dispatcher: the back arrow and the system back gesture both go
 * through the hosting activity's single `OnBackPressedCallback` (sheets first,
 * then the page stack, then finishing to Home). A page owns one coroutine scope
 * for the views it built; [onDestroy] cancels it.
 */
abstract class SurfacePage : OmbPage() {

    protected var scaffold: OmbScaffoldHost? = null
        private set

    protected var scope: CoroutineScope? = null
        private set

    protected fun startScope(): CoroutineScope {
        val existing = scope
        if (existing != null) return existing
        val created = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        scope = created
        return created
    }

    protected fun launchUi(block: suspend CoroutineScope.() -> Unit): Job? =
        scope?.launch(block = block)

    /**
     * Runs an action on the page's view scope. Sheets use this so a request
     * started from a sheet is cancelled with the page that owns the sheet.
     */
    fun runAction(block: suspend CoroutineScope.() -> Unit): Job? = scope?.launch(block = block)

    protected fun buildScaffold(
        host: OmbPageHost,
        title: CharSequence,
        actions: List<OmbScaffoldAction>,
    ): OmbScaffoldHost {
        val shell = OmbScaffoldHost(host.activity, host.theme)
        shell.setTitle(title)
        shell.setActions(actions)
        shell.setBackVisible(host.navigator.canGoBack)
        scaffold = shell
        return shell
    }

    protected fun show(view: View) {
        scaffold?.show(view)
    }

    private val trackedSheets = ArrayList<OmbSheetController>()

    /** Keeps a reference to a sheet this page opened (released when the page dies). */
    fun trackSheet(controller: OmbSheetController?) {
        if (controller != null) trackedSheets.add(controller)
    }

    protected fun str(host: OmbPageHost, @StringRes id: Int): String = host.activity.getString(id)

    protected fun str(host: OmbPageHost, @StringRes id: Int, vararg args: Any): String =
        host.activity.getString(id, *args)

    protected fun widgets(host: OmbPageHost): SurfacesWidgets = SurfacesWidgets(host.ui)

    /**
     * A single-choice row that opens its option sheet through [OmbPageHost].
     *
     * The design system's own `OmbUi.selectRow` shows a sheet directly, which
     * the hosting activity cannot track; going through the host keeps the one
     * back dispatcher authoritative (back closes this sheet before the page
     * stack moves).
     */
    protected fun pickerRow(
        host: OmbPageHost,
        title: CharSequence,
        subtitle: CharSequence? = null,
        leading: View? = null,
        options: List<String>,
        selected: Int,
        onSelect: (Int) -> Unit,
    ): View {
        val ui = host.ui
        var index = selected.coerceIn(0, (options.size - 1).coerceAtLeast(0))
        val valueView = ui.text(
            options.getOrElse(index) { "" },
            ui.theme.type.footnote,
            ui.theme.colors.sublabel,
        )
        val trailing = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(valueView)
            addView(ui.chevron().apply {
                layoutParams = (layoutParams as LinearLayout.LayoutParams).apply {
                    marginStart = ui.dp(OmbSpace.S)
                }
            })
        }
        return ui.baseRow(
            title = title,
            subtitle = subtitle,
            leading = leading,
            trailing = trailing,
            onClick = {
                host.openSheet(OmbSheetConfig(title.toString(), OmbSheetDetent.FULL)) { sheet ->
                    OmbSheet.page(ui) { column ->
                        val card = ui.card(0)
                        options.forEachIndexed { optionIndex, option ->
                            if (optionIndex > 0) card.addView(ui.rowDivider())
                            card.addView(
                                ui.baseRow(
                                    title = option,
                                    subtitle = null,
                                    trailing = if (optionIndex == index) {
                                        ui.icon(R.drawable.ic_check, ui.theme.colors.accentText, 18)
                                    } else {
                                        null
                                    },
                                    onClick = {
                                        index = optionIndex
                                        valueView.text = option
                                        sheet.close()
                                        onSelect(optionIndex)
                                    },
                                ),
                            )
                        }
                        column.addView(card)
                        column.addView(ui.caption(host.activity.getString(R.string.surfaces_picker_note)))
                    }
                }
            },
        )
    }

    /**
     * The bar every list page shows: refresh, then the "screens" menu that opens
     * the other surfaces and the appearance sheet (one navigation entry, no
     * second drawer).
     */
    protected fun standardActions(host: OmbPageHost, onRefresh: () -> Unit): List<OmbScaffoldAction> = listOf(
        OmbScaffoldAction(R.drawable.ic_settings_refresh, str(host, R.string.surfaces_refresh)) { onRefresh() },
        OmbScaffoldAction(R.drawable.ic_workspace_grid, str(host, R.string.surfaces_screens_action)) {
            ScreensMenuSheet(this).show(host)
        },
    )

    /** The screens-menu action alone, for editor pages that must not refresh. */
    protected fun menuAction(host: OmbPageHost): OmbScaffoldAction =
        OmbScaffoldAction(R.drawable.ic_workspace_grid, str(host, R.string.surfaces_screens_action)) {
            ScreensMenuSheet(this).show(host)
        }

    /** Refresh action only, for pages that already show their own create/menu action. */
    protected fun refreshAction(host: OmbPageHost, onRefresh: () -> Unit): OmbScaffoldAction =
        OmbScaffoldAction(R.drawable.ic_settings_refresh, str(host, R.string.surfaces_refresh)) { onRefresh() }

    override fun onDestroy() {
        scope?.cancel()
        scope = null
        scaffold = null
        trackedSheets.clear()
    }
}

/** A page that observes one or more flows and re-renders when their value changes. */
abstract class StatefulSurfacePage : SurfacePage() {

    private var lastSignature: Any? = null
    protected var savedScrollY: Int = 0
    private var resetScrollOnNextRender = false
    private var pendingScrollRestore = false

    protected fun captureScrollY() {
        if (pendingScrollRestore) return
        val host = scaffold?.scrollHost ?: return
        for (i in host.childCount - 1 downTo 0) {
            val sv = host.getChildAt(i) as? android.widget.ScrollView
            if (sv != null && sv.height > 0) {
                savedScrollY = sv.scrollY
                return
            }
        }
    }

    protected fun resetScroll() {
        savedScrollY = 0
        pendingScrollRestore = false
        resetScrollOnNextRender = true
    }

    override fun onHidden() {
        captureScrollY()
        super.onHidden()
    }

    /**
     * Renders the page body once per distinct [signature]. Flows emit on every
     * store change; comparing the snapshot here keeps a repaint from happening
     * when nothing the page shows has changed (and keeps scroll/focus stable).
     */
    protected fun renderIfChanged(host: OmbPageHost, signature: Any?, build: () -> View) {
        if (signature == lastSignature) return
        if (resetScrollOnNextRender) {
            savedScrollY = 0
            pendingScrollRestore = false
            resetScrollOnNextRender = false
        } else {
            captureScrollY()
        }
        lastSignature = signature
        val built = build()
        show(built)
        val targetY = savedScrollY
        if (targetY > 0 && built is android.widget.ScrollView) {
            pendingScrollRestore = true
            val vto = built.viewTreeObserver
            vto.addOnGlobalLayoutListener(object : android.view.ViewTreeObserver.OnGlobalLayoutListener {
                override fun onGlobalLayout() {
                    if (built.viewTreeObserver.isAlive) {
                        built.viewTreeObserver.removeOnGlobalLayoutListener(this)
                    }
                    built.scrollTo(0, targetY)
                    pendingScrollRestore = false
                }
            })
        }
    }

    /** Forces the next [renderIfChanged] to repaint even with an equal signature. */
    protected fun invalidateRender() {
        lastSignature = null
    }

    override fun onDestroy() {
        captureScrollY()
        // A rebuild (live theme switch) reuses this page instance: the old view
        // is gone with its scaffold, so the signature must not suppress the
        // first paint into the new scaffold.
        lastSignature = null
        super.onDestroy()
    }
}

/** Convenience for a sheet controller that the page may want to close later. */
typealias SurfaceSheet = OmbSheetController
