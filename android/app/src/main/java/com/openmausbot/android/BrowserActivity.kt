package com.openmausbot.android

import android.annotation.SuppressLint
import android.app.AlertDialog
import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.text.InputType
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.widget.Button
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import com.openmausbot.android.core.ui.ShellAppearance
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import org.json.JSONObject
import java.io.File

/**
 * The Android virtual browser window: native chrome around [BrowserSurface].
 *
 * The browser engine (tabs, profiles, panes, find, zoom, UA, screenshot) lives
 * in [BrowserSurface], the same component the chat split layout embeds. This
 * activity draws the full-screen chrome around it: address bar, tab strip,
 * find bar, page menu, error/retry state, download and upload routing.
 *
 * Agent control arrives through [BrowserBridge] (`window.ogb.browser` in the app
 * page and the `android_browser_*` MCP tools). Safe schemes only; OpenMausBot's
 * own loopback services are refused (see [BrowserPolicy]).
 */
class BrowserActivity : ComponentActivity() {

    private lateinit var ombTheme: OmbTheme
    private lateinit var theme: SettingsTheme

    private lateinit var root: LinearLayout
    private lateinit var toolbar: LinearLayout
    private lateinit var addressShell: LinearLayout
    private lateinit var address: EditText
    private lateinit var titleView: TextView
    private lateinit var progressBar: ProgressBar
    private lateinit var backButton: ImageButton
    private lateinit var forwardButton: ImageButton
    private lateinit var reloadButton: ImageButton
    private lateinit var menuButton: ImageButton
    private lateinit var tabRow: LinearLayout
    private lateinit var tabStrip: HorizontalScrollView
    private lateinit var findBar: LinearLayout
    private lateinit var findInput: EditText
    private lateinit var findCount: TextView
    private lateinit var errorPanel: LinearLayout
    private lateinit var errorTitle: TextView
    private lateinit var errorMessage: TextView

    private lateinit var surface: BrowserSurface
    private var startedAt = System.currentTimeMillis()
    private var findOpen = false
    private var lastPublishAt = 0L
    private var lastTabSignature = ""

    private var uploadCallback: ValueCallback<Array<Uri>>? = null
    private var uploadCameraFile: File? = null
    private var uploadAllowMultiple = false

    // -------------------------------------------------------------------- setup

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        ombTheme = ShellAppearance.resolve(this)
        theme = SettingsTheme.forOmb(ombTheme)
        val botId = intent.getStringExtra(EXTRA_BOT_ID)?.takeIf { it.isNotBlank() }
        val threadId = intent.getStringExtra(EXTRA_THREAD_ID)?.takeIf { it.isNotBlank() }
        val target = intent.getStringExtra(EXTRA_URL)?.takeIf { it.isNotBlank() }
        val paneCount = intent.getIntExtra(EXTRA_PANES, 1).coerceIn(1, BrowserSurface.MAX_PANES)
        val extraUrls = intent.getStringArrayListExtra(EXTRA_PANE_URLS).orEmpty().filter { it.isNotBlank() }
        val spec = BrowserSurface.Spec(
            botId = botId,
            threadId = threadId,
            startUrls = if (extraUrls.isNotEmpty()) extraUrls else listOfNotNull(target),
            split = paneCount,
            ratios = if (paneCount > 1) FloatArray(paneCount) { 1f / paneCount } else floatArrayOf(1f),
            persist = false,
            homeWhenEmpty = target == null && extraUrls.isEmpty(),
        )
        surface = BrowserSurface(this, spec)
        surface.onStateChanged = { state -> onSurfaceState(state) }
        surface.onError = { error -> showErrorPanel(error) }
        surface.onJsDialog = { request -> showJsDialog(request) }
        surface.onFileChooser = { callback, params -> startUpload(callback, params) }
        surface.onDownload = { url, ua, disposition, mime -> enqueueDownload(url, ua, disposition, mime) }
        buildUi()
        BrowserBridge.onOpened(this)
        startedAt = System.currentTimeMillis()
        updateControls()
        publishState(force = true)
    }

    private fun onSurfaceState(state: JSONObject) {
        updateControls()
        publishState(force = true)
    }

    // ----------------------------------------------------------------------- UI

    private fun buildUi() {
        root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(theme.background)
        }

        toolbar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), dp(4), dp(2), dp(4))
            setBackgroundColor(theme.background)
        }
        backButton = navButton(R.drawable.ic_browser_back, getString(R.string.browser_back)) { goBackOnce() }
        forwardButton = navButton(R.drawable.ic_browser_forward, getString(R.string.browser_forward)) { goForwardOnce() }
        reloadButton = navButton(R.drawable.ic_browser_reload, getString(R.string.browser_reload)) { reloadOrStop() }
        toolbar.addView(backButton)
        toolbar.addView(forwardButton)
        toolbar.addView(reloadButton)

        addressShell = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = rounded(theme.surfaceRaised, SettingsTheme.Radius.control)
            setPadding(dp(10), 0, dp(10), 0)
        }
        address = EditText(this).apply {
            setSingleLine(true)
            background = null
            hint = getString(R.string.browser_address_hint)
            setHintTextColor(theme.faint)
            setTextColor(theme.label)
            textSize = SettingsTheme.Type.caption
            isSaveEnabled = false
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            imeOptions = EditorInfo.IME_ACTION_GO
            setPadding(0, dp(9), 0, dp(9))
            setOnFocusChangeListener { _, hasFocus ->
                if (hasFocus) {
                    setText(surface.activeTab()?.url ?: "")
                    setSelection(text?.length ?: 0)
                } else {
                    syncAddress()
                }
            }
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_GO) {
                    submitAddress()
                    true
                } else {
                    false
                }
            }
        }
        addressShell.addView(address, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        toolbar.addView(
            addressShell,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                setMargins(dp(4), 0, dp(4), 0)
            },
        )
        menuButton = navButton(R.drawable.ic_more, getString(R.string.browser_menu)) { showMenu() }
        toolbar.addView(menuButton)
        toolbar.addView(navButton(R.drawable.ic_close, getString(R.string.browser_close)) { closeNow() })
        root.addView(toolbar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        tabStrip = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            setBackgroundColor(theme.background)
        }
        tabRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), 0, dp(6), dp(4))
        }
        tabStrip.addView(tabRow, ViewGroup.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        root.addView(tabStrip, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        titleView = TextView(this).apply {
            setSingleLine(true)
            textSize = SettingsTheme.Type.caption
            setTextColor(theme.sublabel)
            setPadding(dp(14), dp(2), dp(14), dp(4))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setBackgroundColor(theme.background)
        }
        root.addView(titleView, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            progress = 0
            progressTintList = android.content.res.ColorStateList.valueOf(theme.accent)
            backgroundTintList = android.content.res.ColorStateList.valueOf(theme.hairline)
            visibility = View.GONE
        }
        root.addView(progressBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(2)))

        findBar = buildFindBar()
        root.addView(findBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        // The reusable browser page region (1..3 side-by-side panes).
        root.addView(surface.view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        errorPanel = buildErrorPanel()
        (surface.view as? ViewGroup)?.addView(
            errorPanel,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )

        setContentView(root)
        applyInsets(root)
        onBackPressedDispatcher.addCallback(this, object : NativePredictivePreview({
            when {
                findOpen -> NativeBackLayer(findBar)
                surface.canGoBack() || surface.tabs().size > 1 -> NativeBackLayer(surface.view)
                else -> null
            }
        }) {
            override fun commitBack() {
                when {
                    findOpen -> closeFind()
                    surface.canGoBack() -> goBackOnce()
                    surface.tabs().size > 1 -> closeTab(surface.activeTabId())
                    else -> finish()
                }
            }
        })
    }

    private fun buildFindBar(): LinearLayout {
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(2), dp(4), dp(2))
            setBackgroundColor(theme.surface)
            visibility = View.GONE
        }
        findInput = EditText(this).apply {
            setSingleLine(true)
            background = null
            hint = getString(R.string.browser_find_hint)
            setHintTextColor(theme.faint)
            setTextColor(theme.label)
            textSize = SettingsTheme.Type.caption
            isSaveEnabled = false
            inputType = InputType.TYPE_CLASS_TEXT
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                    findInPage(text?.toString().orEmpty())
                    true
                } else {
                    false
                }
            }
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: android.text.Editable?) {
                    val query = s?.toString().orEmpty()
                    if (query.isBlank()) clearFind() else findInPage(query)
                }
            })
        }
        bar.addView(findInput, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        findCount = TextView(this).apply {
            setTextColor(theme.sublabel)
            textSize = SettingsTheme.Type.section
            setPadding(dp(6), 0, dp(6), 0)
        }
        bar.addView(findCount)
        bar.addView(navButton(R.drawable.ic_chevron_left, getString(R.string.browser_find_previous)) { findNext(false) })
        bar.addView(navButton(R.drawable.ic_chevron_right, getString(R.string.browser_find_next)) { findNext(true) })
        bar.addView(navButton(R.drawable.ic_close, getString(R.string.browser_find_close)) { closeFind() })
        return bar
    }

    private fun buildErrorPanel(): LinearLayout {
        val wrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(26), dp(26), dp(26), dp(26))
            setBackgroundColor(theme.background)
            visibility = View.GONE
        }
        errorTitle = TextView(this).apply {
            text = getString(R.string.browser_load_failed)
            textSize = SettingsTheme.Type.rowTitle
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(theme.label)
            gravity = Gravity.CENTER
        }
        wrap.addView(errorTitle)
        errorMessage = TextView(this).apply {
            textSize = SettingsTheme.Type.subtitle
            setTextColor(theme.sublabel)
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, dp(16))
        }
        wrap.addView(errorMessage)
        val actions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        actions.addView(accentButton(getString(R.string.browser_retry)) {
            hideError()
            reloadPage()
        })
        actions.addView(space(dp(10)))
        actions.addView(ghostButton(getString(R.string.browser_home)) { hideError(); loadHome() })
        wrap.addView(actions)
        return wrap
    }

    private fun accentButton(label: String, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        textSize = SettingsTheme.Type.button
        setTextColor(theme.accentInk)
        background = rounded(theme.accent, SettingsTheme.Radius.control)
        setPadding(dp(18), dp(9), dp(18), dp(9))
        isAllCaps = false
        setOnClickListener { onClick() }
    }

    private fun ghostButton(label: String, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        textSize = SettingsTheme.Type.button
        setTextColor(theme.label)
        background = rounded(theme.surfaceRaised, SettingsTheme.Radius.control)
        setPadding(dp(18), dp(9), dp(18), dp(9))
        isAllCaps = false
        setOnClickListener { onClick() }
    }

    private fun navButton(icon: Int, description: String, onClick: () -> Unit): ImageButton {
        return ImageButton(this).apply {
            setImageResource(icon)
            contentDescription = description
            background = null
            imageTintList = android.content.res.ColorStateList.valueOf(theme.label)
            setPadding(dp(10), dp(10), dp(10), dp(10))
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setOnClickListener { onClick() }
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40))
        }
    }

    private fun space(width: Int): View = View(this).apply {
        layoutParams = LinearLayout.LayoutParams(width, 1)
    }

    private fun applyInsets(view: View) {
        ViewCompat.setOnApplyWindowInsetsListener(view) { target, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout() or
                    WindowInsetsCompat.Type.ime(),
            )
            target.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        ViewCompat.requestApplyInsets(view)
        applySystemBars()
    }

    override fun onResume() {
        super.onResume()
        val next = ShellAppearance.resolve(this)
        if (::ombTheme.isInitialized && (next.mode != ombTheme.mode || next.colors.accent != ombTheme.colors.accent)) {
            ombTheme = next
            theme = SettingsTheme.forOmb(next)
            applyBrowserTheme()
        }
    }

    private fun applySystemBars() {
        try {
            window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(theme.background))
            window.statusBarColor = android.graphics.Color.TRANSPARENT
            window.navigationBarColor = android.graphics.Color.TRANSPARENT
            if (android.os.Build.VERSION.SDK_INT >= 29) {
                window.isNavigationBarContrastEnforced = false
            }
            WindowInsetsControllerCompat(window, window.decorView).apply {
                isAppearanceLightStatusBars = !ombTheme.dark
                isAppearanceLightNavigationBars = !ombTheme.dark
            }
        } catch (_: Throwable) {
        }
    }

    private fun applyBrowserTheme() {
        applySystemBars()
        if (::root.isInitialized) root.setBackgroundColor(theme.background)
        if (::toolbar.isInitialized) toolbar.setBackgroundColor(theme.background)
        if (::addressShell.isInitialized) addressShell.background = rounded(theme.surfaceRaised, SettingsTheme.Radius.control)
        if (::address.isInitialized) {
            address.setHintTextColor(theme.faint)
            address.setTextColor(theme.label)
        }
        if (::tabStrip.isInitialized) tabStrip.setBackgroundColor(theme.background)
        if (::titleView.isInitialized) titleView.setTextColor(if (surface.isDesktopMode()) theme.accentText else theme.sublabel)
        if (::progressBar.isInitialized) {
            progressBar.progressTintList = android.content.res.ColorStateList.valueOf(theme.accent)
            progressBar.backgroundTintList = android.content.res.ColorStateList.valueOf(theme.hairline)
        }
        if (::findBar.isInitialized) findBar.setBackgroundColor(theme.surface)
        if (::findInput.isInitialized) {
            findInput.setHintTextColor(theme.faint)
            findInput.setTextColor(theme.label)
        }
        if (::findCount.isInitialized) findCount.setTextColor(theme.sublabel)
        if (::errorPanel.isInitialized) errorPanel.setBackgroundColor(theme.background)
        if (::errorTitle.isInitialized) errorTitle.setTextColor(theme.label)
        if (::errorMessage.isInitialized) errorMessage.setTextColor(theme.sublabel)
        val iconTint = android.content.res.ColorStateList.valueOf(theme.label)
        if (::backButton.isInitialized) backButton.imageTintList = iconTint
        if (::forwardButton.isInitialized) forwardButton.imageTintList = iconTint
        if (::reloadButton.isInitialized) reloadButton.imageTintList = iconTint
        if (::menuButton.isInitialized) menuButton.imageTintList = iconTint
        lastTabSignature = ""
        renderTabs()
    }

    // ------------------------------------------------------------------ chrome

    private fun renderTabs() {
        val tabs = surface.tabs()
        val signature = tabs.joinToString("|") { "${it.id}:${it.title}:${it.url}" } + "#" + surface.activeTabId()
        if (signature == lastTabSignature) return
        lastTabSignature = signature
        tabRow.removeAllViews()
        val activeId = surface.activeTabId()
        for (tab in tabs) {
            val active = tab.id == activeId
            val chip = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = rounded(if (active) theme.surfaceRaised else theme.surface, SettingsTheme.Radius.tile)
                setPadding(dp(10), dp(6), dp(4), dp(6))
                isClickable = true
                isFocusable = true
                setOnClickListener { selectTab(tab.id) }
            }
            val label = TextView(this).apply {
                text = tab.title?.takeIf { it.isNotBlank() }
                    ?: tab.url?.let { hostOf(it) }
                    ?: getString(R.string.browser_new_tab)
                textSize = SettingsTheme.Type.section
                setTextColor(if (active) theme.label else theme.sublabel)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                maxWidth = dp(150)
            }
            chip.addView(label, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            val close = ImageButton(this).apply {
                setImageResource(R.drawable.ic_close)
                contentDescription = getString(R.string.browser_tab_close)
                background = null
                imageTintList = android.content.res.ColorStateList.valueOf(if (active) theme.sublabel else theme.faint)
                setPadding(dp(6), dp(6), dp(6), dp(6))
                layoutParams = LinearLayout.LayoutParams(dp(26), dp(26))
                setOnClickListener { closeTab(tab.id) }
            }
            chip.addView(close)
            tabRow.addView(chip, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32)).apply {
                marginEnd = dp(6)
            })
        }
        val add = ImageButton(this).apply {
            setImageResource(R.drawable.ic_add)
            contentDescription = getString(R.string.browser_new_tab)
            background = rounded(theme.surface, SettingsTheme.Radius.tile)
            imageTintList = android.content.res.ColorStateList.valueOf(theme.sublabel)
            setPadding(dp(7), dp(7), dp(7), dp(7))
            setOnClickListener { newTab(url = null) }
            layoutParams = LinearLayout.LayoutParams(dp(32), dp(32))
        }
        tabRow.addView(add)
    }

    private fun updateControls() {
        if (!::surface.isInitialized) return
        val canBack = surface.canGoBack()
        val canForward = surface.canGoForward()
        val tab = surface.activeTab()
        val loading = tab?.loading == true
        backButton.isEnabled = canBack
        backButton.alpha = if (canBack) 1f else 0.35f
        forwardButton.isEnabled = canForward
        forwardButton.alpha = if (canForward) 1f else 0.35f
        reloadButton.setImageResource(if (loading) R.drawable.ic_close else R.drawable.ic_browser_reload)
        reloadButton.contentDescription = getString(if (loading) R.string.browser_stop else R.string.browser_reload)
        progressBar.visibility = if (loading) View.VISIBLE else View.GONE
        progressBar.progress = tab?.progress ?: 0
        val title = tab?.title?.takeIf { it.isNotBlank() }
            ?: tab?.url?.let { hostOf(it) }
            ?: getString(R.string.browser_title)
        val split = surface.paneCount()
        titleView.text = when {
            loading -> getString(R.string.browser_loading_title, title)
            split > 1 -> getString(R.string.browser_split_title, title, split)
            else -> title
        }
        titleView.setTextColor(if (surface.isDesktopMode()) theme.accentText else theme.sublabel)
        syncAddress()
        renderTabs()
        val find = tab?.let { it } ?: return
        if (::findCount.isInitialized && tab.findQuery.isNotBlank()) {
            findCount.text = if (tab.findMatches > 0) "${tab.findActive}/${tab.findMatches}" else getString(R.string.browser_find_none)
        }
    }

    private fun syncAddress() {
        if (!::address.isInitialized) return
        if (address.hasFocus()) return
        val url = try {
            surface.activeTab()?.webView?.url
        } catch (_: Throwable) {
            null
        } ?: surface.activeTab()?.url
        address.setText(url.orEmpty())
    }

    private fun submitAddress() {
        val raw = address.text?.toString().orEmpty()
        val normalized = BrowserPolicy.normalize(raw)
        if (normalized == null) {
            toast(getString(R.string.browser_only_http))
            syncAddress()
            return
        }
        address.clearFocus()
        surface.open(normalized, newTab = false)
    }

    private fun showErrorPanel(error: JSONObject) {
        if (!::errorTitle.isInitialized) return
        val kind = error.optString("kind")
        val code = error.optString("code")
        val description = error.optString("description")
        val url = error.optString("url")
        errorTitle.text = when (kind) {
            "http" -> getString(R.string.browser_error_http, code)
            "crash" -> getString(R.string.browser_error_crash)
            "tls" -> getString(R.string.browser_error_tls)
            "address" -> getString(R.string.browser_error_address)
            else -> getString(R.string.browser_load_failed)
        }
        errorMessage.text = if (url.isNotBlank()) "$description\n$url" else description
        errorPanel.visibility = View.VISIBLE
        progressBar.visibility = View.GONE
    }

    private fun hideError() {
        if (::errorPanel.isInitialized) errorPanel.visibility = View.GONE
    }

    private fun publishState(force: Boolean = false) {
        val now = android.os.SystemClock.uptimeMillis()
        if (!force && now - lastPublishAt < 120L) return
        lastPublishAt = now
        BrowserBridge.publish(this)
    }

    // -------------------------------------------------------------- navigation

    internal fun load(url: String) = surface.open(url, newTab = false)

    fun loadHome() = surface.loadHome()

    fun goBackOnce(): Boolean {
        val moved = surface.goBack()
        if (moved) publishState(force = true)
        return moved
    }

    fun goForwardOnce(): Boolean {
        val moved = surface.goForward()
        if (moved) publishState(force = true)
        return moved
    }

    fun reloadPage() = surface.reload()

    private fun stopLoading() = surface.stop()

    private fun reloadOrStop() {
        if (surface.activeTab()?.loading == true) stopLoading() else reloadPage()
    }

    fun closeNow() {
        finish()
    }

    fun isBusy(): Boolean = surface.isBusy()

    // -------------------------------------------------------------------- tabs

    internal fun newTab(url: String? = null): BrowserTab? {
        val tab = surface.newTab(url)
        if (tab != null) {
            updateControls()
            publishState(force = true)
        }
        return tab
    }

    fun closeTab(tabId: String? = null): Boolean {
        val closed = surface.closeTab(tabId)
        if (closed) {
            updateControls()
            publishState(force = true)
        }
        return closed
    }

    fun selectTab(tabId: String?): Boolean {
        if (tabId.isNullOrBlank()) return false
        val selected = surface.selectTab(tabId)
        if (selected) {
            hideError()
            updateControls()
            publishState(force = true)
        }
        return selected
    }

    fun openPanes(urls: List<String>, ratios: FloatArray? = null): Boolean {
        val opened = surface.openPanes(urls, ratios)
        if (opened) {
            updateControls()
            publishState(force = true)
        }
        return opened
    }

    fun setVisiblePanes(count: Int, ratios: FloatArray? = null): Boolean {
        val changed = surface.setVisiblePanes(count, ratios)
        if (changed) {
            updateControls()
            publishState(force = true)
        }
        return changed
    }

    fun setPaneRatios(ratios: FloatArray): Boolean {
        val changed = surface.setRatios(ratios)
        if (changed) publishState(force = true)
        return changed
    }

    // --------------------------------------------------------------- find/share

    fun openFind(): Boolean {
        if (surface.tabs().isEmpty()) return false
        findOpen = true
        findBar.visibility = View.VISIBLE
        findInput.requestFocus()
        return true
    }

    fun findInPage(query: String): Boolean {
        val text = query.trim()
        if (text.isEmpty()) {
            clearFind()
            return false
        }
        if (!findOpen) {
            findOpen = true
            findBar.visibility = View.VISIBLE
        }
        val found = surface.find(text)
        publishState(force = true)
        return found
    }

    fun findNext(forward: Boolean): Boolean {
        val moved = surface.findNext(forward)
        publishState()
        return moved
    }

    fun clearFind() {
        surface.clearFind()
        if (::findInput.isInitialized) findInput.setText("")
        if (::findCount.isInitialized) findCount.text = ""
        if (::findBar.isInitialized) findBar.visibility = View.GONE
        findOpen = false
        publishState(force = true)
    }

    private fun closeFind() = clearFind()

    fun sharePage(): Boolean {
        val tab = surface.activeTab() ?: return false
        val url = tab.webView.url ?: tab.url ?: return false
        return try {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_SUBJECT, tab.title ?: url)
                putExtra(Intent.EXTRA_TEXT, if (tab.title.isNullOrBlank()) url else "${tab.title}\n$url")
            }
            startActivity(Intent.createChooser(send, getString(R.string.browser_share)))
            true
        } catch (t: Throwable) {
            Log.w(TAG, "share failed", t)
            false
        }
    }

    // ------------------------------------------------------------- UA / zoom

    fun setDesktopMode(enabled: Boolean): Boolean {
        val changed = surface.setDesktopMode(enabled)
        if (changed) updateControls()
        return changed
    }

    fun isDesktopMode(): Boolean = surface.isDesktopMode()

    fun setZoom(percent: Int): Int = surface.setZoom(percent)

    fun zoomStep(delta: Int): Int = surface.zoomStep(delta)

    // -------------------------------------------------------------- downloads

    private fun enqueueDownload(url: String, userAgent: String, contentDisposition: String, mimeType: String) {
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            toast(getString(R.string.browser_download_unsupported))
            return
        }
        val refusal = try {
            BrowserPolicy.refusal(Uri.parse(url), BrowserBridge.ownPorts())
        } catch (_: Throwable) {
            getString(R.string.browser_download_unsupported)
        }
        if (refusal != null) {
            toast(refusal)
            return
        }
        try {
            val name = URLUtil.guessFileName(url, contentDisposition, mimeType)
            val request = DownloadManager.Request(Uri.parse(url))
                .setTitle(name)
                .setMimeType(mimeType.takeIf { it.isNotBlank() })
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name)
            if (userAgent.isNotBlank()) request.addRequestHeader("User-Agent", userAgent)
            val cookies = try {
                BrowserProfiles.cookieManager(surface.profileName)?.getCookie(url)
            } catch (_: Throwable) {
                null
            }
            if (!cookies.isNullOrBlank()) request.addRequestHeader("Cookie", cookies)
            val manager = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
            manager.enqueue(request)
            toast(getString(R.string.browser_downloading, name))
        } catch (t: Throwable) {
            Log.w(TAG, "download failed", t)
            toast(getString(R.string.browser_download_failed))
        }
    }

    private fun openDownloads() {
        try {
            startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS))
        } catch (t: Throwable) {
            Log.w(TAG, "downloads UI unavailable", t)
        }
    }

    // ---------------------------------------------------------------- uploads

    private fun startUpload(
        callback: ValueCallback<Array<Uri>>?,
        params: WebChromeClient.FileChooserParams?,
    ): Boolean {
        uploadCallback?.onReceiveValue(null)
        uploadCallback = callback
        uploadCameraFile = null
        uploadAllowMultiple = params?.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE
        return try {
            val sheet = AttachmentSheet(this) { mode -> pickUpload(mode) }
            sheet.setOnDismissListener {
                if (uploadCallback != null && uploadCameraFile == null) {
                    uploadCallback?.onReceiveValue(null)
                    uploadCallback = null
                }
            }
            sheet.show()
            true
        } catch (t: Throwable) {
            Log.w(TAG, "upload sheet failed", t)
            uploadCallback = null
            false
        }
    }

    private fun pickUpload(mode: AttachmentSheet.Mode) {
        try {
            when (mode) {
                AttachmentSheet.Mode.CAMERA -> {
                    val intent = cameraCaptureIntent()
                    if (intent != null) {
                        uploadLauncher.launch(intent)
                        return
                    }
                    launchGallery()
                }
                AttachmentSheet.Mode.GALLERY -> launchGallery()
                AttachmentSheet.Mode.FILES -> {
                    uploadCameraFile = null
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        if (uploadAllowMultiple) putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    }
                    uploadLauncher.launch(intent)
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "upload picker failed", t)
            uploadCallback?.onReceiveValue(null)
            uploadCallback = null
            toast(getString(R.string.browser_upload_failed))
        }
    }

    private fun launchGallery() {
        uploadCameraFile = null
        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
            if (uploadAllowMultiple) putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        uploadLauncher.launch(intent)
    }

    private fun cameraCaptureIntent(): Intent? {
        val resolves = try {
            packageManager.queryIntentActivities(Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE), 0).isNotEmpty()
        } catch (_: Throwable) {
            false
        }
        if (!resolves) return null
        return try {
            val folder = File(cacheDir, "captures")
            if (!folder.isDirectory) folder.mkdirs()
            val file = File(folder, "browser-upload-${System.currentTimeMillis()}.jpg")
            uploadCameraFile = file
            val uri = FileProvider.getUriForFile(this, DiagnosticsExporter.AUTHORITY, file)
            Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(android.provider.MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "camera intent failed", t)
            uploadCameraFile = null
            null
        }
    }

    private val uploadLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val callback = uploadCallback
        uploadCallback = null
        val camera = uploadCameraFile
        uploadCameraFile = null
        if (callback == null) return@registerForActivityResult
        val uris = ArrayList<Uri>()
        result.data?.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) clip.getItemAt(index)?.uri?.let(uris::add)
        }
        result.data?.data?.let(uris::add)
        if (uris.isEmpty() && camera != null && camera.isFile && camera.length() > 0) {
            try {
                uris.add(FileProvider.getUriForFile(this, DiagnosticsExporter.AUTHORITY, camera))
            } catch (_: Throwable) {
            }
        }
        callback.onReceiveValue(if (uris.isEmpty()) null else uris.toTypedArray())
    }

    // ------------------------------------------------------------------- menu

    private fun themedPopupContext(): Context = android.view.ContextThemeWrapper(
        this,
        if (ombTheme.dark) android.R.style.Theme_DeviceDefault else android.R.style.Theme_DeviceDefault_Light,
    )

    private fun dialogThemeRes(): Int =
        if (ombTheme.dark) android.R.style.Theme_DeviceDefault_Dialog_Alert
        else android.R.style.Theme_DeviceDefault_Light_Dialog_Alert

    private fun showMenu() {
        val popup = PopupMenu(themedPopupContext(), menuButton)
        popup.menu.add(0, MENU_NEW_TAB, 0, getString(R.string.browser_new_tab))
        popup.menu.add(1, MENU_SHARE, 1, getString(R.string.browser_share))
        popup.menu.add(2, MENU_FIND, 2, getString(R.string.browser_find))
        popup.menu.add(3, MENU_START, 3, getString(R.string.browser_home))
        popup.menu.add(4, MENU_DOWNLOADS, 4, getString(R.string.browser_downloads))
        popup.menu.add(5, MENU_DESKTOP, 5, getString(R.string.browser_desktop_site)).isCheckable = true
        popup.menu.findItem(MENU_DESKTOP).isChecked = surface.isDesktopMode()
        popup.menu.add(6, MENU_ZOOM_IN, 6, getString(R.string.browser_zoom_in))
        popup.menu.add(7, MENU_ZOOM_OUT, 7, getString(R.string.browser_zoom_out))
        popup.menu.add(8, MENU_ZOOM_RESET, 8, getString(R.string.browser_zoom_reset))
        popup.menu.add(9, MENU_SPLIT_2, 9, getString(R.string.browser_split_two))
        popup.menu.add(10, MENU_SPLIT_3, 10, getString(R.string.browser_split_three))
        popup.menu.add(11, MENU_SPLIT_1, 11, getString(R.string.browser_split_single))
        popup.menu.add(12, MENU_CLOSE, 12, getString(R.string.browser_close))
        popup.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                MENU_NEW_TAB -> newTab(url = null)
                MENU_SHARE -> sharePage()
                MENU_FIND -> openFind()
                MENU_START -> loadHome()
                MENU_DOWNLOADS -> openDownloads()
                MENU_DESKTOP -> setDesktopMode(!surface.isDesktopMode())
                MENU_ZOOM_IN -> zoomStep(10)
                MENU_ZOOM_OUT -> zoomStep(-10)
                MENU_ZOOM_RESET -> setZoom(100)
                MENU_SPLIT_1 -> setVisiblePanes(1)
                MENU_SPLIT_2 -> splitInto(2)
                MENU_SPLIT_3 -> splitInto(3)
                MENU_CLOSE -> closeNow()
            }
            true
        }
        popup.show()
    }

    /** Splits the region into [count] panes, opening the start page in the new panes. */
    private fun splitInto(count: Int) {
        val tabs = surface.tabs()
        while (tabs.size < count) {
            if (surface.newTab(null) == null) break
        }
        setVisiblePanes(count)
    }

    // ---------------------------------------------------------------- JS dialogs

    private fun showJsDialog(request: BrowserSurface.DialogRequest): Boolean {
        if (isFinishing || isDestroyed) {
            when (request) {
                is BrowserSurface.DialogRequest.Alert -> request.result.confirm()
                is BrowserSurface.DialogRequest.Confirm -> request.result.cancel()
                is BrowserSurface.DialogRequest.Prompt -> request.result.cancel()
            }
            return true
        }
        when (request) {
            is BrowserSurface.DialogRequest.Alert -> {
                com.google.android.material.dialog.MaterialAlertDialogBuilder(this, dialogThemeRes())
                    .setMessage(request.message)
                    .setPositiveButton(android.R.string.ok) { _, _ -> request.result.confirm() }
                    .setOnCancelListener { request.result.cancel() }
                    .show()
            }
            is BrowserSurface.DialogRequest.Confirm -> {
                com.google.android.material.dialog.MaterialAlertDialogBuilder(this, dialogThemeRes())
                    .setMessage(request.message)
                    .setPositiveButton(android.R.string.ok) { _, _ -> request.result.confirm() }
                    .setNegativeButton(android.R.string.cancel) { _, _ -> request.result.cancel() }
                    .setOnCancelListener { request.result.cancel() }
                    .show()
            }
            is BrowserSurface.DialogRequest.Prompt -> {
                val tf = OmbM3Components.textField(
                    context = themedPopupContext(),
                    theme = ombTheme,
                    label = request.message,
                    value = request.defaultValue,
                    singleLine = true,
                    clearable = true,
                )
                val box = android.widget.FrameLayout(this).apply {
                    setPadding(dp(20), dp(8), dp(20), 0)
                    addView(tf.layout)
                }
                com.google.android.material.dialog.MaterialAlertDialogBuilder(this, dialogThemeRes())
                    .setMessage(request.message)
                    .setView(box)
                    .setPositiveButton(android.R.string.ok) { _, _ -> request.result.confirm(tf.editText.text?.toString().orEmpty()) }
                    .setNegativeButton(android.R.string.cancel) { _, _ -> request.result.cancel() }
                    .setOnCancelListener { request.result.cancel() }
                    .show()
            }
        }
        return true
    }

    // ---------------------------------------------------------------- agent API

    fun captureScreenshot(): JSONObject? {
        val dir = File(WorkspaceStore(this).active().dir, "captures")
        return surface.captureScreenshot(dir)
    }

    fun evaluateJavascript(script: String, callback: (String?) -> Unit) = surface.evaluateJavascript(script, callback)

    fun pageText(callback: (String?) -> Unit) = surface.pageText(callback)

    fun currentProfileName(): String = surface.profileName

    fun currentBotId(): String? = surface.spec.botId

    fun currentThreadId(): String? = surface.spec.threadId

    fun isOpenLive(): Boolean = !isFinishing && !isDestroyed

    /** Called from the bridge while the browser is open. */
    fun snapshot(): JSONObject = surface.snapshot().apply {
        put("open", isOpenLive())
        put("startedAt", startedAt)
    }

    // --------------------------------------------------------------- overrides

    override fun onDestroy() {
        BrowserBridge.onClosed(this)
        uploadCallback?.onReceiveValue(null)
        uploadCallback = null
        try {
            surface.destroy()
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    // ------------------------------------------------------------------ helpers

    private fun dp(value: Int): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP,
        value.toFloat(),
        resources.displayMetrics,
    ).toInt()

    private fun rounded(fill: Int, radiusDp: Int): GradientDrawable = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = dp(radiusDp).toFloat()
    }

    private fun hostOf(url: String): String? = try {
        Uri.parse(url).host
    } catch (_: Throwable) {
        null
    }

    private fun toast(message: String) {
        if (isFinishing || isDestroyed) return
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }

    companion object {
        private const val TAG = "OMB-Browser"
        private const val EXTRA_URL = "url"
        private const val EXTRA_BOT_ID = "botId"
        private const val EXTRA_THREAD_ID = "threadId"
        private const val EXTRA_PANES = "panes"
        private const val EXTRA_PANE_URLS = "paneUrls"

        private const val MENU_NEW_TAB = 1
        private const val MENU_SHARE = 2
        private const val MENU_FIND = 3
        private const val MENU_START = 4
        private const val MENU_DOWNLOADS = 5
        private const val MENU_DESKTOP = 6
        private const val MENU_ZOOM_IN = 7
        private const val MENU_ZOOM_OUT = 8
        private const val MENU_ZOOM_RESET = 9
        private const val MENU_SPLIT_2 = 10
        private const val MENU_SPLIT_3 = 11
        private const val MENU_SPLIT_1 = 12
        private const val MENU_CLOSE = 13

        fun intent(
            context: Context,
            url: String?,
            botId: String? = null,
            threadId: String? = null,
            panes: Int = 1,
            paneUrls: List<String>? = null,
        ): Intent {
            return Intent(context, BrowserActivity::class.java).apply {
                if (!url.isNullOrBlank()) putExtra(EXTRA_URL, url)
                if (!botId.isNullOrBlank()) putExtra(EXTRA_BOT_ID, botId)
                if (!threadId.isNullOrBlank()) putExtra(EXTRA_THREAD_ID, threadId)
                if (panes > 1) putExtra(EXTRA_PANES, panes)
                if (!paneUrls.isNullOrEmpty()) putStringArrayListExtra(EXTRA_PANE_URLS, ArrayList(paneUrls))
            }
        }
    }
}
