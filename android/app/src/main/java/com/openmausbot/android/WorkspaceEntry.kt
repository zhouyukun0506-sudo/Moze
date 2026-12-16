package com.openmausbot.android

import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

/**
 * The discovery and entry point for the free-window workspace in the web page.
 *
 * The workspace has no route of its own yet, and the shim must not change, so
 * this uses exactly the technique [NativeSettingsEntry] and [SurfacesEntry]
 * already use: a document-start capture listener adds one "全景虚拟屏 /
 * Workspace" row to the avatar ("You") menu, next to Settings and All screens,
 * and opens the native canvas when it is tapped. `window.OmbWorkspace.open()`
 * is also registered so a later web build can trigger it directly.
 *
 * Every step is defensive: if a future web redesign removes the avatar menu,
 * the row is simply not injected and the web app keeps working; the native
 * large-screen trigger remains as the second entry point.
 */
object WorkspaceEntry {

    private val ORIGINS = BackendClient.origins

    /** Contract version of the workspace entry point; bump when the JS changes. */
    const val CONTRACT_VERSION = 1

    fun installDocumentStart(webView: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return
        try {
            WebViewCompat.addDocumentStartJavaScript(webView, DOCUMENT_START_SCRIPT, ORIGINS)
        } catch (_: Throwable) {
        }
    }

    /** Registered by MainActivity as `OmbWorkspace`. */
    class JsInterface(private val activity: MainActivity) {

        @JavascriptInterface
        fun open() {
            activity.runOnUiThread { activity.openWorkspace() }
        }

        @JavascriptInterface
        fun close() {
            activity.runOnUiThread { activity.closeWorkspace() }
        }

        @JavascriptInterface
        fun isOpen(): Boolean = activity.isWorkspaceOpen()

        @JavascriptInterface
        fun contractVersion(): Int = CONTRACT_VERSION
    }

    /**
     * Runs before the page's modules. It only clones the avatar menu's own
     * Settings row, so the injected item inherits the menu's exact styling and
     * localisation; the label is set from the page language.
     */
    val DOCUMENT_START_SCRIPT: String = """
        (function () {
          try {
            if (window.__ombWorkspaceHook) return;
            window.__ombWorkspaceHook = true;

            function nativeOpen() {
              try {
                if (window.OmbWorkspace && typeof window.OmbWorkspace.open === 'function') {
                  window.OmbWorkspace.open();
                  return true;
                }
              } catch (e) {}
              return false;
            }
            window.__ombOpenWorkspace = nativeOpen;

            function closeMenu() {
              setTimeout(function () {
                try {
                  var close = new PointerEvent('pointerdown', {
                    bubbles: true, clientX: 2, clientY: 2, pointerId: 1, isPrimary: true
                  });
                  document.body.dispatchEvent(close);
                } catch (e) {}
              }, 30);
            }

            document.addEventListener('click', function (event) {
              try {
                var target = event.target;
                if (!target || !target.closest) return;
                var item = target.closest('[data-omb-workspace]');
                if (!item) return;
                if (!nativeOpen()) return;
                event.preventDefault();
                event.stopPropagation();
                if (event.stopImmediatePropagation) event.stopImmediatePropagation();
                closeMenu();
              } catch (e) {}
            }, true);

            function menuLabel() {
              try {
                var lang = (document.documentElement.getAttribute('lang') || navigator.language || '').toLowerCase();
                return lang.indexOf('zh') === 0 ? '全景虚拟屏' : 'Workspace';
              } catch (e) { return 'Workspace'; }
            }

            function inject(menu) {
              try {
                if (!menu || menu.querySelector('[data-omb-workspace]')) return;
                var template = menu.querySelector('[data-menu-key="settings"]');
                if (!template || !template.parentNode) return;
                var item = template.cloneNode(true);
                item.removeAttribute('data-menu-key');
                item.setAttribute('data-omb-workspace', 'open');
                item.setAttribute('aria-label', menuLabel());
                var shortcut = item.querySelector('span[aria-hidden="true"]');
                if (shortcut && shortcut.parentNode) shortcut.parentNode.removeChild(shortcut);
                var spans = item.querySelectorAll('span');
                for (var i = 0; i < spans.length; i += 1) {
                  var span = spans[i];
                  if (span.querySelector('svg')) continue;
                  if (span.hasAttribute('aria-hidden')) continue;
                  if (span.children.length === 0) {
                    span.textContent = menuLabel();
                    break;
                  }
                }
                var svg = item.querySelector('span svg');
                if (svg) {
                  svg.innerHTML = '<rect x="2.5" y="4" width="9" height="16" rx="1.4"></rect>' +
                    '<rect x="13.5" y="4" width="8" height="7" rx="1.4"></rect>' +
                    '<rect x="13.5" y="13" width="8" height="7" rx="1.4"></rect>';
                }
                template.parentNode.insertBefore(item, template.nextSibling);
              } catch (e) {}
            }

            function scan() {
              try {
                var menus = document.querySelectorAll('[role="menu"][aria-label="You"]');
                for (var i = 0; i < menus.length; i += 1) inject(menus[i]);
              } catch (e) {}
            }

            document.addEventListener('click', function () {
              setTimeout(scan, 60);
            }, true);

            function startObserver() {
              try {
                var root = document.documentElement || document.body;
                if (!root) { setTimeout(startObserver, 60); return; }
                var observer = new MutationObserver(function () { scan(); });
                observer.observe(root, { childList: true, subtree: true });
                scan();
              } catch (e) {
                setTimeout(startObserver, 120);
              }
            }
            startObserver();
          } catch (e) {}
        })();
    """.trimIndent()
}
