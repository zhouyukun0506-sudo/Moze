package com.openmausbot.android

import android.app.Activity
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.WindowCompat
import com.google.android.material.button.MaterialButton
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.StateStore
import com.openmausbot.android.core.ui.ShellAppearance
import com.openmausbot.android.core.ui.ShellLocale
import com.openmausbot.android.core.ui.OmbScrollMemory
import org.json.JSONArray
import org.json.JSONObject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The native Settings shell.
 *
 * A separate activity (rather than a native page hosted by MainActivity) for
 * three reasons: the chat WebView's lifecycle, its edge-swipe and predictive
 * back handling stay untouched while Settings is open; the system back gesture
 * has exactly one page stack to pop (SettingsActivity's own); and later updates
 * can add pages here without growing MainActivity. The only MainActivity wiring
 * is the entry call and the `OmbNative` JavascriptInterface.
 *
 * Wave 3: every catalog row is a native page built on the OmbUi design system
 * ([OmbScaffoldHost] + [SettingsOmb] composites + [OmbUi] rows). The page stack
 * is the same one-level stack as before; an open [OmbSheet] is one level above
 * the page, so predictive/system back closes it first.
 *
 * Theme state is native now: system / light / dark / AMOLED, plus the Material
 * You accent opt-in, all persisted in `omb_ui` prefs and mirrored to the web
 * app's `omb-skin` localStorage key so the WebView fallback matches.
 */
class SettingsActivity : ComponentActivity() {

    internal lateinit var ui: SettingsUi
    internal lateinit var prefs: SettingsWebPrefs
    internal lateinit var catalogSnapshot: SettingsCatalog.Snapshot

    /**
     * The canonical OmbUi layer (see OmbUiTheme.kt). Every native Settings page
     * draws with it; [ui] is kept in sync only for the embedded web host chrome.
     */
    internal lateinit var ombTheme: OmbTheme
    internal lateinit var ombUi: OmbUi
    internal lateinit var scaffold: OmbScaffoldHost

    private lateinit var rootView: LinearLayout
    private lateinit var titleView: TextView
    private lateinit var backButton: MaterialButton
    private lateinit var content: android.widget.FrameLayout
    private lateinit var scrollHost: android.widget.FrameLayout
    private lateinit var prefsHost: android.widget.FrameLayout
    private lateinit var topBarHairline: View
    private lateinit var actionButton: MaterialButton
    private lateinit var webHost: SettingsWebHost
    private lateinit var pages: SettingsNativePages

    private val main = Handler(Looper.getMainLooper())

    /**
     * Activity-scoped coroutines: one store-settle collector per settings store
     * (so a page repaints once when its data arrives), and the live cloud
     * sign-in poll while that page is open. Cancelled in [onDestroy].
     */
    internal val pageScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val settleJobs = HashMap<StateStore<*>, Job>()
    private var signInPoll: Job? = null

    private var advanced = false
    private var accountStatus: String = ""
    private var currentTitle: String = ""
    private var loadingStatus: Boolean = false
    private var actionBusy: Boolean = false

    private var themeMode: String = MODE_DARK
    private var dynamicAccent: Boolean = false
    private var activeSheet: OmbSheetController? = null

    private data class PageEntry(val page: String, val title: String, val web: Boolean, val scrollY: Int = 0)

    private var currentEntry: PageEntry? = null
    private var rootScrollY = 0

    /** Opened with an explicit page id (deep link / caller route): Back must return to the caller. */
    private var deepLaunch = false
    private val backStack = ArrayDeque<PageEntry>()

    private val importLauncher = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val target = pendingImport
        pendingImport = null
        if (uris.isNullOrEmpty()) {
            target?.invoke(0, null)
            return@registerForActivityResult
        }
        toast(getString(R.string.settings_transfer_importing))
        Thread({
            val result = try {
                WorkspaceStore(this).importUris(uris)
            } catch (t: Throwable) {
                null
            }
            main.post {
                if (result == null) {
                    target?.invoke(0, getString(R.string.settings_transfer_import_failed))
                } else {
                    target?.invoke(result.optInt("count"), null)
                }
            }
        }, "omb-settings-import").start()
    }
    private var pendingImport: ((Int, String?) -> Unit)? = null

    /** The backup file picker: a restore uploads the picked `.ombbackup` file. */
    private val backupPicker = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val target = pendingBackupPick
        pendingBackupPick = null
        target?.invoke(uri)
    }
    private var pendingBackupPick: ((Uri?) -> Unit)? = null

    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(ShellLocale.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        AppState.init(applicationContext)
        SettingsData.init(applicationContext)
        themeMode = ShellAppearance.rawMode(this)
        dynamicAccent = ShellAppearance.dynamicEnabled(this)
        ombTheme = ShellAppearance.resolve(this)
        ombUi = OmbUi(this, ombTheme)
        ui = SettingsUi(this)
        ui.setTheme(SettingsTheme.forOmb(ombTheme))
        catalogSnapshot = SettingsCatalog.resolved(this)
        advanced = getSharedPreferences(UI_PREFS, MODE_PRIVATE).getBoolean(PREF_ADVANCED, false)
        rootView = buildShell()
        setContentView(rootView)
        prefs = SettingsWebPrefs(this, prefsHost)
        pages = SettingsNativePages(this)
        webHost = SettingsWebHost(this, content, ui, this::setPageTitle)
        onBackPressedDispatcher.addCallback(this, object : NativePredictivePreview({
            val sheet = activeSheet
            if (sheet != null) sheet.backPreviewLayer()
            else if (currentEntry != null) NativeBackLayer(content)
            else null
        }) {
            override fun commitBack() {
                goBack()
            }
        })
        val providerId = intent?.getStringExtra(EXTRA_PROVIDER_INSTANCE)
        if (providerId == null) showRoot()
        syncWebPrefs()
        loadAccountStatus()
        collectSharedState()
        if (providerId != null) {
            deepLaunch = true
            pageScope.launch {
                val engine = withContext(Dispatchers.IO) {
                    runCatching { SettingsApi.engines(this@SettingsActivity) }
                        .getOrNull()?.firstOrNull { it.instanceId == providerId }
                }
                if (isFinishing) return@launch
                if (engine != null) {
                    pages.openProvider(engine)
                } else {
                    android.widget.Toast.makeText(
                        this@SettingsActivity, R.string.settings_ai_status_missing, android.widget.Toast.LENGTH_SHORT,
                    ).show()
                    finish()
                }
            }
        } else intent?.getStringExtra(EXTRA_PAGE)?.let { page ->
            deepLaunch = true
            openById(page)
        }
    }

    override fun onResume() {
        super.onResume()
        val storeMode = ShellAppearance.rawMode(this)
        val storeDynamic = ShellAppearance.dynamicEnabled(this)
        if (storeMode != themeMode || storeDynamic != dynamicAccent) {
            applyAppearance(storeMode, storeDynamic, persist = false)
        }
        // Rebuilding the root here re-ran the page-enter fade every time the
        // activity resumed (native window back, file picker) and flashed the
        // list. Only the asynchronous account line needs a refresh.
        if (currentEntry == null && ::pages.isInitialized) {
            loadAccountStatus()
        }
        AppState.refreshIfStale()
    }

    override fun finish() {
        super.finish()
        // Same page pair as every other native surface, so Back out of Settings
        // is a 180ms fade, not the platform's scale/slide with a blank first frame.
        overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
    }

    override fun onDestroy() {
        signInPoll?.cancel()
        activeSheet?.close()
        if (::webHost.isInitialized) webHost.destroy()
        if (::prefs.isInitialized) prefs.destroy()
        pageScope.cancel()
        super.onDestroy()
    }

    // ------------------------------------------------------------------ shell

    /**
     * The page chrome comes from [OmbScaffoldHost]: the same 56dp bar, back
     * button, single action slot, hairline, edge-to-edge insets and page motion
     * every OmbUi screen gets.
     */
    private fun buildShell(): LinearLayout {
        scaffold = OmbScaffoldHost(
            this,
            ombTheme,
            onBack = { onBackPressedDispatcher.onBackPressed() },
            backDescription = getString(R.string.settings_native_back),
        )
        titleView = scaffold.titleView
        backButton = scaffold.backButton
        actionButton = scaffold.actionButton
        topBarHairline = scaffold.hairline
        content = scaffold.content
        scrollHost = scaffold.scrollHost
        prefsHost = scaffold.overlayHost
        scaffold.applyWindowBackground()
        return scaffold.root
    }

    private fun tintShell() {
        scaffold.applyWindowBackground()
        scaffold.retheme(ombTheme)
        actionButton.iconTint = android.content.res.ColorStateList.valueOf(
            if (actionBusy) ombTheme.colors.faint else ombTheme.colors.label,
        )
    }

    // ------------------------------------------------------------------- theme

    private fun storedThemeMode(): String? = try {
        getSharedPreferences(UI_PREFS, MODE_PRIVATE).getString(PREF_THEME_MODE, null)
    } catch (_: Throwable) {
        null
    }

    /**
     * The native mode when the person has chosen one; otherwise the wave-1/2
     * boolean, and finally the shell's dark default. The web app's stored skin
     * only seeds the mode on first run (see [syncWebPrefs]).
     */
    private fun resolveThemeMode(): String {
        storedThemeMode()?.takeIf { it in THEME_MODES }?.let { return it }
        val sp = getSharedPreferences(UI_PREFS, MODE_PRIVATE)
        return if (sp.contains(PREF_DARK)) {
            if (sp.getBoolean(PREF_DARK, true)) MODE_DARK else MODE_LIGHT
        } else {
            MODE_DARK
        }
    }

    private fun buildTheme(mode: String, dynamic: Boolean): OmbTheme {
        val base = when (mode) {
            MODE_SYSTEM -> OmbTheme.system(this)
            MODE_LIGHT -> OmbTheme.light()
            MODE_AMOLED -> OmbTheme.amoled()
            else -> OmbTheme.dark()
        }
        return if (dynamic) OmbTheme.dynamicAccent(base, this) else base
    }

    internal fun currentThemeMode(): String = themeMode

    internal fun dynamicAccentEnabled(): Boolean = dynamicAccent

    /**
     * Applies light/dark from the legacy call sites (the web host chrome and the
     * old appearance skin bridge). AMOLED and system are native-only choices and
     * are not collapsed by a stray boolean.
     */
    internal fun applyTheme(dark: Boolean) {
        if (themeMode == MODE_AMOLED || themeMode == MODE_SYSTEM) {
            renderCurrentPage()
            return
        }
        applyAppearance(if (dark) MODE_DARK else MODE_LIGHT, dynamicAccent, persist = false)
    }

    /** Called by the appearance page after the person picks a mode / accent source. */
    internal fun applyAppearanceMode(mode: String, accent: Boolean) {
        applyAppearance(mode, accent, persist = true)
    }

    /**
     * Applies the daylight, ink or AMOLED token set to the whole open settings
     * surface (and to the web host's chrome). The activity is deliberately not
     * recreated: the open page survives and the web host's WebView is kept.
     */
    private fun applyAppearance(mode: String, accent: Boolean, persist: Boolean) {
        val next = buildTheme(mode, accent)
        val modeChanged = next.mode != ombTheme.mode
        val accentChanged = accent != dynamicAccent
        themeMode = mode
        dynamicAccent = accent
        ombTheme = next
        ombUi.theme = next
        ui.setTheme(SettingsTheme.forOmb(next))
        if (::scaffold.isInitialized) scaffold.retheme(next)
        if (activeSheet?.isShowing == true) activeSheet?.retheme(next)
        if (persist) {
            ShellAppearance.setRawMode(this, mode)
            ShellAppearance.setDynamicEnabled(this, accent)
            // Mirror the choice to the web app's own skin keys so the WebView
            // fallback and the native surface never disagree about the skin.
            writeWebSkin(mode)
        }
        if (modeChanged || accentChanged || persist) {
            tintShell()
            if (::webHost.isInitialized) webHost.applyTheme()
        }
        renderCurrentPage()
    }

    private fun writeWebSkin(mode: String) {
        val skin = when (mode) {
            MODE_LIGHT -> SettingsWebPrefs.SKIN_LIGHT
            MODE_DARK, MODE_AMOLED -> SettingsWebPrefs.SKIN_DARK
            else -> SettingsWebPrefs.SKIN_SYSTEM
        }
        if (!::prefs.isInitialized) return
        prefs.write(SettingsWebPrefs.KEY_SKIN, skin) { ok ->
            if (ok) {
                prefs.applySkinToMain(skin)
                Thread({
                    SettingsApi.reportWindowPrefs(this, "appearance.skin", skin)
                }, "omb-settings-prefs").start()
            }
        }
    }

    /** Called by the legacy appearance bridge after the web skin changed. */
    internal fun onAppearanceSkinChanged(skin: String) {
        val mode = when (skin) {
            SettingsWebPrefs.SKIN_LIGHT -> MODE_LIGHT
            SettingsWebPrefs.SKIN_DARK -> MODE_DARK
            else -> MODE_SYSTEM
        }
        applyAppearance(mode, dynamicAccent, persist = false)
    }

    private fun syncWebPrefs() {
        prefs.read { values ->
            val nextAdvanced = values[SettingsWebPrefs.KEY_ADVANCED]?.let { it == "1" || it == "true" }
            val skin = values[SettingsWebPrefs.KEY_SKIN]
            main.post {
                if (nextAdvanced != null && nextAdvanced != advanced) {
                    advanced = nextAdvanced
                    getSharedPreferences(UI_PREFS, MODE_PRIVATE).edit().putBoolean(PREF_ADVANCED, nextAdvanced).apply()
                }
                // The web skin seeds the native mode only when no native choice
                // was ever stored (first run after the wave-3 migration).
                if (!OmbThemeStore.hasStoredMode(this@SettingsActivity) && skin != null) {
                    val mode = when (skin) {
                        SettingsWebPrefs.SKIN_LIGHT -> MODE_LIGHT
                        SettingsWebPrefs.SKIN_DARK -> MODE_DARK
                        else -> MODE_SYSTEM
                    }
                    applyAppearance(mode, dynamicAccent, persist = true)
                } else if (currentEntry == null) {
                    showRoot()
                }
            }
        }
    }

    // ------------------------------------------------------------------- root

    internal fun showRoot() {
        if (currentEntry == null && ::scrollHost.isInitialized) {
            rootScrollY = OmbScrollMemory.capture(scrollHost.getChildAt(0))
        }
        closeSheet()
        currentEntry = null
        backStack.clear()
        currentTitle = getString(R.string.settings_native_title)
        titleView.text = currentTitle
        titleView.setTextColor(ombTheme.colors.label)
        clearToolbarAction()
        if (::webHost.isInitialized) webHost.hide()
        val view = buildRoot()
        setNativeLayoutAction()
        scaffold.show(view)
        OmbScrollMemory.restore(view, rootScrollY)
        // The account status row resolves asynchronously; patch it when known.
        if (accountStatus.isNotBlank()) updateRootSubtitle(ROW_ACCOUNT, accountStatus)
    }

    /**
     * The Settings root: [OmbScaffold.page] grouped cards + [OmbUi] list rows,
     * walked straight from [SettingsCatalog] so row ids, order and grouping keep
     * their wave-1 contract. Every row now opens a native page.
     */
    private fun buildRoot(): View {
        val pageKey = "native:root"
        val rows = readNativeLayoutRows(pageKey)
        OmbScaffold.beginLayout(pageKey, rows.map {
            OmbScaffold.LayoutRow(it.optString("id"), it.optString("title"), it.optBoolean("visible", true))
        })
        return try {
            OmbScaffold.page(ombUi) {
                for (group in catalogSnapshot.groups.sortedBy { it.order }) {
                    val groupRows = catalogSnapshot.rows
                        .filter { (advanced || !it.requiresAdvanced) && it.groupId == group.id }
                        .sortedBy { it.order }
                    if (groupRows.isEmpty() && group.id != GROUP_APP) continue
                    val views = groupRows.mapTo(ArrayList(groupRows.size + 1)) { row -> buildRootRow(row) }
                    if (group.id == GROUP_APP) views.add(designSystemRow())
                    section(group.id, views)
                }
                card(OmbSpace.XXL) { advancedCard ->
                    advancedCard.addView(
                        ombUi.toggleRow(
                            getString(R.string.settings_advanced_mode_title),
                            getString(R.string.settings_advanced_mode_subtitle),
                            checked = advanced,
                        ) { value -> setAdvancedMode(value) },
                    )
                }
            }
        } finally {
            OmbScaffold.endLayout()
        }
    }

    private fun buildRootRow(row: SettingsCatalog.Row): View {
        val leading: View = when {
            row.id == ROW_OVERVIEW -> identityTileForPlace()
            row.id == ROW_ACCOUNT -> ombUi.personTile(accountGlyph())
            row.id == ROW_APP -> ombUi.appTile()
            else -> ombUi.iconTile(SettingsIcons.drawable(row.icon))
        }
        val tall = row.identity || row.id == ROW_OVERVIEW
        val view = ombUi.navigationRowLeading(
            leading = leading,
            title = str(row.titleKey),
            subtitle = subtitleFor(row),
            trailing = ombUi.chevron(),
            minTileHeightDp = if (tall) SettingsTheme.Dimen.rowIdentity else SettingsTheme.Dimen.rowMin,
            onClick = { openRow(row) },
        )
        view.tag = ROW_TAG + row.id
        return view
    }

    private fun identityTileForPlace(): View {
        val place = SettingsApi.placeName(this).ifBlank { getString(R.string.settings_row_this_device) }
        val workspace = try {
            WorkspaceStore(this).active()
        } catch (_: Throwable) {
            null
        }
        return ombUi.identityTile(initialsOf(place), workspace?.color)
    }

    /**
     * The design-system gallery entry, shown in "This app" for everyone so the
     * layer is discoverable. Release builds get an explanatory toast instead of
     * a dead row.
     */
    private fun designSystemRow(): View {
        val row = ombUi.navigationRowLeading(
            leading = ombUi.iconTile(R.drawable.ic_settings_appearance),
            title = getString(R.string.settings_row_design_system),
            subtitle = getString(R.string.settings_row_design_system_sub),
            trailing = ombUi.statusPill(getString(R.string.settings_row_design_system_tag), Tone.ACCENT),
            minTileHeightDp = SettingsTheme.Dimen.rowMin,
            onClick = { openDesignSystem() },
        )
        row.tag = ROW_TAG + ROW_DESIGN_SYSTEM
        return row
    }

    /** Opens the OmbUi component gallery (preview/lab, debug builds only). */
    private fun openDesignSystem() {
        if (!BuildConfig.DEBUG) {
            toast(getString(R.string.settings_design_system_debug_only))
            return
        }
        try {
            startActivity(OmbUiGalleryActivity.intent(this))
        } catch (_: Throwable) {
            toast(getString(R.string.settings_error))
        }
    }

    private fun initialsOf(name: String): String {
        val words = name.trim().split(Regex("\\s+")).filter { it.isNotBlank() }
        val text = when {
            words.size >= 2 -> "${words[0].first()}${words[1].first()}"
            name.length >= 2 -> name.take(2)
            name.isNotEmpty() -> name
            else -> "TD"
        }
        return text.uppercase()
    }

    private fun accountGlyph(): String = if (accountStatus == getString(R.string.settings_sub_signed_in)) "●" else "?"

    internal fun subtitleFor(row: SettingsCatalog.Row): String = when (row.dynamicSubtitle) {
        SettingsCatalog.DYNAMIC_PLACE_STATUS -> placeStatus()
        SettingsCatalog.DYNAMIC_ACCOUNT -> accountStatus.ifBlank { getString(R.string.settings_sub_not_signed_in) }
        SettingsCatalog.DYNAMIC_APP -> "${BuildConfig.VERSION_NAME} · ${getString(R.string.settings_sub_up_to_date)}"
        else -> row.subtitleKey?.let { str(it) } ?: ""
    }

    private fun placeStatus(): String {
        val status = HarnessStatusStore.read(this)
        return when (status?.phase) {
            HarnessPhase.READY -> getString(R.string.settings_sub_running)
            HarnessPhase.ERROR -> getString(R.string.settings_sub_needs_attention)
            HarnessPhase.STOPPED -> getString(R.string.settings_sub_stopped)
            null -> getString(R.string.settings_sub_starting)
            else -> getString(R.string.settings_sub_starting)
        }
    }

    private fun openRow(row: SettingsCatalog.Row) {
        when (row.kind) {
            SettingsCatalog.TargetKind.WEB -> openWebPage(row.page ?: row.id, str(row.titleKey))
            SettingsCatalog.TargetKind.NATIVE -> showNativePage(row.page ?: row.id, str(row.titleKey))
            SettingsCatalog.TargetKind.ROUTE -> showNativePage(row.page ?: row.id, str(row.titleKey))
            SettingsCatalog.TargetKind.TOGGLE -> setAdvancedMode(!advanced)
        }
    }

    internal fun openById(id: String) {
        android.util.Log.i("OMBUsageDetails", "SettingsActivity.openById($id)")
        val row = catalogSnapshot.rows.firstOrNull { it.id == id || it.page == id }
        if (row != null) {
            openRow(row)
            return
        }
        val title = when (id) {
            "usage-traces", "usage-trace" -> getString(R.string.surfaces_routines_history)
            "account-org" -> getString(R.string.settings_w5_org_title)
            "transfer-move" -> getString(R.string.settings_w5_move_title)
            else -> getString(R.string.settings_native_title)
        }
        showNativePage(id, title)
    }

    // ------------------------------------------------------------------- pages

    internal fun currentPageId(): String? = currentEntry?.page

    /** Opens (or re-renders) a native page; pushes the previous page on the stack. */
    internal fun showNativePage(
        page: String,
        title: String,
        push: Boolean = true,
        clearHistory: Boolean = false,
        restoreScroll: Int = 0,
    ) {
        closeSheet()
        clearToolbarAction()
        val view = pages.build(page)
        if (view == null) {
            openWebPage(page, title, push)
            return
        }
        if (::webHost.isInitialized) webHost.hide()
        if (clearHistory) backStack.clear()
        pushEntry(PageEntry(page, title, web = false), push)
        titleView.setTextColor(ombTheme.colors.label)
        titleView.text = title
        scaffold.show(view)
        OmbScrollMemory.restore(view, restoreScroll)
    }

    internal fun openWebPage(page: String, title: String, push: Boolean = true) {
        closeSheet()
        pushEntry(PageEntry(page, title, web = true), push)
        clearToolbarAction()
        titleView.setTextColor(ombTheme.colors.label)
        titleView.text = title
        scrollHost.removeAllViews()
        webHost.open(page, title)
    }

    private fun pushEntry(entry: PageEntry, push: Boolean) {
        val previous = currentEntry
        val scrollY = if (::scrollHost.isInitialized) OmbScrollMemory.capture(scrollHost.getChildAt(0)) else 0
        val previousWithScroll = previous?.copy(scrollY = scrollY)
        if (previous == null) {
            rootScrollY = scrollY
        } else {
            currentEntry = previousWithScroll
        }
        if (push && previousWithScroll != null && !(previousWithScroll.page == entry.page && previousWithScroll.web == entry.web)) {
            backStack.addLast(previousWithScroll)
        }
        currentEntry = entry
        pages.onPageChanged(entry.page)
    }

    internal fun setPageTitle(title: String) {
        currentTitle = title
        titleView.text = title
    }

    /**
     * Rebuilds the open page in place (data arrived, mutation finished, theme
     * changed). Called on the main thread only.
     */
    internal fun renderCurrentPage() {
        val entry = currentEntry ?: run {
            if (::pages.isInitialized) showRoot()
            return
        }
        if (entry.web) {
            // The web page paints itself from the web skin; only its surrounding
            // chrome colour changes, which webHost.applyTheme() already did.
            return
        }
        clearToolbarAction()
        val previousScroll = OmbScrollMemory.capture(scrollHost.getChildAt(0))
        val pageKey = "native:${entry.page}"
        val rows = readNativeLayoutRows(pageKey)
        OmbScaffold.beginLayout(pageKey, rows.map {
            OmbScaffold.LayoutRow(it.optString("id"), it.optString("title"), it.optBoolean("visible", true))
        })
        val view = try { pages.build(entry.page) } finally { OmbScaffold.endLayout() } ?: run {
            showRoot()
            return
        }
        setNativeLayoutAction()
        titleView.setTextColor(ombTheme.colors.label)
        titleView.text = entry.title
        scaffold.show(view)
        OmbScrollMemory.restore(view, previousScroll)
    }

    internal fun redrawCurrentPage() {
        renderCurrentPage()
    }

    /**
     * Registers the stores a page consumes: the first observation kicks the
     * store, and the page repaints exactly once when the store settles. A store
     * that already has data is not reloaded. This is the "collect one flow, do
     * not fetch per page" rule of the state layer, applied to Settings.
     */
    internal fun need(store: StateStore<*>, page: String, force: Boolean = false) {
        val state = store.state.value
        if (force || (state.data == null && !state.loading)) store.refresh(force)
        val now = store.state.value
        if (now.loading) watchStore(store, page)
    }

    private fun watchStore(store: StateStore<*>, page: String) {
        if (settleJobs[store]?.isActive == true) return
        settleJobs[store] = pageScope.launch {
            store.state.first { !it.loading }
            settleJobs.remove(store)
            if (currentPageId() == page) renderCurrentPage()
        }
    }

    /** One shared AppState domain refresh when a page needs it and it has no snapshot yet. */
    internal fun ensureAppState(domain: String) {
        when (domain) {
            "config" -> if (AppState.configFlow.value.data == null) AppState.refreshConfig()
            "usage" -> if (AppState.usageFlow.value.data == null) AppState.refreshUsage()
            "bots" -> if (AppState.botsFlow.value.data == null) AppState.refreshBots()
        }
    }

    /** Live shared state: the account row and cloud status follow AppState, not their own poll. */
    private fun collectSharedState() {
        pageScope.launch {
            AppState.configFlow.collect { resource ->
                val data = resource.data ?: return@collect
                val next = when {
                    data.cloudSignedIn && !data.cloudEmail.isNullOrBlank() ->
                        getString(R.string.settings_sub_signed_in) + " · " + data.cloudEmail
                    data.cloudSignedIn -> getString(R.string.settings_sub_signed_in)
                    data.cloudStatus == "connecting" -> getString(R.string.settings_sub_connecting)
                    else -> getString(R.string.settings_sub_not_signed_in)
                }
                if (next != accountStatus) {
                    accountStatus = next
                    if (currentEntry == null) {
                        updateRootSubtitle(ROW_ACCOUNT, accountStatus)
                        rebuildAccountGlyph()
                    }
                }
            }
        }
    }

    // ----------------------------------------------------------------- sheets

    /**
     * Shows one sheet as a navigation level above the open page. Back closes it
     * first (see [goBack]); a newer sheet replaces an older one. The dismissal
     * callback repaints the page so an action taken inside the sheet is visible.
     */
    internal fun presentSheet(
        config: OmbSheetConfig,
        onDismissed: (() -> Unit)? = null,
        content: (OmbSheetController) -> View,
    ): OmbSheetController {
        activeSheet?.close()
        lateinit var controller: OmbSheetController
        controller = OmbSheet.show(this, ombTheme, config, onDismissed = {
            if (activeSheet === controller) activeSheet = null
            onDismissed?.invoke()
            if (currentEntry != null && !currentEntry!!.web) renderCurrentPage()
        }, content = content)
        activeSheet = controller
        return controller
    }

    private fun closeSheet() {
        activeSheet?.close()
        activeSheet = null
    }

    /** A yes/no confirmation with the shared predictive-back dismiss behaviour. */
    internal fun confirm(
        title: CharSequence,
        message: CharSequence,
        confirmLabel: CharSequence,
        danger: Boolean = false,
        onConfirm: () -> Unit,
    ) {
        val dialog = MaterialAlertDialogBuilder(this)
            .setTitle(title)
            .setMessage(message)
            .setPositiveButton(confirmLabel) { _, _ -> onConfirm() }
            .setNegativeButton(android.R.string.cancel, null)
            .create()
        dialog.setOnShowListener {
            if (danger) dialog.getButton(androidx.appcompat.app.AlertDialog.BUTTON_POSITIVE)?.setTextColor(ombTheme.colors.danger)
        }
        dialog.show()
        dialog.enablePredictiveDismiss()
    }

    // --------------------------------------------------------------- toolbar

    /** Installs the single top-bar action (the AI page's refresh). */
    internal fun setToolbarAction(iconRes: Int, description: String, onClick: () -> Unit) {
        actionButton.setIconResource(iconRes)
        actionButton.contentDescription = description
        actionButton.visibility = View.VISIBLE
        actionButton.isEnabled = true
        actionButton.alpha = 1f
        actionBusy = false
        actionButton.iconTint = android.content.res.ColorStateList.valueOf(ombTheme.colors.label)
        actionButton.setOnClickListener { onClick() }
    }

    internal fun clearToolbarAction() {
        actionBusy = false
        actionButton.animate().cancel()
        actionButton.rotation = 0f
        actionButton.visibility = View.GONE
        actionButton.setOnClickListener(null)
    }

    private fun setNativeLayoutAction() {
        if (!::scaffold.isInitialized) return
        scaffold.menuButton.setIconResource(R.drawable.ic_settings_advanced)
        scaffold.menuButton.contentDescription = getString(R.string.settings_edit_layout)
        scaffold.menuButton.visibility = View.VISIBLE
        scaffold.menuButton.setOnClickListener { showNativeLayoutEditor() }
    }

    private fun readNativeLayoutRows(pageKey: String): MutableList<JSONObject> {
        val prefs = getSharedPreferences("moze_layout_config", MODE_PRIVATE)
        val raw = prefs.getString("record", null)
            ?: prefs.getString("lastKnownGood", null)
            ?: return mutableListOf()
        val root = runCatching { JSONObject(raw) }.getOrNull() ?: return mutableListOf()
        val config = root.optJSONObject("config") ?: root
        val pages = config.optJSONObject("pages") ?: return mutableListOf()
        val rows = pages.optJSONArray(pageKey) ?: return mutableListOf()
        return MutableList(rows.length()) { rows.optJSONObject(it) ?: JSONObject() }
    }

    private fun saveNativeLayoutRows(pageKey: String, rows: List<JSONObject>) {
        val prefs = getSharedPreferences("moze_layout_config", MODE_PRIVATE)
        val recordText = prefs.getString("record", null)
        val record = recordText?.let { runCatching { JSONObject(it) }.getOrNull() }
        val savedConfig = record?.optJSONObject("config")
            ?: prefs.getString("lastKnownGood", null)?.let { runCatching { JSONObject(it) }.getOrNull() }
            ?: JSONObject().put("version", 1).put("density", "comfortable").put("pages", JSONObject())
        val config = JSONObject(savedConfig.toString())
        val pages = config.optJSONObject("pages") ?: JSONObject().also { config.put("pages", it) }
        pages.put(pageKey, JSONArray(rows))
        val history = record?.optJSONArray("history")?.let { JSONArray(it.toString()) } ?: JSONArray()
        if (record?.optJSONObject("config") != null) history.put(record.getJSONObject("config"))
        while (history.length() > 20) history.remove(0)
        val nextRecord = JSONObject().put("config", config).put("history", history)
        check(prefs.edit().putString("record", nextRecord.toString())
            .putString("lastKnownGood", config.toString()).commit())
    }

    private fun showNativeLayoutEditor() {
        val pageKey = OmbScaffold.activeLayoutPage ?: currentEntry?.let { "native:${it.page}" } ?: "native:root"
        val sectionMap = OmbScaffold.activeLayoutSections.associateBy { it.id }
        val savedRows = readNativeLayoutRows(pageKey)
        val orderedSections = savedRows.mapNotNull { sectionMap[it.optString("id")] } +
            OmbScaffold.activeLayoutSections.filter { it.id !in savedRows.map { row -> row.optString("id") } }
        val stored = savedRows.associateBy { it.optString("id") }
        val rows = orderedSections.map { section ->
            (stored[section.id] ?: JSONObject()).put("id", section.id).put("title", section.title)
                .put("visible", stored[section.id]?.optBoolean("visible", true) ?: (section.view.visibility == View.VISIBLE))
        }.toMutableList()
        if (rows.isEmpty()) {
            MaterialAlertDialogBuilder(this).setTitle(R.string.settings_edit_layout)
                .setMessage(R.string.settings_layout_no_sections)
                .setPositiveButton(android.R.string.ok, null).show()
            return
        }
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(24, 8, 24, 8) }
        val scroll = ScrollView(this).apply { addView(body) }
        lateinit var dialog: androidx.appcompat.app.AlertDialog
        fun redraw() {
            body.removeAllViews()
            rows.forEachIndexed { index, row ->
                val line = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = android.view.Gravity.CENTER_VERTICAL }
                val title = TextView(this).apply { text = row.optString("title"); maxLines = 2; layoutParams = LinearLayout.LayoutParams(0, android.view.ViewGroup.LayoutParams.WRAP_CONTENT, 1f) }
                val visible = androidx.appcompat.widget.SwitchCompat(this).apply { isChecked = row.optBoolean("visible", true); setOnCheckedChangeListener { _, checked -> row.put("visible", checked) } }
                val up = MaterialButton(this, null, com.google.android.material.R.attr.materialButtonOutlinedStyle).apply { text = "↑"; isEnabled = index > 0; setOnClickListener { rows.add(index - 1, rows.removeAt(index)); redraw() } }
                val down = MaterialButton(this, null, com.google.android.material.R.attr.materialButtonOutlinedStyle).apply { text = "↓"; isEnabled = index < rows.lastIndex; setOnClickListener { rows.add(index + 1, rows.removeAt(index)); redraw() } }
                line.addView(title); line.addView(visible); line.addView(up); line.addView(down); body.addView(line)
            }
        }
        redraw()
        dialog = MaterialAlertDialogBuilder(this).setTitle(R.string.settings_edit_layout).setView(scroll)
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(R.string.settings_save_layout, null).create()
        dialog.setOnShowListener { dialog.getButton(androidx.appcompat.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            try { saveNativeLayoutRows(pageKey, rows); renderCurrentPage(); dialog.dismiss() }
            catch (error: Throwable) { toast(getString(R.string.settings_layout_save_failed, error.message ?: "")) }
        } }
        dialog.show()
    }

    /** Puts the toolbar action into its "working" state (dimmed + spinning). */
    internal fun setToolbarBusy(busy: Boolean) {
        if (!::actionButton.isInitialized || actionButton.visibility != View.VISIBLE) return
        actionBusy = busy
        actionButton.isEnabled = !busy
        actionButton.iconTint = android.content.res.ColorStateList.valueOf(
            if (busy) ombTheme.colors.faint else ombTheme.colors.label,
        )
        actionButton.animate().cancel()
        if (busy && ombUi.animationsEnabled()) {
            actionButton.rotation = 0f
            startActionSpin()
        } else {
            actionButton.rotation = 0f
        }
    }

    private fun startActionSpin() {
        actionButton.animate().rotationBy(360f)
            .setDuration(720)
            .setInterpolator(android.view.animation.LinearInterpolator())
            .withEndAction {
                if (actionBusy && ombUi.animationsEnabled()) startActionSpin() else actionButton.rotation = 0f
            }
            .start()
    }

    private fun goBack() {
        // 1. the sheet layer, 2. the page stack, 3. the activity.
        if (activeSheet != null) {
            val sheet = activeSheet
            if (sheet?.handleBack() == true) return
            activeSheet = null
            if (currentEntry != null && !currentEntry!!.web) renderCurrentPage()
            return
        }
        if (::webHost.isInitialized && webHost.visible) {
            webHost.hide()
        }
        val previous = backStack.removeLastOrNull()
        if (previous == null) {
            // A page opened by a caller (deep link / surface route) returns to
            // that caller instead of dumping the person on the settings root.
            if (currentEntry == null || deepLaunch) {
                finish()
            } else {
                showRoot()
            }
            return
        }
        if (previous.web) {
            openWebPage(previous.page, previous.title, push = false)
        } else {
            showNativePage(previous.page, previous.title, push = false, restoreScroll = previous.scrollY)
        }
    }

    internal fun toast(text: String) {
        val anchor = findViewById<android.view.View>(android.R.id.content) ?: return
        OmbM3Components.snackbar(anchor, ombTheme, text).show()
    }

    // ---------------------------------------------------------------- advanced

    internal fun advancedMode(): Boolean = advanced

    internal fun setAdvancedMode(enabled: Boolean) {
        if (advanced == enabled) return
        advanced = enabled
        getSharedPreferences(UI_PREFS, MODE_PRIVATE).edit().putBoolean(PREF_ADVANCED, enabled).apply()
        prefs.write(SettingsWebPrefs.KEY_ADVANCED, if (enabled) "1" else "0")
        Thread({
            SettingsApi.reportWindowPrefs(this, "appearance.advanced", enabled)
        }, "omb-settings-prefs").start()
        showRoot()
        toast(getString(R.string.settings_advanced_saved))
    }

    internal fun updateRootSubtitle(rowId: String, subtitle: String) {
        val tagged = scrollHost.findViewWithTag<View>(ROW_TAG + rowId) ?: return
        val column = (tagged as? LinearLayout)?.getChildAt(1) as? LinearLayout ?: return
        if (column.childCount > 1) {
            (column.getChildAt(1) as? TextView)?.text = subtitle
        } else if (subtitle.isNotBlank()) {
            column.addView(
                ombUi.text(subtitle, ombTheme.type.footnote, ombTheme.colors.sublabel, maxLines = 2).apply {
                    setPadding(0, ombUi.dp(2), 0, 0)
                },
            )
        }
    }

    // ---------------------------------------------------------------- accounts

    private fun loadAccountStatus() {
        // AppState already owns the cloud snapshot; only fall back to a direct
        // read while the shared store has nothing yet (first cold paint).
        AppState.configFlow.value.data?.let { data ->
            accountStatus = when {
                data.cloudSignedIn && !data.cloudEmail.isNullOrBlank() ->
                    getString(R.string.settings_sub_signed_in) + " · " + data.cloudEmail
                data.cloudSignedIn -> getString(R.string.settings_sub_signed_in)
                data.cloudStatus == "connecting" -> getString(R.string.settings_sub_connecting)
                else -> getString(R.string.settings_sub_not_signed_in)
            }
            if (currentEntry == null) {
                updateRootSubtitle(ROW_ACCOUNT, accountStatus)
                rebuildAccountGlyph()
            }
            return
        }
        if (loadingStatus) return
        loadingStatus = true
        Thread({
            val state = SettingsApi.cloudState(this)
            val status = state?.optString("status").orEmpty()
            val email = state?.optJSONObject("account")?.optString("email").orEmpty()
            val next = when {
                status == "signed-in" && email.isNotBlank() -> getString(R.string.settings_sub_signed_in) + " · " + email
                status == "signed-in" -> getString(R.string.settings_sub_signed_in)
                status == "connecting" -> getString(R.string.settings_sub_connecting)
                status == "unavailable" -> getString(R.string.settings_sub_unavailable)
                else -> getString(R.string.settings_sub_not_signed_in)
            }
            main.post {
                loadingStatus = false
                accountStatus = next
                if (currentEntry == null) {
                    updateRootSubtitle(ROW_ACCOUNT, accountStatus)
                    rebuildAccountGlyph()
                }
            }
        }, "omb-settings-account").start()
    }

    private fun rebuildAccountGlyph() {
        if (currentEntry != null) return
        val expected = accountGlyph()
        val row = scrollHost.findViewWithTag<View>(ROW_TAG + ROW_ACCOUNT) ?: return
        val first = (row as? LinearLayout)?.getChildAt(0) as? TextView ?: return
        if (first.text.toString() != expected) first.text = expected
    }

    // ---------------------------------------------------------------- transfers

    /** Opens the system file picker for one `.ombbackup` file (restore). */
    internal fun pickBackupFile(callback: (Uri?) -> Unit) {
        pendingBackupPick = callback
        try {
            backupPicker.launch(arrayOf("*/*"))
        } catch (_: Throwable) {
            pendingBackupPick = null
            callback(null)
        }
    }

    /** The system picker for one document (a theme export, for import). */
    internal fun pickDocument(callback: (Uri?) -> Unit) = pickBackupFile(callback)

    internal fun importFilesIntoWorkspace(callback: (Int, String?) -> Unit) {
        pendingImport = callback
        try {
            importLauncher.launch(arrayOf("*/*"))
        } catch (t: Throwable) {
            pendingImport = null
            callback(0, getString(R.string.settings_transfer_import_failed))
        }
    }

    internal fun exportDiagnostics(callback: (String?) -> Unit) {
        toast(getString(R.string.settings_transfer_building))
        Thread({
            val path = try {
                DiagnosticsExporter.exportAndShare(this)
            } catch (_: Throwable) {
                null
            }
            main.post {
                callback(path)
                toast(
                    if (path != null) getString(R.string.settings_transfer_exported)
                    else getString(R.string.settings_transfer_export_failed),
                )
            }
        }, "omb-settings-export").start()
    }

    // ----------------------------------------------------------------- helpers

    internal fun copyText(text: String): Boolean = try {
        val clipboard = getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager
        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("OpenMausBot", text))
        true
    } catch (_: Throwable) {
        false
    }

    internal fun openSystemAppSettings() {
        try {
            startActivity(
                Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName")),
            )
        } catch (_: Throwable) {
            toast(getString(R.string.settings_error))
        }
    }

    /** Opens a link in the system browser (cloud verification page, billing, releases). */
    internal fun openExternal(url: String) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: Throwable) {
            toast(getString(R.string.settings_error))
        }
    }

    internal fun openNotificationSettings() {
        try {
            startActivity(
                Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName),
            )
        } catch (_: Throwable) {
            openSystemAppSettings()
        }
    }

    internal fun openAccessibilitySettings() {
        AccessibilityShortcut.openSettings(this)
    }

    internal fun notificationsAllowed(): Boolean = NotificationHelper.notificationsAllowed(this)

    internal fun accessibilityEnabled(): Boolean = AccessibilityShortcut.isEnabled(this)

    internal fun str(key: String): String {
        if (key.isBlank()) return ""
        val id = resources.getIdentifier(key, "string", packageName)
        return if (id != 0) getString(id) else key
    }

    internal fun confirmRestartServer() {
        confirm(
            getString(R.string.settings_overview_restart),
            getString(R.string.settings_overview_restart_confirm),
            getString(R.string.settings_overview_restart),
        ) {
            HarnessService.restart(this)
            toast(getString(R.string.settings_overview_restarting))
        }
    }

    /** The live cloud sign-in poll, owned by the account page while it is open. */
    internal fun startSignInPoll(onState: (SettingsData.CloudAccountState) -> Unit) {
        signInPoll?.cancel()
        signInPoll = pageScope.launch {
            while (true) {
                kotlinx.coroutines.delay(2_000)
                if (currentPageId() != "account") break
                val next = try {
                    SettingsData.pollCloudSignIn(this@SettingsActivity)
                } catch (_: Throwable) {
                    continue
                }
                SettingsData.applyCloudState(next)
                onState(next)
                if (!next.connecting) break
            }
        }
    }

    internal fun stopSignInPoll() {
        signInPoll?.cancel()
        signInPoll = null
    }

    /**
     * Makes sure the cloud sign-in poll runs while the account page shows a
     * connecting state (a sign-in can outlive the page or start from the server
     * side, so the page cannot assume its own start call began the poll).
     */
    internal fun ensureSignInPoll(onState: (SettingsData.CloudAccountState) -> Unit) {
        if (signInPoll?.isActive == true) return
        startSignInPoll(onState)
    }

    companion object {
        const val EXTRA_PAGE = "com.openmausbot.android.extra.SETTINGS_PAGE"
        private const val EXTRA_PROVIDER_INSTANCE = "com.openmausbot.android.extra.PROVIDER_INSTANCE"
        private const val UI_PREFS = "omb_ui"
        private const val PREF_ADVANCED = "settings_advanced"
        private const val PREF_DARK = "settings_native_dark"
        private const val PREF_THEME_MODE = "settings_theme_mode"
        private const val PREF_DYNAMIC_ACCENT = "settings_dynamic_accent"

        const val MODE_SYSTEM = "system"
        const val MODE_LIGHT = "light"
        const val MODE_DARK = "dark"
        const val MODE_AMOLED = "amoled"
        private val THEME_MODES = setOf(MODE_SYSTEM, MODE_LIGHT, MODE_DARK, MODE_AMOLED)

        private const val ROW_TAG = "settings-row:"
        private const val ROW_OVERVIEW = "overview"
        private const val ROW_ACCOUNT = "account"
        private const val ROW_APP = "app"
        private const val ROW_DESIGN_SYSTEM = "design-system"
        private const val GROUP_APP = "app"

        fun intent(context: android.content.Context, page: String? = null): Intent =
            Intent(context, SettingsActivity::class.java).apply {
                if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                page?.let { putExtra(EXTRA_PAGE, it) }
            }

        internal fun providerSetupIntent(context: android.content.Context, instanceId: String): Intent =
            intent(context).putExtra(EXTRA_PROVIDER_INSTANCE, instanceId)
    }
}
