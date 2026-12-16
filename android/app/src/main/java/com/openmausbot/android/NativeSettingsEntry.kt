package com.openmausbot.android

import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.lang.ref.WeakReference

/**
 * The native Settings hand-off for the WebView page.
 *
 * The web app opens Settings from the avatar ("You") menu in React state — it
 * makes no bridge call, so the shell cannot see it through `window.ogb`. The
 * smallest reliable hook that needs no change to `ogb-shim.js` is:
 *
 *  1. [JsInterface] is registered as `window.OmbNative`. A future shim can call
 *     `window.OmbNative.openSettings("overview")` directly (see the snippet in
 *     the milestone report) instead of relying on the DOM interceptor.
 *  2. [DOCUMENT_START_SCRIPT] installs a document-start, capture-phase click
 *     listener that recognises the avatar menu's "Settings" / "设置" item,
 *     swallows the React click and asks the native side to open
 *     [SettingsActivity]. Every other "Settings" button on the page is left
 *     alone (the item must live inside the avatar menu popup).
 *
 * The bridge method `settings.native.open` is also served by AndroidOgbBridge so
 * the page can open native Settings from any future code path.
 */
object NativeSettingsEntry {

    private var mainWebView = WeakReference<WebView>(null)

    private val ORIGINS = BackendClient.origins

    fun attach(webView: WebView) {
        mainWebView = WeakReference(webView)
    }

    /** The live app WebView, used to apply appearance changes without a reload. */
    fun mainWebView(): WebView? = mainWebView.get()

    fun installDocumentStart(webView: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return
        try {
            WebViewCompat.addDocumentStartJavaScript(webView, DOCUMENT_START_SCRIPT, ORIGINS)
        } catch (_: Throwable) {
        }
    }

    /**
     * Registered by MainActivity as `OmbNative`. Kept deliberately tiny and
     * future-proof: add a method here and the web page (or a later shim) can
     * reach it without another MainActivity edit.
     */
    class JsInterface(private val activity: MainActivity) {

        @JavascriptInterface
        fun openSettings(page: String?) {
            val target = page?.trim()?.takeIf { it.isNotEmpty() }
            activity.runOnUiThread { activity.openNativeSettings(target) }
        }

        @JavascriptInterface
        fun contractVersion(): Int = SettingsCatalog.CONTRACT_VERSION
    }

    /**
     * Runs before the page's modules. It must stay defensive: only the avatar
     * menu's Settings entry is intercepted, the React handlers are stopped only
     * after the native call is queued, and every step is wrapped so a future
     * web redesign degrades to the normal web settings UI instead of breaking.
     */
    val DOCUMENT_START_SCRIPT: String = """
        (function () {
          try {
            if (window.__ombNativeSettingsHook) return;
            window.__ombNativeSettingsHook = true;

            function openNative(page) {
              try {
                if (window.OmbNative && typeof window.OmbNative.openSettings === 'function') {
                  window.OmbNative.openSettings(page || '');
                  return true;
                }
              } catch (e) {}
              return false;
            }
            window.__ombOpenNativeSettings = openNative;

            function labelOf(el) {
              try {
                return ((el.getAttribute && el.getAttribute('aria-label')) || el.textContent || '').trim();
              } catch (e) { return ''; }
            }

            function isSettingsLabel(text) {
              var cleaned = text.replace(/\s*(Ctrl|Cmd|⌘)\s*[,+].*$/i, '').trim();
              return /^(Settings|设置|設定)$/i.test(cleaned);
            }

            // The avatar popup is the one role=menu labelled "You"; its Settings
            // entry carries data-menu-key="settings" (stable across translations),
            // so match that first and fall back to the label for older builds.
            function settingsItemFor(target) {
              var byKey = target.closest ? target.closest('[role="menu"][aria-label="You"] [data-menu-key="settings"]') : null;
              if (byKey) return byKey;
              var item = target.closest ? target.closest('button, [role="menuitem"], [role="button"], a') : null;
              if (!item) return null;
              var menu = item.closest ? item.closest('[role="menu"][aria-label="You"]') : null;
              if (!menu) return null;
              return isSettingsLabel(labelOf(item)) ? item : null;
            }

            document.addEventListener('click', function (event) {
              try {
                var target = event.target;
                if (!target || !target.closest) return;
                var item = settingsItemFor(target);
                if (!item) return;
                event.preventDefault();
                event.stopPropagation();
                if (event.stopImmediatePropagation) event.stopImmediatePropagation();
                if (!openNative('')) return;
                // Close the avatar popup so the person does not come back to an
                // open menu after leaving native Settings. Pointerdown is what
                // the popup listens for; dispatch it outside this click.
                setTimeout(function () {
                  try {
                    var close = new PointerEvent('pointerdown', { bubbles: true, clientX: 2, clientY: 2, pointerId: 1, isPrimary: true });
                    document.body.dispatchEvent(close);
                  } catch (e) {}
                }, 30);
              } catch (e) {}
            }, true);
          } catch (e) {}
        })();
    """.trimIndent()
}
