package com.openmausbot.android

import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.openmausbot.android.core.nav.OmbBreakpoints
import com.openmausbot.android.core.nav.OmbNavigator
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.ui.OmbBottomNavigation
import com.openmausbot.android.core.ui.ShellAppearance
import com.openmausbot.android.core.ui.ShellLocale
import com.openmausbot.android.feature.chat.NativeChatEntry
import com.openmausbot.android.feature.surfaces.SurfaceHost
import com.openmausbot.android.feature.surfaces.SurfacesActions
import com.openmausbot.android.feature.surfaces.SurfacesState
import com.openmausbot.android.feature.web.WebFallbackRoute
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The native surfaces activity: Inbox, Rooms, Routines, Files, Usage and the
 * "All screens" hub, hosted on the same page stack, scaffold and design system
 * as the native shell.
 *
 * This is the wave-3 replacement for the old bespoke [SettingsTheme]/[SettingsUi]
 * shell: every page here is an `OmbPage` that builds one [OmbScaffoldHost],
 * composes `OmbScaffold.page` bodies from `OmbUi` rows and renders
 * [SurfacesState] / [AppState] flows. There is exactly one back dispatcher:
 * sheets close first, then the page stack pops, then the activity finishes back
 * to Home.
 *
 * The web entry points ([SurfacesEntry]) and the native shell's home
 * ([com.openmausbot.android.feature.home.HomePage] through
 * `feature/surfaces/SurfacesRoute`) keep starting this activity with an
 * `EXTRA_SURFACE`; the WebView fallback path is untouched — a thread row opens
 * the live WebView exactly like a notification tap (or native chat when its flag
 * is on), and Back returns here.
 */
class SurfacesActivity : ComponentActivity(), OmbPageHost, SurfaceHost {

    override val activity: ComponentActivity get() = this

    override lateinit var navigator: OmbNavigator
        private set

    override lateinit var ui: OmbUi
        private set

    override var theme: OmbTheme = OmbTheme.dark()
        private set

    private lateinit var contentRoot: FrameLayout
    private lateinit var pageHost: FrameLayout
    private var bottomNavigation: OmbBottomNavigation? = null
    private val sheets = ArrayList<OmbSheetController>()
    private val hostScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var pendingThreadReturnRefresh = false

    /** SAF import into the active WorkspaceStore workspace; no new storage or provider boundary. */
    private val filesImportLauncher = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isEmpty()) return@registerForActivityResult
        hostScope.launch {
            val result = withContext(Dispatchers.IO) { WorkspaceStore(this@SurfacesActivity).importUris(uris) }
            val count = result.optInt("count", 0)
            if (count > 0) {
                toast(getString(R.string.settings_transfer_imported, count))
                SurfacesState.refreshFiles(force = true)
            } else {
                toast(getString(R.string.settings_transfer_import_failed))
            }
        }
    }

    fun openFilesImport() {
        filesImportLauncher.launch(arrayOf("*/*"))
    }

    private var pendingFilePick: ((List<Uri>) -> Unit)? = null
    private val filePickLauncher = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val callback = pendingFilePick
        pendingFilePick = null
        callback?.invoke(uris)
    }

    override fun pickFiles(onPicked: (List<Uri>) -> Unit) {
        pendingFilePick = onPicked
        filePickLauncher.launch(arrayOf("*/*"))
    }

    private val backCallback = object : NativePredictivePreview({
        val sheet = sheets.lastOrNull { it.isShowing }
        if (sheet != null) sheet.backPreviewLayer()
        else if (navigator.canGoBack) navigator.currentView?.let { NativeBackLayer(it, retiring = true) }
        else null
    }) {
        override fun commitBack() {
            val sheet = sheets.lastOrNull { it.isShowing }
            if (sheet != null) {
                sheet.handleBack()
                sheets.removeAll { !it.isShowing }
                return
            }
            if (navigator.handleBack(this@SurfacesActivity)) return
            // Nothing left in this surface: hand the gesture back to the system
            // so predictive back closes the activity the platform way.
            isEnabled = false
            onBackPressedDispatcher.onBackPressed()
            isEnabled = true
        }
    }

    // ---------------------------------------------------------------- lifecycle

    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(ShellLocale.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        try {
            window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        } catch (_: Throwable) {
        }
        AppState.init(this)
        SurfacesState.init(this)
        theme = ShellAppearance.resolve(this)
        ui = OmbUi(this, theme)

        contentRoot = FrameLayout(this).apply {
            setBackgroundColor(theme.colors.surface)
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
        pageHost = FrameLayout(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }
        contentRoot.addView(pageHost)
        setContentView(contentRoot)
        installImePadding()
        installWidthCap()
        applyWindowChrome()

        navigator = OmbNavigator(pageHost).apply {
            onStackChanged = {
                refreshSystemBarIcons()
                updateBottomNavigation()
            }
        }
        installBottomNavigation()
        onBackPressedDispatcher.addCallback(this, backCallback)

        val surface = intent?.getStringExtra(EXTRA_SURFACE)?.trim()?.lowercase()
        navigator.setRoot(SurfacesPages.root(surface), this)

        // Data: the shared state layer loads once for every page in this
        // activity. Inbox conversations additionally come from AppState's bots
        // snapshot, so the bot refresh is part of the same initial load.
        AppState.refreshAll()
        SurfacesState.refreshAll()
        // Surfaces can be the first screen after a cold start, before the bundled
        // server answers: retry with a bounded window instead of showing a raw
        // connection error until the person taps Retry.
        scheduleBootstrapRetry()
    }

    private var bootstrapAttempts = 0

    private fun scheduleBootstrapRetry() {
        if (bootstrapAttempts >= MAX_BOOTSTRAP_RETRIES) return
        if (AppState.botsFlow.value.data != null && AppState.botsFlow.value.error == null) return
        bootstrapAttempts += 1
        window.decorView.postDelayed({
            if (isFinishing || isDestroyed) return@postDelayed
            AppState.refreshAll(force = true)
            SurfacesState.refreshAll()
            scheduleBootstrapRetry()
        }, BOOTSTRAP_RETRY_MS)
    }


    override fun onResume() {
        super.onResume()
        syncThemeFromStore()
        updateBottomNavigation()
        if (pendingThreadReturnRefresh) {
            pendingThreadReturnRefresh = false
            AppState.invalidateBots()
            AppState.refreshBots(force = true)
            SurfacesState.refreshInbox(force = true)
            SurfacesState.refreshRooms(force = true)
        } else {
            AppState.refreshIfStale()
            SurfacesState.refreshIfStale()
        }
    }

    override fun onDestroy() {
        if (::navigator.isInitialized) navigator.dispose()
        hostScope.cancel()
        sheets.clear()
        super.onDestroy()
    }

    override fun finish() {
        super.finish()
        overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
    }

    // ------------------------------------------------------------------- host

    override fun openSheet(
        config: OmbSheetConfig,
        content: (OmbSheetController) -> View,
    ): OmbSheetController {
        var controller: OmbSheetController? = null
        controller = OmbSheet.show(
            activity = this,
            theme = theme,
            config = config,
            onDismissed = { sheets.remove(controller) },
        ) { sheet -> content(sheet) }
        sheets.add(controller)
        return controller
    }

    override fun onAppearanceChanged() {
        val next = ShellAppearance.resolve(this)
        theme = next
        ui.theme = next
        applyWindowChrome()
        bottomNavigation?.retheme(next)
        updateBottomNavigation()
        if (::navigator.isInitialized) navigator.rebuild(this)
        sheets.forEach { sheet -> if (sheet.isShowing) sheet.retheme(next) }
        refreshSystemBarIcons()
    }

    override fun toast(message: CharSequence) {
        val anchor = findViewById<android.view.View>(android.R.id.content) ?: return
        OmbM3Components.snackbar(anchor, theme, message).apply {
            bottomNavigation?.takeIf { it.visibility == android.view.View.VISIBLE }?.let { setAnchorView(it) }
        }.show()
    }

    private fun installBottomNavigation() {
        val navigation = OmbBottomNavigation(
            this,
            theme,
            onHome = { finish() },
            onInbox = { openRoot(SurfacesPages.INBOX) },
            onTasks = { openRoot(SurfacesPages.ROUTINES) },
            onMore = { openRoot(SurfacesPages.HUB) },
        )
        navigation.onReservedHeightChanged = { updateBottomNavigation() }
        contentRoot.addView(navigation, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM,
        ))
        bottomNavigation = navigation
        ViewCompat.requestApplyInsets(navigation)
        updateBottomNavigation()
    }

    private fun openRoot(surfaceId: String) {
        val page = SurfacesPages.root(surfaceId)
        if (navigator.depth == 1 && navigator.currentPage?.id == page.id) return
        navigator.setRoot(page, this)
    }

    private fun updateBottomNavigation() {
        val navigation = bottomNavigation ?: return
        if (!::navigator.isInitialized) return
        val visible = navigator.depth <= 1
        navigation.visibility = if (visible) View.VISIBLE else View.GONE
        val selected = when (navigator.currentPage?.id) {
            SurfacesPages.INBOX -> 1
            SurfacesPages.ROUTINES -> 2
            else -> 3
        }
        navigation.setSelected(selected)
        (pageHost.layoutParams as FrameLayout.LayoutParams).bottomMargin = if (visible) navigation.reservedHeight() else 0
        pageHost.requestLayout()
    }

    // --------------------------------------------------------------- surfaces

    override fun openSurface(surfaceId: String) {
        if (!SurfacesPages.isKnown(surfaceId)) return
        val current = navigator.currentPage?.id
        val page = SurfacesPages.page(surfaceId) ?: return
        if (current == page.id) return
        navigator.push(page, this)
    }

    /**
     * Opens one conversation. Native chat wins when its flag is on and the
     * conversation belongs to a bot; rooms and the fallback path keep the live
     * WebView thread, exactly like a notification tap.
     */
    override fun openThread(botId: String?, threadId: String?, groupId: String?) {
        pendingThreadReturnRefresh = true
        // One-line route added in wave 5: rooms open the native room conversation
        // (same activity the bot chats use, group mode) instead of the WebView.
        if (!groupId.isNullOrBlank() && threadId != null) {
            if (NativeChatEntry.enabled(this) && NativeChatEntry.openGroup(this, groupId, threadId)) {
                return
            }
        }
        if (groupId.isNullOrBlank() && !botId.isNullOrBlank() && threadId != null) {
            if (NativeChatEntry.enabled(this) && NativeChatEntry.open(this, botId, threadId)) {
                return
            }
        }
        if (botId.isNullOrBlank() && threadId.isNullOrBlank()) return
        WebFallbackRoute.openThread(this, botId, threadId)
    }

    override fun openWebSurface(surface: String) {
        val target = android.content.Intent(this, MainActivity::class.java).apply {
            addFlags(android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra(MainActivity.EXTRA_ACTION, ACTION_OPEN_WEB_SURFACE)
            putExtra(EXTRA_WEB_SURFACE, surface)
        }
        try {
            startActivity(target)
        } catch (_: Throwable) {
            toast(getString(R.string.surfaces_open_failed))
        }
    }

    override fun openWebApp() {
        WebFallbackRoute.open(this)
    }

    override fun shareFile(entry: SurfacesApi.FileEntry) {
        hostScope.launch {
            val shared = SurfacesActions.shareFile(this@SurfacesActivity, entry)
            if (!shared) toast(getString(R.string.surfaces_files_share_failed))
        }
    }

    // ------------------------------------------------------------------ theme

    /** Picks up an appearance change made elsewhere while this screen was away. */
    private fun syncThemeFromStore() {
        val next = ShellAppearance.resolve(this)
        if (next.mode == theme.mode && next.colors.accent == theme.colors.accent) return
        onAppearanceChanged()
    }

    private fun applyWindowChrome() {
        contentRoot.setBackgroundColor(theme.colors.surface)
        try {
            window.setBackgroundDrawable(ColorDrawable(theme.colors.surface))
        } catch (_: Throwable) {
        }
        refreshSystemBarIcons()
    }

    private fun refreshSystemBarIcons() {
        try {
            val controller = WindowInsetsControllerCompat(window, contentRoot)
            controller.isAppearanceLightStatusBars = !theme.dark
            controller.isAppearanceLightNavigationBars = !theme.dark
            window.navigationBarColor = Color.TRANSPARENT
        } catch (_: Throwable) {
        }
    }

    // ---------------------------------------------------------- layout helpers

    /** Keeps a focused form field above the keyboard in edge-to-edge mode. */
    private fun installImePadding() {
        ViewCompat.setOnApplyWindowInsetsListener(contentRoot) { view, insets ->
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime()).bottom
            if (view.paddingBottom != ime) view.setPadding(0, 0, 0, ime)
            insets
        }
    }

    /** Caps the page column on wide screens, like the shell's content max width. */
    private fun installWidthCap() {
        contentRoot.addOnLayoutChangeListener { _, left, _, right, _, _, _, _, _ ->
            val density = resources.displayMetrics.density.coerceAtLeast(0.1f)
            val widthDp = ((right - left) / density).toInt()
            val extra = ((widthDp - OmbBreakpoints.CONTENT_MAX_WIDTH_DP) / 2).coerceAtLeast(0)
            val pad = (extra * density).toInt()
            if (pageHost.paddingLeft != pad || pageHost.paddingRight != pad) {
                pageHost.setPadding(pad, 0, pad, 0)
            }
        }
    }

    companion object {
        /** Cold-start self-heal for the surfaces data layer (server may still boot). */
        const val MAX_BOOTSTRAP_RETRIES = 40
        const val BOOTSTRAP_RETRY_MS = 1500L

        const val PAGE_HUB = SurfacesPages.HUB

        /** Entry points accepted from the web page and from other native screens. */
        val SURFACES: Set<String> = SurfacesPages.ROOTS

        const val EXTRA_SURFACE = "com.openmausbot.android.extra.SURFACE"

        /**
         * Kept for the existing call sites: the surfaces now use a real page
         * stack inside one activity, so "from hub" only mattered to the old
         * one-level stack. The extra is still accepted and ignored.
         */
        const val EXTRA_FROM_HUB = "com.openmausbot.android.extra.SURFACE_FROM_HUB"

        const val EXTRA_WEB_SURFACE = "com.openmausbot.android.extra.WEB_SURFACE"
        const val ACTION_OPEN_WEB_SURFACE = "open_web_surface"

        /**
         * Starts one surface. [fromHub] is retained for compatibility; Back from
         * any surface now closes to whatever opened it (the native shell's Home,
         * the WebView app, or the page below in this activity's own stack).
         */
        fun intent(
            context: android.content.Context,
            surface: String?,
            fromHub: Boolean = false,
        ): android.content.Intent =
            android.content.Intent(context, SurfacesActivity::class.java).apply {
                if (context !is ComponentActivity) addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra(EXTRA_SURFACE, surface.orEmpty())
                putExtra(EXTRA_FROM_HUB, fromHub)
            }
    }
}
