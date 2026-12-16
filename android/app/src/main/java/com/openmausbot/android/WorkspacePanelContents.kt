package com.openmausbot.android

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.net.Uri
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.content.ContextCompat

/** Everything a panel body may ask the workspace controller to do. */
internal interface WorkspacePanelActions {
    val ui: SettingsUi
    val theme: SettingsTheme
    fun attachChatWebView(host: FrameLayout)
    fun detachChatWebView()
    fun openThread(botId: String, threadId: String)
    fun openSettingsPage(page: String?)
    fun applyWorkspaceAppearance(dark: Boolean)
    fun toast(message: String)
}

/**
 * The content bodies of the workspace windows.
 *
 * The chosen architecture is "promote surfaces into panel views, reuse the live
 * WebView": the chat window reparents the app's one WebView (the same instance
 * MainActivity owns) so the panel is the real running app, while Settings,
 * Inbox and Files are built from the same data layer the native screens use
 * ([SurfacesApi], [SettingsWebPrefs]) and the same design tokens ([SettingsUi]).
 * SettingsActivity / SurfacesActivity themselves cannot be embedded as panels
 * without a refactor: both page builders take their concrete Activity type and
 * own their own back stacks and web-prefs hosts. The panels therefore reproduce
 * the parts that matter inside a window and keep a one-tap route to the full
 * screens. BrowserActivity is likewise an Activity; the workspace ships a
 * lightweight in-window browser instead (same safe-scheme policy), and the full
 * browser still opens as its own window from the web app.
 */
internal object WorkspacePanelContents {

    fun create(activity: MainActivity, actions: WorkspacePanelActions, panelId: String): WorkspacePanelContent =
        when (panelId) {
            WorkspacePanels.CHAT -> ChatContent(activity, actions)
            WorkspacePanels.SETTINGS -> SettingsContent(activity, actions)
            WorkspacePanels.INBOX -> InboxContent(activity, actions)
            WorkspacePanels.FILES -> FilesContent(activity, actions)
            WorkspacePanels.BROWSER -> BrowserContent(activity, actions)
            else -> InboxContent(activity, actions)
        }
}

/** One panel body. [attach] runs when the workspace opens or a window is added. */
internal abstract class WorkspacePanelContent(val view: View) {
    open fun attach() {}
    open fun detach() {}
    open fun onThemeChanged(theme: SettingsTheme) {}
}

// --------------------------------------------------------------------- chat

/**
 * The live chat window. It contains no UI of its own: [attach] reparents the
 * app's WebView into the window and [detach] hands it back to MainActivity, so
 * the session, its scroll position and every in-flight request survive
 * entering and leaving the workspace.
 */
private class ChatContent(
    context: Context,
    private val actions: WorkspacePanelActions,
) : WorkspacePanelContent(
    FrameLayout(context).apply {
        setBackgroundColor(Color.TRANSPARENT)
        clipChildren = true
    },
) {
    private val host: FrameLayout = view as FrameLayout

    override fun attach() {
        actions.attachChatWebView(host)
    }

    override fun detach() {
        actions.detachChatWebView()
    }
}

// ----------------------------------------------------------------- settings

/**
 * A compact native Settings window: the appearance switch this app actually
 * owns, the device facts, and one-tap routes into the full native pages. It
 * deliberately does not duplicate the whole Settings tree, which stays a
 * dedicated screen with its own back stack.
 */
private class SettingsContent(
    private val activity: MainActivity,
    private val actions: WorkspacePanelActions,
) : WorkspacePanelContent(FrameLayout(activity)) {

    private val ui: SettingsUi get() = actions.ui
    private val root: FrameLayout = view as FrameLayout
    private val page: LinearLayout = actions.ui.column()
    private val prefsHost = FrameLayout(activity).apply {
        layoutParams = ViewGroup.LayoutParams(ui.dp(1), ui.dp(1))
        alpha = 0f
    }
    private val prefs = SettingsWebPrefs(activity, prefsHost)
    private val segmentedHost = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }

    init {
        val scroll = ScrollView(activity).apply {
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            addView(page)
        }
        root.addView(
            scroll,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        page.addView(prefsHost)
        page.addView(ui.firstSection(activity.getString(R.string.workspace_settings_appearance)))
        val appearanceCard = ui.card()
        appearanceCard.addView(
            ui.plainRow(
                leading = null,
                title = activity.getString(R.string.workspace_settings_theme),
                subtitle = activity.getString(R.string.workspace_settings_theme_hint),
                trailing = null,
                onClick = null,
            ),
        )
        segmentedHost.setPadding(ui.dp(SettingsTheme.Space.l), 0, ui.dp(SettingsTheme.Space.l), ui.dp(SettingsTheme.Space.l))
        appearanceCard.addView(segmentedHost)
        rebuildSegments()
        page.addView(appearanceCard)

        page.addView(ui.section(activity.getString(R.string.workspace_settings_more)))
        val routes = ui.card()
        routes.addView(
            ui.navRow(
                leading = ui.iconTile(R.drawable.ic_settings_ai),
                title = activity.getString(R.string.workspace_settings_ai),
                subtitle = activity.getString(R.string.workspace_settings_ai_subtitle),
                onClick = { actions.openSettingsPage("ai") },
            ),
        )
        routes.addView(ui.divider(SettingsTheme.Space.l))
        routes.addView(
            ui.navRow(
                leading = ui.iconTile(R.drawable.ic_settings_features),
                title = activity.getString(R.string.workspace_settings_all),
                subtitle = activity.getString(R.string.workspace_settings_all_subtitle),
                onClick = { actions.openSettingsPage(null) },
            ),
        )
        page.addView(routes)

        page.addView(ui.section(activity.getString(R.string.workspace_settings_device)))
        val device = ui.card()
        device.addView(ui.infoRow(activity.getString(R.string.workspace_settings_version), BuildConfig.VERSION_NAME))
        device.addView(ui.divider(SettingsTheme.Space.l))
        device.addView(ui.infoRow(activity.getString(R.string.workspace_settings_server), BackendClient.BASE, monoValue = true))
        device.addView(ui.divider(SettingsTheme.Space.l))
        device.addView(
            ui.infoRow(
                activity.getString(R.string.workspace_settings_device_name),
                "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}",
            ),
        )
        page.addView(device)
        page.addView(ui.spacer(SettingsTheme.Space.pageBottom))
    }

    private fun currentSelection(): Int {
        val cached = activity.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE)
        val dark = if (cached.contains(PREF_DARK)) cached.getBoolean(PREF_DARK, true) else true
        return if (dark) 2 else 1
    }

    private fun rebuildSegments() {
        val options = listOf(
            activity.getString(R.string.workspace_settings_system),
            activity.getString(R.string.workspace_settings_light),
            activity.getString(R.string.workspace_settings_dark),
        )
        segmentedHost.removeAllViews()
        segmentedHost.addView(
            ui.segmented(options, currentSelection()) { index ->
                val skin = when (index) {
                    1 -> SettingsWebPrefs.SKIN_LIGHT
                    2 -> SettingsWebPrefs.SKIN_DARK
                    else -> SettingsWebPrefs.SKIN_SYSTEM
                }
                prefs.applySkinToMain(skin)
                val dark = index != 1
                activity.getSharedPreferences(MainActivity.UI_PREFS, Context.MODE_PRIVATE)
                    .edit().putBoolean(PREF_DARK, dark).apply()
                actions.applyWorkspaceAppearance(dark)
            },
        )
    }

    override fun detach() {
        prefs.destroy()
    }

    private companion object {
        const val PREF_DARK = "settings_native_dark"
    }
}

// -------------------------------------------------------------------- inbox

/**
 * The Inbox window: the same per-bot thread list the native Inbox screen draws,
 * read from the same `/api/bots` snapshot ([SurfacesApi.inbox]). Tapping a
 * thread closes the workspace and opens it in the live chat, which is exactly
 * what a notification tap does.
 */
private class InboxContent(
    private val activity: MainActivity,
    private val actions: WorkspacePanelActions,
) : WorkspacePanelContent(FrameLayout(activity)) {

    private val ui: SettingsUi get() = actions.ui
    private val root: FrameLayout = view as FrameLayout
    private val scroll = ScrollView(activity)
    private val body = LinearLayout(activity)
    private var alive = true
    private var loading = false

    init {
        root.addView(
            scroll,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        body.orientation = LinearLayout.VERTICAL
        body.setPadding(ui.dp(SettingsTheme.Space.s), ui.dp(SettingsTheme.Space.xs), ui.dp(SettingsTheme.Space.s), ui.dp(SettingsTheme.Space.pageBottom))
        scroll.addView(body)
        scroll.isVerticalScrollBarEnabled = false
        showSkeleton()
    }

    override fun attach() {
        if (alive) load()
    }

    override fun detach() {
        alive = false
    }

    private fun header(title: String) {
        body.removeAllViews()
        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(SettingsTheme.Space.xs), ui.dp(SettingsTheme.Space.xs), 0, 0)
        }
        row.addView(
            ui.text(title, SettingsTheme.Type.subtitle, actions.theme.faint, 600).apply {
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            },
        )
        row.addView(actionIcon(R.drawable.ic_settings_refresh, activity.getString(R.string.surfaces_refresh)) { load() })
        body.addView(row)
    }

    private fun actionIcon(icon: Int, description: String, onClick: () -> Unit): ImageView =
        ImageView(activity).apply {
            setImageResource(icon)
            imageTintList = ColorStateList.valueOf(actions.theme.sublabel)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = description
            background = ui.rippleCircle()
            setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8))
            layoutParams = LinearLayout.LayoutParams(ui.dp(38), ui.dp(38))
            isClickable = true
            isFocusable = true
            setOnClickListener { onClick() }
        }

    private fun showSkeleton() {
        body.removeAllViews()
        header(activity.getString(R.string.workspace_inbox_loading))
        body.addView(ui.skeletonCard(4))
    }

    private fun load() {
        if (loading) return
        loading = true
        Thread {
            val view = try {
                SurfacesApi.inbox(activity)
            } catch (_: Throwable) {
                null
            }
            activity.runOnUiThread {
                loading = false
                if (!alive || !activity.isWorkspaceContentVisible()) return@runOnUiThread
                render(view)
            }
        }.apply { isDaemon = true }.start()
    }

    private fun render(view: SurfacesApi.InboxView?) {
        body.removeAllViews()
        if (view == null) {
            header(activity.getString(R.string.workspace_inbox_title))
            body.addView(
                ui.emptyState(
                    activity.getString(R.string.workspace_inbox_error),
                    activity.getString(R.string.surfaces_error_hint),
                ),
            )
            body.addView(ui.spacer(SettingsTheme.Space.m))
            body.addView(ui.button(activity.getString(R.string.surfaces_retry), ButtonStyle.OUTLINED) { load() })
            return
        }
        header(
            if (view.unreadCount > 0) {
                activity.getString(R.string.workspace_inbox_unread, view.unreadCount)
            } else {
                activity.getString(R.string.workspace_inbox_title)
            },
        )
        if (view.threads.isEmpty()) {
            body.addView(
                ui.emptyState(
                    activity.getString(R.string.workspace_inbox_empty),
                    activity.getString(R.string.workspace_inbox_empty_hint),
                ),
            )
            return
        }
        val card = ui.card().apply { setPadding(0, ui.dp(SettingsTheme.Space.xs), 0, ui.dp(SettingsTheme.Space.xs)) }
        view.threads.take(30).forEachIndexed { index, thread ->
            if (index > 0) card.addView(ui.divider(SettingsTheme.Space.l))
            val meta = buildString {
                append(thread.botName)
                val relative = SurfacesApi.relativeTime(thread.updatedAt)
                if (relative.isNotEmpty()) append("  ").append(relative)
                if (thread.busy) append("  · ").append(activity.getString(R.string.workspace_inbox_working))
            }
            card.addView(
                ui.navRow(
                    leading = if (thread.unread) ui.statusDot(Tone.ACCENT, 8) else null,
                    title = thread.title,
                    subtitle = meta,
                    onClick = { actions.openThread(thread.botId, thread.threadId) },
                ),
            )
        }
        body.addView(card)
        body.addView(ui.spacer(SettingsTheme.Space.pageBottom))
    }
}

// -------------------------------------------------------------------- files

/**
 * The Files window: the same on-device workspace and bot-artifact scan the
 * native Files screen runs ([SurfacesApi.files]); tapping a row opens the file
 * through the same share/view intent path.
 */
private class FilesContent(
    private val activity: MainActivity,
    private val actions: WorkspacePanelActions,
) : WorkspacePanelContent(FrameLayout(activity)) {

    private val ui: SettingsUi get() = actions.ui
    private val root: FrameLayout = view as FrameLayout
    private val scroll = ScrollView(activity)
    private val body = LinearLayout(activity)
    private var alive = true
    private var loading = false

    init {
        root.addView(
            scroll,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        body.orientation = LinearLayout.VERTICAL
        body.setPadding(ui.dp(SettingsTheme.Space.s), ui.dp(SettingsTheme.Space.xs), ui.dp(SettingsTheme.Space.s), ui.dp(SettingsTheme.Space.pageBottom))
        scroll.addView(body)
        scroll.isVerticalScrollBarEnabled = false
        showSkeleton()
    }

    override fun attach() {
        if (alive) load()
    }

    override fun detach() {
        alive = false
    }

    private fun showSkeleton() {
        body.removeAllViews()
        header(activity.getString(R.string.workspace_files_loading), 0)
        body.addView(ui.skeletonCard(4))
    }

    private fun header(title: String, count: Int) {
        body.removeAllViews()
        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(SettingsTheme.Space.xs), ui.dp(SettingsTheme.Space.xs), 0, 0)
        }
        row.addView(
            ui.text(title, SettingsTheme.Type.subtitle, actions.theme.faint, 600).apply {
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            },
        )
        if (count > 0) row.addView(ui.statusPill("$count", Tone.NEUTRAL).apply { setPadding(0, 0, ui.dp(6), 0) })
        row.addView(
            ImageView(activity).apply {
                setImageResource(R.drawable.ic_settings_refresh)
                imageTintList = ColorStateList.valueOf(actions.theme.sublabel)
                scaleType = ImageView.ScaleType.FIT_CENTER
                contentDescription = activity.getString(R.string.surfaces_refresh)
                background = ui.rippleCircle()
                setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8))
                layoutParams = LinearLayout.LayoutParams(ui.dp(38), ui.dp(38))
                isClickable = true
                isFocusable = true
                setOnClickListener { load() }
            },
        )
        body.addView(row)
    }

    private fun load() {
        if (loading) return
        loading = true
        Thread {
            val files = try {
                SurfacesApi.files(activity)
            } catch (_: Throwable) {
                emptyList()
            }
            activity.runOnUiThread {
                loading = false
                if (!alive || !activity.isWorkspaceContentVisible()) return@runOnUiThread
                render(files)
            }
        }.apply { isDaemon = true }.start()
    }

    private fun render(files: List<SurfacesApi.FileEntry>) {
        body.removeAllViews()
        header(activity.getString(R.string.workspace_files_title), files.size)
        if (files.isEmpty()) {
            body.addView(
                ui.emptyState(
                    activity.getString(R.string.workspace_files_empty),
                    activity.getString(R.string.workspace_files_empty_hint),
                ),
            )
            return
        }
        val card = ui.card().apply { setPadding(0, ui.dp(SettingsTheme.Space.xs), 0, ui.dp(SettingsTheme.Space.xs)) }
        files.take(40).forEachIndexed { index, file ->
            if (index > 0) card.addView(ui.divider(SettingsTheme.Space.l))
            val subtitle = buildString {
                append(SurfacesApi.fileSize(file.size))
                if (file.origin.isNotBlank()) append("  ·  ").append(file.origin)
            }
            val icon = if (file.isImage) R.drawable.ic_photo else R.drawable.ic_file_text
            card.addView(
                ui.navRow(
                    leading = ui.iconTile(icon),
                    title = file.name,
                    subtitle = subtitle,
                    onClick = { SurfacesApi.openFile(activity, file) },
                ),
            )
        }
        body.addView(card)
    }
}

// ------------------------------------------------------------------ browser

/**
 * A lightweight browser window for the workspace.
 *
 * It is a real WebView (its own safe-scheme policy: http/https only, the app's
 * local API excluded) with a compact address bar, so a person can look something up
 * beside the chat without leaving the canvas. The full virtual browser remains
 * BrowserActivity: it is an Activity with its own back stack, profile isolation
 * and native chrome, and embedding it would take a refactor of that file, so the
 * workspace opens its own window instead of pretending to host it. Links that
 * the browser would need its agent controls for still open in BrowserActivity
 * from the app's own UI.
 */
@SuppressLint("SetJavaScriptEnabled")
private class BrowserContent(
    private val activity: MainActivity,
    private val actions: WorkspacePanelActions,
) : WorkspacePanelContent(LinearLayout(activity)) {

    private val ui: SettingsUi get() = actions.ui
    private val column: LinearLayout = view as LinearLayout
    private val webView: WebView
    private val address: EditText
    private val titleView: TextView
    private var disposed = false

    init {
        column.orientation = LinearLayout.VERTICAL
        column.setBackgroundColor(actions.theme.surface)

        val bar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(8), ui.dp(6), ui.dp(6), ui.dp(6))
        }
        val back = iconButton(R.drawable.ic_chevron_left, activity.getString(R.string.workspace_browser_back)) {
            if (webView.canGoBack()) webView.goBack()
        }
        address = ui.textField(activity.getString(R.string.workspace_browser_address)).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setSingleLine(true)
            imeOptions = android.view.inputmethod.EditorInfo.IME_ACTION_GO
            layoutParams = LinearLayout.LayoutParams(0, ui.dp(40), 1f)
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == android.view.inputmethod.EditorInfo.IME_ACTION_GO) {
                    submit()
                    true
                } else {
                    false
                }
            }
        }
        val go = iconButton(R.drawable.ic_workspace_globe, activity.getString(R.string.workspace_browser_go)) {
            submit()
        }
        val reload = iconButton(R.drawable.ic_browser_reload, activity.getString(R.string.workspace_browser_reload)) {
            webView.reload()
        }
        bar.addView(back)
        bar.addView(address)
        bar.addView(go)
        bar.addView(reload)
        column.addView(bar)

        titleView = ui.text("", SettingsTheme.Type.caption, actions.theme.faint, 400).apply {
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            setPadding(ui.dp(12), 0, ui.dp(12), ui.dp(4))
            visibility = View.GONE
        }
        column.addView(titleView)

        webView = WebView(activity).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.setSupportMultipleWindows(false)
            settings.javaScriptCanOpenWindowsAutomatically = false
            settings.mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
            settings.builtInZoomControls = false
            settings.displayZoomControls = false
            settings.userAgentString = "${settings.userAgentString} OpenMausBotWorkspace/${BuildConfig.VERSION_NAME}"
            setBackgroundColor(actions.theme.surface)
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val refusal = WorkspaceBrowserPolicy.refusal(request.url)
                    if (refusal != null) {
                        actions.toast(refusal)
                        return true
                    }
                    return false
                }

                override fun onPageFinished(view: WebView?, url: String?) {
                    super.onPageFinished(view, url)
                    if (disposed) return
                    val current = view?.url ?: return
                    if (current != address.text?.toString()) address.setText(current)
                    address.setSelection(address.text?.length ?: 0)
                    val pageTitle = view?.title.orEmpty().trim()
                    titleView.visibility = if (pageTitle.isEmpty()) View.GONE else View.VISIBLE
                    titleView.text = pageTitle
                }
            }
        }
        column.addView(
            webView,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f),
        )
        // A self-contained start page: the workspace browser must not depend on
        // the virtual browser's home server (another feature's surface).
        webView.loadDataWithBaseURL(
            null,
            START_PAGE,
            "text/html",
            "utf-8",
            null,
        )
        address.setText("")
    }

    private companion object {
        val START_PAGE: String = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>
              html,body{height:100%;margin:0;background:#141416;color:#F4F4F6;
                font:15px -apple-system,system-ui,sans-serif;display:flex;align-items:center;justify-content:center}
              .card{text-align:center;padding:24px;max-width:420px}
              h1{font-size:20px;font-weight:600;margin:0 0 8px}
              p{font-size:13px;color:#9A9AA5;margin:0}
            </style></head>
            <body><div class="card"><h1>Browser</h1>
            <p>Type an address above to open a page beside your chat.</p></div></body></html>
        """.trimIndent()
    }

    private fun iconButton(icon: Int, description: String, onClick: () -> Unit): ImageView =
        ImageView(activity).apply {
            setImageResource(icon)
            imageTintList = ColorStateList.valueOf(actions.theme.label)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = description
            background = ui.rippleCircle()
            setPadding(ui.dp(7), ui.dp(7), ui.dp(7), ui.dp(7))
            layoutParams = LinearLayout.LayoutParams(ui.dp(34), ui.dp(34))
            isClickable = true
            isFocusable = true
            setOnClickListener { onClick() }
        }

    private fun submit() {
        val input = address.text?.toString().orEmpty()
        val normalized = WorkspaceBrowserPolicy.normalize(input)
        if (normalized == null) {
            actions.toast(activity.getString(R.string.browser_only_http))
            return
        }
        val refusal = WorkspaceBrowserPolicy.refusal(Uri.parse(normalized))
        if (refusal != null) {
            actions.toast(refusal)
            return
        }
        webView.loadUrl(normalized)
        address.clearFocus()
        hideKeyboard()
    }

    private fun hideKeyboard() {
        try {
            val manager = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
            manager.hideSoftInputFromWindow(address.windowToken, 0)
        } catch (_: Throwable) {
        }
    }

    override fun detach() {
        disposed = true
        try {
            (webView.parent as? ViewGroup)?.removeView(webView)
            webView.stopLoading()
            webView.destroy()
        } catch (_: Throwable) {
        }
    }

    override fun onThemeChanged(theme: SettingsTheme) {
        column.setBackgroundColor(theme.surface)
        webView.setBackgroundColor(theme.surface)
    }
}

/**
 * The workspace browser's own safe-scheme policy.
 *
 * Deliberately local to this feature: the virtual browser (BrowserActivity /
 * BrowserBridge) is another agent's surface and this window must not couple to
 * its private policy or port set. Rules are the same in spirit: http/https
 * only, no link-local/metadata hosts, and the app's own loopback services stay
 * out of a window that is meant for the web.
 */
private object WorkspaceBrowserPolicy {

    private val SCHEME = Regex("^([A-Za-z][A-Za-z\\d+.-]*):")
    private val IPV4 = Regex("^\\d{1,3}(?:\\.\\d{1,3}){3}$")
    private val SEARCH = "https://duckduckgo.com/?q="
    private val BLOCKED_HOSTS = setOf("169.254.169.254", "100.100.100.200", "metadata.google.internal")

    /** The in-app server port; the app's own loopback API stays out of this window. */
    private const val APP_PORT = BackendClient.PORT

    fun normalize(raw: String): String? {
        val input = raw.trim()
        if (input.isEmpty()) return null
        if (input.any { it.isWhitespace() }) return SEARCH + encode(input)
        if (input.startsWith("about:blank")) return "about:blank"
        val scheme = SCHEME.find(input)?.groupValues?.get(1)?.lowercase()
        if (scheme != null) return if (scheme == "http" || scheme == "https") input else null
        val candidate = "https://$input"
        val uri = Uri.parse(candidate)
        val host = uri.host ?: return SEARCH + encode(input)
        val local = host == "localhost" || host.contains('.') || IPV4.matches(host)
        return if (local) candidate else SEARCH + encode(input)
    }

    fun refusal(uri: Uri): String? {
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return "Only http and https pages can open in this window."
        val host = uri.host?.lowercase()?.removePrefix("[")?.removeSuffix("]") ?: return "That address has no host."
        if (host in BLOCKED_HOSTS) return "That address is not reachable from this window."
        if (host.startsWith("169.254.")) return "That address is not reachable from this window."
        if (host == "127.0.0.1" || host == "localhost" || host == "::1") {
            // BrowserHomeServer (an ephemeral port) is the only local page this
            // window may show; the app API itself stays out.
            if (uri.port == APP_PORT) return "OpenMausBot's own services are kept out of this window."
        }
        return null
    }

    private fun encode(value: String): String = try {
        java.net.URLEncoder.encode(value, "UTF-8")
    } catch (_: Throwable) {
        value
    }
}
