package com.openmausbot.android

import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

/**
 * The web entry points for the native screens ([SurfacesActivity]).
 *
 * The web app has no bridge call for these surfaces, so the same technique the
 * native Settings hand-off uses applies: a document-start, capture-phase click
 * listener recognises the three existing affordances and opens the native page
 * instead of the web one, and (for Rooms/Files, which have no mobile entry of
 * their own today) inserts one "All screens" item into the avatar ("You") menu.
 * Every step is defensive: if the web app changes, the click falls through to
 * the normal web behaviour instead of dead-ending.
 *
 *   - top-bar / drawer Inbox button  -> native Inbox
 *   - avatar menu "Automations"      -> native Routines
 *   - avatar menu "Plan & billing"   -> native Usage
 *   - injected avatar menu item      -> native All screens hub (Inbox, Rooms,
 *                                       Routines, Files, Usage)
 *
 * `window.OmbScreens.open(surface)` is also registered so a future web build can
 * open a surface directly, and the bridge method `screens.native.open` is served
 * by AndroidOgbBridge.
 */
object SurfacesEntry {

    private val ORIGINS = BackendClient.origins

    /** Contract version of the JS surface ids; bump when a new id is added. */
    const val CONTRACT_VERSION = 1

    fun installDocumentStart(webView: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return
        try {
            WebViewCompat.addDocumentStartJavaScript(webView, DOCUMENT_START_SCRIPT, ORIGINS)
        } catch (_: Throwable) {
        }
    }

    /** Registered by MainActivity as `OmbScreens`. */
    class JsInterface(private val activity: MainActivity) {

        @JavascriptInterface
        fun open(surface: String?) {
            val target = surface?.trim()?.lowercase()?.takeIf { it in SurfacesActivity.SURFACES }
            activity.runOnUiThread { activity.openNativeSurface(target) }
        }

        @JavascriptInterface
        fun contractVersion(): Int = CONTRACT_VERSION
    }

    /**
     * Runs before the page's modules. It must stay defensive: it only swallows a
     * click after the native hand-off is queued, and every step is wrapped so a
     * web redesign degrades to the normal web behaviour.
     */
    val DOCUMENT_START_SCRIPT: String = """
        (function () {
          try {
            if (window.__ombNativeScreensHook) return;
            window.__ombNativeScreensHook = true;

            function nativeOpen(surface) {
              try {
                if (window.OmbScreens && typeof window.OmbScreens.open === 'function') {
                  window.OmbScreens.open(surface || '');
                  return true;
                }
              } catch (e) {}
              return false;
            }
            window.__ombOpenNativeScreens = nativeOpen;

            function swallow(event) {
              try {
                event.preventDefault();
                event.stopPropagation();
                if (event.stopImmediatePropagation) event.stopImmediatePropagation();
              } catch (e) {}
            }

            // 1. Inbox: the top-bar and drawer buttons carry this aria-label.
            document.addEventListener('click', function (event) {
              try {
                var target = event.target;
                if (!target || !target.closest) return;
                var button = target.closest('button[aria-label]');
                if (!button) return;
                var label = (button.getAttribute('aria-label') || '').trim();
                if (!/^(Inbox|收件箱)/i.test(label)) return;
                if (!nativeOpen('inbox')) return;
                swallow(event);
              } catch (e) {}
            }, true);

            // 2. Avatar menu rows that already map to a native surface.
            document.addEventListener('click', function (event) {
              try {
                var target = event.target;
                if (!target || !target.closest) return;
                var item = target.closest('[role="menu"][aria-label="You"] [data-menu-key]');
                if (!item) return;
                // The native fallback button ("open the full editor") re-clicks a
                // menu row on purpose; let that click reach React instead of
                // bouncing straight back into this native screen.
                if (window.__ombAllowWebSurfaces === true) return;
                var key = item.getAttribute('data-menu-key');
                if (key !== 'automations' && key !== 'plan') return;
                if (!nativeOpen(key === 'automations' ? 'routines' : 'usage')) return;
                swallow(event);
                closeMenu();
              } catch (e) {}
            }, true);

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

            // 3. The one extra row: Rooms and Files have no mobile entry today, so
            //    the You menu gets an "All screens" item that opens the native hub.
            document.addEventListener('click', function (event) {
              try {
                var target = event.target;
                if (!target || !target.closest) return;
                var item = target.closest('[data-omb-screens]');
                if (!item) return;
                if (!nativeOpen('hub')) return;
                swallow(event);
                closeMenu();
              } catch (e) {}
            }, true);

            function menuLabel() {
              try {
                var lang = (document.documentElement.getAttribute('lang') || navigator.language || '').toLowerCase();
                return lang.indexOf('zh') === 0 ? '全部界面' : 'All screens';
              } catch (e) { return 'All screens'; }
            }

            function inject(menu) {
              try {
                if (!menu || menu.querySelector('[data-omb-screens]')) return;
                var template = menu.querySelector('[data-menu-key="settings"]');
                if (!template || !template.parentNode) return;
                var item = template.cloneNode(true);
                item.removeAttribute('data-menu-key');
                item.setAttribute('data-omb-screens', 'hub');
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
                  svg.innerHTML = '<rect x="3" y="3" width="7" height="7" rx="1"></rect>' +
                    '<rect x="14" y="3" width="7" height="7" rx="1"></rect>' +
                    '<rect x="3" y="14" width="7" height="7" rx="1"></rect>' +
                    '<rect x="14" y="14" width="7" height="7" rx="1"></rect>';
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

            // Re-scan after any click: the avatar menu is mounted after the tap,
            // so a one-shot scan at document start would miss it.
            document.addEventListener('click', function () {
              setTimeout(scan, 60);
            }, true);

            function startObserver() {
              try {
                var root = document.documentElement || document.body;
                if (!root) { setTimeout(startObserver, 60); return; }
                var observer = new MutationObserver(function () { scan(); });
                observer.observe(root, { childList: true, subtree: true });
                window.__ombScreensObserver = observer;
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
