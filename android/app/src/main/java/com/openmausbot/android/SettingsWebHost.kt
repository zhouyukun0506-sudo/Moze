package com.openmausbot.android

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * The "web sub-page host" phase 2 uses for the settings pages that are still
 * complex web flows (Devices, Vault, Spending, Features, Plan & billing, the
 * provider setup sheets and the appearance theme gallery).
 *
 * It is an in-activity WebView — the native Settings shell stays on screen
 * around it (its own top bar, its own back handling) — that loads the app's own
 * page and opens the matching web Settings sub-page. Nothing is screenshotted:
 * the web page runs normally and keeps its own behaviour (sign-in, file flows,
 * live server state) while the native shell owns navigation.
 */
class SettingsWebHost(
    private val activity: Activity,
    private val parent: FrameLayout,
    private val ui: SettingsUi,
    private val onTitle: (String) -> Unit,
) {
    private val root: FrameLayout = FrameLayout(activity).apply {
        setBackgroundColor(ui.theme.background)
        visibility = View.GONE
        layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
    }
    private val loading: TextView = TextView(activity).apply {
        setTextColor(ui.theme.sublabel)
        textSize = 13f
        gravity = Gravity.CENTER
        text = activity.getString(R.string.settings_web_loading)
        layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { gravity = Gravity.CENTER }
    }

    private var webView: WebView? = null
    private var loaded = false
    private var pendingPage: String? = null
    private var destroyed = false
    private var failed = false

    var page: String? = null
        private set

    val visible: Boolean get() = page != null

    init {
        root.addView(loading)
        parent.addView(root)
    }

    fun open(page: String, title: String) {
        if (destroyed) return
        this.page = page
        this.failed = false
        onTitle(title)
        root.visibility = View.VISIBLE
        ensure()
        // Each sub-page starts from the chat root. The embedded SPA keeps its
        // state, and an open settings sheet, avatar menu or plan screen left by
        // the previous visit would swallow the synthetic clicks this one needs.
        loaded = false
        pendingPage = page
        loading.visibility = View.VISIBLE
        loading.text = activity.getString(R.string.settings_web_loading)
        webView?.loadUrl(BackendClient.BASE + "/")
        scheduleChromeTune()
    }

    /** Re-applies the native palette to an already-open web sub-page. */
    fun applyTheme() {
        root.setBackgroundColor(ui.theme.background)
        loading.setTextColor(ui.theme.sublabel)
        webView?.setBackgroundColor(ui.theme.background)
        if (visible) injectNativeChrome()
    }

    fun hide() {
        page = null
        root.visibility = View.GONE
        try {
            webView?.onPause()
        } catch (_: Throwable) {
        }
    }

    fun destroy() {
        destroyed = true
        page = null
        try {
            (root.parent as? ViewGroup)?.removeView(root)
            webView?.stopLoading()
            webView?.destroy()
        } catch (_: Throwable) {
        }
        webView = null
    }

    private fun ensure() {
        if (webView != null) {
            webView?.onResume()
            return
        }
        val view = WebView(activity)
        @SuppressLint("SetJavaScriptEnabled")
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            mediaPlaybackRequiresUserGesture = false
            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
            cacheMode = android.webkit.WebSettings.LOAD_DEFAULT
        }
        view.setBackgroundColor(ui.theme.background)
        view.alpha = 0f
        view.layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val url = request.url
                val host = url.host
                if ((host == "127.0.0.1" || host == "localhost") && url.port == BackendClient.PORT) return false
                return try {
                    val uri = Uri.parse(url.toString())
                    if (uri.scheme == "http" || uri.scheme == "https") {
                        activity.startActivity(Intent(Intent.ACTION_VIEW, uri))
                    }
                    true
                } catch (_: Throwable) {
                    true
                }
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                if (destroyed) return
                loaded = true
                loading.visibility = View.GONE
                view?.alpha = 1f
                if (page == null) {
                    // Hidden before the load finished; the next open reloads anyway.
                    pendingPage = null
                    return
                }
                val queued = pendingPage
                pendingPage = null
                if (queued != null) {
                    injectPage(queued)
                    scheduleChromeTune()
                }
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?,
            ) {
                if (request?.isForMainFrame != true) return
                failed = true
                loading.visibility = View.VISIBLE
                loading.text = activity.getString(R.string.settings_web_failed)
                loading.setOnClickListener {
                    loaded = false
                    failed = false
                    pendingPage = page
                    loading.text = activity.getString(R.string.settings_web_loading)
                    loading.setOnClickListener(null)
                    webView?.reload()
                }
            }
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                if (newProgress in 1..99 && !failed) loading.visibility = View.VISIBLE
            }

            override fun onShowFileChooser(
                webView: WebView?,
                filePathCallback: android.webkit.ValueCallback<Array<Uri>>?,
                fileChooserParams: WebChromeClient.FileChooserParams?,
            ): Boolean {
                // The native Transfer page owns the phone's import/export pickers;
                // a web sub-page never needs to open one.
                filePathCallback?.onReceiveValue(null)
                return true
            }
        }
        root.addView(view)
        root.removeView(loading)
        root.addView(loading)
        webView = view
    }

    // ------------------------------------------------------- native web chrome

    /**
     * The embedded web page renders its own full-screen settings sheet with a
     * back button, close button and page title. The native shell already owns a
     * top bar with exactly those controls, so hosting the page as-is would show
     * two stacked headers. This re-styles the sheet to sit flush under the
     * native top bar: the scrim goes, the sheet loses its rounded top/insets,
     * its duplicate header row is hidden, and its surface uses the native page
     * background. The page content itself (rows, forms, actions) is untouched.
     */
    private fun injectNativeChrome() {
        val view = webView ?: return
        val background = SettingsTheme.hex(ui.theme.background)
        val js = """
            (function () {
              try {
                var bg = ${org.json.JSONObject.quote(background)};
                var style = document.getElementById('omb-native-chrome');
                if (!style) {
                  style = document.createElement('style');
                  style.id = 'omb-native-chrome';
                  (document.head || document.documentElement).appendChild(style);
                }
                style.textContent = [
                  '[data-settings-sheet] .glass-scrim{display:none!important}',
                  '[data-settings-sheet]{padding:0!important;background:transparent!important}',
                  '[data-settings-sheet] [role=dialog]{border-radius:0!important;width:100%!important;height:100%!important;max-height:none!important;margin:0!important;border:0!important;box-shadow:none!important;background:' + bg + '!important}',
                  '[data-settings-sheet] [role=dialog] > .flex.shrink-0.flex-col{display:none!important}',
                  '[data-settings-sheet] .settings-scroll{padding-bottom:28px!important}',
                  'html,body{background:' + bg + '!important}'
                ].join('\n');
                var back = document.querySelector('[data-settings-sheet] [data-settings-back]');
                if (back) {
                  var header = back.parentElement;
                  while (header && !(header.parentElement && header.parentElement.getAttribute('role') === 'dialog')) {
                    header = header.parentElement;
                  }
                  if (header) header.style.display = 'none';
                }
                var frame = document.querySelector('[data-settings-sheet]');
                if (frame) frame.style.background = 'transparent';
              } catch (e) {}
            })();
        """.trimIndent()
        try {
            view.evaluateJavascript(js, null)
        } catch (_: Throwable) {
        }
    }

    /** Re-applies the chrome skin while React mounts (and after re-renders). */
    private fun scheduleChromeTune() {
        val view = webView ?: return
        for (delay in longArrayOf(220L, 650L, 1400L, 2500L)) {
            view.postDelayed(
                {
                    if (!destroyed && visible) injectNativeChrome()
                },
                delay,
            )
        }
    }

    /**
     * Opens the matching web settings sub-page inside the loaded SPA.
     *
     * The web app has no settings deep link, so this drives its own UI: the
     * avatar menu's Settings item, then the root row for the page. Every step
     * is retried because React mounts asynchronously, and the state machine
     * handles the two leftovers a reused WebView can carry: a settings sheet
     * already open at another sub-page (click its "Settings" back button) and
     * an avatar menu left open by the previous injection (dismiss it with the
     * pointerdown the popover itself listens for).
     *
     * `plan` is not one of the settings rows in the plain-browser variant this
     * host renders (it shows "People" where the app shows "Plan & billing"),
     * so it opens from the avatar menu directly. Unknown ids simply exhaust
     * the retry budget and leave the page at the settings root instead of
     * dead-ending on a blank screen.
     */
    private fun injectPage(page: String) {
        val view = webView ?: return
        if (destroyed || this.page == null) return
        val js = """
            (function () {
              try {
                var page = ${org.json.JSONObject.quote(page)};
                var tries = 0;
                var LIMIT = 120;
                var done = false;
                function textOf(el) {
                  try { return ((el.getAttribute && el.getAttribute('aria-label')) || el.textContent || '').trim(); }
                  catch (e) { return ''; }
                }
                function click(el) { try { el.click(); } catch (e) {} }
                function menuRoot() { return document.querySelector('[role="menu"]'); }
                function sheet() { return document.querySelector('[data-settings-sheet]'); }
                function pageShown() {
                  var open = document.querySelector('[data-settings-page-open]');
                  return !!open && open.getAttribute('data-settings-page-open') === page;
                }
                function avatar() {
                  var buttons = document.querySelectorAll('button');
                  for (var i = 0; i < buttons.length; i += 1) {
                    var label = textOf(buttons[i]);
                    if (label === 'You' || label === '\u4f60' || label === '\u81ea\u5206') return buttons[i];
                  }
                  return null;
                }
                function menuItem(key) {
                  var el = document.querySelector('[role="menu"] [data-menu-key="' + key + '"]');
                  if (el) return el;
                  var items = document.querySelectorAll('[role="menuitem"][data-menu-key="' + key + '"]');
                  return items.length ? items[0] : null;
                }
                function settingsMenuItem() {
                  var el = menuItem('settings');
                  if (el) return el;
                  var items = document.querySelectorAll('[role="menu"] [role="menuitem"], [role="menu"] button');
                  for (var i = 0; i < items.length; i += 1) {
                    if (/^Settings/.test(textOf(items[i]))) return items[i];
                  }
                  return null;
                }
                function backToRoot() {
                  var host = sheet();
                  if (!host) return null;
                  var buttons = host.querySelectorAll('button');
                  for (var i = 0; i < buttons.length; i += 1) {
                    if (/^Settings$/.test(textOf(buttons[i]))) return buttons[i];
                  }
                  return null;
                }
                function dismissMenu() {
                  try {
                    document.body.dispatchEvent(new PointerEvent('pointerdown', {
                      bubbles: true, cancelable: true, clientX: 1, clientY: 1,
                      pointerId: 1, isPrimary: true, pointerType: 'touch'
                    }));
                  } catch (e) {
                    try {
                      document.body.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: 1, clientY: 1 }));
                    } catch (e2) {}
                  }
                }
                function openAvatarMenu() {
                  if (menuRoot()) { dismissMenu(); return; }
                  var el = avatar();
                  if (el) click(el);
                }
                function step() {
                  if (done) return;
                  tries += 1;
                  if (tries > LIMIT) return;
                  if (page === 'plan') {
                    var plan = menuItem('plan');
                    if (plan) { click(plan); done = true; setTimeout(dismissMenu, 600); return; }
                    openAvatarMenu();
                    setTimeout(step, 350);
                    return;
                  }
                  if (pageShown()) { done = true; setTimeout(dismissMenu, 300); return; }
                  var row = document.querySelector('[data-settings-page="' + page + '"]');
                  if (row) { click(row); done = true; setTimeout(dismissMenu, 600); return; }
                  if (sheet()) {
                    var back = backToRoot();
                    if (back) click(back);
                    setTimeout(step, 400);
                    return;
                  }
                  var item = settingsMenuItem();
                  if (item) { click(item); setTimeout(step, 500); return; }
                  openAvatarMenu();
                  setTimeout(step, 350);
                }
                step();
              } catch (e) {}
            })();
        """.trimIndent()
        try {
            view.evaluateJavascript(js, null)
        } catch (_: Throwable) {
        }
    }
}
