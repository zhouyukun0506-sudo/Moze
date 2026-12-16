package com.openmausbot.android.app


import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.openmausbot.android.NativeBackLayer
import com.openmausbot.android.NativePredictivePreview
import com.openmausbot.android.HarnessService
import com.openmausbot.android.MainActivity
import com.openmausbot.android.NotificationHelper
import com.openmausbot.android.OmbSheet
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbTheme
import com.openmausbot.android.OmbUi
import com.openmausbot.android.R
import com.openmausbot.android.feature.home.HomePage
import com.openmausbot.android.SettingsActivity
import com.openmausbot.android.SurfacesActivity
import com.openmausbot.android.SurfacesPages
import com.openmausbot.android.core.nav.OmbBreakpoints
import com.openmausbot.android.core.nav.OmbNavigator
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.ui.OmbBottomNavigation
import com.openmausbot.android.core.ui.ShellAppearance
import com.openmausbot.android.feature.surfaces.SurfacesRoute
import com.openmausbot.android.feature.chat.ChatPage
import com.openmausbot.android.feature.chat.NativeChatEntry
import com.openmausbot.android.feature.web.WebFallbackRoute

/**
 * The native app shell: one activity, one page stack, one sheet layer.
 *
 * This is the FlClash model on Android Views:
 *
 *  - **pages** are [com.openmausbot.android.core.nav.OmbPage]s hosted by an
 *    [OmbNavigator] (push/pop with the 180ms fade + 8dp rise motion); every
 *    page draws with the OmbUi design system and has no chrome of its own;
 *  - **sheets** are [OmbSheet] overlays that sit above the page and are closed
 *    by back before the page stack moves (the FlClash nested-sheet order);
 *  - **state** is the [AppState] object: pages collect flows, nobody fetches;
 *  - **the engine is untouched**: the server, harnesses, WebView, storage,
 *    MCP/bridge and native surfaces keep their existing implementations. The
 *    shell only navigates to them, and the full WebView UI stays one page away
 *    through [com.openmausbot.android.feature.web.WebFallbackRoute].
 *
 * Entry: MainActivity starts this activity only when `AppFlags.shellEnabled()`
 * is true (shipped flag off, or the verification intent extra). When the
 * fallback WebView is opened from here, MainActivity carries
 * `EXTRA_WEB_FALLBACK` so it does not bounce back — the back stack is
 * `shell → WebView → shell`, exactly like a page.
 */
class AppShellActivity : ComponentActivity(), OmbPageHost {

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

    private val handler = Handler(Looper.getMainLooper())
    private var poller: Runnable? = null
    private var lastResumeRefresh = 0L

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
            if (navigator.handleBack(this@AppShellActivity)) return
            // Nothing left to go back to: hand the gesture to the system so the
            // activity closes with the platform's own predictive-back behaviour.
            isEnabled = false
            onBackPressedDispatcher.onBackPressed()
            isEnabled = true
        }
    }

    // ---------------------------------------------------------------- lifecycle

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        AppState.init(this)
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
        applyWindowChrome()
        installWidthCap()

        navigator = OmbNavigator(pageHost).apply {
            onStackChanged = {
                refreshSystemBarIcons()
                updateBottomNavigation()
            }
        }
        installBottomNavigation()
        onBackPressedDispatcher.addCallback(this, backCallback)
        intent?.getStringExtra(EXTRA_OPEN_PAGE)?.trim()?.takeIf { it.isNotEmpty() }?.let { page ->
            Log.i(TAG, "shell route: open_page=$page")
            HomePage.pendingPage = page
        }
        if (intent?.getBooleanExtra(EXTRA_OPEN_MENU, false) == true) {
            Log.i(TAG, "shell route: open_menu")
            HomePage.pendingMenu = true
        }
        if (intent?.getBooleanExtra(EXTRA_OPEN_NEW_BOT, false) == true) {
            Log.i(TAG, "shell route: open_new_bot")
            HomePage.pendingNewBot = true
        }
        intent?.getStringExtra(EXTRA_NEW_BOT_NAME)?.trim()?.takeIf { it.isNotEmpty() }?.let { name ->
            Log.i(TAG, "shell route: new_bot_name=$name delete=${intent.getBooleanExtra(EXTRA_DELETE_BOT, false)}")
            HomePage.pendingNewBotName = name
            HomePage.pendingDeleteBot = intent.getBooleanExtra(EXTRA_DELETE_BOT, false)
        }
        navigator.setRoot(HomePage(), this)

        HarnessService.start(this)
        AppState.refreshAll()
        Log.i(TAG, "cutover: shell started: bot=${intent?.getStringExtra(NotificationHelper.EXTRA_BOT_ID).orEmpty()} " +
            "thread=${intent?.getStringExtra(NotificationHelper.EXTRA_THREAD_ID).orEmpty()} " +
            "action=${intent?.action} data=${intent?.data}")
        // Route the launch intent on a fresh create only: after a configuration
        // change or process death the pages are rebuilt, and re-routing the same
        // intent would push a second conversation page.
        if (savedInstanceState == null) openFromIntent(intent)
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        openFromIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        syncThemeFromStore()
        updateBottomNavigation()
        val now = System.currentTimeMillis()
        if (now - lastResumeRefresh > 2_000L) {
            lastResumeRefresh = now
            AppState.refreshAll()
        }
        startPolling()
    }

    override fun onPause() {
        stopPolling()
        super.onPause()
    }

    override fun onDestroy() {
        stopPolling()
        if (::navigator.isInitialized) navigator.dispose()
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        // A fold/unfold or rotation can cross the breakpoint: rebuild the pages
        // so their layouts re-evaluate instead of stretching.
        handler.post {
            refreshSystemBarIcons()
            if (::navigator.isInitialized) navigator.rebuild(this)
        }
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
        com.openmausbot.android.OmbM3Components.snackbar(anchor, theme, message).apply {
            bottomNavigation?.takeIf { it.visibility == android.view.View.VISIBLE }?.let { setAnchorView(it) }
        }.show()
    }

    private fun installBottomNavigation() {
        val navigation = OmbBottomNavigation(
            this,
            theme,
            onHome = { updateBottomNavigation() },
            onInbox = { SurfacesRoute.open(this, SurfacesRoute.INBOX) },
            onTasks = { SurfacesRoute.open(this, SurfacesRoute.ROUTINES) },
            onMore = { startActivity(SurfacesActivity.intent(this, SurfacesPages.HUB, fromHub = true)) },
        )
        navigation.onReservedHeightChanged = { updateBottomNavigation() }
        contentRoot.addView(navigation, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM,
        ))
        bottomNavigation = navigation
        androidx.core.view.ViewCompat.requestApplyInsets(navigation)
        updateBottomNavigation()
    }

    private fun updateBottomNavigation() {
        val navigation = bottomNavigation ?: return
        if (!::navigator.isInitialized) return
        val visible = navigator.depth <= 1
        navigation.visibility = if (visible) View.VISIBLE else View.GONE
        navigation.setSelected(0)
        (pageHost.layoutParams as FrameLayout.LayoutParams).bottomMargin = if (visible) navigation.reservedHeight() else 0
        pageHost.requestLayout()
    }

    // -------------------------------------------------------------- navigation

    /**
     * Routes the launch contract the shell owns after cutover.
     *
     * MainActivity is the exported trampoline: it forwards the original launch
     * (VIEW data, notification extras, thread id, share extras) to this activity
     * instead of dropping it. This is the one place that decides where a launch
     * lands:
     *
     *  - **share/save** (ACTION_SEND / SEND_MULTIPLE): sharing is still a
     *    WebView-only route this wave, so the whole intent is forwarded to the
     *    fallback page (`shell -> web -> shell` on the back stack);
     *  - **`ombnative://chat` deep link / notification thread target**: the native
     *    chat window when [NativeChatEntry.open] succeeds (chat flag on), else the
     *    WebView conversation at the exact bot/thread — the thread id is no longer
     *    dropped here — and only a bot-only target pushes the native [ChatPage];
     *  - **anything else** leaves the Home page in place.
     */
    private fun openFromIntent(intent: Intent?) {
        if (intent == null || !::navigator.isInitialized) return
        // Deterministic debug/notification routes: open a native surface or a
        // native settings page without walking the list by hand.
        intent.getStringExtra(EXTRA_OPEN_SURFACE)?.trim()?.takeIf { it.isNotEmpty() }?.let { surface ->
            Log.i(TAG, "shell route: open_surface=$surface")
            try {
                startActivity(SurfacesActivity.intent(this, surface.lowercase(), fromHub = true))
            } catch (t: Throwable) {
                Log.w(TAG, "open_surface failed", t)
            }
            return
        }
        intent.getStringExtra(EXTRA_OPEN_SETTINGS_PAGE)?.trim()?.takeIf { it.isNotEmpty() }?.let { page ->
            Log.i(TAG, "shell route: open_settings_page=$page")
            try {
                startActivity(SettingsActivity.intent(this, page))
            } catch (t: Throwable) {
                Log.w(TAG, "open_settings_page failed", t)
            }
            return
        }
        if (ShellIntentRouter.isShare(intent)) {
            Log.i(TAG, "cutover: shell route: source=share action=${intent.action} -> surface=web_fallback")
            forwardShareToWebFallback(intent)
            return
        }
        val target = ShellIntentRouter.chatTargetOf(intent) ?: return
        // Consume the routing fields so a second delivery of the same intent (or
        // an onNewIntent replay) cannot route twice.
        consumeChatFields(intent)
        if (target.opensGroup) {
            if (NativeChatEntry.openGroup(this, target.groupId, target.threadId, target.skin)) {
                Log.i(TAG, "cutover: shell route: source=${target.source} group=${target.groupId} " +
                    "thread=${target.threadId.orEmpty()} -> surface=native_chat")
                return
            }
            // Native chat is off: this wave has no native room page, so the full
            // WebView app is the documented fallback for a room deep link.
            Log.i(TAG, "cutover: shell route: source=${target.source} group=${target.groupId} " +
                "-> surface=web_home (native chat off)")
            openWebFallbackLater { WebFallbackRoute.open(this) }
            return
        }
        if (target.botId.isBlank()) {
            // A thread id alone is still actionable for the WebView conversation.
            if (target.threadId != null) {
                Log.i(TAG, "cutover: shell route: source=${target.source} thread=${target.threadId} " +
                    "-> surface=web_thread (no bot id)")
                openWebFallbackLater { WebFallbackRoute.openThread(this, null, target.threadId) }
            }
            return
        }
        // 1. Native conversation, when the native chat wave's flag is on.
        if (
            NativeChatEntry.open(
                this,
                target.botId,
                target.threadId,
                target.skin,
                debugAttach = target.debugAttach,
                debugSend = target.debugSend,
                debugMode = target.debugMode,
                debugFollowUp = target.debugFollowUp,
            )
        ) {
            Log.i(TAG, "cutover: shell route: source=${target.source} bot=${target.botId} " +
                "thread=${target.threadId.orEmpty()} -> surface=native_chat")
            return
        }
        // 2. A thread target falls back to the exact WebView conversation, so a
        //    deep link or notification tap never lands on the latest thread.
        if (target.threadId != null) {
            Log.i(TAG, "cutover: shell route: source=${target.source} bot=${target.botId} " +
                "thread=${target.threadId} -> surface=web_thread (native chat off)")
            openWebFallbackLater { WebFallbackRoute.openThread(this, target.botId, target.threadId) }
            return
        }
        // 3. Bot-only target: the shell's own bot page (wave-1 behaviour).
        val pageId = "chat:${target.botId}"
        if (navigator.currentPage?.id == pageId) {
            Log.i(TAG, "cutover: shell route: source=${target.source} bot=${target.botId} -> surface=chat_page (already open)")
            return
        }
        navigator.push(ChatPage(target.botId), this)
        Log.i(TAG, "cutover: shell route: source=${target.source} bot=${target.botId} -> surface=chat_page")
    }

    /**
     * Removes the launch fields this activity has routed. The flash of the Home
     * page before a fallback conversation opens is the documented cost of the
     * WebView hand-over while native chat is off; keeping the deep-link data
     * around would let a recreated activity route the same target again.
     */
    private fun consumeChatFields(intent: Intent) {
        intent.removeExtra(NotificationHelper.EXTRA_BOT_ID)
        intent.removeExtra(NotificationHelper.EXTRA_THREAD_ID)
        intent.removeExtra(NativeChatEntry.EXTRA_BOT_ID)
        intent.removeExtra(NativeChatEntry.EXTRA_GROUP_ID)
        intent.removeExtra(NativeChatEntry.EXTRA_THREAD_ID)
        intent.removeExtra(NativeChatEntry.EXTRA_SKIN)
        if (intent.data?.scheme.equals(NativeChatEntry.DEEP_LINK_SCHEME, ignoreCase = true)) {
            intent.data = null
        }
    }

    /**
     * Share/save is a WebView-only route (§10.3), so forward the whole share
     * intent to the real MainActivity with the fallback marker (the marker stops
     * it bouncing back here). The small delay is for a cold share launch: the
     * MainActivity trampoline that started this shell must finish first, so a new
     * WebView instance is created instead of reusing the trampoline instance.
     */
    private fun forwardShareToWebFallback(intent: Intent) {
        val fallback = Intent(this, MainActivity::class.java).apply {
            action = intent.action
            type = intent.type
            data = intent.data
            clipData = intent.clipData
            putExtra(AppFlags.EXTRA_WEB_FALLBACK, true)
            intent.extras?.let { putExtras(it) }
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            addFlags(intent.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION))
        }
        openWebFallbackLater { startActivity(fallback) }
    }

    /** Runs a WebView fallback start after the trampoline hand-over has settled. */
    private fun openWebFallbackLater(block: () -> Unit) {
        handler.postDelayed({
            try {
                block()
            } catch (t: Throwable) {
                Log.w(TAG, "cutover: cannot open the WebView fallback", t)
            }
        }, FALLBACK_START_DELAY_MS)
    }

    // ------------------------------------------------------------------- theme

    private fun applyWindowChrome() {
        contentRoot.setBackgroundColor(theme.colors.surface)
        try {
            window.setBackgroundDrawable(ColorDrawable(theme.colors.surface))
        } catch (_: Throwable) {
        }
        refreshSystemBarIcons()
    }

    /**
     * Picks up an appearance change made while the shell was in the background
     * (the appearance sheet is the normal path and calls [onAppearanceChanged]).
     */
    private fun syncThemeFromStore() {
        val next = ShellAppearance.resolve(this)
        if (next.mode == theme.mode && next.colors.accent == theme.colors.accent) return
        onAppearanceChanged()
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

    /** Caps the page column on wide screens, like FlClash's content max width. */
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

    // ------------------------------------------------------------------ polling

    /**
     * A single low-frequency refresh for the whole shell. Pages do not poll:
     * the store is shared, so one tick updates Home, the unread badge and the
     * hero together without duplicating requests.
     *
     * Usage is retried on every tick until its first snapshot lands (the
     * server flushes the usage ledger before answering, so a cold start can
     * miss the initial load), then refreshed one tick in three: the hero's
     * spending line catches up without paying the ledger cost every 20s.
     */
    private fun startPolling() {
        if (poller != null) return
        val runnable = object : Runnable {
            override fun run() {
                pollTicks += 1
                AppState.refreshBots()
                AppState.refreshConfig()
                AppState.refreshBrowser()
                val usage = AppState.usageFlow.value
                if (usage.data == null || usage.error != null) {
                    AppState.refreshUsage()
                } else if (pollTicks % USAGE_EVERY_TICKS == 0) {
                    AppState.refreshUsage()
                }
                handler.postDelayed(this, POLL_MS)
            }
        }
        poller = runnable
        handler.postDelayed(runnable, POLL_MS)
    }

    private fun stopPolling() {
        poller?.let { handler.removeCallbacks(it) }
        poller = null
    }

    private var pollTicks = 0

    private companion object {
        const val TAG = "OMB-Shell"

        /** Debug/deep-link route: open a native surface ("usage", "inbox", …). */
        const val EXTRA_OPEN_SURFACE = "com.openmausbot.android.extra.OPEN_SURFACE"

        /** Debug route: push a shell page by id (e.g. "announcements"). */
        const val EXTRA_OPEN_PAGE = "com.openmausbot.android.extra.OPEN_PAGE"

        /** Debug route: open the shell menu when Home appears. */
        const val EXTRA_OPEN_MENU = "com.openmausbot.android.extra.OPEN_MENU"

        /** Debug verification: create a bot with this name on Home show. */
        const val EXTRA_NEW_BOT_NAME = "com.openmausbot.android.extra.NEW_BOT_NAME"

        /** Debug verification: delete [EXTRA_NEW_BOT_NAME] instead of creating it. */
        const val EXTRA_DELETE_BOT = "com.openmausbot.android.extra.DELETE_BOT"

        /** Debug route: open the New bot sheet when Home appears. */
        const val EXTRA_OPEN_NEW_BOT = "com.openmausbot.android.extra.OPEN_NEW_BOT"

        /** Debug/deep-link route: open a native settings page ("usage-traces", …). */
        const val EXTRA_OPEN_SETTINGS_PAGE = "com.openmausbot.android.extra.OPEN_SETTINGS_PAGE"

        const val POLL_MS = 20_000L

        /** One usage refresh per three UI ticks (about a minute). */
        const val USAGE_EVERY_TICKS = 3

        /**
         * Lets the MainActivity trampoline that started this shell finish before a
         * fallback WebView page is started, so a cold deep link/share cannot be
         * routed back into the trampoline instance.
         */
        const val FALLBACK_START_DELAY_MS = 250L
    }
}

/**
 * The launch contract the shell owns once it is the default surface.
 *
 * MainActivity (the exported entry point) forwards its launch intent here, so
 * this object is the single parser for the three shapes a launch can take:
 *
 *  - `ombnative://chat?botId=…&groupId=…&threadId=…&skin=…` (VIEW),
 *  - the native chat action with its `…extra.chat.*` extras,
 *  - a notification tap with `NotificationHelper.EXTRA_BOT_ID/EXTRA_THREAD_ID`
 *    (MainActivity copies them; the shell accepts them directly as well).
 *
 * The parser is pure (it only reads an [Intent]/[Uri]), which is what makes the
 * on-device self-test below possible without a UI.
 */
internal object ShellIntentRouter {

    data class ChatTarget(
        val botId: String,
        val groupId: String,
        val threadId: String?,
        val skin: String?,
        /** Debug/smoke only: attach this file path before sending. */
        val debugAttach: String? = null,
        /** Debug/smoke only: send this text when the thread is ready. */
        val debugSend: String? = null,
        /** Debug/smoke only: goal mode and followUp for the debug send. */
        val debugMode: String? = null,
        val debugFollowUp: String? = null,
        /** Where the target came from: deep_link / action / notification. */
        val source: String,
    ) {
        val opensGroup: Boolean get() = groupId.isNotBlank()
    }

    fun isShare(intent: Intent?): Boolean {
        val action = intent?.action ?: return false
        return action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE
    }

    /** Parses any launch shape that targets a conversation; null when it is not one. */
    fun chatTargetOf(intent: Intent?): ChatTarget? {
        if (intent == null) return null
        val data = intent.data
        if (intent.action == Intent.ACTION_VIEW && data != null) {
            fromUri(data)?.let { return it }
        }
        if (intent.action == NativeChatEntry.ACTION_OPEN_CHAT) {
            return target(
                botId = intent.getStringExtra(NativeChatEntry.EXTRA_BOT_ID).orEmpty(),
                groupId = intent.getStringExtra(NativeChatEntry.EXTRA_GROUP_ID).orEmpty(),
                threadId = intent.getStringExtra(NativeChatEntry.EXTRA_THREAD_ID),
                skin = intent.getStringExtra(NativeChatEntry.EXTRA_SKIN),
                source = "action",
            )
        }
        val botId = intent.getStringExtra(NotificationHelper.EXTRA_BOT_ID).orEmpty()
        val threadId = intent.getStringExtra(NotificationHelper.EXTRA_THREAD_ID)
        if (botId.isBlank() && threadId.isNullOrBlank()) return null
        return target(botId, "", threadId, null, "notification")
    }

    /** Pure `ombnative://chat` parser, shared by the router and the self-test. */
    fun fromUri(uri: Uri): ChatTarget? {
        if (!NativeChatEntry.DEEP_LINK_SCHEME.equals(uri.scheme, ignoreCase = true) ||
            !NativeChatEntry.DEEP_LINK_HOST.equals(uri.host, ignoreCase = true)
        ) {
            return null
        }
        return target(
            botId = uri.getQueryParameter("botId").orEmpty(),
            groupId = uri.getQueryParameter("groupId").orEmpty(),
            threadId = uri.getQueryParameter("threadId"),
            skin = uri.getQueryParameter("skin"),
            debugAttach = uri.getQueryParameter("attachDebug"),
            debugSend = uri.getQueryParameter("sendDebug"),
            debugMode = uri.getQueryParameter("sendMode"),
            debugFollowUp = uri.getQueryParameter("sendFollowUp"),
            source = "deep_link",
        )
    }

    private fun target(
        botId: String,
        groupId: String,
        threadId: String?,
        skin: String?,
        source: String,
        debugAttach: String? = null,
        debugSend: String? = null,
        debugMode: String? = null,
        debugFollowUp: String? = null,
    ): ChatTarget? {
        val bot = botId.trim()
        val group = groupId.trim()
        val thread = threadId?.trim()?.takeIf { it.isNotEmpty() }
        val cleanSkin = skin?.trim()?.takeIf { it.isNotEmpty() }
        if (bot.isEmpty() && group.isEmpty() && thread == null) return null
        val cleanAttach = debugAttach?.trim()?.takeIf { it.isNotEmpty() }
        val cleanSend = debugSend?.trim()?.takeIf { it.isNotEmpty() }
        val cleanMode = debugMode?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        val cleanFollowUp = debugFollowUp?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        return ChatTarget(bot, group, thread, cleanSkin, cleanAttach, cleanSend, cleanMode, cleanFollowUp, source)
    }
}

/**
 * Debug-only, on-device unit test for the cutover rules (the forwarding paths
 * are the thing wave 4 fixes, so they get assertions instead of only a manual
 * smoke). MainActivity runs it when a launch carries [EXTRA]:
 *
 *   adb shell am start -n com.openmausbot.android/.MainActivity \
 *     --ez com.openmausbot.android.extra.CUTOVER_SELFTEST true
 *
 * and logs one `cutover: selftest <name>=PASS|FAIL` line per rule plus a final
 * `CUTOVER SELFTEST PASS|FAIL`. `staging-check/cutover-smoke.sh` runs this as
 * its first step, before any UI assertions.
 */
internal object CutoverSelfTest {

    const val EXTRA = "com.openmausbot.android.extra.CUTOVER_SELFTEST"

    private const val TAG = "OMB-Cutover"

    fun run(activity: android.app.Activity): Boolean {
        var passed = 0
        var failed = 0
        fun check(name: String, condition: Boolean) {
            if (condition) {
                passed += 1
                Log.i(TAG, "cutover: selftest $name=PASS")
            } else {
                failed += 1
                Log.w(TAG, "cutover: selftest $name=FAIL")
            }
        }

        // Stage -> shell default matrix (pure rule, no Activity needed).
        check("resolve-webview-not-shell", !AppFlags.resolveShell(NativeDefaultStage.WEBVIEW, false, false))
        check("resolve-optin-extra", AppFlags.resolveShell(NativeDefaultStage.WEBVIEW, true, false))
        check("resolve-shell-optin", !AppFlags.resolveShell(NativeDefaultStage.SHELL_OPT_IN, false, false))
        check("resolve-shell-default", AppFlags.resolveShell(NativeDefaultStage.SHELL_DEFAULT, false, false))
        check("resolve-shell-and-chat-default", AppFlags.resolveShell(NativeDefaultStage.SHELL_AND_CHAT_DEFAULT, false, false))
        check("resolve-fallback-never-shell", !AppFlags.resolveShell(NativeDefaultStage.SHELL_DEFAULT, true, true))
        check("resolve-optin-fallback", !AppFlags.resolveShell(NativeDefaultStage.SHELL_OPT_IN, true, true))
        check(
            "stage-labels",
            NativeDefaultStage.fromLabel("shell-default") == NativeDefaultStage.SHELL_DEFAULT &&
                NativeDefaultStage.fromLabel("SHELL_AND_CHAT_DEFAULT") == NativeDefaultStage.SHELL_AND_CHAT_DEFAULT &&
                NativeDefaultStage.fromLabel("not-a-stage") == null,
        )

        // `ombnative://chat` parser.
        val deepLink = Uri.parse("ombnative://chat?botId=bot-1&threadId=thread-1&skin=midnight")
        val parsed = ShellIntentRouter.fromUri(deepLink)
        check("deeplink-bot", parsed?.botId == "bot-1")
        check("deeplink-thread", parsed?.threadId == "thread-1")
        check("deeplink-skin", parsed?.skin == "midnight")
        check("deeplink-source", parsed?.source == "deep_link")
        check("deeplink-empty-rejected", ShellIntentRouter.fromUri(Uri.parse("ombnative://chat")) == null)
        check("deeplink-other-host-rejected", ShellIntentRouter.fromUri(Uri.parse("ombnative://settings?botId=x")) == null)
        check("deeplink-other-scheme-rejected", ShellIntentRouter.fromUri(Uri.parse("https://chat?botId=x")) == null)
        check(
            "deeplink-group",
            ShellIntentRouter.fromUri(Uri.parse("ombnative://chat?groupId=room-1&threadId=thread-9"))?.opensGroup == true,
        )

        // Intent entry points the trampoline and the shell receive.
        check("intent-deeplink-thread", ShellIntentRouter.chatTargetOf(Intent(Intent.ACTION_VIEW, deepLink))?.threadId == "thread-1")
        val action = Intent(NativeChatEntry.ACTION_OPEN_CHAT).apply {
            putExtra(NativeChatEntry.EXTRA_BOT_ID, "bot-2")
            putExtra(NativeChatEntry.EXTRA_THREAD_ID, "thread-2")
        }
        check("intent-action-bot", ShellIntentRouter.chatTargetOf(action)?.botId == "bot-2")
        check("intent-action-thread", ShellIntentRouter.chatTargetOf(action)?.threadId == "thread-2")
        val notification = Intent().apply {
            putExtra(NotificationHelper.EXTRA_BOT_ID, "bot-3")
            putExtra(NotificationHelper.EXTRA_THREAD_ID, "thread-3")
        }
        check("intent-notification-thread", ShellIntentRouter.chatTargetOf(notification)?.threadId == "thread-3")
        check("intent-notification-source", ShellIntentRouter.chatTargetOf(notification)?.source == "notification")
        check(
            "intent-notification-bot-only",
            ShellIntentRouter.chatTargetOf(Intent().putExtra(NotificationHelper.EXTRA_BOT_ID, "bot-4"))?.threadId == null,
        )
        check("intent-share", ShellIntentRouter.isShare(Intent(Intent.ACTION_SEND).setType("text/plain")))
        check("intent-share-multiple", ShellIntentRouter.isShare(Intent(Intent.ACTION_SEND_MULTIPLE).setType("image/*")))
        check("intent-view-not-share", !ShellIntentRouter.isShare(Intent(Intent.ACTION_VIEW, deepLink)))

        // This build's declared defaults: derived NATIVE_SHELL_V2 must match the
        // stage, and the fallback page must never resolve to the shell.
        val stage = AppFlags.NATIVE_DEFAULT_STAGE
        val defaults = AppFlags.resolveDefaults(activity)
        check("stage-derived-shell-flag", AppFlags.NATIVE_SHELL_V2 == stage.shellByDefault)
        check("defaults-stage-matches", defaults.stage == stage)
        check("defaults-surface-known", defaults.surface in setOf("WEBVIEW", "NATIVE_SHELL", "WEBVIEW_FALLBACK"))
        check(
            "defaults-shell-rule",
            defaults.shell == AppFlags.resolveShell(stage, defaults.shellRequested, defaults.webFallback),
        )
        check("fallback-never-shell", !defaults.webFallback || !defaults.shell)

        Log.i(TAG, "cutover: selftest summary passed=$passed failed=$failed")
        Log.i(TAG, if (failed == 0) "CUTOVER SELFTEST PASS" else "CUTOVER SELFTEST FAIL")
        return failed == 0
    }
}
