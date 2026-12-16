package com.openmausbot.android

import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.util.Log
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The free-window workspace ("全景虚拟屏" / panoramic free windows).
 *
 * ## Architecture
 *
 * A single-activity app cannot start a second copy of its chat: the WebView,
 * the loopback session and the back system all belong to MainActivity. The
 * workspace is therefore an in-activity overlay on the existing root view:
 *
 *  - [WorkspaceCanvasView] is a pannable world larger than the screen that
 *    holds up to four [WorkspacePanelView]s as ordinary child views;
 *  - the **chat window is the app's live WebView**, reparented into a panel
 *    (the same trick [WebBackWindows] already uses for native thread windows),
 *    so entering the workspace never reloads or re-authenticates the page;
 *  - **Settings / Inbox / Files** are native panel bodies built from the same
 *    tokens and data layer as the dedicated native screens. Those screens are
 *    Activities whose page builders take the concrete Activity type and own a
 *    back stack and a web-prefs host, so embedding them as views would be a
 *    refactor of files this feature must not touch; the workspace ships the
 *    live parts of each surface in a window plus a one-tap route to the full
 *    screen. The **Browser** window is a real safe-scheme WebView (the full
 *    BrowserActivity stays a separate window for the agent-controlled browser).
 *
 * Entering is exposed two ways: a row injected into the web app's avatar menu
 * (document-start, the same hook the native screens use) plus `window.OmbWorkspace`,
 * and on large screens (>= 900dp) a native floating trigger. Large screens
 * also open once into a default 1-main + side arrangement.
 *
 * ## Geometry and persistence
 *
 * All window rectangles live in canvas/world pixels. Layouts are persisted in
 * viewport fractions (see [WorkspaceLayoutStore]) so the same save restores on
 * a phone, on a tablet and after a fold/unfold. Back: a focused non-chat window
 * is closed first, then leaving the canvas returns to the live app; the close
 * never shows a duplicated snapshot because the WebView is moved back under the
 * overlay before the fade-out starts.
 */
internal class WorkspaceController(
    private val activity: MainActivity,
    private val root: FrameLayout,
) : WorkspaceCanvasView.Listener, WorkspacePanelActions {

    companion object {
        private const val TAG = "OMB-Workspace"
        private const val PREF_LARGE = "workspace_auto_opened_large"
        private const val UI_PREFS = "omb_ui"
        private const val PREF_DARK = "settings_native_dark"
        private const val MAX_LABEL = 40

        /** OPPO's tablet/foldable breakpoint for the default split-screen workspace. */
        const val LARGE_SCREEN_DP = 900
    }

    override val ui = SettingsUi(activity)
    override var theme: SettingsTheme = SettingsTheme.forMode(cachedDark())
        private set

    private val layoutStore = WorkspaceLayoutStore(activity)
    private val main = Handler(Looper.getMainLooper())

    private var overlay: FrameLayout? = null
    private var canvas: WorkspaceCanvasView? = null
    private var toolbar: LinearLayout? = null
    private var toolbarToggle: ImageView? = null
    private var toolbarCount: TextView? = null
    private var trigger: View? = null
    private var sheet: View? = null
    private val contents = LinkedHashMap<String, WorkspacePanelContent>()
    private var backCallback: OnBackPressedCallback? = null

    private var open = false
    private var pendingOpen = false
    private var autoOpenChecked = false
    private var savedBackAvailable = false
    private var webParent: ViewGroup? = null
    private var webIndex = 0
    private var webParams: ViewGroup.LayoutParams? = null
    private var webAttached = false
    private var saveScheduled = false

    val isOpen: Boolean get() = open

    // ------------------------------------------------------------- lifecycle

    fun install() {
        applyThemeToEverything()
        root.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            val changed = right - left != oldRight - oldLeft || bottom - top != oldBottom - oldTop
            if (!changed) return@addOnLayoutChangeListener
            val current = canvas
            if (open && current != null) current.onViewportChanged()
            refreshTrigger()
        }
        root.post { refreshTrigger() }
    }

    /** Called by MainActivity once the app page has finished loading. */
    fun onAppPageReady() {
        if (pendingOpen) {
            pendingOpen = false
            openWorkspace()
            return
        }
        maybeAutoOpenOnLargeScreen()
    }

    /** Opens from the avatar-menu row, the trigger or an explicit intent. */
    fun requestOpen() {
        if (open) return
        pendingOpen = true
        if (activity.isWorkspaceLoaded()) {
            pendingOpen = false
            openWorkspace()
        }
    }

    fun requestClose() {
        if (open) closeWorkspace()
    }

    /** The window must not be taller than the visible app root. */
    fun onConfigurationChanged() {
        val current = canvas ?: return
        current.onViewportChanged()
        if (open) {
            current.post {
                if (open) current.onViewportChanged()
            }
        }
    }

    fun dispose() {
        if (open) {
            closeWorkspace(animated = false)
        }
        root.removeView(sheet)
        sheet = null
        root.removeView(trigger)
        trigger = null
        main.removeCallbacksAndMessages(null)
    }

    // ------------------------------------------------------------ open/close

    private fun openWorkspace() {
        if (open || activity.isFinishing || activity.isDestroyed) return
        if (!activity.isWorkspaceLoaded()) {
            pendingOpen = true
            return
        }
        val host = activity.workspaceForegroundActivity()
        if (host !== activity) {
            toast(activity.getString(R.string.workspace_return_to_main))
            return
        }
        open = true
        Log.i(TAG, "open workspace (large=${isLargeScreen()})")
        savedBackAvailable = activity.lastInAppBackAvailable()
        activity.setInAppBackAvailable(false)
        hideTrigger()
        buildOverlay()
        backCallback = object : NativePredictivePreview({
            val current = canvas
            val focused = current?.focused()
            when {
                sheet != null -> (sheet as? ViewGroup)?.getChildAt(0)?.let { NativeBackLayer(it) }
                focused != null && focused.panelId != WorkspacePanels.CHAT && current.panels().size > 1 ->
                    NativeBackLayer(focused)
                // The live WebView is reparented only by closeWorkspace().
                // Never move or snapshot it merely to preview an exit.
                else -> null
            }
        }) {
            override fun commitBack() {
                onBackPressed()
            }
        }.also { activity.onBackPressedDispatcher.addCallback(activity, it) }
        val view = overlay ?: return
        view.post {
            if (!open) return@post
            val stored = layoutStore.auto()
            applyStoredLayout(stored ?: defaultLayout())
            animateOverlayIn(view)
            scheduleAutoSave()
        }
        try {
            activity.workspaceWebView().evaluateJavascript("window.__ombWorkspaceOpen=true;", null)
        } catch (_: Throwable) {
        }
    }

    private fun closeWorkspace(animated: Boolean = true) {
        if (!open) return
        open = false
        Log.i(TAG, "close workspace (animated=$animated, webParent=${activity.workspaceWebView().parent})")
        saveAutoLayout()
        // Move the live app back under the overlay *before* fading it out so the
        // reveal never shows a blank/desktop snapshot (the duplicated-frame
        // complaint the back work is fixing).
        detachChatWebView()
        contents.values.forEach { runCatching { it.detach() } }
        contents.clear()
        val closing = overlay
        closing?.let { tree ->
            // Belt and braces: a panel animation or a rebuilt content view must
            // never leave the live WebView inside the tree that is about to go.
            findWebView(tree)?.let { stranded -> restoreWebViewToRoot(stranded) }
        }
        overlay = null
        toolbar = null
        toolbarToggle = null
        toolbarCount = null
        canvas = null
        sheet?.let { root.removeView(it) }
        sheet = null
        backCallback?.remove()
        backCallback = null
        activity.setInAppBackAvailable(savedBackAvailable)
        ViewCompat.requestApplyInsets(root)
        activity.refreshWebWindowBars()
        if (closing != null) {
            if (animated && ui.animationsEnabled()) {
                closing.animate()
                    .alpha(0f)
                    .setDuration(SettingsTheme.Motion.pageMs)
                    .withEndAction { root.removeView(closing) }
                    .start()
                closing.postDelayed({ root.removeView(closing) }, 420L)
            } else {
                root.removeView(closing)
            }
        }
        refreshTrigger()
        try {
            activity.workspaceWebView().evaluateJavascript("window.__ombWorkspaceOpen=false;", null)
        } catch (_: Throwable) {
        }
    }

    private fun animateOverlayIn(view: View) {
        if (!ui.animationsEnabled()) {
            view.alpha = 1f
            return
        }
        view.alpha = 0f
        view.animate()
            .alpha(1f)
            .setDuration(SettingsTheme.Motion.pageMs)
            .setInterpolator(android.view.animation.DecelerateInterpolator())
            .start()
    }

    private fun onBackPressed() {
        Log.i(TAG, "back: focused=${canvas?.focused()?.panelId} panels=${canvas?.panels()?.size}")
        // 1. the sheet layer, 2. the focused panel, 3. the workspace itself.
        if (sheet != null) {
            dismissSheet()
            return
        }
        val current = canvas ?: run {
            closeWorkspace()
            return
        }
        val focused = current.focused()
        if (focused != null && focused.panelId != WorkspacePanels.CHAT && current.panels().size > 1) {
            closePanel(focused)
            return
        }
        closeWorkspace()
    }

    // ------------------------------------------------------------------ shell

    private fun buildOverlay() {
        val view = FrameLayout(activity).apply {
            setBackgroundColor(theme.background)
            clipChildren = false
            alpha = if (ui.animationsEnabled()) 0f else 1f
        }
        val board = WorkspaceCanvasView(activity, ui, this)
        board.layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        view.addView(board)
        canvas = board

        val bar = buildToolbar()
        val barParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL,
        ).apply { topMargin = toolbarTopInset() }
        view.addView(bar, barParams)
        toolbar = bar
        ViewCompat.setOnApplyWindowInsetsListener(view) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val params = bar.layoutParams as? FrameLayout.LayoutParams
            if (params != null) {
                val desired = bars.top + ui.dp(10)
                if (params.topMargin != desired) {
                    params.topMargin = desired
                    bar.layoutParams = params
                }
            }
            insets
        }
        ViewCompat.requestApplyInsets(view)
        root.addView(
            view,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        overlay = view
    }

    private fun toolbarTopInset(): Int {
        val bars = ViewCompat.getRootWindowInsets(root)
            ?.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
        return (bars?.top ?: 0) + ui.dp(10)
    }

    private fun buildToolbar(): LinearLayout {
        val bar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(4), ui.dp(4), ui.dp(4), ui.dp(4))
            elevation = ui.dp(14).toFloat()
            background = GradientDrawable().apply {
                cornerRadius = ui.dp(25).toFloat()
                setColor(withAlpha(theme.surfaceRaised, 244))
                setStroke(1, theme.hairline)
            }
        }
        bar.addView(toolbarAction(R.drawable.ic_close, activity.getString(R.string.workspace_close)) { closeWorkspace() })
        val title = ui.text(activity.getString(R.string.workspace_title), 12.5f, theme.label, 600).apply {
            maxLines = 1
            setPadding(ui.dp(2), 0, ui.dp(2), 0)
        }
        bar.addView(title)
        toolbarCount = ui.text("0/${WorkspacePanels.MAX_PANELS}", 10.5f, theme.faint, 500).apply {
            setPadding(0, 0, ui.dp(4), 0)
        }
        bar.addView(toolbarCount)
        bar.addView(thinDivider())
        bar.addView(toolbarAction(R.drawable.ic_workspace_add, activity.getString(R.string.workspace_add)) { showAddSheet() })
        bar.addView(toolbarAction(R.drawable.ic_workspace_grid, activity.getString(R.string.workspace_layouts)) { showLayoutMenu() })
        toolbarToggle = toolbarAction(R.drawable.ic_workspace_float, activity.getString(R.string.workspace_toggle_float)) {
            canvas?.toggleSplitFloating()
            refreshToolbarState()
            scheduleAutoSave()
        }.also { bar.addView(it) }
        bar.addView(toolbarAction(R.drawable.ic_workspace_save, activity.getString(R.string.workspace_save_layout)) { promptSaveLayout() })
        return bar
    }

    private fun toolbarAction(icon: Int, description: String, onClick: () -> Unit): ImageView =
        ImageView(activity).apply {
            setImageResource(icon)
            imageTintList = android.content.res.ColorStateList.valueOf(theme.label)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = description
            setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8))
            background = ui.rippleCircle()
            layoutParams = LinearLayout.LayoutParams(ui.dp(38), ui.dp(38)).apply {
                marginStart = ui.dp(1)
                marginEnd = ui.dp(1)
            }
            isClickable = true
            isFocusable = true
            setOnClickListener {
                it.performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                onClick()
            }
        }

    private fun thinDivider(): View = View(activity).apply {
        setBackgroundColor(theme.divider)
        layoutParams = LinearLayout.LayoutParams(1, ui.dp(20)).apply {
            marginStart = ui.dp(3)
            marginEnd = ui.dp(3)
        }
    }

    private fun refreshToolbarState() {
        val board = canvas ?: return
        toolbarToggle?.setImageResource(
            if (board.currentMode() == WorkspaceMode.SPLIT) R.drawable.ic_workspace_float else R.drawable.ic_workspace_split,
        )
        toolbarToggle?.contentDescription = activity.getString(
            if (board.currentMode() == WorkspaceMode.SPLIT) R.string.workspace_toggle_float else R.string.workspace_toggle_split,
        )
        toolbarCount?.text = "${board.panels().size}/${WorkspacePanels.MAX_PANELS}"
    }

    // ---------------------------------------------------------------- layout

    private fun defaultLayout(): StoredLayout {
        val large = isLargeScreen()
        return if (large) {
            StoredLayout(
                panels = listOf(
                    StoredPanel(WorkspacePanels.CHAT, 0.02f, 0.08f, 0.635f, 0.915f),
                    StoredPanel(WorkspacePanels.INBOX, 0.65f, 0.08f, 0.33f, 0.915f),
                ),
                mode = WorkspaceMode.SPLIT,
                split = WorkspaceSplit.MAIN_SIDE,
                panX = 0f,
                panY = 0f,
                maximized = null,
            )
        } else {
            StoredLayout(
                panels = listOf(
                    StoredPanel(WorkspacePanels.CHAT, 0.02f, 0.115f, 0.96f, 0.5f),
                    StoredPanel(WorkspacePanels.INBOX, 0.05f, 0.655f, 0.9f, 0.3f),
                ),
                mode = WorkspaceMode.FLOATING,
                split = null,
                panX = 0f,
                panY = 0f,
                maximized = null,
            )
        }
    }

    private fun isLargeScreen(): Boolean =
        activity.resources.configuration.screenWidthDp >= LARGE_SCREEN_DP ||
            (root.width > 0 && (root.width / activity.resources.displayMetrics.density) >= LARGE_SCREEN_DP)

    private fun applyStoredLayout(stored: StoredLayout) {
        val board = canvas ?: return
        val viewport = board.viewportWorldRect()
        val viewW = max(1f, viewport.width())
        val viewH = max(1f, viewport.height())
        board.setPan(stored.panX, stored.panY)
        val viewportAfter = board.viewportWorldRect()
        val frames = LinkedHashMap<String, android.graphics.RectF>()
        val ordered = ArrayList<StoredPanel>()
        stored.panels.firstOrNull { it.id == WorkspacePanels.CHAT }?.let(ordered::add)
        stored.panels.filterNot { it.id == WorkspacePanels.CHAT }.forEach { if (WorkspacePanels.isPanel(it.id)) ordered.add(it) }
        if (ordered.isEmpty()) ordered.add(StoredPanel(WorkspacePanels.CHAT, 0.02f, 0.115f, 0.96f, 0.8f))
        ordered.take(WorkspacePanels.MAX_PANELS).forEachIndexed { index, storedPanel ->
            val left = viewportAfter.left + storedPanel.x * viewW
            val top = viewportAfter.top + storedPanel.y * viewH
            val right = left + max(ui.dp(236).toFloat(), storedPanel.w * viewW)
            val bottom = top + max(ui.dp(168).toFloat(), storedPanel.h * viewH)
            frames[storedPanel.id] = android.graphics.RectF(left, top, right, bottom)
            addPanel(storedPanel.id, frames[storedPanel.id]!!, animate = index > 0)
        }
        board.setStoredFrames(frames, stored.mode, stored.split)
        board.clampPanelsToViewport()
        board.panelById(WorkspacePanels.CHAT)?.let { board.focusPanel(it) }
        if (stored.maximized != null) {
            board.post {
                board.panelById(stored.maximized)?.let { board.toggleMaximize(it) }
            }
        }
        refreshToolbarState()
    }

    private fun addPanel(id: String, frame: android.graphics.RectF, animate: Boolean) {
        val board = canvas ?: return
        if (!WorkspacePanels.isPanel(id)) return
        if (board.hasPanel(id)) {
            board.panelById(id)?.let { board.toggleMaximize(it) }
            return
        }
        if (board.panels().size >= WorkspacePanels.MAX_PANELS) {
            toast(activity.getString(R.string.workspace_panel_limit))
            return
        }
        val panel = WorkspacePanelView(
            activity,
            id,
            ui,
            titleFor(id),
            iconFor(id),
            board,
        )
        val content = WorkspacePanelContents.create(activity, this, id)
        contents[id] = content
        panel.contentHost.addView(
            content.view,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        if (id == WorkspacePanels.CHAT) {
            content.attach()
        }
        board.addPanel(panel, frame, animate)
        board.post {
            content.attach()
            refreshToolbarState()
        }
        saveScheduled = true
        main.removeCallbacks(saveTask)
        main.postDelayed(saveTask, 400L)
    }

    private fun closePanel(panel: WorkspacePanelView) {
        val board = canvas ?: return
        if (panel.panelId == WorkspacePanels.CHAT) {
            closeWorkspace()
            return
        }
        panel.animateOut {
            contents.remove(panel.panelId)?.let { runCatching { it.detach() } }
            board.removePanel(panel)
            refreshToolbarState()
            scheduleAutoSave()
        }
    }

    private fun titleFor(id: String): String = activity.getString(
        when (id) {
            WorkspacePanels.SETTINGS -> R.string.workspace_panel_settings
            WorkspacePanels.INBOX -> R.string.workspace_panel_inbox
            WorkspacePanels.FILES -> R.string.workspace_panel_files
            WorkspacePanels.BROWSER -> R.string.workspace_panel_browser
            else -> R.string.workspace_panel_chat
        },
    )

    private fun iconFor(id: String): Int = when (id) {
        WorkspacePanels.SETTINGS -> R.drawable.ic_settings_advanced
        WorkspacePanels.INBOX -> R.drawable.ic_surface_inbox
        WorkspacePanels.FILES -> R.drawable.ic_surface_files
        WorkspacePanels.BROWSER -> R.drawable.ic_workspace_globe
        else -> R.drawable.ic_workspace_chat
    }

    // ------------------------------------------------------------- chat webview

    override fun attachChatWebView(host: FrameLayout) {
        val web = activity.workspaceWebView()
        val parent = web.parent as? ViewGroup
        if (parent === host) return
        Log.i(TAG, "attach chat webView parent=$parent host=$host")
        if (!webAttached) {
            webParent = parent
            webIndex = parent?.indexOfChild(web) ?: 0
            webParams = web.layoutParams
        }
        (web.parent as? ViewGroup)?.removeView(web)
        host.addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        webAttached = true
    }

    override fun detachChatWebView() {
        val web = activity.workspaceWebView()
        val parent = web.parent as? ViewGroup
        Log.i(TAG, "detach chat webView attached=$webAttached parent=$parent")
        if (!webAttached) {
            // Defensive: if a rebuild/animation stranded the WebView inside the
            // overlay tree, pull it back out instead of losing the app surface.
            overlay?.let { tree -> findWebView(tree)?.let { restoreWebViewToRoot(it) } }
            return
        }
        webAttached = false
        parent?.removeView(web)
        restoreWebViewToRoot(web)
        webParent = null
        webParams = null
        ViewCompat.requestApplyInsets(root)
        Log.i(TAG, "detached chat webView, now parent=${web.parent}")
    }

    /** Re-attaches the live WebView to the activity root after the workspace releases it. */
    private fun restoreWebViewToRoot(web: WebView) {
        if (web.parent === root) {
            web.visibility = View.VISIBLE
            return
        }
        (web.parent as? ViewGroup)?.removeView(web)
        val original = webParent
        val target = original ?: root
        val index = min(webIndex, target.childCount)
        val params = webParams ?: FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        target.addView(web, index, params)
        web.visibility = View.VISIBLE
        web.requestLayout()
        web.invalidate()
    }

    // ---------------------------------------------------------- panel actions

    override fun openThread(botId: String, threadId: String) {
        closeWorkspace(animated = false)
        activity.openThreadTarget(botId, threadId)
    }

    override fun openSettingsPage(page: String?) {
        try {
            activity.startActivity(SettingsActivity.intent(activity, page))
            activity.overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
        } catch (_: Throwable) {
            toast(activity.getString(R.string.workspace_settings_failed))
        }
    }

    override fun applyWorkspaceAppearance(dark: Boolean) {
        theme = SettingsTheme.forMode(dark)
        applyThemeToEverything()
        rebuildNonChatPanels()
    }

    override fun toast(message: String) {
        if (message.isBlank()) return
        Toast.makeText(activity, message, Toast.LENGTH_SHORT).show()
    }

    private fun applyThemeToEverything() {
        ui.setTheme(theme)
        canvas?.applyTheme(theme)
        toolbar?.let { bar ->
            (bar.background as? GradientDrawable)?.let {
                it.setColor(withAlpha(theme.surfaceRaised, 244))
                it.setStroke(1, theme.hairline)
            }
            for (index in 0 until bar.childCount) {
                val child = bar.getChildAt(index)
                when {
                    child is ImageView && child.contentDescription != null ->
                        child.imageTintList = android.content.res.ColorStateList.valueOf(theme.label)
                    child is TextView && child !== toolbarCount -> child.setTextColor(theme.label)
                    child is TextView -> child.setTextColor(theme.faint)
                    child is View && child.layoutParams?.width == 1 -> child.setBackgroundColor(theme.divider)
                }
            }
        }
        // Update open panels chrome in place.
        canvas?.panels()?.forEach { panel ->
            panel.applyTheme(theme)
        }
    }

    private fun rebuildNonChatPanels() {
        val board = canvas ?: return
        board.panels().toList().forEach { panel ->
            if (panel.panelId == WorkspacePanels.CHAT) return@forEach
            val frame = android.graphics.RectF(panel.bounds)
            val id = panel.panelId
            contents.remove(id)?.let { runCatching { it.detach() } }
            panel.contentHost.removeAllViews()
            val content = WorkspacePanelContents.create(activity, this, id)
            contents[id] = content
            panel.contentHost.addView(
                content.view,
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
            )
            content.attach()
        }
        refreshToolbarState()
        scheduleAutoSave()
    }

    // ------------------------------------------------------------- persistence

    private fun scheduleAutoSave() {
        if (!open) return
        saveScheduled = true
        main.removeCallbacks(saveTask)
        main.postDelayed(saveTask, 500L)
    }

    private val saveTask = Runnable { saveAutoLayout() }

    private fun saveAutoLayout() {
        val board = canvas ?: return
        if (board.panels().isEmpty()) return
        val frames = board.storedFrames()
        val storage = frames.map { (id, rect) ->
            StoredPanel(id, rect.left, rect.top, rect.width(), rect.height())
        }
        val maximized = board.panels().firstOrNull { it.maximized }?.panelId
        val stored = StoredLayout(
            panels = storage,
            mode = board.currentMode(),
            split = board.currentSplit(),
            panX = board.storedPanX(),
            panY = board.storedPanY(),
            maximized = maximized,
        )
        layoutStore.saveAuto(stored)
        saveScheduled = false
    }

    // ---------------------------------------------------------------- sheets

    private fun showAddSheet() {
        val host = overlay ?: return
        sheet?.let { host.removeView(it) }
        val scrim = FrameLayout(activity).apply {
            setBackgroundColor(Color.argb(150, 0, 0, 0))
            isClickable = true
            setOnClickListener { dismissSheet() }
            alpha = 0f
        }
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                cornerRadius = ui.dp(20).toFloat()
                setColor(theme.surface)
                setStroke(1, theme.hairline)
            }
            setPadding(ui.dp(14), ui.dp(14), ui.dp(14), ui.dp(12))
            elevation = ui.dp(18).toFloat()
        }
        card.addView(
            ui.text(activity.getString(R.string.workspace_pick_title), 15f, theme.label, 600).apply {
                setPadding(ui.dp(8), 0, ui.dp(8), ui.dp(2))
            },
        )
        card.addView(
            ui.text(activity.getString(R.string.workspace_pick_hint), SettingsTheme.Type.caption, theme.faint, 400).apply {
                setPadding(ui.dp(8), 0, ui.dp(8), ui.dp(8))
            },
        )
        WorkspacePanels.ORDER.forEach { id ->
            val existing = canvas?.hasPanel(id) == true
            card.addView(
                ui.navRow(
                    leading = ui.iconTile(iconFor(id)),
                    title = titleFor(id),
                    subtitle = if (existing) activity.getString(R.string.workspace_pick_open) else null,
                    onClick = { dismissSheet { addPanelOrFocus(id) } },
                ),
            )
        }
        val cardWidth = min(root.width - ui.dp(40), ui.dp(420))
        val params = FrameLayout.LayoutParams(cardWidth, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER)
        scrim.addView(card, params)
        host.addView(scrim, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        sheet = scrim
        scrim.setOnClickListener { dismissSheet() }
        if (ui.animationsEnabled()) {
            card.translationY = ui.dp(24).toFloat()
            card.alpha = 0f
            scrim.animate().alpha(1f).setDuration(SettingsTheme.Motion.fastMs).start()
            card.animate().alpha(1f).translationY(0f).setDuration(SettingsTheme.Motion.pageMs)
                .interpolator = android.view.animation.DecelerateInterpolator()
            card.animate().alpha(1f).translationY(0f).setDuration(SettingsTheme.Motion.pageMs).start()
        }
    }

    private fun addPanelOrFocus(id: String) {
        val board = canvas ?: return
        if (board.hasPanel(id)) {
            board.panelById(id)?.let { board.toggleMaximize(it) }
            return
        }
        val frame = board.suggestFrame(board.panels().size)
        addPanel(id, frame, animate = true)
        board.post { refreshToolbarState() }
    }

    private fun dismissSheet(after: (() -> Unit)? = null) {
        val host = overlay ?: return
        val current = sheet ?: return
        sheet = null
        host.removeView(current)
        after?.invoke()
    }

    private fun showLayoutMenu() {
        val board = canvas ?: return
        val labels = arrayOf(
            activity.getString(R.string.workspace_split_main_side),
            activity.getString(R.string.workspace_split_half),
            activity.getString(R.string.workspace_split_ninety),
            activity.getString(R.string.workspace_split_stacked),
            activity.getString(R.string.workspace_float_layout),
            activity.getString(R.string.workspace_save_layout),
            activity.getString(R.string.workspace_layout_library),
        )
        com.google.android.material.dialog.MaterialAlertDialogBuilder(activity)
            .setTitle(R.string.workspace_layouts)
            .setItems(labels) { _, which ->
                when (which) {
                    0 -> board.applySplit(WorkspaceSplit.MAIN_SIDE)
                    1 -> board.applySplit(WorkspaceSplit.HALF)
                    2 -> board.applySplit(WorkspaceSplit.NINETY_TEN)
                    3 -> board.applySplit(WorkspaceSplit.STACKED)
                    4 -> if (board.currentMode() == WorkspaceMode.SPLIT) board.toggleSplitFloating()
                    5 -> promptSaveLayout()
                    6 -> showLayoutLibrary()
                }
                refreshToolbarState()
                scheduleAutoSave()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun promptSaveLayout() {
        val board = canvas ?: return
        if (board.panels().isEmpty()) return
        val defaultName = activity.getString(R.string.workspace_save_default_name, layoutStore.named().size + 1)
        val inputField = OmbM3Components.textField(
            context = activity,
            theme = activity.ombTheme,
            label = activity.getString(R.string.workspace_save_hint),
            value = defaultName,
            singleLine = true,
            clearable = true,
        )
        val input = inputField.editText
        val container = FrameLayout(activity).apply {
            setPadding(ui.dp(24), ui.dp(8), ui.dp(24), 0)
            addView(inputField.layout)
        }
        com.google.android.material.dialog.MaterialAlertDialogBuilder(activity)
            .setTitle(R.string.workspace_save_layout)
            .setView(container)
            .setPositiveButton(android.R.string.ok) { _, _ ->
                val name = input.text?.toString().orEmpty().trim().take(MAX_LABEL)
                if (name.isEmpty()) {
                    toast(activity.getString(R.string.workspace_save_failed))
                    return@setPositiveButton
                }
                saveAutoLayout()
                val frames = board.storedFrames()
                val stored = StoredLayout(
                    panels = frames.map { (id, rect) -> StoredPanel(id, rect.left, rect.top, rect.width(), rect.height()) },
                    mode = board.currentMode(),
                    split = board.currentSplit(),
                    panX = board.storedPanX(),
                    panY = board.storedPanY(),
                    maximized = board.panels().firstOrNull { it.maximized }?.panelId,
                )
                if (layoutStore.saveNamed(name, stored)) {
                    toast(activity.getString(R.string.workspace_saved, name))
                } else {
                    toast(activity.getString(R.string.workspace_save_failed))
                }
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showLayoutLibrary() {
        val saved = layoutStore.named()
        if (saved.isEmpty()) {
            toast(activity.getString(R.string.workspace_library_empty))
            return
        }
        val names = saved.map { it.first }.toTypedArray()
        com.google.android.material.dialog.MaterialAlertDialogBuilder(activity)
            .setTitle(R.string.workspace_layout_library)
            .setItems(names) { _, which ->
                val stored = saved.getOrNull(which)?.second ?: return@setItems
                restoreLayout(stored)
            }
            .setNeutralButton(R.string.workspace_save_layout) { _, _ -> promptSaveLayout() }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun restoreLayout(stored: StoredLayout) {
        val board = canvas ?: return
        board.panels().toList().forEach { panel ->
            contents.remove(panel.panelId)?.let { runCatching { it.detach() } }
            board.removePanel(panel)
        }
        contents.clear()
        applyStoredLayout(stored)
        toast(activity.getString(R.string.workspace_restored))
    }

    // ------------------------------------------------------------------ trigger

    private fun refreshTrigger() {
        if (open) {
            hideTrigger()
            return
        }
        if (!isLargeScreen()) {
            hideTrigger()
            hideTriggerForLayoutChange()
            return
        }
        if (trigger == null) {
            trigger = buildTrigger()
            root.addView(trigger)
        }
        trigger?.visibility = View.VISIBLE
    }

    private fun hideTriggerForLayoutChange() {
        // On phones the avatar-menu row is the entry point, so no native pill.
    }

    private fun buildTrigger(): View {
        val pill = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(10), ui.dp(7), ui.dp(13), ui.dp(7))
            background = GradientDrawable().apply {
                cornerRadius = ui.dp(22).toFloat()
                setColor(withAlpha(theme.surfaceRaised, 236))
                setStroke(1, theme.hairline)
            }
            elevation = ui.dp(10).toFloat()
            contentDescription = activity.getString(R.string.workspace_trigger_desc)
            isClickable = true
            isFocusable = true
            setOnClickListener {
                it.performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                requestOpen()
            }
        }
        val icon = ImageView(activity).apply {
            setImageResource(R.drawable.ic_workspace)
            imageTintList = android.content.res.ColorStateList.valueOf(theme.accentText)
            scaleType = ImageView.ScaleType.FIT_CENTER
            layoutParams = LinearLayout.LayoutParams(ui.dp(17), ui.dp(17))
        }
        val label = ui.text(activity.getString(R.string.workspace_trigger), 11.5f, theme.label, 600).apply {
            setPadding(ui.dp(7), 0, 0, 0)
        }
        pill.addView(icon)
        pill.addView(label)
        val params = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.END or Gravity.CENTER_VERTICAL,
        ).apply { marginEnd = ui.dp(8) }
        pill.layoutParams = params
        return pill
    }

    private fun hideTrigger() {
        trigger?.visibility = View.GONE
    }

    private fun maybeAutoOpenOnLargeScreen() {
        if (autoOpenChecked || open) return
        autoOpenChecked = true
        if (!isLargeScreen()) return
        val prefs = activity.getSharedPreferences(UI_PREFS, Context.MODE_PRIVATE)
        if (prefs.getBoolean(PREF_LARGE, false)) return
        prefs.edit().putBoolean(PREF_LARGE, true).apply()
        root.postDelayed({
            if (!open && !activity.isFinishing && !activity.isDestroyed && !activity.isChangingConfigurations) {
                requestOpen()
            }
        }, 700L)
    }

    // ------------------------------------------------------- canvas callbacks

    override fun onCanvasModeChanged(mode: WorkspaceMode, split: WorkspaceSplit?) {
        refreshToolbarState()
        scheduleAutoSave()
    }

    override fun onCanvasFocusChanged(panel: WorkspacePanelView?) = Unit

    override fun onCanvasAddRequested() {
        showAddSheet()
    }

    override fun onCanvasCloseRequested(panel: WorkspacePanelView) {
        closePanel(panel)
    }

    override fun onCanvasGestureChanged() {
        scheduleAutoSave()
    }

    // ------------------------------------------------------------------ utils

    private fun findWebView(view: View): WebView? {
        if (view is WebView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findWebView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    private fun withAlpha(color: Int, alpha: Int): Int =
        Color.argb(alpha.coerceIn(0, 255), Color.red(color), Color.green(color), Color.blue(color))

    private fun cachedDark(): Boolean {
        val prefs = activity.getSharedPreferences(UI_PREFS, Context.MODE_PRIVATE)
        return if (prefs.contains(PREF_DARK)) prefs.getBoolean(PREF_DARK, true) else true
    }
}
