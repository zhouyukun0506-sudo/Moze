/*
 * ogb-shim.js — window.ogb for the Android WebView.
 *
 * Injected at document start by MainActivity (WebViewCompat.addDocumentStartJavaScript)
 * so it exists before Vite's module scripts run. Every method that needs the
 * native side returns a Promise settled by AndroidOgbBridge; the rest are
 * honest no-ops or clear rejections, never `undefined` where the React app
 * would call a function.
 *
 * The shape follows src/types/ogb.d.ts and electron/preload.cjs. Desktop-only
 * surfaces the app must not offer on a phone (updater, tray, window chrome,
 * local VM viewers, cloud account sheets) are deliberately absent: the UI
 * already treats an absent bridge key as "not this build".
 */
(function () {
  "use strict";

  var native = window.OgbAndroid;
  if (!native || typeof native.request !== "function") return;

  var info = {};
  try {
    info = JSON.parse(native.info());
  } catch (e) {
    info = {};
  }

  var pending = Object.create(null);
  var sequence = 0;

  function call(method, args) {
    return new Promise(function (resolve, reject) {
      var id = "ogb-" + (++sequence) + "-" + Date.now().toString(36);
      pending[id] = { resolve: resolve, reject: reject };
      try {
        native.request(id, method, JSON.stringify(args || []));
      } catch (error) {
        delete pending[id];
        reject(new Error(String((error && error.message) || error)));
      }
    });
  }

  window.__ombOgbSettle = function (id, ok, payload) {
    var entry = pending[id];
    if (!entry) return;
    delete pending[id];
    if (!ok) {
      entry.reject(new Error(payload || "Android bridge error"));
      return;
    }
    var value = null;
    try {
      value = payload ? JSON.parse(payload) : null;
    } catch (error) {
      value = payload;
    }
    entry.resolve(value);
  };

  function unsubscribe() {
    return function () {};
  }

  function notifyUnsubscribe() {
    return function () {};
  }

  // ---- Virtual browser state events ---------------------------------------
  // BrowserBridge pushes every URL/title/loading/error change here; the page
  // reads it through window.ogb.browser.onState.
  var browserStateListeners = [];
  var browserLastState = null;
  window.__ombBrowserState = function (raw) {
    var state = null;
    try {
      state = typeof raw === "string" ? JSON.parse(raw) : raw;
    } catch (e) {
      return;
    }
    if (!state || typeof state !== "object") return;
    browserLastState = state;
    for (var i = 0; i < browserStateListeners.length; i += 1) {
      try {
        browserStateListeners[i](state);
      } catch (e) {
      }
    }
  };

  function addBrowserStateListener(callback) {
    if (typeof callback !== "function") return function () {};
    browserStateListeners.push(callback);
    if (browserLastState) {
      try {
        callback(browserLastState);
      } catch (e) {
      }
    }
    return function () {
      var index = browserStateListeners.indexOf(callback);
      if (index >= 0) browserStateListeners.splice(index, 1);
    };
  }

  // External links opened with window.open (Cloud checkout, provider pages)
  // must leave the WebView; an in-page WebView there would have no sign-in.
  var openInPage = window.open;
  window.open = function (url, name, features) {
    try {
      var target = String(url || "");
      if (/^https?:\/\//i.test(target) && target.indexOf(window.location.origin) !== 0) {
        void call("external.open", [target]).catch(function () {});
        return null;
      }
    } catch (e) {
    }
    return openInPage ? openInPage.call(window, url, name, features) : null;
  };

  var notificationListeners = [];
  window.__ombNotifyOpen = function (raw) {
    var target = raw;
    try {
      target = typeof raw === "string" ? JSON.parse(raw) : raw;
    } catch (e) {
      return;
    }
    if (!target) return;
    for (var i = 0; i < notificationListeners.length; i += 1) {
      try {
        notificationListeners[i](target);
      } catch (e) {
      }
    }
  };

  var speechTranscriptListeners = [];
  var speechEndListeners = [];
  window.__ombSpeechTranscript = function (raw) {
    var line = raw;
    try {
      line = typeof raw === "string" ? JSON.parse(raw) : raw;
    } catch (e) {
      return;
    }
    if (!line) return;
    for (var i = 0; i < speechTranscriptListeners.length; i += 1) {
      try {
        speechTranscriptListeners[i](line);
      } catch (e) {
      }
    }
  };
  window.__ombSpeechEnd = function (raw) {
    var info = raw;
    try {
      info = typeof raw === "string" ? JSON.parse(raw) : raw;
    } catch (e) {
      return;
    }
    if (!info) return;
    for (var i = 0; i < speechEndListeners.length; i += 1) {
      try {
        speechEndListeners[i](info);
      } catch (e) {
      }
    }
  };

  var sharedListeners = [];
  window.__ombShared = function (raw) {
    var payload = raw;
    try {
      payload = typeof raw === "string" ? JSON.parse(raw) : raw;
    } catch (e) {
      return;
    }
    if (!payload) return;
    window.__ombPendingShare = payload;
    for (var i = 0; i < sharedListeners.length; i += 1) {
      try {
        sharedListeners[i](payload);
      } catch (e) {
      }
    }
    try {
      window.dispatchEvent(new CustomEvent("omb:shared", { detail: payload }));
    } catch (e) {
    }
  };

  // =====================================================================
  // Milestone 7: mobile layout, insets, predictive-back bridge, snap & ask
  // =====================================================================

  window.__ombShim = "m13";
  window.__ombErrors = [];
  try {
    window.addEventListener("error", function (event) {
      if (window.__ombErrors.length < 60) {
        window.__ombErrors.push(String((event && event.message) || event));
      }
    });
    window.addEventListener("unhandledrejection", function (event) {
      if (window.__ombErrors.length < 60) {
        var reason = event && event.reason;
        window.__ombErrors.push("unhandled: " + String((reason && reason.message) || reason));
      }
    });
  } catch (e) {
  }

  // =====================================================================
  // Milestone 15: measured performance + polish layer.
  // Every behaviour below is switchable from this one object so a single
  // line can undo it during verification (window.__ombPerf.<flag> = false).
  // Flags read at install time need a page reload to take effect. Nothing
  // here removes a user-visible feature.
  // =====================================================================
  var OMB_PERF = {
    scanCandidates: true,    // only re-inspect code blocks a mutation touched
    controlCache: true,      // reuse the last found sidebar/back control between passes
    singleBarsSync: true,    // one system-bar colour read per back-state pass (rate limited)
    // content-visibility:auto on offscreen message rows. Implemented and
    // verified functionally, but the on-device A/B (emulator, 100-row thread,
    // 15 s scroll) measured it as a net cost: +1.9 s main-thread work and
    // +10% app CPU with no frame-rate gain, because Chrome already rasters only
    // visible tiles. Ships off; flip to true with window.__ombPerf.contentVisibility
    // to opt in (the pass reads the flag live).
    contentVisibility: false,
    widgetVisibility: true,  // pause widget iframe animations while offscreen
    scrollEffects: true,     // drop stale glass blur while the message list scrolls
    settingsHooks: true,     // settings cards injected from the back-state pass, not 2 observers
    reducedMotion: true      // stop infinite animations under reduced motion
  };
  window.__ombPerf = OMB_PERF;

  // The layer's own stylesheet. Tap feedback keeps its hit box: opacity
  // instead of the old :active transform:scale(), which moved the target
  // under the finger on buttons near an edge.
  var OMB_PERF_CSS = [
    "html{-webkit-tap-highlight-color:transparent}",
    "button,[role=button],[role=menuitem],[role=option],a,summary{touch-action:manipulation}",
    "button,[role=button],a{transition:opacity var(--omb-motion-press) linear,background-color var(--omb-motion-page) var(--omb-motion-ease),color var(--omb-motion-page) var(--omb-motion-ease)}",
    "button:not([disabled]):active,[role=button]:active{opacity:var(--omb-press-alpha)}",
    "a:active{opacity:var(--omb-press-alpha)}",
    // The message list is the one surface where frosted glass repaints the
    // whole backdrop every frame. The tint stays, only the (expensive) blur
    // of the scrolled-under content is dropped for the duration of a scroll.
    "[data-omb-scrolling] .glass-bar:before{-webkit-backdrop-filter:none!important;backdrop-filter:none!important}",
    "[data-omb-scrolling] main.bg-app [data-composer-backdrop]{-webkit-backdrop-filter:none!important;backdrop-filter:none!important}",
    // Long threads: skip layout/paint of rows scrolled out of view. Only
    // switched on once a thread is long enough that it pays off (see
    // refreshBackState); contain-intrinsic-size remembers each row's real
    // height after its first render, so scroll anchoring stays stable.
    "[data-omb-cv] [data-look=message-bot]{content-visibility:auto;contain-intrinsic-size:auto 160px}",
    // Composer: scrolling inside a long draft must not chain-scroll the chat
    // underneath it, and the caret follows the app accent instead of the
    // platform default (which is nearly invisible on the glass surface).
    "[data-look=composer] textarea{overscroll-behavior:contain;caret-color:var(--color-accent,currentColor)}",
  ].join("");

  // The previous reduced-motion rule only shortened animation-duration under
  // !important, which left every `infinite` animation looping at 1 ms - more
  // work, not less. Stop them for real; the app's own media queries already
  // handle the rest.
  var OMB_PERF_REDUCED_CSS = [
    "@media (prefers-reduced-motion:reduce){",
    "html .omb-iui-skeleton::after{animation:none!important}",
    "html .omb-iui-skeleton{transition:none!important}",
    "html .omb-iui-spin{animation:none!important}",
    "#omb-lightbox.omb-open,#omb-lightbox.omb-closing,#omb-lightbox.omb-open .omb-lb-stage{animation:none!important}",
    "button,[role=button],a{transition:none!important}",
    "}",
  ].join("");

  var MOBILE_CSS = [
    // The one motion spec, mirrored from SettingsTheme.Motion in Kotlin:
    // 180ms fade + 8dp rise for pages/overlays, 140ms small state changes,
    // 120ms opacity-only press feedback, one easing curve. Duration/easing
    // tokens live here so no rule below carries a one-off number.
    ":root{--omb-safe-top:0px;--omb-safe-bottom:0px;--omb-safe-left:0px;--omb-safe-right:0px;--omb-ime-bottom:0px;--omb-motion-page:180ms;--omb-motion-fast:140ms;--omb-motion-press:120ms;--omb-motion-ease:cubic-bezier(.2,0,0,1);--omb-press-alpha:.72}",
    "html,body{background-color:var(--color-app,#141414)!important}",
    "body{overscroll-behavior-y:none}",
    // The single source of truth for system-bar spacing: a padded #root whose
    // surface colour is the app's own, so the strip behind the status bar is
    // indistinguishable from the top bar (no black slab).
    "#root{padding-top:var(--omb-safe-top)!important;padding-bottom:var(--omb-safe-bottom)!important;",
    "padding-left:var(--omb-safe-left)!important;padding-right:var(--omb-safe-right)!important;box-sizing:border-box!important}",
    // Fixed full-screen layers ignore #root's padding, so pad them explicitly.
    ".welcome-screen,[data-welcome],div[role=dialog][aria-modal=true].fixed,",
    "div[role=dialog][aria-modal=true][class*=inset-0]{padding-top:var(--omb-safe-top)!important;",
    "padding-bottom:var(--omb-safe-bottom)!important;box-sizing:border-box!important}",
    // Responsive guards for narrow phones.
    "pre,code,.shiki{max-width:100%!important}",
    "pre{overflow-x:auto!important;-webkit-overflow-scrolling:touch}",
    "main table,[role=dialog] table{display:block!important;overflow-x:auto!important;max-width:100%!important}",
    "img,video,canvas,iframe{max-width:100%!important}",
    "a{overflow-wrap:anywhere}",
    "[role=dialog]{max-width:100vw!important}",
    "[role=menu],[role=listbox]{max-width:calc(100vw - 16px)!important}",
    "[data-omb-hide]{display:none!important}",
    // Team map: the desktop canvas is a freeform absolute surface with saved
    // desktop coordinates. On phones we force a fit transform (the same idea
    // as the app's own "fit" action) so every department card is on screen.
    "[data-omb-team-fit='1']>[data-canvas-world]{transform:var(--omb-tm-fit,none)!important}",
    // Motion. One spec: page/overlay enter is fade + 8dp rise at 180ms with
    // cubic-bezier(.2,0,0,1); the drawer slides for the same 180ms; anything
    // else (press feedback) is opacity only. Press feedback must not move the
    // hit box: scaling on :active shifted the target under the finger and made
    // taps near a button edge need a retry, so the feedback lives on opacity.
    "@media (prefers-reduced-motion:no-preference){",
    "aside[data-sidebar]{transition:transform var(--omb-motion-page) var(--omb-motion-ease)!important}",
    "[role=dialog][aria-modal=true],[role=menu]{animation:omb-overlay-in var(--omb-motion-page) var(--omb-motion-ease)}",
    "[data-team-key]{animation:omb-bubble-in var(--omb-motion-page) var(--omb-motion-ease)}",
    "}",
    "@keyframes omb-overlay-in{from{opacity:0;transform:translateY(8px)}to{opacity:1;transform:none}}",
    "@keyframes omb-bubble-in{from{opacity:0;transform:translateY(8px)}to{opacity:1;transform:none}}",
  ].join("");

  // Milestone 8: phone reading rules. Upstream stays untouched; every rule
  // here is injected at runtime so a fresh upstream build keeps working.
  // Milestone 9: bubbles span the full comfortable phone width (~94%), the
  // action tray never steals bubble width again, and KaTeX gets a fluid
  // font-size with smooth horizontal scrolling.
  var MOBILE_MARKDOWN_CSS = [
    "@media (max-width:700px){",
    ":root{--chat-bubble-max:100%;--chat-bubble-pct:100%;--chat-card-pct:100%;--chat-prose-max:100%;--chat-column-max:100%}",
    ".chat-column{max-width:100%!important}",
    "[data-chat-bubble=simple]{max-width:94vw!important}",
    // M10: the real DOM is [data-chat-bubble=simple] > [data-citation-source]
    // > [data-look=bot-text].chat-md, so the inner width must be set on the
    // bubble itself, on every direct child wrapper (the citation-source div),
    // and on .chat-md by descendant selection. min-width keeps the de Moivre
    // style reply >= 320px on a 361px screen even when the flex row or a
    // .w-fit wrapper tries to shrink it; flex-shrink:0 stops the message row
    // from squeezing the bubble back down.
    "[data-chat-bubble=simple]:has(.chat-md),[data-reply-bubble]{width:95vw!important;max-width:95vw!important;min-width:min(320px,95vw)!important;flex-grow:0!important;flex-shrink:0!important;padding-inline:10px!important}",
    "[data-chat-bubble=simple]:has(.chat-md)>div{width:100%!important;max-width:100%!important;box-sizing:border-box!important}",
    "[data-chat-bubble=simple]:has(.chat-md) .chat-md{width:100%!important;max-width:100%!important;box-sizing:border-box!important}",
    ".chat-md{font-size:15px;line-height:1.65;overflow-wrap:anywhere;word-break:break-word}",
    ".chat-md p{margin:.65em 0}",
    ".chat-md>:first-child{margin-top:0!important}",
    ".chat-md>:last-child{margin-bottom:0!important}",
    ".chat-md :is(h1,h2,h3,h4,.md-heading){margin:.95em 0 .42em;line-height:1.3;font-weight:650;letter-spacing:-.01em}",
    ".chat-md h1{font-size:20px}.chat-md h2{font-size:17.5px}.chat-md h3{font-size:15.5px}.chat-md h4{font-size:15px}",
    ".chat-md :is(ul,ol){margin:.5em 0;padding-inline-start:1.25em}",
    ".chat-md li{margin:.22em 0;padding-inline-start:.12em}",
    ".chat-md li>p{margin:.2em 0}",
    ".chat-md blockquote{margin:.7em 0;padding:.45em .8em;border-inline-start:2.5px solid color-mix(in srgb,var(--color-accent) 55%,transparent);border-radius:0 10px 10px 0;background:color-mix(in srgb,var(--color-ink) 4%,transparent)}",
    ".chat-md hr{margin:1.05em 0;border:0;border-top:1px solid color-mix(in srgb,var(--color-ink) 13%,transparent)}",
    ".chat-md a{overflow-wrap:anywhere;word-break:break-word}",
    ".chat-md :not(pre)>code{font-size:.88em;padding:.12em .36em;border-radius:6px;background:color-mix(in srgb,var(--color-ink) 9%,transparent);overflow-wrap:anywhere;word-break:break-word}",
    ".chat-md img,.chat-md video{max-width:100%!important;height:auto}",
    ".chat-md pre{margin:.55em 0;max-width:100%;overflow-x:auto;-webkit-overflow-scrolling:touch;overscroll-behavior-x:contain;border-radius:12px;font-size:12.75px;line-height:1.5;tab-size:2}",
    ".chat-md pre code{font-size:12.75px;line-height:1.5;background:none;padding:0}",
    ".chat-md .shiki{font-size:12.75px;line-height:1.5;max-width:100%}",
    ".chat-md .shiki code{font-size:12.75px}",
    "[data-look=code-block]{max-width:100%!important;border-radius:12px!important;overflow:hidden}",
    "[data-look=code-block]:has(>[data-code-plate]){padding-top:32px}",
    // The code plate used to sit on backdrop-filter:blur(8px). A blur layer
    // above scrolling content forces the compositor to re-blur its backdrop on
    // every frame of a chat scroll; at 94% opacity the plate looks the same
    // without one composited surface per code block.
    "[data-look=code-block]>[data-code-plate]{position:absolute;top:4px;right:4px;display:flex;gap:2px;padding:2px;border-radius:999px;background:color-mix(in srgb,var(--color-app) 94%,transparent);outline:1px solid color-mix(in srgb,var(--color-ink) 10%,transparent);z-index:2;opacity:1}",
    "[data-code-plate] svg{width:15px;height:15px}",
    ".chat-table{display:block;max-width:100%;overflow-x:auto;-webkit-overflow-scrolling:touch}",
    ".chat-table[hidden]{display:none!important}",
    ".chat-table [data-table-card]{max-width:100%;min-width:0}",
    ".chat-table [role=region]{max-width:100%;overflow-x:auto!important;-webkit-overflow-scrolling:touch;overscroll-behavior-x:contain}",
    ".chat-table table{font-size:13px!important;min-width:max-content;border-collapse:separate;border-spacing:0}",
    ".chat-table :is(th,td){padding:8px 12px!important;min-width:88px;max-width:240px;vertical-align:top;border-color:color-mix(in srgb,var(--color-ink) 10%,transparent)!important}",
    ".chat-table th{white-space:nowrap;font-weight:600}",
    ".chat-table td{white-space:normal}",
    ".chat-table tbody tr:nth-child(even){background:color-mix(in srgb,var(--color-ink) 2.5%,transparent)}",
    // Display math: fluid size on every phone, smooth horizontal scroll when
    // an equation is wider than the bubble, and a clear affordance that the
    // block taps open into the zoomable lightbox.
    ".katex-display{margin:.6em 0;max-width:100%;overflow-x:auto;overflow-y:hidden;-webkit-overflow-scrolling:touch;overscroll-behavior-x:contain;padding:8px 2px;font-size:clamp(13px,3.6vw,15.5px);cursor:zoom-in;scrollbar-width:none}",
    ".katex-display::-webkit-scrollbar{display:none}",
    ".katex-display>.katex{font-size:1em}",
    ".katex{font-size:1em}",
    // The action tray must never squeeze the bubble: it floats below the
    // message row instead of sitting inside the bubble's flex line.
    "[data-look=message-bot]>div:has(>[data-chat-bubble]){position:relative!important}",
    "[data-look=message-bot]>div:has(>[data-chat-bubble])>:not([data-chat-bubble]){position:static!important;margin-top:2px!important;width:100%!important;display:flex;justify-content:flex-end!important}",
    "}",
  ].join("");

  // Milestone 9: ColorOS split-screen / floating-window / short-pane rules.
  // Keys off the data attributes MainActivity exports with every resize.
  var MOBILE_WINDOW_CSS = [
    "[data-omb-short='true'] #root{--omb-header-h:44px}",
    "[data-omb-short='true'] [data-look=composer],[data-omb-compact='narrow'] [data-look=composer]{padding-top:4px!important;padding-bottom:4px!important}",
    "[data-omb-short='true'] [data-look=composer] textarea{min-height:34px!important;max-height:90px!important}",
    "[data-omb-short='true'] header,[data-omb-compact='narrow'] header{min-height:42px!important}",
    "[data-omb-short='true'] .chat-md{font-size:14.5px;line-height:1.55}",
    "[data-omb-compact='narrow'] .chat-column{padding-inline:2px!important}",
    "[data-omb-compact='narrow'] [data-chat-bubble=simple]:has(.chat-md),[data-omb-compact='narrow'] [data-reply-bubble]{width:97vw!important;max-width:97vw!important;min-width:min(320px,97vw)!important}",
    // M10: the onboarding welcome (Meet) screen must not clip in narrow
    // split-screen panes. Real DOM: [data-welcome=meet] > div.relative
    // (desktop-tuned absolute offsets, min-h-[600px]) > #welcome-title,
    // span[data-avatar], [data-demo-composer], buttons[data-sign-in]…
    // The demo composer's typed line is whitespace-nowrap and the connect
    // buttons have a fixed 288px width — both overflow a ~275px pane.
    // Narrow+short re-flows the desktop absolute layout into one centered
    // column; narrow alone just gets the horizontal wrap guards.
    "[data-omb-short='true'] [data-welcome]:has(#welcome-title)>div.relative{min-height:0!important;height:100%!important;display:flex!important;flex-direction:column!important;align-items:stretch!important;justify-content:safe center!important;gap:10px!important;padding:10px 16px!important;box-sizing:border-box!important;text-align:center!important;overflow-y:auto!important;-webkit-overflow-scrolling:touch}",
    "[data-omb-short='true'] [data-welcome]:has(#welcome-title)>div.relative>*{position:static!important;transform:none!important;translate:none!important;margin-inline:auto!important;max-width:100%!important;box-sizing:border-box!important}",
    "[data-omb-short='true'] [data-welcome] span[data-avatar]{justify-content:center!important}",
    "[data-omb-short='true'] [data-welcome] [data-first-ais],[data-omb-compact='narrow'] [data-welcome] [data-first-ais]{width:100%!important;max-width:100%!important;box-sizing:border-box!important}",
    "[data-omb-short='true'] [data-welcome] [data-demo-composer],[data-omb-compact='narrow'] [data-welcome] [data-demo-composer]{width:100%!important;max-width:100%!important;box-sizing:border-box!important}",
    "[data-omb-short='true'] [data-welcome] [data-demo-composer] div,[data-omb-compact='narrow'] [data-welcome] [data-demo-composer] div{white-space:normal!important;overflow-wrap:anywhere;word-break:break-word;max-width:100%!important;box-sizing:border-box!important}",
    "[data-omb-short='true'] [data-welcome] button,[data-omb-compact='narrow'] [data-welcome] button{max-width:100%!important;box-sizing:border-box!important;overflow-wrap:anywhere}",
    // Modals / sheets / the Control Center's page dialogs must stay inside a
    // short split pane and scroll instead of clipping.
    "[data-omb-short='true'] [role=dialog][aria-modal=true],[data-omb-compact='narrow'] [role=dialog][aria-modal=true]{max-height:92dvh!important;overflow-y:auto!important;-webkit-overflow-scrolling:touch}",
    "[data-omb-short='true'] [data-radix-popper-content-wrapper]{max-height:80dvh!important;overflow-y:auto!important}",
  ].join("");

  // Milestone 9: the tap-to-expand lightbox (formulas, wide tables, code).
  var OMB_LIGHTBOX_CSS = [
    "#omb-lightbox{position:fixed;inset:0;z-index:2147483000;display:none;background:color-mix(in srgb,#000 88%,transparent);-webkit-backdrop-filter:blur(10px);backdrop-filter:blur(10px);touch-action:none}",
    "#omb-lightbox.omb-open{display:block;animation:omb-lb-fade-in var(--omb-motion-page) var(--omb-motion-ease) both}",
    "#omb-lightbox.omb-closing{display:block;animation:omb-lb-fade-out var(--omb-motion-fast) linear both;pointer-events:none}",
    "@keyframes omb-lb-fade-in{from{opacity:0}to{opacity:1}}",
    "@keyframes omb-lb-fade-out{from{opacity:1}to{opacity:0}}",
    "#omb-lightbox.omb-open .omb-lb-stage{animation:omb-overlay-in var(--omb-motion-page) var(--omb-motion-ease) both}",
    "#omb-lightbox[data-omb-widget-fs='1']{background:var(--color-app);-webkit-backdrop-filter:none;backdrop-filter:none}",
    "#omb-lightbox[data-omb-widget-fs='1'] .omb-lb-stage{background:var(--color-app)}",
    "#omb-lightbox[data-omb-widget-fs='1'] .omb-lb-bar{background:linear-gradient(to bottom,color-mix(in srgb,var(--color-app) 92%,transparent),transparent);color:var(--color-ink)}",
    "#omb-lightbox[data-omb-widget-fs='1'] .omb-lb-close{background:color-mix(in srgb,var(--color-ink) 8%,transparent);color:var(--color-ink);outline:0}",
    "#omb-lightbox[data-omb-widget-fs='1'] .omb-lb-hint{display:none}",
    "#omb-lightbox .omb-lb-stage{position:absolute;inset:0;z-index:1;overflow:hidden}",
    "#omb-lightbox .omb-lb-content{position:absolute;left:50%;top:50%;transform-origin:0 0;will-change:transform;max-width:none!important}",
    "#omb-lightbox .omb-lb-content .katex-display{overflow:visible!important;cursor:default}",
    "#omb-lightbox .omb-lb-content>*,#omb-lightbox .omb-lb-content table{max-width:none!important}",
    "#omb-lightbox .omb-lb-content pre{overflow:visible!important;max-height:none!important}",
    "#omb-lightbox .omb-lb-bar{position:absolute;top:0;left:0;right:0;z-index:3;display:flex;align-items:center;gap:8px;padding:calc(env(safe-area-inset-top,0px) + 8px) 14px 8px;background:linear-gradient(to bottom,rgba(0,0,0,.72),rgba(0,0,0,0));color:#f2f2f6;font:500 13px/1.3 system-ui,sans-serif}",
    "#omb-lightbox .omb-lb-bar .omb-lb-caption{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;opacity:.85}",
    "#omb-lightbox .omb-lb-close{width:38px;height:38px;border:0;border-radius:999px;background:rgba(255,255,255,.14);color:#fff;display:flex;align-items:center;justify-content:center;cursor:pointer;outline:1px solid rgba(255,255,255,.18)}",
    "#omb-lightbox .omb-lb-close:active{opacity:.7}",
    "#omb-lightbox .omb-lb-close svg{width:19px;height:19px}",
    "#omb-lightbox .omb-lb-hint{position:absolute;left:0;right:0;bottom:calc(env(safe-area-inset-bottom,0px) + 12px);z-index:3;text-align:center;color:rgba(255,255,255,.55);font:400 11.5px/1 system-ui,sans-serif;pointer-events:none}",
  ].join("");


  function injectStyle(id, css) {
    try {
      if (!css) return;
      if (document.getElementById(id)) return;
      var style = document.createElement("style");
      style.id = id;
      style.textContent = css;
      (document.head || document.documentElement).appendChild(style);
    } catch (e) {
    }
  }

  function installMobileCss() {
    injectStyle("omb-mobile-css", MOBILE_CSS + MOBILE_MARKDOWN_CSS + MOBILE_WINDOW_CSS);
    injectStyle("omb-lightbox-css", OMB_LIGHTBOX_CSS);
    injectStyle("omb-iui-css", IUI_HOST_CSS);
    injectStyle("omb-perf-css", OMB_PERF_CSS);
    if (OMB_PERF.reducedMotion) injectStyle("omb-perf-reduced-css", OMB_PERF_REDUCED_CSS);
  }

  // =====================================================================
  // Milestone 9: window size for split-screen / floating windows
  // =====================================================================

  window.__ombSetInsets = function (value) {
    var v = value || {};
    var root = document.documentElement;
    if (!root) return;
    function px(name) {
      var n = Number(v[name]);
      return (isFinite(n) && n >= 0 ? n : 0) + "px";
    }
    root.style.setProperty("--omb-safe-top", px("top"));
    root.style.setProperty("--omb-safe-bottom", px("bottom"));
    root.style.setProperty("--omb-safe-left", px("left"));
    root.style.setProperty("--omb-safe-right", px("right"));
    root.style.setProperty("--omb-ime-bottom", px("ime"));
    // Live window size (CSS dp) from the native side — the truth under ColorOS
    // split-screen, floating windows and desktop mode, where window.innerWidth
    // lies about the visible pane on some launches.
    if (v.winW !== undefined) root.style.setProperty("--omb-win-w", Number(v.winW) + "px");
    if (v.winH !== undefined) root.style.setProperty("--omb-win-h", Number(v.winH) + "px");
    root.setAttribute("data-omb-insets", JSON.stringify({
      top: px("top"), bottom: px("bottom"), ime: px("ime"),
    }));
    applyWindowMode(v);
    window.__ombInsets = v;
    installMobileCss();
  };

  /** data-omb-multiwindow / compact / short flags from the reported window size. */
  function applyWindowMode(v) {
    try {
      var root = document.documentElement;
      var winW = Number(v && v.winW);
      var winH = Number(v && v.winH);
      if (!(winW > 0)) winW = window.innerWidth;
      if (!(winH > 0)) winH = window.innerHeight;
      if (!(winW > 0) || !(winH > 0)) return;
      root.style.setProperty("--omb-win-w", winW + "px");
      root.style.setProperty("--omb-win-h", winH + "px");
      var multi = Boolean(v && v.mw);
      if (v && v.winW === undefined) multi = multi || winW < 690;
      if (multi) root.setAttribute("data-omb-multiwindow", "true");
      else root.removeAttribute("data-omb-multiwindow");
      if (winW < 350) root.setAttribute("data-omb-compact", "narrow");
      else root.removeAttribute("data-omb-compact");
      if (winH < 480) root.setAttribute("data-omb-short", "true");
      else root.removeAttribute("data-omb-short");
    } catch (e) {
    }
  }

  // A resize-side fallback: split-screen resizes that arrive before the native
  // push (and WebViews where the activity callback races the renderer) still
  // get the flags via rAF-debounced innerWidth sampling.
  var windowSamplePending = 0;
  function sampleWindowMode() {
    if (windowSamplePending) return;
    windowSamplePending = window.setTimeout(function () {
      windowSamplePending = 0;
      applyWindowMode(null);
    }, 120);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", installMobileCss, { once: true });
  }
  installMobileCss();

  // =====================================================================
  // Milestone 9: Tap-to-Expand Formula / Table / Code Lightbox
  // =====================================================================
  // Tapping a display formula, a wide table or a <pre> code block opens a
  // fullscreen in-page lightbox with pinch zoom (1x..2.5x) and horizontal
  // panning. role=dialog + aria-modal means the app's own Back handling (and
  // therefore Android Back) closes it first, before any page layer.

  var OMB_LIGHTBOX_ZOOM_MAX = 2.5;
  var OMB_LIGHTBOX_ZOOM_MIN = 1.0;

  function lightbox() {
    if (document.getElementById("omb-lightbox")) return document.getElementById("omb-lightbox");
    var host = document.createElement("div");
    host.id = "omb-lightbox";
    host.setAttribute("role", "dialog");
    host.setAttribute("aria-modal", "true");
    host.setAttribute("aria-label", "Expanded preview");
    host.innerHTML =
      '<div class="omb-lb-bar">' +
      '<div class="omb-lb-caption"></div>' +
      '<button type="button" class="omb-lb-close" aria-label="Close" title="Close">' +
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>' +
      "</button></div>" +
      '<div class="omb-lb-stage"><div class="omb-lb-content"></div></div>' +
      '<div class="omb-lb-hint">Pinch to zoom · drag to pan</div>';
    document.body ? document.body.appendChild(host) : document.documentElement.appendChild(host);
    wireLightbox(host);
    return host;
  }

  function wireLightbox(host) {
    if (host.__ombWired) return;
    host.__ombWired = true;
    var content = host.querySelector(".omb-lb-content");
    var stage = host.querySelector(".omb-lb-stage");
    var scale = 1;
    var panX = 0;
    var panY = 0;
    var pinchStart = 0;
    var pinchScale = 1;
    var lastX = 0;
    var lastY = 0;
    var dragging = false;

    function apply() {
      content.style.transform =
        "translate(" + panX + "px," + panY + "px) scale(" + scale + ")";
    }

    function close() {
      if (host.classList.contains("omb-closing")) return;
      host.classList.remove("omb-open");
      host.classList.add("omb-closing");
      host.style.pointerEvents = "none";
      setTimeout(function () { host.classList.remove("omb-closing"); }, 190);
      // Milestone 13: a fullscreen widget lives in the stage; restore it to
      // its chat bubble before the stage is cleared.
      try {
        if (typeof host.__ombRestore === "function") {
          var restore = host.__ombRestore;
          host.__ombRestore = null;
          restore();
        }
      } catch (e) {
      }
      content.innerHTML = "";
    }

    host.closeOmbLightbox = close;

    host.addEventListener("keydown", function (event) {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        close();
      }
    });

    host.querySelector(".omb-lb-close").addEventListener("click", function (event) {
      event.preventDefault();
      close();
    });

    stage.addEventListener("touchstart", function (event) {
      if (event.touches.length === 2) {
        var dx = event.touches[0].clientX - event.touches[1].clientX;
        var dy = event.touches[0].clientY - event.touches[1].clientY;
        pinchStart = Math.hypot(dx, dy) || 1;
        pinchScale = scale;
      } else {
        dragging = true;
        lastX = event.touches[0].clientX;
        lastY = event.touches[0].clientY;
      }
    }, { passive: true });

    stage.addEventListener("touchmove", function (event) {
      event.preventDefault();
      if (event.touches.length === 2) {
        var dx = event.touches[0].clientX - event.touches[1].clientX;
        var dy = event.touches[0].clientY - event.touches[1].clientY;
        scale = Math.min(OMB_LIGHTBOX_ZOOM_MAX, Math.max(OMB_LIGHTBOX_ZOOM_MIN, pinchScale * (Math.hypot(dx, dy) / pinchStart)));
      } else if (dragging) {
        panX += event.touches[0].clientX - lastX;
        panY += event.touches[0].clientY - lastY;
        lastX = event.touches[0].clientX;
        lastY = event.touches[0].clientY;
      }
      apply();
    }, { passive: false });

    stage.addEventListener("touchend", function () {
      dragging = false;
      if (scale <= OMB_LIGHTBOX_ZOOM_MIN + 0.01) {
        scale = OMB_LIGHTBOX_ZOOM_MIN;
        panX = 0;
        panY = 0;
        apply();
      }
    }, { passive: true });

    // Mouse support (emulator verification): drag pans, wheel zooms.
    stage.addEventListener("mousemove", function (event) {
      if (!dragging) return;
      panX += event.clientX - lastX;
      panY += event.clientY - lastY;
      lastX = event.clientX;
      lastY = event.clientY;
      apply();
    });
    stage.addEventListener("mouseup", function () { dragging = false; });
    stage.addEventListener("wheel", function (event) {
      event.preventDefault();
      scale = Math.min(OMB_LIGHTBOX_ZOOM_MAX, Math.max(OMB_LIGHTBOX_ZOOM_MIN, scale - event.deltaY * 0.0022));
      apply();
    }, { passive: false });
  }

  function openLightboxFrom(element, caption) {
    var host = lightbox();
    var content = host.querySelector(".omb-lb-content");
    var stage = host.querySelector(".omb-lb-stage");
    content.innerHTML = "";
    var clone = element.cloneNode(true);
    clone.removeAttribute("data-omb-lightboxed");
    content.appendChild(clone);
    host.querySelector(".omb-lb-caption").textContent = caption || "";
    // Center: scale to fit, then translate so the content sits mid-screen.
    content.style.left = "0";
    content.style.top = "0";
    content.style.transform = "none";
    host.classList.add("omb-open");
    host.style.pointerEvents = "auto";
    var view = host.querySelector(".omb-lb-stage");
    var cw = Math.max(element.scrollWidth || 0, clone.getBoundingClientRect().width || 1);
    var ch = Math.max(element.scrollHeight || 0, clone.getBoundingClientRect().height || 1);
    var fit = Math.min(1.6, Math.min((view.clientWidth - 24) / cw, (view.clientHeight - 90) / ch));
    if (!(fit > 0.2)) fit = 1;
    host.__ombScale = fit;
    content.style.transformOrigin = "0 0";
    content.style.transform = "translate(" + ((view.clientWidth - cw * fit) / 2) + "px," + ((view.clientHeight - ch * fit) / 2 + 24) + "px) scale(" + fit + ")";
    // Wheel/pan state resets each open.
    host.__ombResetPan = function () {};
  }

  var lightboxBound = false;
  function installLightboxTaps() {
    if (lightboxBound) return;
    lightboxBound = true;
    document.addEventListener("click", function (event) {
      try {
        if (!event.isTrusted && !window.__ombTestMode) return;
        if (document.getElementById("omb-lightbox") &&
            document.getElementById("omb-lightbox").classList.contains("omb-open")) return;
        var target = event.target;
        if (!target || target.closest("#omb-lightbox")) return;
        // Display formula.
        var mathBlock = target.closest ? target.closest(".katex-display") : null;
        if (mathBlock && mathBlock.scrollWidth > mathBlock.clientWidth + 8) {
          openLightboxFrom(mathBlock, "Formula");
          return;
        }
        // Wide table.
        var table = target.closest ? target.closest("table") : null;
        if (table) {
          var region = table.closest("[role=region],.chat-table,[data-table-card]") || table;
          if (region.scrollWidth > region.clientWidth + 8) {
            openLightboxFrom(table, "Table");
            return;
          }
        }
        // Code block.
        var pre = target.closest ? target.closest("pre") : null;
        if (pre && pre.scrollWidth > pre.clientWidth + 8) {
          openLightboxFrom(pre, "Code");
        }
      } catch (e) {
      }
    }, true);
  }

  /** Test hook: open the lightbox programmatically for verification screenshots. */
  window.__ombOpenLightboxFor = function (selector) {
    try {
      window.__ombTestMode = true;
      var element = document.querySelector(selector);
      if (!element) return false;
      openLightboxFrom(element, selector);
      return true;
    } catch (e) {
      return false;
    }
  };

  window.__ombLightboxOpen = function () {
    var host = document.getElementById("omb-lightbox");
    return Boolean(host && host.classList.contains("omb-open"));
  };

  // =====================================================================
  // Milestone 13: ChatGPT-style Intelligence UI (interactive widgets)
  // =====================================================================
  // Code blocks tagged `intelligence-ui` (or carrying a widget JSON payload)
  // upgrade in place into a frosted-glass widget card: header chrome, a
  // sandboxed iframe (allow-scripts allow-forms, zero external URLs) and a
  // two-way bridge exposing window.ombWidget AND window.openai inside every
  // widget. React's code-block node is never removed or mutated beyond an
  // added attribute; its <pre> is hidden via CSS and the widget lives in an
  // appended .omb-iui-host that the scanner re-attaches if React drops it.

  var IUI_HOST_CSS = [
    "[data-look=code-block][data-omb-widget-active]{position:relative;background:transparent!important;border:0!important;box-shadow:none!important;border-radius:0!important;padding:0!important;margin:2px 0}",
    "[data-look=code-block][data-omb-widget-active]:has(>[data-code-plate]){padding-top:0!important}",
    "[data-look=code-block][data-omb-widget-active]>pre,[data-look=code-block][data-omb-widget-active]>[data-code-plate]{display:none!important}",
    "[data-look=code-block][data-omb-widget-active][data-omb-code='1']{background:color-mix(in srgb,var(--color-ink) 5%,var(--color-app))!important;padding:8px!important}",
    "[data-look=code-block][data-omb-widget-active][data-omb-code='1']>pre{display:block!important;max-height:280px!important;overflow:auto!important}",
    ".omb-iui-host{position:relative;display:flex;flex-direction:column;border-radius:0;overflow:visible;contain:none;background:transparent;border:0}",
    ".omb-iui-shimmer{display:none}",
    ".omb-iui-body{order:1}",
    ".omb-iui-head{order:2;display:flex;align-items:center;justify-content:flex-end;gap:2px;padding:1px 2px 0;opacity:.32;transition:opacity .15s}",
    ".omb-iui-host:hover .omb-iui-head,.omb-iui-host:focus-within .omb-iui-head{opacity:.85}",
    ".omb-iui-icon{display:none}",
    ".omb-iui-title{display:none}",
    ".omb-iui-icon svg{width:16px;height:16px}",
    ".omb-iui-title{flex:1;min-width:0;font:600 13px/1.25 system-ui,sans-serif;color:var(--color-ink);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}",
    ".omb-iui-chip{display:none}",
    ".omb-iui-actions{display:flex;gap:2px;flex:none}",
    ".omb-iui-actions button{display:flex;align-items:center;justify-content:center;width:26px;height:26px;border:0;border-radius:7px;background:color-mix(in srgb,var(--color-app) 72%,transparent);color:var(--color-ink-secondary);cursor:pointer;padding:0}",
    ".omb-iui-actions button:hover{background:color-mix(in srgb,var(--color-ink) 8%,transparent);color:var(--color-ink)}",
    ".omb-iui-actions button[data-on='1']{background:color-mix(in srgb,var(--color-accent) 18%,transparent);color:var(--color-accent)}",
    ".omb-iui-actions svg{width:15px;height:15px}",
    ".omb-iui-body{position:relative}",
    ".omb-iui-frame{display:block;width:100%;border:0;background:transparent;height:220px}",
    ".omb-iui-host.omb-iui-full{position:absolute;left:10px;right:10px;top:calc(env(safe-area-inset-top,0px) + 48px);bottom:calc(env(safe-area-inset-bottom,0px) + 12px);height:auto;border-radius:18px;display:flex;flex-direction:column;background:var(--color-app);box-shadow:0 22px 70px rgba(0,0,0,.38);overflow:hidden}",
    ".omb-iui-host.omb-iui-full .omb-iui-body{flex:1 1 auto;min-height:0}",
    ".omb-iui-host.omb-iui-full .omb-iui-frame{height:100%!important}",
    ".omb-iui-load{padding:18px 14px;font:400 12.5px/1.5 system-ui,sans-serif;color:var(--color-ink-secondary);display:flex;align-items:center;gap:8px}",
    ".omb-iui-spin{width:14px;height:14px;border:2px solid color-mix(in srgb,var(--color-ink) 20%,transparent);border-top-color:var(--color-accent);border-radius:999px;animation:omb-iui-spin .8s linear infinite}",
    "@keyframes omb-iui-spin{to{transform:rotate(360deg)}}",
    ".omb-iui-err{padding:12px 14px;font:400 12.5px/1.5 system-ui,sans-serif;color:var(--color-danger)}",
    "[data-look=code-block][data-omb-iui-pending]>pre,[data-look=code-block][data-omb-iui-pending]>[data-code-plate]{display:none!important}",
    ".omb-iui-skeleton{position:relative;display:flex;flex-direction:column;gap:10px;padding:14px;border-radius:14px;overflow:hidden;background:color-mix(in srgb,var(--color-ink) 5%,var(--color-app));transition:height .18s ease}",
    ".omb-iui-skeleton::after{content:'';position:absolute;inset:0;background:linear-gradient(100deg,transparent 32%,color-mix(in srgb,var(--color-ink) 7%,transparent) 50%,transparent 68%);animation:omb-iui-shimmer 1.5s ease-in-out infinite}",
    "@keyframes omb-iui-shimmer{from{transform:translateX(-110%)}to{transform:translateX(110%)}}",
    ".omb-iui-sk-bar{height:10px;width:36%;border-radius:6px;background:color-mix(in srgb,var(--color-ink) 12%,transparent)}",
    ".omb-iui-sk-row{height:34px;border-radius:10px;background:color-mix(in srgb,var(--color-ink) 7%,transparent)}",
    ".omb-iui-sk-row.short{width:60%}",
    ".omb-iui-body{transition:height .2s ease,min-height .2s ease}",
  ].join("");

  var IUI_SVG_ICON =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9z"/>' +
    '<path d="M18.5 15.5l.8 2.2 2.2.8-2.2.8-.8 2.2-.8-2.2-2.2-.8 2.2-.8z"/></svg>';
  var IUI_SVG_CODE =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="m8 6-6 6 6 6"/><path d="m16 6 6 6-6 6"/></svg>';
  var IUI_SVG_RESET =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/></svg>';
  var IUI_SVG_EXPAND =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="M15 3h6v6"/><path d="M9 21H3v-6"/><path d="M21 3l-7 7"/><path d="M3 21l7-7"/></svg>';

  var IUI_KIND_ALIASES = {
    formula: "math-explorer", "de-moivre": "math-explorer",
    stats: "dashboard", kpi: "dashboard", overview: "dashboard",
    checklist: "tasks", todo: "tasks", todos: "tasks",
    config: "form", settings: "form", inputs: "form",
    flowchart: "diagram", flow: "diagram", architecture: "diagram",
    carousel: "gallery", images: "gallery", slider: "gallery",
    faq: "accordion", reveal: "accordion",
    buttons: "actions", action: "actions",
    forecast: "weather",
    fin: "finance", portfolio: "finance", assets: "finance",
    matches: "sports", games: "sports",
    products: "shopping", shop: "shopping",
    places: "restaurant",
    doc: "writing", draft: "writing", editor: "writing",
    snippet: "code", source: "code"
  };
  var IUI_LANG_RE = /language-(?:intelligence-ui|widget|interactive-ui|ui-widget)\b/;
  var IUI_DATA_KEYS = ["sliders", "readouts", "plot", "series", "questions", "options", "cards", "filters", "points"];
  // The key vocabulary each preset may carry (any one is enough to accept it).
  var IUI_KIND_KEYS = {
    "math-explorer": ["sliders", "readouts", "plot"],
    "calculator": ["sliders", "readouts", "breakdown"],
    "chart": ["series", "labels", "type", "variant"],
    "quiz": ["questions"],
    "cards": ["cards"],
    "comparison": ["columns", "rows", "cards", "filters"],
    "table": ["columns", "rows"],
    "dashboard": ["metrics", "headline"],
    "tasks": ["items"],
    "form": ["fields"],
    "diagram": ["nodes", "edges"],
    "gallery": ["items", "images"],
    "map": ["markers", "points"],
    "accordion": ["sections", "items"],
    "actions": ["actions", "buttons"],
    "weather": ["temp", "hours", "days", "condition", "location"],
    "finance": ["total", "items", "rows"],
    "sports": ["matches", "games"],
    "shopping": ["products", "items"],
    "restaurant": ["restaurants", "places"],
    "writing": ["body", "text"],
    "code": ["code"],
    "html": ["html"]
  };
  var IUI_INSTANCES = new WeakMap();
  // iframe WindowProxy -> instance. Widgets post resize/state messages at
  // animation frequency; resolving the sender used to scan every widget host.
  var IUI_INSTANCES_BY_WINDOW = typeof WeakMap === "function" ? new WeakMap() : null;

  function iuiHash(text) {
    var h = 5381;
    var s = String(text || "");
    for (var i = 0; i < s.length; i += 1) h = ((h << 5) + h + s.charCodeAt(i)) | 0;
    return (h >>> 0).toString(36);
  }

  /** Normalizes raw code-block text into a widget spec, or null when not ours. */
  function iuiNormalize(raw) {
    var text = String(raw || "").trim();
    if (!text) return null;
    text = text.replace(/^<!--\s*intelligence-ui\s*-->\s*/i, "").trim();
    if (!text) return null;
    var obj = null;
    try {
      obj = JSON.parse(text);
    } catch (e) {
      obj = null;
    }
    if (!obj || typeof obj !== "object" || Array.isArray(obj)) return null;
    if (obj.widget && typeof obj.widget === "object" && !Array.isArray(obj.widget)) obj = obj.widget;
    if (obj.type && obj.type !== "intelligence-ui") return null;
    var kind = String(obj.kind || "").trim();
    if (IUI_KIND_ALIASES[kind]) kind = IUI_KIND_ALIASES[kind];
    if (kind) {
      if (kind === "html") {
        if (!obj.html || typeof obj.html !== "string") return null;
        obj.kind = "html";
        return obj;
      }
      var body = obj.spec && typeof obj.spec === "object" && !Array.isArray(obj.spec) ? obj.spec : obj;
      var keys = IUI_KIND_KEYS[kind] || IUI_DATA_KEYS;
      var has = false;
      for (var i = 0; i < keys.length; i += 1) {
        if (body[keys[i]] != null) { has = true; break; }
      }
      if (!has) return null;
      var merged = {};
      for (var key in body) merged[key] = body[key];
      merged.kind = kind;
      if (obj.title && !merged.title) merged.title = obj.title;
      if (obj.widgetId) merged.widgetId = obj.widgetId;
      return merged;
    }
    // Reference form: {"widgetId":"..."} resolved through the bridge.
    if (obj.widgetId && /^[A-Za-z0-9_-]{1,80}$/.test(String(obj.widgetId))) return obj;
    return null;
  }

  /**
   * Self-contained SVG/HTML animations are a common model answer. Rather than
   * leaving a wall of <svg> code, render them live in a widget; the Code
   * button keeps the source one tap away. Only clearly standalone documents
   * qualify (no external scripts/styles), everything else stays a code block.
   */
  function iuiAutoHtml(raw) {
    var t = String(raw || "").trim();
    if (!t) return null;
    var isSvg = /^<svg[\s>]/i.test(t) && /<\/svg>\s*$/i.test(t);
    var isHtmlDoc = /^<!doctype html/i.test(t) && /<\/html>\s*$/i.test(t);
    if (!isSvg && !isHtmlDoc) return null;
    if (/<script[^>]+src=/i.test(t) || /<link[^>]+href=["']https?:/i.test(t)) return null;
    return { kind: "html", title: isSvg ? "SVG 预览" : "HTML 预览", html: t, autoHtml: true };
  }

  /** Raw html kind: strip remote scripts/styles so widgets stay offline. */
  function iuiSanitizeHtml(html) {
    return String(html || "")
      .replace(/<script[^>]*\ssrc\s*=\s*["']?[^>]*>/gi, "<!-- external script removed -->")
      .replace(/<link[^>]*\shref\s*=\s*["']https?:[^>]*>/gi, "<!-- external stylesheet removed -->");
  }

  function iuiEscapeHtml(text) {
    return String(text)
      .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  /** Live theme for widgets: resolved --omb-* vars + fixed chart palette. */
  var iuiTheme = { dark: true, vars: {} };
  var iuiThemeSig = "";
  var iuiThemeForce = true;
  var iuiThemeCheckedAt = 0;
  function iuiThemePayload() {
    var cs = getComputedStyle(document.documentElement);
    function pick(names, fallback) {
      for (var i = 0; i < names.length; i += 1) {
        var v = cs.getPropertyValue(names[i]).trim();
        if (v) return v;
      }
      return fallback;
    }
    var scheme = (cs.getPropertyValue("--code-color-scheme") || "").toLowerCase();
    var dark = scheme.indexOf("light") < 0;
    // --color-ink is the TEXT color: bright ink means a dark surface theme.
    var ink = cs.getPropertyValue("--color-ink").trim() || "";
    if (/^#[0-9a-fA-F]{6}$/.test(ink)) {
      var lum = 0.299 * parseInt(ink.slice(1, 3), 16) +
        0.587 * parseInt(ink.slice(3, 5), 16) +
        0.114 * parseInt(ink.slice(5, 7), 16);
      dark = lum > 127;
    }
    var chart = dark
      ? ["#7c9dff", "#f2a6c0", "#7ee0c3", "#ffd479", "#b58cff", "#6fd6ff"]
      : ["#3b5bdb", "#d6336c", "#0ca678", "#e8a004", "#7048e8", "#1c7ed6"];
    var vars = {
      "--omb-bg": pick(["--omb-bg", "--color-app"], dark ? "#141414" : "#f7f7f8"),
      "--omb-surface": pick(["--omb-surface", "--color-panel"], dark ? "#1d1d20" : "#ffffff"),
      "--omb-card": pick(["--omb-card", "--color-card", "--color-panel"], dark ? "#232327" : "#ffffff"),
      "--omb-ink": pick(["--omb-ink", "--color-ink"], dark ? "#f2f2f6" : "#1a1a1e"),
      "--omb-muted": pick(["--omb-muted", "--color-ink-secondary"], dark ? "#9a9aa6" : "#5f5f6b"),
      "--omb-accent": pick(["--omb-accent", "--color-accent"], dark ? "#7c9dff" : "#3b5bdb"),
      "--omb-border": pick(["--omb-border", "--color-hairline"], dark ? "rgba(255,255,255,.12)" : "rgba(0,0,0,.10)"),
    };
    for (var c = 0; c < 6; c += 1) vars["--omb-chart-" + (c + 1)] = chart[c];
    return { dark: dark, vars: vars };
  }

  function iuiRefreshTheme() {
    // Re-reading every CSS variable costs a style flush; it is only needed
    // when a theme switch is suspected (forced by refreshBackState on a
    // data-theme/class change) or once a second as a fallback. A widget-heavy
    // reply used to pay for it on every debounced mutation.
    var now = Date.now();
    if (!iuiThemeForce && now - iuiThemeCheckedAt < 1000) return;
    iuiThemeCheckedAt = now;
    iuiThemeForce = false;
    var next = iuiThemePayload();
    var sig = JSON.stringify(next);
    if (sig === iuiThemeSig) return;
    iuiThemeSig = sig;
    iuiTheme = next;
    iuiEachInstance(function (inst) {
      if (inst.mounted) iuiPost(inst, { type: "omb-widget-theme", theme: next });
    });
  }

  function iuiPost(inst, message) {
    try {
      inst.frame.contentWindow.postMessage(message, "*");
    } catch (e) {
    }
  }

  function iuiEachInstance(fn) {
    var hosts = document.querySelectorAll(".omb-iui-host");
    for (var i = 0; i < hosts.length; i += 1) {
      var block = hosts[i].closest('[data-look="code-block"]');
      var inst = block && IUI_INSTANCES.get(block);
      if (inst) fn(inst);
    }
  }

  // -------------------------------------------------- offscreen widget pause
  // A mounted widget iframe keeps its CSS animations (loading spinners,
  // looping charts) running after it scrolls out of the chat. One shared
  // IntersectionObserver tells those documents to pause, and the widget
  // runtime reapplies nothing when it scrolls back in. The iframe keeps its
  // measured height, so the message list never reflows because of this.
  var iuiVisibilityObserver = null;
  function iuiWatchVisibility(inst) {
    if (!OMB_PERF.widgetVisibility || typeof IntersectionObserver !== "function" || !inst || !inst.host) {
      return;
    }
    try {
      if (!iuiVisibilityObserver) {
        iuiVisibilityObserver = new IntersectionObserver(function (entries) {
          for (var i = 0; i < entries.length; i += 1) {
            var host = entries[i].target;
            var target = host.__ombInst;
            if (!target) continue;
            var visible = Boolean(entries[i].isIntersecting);
            if (target.__ombVisible === visible) continue;
            target.__ombVisible = visible;
            // Before the widget has booted there is nothing to pause; the
            // ready handler replays the current state once it has.
            if (target.mounted) iuiPost(target, { type: "omb-widget-visibility", visible: visible });
          }
        }, { rootMargin: "240px" });
      }
      inst.host.__ombInst = inst;
      iuiVisibilityObserver.observe(inst.host);
    } catch (e) {
    }
  }
  function iuiUnwatchVisibility(inst) {
    try {
      if (iuiVisibilityObserver && inst && inst.host) iuiVisibilityObserver.unobserve(inst.host);
      if (inst && inst.host) inst.host.__ombInst = null;
    } catch (e) {
    }
  }

  // -------------------------------------------------- widget runtime (iframe)
  // Serialized into every srcdoc. Self-contained: no closure over the host.

  function iuiWidgetRuntime() {
    "use strict";
    var spec = null;
    var state = {};
    var theme = { dark: true, vars: {} };
    var booted = false;
    var ALIASES = { formula: "math-explorer", "de-moivre": "math-explorer" };

    function post(msg) {
      try { window.parent.postMessage(msg, "*"); } catch (e) {}
    }

    var bridge = {
      toolOutput: null,
      widgetState: {},
      setWidgetState: function (next) {
        state = (next && typeof next === "object" && !Array.isArray(next)) ? next : {};
        bridge.widgetState = state;
        post({ type: "omb-widget-state", state: state });
      },
      sendFollowUpMessage: function (payload) {
        var prompt = typeof payload === "string" ? payload : (payload && payload.prompt);
        prompt = String(prompt || "").trim();
        if (prompt) post({ type: "omb-widget-followup", prompt: prompt });
      },
      sendFollowUp: function (text) { bridge.sendFollowUpMessage({ prompt: text }); },
      requestFullscreen: function () { post({ type: "omb-widget-fullscreen" }); }
    };
    window.ombWidget = bridge;
    window.openai = bridge;

    window.addEventListener("message", function (event) {
      if (event.source !== window.parent) return;
      var m = event.data || {};
      if (m.type === "omb-widget-init") {
        spec = m.spec || {};
        state = m.state || {};
        theme = m.theme || theme;
        bridge.toolOutput = spec;
        bridge.widgetState = state;
        applyTheme();
        if (!booted) {
          booted = true;
          try { boot(); } catch (e) { showError(e); }
        }
        pushHeight();
      } else if (m.type === "omb-widget-theme") {
        theme = m.theme || theme;
        applyTheme();
        try { window.dispatchEvent(new CustomEvent("omb-themechange", { detail: theme })); } catch (e) {}
        try { window.dispatchEvent(new CustomEvent("themechange", { detail: theme })); } catch (e) {}
        try { replot(); } catch (e) {}
      } else if (m.type === "omb-widget-fs") {
        document.documentElement.setAttribute("data-omb-fs", m.on ? "1" : "0");
        pushHeight();
      } else if (m.type === "omb-widget-visibility") {
        // Scrolled out of view: pause every CSS animation/transition in this
        // document. Nothing is laid out differently, so the measured height
        // (and the chat scroll position) is untouched.
        document.documentElement.setAttribute("data-omb-offscreen", m.visible === false ? "1" : "0");
      }
    });
    ["omb-themechange", "themechange"].forEach(function (name) {
      window.addEventListener(name, function () { post({ type: "omb-widget-theme-req" }); });
    });

    function measure() {
      var b = document.body;
      if (!b) return document.documentElement.scrollHeight;
      var rect = b.getBoundingClientRect();
      return Math.ceil(Math.max(b.scrollHeight, rect.height, rect.bottom));
    }
    function pushHeight() {
      post({ type: "omb-widget-resize", height: measure() });
    }
    try {
      if (typeof ResizeObserver === "function") {
        var ro = new ResizeObserver(pushHeight);
        ro.observe(document.documentElement);
        if (document.body) ro.observe(document.body);
      }
    } catch (e) {}
    window.addEventListener("load", pushHeight);

    function applyTheme() {
      var vars = theme && theme.vars ? theme.vars : {};
      var style = document.getElementById("omb-theme-style");
      if (!style) {
        style = document.createElement("style");
        style.id = "omb-theme-style";
        document.head.appendChild(style);
      }
      var css = ":root{";
      for (var key in vars) {
        if (Object.prototype.hasOwnProperty.call(vars, key)) css += key + ":" + vars[key] + ";";
      }
      style.textContent = css + "}";
    }

    function cssVar(name, fallback) {
      var v = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
      return v || fallback;
    }
    function palette(i) {
      return cssVar("--omb-chart-" + ((i % 6) + 1), "#7c9dff");
    }

    // ------------------------------------------------ safe math evaluator
    var FUNCS = {
      sin: Math.sin, cos: Math.cos, tan: Math.tan,
      asin: Math.asin, acos: Math.acos, atan: Math.atan, atan2: Math.atan2,
      sqrt: Math.sqrt, abs: Math.abs, exp: Math.exp,
      log: Math.log, ln: Math.log, log10: Math.log10,
      pow: Math.pow, min: Math.min, max: Math.max,
      floor: Math.floor, ceil: Math.ceil, round: Math.round
    };
    var CONSTS = { pi: Math.PI, e: Math.E, tau: 2 * Math.PI };

    function evaluate(expr, env) {
      var tokens = [];
      var src = String(expr == null ? "" : expr);
      var i = 0;
      while (i < src.length) {
        var c = src.charAt(i);
        if (c === " " || c === "\t" || c === "\n" || c === "\r") { i += 1; continue; }
        if (c >= "0" && c <= "9" || c === ".") {
          var m = /^[0-9]*\.?[0-9]+(?:[eE][+-]?[0-9]+)?/.exec(src.slice(i));
          if (!m) throw new Error("bad number");
          tokens.push({ t: "num", v: parseFloat(m[0]) });
          i += m[0].length;
          continue;
        }
        if (/[A-Za-z_]/.test(c)) {
          var m2 = /^[A-Za-z_][A-Za-z0-9_]*/.exec(src.slice(i));
          tokens.push({ t: "id", v: m2[0] });
          i += m2[0].length;
          continue;
        }
        if (c === "*" && src.charAt(i + 1) === "*") { tokens.push({ t: "op", v: "^" }); i += 2; continue; }
        if ("+-*/%^(),".indexOf(c) >= 0) { tokens.push({ t: "op", v: c }); i += 1; continue; }
        throw new Error("unexpected character " + JSON.stringify(c));
      }
      var at = 0;
      function peek() { return tokens[at] || null; }
      function take() { return tokens[at++]; }
      function parseExpr() {
        var left = parseTerm();
        while (true) {
          var t = peek();
          if (t && t.t === "op" && (t.v === "+" || t.v === "-")) {
            take();
            var right = parseTerm();
            left = t.v === "+" ? left + right : left - right;
          } else return left;
        }
      }
      function parseTerm() {
        var left = parseUnary();
        while (true) {
          var t = peek();
          if (t && t.t === "op" && (t.v === "*" || t.v === "/" || t.v === "%")) {
            take();
            var right = parseUnary();
            if (t.v === "*") left = left * right;
            else if (t.v === "/") left = left / right;
            else left = left % right;
          } else return left;
        }
      }
      function parseUnary() {
        var t = peek();
        if (t && t.t === "op" && (t.v === "-" || t.v === "+")) {
          take();
          var v = parseUnary();
          return t.v === "-" ? -v : v;
        }
        return parsePower();
      }
      function parsePower() {
        var base = parsePrimary();
        var t = peek();
        if (t && t.t === "op" && t.v === "^") {
          take();
          return Math.pow(base, parseUnary()); // right associative
        }
        return base;
      }
      function parsePrimary() {
        var t = take();
        if (!t) throw new Error("unexpected end of expression");
        if (t.t === "num") return t.v;
        if (t.t === "op" && t.v === "(") {
          var v = parseExpr();
          var close = take();
          if (!close || close.v !== ")") throw new Error("missing )");
          return v;
        }
        if (t.t === "id") {
          var next = peek();
          if (next && next.t === "op" && next.v === "(") {
            take();
            var args = [];
            var maybe = peek();
            if (!(maybe && maybe.t === "op" && maybe.v === ")")) {
              args.push(parseExpr());
              while (peek() && peek().t === "op" && peek().v === ",") {
                take();
                args.push(parseExpr());
              }
            }
            var end = take();
            if (!end || end.v !== ")") throw new Error("missing ) in " + t.v);
            var fn = FUNCS[t.v];
            if (!fn) throw new Error("unknown function " + t.v);
            return fn.apply(null, args);
          }
          if (Object.prototype.hasOwnProperty.call(CONSTS, t.v)) return CONSTS[t.v];
          if (env && Object.prototype.hasOwnProperty.call(env, t.v)) return Number(env[t.v]);
          throw new Error("unknown variable " + t.v);
        }
        throw new Error("unexpected token");
      }
      var value = parseExpr();
      if (at < tokens.length) throw new Error("trailing tokens");
      return value;
    }

    function num(value, fallback) {
      var v = Number(value);
      return isFinite(v) ? v : fallback;
    }
    function fmt(v, digits) {
      if (typeof v !== "number" || !isFinite(v)) return String(v);
      var d = digits == null ? 4 : digits;
      var r = Math.round(v * Math.pow(10, d)) / Math.pow(10, d);
      return String(r);
    }
    function fmtVal(v) { return fmt(v, 3); }

    function el(tag, cls, text) {
      var n = document.createElement(tag);
      if (cls) n.className = cls;
      if (text != null) n.textContent = text;
      return n;
    }
    function svgEl(tag, attrs) {
      var n = document.createElementNS("http://www.w3.org/2000/svg", tag);
      for (var k in attrs) n.setAttribute(k, attrs[k]);
      return n;
    }

    var replotHook = null;
    function replot() { if (replotHook) replotHook(); }

    // ------------------------------------------------------------- sliders
    function sliderRow(s, env, onChange) {
      var row = el("div", "iui-slider");
      var label = el("label", "iui-slider-label", s.label || s.id);
      label.setAttribute("for", "iui-s-" + s.id);
      var input = document.createElement("input");
      input.id = "iui-s-" + s.id;
      input.type = "range";
      input.min = num(s.min, 0);
      input.max = num(s.max, 100);
      input.step = num(s.step, (input.max - input.min) / 100) || 0.01;
      input.value = num(env[s.id], input.min);
      var val = el("span", "iui-slider-val", fmtVal(num(env[s.id], 0)) + (s.unit || ""));
      var raf = 0;
      input.addEventListener("input", function () {
        env[s.id] = parseFloat(input.value);
        val.textContent = fmtVal(env[s.id]) + (s.unit || "");
        if (raf) return;
        raf = window.requestAnimationFrame(function () {
          raf = 0;
          onChange();
        });
      });
      row.appendChild(label);
      row.appendChild(input);
      row.appendChild(val);
      return row;
    }

    function buildSliders(container, sliders, env, onChange) {
      var wrap = el("div", "iui-sliders");
      (sliders || []).forEach(function (s) {
        if (s && s.id) wrap.appendChild(sliderRow(s, env, onChange));
      });
      container.appendChild(wrap);
      return wrap;
    }

    function readoutRow(label, value) {
      var row = el("div", "iui-readout");
      row.appendChild(el("span", "iui-readout-label", label));
      row.appendChild(el("span", "iui-readout-value", value));
      return row;
    }

    // ---------------------------------------------------------------- plots
    function plotShell(container, height) {
      container.innerHTML = "";
      var box = el("div", "iui-plot");
      var svg = svgEl("svg", {
        viewBox: "0 0 300 " + height,
        preserveAspectRatio: "xMidYMid meet",
        width: "100%",
        height: height
      });
      box.appendChild(svg);
      container.appendChild(box);
      return svg;
    }

    function drawComplexPolar(container, plot, env) {
      var height = Math.round(num(plot.height, 240));
      var svg = plotShell(container, height);
      var r = Math.abs(num(env[plot.r || "r"], 1));
      var thetaDeg = num(env[plot.theta || "theta"], 0);
      var n = Math.max(1, Math.round(num(env[plot.n || "n"], 1)));
      var th = thetaDeg * Math.PI / 180;
      var zn = Math.pow(r, n);
      var maxR = Math.max(r, zn, 1.0001) * 1.25;
      var cx = 150;
      var cy = height / 2;
      var k = Math.min(cx, cy) * 0.86 / maxR;
      var ink = cssVar("--omb-ink", "#f2f2f6");
      var muted = cssVar("--omb-muted", "#9a9aa6");
      var border = cssVar("--omb-border", "rgba(255,255,255,.12)");
      var accent = palette(0);
      var accent2 = palette(1);
      var g = svgEl("g", {});
      svg.appendChild(g);
      // rings + spokes
      for (var ring = 1; ring <= 4; ring += 1) {
        g.appendChild(svgEl("circle", {
          cx: cx, cy: cy, r: (maxR / 4) * ring * k,
          fill: "none", stroke: border, "stroke-width": 0.6,
          "stroke-dasharray": ring === 4 ? "" : "3 4"
        }));
      }
      g.appendChild(svgEl("line", { x1: cx - maxR * k, y1: cy, x2: cx + maxR * k, y2: cy, stroke: border, "stroke-width": 0.8 }));
      g.appendChild(svgEl("line", { x1: cx, y1: cy - maxR * k, x2: cx, y2: cy + maxR * k, stroke: border, "stroke-width": 0.8 }));
      var axisLabel = svgEl("text", { x: cx + maxR * k - 4, y: cy - 5, fill: muted, "font-size": 9, "text-anchor": "end" });
      axisLabel.textContent = "Re";
      g.appendChild(axisLabel);
      var axisLabel2 = svgEl("text", { x: cx + 6, y: cy - maxR * k + 10, fill: muted, "font-size": 9 });
      axisLabel2.textContent = "Im";
      g.appendChild(axisLabel2);
      // unit ring emphasized when r <= 1
      if (r <= 1.02) {
        g.appendChild(svgEl("circle", { cx: cx, cy: cy, r: k, fill: "none", stroke: muted, "stroke-width": 0.9, "stroke-dasharray": "2 3", opacity: 0.7 }));
      }
      var zx = r * Math.cos(th);
      var zy = r * Math.sin(th);
      var w = Math.pow(zx, n) !== 0 || Math.pow(zy, n) !== 0 ? null : null;
      // z^n via De Moivre on components is unstable; compute from polar form
      var wn = n * th;
      var wx = zn * Math.cos(wn);
      var wy = zn * Math.sin(wn);
      function toX(x) { return cx + x * k; }
      function toY(y) { return cy - y * k; }
      // projections (dashed)
      g.appendChild(svgEl("line", { x1: toX(zx), y1: toY(zy), x2: toX(zx), y2: cy, stroke: accent, "stroke-width": 0.8, "stroke-dasharray": "3 3", opacity: 0.7 }));
      g.appendChild(svgEl("line", { x1: toX(zx), y1: toY(zy), x2: cx, y2: toY(zy), stroke: accent, "stroke-width": 0.8, "stroke-dasharray": "3 3", opacity: 0.7 }));
      // theta arc
      var arcR = Math.min(k * Math.max(r, 0.4) * 0.5, 34);
      var x1 = cx + arcR, y1 = cy;
      var x2 = cx + arcR * Math.cos(th), y2 = cy - arcR * Math.sin(th);
      var large = thetaDeg > 180 ? 1 : 0;
      var arc = "M " + x1 + " " + y1 + " A " + arcR + " " + arcR + " 0 " + large + " 0 " + x2 + " " + y2;
      g.appendChild(svgEl("path", { d: arc, fill: "none", stroke: muted, "stroke-width": 1 }));
      var arcText = svgEl("text", {
        x: cx + arcR * 1.25 * Math.cos(th / 2), y: cy - arcR * 1.25 * Math.sin(th / 2) + 3,
        fill: muted, "font-size": 9, "text-anchor": "middle"
      });
      arcText.textContent = "θ " + fmt(thetaDeg, 0) + "°";
      g.appendChild(arcText);
      // vector z
      g.appendChild(svgEl("line", { x1: cx, y1: cy, x2: toX(zx), y2: toY(zy), stroke: accent, "stroke-width": 2.2, "stroke-linecap": "round" }));
      g.appendChild(svgEl("circle", { cx: toX(zx), cy: toY(zy), r: 3.4, fill: accent }));
      var zLabel = svgEl("text", { x: toX(zx) + 7, y: toY(zy) - 7, fill: accent, "font-size": 10.5, "font-weight": 600 });
      zLabel.textContent = "z = " + fmt(r, 2) + "e^{i" + fmt(thetaDeg, 0) + "°}";
      g.appendChild(zLabel);
      // vector z^n
      g.appendChild(svgEl("line", { x1: cx, y1: cy, x2: toX(wx), y2: toY(wy), stroke: accent2, "stroke-width": 2.2, "stroke-linecap": "round", opacity: 0.95 }));
      g.appendChild(svgEl("circle", { cx: toX(wx), cy: toY(wy), r: 3.4, fill: accent2 }));
      var wLabel = svgEl("text", { x: toX(wx) + 7, y: toY(wy) + 12, fill: accent2, "font-size": 10.5, "font-weight": 600 });
      wLabel.textContent = "z^" + n + " = " + fmt(zn, 2) + "e^{i" + fmt(((n * thetaDeg) % 360 + 360) % 360, 0) + "°}";
      g.appendChild(wLabel);
      var foot = svgEl("text", { x: 8, y: height - 6, fill: muted, "font-size": 9.5 });
      foot.textContent = "De Moivre: z^n = r^n e^{i n theta}  |  arg z^n = " + fmt(((n * thetaDeg) % 360 + 360) % 360, 1) + " deg";
      svg.appendChild(foot);
      // theta label uses unicode theta only as math text; keep ASCII label too
    }

    function drawCartesian(container, plot, env) {
      var height = Math.round(num(plot.height, 240));
      var svg = plotShell(container, height);
      var xMin = num(plot.xMin, -10);
      var xMax = num(plot.xMax, 10);
      var curves = (plot.curves && plot.curves.length ? plot.curves : [{ fn: plot.fn || "sin(x)", label: "" }]);
      var samples = [];
      curves.forEach(function () { samples.push([]); });
      var steps = 160;
      var explicitY = isFinite(num(plot.yMin, NaN)) && isFinite(num(plot.yMax, NaN));
      var yMin = num(plot.yMin, Infinity);
      var yMax = num(plot.yMax, -Infinity);
      // Sample every curve first: the old code only sampled while auto-scaling,
      // so an explicit yMin/yMax produced an empty path (blank plot).
      if (!explicitY) { yMin = Infinity; yMax = -Infinity; }
      var anyFinite = false;
      curves.forEach(function (curve, ci) {
        for (var s = 0; s <= steps; s += 1) {
          var x = xMin + (xMax - xMin) * s / steps;
          var envX = {};
          for (var key in env) envX[key] = env[key];
          envX.x = x;
          var y;
          try { y = evaluate(curve.fn, envX); } catch (e) { y = NaN; }
          samples[ci].push([x, y]);
          if (isFinite(y)) {
            anyFinite = true;
            if (!explicitY) {
              if (y < yMin) yMin = y;
              if (y > yMax) yMax = y;
            }
          }
        }
      });
      if (!explicitY) {
        if (!isFinite(yMin) || !isFinite(yMax)) { yMin = -1; yMax = 1; }
        var pad = (yMax - yMin) * 0.12 || 1;
        yMin -= pad; yMax += pad;
      }
      var W = 300;
      var ink = cssVar("--omb-ink", "#f2f2f6");
      var muted = cssVar("--omb-muted", "#9a9aa6");
      var border = cssVar("--omb-border", "rgba(255,255,255,.12)");
      var toX = function (x) { return (x - xMin) / (xMax - xMin) * W; };
      var toY = function (y) { return height - (y - yMin) / (yMax - yMin) * (height - 18) - 9; };
      // grid
      for (var gy = 0; gy <= 4; gy += 1) {
        var yy = 9 + gy * (height - 18) / 4;
        svg.appendChild(svgEl("line", { x1: 0, y1: yy, x2: W, y2: yy, stroke: border, "stroke-width": 0.5 }));
      }
      for (var gx = 0; gx <= 6; gx += 1) {
        var xx = gx * W / 6;
        svg.appendChild(svgEl("line", { x1: xx, y1: 9, x2: xx, y2: height - 9, stroke: border, "stroke-width": 0.5 }));
      }
      if (yMin < 0 && yMax > 0) {
        svg.appendChild(svgEl("line", { x1: 0, y1: toY(0), x2: W, y2: toY(0), stroke: muted, "stroke-width": 0.9, opacity: 0.65 }));
      }
      if (xMin < 0 && xMax > 0) {
        svg.appendChild(svgEl("line", { x1: toX(0), y1: 9, x2: toX(0), y2: height - 9, stroke: muted, "stroke-width": 0.9, opacity: 0.65 }));
      }
      var lx1 = svgEl("text", { x: 4, y: 8, fill: muted, "font-size": 8.5 });
      lx1.textContent = fmt(xMin, 1);
      var lx2 = svgEl("text", { x: W - 4, y: 8, fill: muted, "font-size": 8.5, "text-anchor": "end" });
      lx2.textContent = fmt(xMax, 1);
      svg.appendChild(lx1);
      svg.appendChild(lx2);
      if (!anyFinite) {
        var warn = svgEl("text", { x: 8, y: height / 2, fill: muted, "font-size": 9.5 });
        warn.textContent = "无法绘制：检查 curves 里的 fn 表达式";
        svg.appendChild(warn);
      }
      curves.forEach(function (curve, ci) {
        var color = curve.color || palette(ci);
        var d = "";
        var pen = false;
        samples[ci].forEach(function (point) {
          var x = point[0];
          var y = point[1];
          if (!isFinite(y) || Math.abs(y) > 1e7) { pen = false; return; }
          var sx = toX(x).toFixed(2);
          var sy = toY(Math.max(yMin, Math.min(yMax, y))).toFixed(2);
          d += (pen ? "L" : "M") + " " + sx + " " + sy + " ";
          pen = true;
        });
        if (curve.type === "area" || (plot.fill && ci === 0)) {
          var area = d + "L " + W + " " + toY(Math.max(yMin, 0)) + " L 0 " + toY(Math.max(yMin, 0)) + " Z";
          svg.appendChild(svgEl("path", { d: area, fill: color, opacity: 0.16, stroke: "none" }));
        }
        svg.appendChild(svgEl("path", { d: d, fill: "none", stroke: color, "stroke-width": 1.8, "stroke-linejoin": "round" }));
        if (curve.label) {
          var label = svgEl("text", { x: 8, y: 16 + ci * 12, fill: color, "font-size": 9, "font-weight": 600 });
          label.textContent = curve.label;
          svg.appendChild(label);
        }
      });
      (plot.points || []).forEach(function (point, pi) {
        var px;
        try { px = evaluate(point.x, env); } catch (e) { px = NaN; }
        var py;
        try { py = evaluate(point.yExpr != null ? point.yExpr : point.y, env); } catch (e) { py = NaN; }
        if (!isFinite(px) || !isFinite(py)) return;
        var color = palette(pi + curves.length);
        svg.appendChild(svgEl("circle", { cx: toX(px), cy: toY(py), r: 3.6, fill: color, stroke: cssVar("--omb-bg", "#141414"), "stroke-width": 1.4 }));
        if (point.label) {
          var t = svgEl("text", { x: toX(px) + 7, y: toY(py) - 6, fill: color, "font-size": 9, "font-weight": 600 });
          t.textContent = point.label + " (" + fmt(px, 2) + ", " + fmt(py, 2) + ")";
          svg.appendChild(t);
        }
      });
    }

    function drawGeometry(container, plot, env) {
      var height = Math.round(num(plot.height, 240));
      var svg = plotShell(container, height);
      var points = plot.points || [];
      var coords = [];
      points.forEach(function (point) {
        var x = num(point.x, NaN);
        var y = num(point.yExpr != null ? point.yExpr : point.y, NaN);
        try {
          if (typeof point.x === "string") x = evaluate(point.x, env);
          if (typeof (point.yExpr != null ? point.yExpr : point.y) === "string") {
            y = evaluate(point.yExpr != null ? point.yExpr : point.y, env);
          }
        } catch (e) {}
        coords.push([x, y]);
      });
      var valid = coords.filter(function (c) { return isFinite(c[0]) && isFinite(c[1]); });
      if (!valid.length) return;
      var xs = valid.map(function (c) { return c[0]; });
      var ys = valid.map(function (c) { return c[1]; });
      var xMin = Math.min.apply(null, xs);
      var xMax = Math.max.apply(null, xs);
      var yMin = Math.min.apply(null, ys);
      var yMax = Math.max.apply(null, ys);
      if (xMax - xMin < 1e-9) { xMin -= 1; xMax += 1; }
      if (yMax - yMin < 1e-9) { yMin -= 1; yMax += 1; }
      var W = 300;
      var pad = 26;
      var sx = (W - pad * 2) / (xMax - xMin);
      var sy = (height - pad * 2) / (yMax - yMin);
      var s = Math.min(sx, sy);
      var toX = function (x) { return pad + (x - xMin) * s + ((W - pad * 2) - (xMax - xMin) * s) / 2; };
      var toY = function (y) { return pad + (yMax - y) * s + ((height - pad * 2) - (yMax - yMin) * s) / 2; };
      var muted = cssVar("--omb-muted", "#9a9aa6");
      var accent = palette(0);
      var accent2 = palette(1);
      (plot.segments || []).forEach(function (seg, si) {
        var a = coords[seg.from];
        var b = coords[seg.to];
        if (!a || !b || !isFinite(a[0]) || !isFinite(b[0])) return;
        svg.appendChild(svgEl("line", {
          x1: toX(a[0]), y1: toY(a[1]), x2: toX(b[0]), y2: toY(b[1]),
          stroke: seg.color || palette(si + 2), "stroke-width": 1.8, "stroke-linecap": "round"
        }));
        if (seg.label) {
          var mx = (toX(a[0]) + toX(b[0])) / 2;
          var my = (toY(a[1]) + toY(b[1])) / 2;
          var t = svgEl("text", { x: mx + 5, y: my - 5, fill: seg.color || palette(si + 2), "font-size": 9, "font-weight": 600 });
          var text;
          try { text = typeof seg.label === "string" && /[a-z]/i.test(seg.label) ? seg.label : fmt(evaluate(seg.label, env), 2); } catch (e) { text = seg.label; }
          t.textContent = text;
          svg.appendChild(t);
        }
      });
      coords.forEach(function (c, i) {
        if (!isFinite(c[0]) || !isFinite(c[1])) return;
        var point = points[i];
        svg.appendChild(svgEl("circle", { cx: toX(c[0]), cy: toY(c[1]), r: 3.6, fill: accent, stroke: cssVar("--omb-bg", "#141414"), "stroke-width": 1.4 }));
        if (point && point.label) {
          var t = svgEl("text", { x: toX(c[0]) + 7, y: toY(c[1]) - 7, fill: i === 0 ? accent : accent2, "font-size": 9.5, "font-weight": 600 });
          t.textContent = point.label;
          svg.appendChild(t);
        }
      });
    }

    function drawPlot(container, plot, env) {
      if (!plot) return;
      var mode = String(plot.mode || "").toLowerCase();
      if (mode === "complex-polar" || mode === "polar" || mode === "de-moivre" ||
        (!mode && plot.r && plot.theta && plot.n)) drawComplexPolar(container, plot, env);
      else if (mode === "cartesian" || plot.curves || plot.fn) drawCartesian(container, plot, env);
      else if (mode === "geometry" || mode === "triangle" || mode === "vectors") drawGeometry(container, plot, env);
      else drawCartesian(container, plot.fn || plot.curves ? plot : { fn: plot.fn || "sin(x)" }, env);
    }

    // ------------------------------------------------------------ renderers
    function renderMath(root, s) {
      var sliders = s.sliders || [];
      var env = {};
      sliders.forEach(function (sl) { if (sl && sl.id) env[sl.id] = num(sl.value, num(sl.min, 0)); });
      root.innerHTML = "";
      buildSliders(root, sliders, env, compute);
      var outs = el("div", "iui-readouts");
      root.appendChild(outs);
      var plotWrap = el("div", "iui-plotwrap");
      root.appendChild(plotWrap);
      function compute() {
        outs.innerHTML = "";
        (s.readouts || []).forEach(function (ro) {
          var value;
          try { value = fmt(evaluate(ro.expr, env)); } catch (e) { value = ""; }
          outs.appendChild(readoutRow(ro.label || "", value));
        });
        plotWrap.innerHTML = "";
        replotHook = function () {
          plotWrap.innerHTML = "";
          drawPlot(plotWrap, s.plot, env);
        };
        replotHook();
        pushHeight();
      }
      compute();
    }

    function renderCalculator(root, s) {
      var sliders = s.sliders || [];
      var env = {};
      sliders.forEach(function (sl) { if (sl && sl.id) env[sl.id] = num(sl.value, num(sl.min, 0)); });
      root.innerHTML = "";
      buildSliders(root, sliders, env, compute);
      var kpis = el("div", "iui-kpis");
      root.appendChild(kpis);
      var table = el("div", "iui-table");
      root.appendChild(table);
      var rows = s.breakdown && s.breakdown.length ? s.breakdown : s.readouts || [];
      function compute() {
        kpis.innerHTML = "";
        (s.readouts || []).forEach(function (ro) {
          var value;
          try { value = fmt(evaluate(ro.expr, env)); } catch (e) { value = ""; }
          var card = el("div", "iui-kpi");
          card.appendChild(el("span", "iui-kpi-label", ro.label || ""));
          card.appendChild(el("span", "iui-kpi-value", value));
          kpis.appendChild(card);
        });
        table.innerHTML = "";
        rows.forEach(function (ro) {
          var value;
          try { value = fmt(evaluate(ro.expr, env)); } catch (e) { value = ""; }
          var line = el("div", "iui-trow");
          line.appendChild(el("span", "iui-trow-label", ro.label || ""));
          line.appendChild(el("span", "iui-trow-expr", String(ro.expr || "")));
          line.appendChild(el("span", "iui-trow-value", value));
          table.appendChild(line);
        });
        pushHeight();
      }
      compute();
      var actions = el("div", "iui-actions");
      var copy = el("button", "iui-btn", "Copy results");
      copy.type = "button";
      copy.addEventListener("click", function () {
        var lines = (s.readouts || []).map(function (ro) {
          var value;
          try { value = fmt(evaluate(ro.expr, env)); } catch (e) { value = ""; }
          return (ro.label || "") + ": " + value;
        });
        try { navigator.clipboard.writeText(lines.join("\n")); } catch (e) {}
      });
      var reset = el("button", "iui-btn iui-btn-ghost", "Reset");
      reset.type = "button";
      reset.addEventListener("click", function () {
        sliders.forEach(function (sl) {
          if (sl && sl.id) env[sl.id] = num(sl.value, num(sl.min, 0));
        });
        root.querySelectorAll("input[type=range]").forEach(function (input, i) {
          var sl = sliders[i];
          if (sl && sl.id) input.value = env[sl.id];
        });
        compute();
      });
      actions.appendChild(copy);
      actions.appendChild(reset);
      root.appendChild(actions);
    }

    function renderChart(root, s) {
      var labels = s.labels || [];
      var series = s.series || [];
      if (!series.length) return;
      var sliders = s.sliders || [];
      var env = {};
      sliders.forEach(function (sl) {
        if (sl && sl.id) env[sl.id] = num(sl.value, 1);
      });
      root.innerHTML = "";
      var toggles = el("div", "iui-pills");
      var hidden = {};
      series.forEach(function (se, i) {
        var pill = el("button", "iui-pill", se.name || "Series " + (i + 1));
        pill.type = "button";
        pill.style.borderColor = se.color || palette(i);
        pill.setAttribute("data-on", "1");
        pill.addEventListener("click", function () {
          hidden[i] = !hidden[i];
          pill.setAttribute("data-on", hidden[i] ? "0" : "1");
          draw();
        });
        toggles.appendChild(pill);
      });
      if (series.length > 1) root.appendChild(toggles);
      var hasSliders = sliders.some(function (sl) { return sl && sl.id; });
      if (hasSliders) {
        var sEnv = {};
        sliders.forEach(function (sl) { if (sl && sl.id) sEnv[sl.id] = num(sl.value, 1); });
        buildSliders(root, sliders, sEnv, function () {
          for (var key in sEnv) env[key] = sEnv[key];
          draw();
        });
      }
      var readout = el("div", "iui-hoverpill");
      readout.setAttribute("hidden", "hidden");
      var plotWrap = el("div", "iui-plotwrap");
      root.appendChild(plotWrap);
      root.appendChild(readout);
      function data(se, i) {
        var raw = se.data || [];
        var factor = 1;
        var target = se.target || se.name;
        sliders.forEach(function (sl) {
          if (!sl || !sl.id) return;
          if (!sl.target || sl.target === target) factor *= num(env[sl.id], 1);
        });
        return raw.map(function (v) { return num(v, 0) * factor; });
      }
      function draw() {
        plotWrap.innerHTML = "";
        var height = Math.round(num(s.height, 230));
        var types = series.map(function (se) { return se.type || s.type || "bar"; });
        var isPie = types.indexOf("pie") >= 0;
        var isScatter = types.indexOf("scatter") >= 0;
        var isDonut = types.indexOf("donut") >= 0 || isPie;
        var svg = plotShell(plotWrap, height);
        var active = series.map(function (se, i) { return !hidden[i]; });
        var muted = cssVar("--omb-muted", "#9a9aa6");
        var border = cssVar("--omb-border", "rgba(255,255,255,.12)");
        if (isDonut) {
          var values = [];
          var colors = [];
          series.forEach(function (se, i) {
            if (!active[i]) return;
            var d = data(se, i);
            values.push(d.reduce(function (a, b) { return a + b; }, 0));
            colors.push(se.color || palette(i));
          });
          var total = values.reduce(function (a, b) { return a + b; }, 0) || 1;
          var cx = 150;
          var cy = height / 2;
          var R = Math.min(cx, cy) - 8;
          var inner = isPie ? 0 : R * 0.58;
          var angle = -Math.PI / 2;
          values.forEach(function (v, i) {
            var sweep = v / total * Math.PI * 2;
            var end = angle + sweep;
            var large = sweep > Math.PI ? 1 : 0;
            var x1 = cx + R * Math.cos(angle);
            var y1 = cy + R * Math.sin(angle);
            var x2 = cx + R * Math.cos(end);
            var y2 = cy + R * Math.sin(end);
            var x3 = cx + inner * Math.cos(end);
            var y3 = cy + inner * Math.sin(end);
            var x4 = cx + inner * Math.cos(angle);
            var y4 = cy + inner * Math.sin(angle);
            var dPath = inner > 0
              ? "M " + x1 + " " + y1 + " A " + R + " " + R + " 0 " + large + " 1 " + x2 + " " + y2 +
                " L " + x3 + " " + y3 + " A " + inner + " " + inner + " 0 " + large + " 0 " + x4 + " " + y4 + " Z"
              : "M " + cx + " " + cy + " L " + x1 + " " + y1 + " A " + R + " " + R + " 0 " + large + " 1 " + x2 + " " + y2 + " Z";
            svg.appendChild(svgEl("path", { d: dPath, fill: colors[i], opacity: 0.9, stroke: cssVar("--omb-bg", "#141414"), "stroke-width": 1.5 }));
            angle = end;
          });
          if (!isPie) {
            var center = svgEl("text", { x: cx, y: cy + 4, fill: cssVar("--omb-ink", "#f2f2f6"), "font-size": 13, "font-weight": 700, "text-anchor": "middle" });
            center.textContent = fmt(total, 1);
            svg.appendChild(center);
          }
        } else if (isScatter) {
          var pts = [];
          series.forEach(function (se, i) {
            if (!active[i]) return;
            (se.data || []).forEach(function (p) {
              if (Array.isArray(p)) pts.push({ x: num(p[0], 0), y: num(p[1], 0), c: se.color || palette(i) });
            });
          });
          var maxX = 1, maxY = 1;
          pts.forEach(function (p) { if (p.x > maxX) maxX = p.x; if (p.y > maxY) maxY = p.y; });
          maxX *= 1.08;
          maxY *= 1.08;
          var sxTop = 14, sxH = height - sxTop - 22, sxW = 300;
          for (var gx = 0; gx <= 4; gx += 1) {
            svg.appendChild(svgEl("line", { x1: 0, y1: sxTop + gx * sxH / 4, x2: sxW, y2: sxTop + gx * sxH / 4, stroke: border, "stroke-width": 0.5 }));
            svg.appendChild(svgEl("line", { x1: gx * sxW / 4, y1: sxTop, x2: gx * sxW / 4, y2: sxTop + sxH, stroke: border, "stroke-width": 0.5 }));
          }
          pts.forEach(function (p) {
            svg.appendChild(svgEl("circle", {
              cx: p.x / maxX * sxW, cy: sxTop + sxH - p.y / maxY * sxH, r: 4,
              fill: p.c, opacity: 0.92, stroke: cssVar("--omb-bg", "#141414"), "stroke-width": 1.2
            }));
          });
        } else {
          var maxV = 0;
          series.forEach(function (se, i) {
            if (!active[i]) return;
            data(se, i).forEach(function (v) { if (v > maxV) maxV = v; });
          });
          maxV = maxV || 1;
          var chartTop = 14;
          var chartH = height - chartTop - 22;
          var W = 300;
          for (var gy = 0; gy <= 4; gy += 1) {
            var yy = chartTop + gy * chartH / 4;
            svg.appendChild(svgEl("line", { x1: 0, y1: yy, x2: W, y2: yy, stroke: border, "stroke-width": 0.5 }));
          }
          var groups = Math.max(labels.length, 1);
          var groupW = W / groups;
          var barSeries = series.filter(function (se, i) { return active[i] && (se.type || s.type || "bar") === "bar"; });
          var barW = barSeries.length ? groupW * 0.62 / barSeries.length : 0;
          series.forEach(function (se, i) {
            if (!active[i]) return;
            var color = se.color || palette(i);
            var type = se.type || s.type || "bar";
            var d = data(se, i);
            if (type === "bar") {
              var offset = barSeries.indexOf(se) * barW;
              d.forEach(function (v, gi) {
                var h = v / maxV * chartH;
                var x = gi * groupW + (groupW - barW * barSeries.length) / 2 + offset;
                svg.appendChild(svgEl("rect", {
                  x: x, y: chartTop + chartH - h, width: Math.max(3, barW - 3), height: Math.max(1, h),
                  rx: 3, fill: color, opacity: 0.92
                }));
              });
            } else {
              var path = "";
              var areaPath = "";
              d.forEach(function (v, gi) {
                var x = labels.length ? gi * groupW + groupW / 2 : W * gi / Math.max(1, d.length - 1);
                var y = chartTop + chartH - v / maxV * chartH;
                path += (gi === 0 ? "M" : "L") + " " + x.toFixed(1) + " " + y.toFixed(1) + " ";
              });
              if (type === "area") {
                areaPath = path + "L " + W + " " + (chartTop + chartH) + " L 0 " + (chartTop + chartH) + " Z";
                svg.appendChild(svgEl("path", { d: areaPath, fill: color, opacity: 0.15, stroke: "none" }));
              }
              svg.appendChild(svgEl("path", { d: path, fill: "none", stroke: color, "stroke-width": 2, "stroke-linejoin": "round", "stroke-linecap": "round" }));
              d.forEach(function (v, gi) {
                var x = labels.length ? gi * groupW + groupW / 2 : W * gi / Math.max(1, d.length - 1);
                var y = chartTop + chartH - v / maxV * chartH;
                svg.appendChild(svgEl("circle", { cx: x, cy: y, r: 2.6, fill: color }));
              });
            }
          });
          labels.forEach(function (label, gi) {
            if (!label || groups > 8 && gi % Math.ceil(groups / 7) !== 0) return;
            var t = svgEl("text", { x: gi * groupW + groupW / 2, y: height - 8, fill: muted, "font-size": 8.5, "text-anchor": "middle" });
            t.textContent = String(label);
            svg.appendChild(t);
          });
          // hover / tap pill
          var overlay = svgEl("rect", { x: 0, y: 0, width: W, height: height, fill: "transparent" });
          overlay.style.touchAction = "none";
          overlay.addEventListener("pointermove", function (event) {
            var rect = svg.getBoundingClientRect();
            var relX = (event.clientX - rect.left) / rect.width * W;
            var gi = Math.max(0, Math.min(groups - 1, Math.floor(relX / groupW)));
            showPill(gi);
          });
          overlay.addEventListener("pointerleave", function () { readout.setAttribute("hidden", "hidden"); });
          svg.appendChild(overlay);
          svg.addEventListener("click", function (event) {
            var rect = svg.getBoundingClientRect();
            var relX = (event.clientX - rect.left) / rect.width * W;
            showPill(Math.max(0, Math.min(groups - 1, Math.floor(relX / groupW))));
          });
        }
        pushHeight();
      }
      function showPill(gi) {
        var parts = [];
        series.forEach(function (se, i) {
          if (hidden[i]) return;
          var d = data(se, i);
          parts.push((se.name || "Series") + " " + fmt(d[gi], 2));
        });
        readout.textContent = (labels[gi] ? labels[gi] + " · " : "") + parts.join(" · ");
        readout.removeAttribute("hidden");
      }
      draw();
    }

    function renderQuiz(root, s) {
      var qs = s.questions || [];
      if (!qs.length) return;
      var answers = state && state.answers ? state.answers : {};
      root.innerHTML = "";
      var head = el("div", "iui-quizhead");
      var score = el("span", "iui-score");
      function updateScore() {
        var got = 0;
        var done = 0;
        qs.forEach(function (q, qi) {
          var pick = answers[qi];
          if (pick == null) return;
          done += 1;
          var correctIdx = -1;
          (q.options || []).forEach(function (o, oi) { if (o.correct) correctIdx = oi; });
          if (pick === correctIdx) got += 1;
        });
        score.textContent = "Score " + got + "/" + qs.length + (done ? "" : " · not started");
      }
      var resetBtn = el("button", "iui-btn iui-btn-ghost iui-sm", "Reset");
      resetBtn.type = "button";
      resetBtn.addEventListener("click", function () {
        answers = {};
        bridge.setWidgetState({ answers: answers });
        renderQuiz(root, s);
      });
      head.appendChild(score);
      head.appendChild(resetBtn);
      root.appendChild(head);
      qs.forEach(function (q, qi) {
        var card = el("div", "iui-qcard");
        card.appendChild(el("div", "iui-qtext", (qi + 1) + ". " + (q.q || "")));
        var opts = el("div", "iui-opts");
        var correctIdx = -1;
        (q.options || []).forEach(function (o, oi) { if (o.correct) correctIdx = oi; });
        function applyStyles() {
          Array.prototype.forEach.call(opts.children, function (button, oi) {
            var picked = answers[qi];
            if (picked == null) return;
            button.disabled = true;
            if (oi === correctIdx) button.classList.add("iui-correct");
            else if (oi === picked) button.classList.add("iui-wrong");
          });
        }
        (q.options || []).forEach(function (o, oi) {
          var button = el("button", "iui-opt", o.text != null ? String(o.text) : "");
          button.type = "button";
          button.addEventListener("click", function () {
            if (answers[qi] != null) return;
            answers[qi] = oi;
            bridge.setWidgetState({ answers: answers });
            applyStyles();
            updateScore();
            if (q.explanation) revealBody.textContent = q.explanation;
            revealWrap.removeAttribute("hidden");
            pushHeight();
          });
          opts.appendChild(button);
        });
        card.appendChild(opts);
        applyStyles();
        var revealWrap = el("div", "iui-reveal");
        revealWrap.setAttribute("hidden", "hidden");
        var revealBody = el("div", "iui-reveal-body");
        if (q.explanation) revealBody.textContent = q.explanation;
        revealWrap.appendChild(revealBody);
        card.appendChild(revealWrap);
        var row = el("div", "iui-qrow");
        if (q.hint) {
          var hintBtn = el("button", "iui-btn iui-btn-ghost iui-sm", "Hint");
          hintBtn.type = "button";
          hintBtn.addEventListener("click", function () {
            var existing = card.querySelector(".iui-hint");
            if (existing) { existing.remove(); return; }
            var hint = el("div", "iui-hint", q.hint);
            card.insertBefore(hint, row);
            pushHeight();
          });
          row.appendChild(hintBtn);
        }
        if (answers[qi] != null && q.explanation) {
          revealWrap.removeAttribute("hidden");
        }
        var ask = el("button", "iui-btn iui-btn-ghost iui-sm", "Ask bot to explain");
        ask.type = "button";
        ask.addEventListener("click", function () {
          bridge.sendFollowUpMessage({ prompt: "Explain this question step by step: " + (q.q || "") });
        });
        row.appendChild(ask);
        card.appendChild(row);
        card.appendChild(revealWrap);
        root.appendChild(card);
      });
      updateScore();
      pushHeight();
    }

    function renderCards(root, s) {
      var filters = s.filters || [];
      var cards = s.cards || [];
      if (!cards.length) return;
      root.innerHTML = "";
      var active = null;
      if (filters.length) {
        var pills = el("div", "iui-pills");
        var all = el("button", "iui-pill", "All");
        all.type = "button";
        all.setAttribute("data-on", "1");
        all.addEventListener("click", function () {
          active = null;
          Array.prototype.forEach.call(pills.children, function (p) { p.setAttribute("data-on", p === all ? "1" : "0"); });
          renderGrid();
        });
        pills.appendChild(all);
        filters.forEach(function (f) {
          var pill = el("button", "iui-pill", String(f));
          pill.type = "button";
          pill.addEventListener("click", function () {
            active = String(f);
            Array.prototype.forEach.call(pills.children, function (p) { p.setAttribute("data-on", p.textContent === active ? "1" : "0"); });
            renderGrid();
          });
          pills.appendChild(pill);
        });
        root.appendChild(pills);
      }
      var grid = el("div", "iui-cards");
      root.appendChild(grid);
      function renderGrid() {
        grid.innerHTML = "";
        cards.forEach(function (card) {
          var tag = card.filter || card.tag || card.category;
          if (active && tag !== active) return;
          var node = el("article", "iui-card");
          var top = el("div", "iui-cardtop");
          top.appendChild(el("span", "iui-cardtitle", card.title || ""));
          if (card.badge) top.appendChild(el("span", "iui-badge", card.badge));
          node.appendChild(top);
          if (card.subtitle) node.appendChild(el("p", "iui-cardsub", card.subtitle));
          if (card.fields && card.fields.length) {
            var list = el("div", "iui-fields");
            card.fields.forEach(function (field) {
              var line = el("div", "iui-field");
              line.appendChild(el("span", "iui-field-label", field.label || ""));
              line.appendChild(el("span", "iui-field-value", String(field.value != null ? field.value : "")));
              list.appendChild(line);
            });
            node.appendChild(list);
          }
          if (card.actionPrompt) {
            var button = el("button", "iui-btn", card.actionLabel || "Choose");
            button.type = "button";
            button.addEventListener("click", function () {
              bridge.sendFollowUpMessage({ prompt: card.actionPrompt });
            });
            node.appendChild(button);
          }
          grid.appendChild(node);
        });
        pushHeight();
      }
      renderGrid();
    }

    // ------------------------------------------- Milestone 14 preset renders
    function secTitle(text) { return el("div", "iui-sec-title", String(text || "")); }
    function toneOf(v) {
      var t = String(v == null ? "" : v).trim();
      if (/^[-\u2212]/.test(t) || /down|\u8dcc|\u964d|\u51cf/i.test(t)) return "down";
      if (/^\+/.test(t) || /\bup\b|up |\u6da8|\u5347|\u589e/i.test(t)) return "up";
      return "flat";
    }
    function initials(text) {
      var t = String(text || "?").trim();
      return (t.slice(0, 2) || "?").toUpperCase();
    }
    function checkSvg() {
      return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6 9 17l-5-5"/></svg>';
    }
    function rowNode(title, sub, value) {
      var row = el("div", "iui-row");
      var main = el("div", "iui-row-main");
      main.appendChild(el("div", "iui-row-title", String(title || "")));
      if (sub) main.appendChild(el("div", "iui-row-sub", String(sub)));
      row.appendChild(main);
      if (value != null && value !== "") row.appendChild(el("div", "iui-row-val", String(value)));
      return row;
    }
    function listWrap(root) {
      var box = el("div", "iui-list");
      root.appendChild(box);
      return box;
    }

    function renderDashboard(root, s) {
      root.innerHTML = "";
      
      var grid = el("div", "iui-grid");
      (s.metrics || []).forEach(function (m) {
        var card = el("div", "iui-metric");
        card.appendChild(el("div", "iui-metric-label", String(m.label || "")));
        card.appendChild(el("div", "iui-metric-value", String(m.value != null ? m.value : "")));
        if (m.delta) {
          var d = el("span", "iui-delta", String(m.delta));
          d.setAttribute("data-tone", m.tone || toneOf(m.delta));
          card.appendChild(d);
        }
        grid.appendChild(card);
      });
      root.appendChild(grid);
      if (s.note) root.appendChild(el("div", "iui-note", String(s.note)));
      pushHeight();
    }

    function renderTasks(root, s) {
      root.innerHTML = "";
      
      var items = (s.items || []).map(function (it) {
        var o = it && typeof it === "object" ? it : { label: it };
        return { label: String(o.label || o.text || ""), done: !!o.done };
      });
      if (state && Array.isArray(state.done)) {
        state.done.forEach(function (v, i) { if (items[i] && typeof v === "boolean") items[i].done = v; });
      }
      var head = el("div", "iui-quizhead");
      var score = el("span", "iui-score", "");
      head.appendChild(score);
      root.appendChild(head);
      var bar = el("div", "iui-progress");
      var fill = el("i");
      bar.appendChild(fill);
      root.appendChild(bar);
      var list = el("div", "iui-tasklist");
      root.appendChild(list);
      function save() {
        bridge.setWidgetState({ done: items.map(function (it) { return !!it.done; }) });
      }
      function draw() {
        var done = items.filter(function (it) { return it.done; }).length;
        score.textContent = done + " / " + items.length + " done";
        fill.style.width = items.length ? Math.round(done / items.length * 100) + "%" : "0%";
        list.innerHTML = "";
        items.forEach(function (it) {
          var task = el("div", "iui-task");
          task.setAttribute("data-done", it.done ? "1" : "0");
          var box = el("span", "iui-check");
          box.setAttribute("data-done", it.done ? "1" : "0");
          if (it.done) box.innerHTML = checkSvg();
          task.appendChild(box);
          task.appendChild(el("span", "iui-task-label", it.label));
          task.addEventListener("click", function () {
            it.done = !it.done;
            draw();
            save();
          });
          list.appendChild(task);
        });
        pushHeight();
      }
      var reset = el("button", "iui-btn iui-btn-ghost iui-sm", "Reset");
      reset.type = "button";
      reset.addEventListener("click", function () {
        items.forEach(function (it) { it.done = false; });
        draw();
        save();
      });
      head.appendChild(reset);
      draw();
    }

    function renderForm(root, s) {
      root.innerHTML = "";
      
      var fields = s.fields || [];
      var values = {};
      fields.forEach(function (f, i) {
        var key = f.id || f.key || "field" + i;
        values[key] = f.value != null ? f.value : "";
      });
      if (state && state.values && typeof state.values === "object") {
        for (var k in state.values) {
          if (Object.prototype.hasOwnProperty.call(values, k)) values[k] = state.values[k];
        }
      }
      var wrap = el("div", "iui-form");
      root.appendChild(wrap);
      var out = el("pre", "iui-json");
      function refresh() {
        out.textContent = JSON.stringify(values, null, 2);
        pushHeight();
      }
      fields.forEach(function (f, i) {
        var key = f.id || f.key || "field" + i;
        var box = el("div", "iui-field2");
        if (f.label) box.appendChild(el("label", null, String(f.label)));
        var input;
        if (f.type === "select" || (f.options && f.options.length)) {
          input = document.createElement("select");
          (f.options || []).forEach(function (opt) {
            var o = document.createElement("option");
            o.value = String(opt && opt.value != null ? opt.value : opt);
            o.textContent = String(opt && opt.label != null ? opt.label : opt);
            input.appendChild(o);
          });
        } else if (f.type === "textarea") {
          input = document.createElement("textarea");
        } else {
          input = document.createElement("input");
          input.type = f.type === "number" || f.type === "date" ? f.type : "text";
        }
        input.className = "iui-input";
        if (f.placeholder) input.placeholder = String(f.placeholder);
        input.value = String(values[key]);
        function onChange() {
          values[key] = input.value;
          refresh();
          bridge.setWidgetState({ values: values });
        }
        input.addEventListener("input", onChange);
        input.addEventListener("change", onChange);
        box.appendChild(input);
        wrap.appendChild(box);
      });
      root.appendChild(out);
      var actions = el("div", "iui-actions");
      var copy = el("button", "iui-btn", "Copy JSON");
      copy.type = "button";
      copy.addEventListener("click", function () {
        try { navigator.clipboard.writeText(out.textContent); } catch (e) {}
      });
      actions.appendChild(copy);
      if (s.useLabel || s.sendPrompt) {
        var use = el("button", "iui-btn iui-btn-ghost", s.useLabel || "Use this config");
        use.type = "button";
        use.addEventListener("click", function () {
          bridge.sendFollowUpMessage({
            prompt: (s.sendPrompt || "Use this configuration:\n") + JSON.stringify(values, null, 2)
          });
        });
        actions.appendChild(use);
      }
      root.appendChild(actions);
      refresh();
    }

    function renderDiagram(root, s) {
      root.innerHTML = "";
      
      var nodes = s.nodes || [];
      var rows = [];
      nodes.forEach(function (n, i) {
        var r = n.row != null ? Math.round(num(n.row, 0)) : (s.layout === "tree" ? 0 : i);
        r = Math.max(0, r);
        (rows[r] = rows[r] || []).push(n);
      });
      if (!rows.length) rows = [[]];
      var flow = el("div", "iui-flow");
      rows.forEach(function (line, ri) {
        if (ri > 0) {
          var conn = el("div", "iui-connector");
          var edge = (s.edges || [])[ri - 1];
          if (edge && edge.label) {
            var lab = document.createElement("span");
            lab.textContent = String(edge.label);
            conn.appendChild(lab);
          }
          flow.appendChild(conn);
        }
        var row = el("div", "iui-flow-row");
        line.forEach(function (n) {
          var box = el("div", "iui-node");
          box.appendChild(el("div", "iui-node-title", String(n.label || n.id || "")));
          if (n.detail) box.appendChild(el("div", "iui-node-sub", String(n.detail)));
          row.appendChild(box);
        });
        flow.appendChild(row);
      });
      root.appendChild(flow);
      if (s.note) root.appendChild(el("div", "iui-note", String(s.note)));
      pushHeight();
    }

    function renderGallery(root, s) {
      root.innerHTML = "";
      
      var items = s.items || [];
      function picture(it, cls) {
        if (it.image) {
          var img = document.createElement("img");
          img.className = cls;
          img.alt = String(it.title || "");
          img.referrerPolicy = "no-referrer";
          img.loading = "lazy";
          img.src = it.image;
          img.onerror = function () {
            var ph = el("div", "iui-slide-ph", initials(it.title));
            if (img.parentNode) img.parentNode.replaceChild(ph, img);
          };
          return img;
        }
        return el("div", "iui-slide-ph", initials(it.title));
      }
      if (s.variant === "grid" || items.length <= 1) {
        var grid = el("div", "iui-shop");
        items.forEach(function (it) {
          var card = el("div", "iui-prod");
          var ph = el("div", "iui-prod-ph", initials(it.title));
          if (it.image) {
            var img = document.createElement("img");
            img.className = "iui-slide-img";
            img.alt = String(it.title || "");
            img.referrerPolicy = "no-referrer";
            img.loading = "lazy";
            img.src = it.image;
            img.onerror = function () { if (img.parentNode) img.parentNode.replaceChild(ph, img); };
            card.appendChild(img);
          } else {
            card.appendChild(ph);
          }
          var body = el("div", "iui-prod-body");
          body.appendChild(el("div", "iui-prod-name", String(it.title || "")));
          if (it.subtitle) body.appendChild(el("div", "iui-prod-sub", String(it.subtitle)));
          if (it.tag) body.appendChild(el("span", "iui-badge", String(it.tag)));
          card.appendChild(body);
          grid.appendChild(card);
        });
        root.appendChild(grid);
        pushHeight();
        return;
      }
      var idx = 0;
      var slides = el("div", "iui-slides");
      items.forEach(function (it, i) {
        var slide = el("div", "iui-slide");
        slide.setAttribute("data-on", i === 0 ? "1" : "0");
        slide.appendChild(picture(it, "iui-slide-img"));
        var body = el("div", "iui-slide-body");
        body.appendChild(el("div", "iui-slide-title", String(it.title || "")));
        if (it.subtitle) body.appendChild(el("div", "iui-slide-sub", String(it.subtitle)));
        slide.appendChild(body);
        slides.appendChild(slide);
      });
      var prev = el("button", "iui-slide-nav", "\u2039");
      var next = el("button", "iui-slide-nav", "\u203a");
      prev.type = "button";
      next.type = "button";
      prev.setAttribute("data-dir", "prev");
      next.setAttribute("data-dir", "next");
      slides.appendChild(prev);
      slides.appendChild(next);
      var dots = el("div", "iui-dots");
      items.forEach(function (it, i) {
        var dot = el("span", "iui-dot");
        dot.setAttribute("data-on", i === 0 ? "1" : "0");
        dot.addEventListener("click", function () { show(i); });
        dots.appendChild(dot);
      });
      function show(i) {
        idx = (i + items.length) % items.length;
        Array.prototype.forEach.call(slides.querySelectorAll(".iui-slide"), function (el2, k) {
          el2.setAttribute("data-on", k === idx ? "1" : "0");
        });
        Array.prototype.forEach.call(dots.children, function (d, k) {
          d.setAttribute("data-on", k === idx ? "1" : "0");
        });
        pushHeight();
      }
      prev.addEventListener("click", function () { show(idx - 1); });
      next.addEventListener("click", function () { show(idx + 1); });
      root.appendChild(slides);
      root.appendChild(dots);
      pushHeight();
    }

    function renderMap(root, s) {
      root.innerHTML = "";
      
      var box = el("div", "iui-map");
      (s.markers || s.points || []).forEach(function (m) {
        var pin = el("div", "iui-pin");
        pin.style.left = clampPct(m.x != null ? m.x : m.left);
        pin.style.top = clampPct(m.y != null ? m.y : m.top);
        var dot = el("span", "iui-pin-dot");
        pin.appendChild(dot);
        if (m.label) pin.appendChild(el("span", "iui-pin-label", String(m.label)));
        if (m.detail) pin.title = String(m.detail);
        box.appendChild(pin);
      });
      root.appendChild(box);
      if (s.markers && s.markers.length) {
        var list = listWrap(root);
        s.markers.forEach(function (m) {
          if (m.detail) list.appendChild(rowNode(m.label || "", m.detail, ""));
        });
      }
      pushHeight();
    }
    function clampPct(v) {
      var n = num(v, 50);
      return Math.max(2, Math.min(98, n)) + "%";
    }

    function renderTable(root, s) {
      root.innerHTML = "";
      
      var cols = (s.columns || []).map(function (c) { return c && c.label != null ? c.label : c; });
      var rows = s.rows || [];
      var table = el("table", "iui-tbl");
      if (cols.length) {
        var thead = document.createElement("thead");
        var tr = document.createElement("tr");
        cols.forEach(function (c) {
          var th = document.createElement("th");
          th.textContent = String(c == null ? "" : c);
          tr.appendChild(th);
        });
        thead.appendChild(tr);
        table.appendChild(thead);
      }
      var tbody = document.createElement("tbody");
      rows.forEach(function (r) {
        var cells = r && r.cells ? r.cells : r;
        if (!Array.isArray(cells)) cells = [cells];
        var tr = document.createElement("tr");
        cells.forEach(function (v) {
          var td = document.createElement("td");
          if (typeof v === "boolean") v = v ? "\u2713" : "\u2014";
          td.textContent = String(v == null ? "" : v);
          tr.appendChild(td);
        });
        tbody.appendChild(tr);
      });
      table.appendChild(tbody);
      var holder = el("div");
      holder.style.overflowX = "auto";
      holder.appendChild(table);
      root.appendChild(holder);
      if (s.note) root.appendChild(el("div", "iui-note", String(s.note)));
      pushHeight();
    }

    function renderAccordion(root, s) {
      root.innerHTML = "";
      
      var wrap = el("div", "iui-acc");
      (s.sections || s.items || []).forEach(function (sec) {
        var det = document.createElement("details");
        var sum = document.createElement("summary");
        sum.textContent = String(sec.title || sec.label || "");
        det.appendChild(sum);
        var body = el("div", "iui-acc-body", String(sec.body || sec.text || ""));
        det.appendChild(body);
        wrap.appendChild(det);
      });
      root.appendChild(wrap);
      pushHeight();
    }

    function renderActions(root, s) {
      root.innerHTML = "";
      
      if (s.body) root.appendChild(el("div", "iui-sec-sub", String(s.body)));
      var wrap = el("div", "iui-actions");
      wrap.style.flexWrap = "wrap";
      (s.actions || s.buttons || []).forEach(function (a, i) {
        var btn = el("button", "iui-btn" + (i === 0 ? "" : " iui-btn-ghost"), String(a.label || a.text || ""));
        btn.type = "button";
        btn.addEventListener("click", function () {
          var prompt = String(a.prompt || a.text || a.label || "").trim();
          if (prompt) bridge.sendFollowUpMessage({ prompt: prompt });
        });
        wrap.appendChild(btn);
      });
      root.appendChild(wrap);
      pushHeight();
    }

    function renderWeather(root, s) {
      root.innerHTML = "";
      
      var main = el("div", "iui-wx-main");
      var temp = el("div", "iui-wx-temp", String(s.temp != null ? s.temp : "--") + (s.unit || "\u00b0"));
      main.appendChild(temp);
      var cond = el("div", "iui-wx-cond");
      if (s.condition) cond.appendChild(el("div", null, String(s.condition)));
      if (s.feelsLike != null) cond.appendChild(el("div", null, "Feels like " + s.feelsLike + "\u00b0"));
      main.appendChild(cond);
      root.appendChild(main);
      if (s.hours && s.hours.length) {
        var hours = el("div", "iui-wx-hours");
        s.hours.forEach(function (h) {
          var cell = el("div", "iui-wx-hour");
          cell.appendChild(el("em", null, String(h.time || "")));
          cell.appendChild(el("span", null, String(h.temp != null ? h.temp + "\u00b0" : "")));
          hours.appendChild(cell);
        });
        root.appendChild(hours);
      }
      if (s.days && s.days.length) {
        var list = listWrap(root);
        s.days.forEach(function (d) {
          list.appendChild(rowNode(d.day || d.label || "", d.condition || "", String(d.hi != null ? d.hi + "\u00b0" : "") + (d.lo != null ? " / " + d.lo + "\u00b0" : "")));
        });
      }
      pushHeight();
    }

    function renderFinance(root, s) {
      root.innerHTML = "";
      
      if (s.total != null) {
        var hero = el("div", "iui-metric");
        hero.appendChild(el("div", "iui-metric-label", String(s.totalLabel || "Total")));
        hero.appendChild(el("div", "iui-metric-value", (s.currency || "") + String(s.total)));
        if (s.change) {
          var d = el("span", "iui-delta", String(s.change));
          d.setAttribute("data-tone", toneOf(s.change));
          hero.appendChild(d);
        }
        root.appendChild(hero);
      }
      var list = listWrap(root);
      (s.items || s.rows || []).forEach(function (it) {
        var row = rowNode(it.label || it.name || "", it.sub || "", (it.currency || "") + String(it.value != null ? it.value : ""));
        list.appendChild(row);
      });
      pushHeight();
    }

    function renderSports(root, s) {
      root.innerHTML = "";
      if (s.title || s.league) root.appendChild(secTitle(s.title || s.league));
      var list = listWrap(root);
      (s.matches || s.games || []).forEach(function (m) {
        var score = (m.homeScore != null ? m.homeScore : "-") + " : " + (m.awayScore != null ? m.awayScore : "-");
        var sub = [m.time, m.status].filter(Boolean).join(" \u00b7 ");
        var row = el("div", "iui-row");
        var main = el("div", "iui-row-main");
        main.appendChild(el("div", "iui-row-title", String(m.home || "") + "  vs  " + String(m.away || "")));
        if (sub) main.appendChild(el("div", "iui-row-sub", sub));
        row.appendChild(main);
        row.appendChild(el("div", "iui-row-val", score));
        list.appendChild(row);
      });
      pushHeight();
    }

    function renderShopping(root, s) {
      root.innerHTML = "";
      
      var grid = el("div", "iui-shop");
      (s.products || s.items || []).forEach(function (it) {
        var card = el("div", "iui-prod");
        if (it.image) {
          var img = document.createElement("img");
          img.className = "iui-slide-img";
          img.classList.add("iui-prod-img");
          img.alt = String(it.name || it.title || "");
          img.referrerPolicy = "no-referrer";
          img.loading = "lazy";
          img.src = it.image;
          img.onerror = function () { if (img.parentNode) img.parentNode.replaceChild(el("div", "iui-prod-ph", initials(it.name)), img); };
          card.appendChild(img);
        } else {
          card.appendChild(el("div", "iui-prod-ph", initials(it.name || it.title)));
        }
        var body = el("div", "iui-prod-body");
        body.appendChild(el("div", "iui-prod-name", String(it.name || it.title || "")));
        body.appendChild(el("div", "iui-prod-price", String(it.price || "")));
        if (it.rating != null) body.appendChild(el("div", "iui-prod-sub", String(it.rating) + " \u2605" + (it.reviews ? " (" + it.reviews + ")" : "")));
        var btn = el("button", "iui-inline-btn", String(it.cta || "View"));
        btn.type = "button";
        btn.style.alignSelf = "flex-start";
        btn.addEventListener("click", function () {
          bridge.sendFollowUpMessage({ prompt: String(it.ctaPrompt || ("Tell me more about " + (it.name || it.title))) });
        });
        body.appendChild(btn);
        card.appendChild(body);
        grid.appendChild(card);
      });
      root.appendChild(grid);
      pushHeight();
    }

    function renderRestaurant(root, s) {
      root.innerHTML = "";
      
      var list = listWrap(root);
      (s.restaurants || s.places || []).forEach(function (r) {
        var row = el("div", "iui-row");
        var main = el("div", "iui-row-main");
        main.appendChild(el("div", "iui-row-title", String(r.name || "")));
        var sub = [r.cuisine, r.price, r.rating != null ? r.rating + " \u2605" : ""].filter(Boolean).join(" \u00b7 ");
        if (sub) main.appendChild(el("div", "iui-row-sub", sub));
        if (r.slots && r.slots.length) {
          var slots = el("div");
          slots.style.cssText = "display:flex;gap:6px;flex-wrap:wrap;margin-top:7px";
          r.slots.slice(0, 4).forEach(function (slot) {
            var chip = el("button", "iui-inline-btn", String(slot));
            chip.type = "button";
            chip.addEventListener("click", function () {
              bridge.sendFollowUpMessage({ prompt: "Book " + String(r.name || "") + " at " + String(slot) });
            });
            slots.appendChild(chip);
          });
          main.appendChild(slots);
        }
        row.appendChild(main);
        list.appendChild(row);
      });
      pushHeight();
    }

    function renderWriting(root, s) {
      root.innerHTML = "";
      
      var wrap = el("div", "iui-doc");
      var area = document.createElement("textarea");
      area.className = "iui-input";
      area.value = String(s.body || s.text || "");
      area.addEventListener("input", function () {
        bridge.setWidgetState({ body: area.value });
        pushHeight();
      });
      wrap.appendChild(area);
      var actions = el("div", "iui-actions");
      var copy = el("button", "iui-btn", "Copy");
      copy.type = "button";
      copy.addEventListener("click", function () { try { navigator.clipboard.writeText(area.value); } catch (e) {} });
      actions.appendChild(copy);
      var send = el("button", "iui-btn iui-btn-ghost", "Send to chat");
      send.type = "button";
      send.addEventListener("click", function () { bridge.sendFollowUpMessage({ prompt: area.value }); });
      actions.appendChild(send);
      wrap.appendChild(actions);
      root.appendChild(wrap);
      if (state && typeof state.body === "string") area.value = state.body;
      pushHeight();
    }

    function renderCode(root, s) {
      root.innerHTML = "";
      
      var wrap = el("div", "iui-codewrap");
      var pre = el("pre", "iui-code", String(s.code || ""));
      wrap.appendChild(pre);
      var copy = el("button", "iui-copybtn", "Copy");
      copy.type = "button";
      copy.addEventListener("click", function () { try { navigator.clipboard.writeText(String(s.code || "")); } catch (e) {} });
      wrap.appendChild(copy);
      root.appendChild(wrap);
      if (s.note) root.appendChild(el("div", "iui-note", String(s.note)));
      pushHeight();
    }

    function showError(err) {
      var root = document.getElementById("omb-root") || document.body;
      var box = el("div", "iui-err", "Widget error: " + String((err && err.message) || err));
      root.appendChild(box);
      pushHeight();
    }

    function boot() {
      var kind = ALIASES[spec.kind] || spec.kind;
      document.documentElement.setAttribute("data-omb-kind", kind || "html");
      if (kind === "html") {
        pushHeight();
        return;
      }
      var root = document.getElementById("omb-root");
      if (!root) {
        root = document.createElement("div");
        root.id = "omb-root";
        document.body.appendChild(root);
      }
      if (kind === "math-explorer") renderMath(root, spec);
      else if (kind === "calculator") renderCalculator(root, spec);
      else if (kind === "chart") renderChart(root, spec);
      else if (kind === "quiz") renderQuiz(root, spec);
      else if (kind === "cards" || kind === "comparison") renderCards(root, spec);
      else if (kind === "dashboard") renderDashboard(root, spec);
      else if (kind === "tasks") renderTasks(root, spec);
      else if (kind === "form") renderForm(root, spec);
      else if (kind === "diagram") renderDiagram(root, spec);
      else if (kind === "gallery") renderGallery(root, spec);
      else if (kind === "map") renderMap(root, spec);
      else if (kind === "table") renderTable(root, spec);
      else if (kind === "accordion") renderAccordion(root, spec);
      else if (kind === "actions") renderActions(root, spec);
      else if (kind === "weather") renderWeather(root, spec);
      else if (kind === "finance") renderFinance(root, spec);
      else if (kind === "sports") renderSports(root, spec);
      else if (kind === "shopping") renderShopping(root, spec);
      else if (kind === "restaurant") renderRestaurant(root, spec);
      else if (kind === "writing") renderWriting(root, spec);
      else if (kind === "code") renderCode(root, spec);
      else showError(new Error("Unknown widget kind: " + kind));
      pushHeight();
    }

    applyTheme();
    pushHeight();
    post({ type: "omb-widget-ready" });
  }

  // Widget CSS shipped inside every srcdoc (uses the injected --omb-* vars).
  var IUI_WIDGET_CSS = [
    "*,*::before,*::after{box-sizing:border-box}",
    "html,body{margin:0;padding:0}",
    "body{padding:10px 12px 14px;background:var(--omb-bg,#141414);color:var(--omb-ink,#f2f2f6);font:14px/1.5 system-ui,-apple-system,'Segoe UI',sans-serif;-webkit-font-smoothing:antialiased;overflow-wrap:anywhere}",
    ".iui-sliders{display:flex;flex-direction:column;gap:7px;margin-bottom:10px}",
    ".iui-slider{display:grid;grid-template-columns:minmax(76px,36%) 1fr minmax(52px,auto);gap:9px;align-items:center}",
    ".iui-slider-label{font:500 12.5px/1.3 system-ui,sans-serif;color:var(--omb-ink,#f2f2f6);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}",
    ".iui-slider input[type=range]{-webkit-appearance:none;appearance:none;width:100%;height:26px;background:transparent;margin:0}",
    ".iui-slider input[type=range]::-webkit-slider-runnable-track{height:4px;border-radius:99px;background:color-mix(in srgb,var(--omb-ink,#fff) 18%,transparent)}",
    ".iui-slider input[type=range]::-webkit-slider-thumb{-webkit-appearance:none;width:18px;height:18px;margin-top:-7px;border-radius:99px;background:var(--omb-accent,#7c9dff);border:2.5px solid var(--omb-bg,#141414);box-shadow:0 1px 4px rgba(0,0,0,.4)}",
    ".iui-slider input[type=range]:active::-webkit-slider-thumb{transform:scale(1.12)}",
    ".iui-slider-val{font:600 12px/1 ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--omb-accent,#7c9dff);text-align:right;white-space:nowrap}",
    ".iui-readouts{display:flex;flex-direction:column;gap:5px;margin-bottom:10px}",
    ".iui-readout{display:flex;align-items:baseline;justify-content:space-between;gap:10px;padding:7px 11px;border-radius:11px;background:var(--omb-card,#232327);border:1px solid var(--omb-border,rgba(255,255,255,.12))}",
    ".iui-readout-label{font:400 12.5px/1.3 system-ui,sans-serif;color:var(--omb-muted,#9a9aa6)}",
    ".iui-readout-value{font:700 14px/1.2 ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--omb-ink,#f2f2f6)}",
    ".iui-plotwrap{margin:2px 0 8px}",
    ".iui-plot{border-radius:12px;background:var(--omb-card,#232327);border:1px solid var(--omb-border,rgba(255,255,255,.12));padding:4px 2px}",
    ".iui-plot svg{display:block}",
    ".iui-kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(104px,1fr));gap:7px;margin-bottom:10px}",
    ".iui-kpi{display:flex;flex-direction:column;gap:3px;padding:9px 11px;border-radius:12px;background:var(--omb-card,#232327);border:1px solid var(--omb-border,rgba(255,255,255,.12))}",
    ".iui-kpi-label{font:400 11px/1.2 system-ui,sans-serif;color:var(--omb-muted,#9a9aa6);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}",
    ".iui-kpi-value{font:700 16px/1.15 ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--omb-accent,#7c9dff)}",
    ".iui-table{display:flex;flex-direction:column;gap:4px;margin-bottom:10px}",
    ".iui-trow{display:grid;grid-template-columns:minmax(70px,30%) 1fr auto;gap:8px;padding:6px 10px;border-radius:9px;background:color-mix(in srgb,var(--omb-ink,#fff) 4%,transparent);font:400 12px/1.4 system-ui,sans-serif}",
    ".iui-trow-label{color:var(--omb-muted,#9a9aa6)}",
    ".iui-trow-expr{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--omb-ink,#f2f2f6);opacity:.8}",
    ".iui-trow-value{font:700 12.5px/1.3 ui-monospace,SFMono-Regular,Menlo,monospace;color:var(--omb-accent,#7c9dff);text-align:right}",
    ".iui-actions{display:flex;gap:8px;margin-top:4px}",
    ".iui-btn{appearance:none;border:1px solid var(--omb-border,rgba(255,255,255,.12));background:var(--omb-accent,#7c9dff);color:var(--omb-bg,#141414);font:600 12.5px/1 system-ui,sans-serif;padding:9px 14px;border-radius:10px;cursor:pointer}",
    ".iui-btn:active{opacity:.78}",
    ".iui-btn-ghost{background:transparent;color:var(--omb-ink,#f2f2f6)}",
    ".iui-sm{padding:6px 10px;font-size:11.5px;border-radius:8px}",
    ".iui-pills{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:9px}",
    ".iui-pill{appearance:none;border:1px solid var(--omb-border,rgba(255,255,255,.14));background:transparent;color:var(--omb-ink,#f2f2f6);font:500 11.5px/1 system-ui,sans-serif;padding:6px 11px;border-radius:999px;cursor:pointer}",
    ".iui-pill[data-on='1']{background:color-mix(in srgb,var(--omb-accent,#7c9dff) 20%,transparent);border-color:var(--omb-accent,#7c9dff);color:var(--omb-ink,#f2f2f6)}",
    ".iui-hoverpill{font:500 11.5px/1.3 system-ui,sans-serif;color:var(--omb-ink,#f2f2f6);background:var(--omb-card,#232327);border:1px solid var(--omb-border,rgba(255,255,255,.14));border-radius:999px;padding:6px 11px;margin-top:6px}",
    ".iui-quizhead{display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:9px}",
    ".iui-score{font:600 12px/1 system-ui,sans-serif;color:var(--omb-accent,#7c9dff)}",
    ".iui-qcard{border-radius:13px;background:var(--omb-card,#232327);border:1px solid var(--omb-border,rgba(255,255,255,.12));padding:11px 12px;margin-bottom:9px}",
    ".iui-qtext{font:600 13.5px/1.45 system-ui,sans-serif;color:var(--omb-ink,#f2f2f6);margin-bottom:8px}",
    ".iui-opts{display:flex;flex-direction:column;gap:6px}",
    ".iui-opt{text-align:left;appearance:none;border:1px solid var(--omb-border,rgba(255,255,255,.14));background:color-mix(in srgb,var(--omb-ink,#fff) 4%,transparent);color:var(--omb-ink,#f2f2f6);font:400 13px/1.35 system-ui,sans-serif;padding:9px 12px;border-radius:10px;cursor:pointer}",
    ".iui-opt:not(:disabled):active{transform:scale(.98)}",
    ".iui-opt.iui-correct{border-color:#3ddc97;background:color-mix(in srgb,#3ddc97 18%,transparent);color:var(--omb-ink,#f2f2f6)}",
    ".iui-opt.iui-wrong{border-color:#ff6d80;background:color-mix(in srgb,#ff6d80 16%,transparent)}",
    ".iui-opt:disabled{cursor:default;opacity:.92}",
    ".iui-hint{font:400 12px/1.45 system-ui,sans-serif;color:var(--omb-muted,#9a9aa6);padding:8px 10px;border-radius:9px;background:color-mix(in srgb,var(--omb-ink,#fff) 5%,transparent);margin-top:8px}",
    ".iui-reveal{margin-top:8px}",
    ".iui-reveal-body{font:400 12.5px/1.5 system-ui,sans-serif;color:var(--omb-ink,#f2f2f6);padding:8px 10px;border-radius:9px;background:color-mix(in srgb,#3ddc97 10%,transparent);border:1px solid color-mix(in srgb,#3ddc97 35%,transparent)}",
    ".iui-qrow{display:flex;gap:7px;margin-top:9px;flex-wrap:wrap}",
    ".iui-cards{display:flex;flex-direction:column;gap:9px}",
    ".iui-card{border-radius:13px;background:var(--omb-card,#232327);border:1px solid var(--omb-border,rgba(255,255,255,.12));padding:11px 12px}",
    ".iui-cardtop{display:flex;align-items:center;justify-content:space-between;gap:8px}",
    ".iui-cardtitle{font:600 13.5px/1.3 system-ui,sans-serif;color:var(--omb-ink,#f2f2f6)}",
    ".iui-badge{flex:none;font:600 10px/1 system-ui,sans-serif;padding:4px 8px;border-radius:999px;background:color-mix(in srgb,var(--omb-accent,#7c9dff) 18%,transparent);color:var(--omb-accent,#7c9dff)}",
    ".iui-cardsub{margin:4px 0 0;font:400 12px/1.45 system-ui,sans-serif;color:var(--omb-muted,#9a9aa6)}",
    ".iui-fields{display:flex;flex-direction:column;gap:4px;margin-top:8px}",
    ".iui-field{display:flex;justify-content:space-between;gap:10px;font:400 12px/1.4 system-ui,sans-serif;padding:5px 9px;border-radius:8px;background:color-mix(in srgb,var(--omb-ink,#fff) 4%,transparent)}",
    ".iui-field-label{color:var(--omb-muted,#9a9aa6)}",
    ".iui-field-value{color:var(--omb-ink,#f2f2f6);font-weight:600;text-align:right}",
    ".iui-card .iui-btn{margin-top:9px}",
    // --- ChatGPT-style neutral surface system + Milestone 14 presets ---
    "html,body{background:transparent!important}",
    "body{padding:2px 0 4px;font:400 14.5px/1.55 system-ui,-apple-system,'Segoe UI',sans-serif}",
    ".iui-readout,.iui-kpi,.iui-plot,.iui-qcard,.iui-card{border-radius:14px;background:color-mix(in srgb,var(--omb-ink) 5%,var(--omb-bg));border:1px solid color-mix(in srgb,var(--omb-ink) 8%,transparent);box-shadow:none}",
    ".iui-kpi-value,.iui-readout-value,.iui-trow-value,.iui-score{color:var(--omb-ink)}",
    ".iui-slider-val{color:var(--omb-ink)}",
    ".iui-slider input[type=range]::-webkit-slider-thumb{background:var(--omb-ink);border:2.5px solid var(--omb-bg)}",
    ".iui-btn{border-radius:999px;background:var(--omb-ink);color:var(--omb-bg);border:1px solid transparent;font:600 12.5px/1 system-ui,sans-serif;padding:9px 15px}",
    ".iui-btn-ghost{background:transparent;color:var(--omb-ink);border-color:color-mix(in srgb,var(--omb-ink) 18%,transparent)}",
    ".iui-pill[data-on='1']{background:var(--omb-ink);border-color:var(--omb-ink);color:var(--omb-bg)}",
    ".iui-sec-title{font:600 15px/1.35 system-ui,sans-serif;color:var(--omb-ink);letter-spacing:-.01em;margin:0 0 10px}",
    ".iui-sec-sub{font:400 12.5px/1.5 system-ui,sans-serif;color:var(--omb-muted);margin:-6px 0 10px}",
    ".iui-note{font:400 12px/1.5 system-ui,sans-serif;color:var(--omb-muted);margin-top:9px}",
    ".iui-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}",
    ".iui-metric{border-radius:14px;border:1px solid color-mix(in srgb,var(--omb-ink) 8%,transparent);background:color-mix(in srgb,var(--omb-ink) 5%,var(--omb-bg));padding:12px 13px}",
    ".iui-metric-label{font:500 11.5px/1.3 system-ui,sans-serif;color:var(--omb-muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}",
    ".iui-metric-value{font:600 21px/1.15 system-ui,sans-serif;letter-spacing:-.01em;margin-top:4px;font-variant-numeric:tabular-nums}",
    ".iui-delta{font:600 11px/1.2 system-ui,sans-serif;margin-top:6px;display:inline-block;padding:3px 8px;border-radius:99px;background:color-mix(in srgb,#3ddc97 16%,transparent);color:#2fbf82}",
    ".iui-delta[data-tone='down']{background:color-mix(in srgb,#ff6d80 16%,transparent);color:#e2546a}",
    ".iui-delta[data-tone='flat']{background:color-mix(in srgb,var(--omb-ink) 8%,transparent);color:var(--omb-muted)}",
    ".iui-progress{height:6px;border-radius:99px;background:color-mix(in srgb,var(--omb-ink) 10%,transparent);overflow:hidden;margin:7px 0 10px}",
    ".iui-progress>i{display:block;height:100%;border-radius:99px;background:var(--omb-ink);transition:width .18s ease}",
    ".iui-task{display:flex;align-items:center;gap:10px;padding:10px 2px;border-bottom:1px solid color-mix(in srgb,var(--omb-ink) 7%,transparent);cursor:pointer;user-select:none}",
    ".iui-task:last-child{border-bottom:0}",
    ".iui-check{width:19px;height:19px;flex:none;border-radius:6px;border:1.5px solid color-mix(in srgb,var(--omb-ink) 28%,transparent);display:grid;place-items:center;color:var(--omb-bg)}",
    ".iui-check[data-done='1']{background:var(--omb-ink);border-color:var(--omb-ink)}",
    ".iui-check svg{width:12px;height:12px;display:block}",
    ".iui-task-label{font:400 13.5px/1.4 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-task[data-done='1'] .iui-task-label{color:var(--omb-muted);text-decoration:line-through}",
    ".iui-form{display:flex;flex-direction:column;gap:10px}",
    ".iui-field2{display:flex;flex-direction:column;gap:5px}",
    ".iui-field2 label{font:500 12px/1.3 system-ui,sans-serif;color:var(--omb-muted)}",
    ".iui-input{width:100%;appearance:none;border:1px solid color-mix(in srgb,var(--omb-ink) 12%,transparent);border-radius:10px;background:color-mix(in srgb,var(--omb-ink) 3%,var(--omb-bg));color:var(--omb-ink);font:400 13.5px/1.4 system-ui,sans-serif;padding:9px 11px;outline:none}",
    ".iui-input:focus{border-color:color-mix(in srgb,var(--omb-ink) 32%,transparent)}",
    "textarea.iui-input{min-height:84px;resize:vertical}",
    ".iui-json{margin-top:10px;border-radius:12px;border:1px solid color-mix(in srgb,var(--omb-ink) 8%,transparent);background:color-mix(in srgb,var(--omb-ink) 6%,var(--omb-bg));padding:10px 12px;font:400 11.5px/1.55 ui-monospace,SFMono-Regular,Menlo,monospace;white-space:pre-wrap;overflow-wrap:anywhere;color:var(--omb-ink);margin-bottom:10px}",
    ".iui-flow{display:flex;flex-direction:column;align-items:stretch;gap:0}",
    ".iui-flow-row{display:flex;gap:8px;justify-content:center;flex-wrap:wrap}",
    ".iui-node{flex:1 1 110px;max-width:190px;border-radius:12px;border:1px solid color-mix(in srgb,var(--omb-ink) 10%,transparent);background:color-mix(in srgb,var(--omb-ink) 4%,var(--omb-bg));padding:9px 10px;text-align:center}",
    ".iui-node-title{font:600 12px/1.3 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-node-sub{font:400 10.5px/1.35 system-ui,sans-serif;color:var(--omb-muted);margin-top:2px}",
    ".iui-connector{position:relative;width:1px;height:18px;background:color-mix(in srgb,var(--omb-ink) 22%,transparent);margin:0 auto}",
    ".iui-connector span{position:absolute;left:8px;top:50%;transform:translateY(-50%);font:500 10px/1 system-ui,sans-serif;color:var(--omb-muted);white-space:nowrap}",
    ".iui-slides{position:relative;border-radius:14px;overflow:hidden;border:1px solid color-mix(in srgb,var(--omb-ink) 9%,transparent);background:color-mix(in srgb,var(--omb-ink) 4%,var(--omb-bg))}",
    ".iui-slide{display:none;flex-direction:column}",
    ".iui-slide[data-on='1']{display:flex}",
    ".iui-slide-img{width:100%;height:148px;object-fit:cover;display:block}",
    ".iui-slide-ph{width:100%;height:148px;display:grid;place-items:center;font:600 22px/1 system-ui,sans-serif;color:color-mix(in srgb,var(--omb-ink) 35%,transparent);background:linear-gradient(135deg,color-mix(in srgb,var(--omb-ink) 12%,transparent),color-mix(in srgb,var(--omb-ink) 3%,transparent))}",
    ".iui-slide-body{padding:10px 12px 12px}",
    ".iui-slide-title{font:600 13.5px/1.3 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-slide-sub{font:400 12px/1.4 system-ui,sans-serif;color:var(--omb-muted);margin-top:2px}",
    ".iui-slide-nav{position:absolute;top:70px;width:30px;height:30px;border-radius:99px;border:1px solid color-mix(in srgb,var(--omb-ink) 12%,transparent);background:color-mix(in srgb,var(--omb-bg) 72%,transparent);color:var(--omb-ink);display:grid;place-items:center;cursor:pointer;font:600 14px/1 system-ui,sans-serif}",
    ".iui-slide-nav[data-dir='prev']{left:8px}",
    ".iui-slide-nav[data-dir='next']{right:8px}",
    ".iui-dots{display:flex;gap:6px;justify-content:center;padding:9px 0 2px}",
    ".iui-dot{width:6px;height:6px;border-radius:99px;background:color-mix(in srgb,var(--omb-ink) 22%,transparent)}",
    ".iui-dot[data-on='1']{width:16px;background:var(--omb-ink)}",
    ".iui-map{position:relative;height:210px;border-radius:14px;overflow:hidden;border:1px solid color-mix(in srgb,var(--omb-ink) 9%,transparent);background:radial-gradient(circle at 28% 26%,color-mix(in srgb,var(--omb-ink) 7%,transparent),transparent 62%),repeating-linear-gradient(0deg,transparent 0 23px,color-mix(in srgb,var(--omb-ink) 6%,transparent) 23px 24px),repeating-linear-gradient(90deg,transparent 0 23px,color-mix(in srgb,var(--omb-ink) 6%,transparent) 23px 24px),var(--omb-bg)}",
    ".iui-pin{position:absolute;transform:translate(-50%,-50%);display:flex;flex-direction:column;align-items:center;gap:5px}",
    ".iui-pin-dot{width:12px;height:12px;border-radius:99px;background:var(--omb-ink);border:2.5px solid var(--omb-bg);box-shadow:0 0 0 1px color-mix(in srgb,var(--omb-ink) 30%,transparent)}",
    ".iui-pin-label{font:500 10.5px/1.2 system-ui,sans-serif;color:var(--omb-ink);background:color-mix(in srgb,var(--omb-bg) 82%,transparent);padding:3px 7px;border-radius:6px;white-space:nowrap;border:1px solid color-mix(in srgb,var(--omb-ink) 9%,transparent)}",
    ".iui-tbl{width:100%;border-collapse:collapse;font:400 12.5px/1.45 system-ui,sans-serif}",
    ".iui-tbl th{font:500 11.5px/1.3 system-ui,sans-serif;color:var(--omb-muted);text-align:left;padding:8px 7px;border-bottom:1px solid color-mix(in srgb,var(--omb-ink) 10%,transparent);white-space:nowrap}",
    ".iui-tbl td{padding:9px 7px;border-bottom:1px solid color-mix(in srgb,var(--omb-ink) 7%,transparent);color:var(--omb-ink);vertical-align:top}",
    ".iui-tbl tr:last-child td{border-bottom:0}",
    ".iui-tbl td:first-child,.iui-tbl th:first-child{padding-left:2px;font-weight:500}",
    ".iui-acc details{border-bottom:1px solid color-mix(in srgb,var(--omb-ink) 8%,transparent)}",
    ".iui-acc details:last-child{border-bottom:0}",
    ".iui-acc summary{list-style:none;display:flex;align-items:center;justify-content:space-between;gap:10px;padding:12px 2px;font:500 13.5px/1.35 system-ui,sans-serif;color:var(--omb-ink);cursor:pointer}",
    ".iui-acc summary::-webkit-details-marker{display:none}",
    ".iui-acc summary:after{content:'+';color:var(--omb-muted);font:400 16px/1 system-ui,sans-serif}",
    ".iui-acc details[open] summary:after{content:'\\2013'}",
    ".iui-acc-body{padding:0 2px 12px;font:400 13px/1.6 system-ui,sans-serif;color:var(--omb-muted)}",
    ".iui-list{display:flex;flex-direction:column}",
    ".iui-row{display:flex;align-items:center;gap:10px;padding:10px 2px;border-bottom:1px solid color-mix(in srgb,var(--omb-ink) 7%,transparent)}",
    ".iui-row:last-child{border-bottom:0}",
    ".iui-row-main{flex:1;min-width:0}",
    ".iui-row-title{font:500 13.5px/1.35 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-row-sub{font:400 11.5px/1.35 system-ui,sans-serif;color:var(--omb-muted);margin-top:1px}",
    ".iui-row-val{font:600 13.5px/1.3 system-ui,sans-serif;font-variant-numeric:tabular-nums;white-space:nowrap;color:var(--omb-ink)}",
    ".iui-inline-btn{appearance:none;border:1px solid color-mix(in srgb,var(--omb-ink) 16%,transparent);background:transparent;color:var(--omb-ink);border-radius:99px;padding:6px 11px;font:500 11.5px/1 system-ui,sans-serif;cursor:pointer;white-space:nowrap}",
    ".iui-wx-main{display:flex;align-items:flex-start;gap:14px;margin-bottom:4px}",
    ".iui-wx-temp{font:600 40px/1 system-ui,sans-serif;letter-spacing:-.03em;color:var(--omb-ink)}",
    ".iui-wx-cond{font:400 13px/1.45 system-ui,sans-serif;color:var(--omb-muted);padding-top:6px}",
    ".iui-wx-hours{display:flex;gap:14px;overflow-x:auto;padding:10px 0;border-top:1px solid color-mix(in srgb,var(--omb-ink) 7%,transparent);border-bottom:1px solid color-mix(in srgb,var(--omb-ink) 7%,transparent);margin:8px 0 4px;-webkit-overflow-scrolling:touch}",
    ".iui-wx-hour{display:flex;flex-direction:column;align-items:center;gap:5px;min-width:38px;font:500 11px/1.2 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-wx-hour em{font-style:normal;color:var(--omb-muted);font-size:10.5px}",
    ".iui-shop{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}",
    ".iui-prod{border-radius:14px;border:1px solid color-mix(in srgb,var(--omb-ink) 9%,transparent);background:color-mix(in srgb,var(--omb-ink) 4%,var(--omb-bg));overflow:hidden;display:flex;flex-direction:column}",
    ".iui-prod-ph{height:88px;background:linear-gradient(135deg,color-mix(in srgb,var(--omb-ink) 11%,transparent),color-mix(in srgb,var(--omb-ink) 3%,transparent));display:grid;place-items:center;font:600 16px/1 system-ui,sans-serif;color:color-mix(in srgb,var(--omb-ink) 34%,transparent)}",
    ".iui-prod-body{padding:9px 10px 11px;display:flex;flex-direction:column;gap:4px}",
    ".iui-prod-name{font:500 12.5px/1.35 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-prod-price{font:600 13px/1.2 system-ui,sans-serif;color:var(--omb-ink)}",
    ".iui-prod-sub{font:400 11px/1.3 system-ui,sans-serif;color:var(--omb-muted)}",
    ".iui-doc textarea{min-height:130px}",
    ".iui-codewrap{position:relative;border-radius:12px;border:1px solid color-mix(in srgb,var(--omb-ink) 9%,transparent);background:color-mix(in srgb,var(--omb-ink) 6%,var(--omb-bg));overflow:hidden;margin-bottom:10px}",
    ".iui-code{margin:0;padding:11px 12px;font:400 11.5px/1.55 ui-monospace,SFMono-Regular,Menlo,monospace;overflow-x:auto;white-space:pre;color:var(--omb-ink)}",
    ".iui-copybtn{position:absolute;top:6px;right:6px;appearance:none;border:1px solid color-mix(in srgb,var(--omb-ink) 12%,transparent);background:color-mix(in srgb,var(--omb-bg) 80%,transparent);color:var(--omb-ink);border-radius:8px;padding:5px 9px;font:500 10.5px/1 system-ui,sans-serif;cursor:pointer}",
    ".iui-err{font:400 12px/1.45 system-ui,sans-serif;color:#ff6d80}",
    // Painted only while the widget's host is on screen: the parent shim
    // toggles data-omb-offscreen from one shared IntersectionObserver.
    "html[data-omb-offscreen='1'] *,html[data-omb-offscreen='1'] *::before,html[data-omb-offscreen='1'] *::after{animation-play-state:paused!important;transition:none!important}",
    "@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation:none!important;transition:none!important}}",
  ].join("");

  /** Builds the full srcdoc for one widget instance. */
  function iuiBuildSrcdoc(spec) {
    var kind = IUI_KIND_ALIASES[spec.kind] || spec.kind;
    var vars = iuiTheme.vars || {};
    var themeStyle = ":root{";
    for (var key in vars) {
      if (Object.prototype.hasOwnProperty.call(vars, key)) themeStyle += key + ":" + vars[key] + ";";
    }
    themeStyle += "}";
    var body = kind === "html" ? iuiSanitizeHtml(spec.html) : '<div id="omb-root"></div>';
    return '<!doctype html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">' +
      "<style>" + IUI_WIDGET_CSS + themeStyle + "</style>" +
      "<script>(" + iuiWidgetRuntime.toString() + ")();</scr" + "ipt>" +
      "</head><body>" + body + "</body></html>";
  }

  // ------------------------------------------------------ instance plumbing

  function iuiStateKeyFor(spec) {
    if (spec && spec.widgetId) return "ref-" + String(spec.widgetId).replace(/[^A-Za-z0-9_-]/g, "");
    return "h-" + iuiHash(JSON.stringify(spec || {}));
  }

  function iuiSafeParse(text) {
    try {
      return JSON.parse(text);
    } catch (e) {
      return {};
    }
  }

  var IUI_SKELETON_HEIGHTS = {
    "math-explorer": 240, calculator: 220, chart: 250, quiz: 260,
    cards: 190, comparison: 190, dashboard: 220, tasks: 200, form: 240,
    diagram: 240, gallery: 230, map: 220, table: 230, accordion: 200,
    actions: 180, weather: 240, finance: 220, sports: 220, shopping: 240,
    restaurant: 240, writing: 200, code: 220, html: 210
  };

  function iuiPendingHeight(text) {
    var m = /"kind"\s*:\s*"([a-z-]+)"/.exec(text || "");
    var kind = m ? m[1] : "";
    return IUI_SKELETON_HEIGHTS[kind] || 210;
  }

  function iuiShowSkeleton(block, text) {
    var skeleton = block.__ombIuiSkeleton;
    if (!skeleton) {
      skeleton = document.createElement("div");
      skeleton.className = "omb-iui-skeleton";
      skeleton.setAttribute("aria-hidden", "true");
      skeleton.innerHTML =
        '<div class="omb-iui-sk-bar"></div>' +
        '<div class="omb-iui-sk-row"></div>' +
        '<div class="omb-iui-sk-row short"></div>' +
        '<div class="omb-iui-sk-row"></div>';
      block.appendChild(skeleton);
      block.__ombIuiSkeleton = skeleton;
      block.setAttribute("data-omb-iui-pending", "1");
    }
    var height = iuiPendingHeight(text);
    if (skeleton.__ombHeight !== height) {
      skeleton.__ombHeight = height;
      skeleton.style.height = height + "px";
    }
  }

  function iuiHideSkeleton(block) {
    var skeleton = block.__ombIuiSkeleton;
    if (skeleton) {
      try { skeleton.remove(); } catch (e) {}
      block.__ombIuiSkeleton = null;
    }
    block.removeAttribute("data-omb-iui-pending");
  }

  /** Extract the html field out of a still-streaming intelligence-ui JSON. */
  function iuiPartialHtml(text) {
    var m = /"html"\s*:\s*"/.exec(text || "");
    if (!m) return "";
    var raw = text.slice(m.index + m[0].length);
    var out = "";
    for (var i = 0; i < raw.length; i += 1) {
      var ch = raw[i];
      if (ch === '"') break;
      if (ch !== "\\") { out += ch; continue; }
      var next = raw[i + 1];
      if (next === undefined) break;
      if (next === "n") { out += "\n"; i += 1; continue; }
      if (next === "t") { out += "\t"; i += 1; continue; }
      if (next === "r") { out += "\r"; i += 1; continue; }
      if (next === "u") {
        var hex = raw.slice(i + 2, i + 6);
        if (hex.length < 4) break;
        var code = parseInt(hex, 16);
        if (isNaN(code)) break;
        out += String.fromCharCode(code);
        i += 5;
        continue;
      }
      out += next;
      i += 1;
    }
    return out;
  }

  function iuiProgressiveHtml(block, markup) {
    if (block.__ombIuiSkeleton) iuiHideSkeleton(block);
    var state = block.__ombIuiProgressive;
    if (!state) {
      var host = document.createElement("div");
      host.className = "omb-iui-host";
      host.setAttribute("data-omb-progressive", "1");
      var body = document.createElement("div");
      body.className = "omb-iui-body";
      var frame = document.createElement("iframe");
      frame.className = "omb-iui-frame";
      frame.setAttribute("sandbox", "allow-scripts allow-forms");
      frame.setAttribute("title", "Widget preview");
      body.appendChild(frame);
      host.appendChild(body);
      block.appendChild(host);
      block.setAttribute("data-omb-widget-active", "1");
      block.setAttribute("data-omb-iui-kind", "html");
      state = block.__ombIuiProgressive = { host: host, body: body, frame: frame };
    }
    var doc = '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">' +
      "<style>html,body{margin:0;padding:0;background:transparent;color:#e8e8ea;" +
      "font:400 13px/1.45 system-ui,-apple-system,sans-serif}*{box-sizing:border-box}</style>" +
      "</head><body>" + markup + "</body></html>";
    if (state.frame.__ombDoc !== doc) {
      state.frame.__ombDoc = doc;
      state.frame.srcdoc = doc;
    }
  }

  function iuiClearProgressive(block) {
    var state = block.__ombIuiProgressive;
    if (!state) return;
    try { state.host.remove(); } catch (e) {}
    block.__ombIuiProgressive = null;
    block.removeAttribute("data-omb-widget-active");
    block.removeAttribute("data-omb-iui-kind");
  }

  function iuiUpgrade(block, spec, codeText) {
    if (block.__ombIuiSkeleton) iuiHideSkeleton(block);
    if (block.__ombIuiProgressive) iuiClearProgressive(block);
    var key = iuiHash(codeText);
    var existing = IUI_INSTANCES.get(block);
    if (existing) {
      if (existing.key === key && existing.host.isConnected) return;
      iuiUnwatchVisibility(existing);
      try { existing.host.remove(); } catch (e) {}
    }
    var title = String((spec && (spec.title || spec.location)) || "Interactive widget").slice(0, 80);
    var host = document.createElement("div");
    host.className = "omb-iui-host";
    host.innerHTML =
      '<div class="omb-iui-head">' +
      '<span class="omb-iui-icon">' + IUI_SVG_ICON + "</span>" +
      '<span class="omb-iui-title"></span>' +
      '<span class="omb-iui-actions">' +
      '<button type="button" data-act="code" title="Code" aria-label="Show source">' + IUI_SVG_CODE + "</button>" +
      '<button type="button" data-act="reset" title="Reset" aria-label="Reset widget">' + IUI_SVG_RESET + "</button>" +
      '<button type="button" data-act="expand" title="Expand" aria-label="Expand widget">' + IUI_SVG_EXPAND + "</button>" +
      "</span></div>" +
      '<div class="omb-iui-body"><div class="omb-iui-load"><span class="omb-iui-spin"></span><span>Loading widget…</span></div></div>';
    host.querySelector(".omb-iui-title").textContent = title;
    var frame = document.createElement("iframe");
    frame.className = "omb-iui-frame";
    frame.setAttribute("sandbox", "allow-scripts allow-forms");
    frame.setAttribute("title", title);
    var bodyEl = host.querySelector(".omb-iui-body");
    bodyEl.appendChild(frame);
    block.appendChild(host);
    block.setAttribute("data-omb-widget-active", "1");
    block.setAttribute("data-omb-iui-key", key);
    block.setAttribute("data-omb-iui-kind", String((spec && spec.kind) || ""));
    var inst = {
      key: key,
      block: block,
      host: host,
      frame: frame,
      bodyEl: bodyEl,
      title: title,
      specRef: spec,
      spec: null,
      state: {},
      stateKey: iuiStateKeyFor(spec),
      mounted: false
    };
    IUI_INSTANCES.set(block, inst);
    if (IUI_INSTANCES_BY_WINDOW) {
      try {
        IUI_INSTANCES_BY_WINDOW.set(frame.contentWindow, inst);
      } catch (e) {
      }
    }

    host.addEventListener("click", function (event) {
      var button = event.target && event.target.closest ? event.target.closest("button[data-act]") : null;
      if (!button) return;
      event.preventDefault();
      event.stopPropagation();
      var act = button.getAttribute("data-act");
      if (act === "code") {
        var on = block.getAttribute("data-omb-code") === "1";
        block.setAttribute("data-omb-code", on ? "0" : "1");
        button.setAttribute("data-on", on ? "0" : "1");
      } else if (act === "reset") {
        inst.mounted = false;
        inst.frame.style.height = "220px";
        iuiLoad(inst);
      } else if (act === "expand") {
        iuiFullscreen(inst);
      }
    });

    // A widget that appears after a theme switch must not render with the old
    // palette just because the throttled theme pass has not run yet.
    iuiThemeForce = true;
    iuiRefreshTheme();
    iuiLoad(inst);
    iuiWatchVisibility(inst);
  }

  function iuiLoad(inst) {
    // A reload (Reset) may keep the same measured height but starts from the
    // 220px placeholder, so the next resize message must be allowed to write.
    inst.__ombHeight = 0;
    inst.bodyEl.innerHTML =
      '<div class="omb-iui-load"><span class="omb-iui-spin"></span><span>Loading widget…</span></div>';
    inst.bodyEl.appendChild(inst.frame);
    var base = inst.specRef || {};
    var resolve;
    if (base.widgetId && !base.kind) {
      resolve = call("widget.get", [String(base.widgetId)]).then(function (record) {
        if (!record || !record.kind) throw new Error("Widget " + base.widgetId + " is not registered on this device.");
        var merged = {};
        for (var k in record) merged[k] = record[k];
        if (base.title) merged.title = base.title;
        return merged;
      });
    } else {
      resolve = Promise.resolve(base);
    }
    resolve.then(function (full) {
      var kind = IUI_KIND_ALIASES[full.kind] || full.kind;
      inst.spec = full;
      inst.kind = kind;
      inst.title = String(full.title || inst.title || "Interactive widget").slice(0, 80);
      inst.stateKey = iuiStateKeyFor(full);
      inst.block.setAttribute("data-omb-iui-kind", kind);
      inst.host.querySelector(".omb-iui-title").textContent = inst.title;
      inst.frame.setAttribute("title", inst.title);
      var statePromise = call("widget.getState", [inst.stateKey]).then(function (s) {
        return s && typeof s === "object" && !Array.isArray(s) ? s : {};
      }).catch(function () {
        try {
          return iuiSafeParse(localStorage.getItem("omb-iui-state:" + inst.stateKey) || "{}");
        } catch (e) {
          return {};
        }
      });
      statePromise.then(function (st) {
        inst.state = st;
        inst.frame.srcdoc = iuiBuildSrcdoc(full);
      }).catch(function (err) {
        iuiShowError(inst, err);
      });
    }).catch(function (err) {
      iuiShowError(inst, err);
    });
  }

  function iuiShowError(inst, err) {
    var reason = String((err && err.message) || err);
    inst.bodyEl.innerHTML = "";
    var box = document.createElement("div");
    box.className = "omb-iui-err";
    box.textContent = "Widget failed to load: " + reason + " ";
    var fix = document.createElement("button");
    fix.type = "button";
    fix.className = "iui-btn iui-sm";
    fix.textContent = "Ask the bot to fix";
    fix.addEventListener("click", function (event) {
      event.preventDefault();
      var specText = "";
      try { specText = JSON.stringify(inst.specRef || {}).slice(0, 1400); } catch (e) {}
      iuiFollowUp("这个 Intelligence UI 渲染失败：" + reason + "。原 spec：" + specText +
        " 请检查 JSON、kind 和必填字段，修正后重新输出一个能正常渲染的版本。");
    });
    inst.bodyEl.appendChild(box);
    inst.bodyEl.appendChild(fix);
    inst.bodyEl.appendChild(inst.frame);
    inst.frame.style.height = "0px";
  }

  function iuiSendInit(inst) {
    iuiPost(inst, {
      type: "omb-widget-init",
      spec: inst.spec,
      state: inst.state || {},
      theme: iuiTheme
    });
  }

  function iuiFollowUp(prompt) {
    try {
      var box = document.getElementById("omb-lightbox");
      if (box && box.classList.contains("omb-open") && typeof box.closeOmbLightbox === "function") {
        box.closeOmbLightbox();
      }
    } catch (e) {
    }
    if (!setComposerText(String(prompt || ""))) return;
    setTimeout(function () {
      try {
        var button = sendButton();
        if (button && !button.disabled) button.click();
      } catch (e) {
      }
    }, 460);
  }

  function iuiFullscreen(inst) {
    var box = lightbox();
    var stage = box.querySelector(".omb-lb-stage");
    box.querySelector(".omb-lb-caption").textContent = inst.title;
    inst.__returnTo = inst.host.parentNode;
    // Moving an iframe node reloads its document; only move when needed and
    // re-run the init handshake afterwards so the fresh document renders.
    if (inst.host.parentNode !== stage) {
      stage.appendChild(inst.host);
      inst.host.classList.add("omb-iui-full");
      setTimeout(function () {
        if (!inst.spec) return;
        iuiPost(inst, { type: "omb-widget-init", spec: inst.spec, state: inst.state || {}, theme: iuiTheme });
        iuiPost(inst, { type: "omb-widget-fs", on: true });
      }, 380);
    }
    box.classList.add("omb-open");
    box.style.pointerEvents = "auto";
    box.setAttribute("data-omb-widget-fs", "1");
    box.__ombRestore = function () {
      box.__ombRestore = null;
      var parent = inst.__returnTo || inst.block;
      if (inst.host.parentNode !== parent) {
        try {
          parent.appendChild(inst.host);
        } catch (e) {
        }
        inst.host.classList.remove("omb-iui-full");
        setTimeout(function () {
          if (!inst.spec) return;
          iuiPost(inst, { type: "omb-widget-init", spec: inst.spec, state: inst.state || {}, theme: iuiTheme });
          iuiPost(inst, { type: "omb-widget-fs", on: false });
        }, 380);
      }
      box.removeAttribute("data-omb-widget-fs");
      iuiPost(inst, { type: "omb-widget-fs", on: false });
    };
    iuiPost(inst, { type: "omb-widget-fs", on: true });
  }

  function iuiHandleMessage(event) {
    if (event.source === window || event.source === null) return;
    var inst = null;
    if (IUI_INSTANCES_BY_WINDOW) {
      try {
        inst = IUI_INSTANCES_BY_WINDOW.get(event.source) || null;
      } catch (e) {
        inst = null;
      }
    }
    if (!inst) {
      // Fallback for senders we did not index (older instances, odd frames).
      iuiEachInstance(function (candidate) {
        if (!inst && candidate.frame.contentWindow === event.source) inst = candidate;
      });
    }
    if (!inst) return;
    var m = event.data || {};
    if (m.type === "omb-widget-ready") {
      inst.mounted = true;
      try {
        var loader = inst.bodyEl.querySelector(".omb-iui-load");
        if (loader) loader.remove();
      } catch (e) {
      }
      if (inst.__ombVisible === false) {
        // Mounted while scrolled out of view: pause before the first paint.
        iuiPost(inst, { type: "omb-widget-visibility", visible: false });
      }
      iuiSendInit(inst);
    } else if (m.type === "omb-widget-resize") {
      if (!inst.mounted || inst.host.classList.contains("omb-iui-full")) return;
      var h = Math.round(Number(m.height) || 0);
      if (h <= 0) return;
      h = Math.max(100, Math.min(1000, h));
      // ResizeObserver inside the widget can fire several times for one
      // layout change; only touch the frame height when the integer changed
      // (a style write here invalidates layout for the whole message list).
      if (h !== inst.__ombHeight) {
        inst.__ombHeight = h;
        inst.frame.style.height = h + "px";
      }
    } else if (m.type === "omb-widget-state") {
      inst.state = (m.state && typeof m.state === "object") ? m.state : {};
      // Widgets can emit state at high frequency (animation loops); coalesce
      // persistence to one write per 400ms while keeping the latest value.
      if (!inst.__stateTimer) {
        inst.__stateTimer = setTimeout(function () {
          inst.__stateTimer = 0;
          try {
            localStorage.setItem("omb-iui-state:" + inst.stateKey, JSON.stringify(inst.state));
          } catch (e) {
          }
          void call("widget.saveState", [inst.stateKey, inst.state]).catch(function () {});
        }, 400);
      }
    } else if (m.type === "omb-widget-followup") {
      iuiFollowUp(m.prompt);
    } else if (m.type === "omb-widget-fullscreen") {
      iuiFullscreen(inst);
    } else if (m.type === "omb-widget-theme-req") {
      iuiPost(inst, { type: "omb-widget-theme", theme: iuiTheme });
    }
  }

  // ------------------------------------------------------------- scanning
  //
  // A scan pass used to re-read every code block in the thread. During a
  // streaming reply only the one fence being written changes, so the mutation
  // observer now queues the exact blocks it touched (iuiMutationSweep) and a
  // queued pass visits just those. A full-document pass still runs on boot and
  // as a slow safety net (IUI_SCAN_SWEEP_MS), which keeps static threads and
  // anything a mutation record cannot express correct.
  var iuiScanTimer = 0;
  var iuiScanDeferred = false;
  var iuiScanNeedsFull = true;
  var iuiScanQueue = [];
  var iuiScanQueueCount = 0;
  var iuiLastFullScan = 0;
  var IUI_SCAN_SWEEP_MS = 4000;
  var IUI_SCAN_QUEUE_MAX = 240;

  function iuiQueueBlock(block) {
    if (!block || block.nodeType !== 1 || block.__ombIuiQueued) return;
    if (!block.matches || !block.matches('[data-look="code-block"]')) return;
    block.__ombIuiQueued = true;
    iuiScanQueue.push(block);
    iuiScanQueueCount += 1;
    // Most of the thread changed at once (thread switch, re-render): one full
    // pass is cheaper than hundreds of per-block callbacks.
    if (iuiScanQueueCount > IUI_SCAN_QUEUE_MAX) iuiScanNeedsFull = true;
  }

  function iuiScheduleScan(block) {
    if (block && OMB_PERF.scanCandidates) iuiQueueBlock(block);
    else iuiScanNeedsFull = true;
    if (iuiScanTimer) return;
    iuiScanTimer = setTimeout(function () {
      iuiScanTimer = 0;
      if (document.hidden) {
        // The page cannot be seen; the visibility handler re-schedules one
        // pass when it comes back instead of scanning a hidden document.
        iuiScanDeferred = true;
        return;
      }
      iuiScan();
    }, 180);
  }

  /** Queue exactly the code blocks a mutation batch touched. */
  function iuiMutationSweep(records) {
    if (!OMB_PERF.scanCandidates) {
      iuiScheduleScan();
      return;
    }
    var found = false;
    for (var i = 0; i < records.length; i += 1) {
      var record = records[i];
      var node = record.target;
      if (node && node.nodeType !== 1) node = node.parentElement;
      var block = node && node.closest ? node.closest('[data-look="code-block"]') : null;
      if (block) {
        iuiQueueBlock(block);
        found = true;
        continue;
      }
      var added = record.addedNodes;
      if (!added || !added.length) continue;
      for (var j = 0; j < added.length; j += 1) {
        var child = added[j];
        if (!child || child.nodeType !== 1) continue;
        if (child.matches && child.matches('[data-look="code-block"]')) {
          iuiQueueBlock(child);
          found = true;
        } else if (child.querySelectorAll) {
          var inner = child.querySelectorAll('[data-look="code-block"]');
          for (var k = 0; k < inner.length; k += 1) {
            iuiQueueBlock(inner[k]);
            found = true;
          }
        }
      }
    }
    if (found) iuiScheduleScan();
  }

  function iuiScan() {
    try {
      if (document.hidden) {
        iuiScanDeferred = true;
        return;
      }
      var blocks;
      if (iuiScanNeedsFull || !OMB_PERF.scanCandidates) {
        // A full pass covers everything the queue held: clear the queued
        // markers too, or a block queued just before the sweep would stay
        // flagged and its later mutations would never be scanned.
        for (var f = 0; f < iuiScanQueue.length; f += 1) iuiScanQueue[f].__ombIuiQueued = false;
        iuiScanNeedsFull = false;
        iuiScanQueue.length = 0;
        iuiScanQueueCount = 0;
        iuiLastFullScan = Date.now();
        blocks = document.querySelectorAll('[data-look="code-block"]');
      } else {
        blocks = iuiScanQueue;
        iuiScanQueue = [];
        iuiScanQueueCount = 0;
        for (var q = 0; q < blocks.length; q += 1) blocks[q].__ombIuiQueued = false;
      }
      for (var i = 0; i < blocks.length; i += 1) {
        var block = blocks[i];
        // Queued nodes may have left the document before the pass ran.
        if (!block.isConnected) continue;
        // The shipped ChatMarkdown renderer emits a bare <pre> for fences
        // whose language it cannot highlight (intelligence-ui and friends),
        // so a <code> child must never be required: fall back to the <pre>.
        var code = block.querySelector("pre code") || block.querySelector("code");
        var pre = code ? null : block.querySelector("pre");
        var text = code ? code.textContent || "" : pre ? pre.textContent || "" : "";
        if (!text) continue;
        // Parsing every code block on every pass made a long thread expensive
        // while a reply streamed: only the fence being written changes, so the
        // normalized result is cached per block and reused until the text does.
        var cached = block.__ombIuiScan;
        var spec;
        var looksIui;
        if (cached && cached.text === text) {
          spec = cached.spec;
          looksIui = cached.looksIui;
        } else {
          spec = iuiNormalize(text);
          if (!spec) spec = iuiAutoHtml(text);
          looksIui = /^\s*\{\s*"type"\s*:\s*"intelligence-ui"/.test(text);
          block.__ombIuiScan = { text: text, spec: spec, looksIui: looksIui };
        }
        var inst = IUI_INSTANCES.get(block);
        if (cached && cached.text === text && !spec && !looksIui && !inst &&
            !block.__ombIuiSkeleton && !block.__ombIuiProgressive) {
          // Plain code that was already inspected: nothing left to do.
          continue;
        }
        // Streaming Intelligence UI: reserve the widget's space the moment the
        // fence starts, so half-written JSON never flashes as code and the chat
        // does not jump when the finished widget appears. For kind html the
        // markup that already arrived renders live.
        var streamingNow = false;
        if (!spec && looksIui) {
          try { streamingNow = Boolean(block.closest("[data-streaming]")); } catch (e) {}
          var pendingAt = block.__ombIuiPendingAt || 0;
          if (streamingNow || Date.now() - pendingAt < 1600) {
            block.__ombIuiPendingAt = pendingAt || Date.now();
            var partialMarkup = iuiPartialHtml(text);
            if (partialMarkup.length > 40 && /"kind"\s*:\s*"html"/.test(text)) {
              iuiProgressiveHtml(block, partialMarkup);
            } else {
              iuiShowSkeleton(block, text);
            }
            if (block.__ombIuiText !== text) {
              block.__ombIuiText = text;
              block.__ombIuiAt = Date.now();
            }
            iuiScheduleScan(block);
            continue;
          }
          // Streaming finished but the JSON never became a valid widget:
          // drop the placeholder and fall back to the plain code block.
          block.__ombIuiPendingAt = 0;
          if (block.__ombIuiSkeleton) iuiHideSkeleton(block);
          if (block.__ombIuiProgressive) iuiClearProgressive(block);
        }
        if (!looksIui) {
          if (block.__ombIuiSkeleton) iuiHideSkeleton(block);
          if (block.__ombIuiProgressive) iuiClearProgressive(block);
        }
        if (!spec) {
          // A previously upgraded block whose content changed to non-widget
          // code: tear the widget down and return the plain code block.
          if (inst) {
            iuiUnwatchVisibility(inst);
            try { inst.host.remove(); } catch (e) {}
            IUI_INSTANCES.delete(block);
            block.removeAttribute("data-omb-widget-active");
            block.removeAttribute("data-omb-iui-key");
            block.removeAttribute("data-omb-code");
          }
          continue;
        }
        if (inst && inst.key === iuiHash(text)) {
          // React may have dropped our appended host on re-render.
          if (!inst.host.isConnected) {
            block.appendChild(inst.host);
          } else if (inst.host.parentNode !== block && inst.host.parentNode) {
            // Fullscreen: host lives in the lightbox stage; nothing to do.
          }
          continue;
        }
        if (inst) {
          // Content changed: dispose and re-upgrade below.
          iuiUnwatchVisibility(inst);
          try { inst.host.remove(); } catch (e) {}
          IUI_INSTANCES.delete(block);
          block.removeAttribute("data-omb-widget-active");
        }
        // Upgrade as soon as the payload is complete JSON, even while the
        // reply is still streaming: iuiNormalize already rejects half-written
        // JSON, and gating on [data-streaming] only delayed the widget until
        // the very end of the response.
        var now = Date.now();
        if (block.__ombIuiText !== text) {
          block.__ombIuiText = text;
          block.__ombIuiAt = now;
          // A single mutation pass only records the text; schedule the pass
          // that actually upgrades static blocks (no further mutations may
          // ever arrive for an already-finished message).
          iuiScheduleScan(block);
          continue;
        }
        if (now - block.__ombIuiAt < 160) {
          // The payload just settled; one more pass after the short debounce
          // completes the upgrade. Re-queue it: with candidate scanning no
          // other mutation may ever touch this finished block again.
          iuiScheduleScan(block);
          continue;
        }
        iuiUpgrade(block, spec, text);
      }
    } catch (e) {
    }
  }

  function installIuiObservers() {
    try {
      var observer = new MutationObserver(function (records) {
        // iuiScanTimer: queue the code blocks this batch actually touched.
        iuiMutationSweep(records);
      });
      observer.observe(document.documentElement, {
        subtree: true,
        childList: true,
        characterData: true,
      });
    } catch (e) {
    }
    window.addEventListener("message", iuiHandleMessage, false);
    document.addEventListener("visibilitychange", function () {
      if (document.hidden) return;
      if (iuiScanDeferred) {
        iuiScanDeferred = false;
        iuiScheduleScan();
      }
    });
    setTimeout(iuiScan, 700);
    setTimeout(iuiScan, 2200);
  }

  /** Verification hooks (CDP-driven; never used by the app itself). */
  window.__ombIuiInject = function (blocks, opts) {
    try {
      opts = opts || {};
      var wrap = document.createElement("div");
      wrap.setAttribute("data-omb-test", "1");
      wrap.setAttribute("data-look", "message-bot");
      // Mirror the shipped ChatMarkdown renderer exactly: an unhighlightable
      // fence is a bare <pre> with no <code> child, and [data-streaming] only
      // exists while the reply is still being written.
      var html = '<div><div data-chat-bubble="simple" data-reply-bubble><div><div class="chat-md" data-look="bot-text" data-omb-test="1"' +
        (opts.streaming ? ' data-streaming="1"' : "") +
        '><p>Simulated reply for Milestone 13 verification.</p>';
      (blocks || []).forEach(function (entry) {
        html += '<div data-look="code-block" class="chat-code-block"><div data-code-plate></div>' +
          '<pre class="text-[13px] leading-5 px-3 py-2 text-ink-secondary overflow-x-auto">' +
          iuiEscapeHtml(entry.code) + "</pre></div>";
      });
      html += "</div></div></div></div>";
      wrap.innerHTML = html;
      var column = document.querySelector(".chat-column") || document.body;
      column.appendChild(wrap);
      iuiScheduleScan();
      return true;
    } catch (e) {
      return false;
    }
  };
  window.__ombIuiCleanup = function () {
    try {
      document.querySelectorAll('[data-omb-test="1"]').forEach(function (node) { node.remove(); });
      iuiScanNeedsFull = true;
      iuiScan();
      return true;
    } catch (e) {
      return false;
    }
  };
  window.__ombIuiState = function () {
    var out = { activeBlocks: document.querySelectorAll("[data-omb-widget-active]").length, widgets: [], offscreenWidgets: 0 };
    document.querySelectorAll(".omb-iui-host").forEach(function (host) {
      var block = host.closest('[data-look="code-block"]');
      var frame = host.querySelector("iframe");
      var paused = Boolean(host.__ombInst && host.__ombInst.__ombVisible === false);
      if (paused) out.offscreenWidgets += 1;
      out.widgets.push({
        kind: block ? block.getAttribute("data-omb-iui-kind") : "",
        title: (host.querySelector(".omb-iui-title") || {}).textContent || "",
        height: frame ? frame.style.height : "",
        fullscreen: host.classList.contains("omb-iui-full"),
        paused: paused
      });
    });
    out.lightboxOpen = Boolean(document.getElementById("omb-lightbox") &&
      document.getElementById("omb-lightbox").classList.contains("omb-open"));
    out.theme = iuiTheme.dark ? "dark" : "light";
    return out;
  };
  window.__ombIuiRescan = function () {
    // Verification hook: force the whole-document pass even though runtime
    // scanning is candidate-based.
    iuiScanNeedsFull = true;
    iuiScan();
    return window.__ombIuiState();
  };

  // IUI_HOST_CSS is declared after the IIFE's first installMobileCss() call,
  // so re-run the injection here to add the widget stylesheet immediately.
  installMobileCss();


  // ------------------------------------------------------------ system bars

  function cssColorToHex(value) {
    var text = String(value || "").trim();
    if (!text) return null;
    if (text.charAt(0) === "#") return text.length === 4 || text.length === 7 || text.length === 9 ? text : null;
    var m = /rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/i.exec(text);
    if (!m) return null;
    var hex = "#";
    for (var i = 1; i <= 3; i += 1) {
      var part = parseInt(m[i], 10).toString(16);
      hex += part.length < 2 ? "0" + part : part;
    }
    return hex;
  }

  var lastBarsSignature = "";
  var barsForce = true;
  var lastBarsSync = 0;
  function syncSystemBars() {
    try {
      if (!native.setSystemBars) return;
      var nowBars = Date.now();
      // The back-state pass used to call this twice (rate-limited, then
      // unconditionally), which defeated the limit and re-resolved two
      // computed styles every pass. One call, one 800 ms budget; a theme
      // switch still forces through via barsForce.
      if (OMB_PERF.singleBarsSync && !barsForce && nowBars - lastBarsSync < 800) return;
      lastBarsSync = nowBars;
      barsForce = false;
      var cs = getComputedStyle(document.documentElement);
      var body = getComputedStyle(document.body);
      var app = (cs.getPropertyValue("--color-app") || "").trim() || body.backgroundColor;
      var hex = cssColorToHex(app) || "#141414";
      var scheme = (cs.getPropertyValue("--code-color-scheme") || "").toLowerCase();
      var light = scheme.indexOf("light") >= 0;
      var signature = hex + "|" + (light ? "1" : "0");
      if (signature === lastBarsSignature) return;
      lastBarsSignature = signature;
      native.setSystemBars(hex, light);
    } catch (e) {
    }
  }

  // ------------------------------------------------------- team-map helper

  function markShowScreensToggle() {
    try {
      var buttons = document.querySelectorAll("main button");
      for (var i = 0; i < buttons.length; i += 1) {
        var text = (buttons[i].textContent || "").trim();
        var title = (buttons[i].getAttribute("title") || "").trim();
        if (/show screens/i.test(text) || /show screens/i.test(title) || /显示屏幕/.test(text)) {
          if (buttons[i].getAttribute("data-omb-hide") !== "1") buttons[i].setAttribute("data-omb-hide", "1");
        }
      }
    } catch (e) {
    }
  }

  function applyTeamMapLayout() {
    try {
      var world = document.querySelector("[data-canvas-world]");
      var viewport = world ? world.parentElement : null;
      if (!world || !viewport || window.innerWidth > 700) {
        if (viewport) {
          if (viewport.hasAttribute("data-omb-team-fit")) viewport.removeAttribute("data-omb-team-fit");
        }
        if (window.__ombTeamRendering) {
          window.__ombTeamRendering = false;
          try { if (native.setTeamMapRendering) native.setTeamMapRendering(false); } catch (e) {}
        }
        return;
      }
      // Only the team map needs the "show screens" control hidden; this ran a
      // main-wide button scan on every back-state pass even in a chat thread.
      markShowScreensToggle();
      if (!window.__ombTeamRendering) {
        window.__ombTeamRendering = true;
        try { if (native.setTeamMapRendering) native.setTeamMapRendering(true); } catch (e) {}
      }
      var sections = world.querySelectorAll(":scope > section[data-team-key]");
      if (!sections.length) return;
      var minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
      for (var i = 0; i < sections.length; i += 1) {
        var el = sections[i];
        var x = el.offsetLeft;
        var y = el.offsetTop;
        var w = el.offsetWidth;
        var h = el.offsetHeight;
        if (!(w > 0 && h > 0)) continue;
        minX = Math.min(minX, x);
        minY = Math.min(minY, y);
        maxX = Math.max(maxX, x + w);
        maxY = Math.max(maxY, y + h);
      }
      if (!isFinite(minX) || !isFinite(minY)) return;
      var vw = viewport.clientWidth || window.innerWidth;
      var vh = Math.max(240, (viewport.clientHeight || window.innerHeight) - 96);
      var bw = Math.max(1, maxX - minX);
      var bh = Math.max(1, maxY - minY);
      var pad = 16;
      var scale = Math.min(1, (vw - pad * 2) / bw, (vh - pad * 2) / bh);
      scale = Math.max(0.32, scale);
      var tx = (vw - bw * scale) / 2 - minX * scale;
      var ty = (vh - bh * scale) / 2 - minY * scale;
      var fit = "translate(" + tx.toFixed(2) + "px," + ty.toFixed(2) + "px) scale(" + scale.toFixed(4) + ")";
      if (world.style.getPropertyValue("--omb-tm-fit") !== fit) {
        world.style.setProperty("--omb-tm-fit", fit);
        if (native.redraw) {
          try {
            native.redraw();
            setTimeout(function () { try { native.redraw(); } catch (e) {} }, 220);
            setTimeout(function () { try { native.redraw(); } catch (e) {} }, 1200);
          } catch (e) {
          }
        }
      }
      if (viewport.getAttribute("data-omb-team-fit") !== "1") viewport.setAttribute("data-omb-team-fit", "1");
      window.__ombTeamFit = { scale: scale, tx: tx, ty: ty, count: sections.length };
    } catch (e) {
    }
  }

  // ------------------------------------------------------------- back stack

  // Chat content is never a Back target: overlays, menus and panels that can
  // own the gesture live outside message rows. Skipping those candidates also
  // avoids forcing layout of content-visibility-skipped rows just to read the
  // rect of a copy/widget button that is scrolled out of view.
  function insideChatMessage(el) {
    try {
      return Boolean(el && el.closest && el.closest("[data-look=message-bot]"));
    } catch (e) {
      return false;
    }
  }

  function visible(el) {
    if (!el) return false;
    var rect = el.getBoundingClientRect();
    if (rect.width < 2 || rect.height < 2) return false;
    var cs = getComputedStyle(el);
    return cs.display !== "none" && cs.visibility !== "hidden" && Number(cs.opacity || 1) > 0.05;
  }

  function openDetails() {
    var all = document.querySelectorAll("details[open]");
    var out = [];
    var vh = window.innerHeight || 0;
    for (var i = 0; i < all.length; i += 1) {
      if (!backVisible(all[i])) continue;
      // Only an on-screen disclosure owns the back gesture. Widget accordions
      // anywhere in a long conversation used to swallow every Back press.
      var r = all[i].getBoundingClientRect();
      if (r.height > 0 && r.bottom > 48 && r.top < vh - 48) out.push(all[i]);
    }
    return out;
  }

  function sidebarOpen() {
    var aside = document.querySelector("aside[data-sidebar]");
    return backVisible(aside) && aside.hasAttribute("data-sidebar-root") &&
      getComputedStyle(aside).position === "absolute";
  }

  function backButton(page) {
    var explicit = backControl(page, backSelectors);
    if (explicit) return explicit;
    var buttons = page.querySelectorAll("header button,[data-look=chathead] button");
    var toggle = sidebarToggle();
    for (var i = 0; i < buttons.length; i += 1) {
      var button = buttons[i];
      if (!backVisible(button) || button === toggle) continue;
      if (button.querySelector("svg.lucide-arrow-left,svg.lucide-chevron-left")) return button;
    }
    return null;
  }

  var backToggleCache = null;
  /** Cheap re-validation of the cached sidebar toggle (2 layout reads). */
  function cachedToggleStillValid() {
    var el = backToggleCache;
    if (!el || !el.isConnected || !el.getBoundingClientRect) return false;
    if (!backVisible(el)) return false;
    var label = el.getAttribute("aria-label") || "";
    if (/open (?:the )?(?:bot|chat) list/i.test(label)) return true;
    var svg = el.querySelector("svg");
    var cls = svg ? svg.getAttribute("class") || "" : "";
    if (!/lucide-menu\b/.test(cls)) return false;
    return el.getBoundingClientRect().left < 80;
  }

  function sidebarToggle() {
    // refreshBackState asks twice per pass (once through backButton, once for
    // the sidebar fallback) and this used to be two full "every button on the
    // page" scans with a rect + computed style per candidate. The drawer
    // button does not change between passes, so remember it.
    if (OMB_PERF.controlCache && backToggleCache && cachedToggleStillValid()) return backToggleCache;
    backToggleCache = null;
    var found = null;
    var drawerButton = backControl(document, "button[aria-expanded]:has(>svg.lucide-menu):has(>svg.lucide-chevron-left)");
    if (drawerButton) found = drawerButton;
    if (!found) {
      var buttons = document.querySelectorAll("header button,[data-look=chathead] button,button");
      var isBotList = function (label) {
        return /open (?:the )?(?:bot|chat) list/i.test(label) || /机器人列表|机器人列表|会话列表/.test(label);
      };
      for (var i = 0; i < buttons.length; i += 1) {
        if (!buttons[i] || insideChatMessage(buttons[i])) continue;
        if (!backVisible(buttons[i])) continue;
        var label = buttons[i].getAttribute("aria-label") || "";
        if (isBotList(label)) { found = buttons[i]; break; }
        var svg = buttons[i].querySelector("svg");
        var cls = svg ? svg.getAttribute("class") || "" : "";
        if (/lucide-menu\b/.test(cls) && buttons[i].getBoundingClientRect().left < 80) { found = buttons[i]; break; }
      }
    }
    if (OMB_PERF.controlCache) backToggleCache = found;
    return found;
  }

  function openSidebar() {
    if (sidebarOpen()) return true;
    var toggle = sidebarToggle();
    if (toggle) {
      toggle.click();
      return true;
    }
    return false;
  }

  /** True when a chat thread is open (as opposed to the bot list / home). */
  function inChatThread() {
    try {
      var pill = document.querySelector("[data-chathead-pill]");
      if (pill && visible(pill)) return true;
      var composer = document.querySelector("[data-look=composer]");
      return Boolean(composer && visible(composer));
    } catch (e) {
      return false;
    }
  }

  function lastChatName() {
    var pill = document.querySelector("[data-chathead-pill]");
    if (pill) {
      var name = (pill.textContent || "").trim();
      if (name) window.__ombLastChatName = name;
    }
    return window.__ombLastChatName || "";
  }

  function clickBotInSidebar() {
    var aside = document.querySelector("aside[data-sidebar]");
    if (!aside) return false;
    var name = lastChatName();
    var buttons = aside.querySelectorAll("button");
    var fallback = null;
    for (var i = 0; i < buttons.length; i += 1) {
      var text = (buttons[i].textContent || "").trim();
      if (!text) continue;
      if (name && text.indexOf(name) >= 0) {
        buttons[i].click();
        return true;
      }
      var rect = buttons[i].getBoundingClientRect();
      if (!fallback && rect.width > 70 && rect.height > 60) fallback = buttons[i];
    }
    if (fallback) {
      fallback.click();
      return true;
    }
    return false;
  }

  function leaveTeamMap() {
    openSidebar();
    setTimeout(clickBotInSidebar, 240);
  }

  function backControl(scope, selector) {
    var buttons = scope.querySelectorAll(selector);
    for (var i = 0; i < buttons.length; i += 1) {
      if (backVisible(buttons[i])) return buttons[i];
    }
    return null;
  }

  function backVisible(el) {
    if (!visible(el) || el.closest("[inert],[aria-hidden=true],[data-omb-back-snapshot]")) return false;
    var rect = el.getBoundingClientRect();
    return rect.right > 0 && rect.left < innerWidth && rect.bottom > 0 && rect.top < innerHeight;
  }

  function lastVisible(selector) {
    var matches = document.querySelectorAll(selector);
    for (var i = matches.length - 1; i >= 0; i -= 1) {
      if (backVisible(matches[i])) return matches[i];
    }
    return null;
  }

  var backSelectors = "[data-settings-back],[data-settings-sub-back],[data-chathead-back],[data-add-back],[data-panel-back]," +
    "[data-access-back],[data-model-back],[data-thread-back],[data-exchange-back]";
  var backPanels = "[data-inbox-panel],[data-thread-panel],[data-app-preview],[data-file-preview]," +
    "[data-new-chat-panel],aside[data-native-view-overlay]:not([data-sidebar])";

  function closeControl(scope) {
    var buttons = scope.querySelectorAll("button[aria-label],button[title]");
    for (var i = 0; i < buttons.length; i += 1) {
      var b = buttons[i];
      if (!backVisible(b)) continue;
      var label = (b.getAttribute("aria-label") || b.getAttribute("title") || "").trim();
      if (b.querySelector("svg.lucide-x") || /^(close|dismiss)(\b|$)|^(关闭|关闭设置|取消)$/.test(label.toLowerCase())) return b;
    }
    return null;
  }

  function escapeLayer(element) {
    if (element instanceof HTMLDialogElement && element.open) {
      if (typeof element.requestClose === "function") element.requestClose();
      else if (element.dispatchEvent(new Event("cancel", { cancelable: true }))) element.close();
      return;
    }
    var receiver = element.contains(document.activeElement) ? document.activeElement : element;
    receiver.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", code: "Escape", bubbles: true, cancelable: true }));
  }

  function press(button) {
    return function () { button.click(); };
  }

  function automationsTabs(page) {
    var heading = page && page.querySelector("[data-tour=automations-page]");
    var header = heading && heading.closest("header");
    return header ? header.querySelectorAll("[role=group] button[aria-pressed]") : [];
  }

  // Start, availability and commit all resolve the same layer. A gesture holds
  // its target so an overlay arriving mid-swipe cannot receive the old press.
  function backTarget() {
    var lightbox = document.getElementById("omb-lightbox");
    if (lightbox && lightbox.classList.contains("omb-open")) {
      return { kind: "lightbox", element: lightbox, run: lightbox.closeOmbLightbox };
    }

    var dialog = lastVisible("dialog[open],[role=dialog][aria-modal=true]:not([data-welcome]),[role=alertdialog]");
    var menu = null;
    var menus = document.querySelectorAll("[role=menu],[role=listbox]");
    for (var mi = menus.length - 1; mi >= 0; mi -= 1) {
      if (insideChatMessage(menus[mi])) continue;
      if (backVisible(menus[mi])) { menu = menus[mi]; break; }
    }
    if (menu && dialog && !dialog.contains(menu)) {
      var rect = menu.getBoundingClientRect();
      var hit = document.elementFromPoint(Math.max(0, Math.min(innerWidth - 1, rect.left + rect.width / 2)),
        Math.max(0, Math.min(innerHeight - 1, rect.top + rect.height / 2)));
      if (!hit || !menu.contains(hit)) menu = null;
    }
    if (menu) {
      var menuBack = backControl(menu, backSelectors);
      return { kind: "menu", element: menu, control: menuBack, run: menuBack ? press(menuBack) : function () { escapeLayer(menu); } };
    }

    if (dialog) {
      var nested = backControl(dialog, backSelectors);
      var close = nested || closeControl(dialog);
      var settings = dialog.closest("[data-settings-sheet]");
      return {
        kind: nested && settings ? "settings-page" : "dialog",
        element: dialog, control: close,
        scrim: !nested && settings ? settings.querySelector(".glass-scrim") : null,
        run: close ? press(close) : function () { escapeLayer(dialog); },
      };
    }

    var aside = document.querySelector("aside[data-sidebar]");
    var home = sidebarOpen();
    var panel = lastVisible(backPanels);
    if (panel && (!home || aside.contains(panel))) {
      var panelBack = backControl(panel, backSelectors) || closeControl(panel);
      if (panelBack) return { kind: "panel", element: panel, control: panelBack, run: press(panelBack) };
    }
    var details = openDetails().filter(function (detail) { return !home || aside.contains(detail); });
    if (details.length) {
      var detail = details[details.length - 1];
      return { kind: "details", element: detail, run: function () { detail.open = false; } };
    }
    if (home) return null;

    var page = lastVisible("main");
    var tabs = automationsTabs(page);
    if (tabs.length === 2 && tabs[1].getAttribute("aria-pressed") === "true") {
      return { kind: "calendar", element: page, control: tabs[0], run: press(tabs[0]) };
    }
    var pageBack = page && backButton(page);
    if (pageBack) return { kind: "page", element: page, control: pageBack, run: press(pageBack) };

    var toggle = sidebarToggle();
    if (page && aside && toggle && getComputedStyle(aside).position === "absolute") {
      return { kind: "sidebar", element: page, control: toggle, destination: aside, run: press(toggle) };
    }
    return null;
  }

  var settingsPreviews = new WeakMap();
  var calendarPreviews = new WeakMap();

  function snapshotOf(view) {
    var snapshot = view.cloneNode(true);
    snapshot.setAttribute("data-omb-back-snapshot", "");
    snapshot.setAttribute("aria-hidden", "true");
    snapshot.inert = true;
    snapshot.querySelectorAll("[id]").forEach(function (el) { el.removeAttribute("id"); });
    snapshot.querySelectorAll("input[type=password],iframe,video").forEach(function (el) { el.remove(); });
    return snapshot;
  }

  function settingsViewKey(view) {
    var title = view.querySelector("h2");
    var scrollTitle = view.querySelector("[data-settings-header] h2,[data-settings-header] h3");
    var back = backControl(view, backSelectors);
    return [view.getAttribute("data-settings-page-open"), title && title.textContent,
      scrollTitle && scrollTitle.textContent, back && (back.getAttribute("aria-label") || back.textContent)].join("|");
  }

  var webBackWindows = [];
  var openingWebBackWindow = null;
  var webBackWindowSequence = 0;
  var replayingWebBackClick = false;

  function webBackWindowLocation() {
    var settings = lastVisible("[data-settings-sheet] [data-look=settings]");
    if (settings) return "settings:" + settingsViewKey(settings);
    if (sidebarOpen()) return "bot-list";
    var page = lastVisible("main");
    var tabs = automationsTabs(page);
    if (tabs.length === 2) return tabs[1].getAttribute("aria-pressed") === "true" ? "calendar" : "automations";
    var world = page && page.querySelector("[data-canvas-world]");
    if (world) return "team-map";
    if (inChatThread()) return "chat";
    return "other";
  }

  function opensWebBackWindow(button, location) {
    if (button.matches("[data-settings-page],[data-settings-hit]") &&
        button.closest("[data-settings-sheet]") && location.indexOf("settings:") === 0) {
      return !backControl(button.closest("[data-look=settings]"), "[data-settings-back]");
    }
    if (location === "bot-list" && button.matches("[data-sidebar-bot-row],[data-sidebar-hero]")) return true;
    if (button.matches("[data-menu-key=settings],[data-menu-key=phone-devices],[data-menu-key=automations],[data-menu-key=team-map]")) return true;
    var tabs = automationsTabs(button.closest("main"));
    return location === "automations" && tabs.length === 2 && button === tabs[1];
  }

  function openWebBackWindowOnClick(event) {
    if (!native.openWebBackWindow || replayingWebBackClick || event.defaultPrevented ||
        event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    // Non-main bots render as <div data-sidebar-bot-row>, main bot as a
    // <button data-sidebar-hero>. Only matching buttons meant every other bot
    // opened without the native back window, so it had no transition and no
    // predictive back animation.
    var button = event.target instanceof Element && event.target.closest("button,[data-sidebar-bot-row]");
    if (!button || button.disabled === true || !backVisible(button)) return;
    var location = webBackWindowLocation();
    if (!opensWebBackWindow(button, location)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (openingWebBackWindow) return;

    var menu = button.closest("[role=menu]");
    var frame = openingWebBackWindow = {
      id: ++webBackWindowSequence,
      from: location,
      button: button,
      menu: menu,
      visibility: menu && menu.style.visibility,
    };
    if (menu) menu.style.visibility = "hidden";
    // Copy the window once the profile menu has left the next rendered frame.
    requestAnimationFrame(function () {
      requestAnimationFrame(function () { native.openWebBackWindow(frame.id); });
    });
  }

  window.__ombNativeWindowOpened = function (id, shown) {
    var frame = openingWebBackWindow;
    if (!frame || frame.id !== id) return;
    openingWebBackWindow = null;
    if (frame.menu) frame.menu.style.visibility = frame.visibility;
    if (shown) {
      frame.openedAt = Date.now();
      webBackWindows.push(frame);
      setTimeout(scheduleBackState, 750);
    }
    replayingWebBackClick = true;
    try {
      if (frame.button.isConnected) frame.button.click();
    } finally {
      replayingWebBackClick = false;
      frame.button = null;
      frame.menu = null;
      scheduleBackState();
    }
  };

  window.__ombNativeWindowClosed = function (id, runBack) {
    var frame = webBackWindows[webBackWindows.length - 1];
    if (!frame || frame.id !== id) return;
    webBackWindows.pop();
    if (runBack && webBackWindowLocation() !== frame.from) window.__ombHandleBack();
    scheduleBackState();
  };

  function syncWebBackWindows(target) {
    var frame = webBackWindows[webBackWindows.length - 1];
    if (!frame || frame.closing || openingWebBackWindow) return;
    var location = webBackWindowLocation();
    if (!frame.to && location !== frame.from) {
      frame.to = location;
      frame.targetKind = target && target.kind;
      frame.targetElement = target && target.element;
    }
    if (location === frame.from && (frame.to || Date.now() - frame.openedAt >= 700) ||
        frame.to && webBackWindows.some(function (entry) { return entry.from === location; })) {
      frame.closing = true;
      native.closeWebBackWindow(frame.id);
      return;
    }
    var localBack = Boolean(frame.to && target &&
      (location !== frame.to || frame.targetKind !== target.kind || frame.targetElement !== target.element));
    if (frame.localBack !== localBack) {
      frame.localBack = localBack;
      native.setWebBackWindowLocalBack(frame.id, localBack);
    }
  }

  // Remember replaced screens while the person uses their own navigation.
  // A preview is inert. The live UI handles both the original tap and Back.
  function rememberBackDestination(event) {
    var button = event.target instanceof Element && event.target.closest("button,[data-sidebar-bot-row]");
    if (!button || button.closest(backSelectors + ",[data-omb-back-snapshot]")) return;
    var settings = button.closest("[data-settings-sheet] [data-look=settings]");
    if (settings) {
      var from = settingsViewKey(settings);
      var snapshot = snapshotOf(settings);
      requestAnimationFrame(function () {
        if (!settings.isConnected) return;
        var to = settingsViewKey(settings);
        if (from === to) return;
        var previews = settingsPreviews.get(settings) || new Map();
        // Retain the pages already visited in this settings window.
        previews.set(to, snapshot);
        settingsPreviews.set(settings, previews);
      });
      return;
    }
    var page = button.closest("main");
    var tabs = automationsTabs(page);
    if (tabs.length === 2 && button === tabs[1] && tabs[0].getAttribute("aria-pressed") === "true") {
      calendarPreviews.set(page, snapshotOf(page));
    }
  }

  var ombBackPreview = null;
  var settlingBackPreview = null;
  var committingBack = false;

  function clearBackPreview(preview) {
    if (!preview) return;
    preview.animations.forEach(function (animation) { animation.cancel(); });
    if (preview.snapshot) preview.snapshot.remove();
  }

  function previewAnimation(preview, element, from, to) {
    if (!element || typeof element.animate !== "function") return;
    var animation = element.animate([from, to], { duration: 1000, fill: "both" });
    animation.pause();
    animation.currentTime = 0;
    preview.animations.push(animation);
  }

  window.__ombBackPreviewStart = function (direction) {
    if (committingBack) return false;
    clearBackPreview(settlingBackPreview);
    settlingBackPreview = null;
    clearBackPreview(ombBackPreview);
    var target = backTarget();
    if (!target) {
      ombBackPreview = null;
      return false;
    }
    ombBackPreview = {
      target: target, direction: direction, animations: [], snapshot: null, prepared: false,
    };
    return true;
  };

  function prepareBackPreview(preview) {
    preview.prepared = true;
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    var target = preview.target;
    var side = preview.direction === -1 ? -1 : 1;
    var element = target.element;
    var rect = element.getBoundingClientRect();
    if (target.destination) {
      var aside = target.destination;
      previewAnimation(preview, aside, { translate: getComputedStyle(aside).translate }, { translate: "0px" });
      previewAnimation(preview, element, { scale: "1" }, { scale: ".93" });
      return;
    }
    var settings = target.kind === "settings-page" && settingsPreviews.get(element);
    var snapshot = settings ? settings.get(settingsViewKey(element)) :
      target.kind === "calendar" ? calendarPreviews.get(element) : null;
    if (snapshot) {
      snapshot.style.cssText += ";position:absolute;inset:auto;left:" + element.offsetLeft + "px;top:" +
        element.offsetTop + "px;width:" + rect.width + "px;height:" + rect.height + "px;pointer-events:none";
      snapshot.style.backgroundColor = "var(--color-app)";
      element.before(snapshot);
      preview.snapshot = snapshot;
      previewAnimation(preview, element,
        { translate: "0px", backgroundColor: "var(--color-app)" },
        { translate: side * rect.width + "px", backgroundColor: "var(--color-app)" });
      return;
    }

    var compact = target.kind === "menu" || target.kind === "details";
    var distance = Math.min(rect.width * (compact ? 0.24 : 0.55), compact ? 60 : 240);
    previewAnimation(preview, element,
      { translate: "0px", scale: "1", opacity: 1 },
      { translate: side * distance + "px", scale: compact ? ".9" : ".88", opacity: 0 });
    previewAnimation(preview, target.scrim, { opacity: 1 }, { opacity: 0 });
  }

  window.__ombBackPreviewProgress = function (p) {
    if (!ombBackPreview) return;
    var progress = Math.max(0, Math.min(1, Number(p) || 0));
    if (progress > 0 && !ombBackPreview.prepared) prepareBackPreview(ombBackPreview);
    var time = (1 - (1 - progress) * (1 - progress)) * 1000;
    ombBackPreview.animations.forEach(function (animation) { animation.currentTime = time; });
  };

  window.__ombBackPreviewCancel = function () {
    var preview = ombBackPreview;
    ombBackPreview = null;
    if (!preview) return;
    settlingBackPreview = preview;
    preview.animations.forEach(function (animation) {
      if (animation.currentTime > 0) {
        animation.playbackRate = -6;
        animation.play();
      }
    });
    setTimeout(function () {
      clearBackPreview(preview);
      if (settlingBackPreview === preview) settlingBackPreview = null;
    }, 175);
  };

  window.__ombHandleBack = function () {
    if (committingBack) return true;
    clearBackPreview(settlingBackPreview);
    settlingBackPreview = null;
    var preview = ombBackPreview;
    var target = preview ? preview.target : backTarget();
    ombBackPreview = null;
    if (!target) return false;
    function complete() {
      try {
        if (target.element.isConnected && (!target.control || target.control.isConnected)) target.run();
      } finally {
        clearBackPreview(preview);
        committingBack = false;
        scheduleBackState();
      }
    }
    if (preview && preview.animations.length) {
      // Android can invoke Back while its last progress frame is still far
      // from 1. Finish the visible transition before changing the live screen.
      committingBack = true;
      preview.animations.forEach(function (animation) {
        animation.playbackRate = Math.max(1, (1000 - animation.currentTime) / 180);
        animation.play();
      });
      setTimeout(complete, 180);
    } else {
      complete();
    }
    return true;
  };

  // Called by the native shell when the app comes back from the launcher:
  // land on the bot list (home) rather than the last chat.
  window.__ombAtHome = function () {
    try {
      // Positive signal only: the bot list drawer is actually open. While the
      // SPA is still booting there is no chat and no drawer, which must NOT be
      // mistaken for "already home" or the launch retries stop too early.
      return sidebarOpen();
    } catch (e) {
      return false;
    }
  };

  window.__ombShowHome = function () {
    try {
      if (!inChatThread()) return false;
      if (sidebarOpen()) return false;
      var toggle = sidebarToggle();
      if (toggle) {
        toggle.click();
        return true;
      }
    } catch (e) {
    }
    return false;
  };

  window.__ombOpenSidebar = function () {
    return openSidebar();
  };

  // ------------------------------------------------------- native top bar

  // Milestone 14 phase 1: MainActivity draws a native 56dp top bar over the
  // WebView for chat threads. The page gives up its own chat header, reserves
  // the bar's height and exposes the thread title and the header's overflow
  // button so the native bar can drive them. Home, Settings and every other
  // full-page surface keep the page's own chrome: the native bar hides there.
  var SHELL_ATTR = "data-omb-native-shell";
  var SHELL_STYLE_ID = "omb-native-shell-css";
  var SHELL_HEADER = "[data-look=chat-header]";
  var SHELL_BAR_CSS = [
    // The native bar owns the top 56dp below the status bar: reserve it.
    "html[data-omb-native-shell] #root{padding-top:calc(var(--omb-safe-top,0px) + 56px)!important}",
    // The web chat header collapses out of the page; the native bar replaces it.
    "html[data-omb-native-shell] [data-look=chat-header]{height:0!important;min-height:0!important;padding-top:0!important;padding-bottom:0!important;margin:0!important;border:0!important;background:none!important;box-shadow:none!important;pointer-events:none!important;overflow:visible!important}",
    "html[data-omb-native-shell] [data-chathead-row]{height:0!important;min-height:0!important;overflow:visible!important}",
    "html[data-omb-native-shell] [data-chathead-identity]{display:none!important}",
    "html[data-omb-native-shell] [data-new-thread]{display:none!important}",
    // The overflow button keeps a layout box: the native More button clicks it,
    // and its on-screen rectangle anchors the web menu. Pinning the invisible
    // trigger to the bar's trailing corner opens the menu just under the bar.
    "html[data-omb-native-shell] [data-chathead-controls]{position:static!important;display:block!important}",
    "html[data-omb-native-shell] [data-chathead-controls]>*{display:none!important}",
    "html[data-omb-native-shell] [data-chathead-controls]>div:has(>button[aria-label='More']){display:block!important;position:fixed!important;top:-36px!important;right:10px!important;width:36px!important;height:36px!important;opacity:0!important;pointer-events:none!important;z-index:-1!important}",
    // The app's own drawer/back chevron sits under the native back button: slide
    // it up behind the bar so __ombShowHome and sidebarToggle keep finding a live,
    // on-screen button while the native bar owns that tap.
    "html[data-omb-native-shell] [data-look=app] button[aria-label='Open bot list']{transform:translateY(-56px)!important}",
  ].join("\n");

  function shellTitle() {
    var pill = document.querySelector("[data-chathead-pill]");
    if (!pill) return "";
    var label = pill.querySelector("span[dir=auto]") || pill.querySelector("span.truncate");
    var text = (label ? label.textContent : pill.textContent) || "";
    return text.replace(/\s+/g, " ").trim().slice(0, 120);
  }

  function shellOnScreen(el) {
    if (!el || typeof el.getBoundingClientRect !== "function") return false;
    var rect = el.getBoundingClientRect();
    if (rect.width < 8 || rect.height < 8) return false;
    if (rect.right <= 0 || rect.left >= innerWidth || rect.bottom <= 0 || rect.top >= innerHeight) return false;
    var style = getComputedStyle(el);
    return style.display !== "none" && style.visibility !== "hidden";
  }

  /** True when a full-page surface (Settings sheet, side panel, modal page) owns the screen. */
  function shellCoveredByPage() {
    var nodes;
    try {
      nodes = document.querySelectorAll("[data-settings-sheet],[role=dialog],[aria-modal=true],[data-native-view-overlay]");
    } catch (e) {
      return false;
    }
    var viewportArea = innerWidth * innerHeight;
    for (var i = 0; i < nodes.length; i += 1) {
      var node = nodes[i];
      if (!(node instanceof HTMLElement)) continue;
      if (node.hasAttribute("data-sidebar")) continue;
      if (!shellOnScreen(node)) continue;
      var rect = node.getBoundingClientRect();
      // Menus and small dialogs merely overlap the bar; only a layer that takes
      // most of the screen replaces the chat and must hide it.
      if (rect.width * rect.height >= viewportArea * 0.4) return true;
    }
    return false;
  }

  function nativeShellState() {
    var header = document.querySelector(SHELL_HEADER);
    var title = header ? shellTitle() : "";
    if (header && !title) {
      // The pill can be briefly missing on a brand-new thread; document.title
      // still carries the bot name, so the native bar never flashes empty.
      title = String(document.title || "").replace(/\s+/g, " ").trim().slice(0, 120);
    }
    var more = header ? header.querySelector("button[aria-label='More']") : null;
    var visible = Boolean(header && title) &&
      !sidebarOpen() && !shellCoveredByPage() &&
      !document.querySelector("[data-app-loading]");
    return { title: title, visible: visible, canGoBack: visible, hasOverflow: Boolean(more) };
  }

  // Read by MainActivity's native bar poller: what to title the bar with, and
  // whether the current page is a chat thread the bar belongs on.
  window.__ombShellState = function () {
    try {
      var state = nativeShellState();
      return {
        title: state.title,
        canGoBack: state.canGoBack,
        hasOverflow: state.hasOverflow,
        visible: state.visible,
      };
    } catch (e) {
      return { title: "", canGoBack: false, hasOverflow: false, visible: false };
    }
  };

  // The native bar's More button: open the web app's own header overflow menu.
  window.__ombShellMore = function () {
    try {
      var button = document.querySelector("[data-chathead-controls] button[aria-label='More']") ||
        document.querySelector("button[aria-label='More']");
      if (!button) return false;
      button.click();
      return true;
    } catch (e) {
      return false;
    }
  };

  /**
   * Moves the invisible overflow trigger so its box ends at the bar's bottom
   * edge, escaping whatever layout ancestor anchors position:fixed (the app's
   * glass surfaces make fixed coordinates relative to the page content, not the
   * viewport). Measured, not assumed, so insets and window size can change.
   */
  function placeShellMoreAnchor() {
    var wrap = document.querySelector("[data-chathead-controls]>div:has(>button[aria-label='More'])");
    if (!wrap) return;
    var style = getComputedStyle(wrap);
    if (style.position !== "fixed") return;
    var currentTop = parseFloat(style.top);
    var rect = wrap.getBoundingClientRect();
    if (!isFinite(currentTop) || rect.height < 1) return;
    var origin = rect.top - currentTop;
    var safeTop = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--omb-safe-top")) || 0;
    var desired = safeTop + 20;
    var next = desired - origin;
    if (Math.abs(next - currentTop) > 0.5) wrap.style.setProperty("top", next + "px", "important");
  }

  var nativeShellTimer = 0;
  // Phase 1 of the native shell hid the far richer web chat header; until the
  // native bar matches its look and controls, keep the web header in charge.
  var OMB_SHELL_ENABLED = false;

  function syncNativeShell() {
    try {
      var rootEl = document.documentElement;
      if (!rootEl) return;
      if (!OMB_SHELL_ENABLED) {
        if (rootEl.hasAttribute(SHELL_ATTR)) rootEl.removeAttribute(SHELL_ATTR);
        return;
      }
      injectStyle(SHELL_STYLE_ID, SHELL_BAR_CSS);
      var visible = nativeShellState().visible;
      if (visible) {
        if (!rootEl.hasAttribute(SHELL_ATTR)) rootEl.setAttribute(SHELL_ATTR, "1");
        placeShellMoreAnchor();
      } else if (rootEl.hasAttribute(SHELL_ATTR)) {
        rootEl.removeAttribute(SHELL_ATTR);
      }
    } catch (e) {
    }
  }

  function scheduleNativeShell() {
    if (nativeShellTimer) return;
    nativeShellTimer = setTimeout(function () {
      nativeShellTimer = 0;
      syncNativeShell();
    }, 90);
  }

  window.__ombStartDictation = function () {
    function go() {
      var textarea = document.querySelector("[data-look=composer] textarea") ||
        document.querySelector("textarea[placeholder]");
      if (textarea) textarea.focus();
      var button = document.querySelector("[data-look=composer] button[aria-label*='dictation' i]") ||
        document.querySelector("button[aria-label*='dictation' i]");
      if (button) {
        button.click();
        return true;
      }
      return false;
    }
    if (go()) return true;
    leaveTeamMap();
    setTimeout(go, 800);
    return false;
  };

  // ------------------------------------------------------- snap & ask inject

  function composerTextarea() {
    return document.querySelector("[data-look=composer] textarea") ||
      document.querySelector("textarea[placeholder]");
  }

  function setComposerText(text) {
    var textarea = composerTextarea();
    if (!textarea) return false;
    try {
      var setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, "value").set;
      setter.call(textarea, text);
    } catch (e) {
      textarea.value = text;
    }
    textarea.dispatchEvent(new Event("input", { bubbles: true }));
    textarea.dispatchEvent(new Event("change", { bubbles: true }));
    textarea.focus();
    try {
      textarea.setSelectionRange(text.length, text.length);
    } catch (e) {
    }
    return true;
  }

  function base64ToBlob(base64, mime) {
    var binary = atob(base64);
    var length = binary.length;
    var bytes = new Uint8Array(length);
    for (var i = 0; i < length; i += 1) bytes[i] = binary.charCodeAt(i);
    return new Blob([bytes], { type: mime || "image/jpeg" });
  }

  function sendButton() {
    return document.querySelector("[data-look=composer] button[aria-label='Send message']") ||
      document.querySelector("[data-look=composer] button[aria-label*='send' i]");
  }

  window.__ombAttachSnap = function (base64, mime, name, prompt, send) {
    return new Promise(function (resolve, reject) {
      function inject() {
        try {
          var input = document.querySelector("[data-look=composer] input[type=file]") ||
            document.querySelector("input[type=file]");
          if (!input) throw new Error("The composer file input is not available.");
          var file = new File([base64ToBlob(base64, mime)], name || "snap.jpg", { type: mime || "image/jpeg" });
          var transfer = new DataTransfer();
          transfer.items.add(file);
          input.files = transfer.files;
          input.dispatchEvent(new Event("change", { bubbles: true }));
          setTimeout(function () {
            if (prompt) setComposerText(prompt);
            if (send) {
              setTimeout(function () {
                var button = sendButton();
                if (button && !button.disabled) {
                  button.click();
                  resolve("Photo and prompt sent");
                } else {
                  resolve("Photo attached · prompt filled (send not ready)");
                }
              }, 550);
            } else {
              resolve("Photo attached · prompt filled");
            }
          }, 380);
        } catch (error) {
          reject(error);
        }
      }
      if (composerTextarea()) {
        inject();
      } else {
        leaveTeamMap();
        setTimeout(function () {
          if (composerTextarea()) inject();
          else reject(new Error("The chat composer did not open."));
        }, 950);
      }
    });
  };

  // --------------------------------------------------- native menu entries
  // The composer + and the header More menu are ordinary React menus. These
  // two rows are added when one opens: Camera snap & ask beside "Attach
  // files", and the Android device screen at the end of More. No floating
  // button exists anywhere over the WebView.

  var OMB_MENU_ITEM_CLASS = "flex min-h-8 w-full items-center gap-2 rounded-lg px-2 py-1.5 text-start text-[14px] leading-5 disabled:opacity-60 focus-visible:bg-menu-hover focus-visible:outline-none text-ink hover:bg-menu-hover";
  var OMB_MENU_ICON_CLASS = "flex shrink-0 items-center justify-center size-4 [&>svg]:size-4 text-ink-secondary";
  var OMB_CAMERA_SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" class="lucide lucide-camera" aria-hidden="true"><path d="M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z"/><circle cx="12" cy="13" r="3"/></svg>';
  var OMB_DEVICE_SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" class="lucide lucide-activity" aria-hidden="true"><path d="M22 12h-4l-3 9L9 3l-3 9H2"/></svg>';

  function closeMenusThen(action) {
    try {
      document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
      document.body.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, clientX: 2, clientY: 2 }));
    } catch (e) {
    }
    setTimeout(function () {
      try {
        action();
      } catch (e) {
      }
    }, 90);
  }

  function ombMenuRow(key, label, icon, action) {
    var wrapper = document.createElement("div");
    wrapper.className = "flex flex-col gap-1";
    wrapper.setAttribute("data-omb-native-row", key);
    var button = document.createElement("button");
    button.type = "button";
    button.setAttribute("role", "menuitem");
    button.setAttribute("data-menu-key", key);
    button.className = OMB_MENU_ITEM_CLASS;
    button.innerHTML = '<span class="' + OMB_MENU_ICON_CLASS + '">' + icon + '</span><span class="min-w-0 flex-1 truncate"></span>';
    var text = button.querySelector("span:last-child");
    if (text) text.textContent = label;
    button.addEventListener("click", function (event) {
      event.preventDefault();
      event.stopPropagation();
      closeMenusThen(action);
    });
    wrapper.appendChild(button);
    return wrapper;
  }

  function augmentMenus() {
    try {
      var menus = document.querySelectorAll("[role=menu]");
      for (var i = 0; i < menus.length; i += 1) {
        var menu = menus[i];
        var attach = menu.querySelector('[data-menu-key=attach]');
        var isMore = !attach &&
          Boolean(menu.querySelector('[data-menu-key=profile]')) &&
          Boolean(menu.querySelector('[data-menu-key=find]'));
        if (!attach && !isMore) continue;
        if (attach && !menu.querySelector('[data-menu-key=omb-camera]')) {
          var row = ombMenuRow("omb-camera", "拍照提问", OMB_CAMERA_SVG, function () {
            if (native.snapAndAsk) native.snapAndAsk();
          });
          var item = attach.parentElement;
          if (item && item.parentElement) item.parentElement.insertBefore(row, item.nextSibling);
        }
        if (isMore && !menu.querySelector('[data-menu-key=omb-device]')) {
          menu.appendChild(ombMenuRow("omb-device", "Android 设备与诊断", OMB_DEVICE_SVG, function () {
            void call("android.openControlPanel").catch(function () {});
          }));
        }
      }
    } catch (e) {
    }
  }

  // ------------------------------------------------------- back-state sync

  var backStateTimer = 0;
  var backStateDueAt = 0;
  var backStateChatOnly = true;
  var backStateLastRun = 0;
  // Chat streaming produces a steady stream of mutations inside the message
  // column. None of them can change what Back targets: dialogs, menus, panels
  // and the lightbox all live outside it. A chat-only burst is therefore
  // coalesced to one full predicate pass per second instead of one every 90 ms.
  var BACK_STATE_CHAT_GAP = 1000;
  // Escape hatch: set false to restore one back-state pass per mutation burst.
  var BACK_STATE_COALESCE = true;
  var lastThemeKey = "";
  // Cold start lands on the home bot list, not the last chat. The app restores
  // the last thread as its first render after boot; until the person touches
  // anything, treat that as "app just opened" and open the list once.
  var ombBootAt = Date.now();
  var ombHomeShown = false;
  var ombUserTouched = false;
  document.addEventListener("pointerdown", function () { ombUserTouched = true; }, true);
  document.addEventListener("touchstart", function () { ombUserTouched = true; }, true);

  function ombMaybeShowHome() {
    if (ombHomeShown || ombUserTouched) return;
    if (Date.now() - ombBootAt > 25000) return;
    try {
      if (!inChatThread() || sidebarOpen()) return;
      ombHomeShown = true;
      setTimeout(function () {
        try {
          if (!ombUserTouched && !sidebarOpen() && inChatThread()) openSidebar();
        } catch (e) {}
      }, 700);
    } catch (e) {
    }
  }

  // -------------------------------------------- scroll-effect governor
  // The chat header and composer are frosted glass: while the message list
  // scrolls, their backdrop-filter has to re-blur the scrolled-under content
  // every frame. A class on <html> drops just those two blurs for the length
  // of a scroll (the tint stays, so the surface colours do not change) and
  // restores them ~150 ms after the last scroll event. Two attribute writes
  // per gesture instead of a full-screen blur per frame.
  var scrollSignalLast = 0;
  var scrollSignalTimer = 0;
  // 300 ms, not 120 ms: on a slow WebView a frame can take longer than 120 ms,
  // which made the class drop and re-add repeatedly mid-gesture and turned one
  // scroll into many full-document style recalcs (measured as a regression on
  // the emulator). Frames in a gesture are <250 ms apart even when janky.
  var OMB_SCROLL_IDLE_MS = 300;
  function scrollSignalIdle() {
    scrollSignalTimer = 0;
    if (Date.now() - scrollSignalLast < OMB_SCROLL_IDLE_MS) {
      scrollSignalTimer = setTimeout(scrollSignalIdle, 120);
      return;
    }
    try { document.documentElement.removeAttribute("data-omb-scrolling"); } catch (e) {}
  }
  function scrollSignalMark() {
    if (!OMB_PERF.scrollEffects || document.hidden) return;
    scrollSignalLast = Date.now();
    try {
      var rootEl = document.documentElement;
      if (rootEl && !rootEl.hasAttribute("data-omb-scrolling")) {
        rootEl.setAttribute("data-omb-scrolling", "1");
      }
    } catch (e) {}
    if (!scrollSignalTimer) scrollSignalTimer = setTimeout(scrollSignalIdle, 140);
  }
  function installScrollSignal() {
    if (!OMB_PERF.scrollEffects) return;
    // Scroll does not bubble, but a capture listener on the document still
    // sees every scroller's scroll event (the message list, sheets, code
    // blocks). Passive: this listener never blocks the scroll thread.
    document.addEventListener("scroll", scrollSignalMark, { passive: true, capture: true });
    document.addEventListener("visibilitychange", function () {
      if (!document.hidden) return;
      if (scrollSignalTimer) { clearTimeout(scrollSignalTimer); scrollSignalTimer = 0; }
      try { document.documentElement.removeAttribute("data-omb-scrolling"); } catch (e) {}
    });
  }

  // --------------------------------------------- long-thread paint saving
  // content-visibility:auto pays off once the thread is long enough for rows
  // to sit well outside the viewport. Short threads keep ordinary layout so a
  // freshly opened chat is never affected by intrinsic-size estimates.
  var ombCvOn = false;
  var ombCvCheckedAt = 0;
  function ombUpdateContentVisibility() {
    if (!OMB_PERF.contentVisibility) return;
    var now = Date.now();
    if (now - ombCvCheckedAt < 800) return;
    ombCvCheckedAt = now;
    try {
      var rootEl = document.documentElement;
      if (!rootEl) return;
      var want = document.querySelectorAll("[data-look=message-bot]").length >= 24;
      if (want === ombCvOn) return;
      ombCvOn = want;
      if (want) rootEl.setAttribute("data-omb-cv", "1");
      else rootEl.removeAttribute("data-omb-cv");
    } catch (e) {
    }
  }

  // ------------------------------------------------- settings card hooks
  // Settings -> AI gains two cards (OpenCode key, Intelligence UI frequency).
  // They used to each own a document-wide MutationObserver, so every chat
  // mutation woke both and ran a selector scan. This pass already runs on
  // every structural change and once a second otherwise; the injectors are
  // cheap no-ops when their page is not mounted.
  var ombSettingsInjectors = [];
  function ombSyncSettingsCards() {
    for (var i = 0; i < ombSettingsInjectors.length; i += 1) {
      try { ombSettingsInjectors[i](); } catch (e) {}
    }
  }

  function refreshBackState() {
    try {
      // The page is not visible: nothing here can be seen, and Android needs
      // no back-target updates until it is (visibilitychange re-schedules).
      if (document.hidden) return;
      augmentMenus();
      applyTeamMapLayout();
      // Milestone 13: keep widget themes in sync and scan for new widget
      // code blocks on every debounced UI change. Resolving the CSS variables
      // is the expensive part, so the theme pass is rate-limited below; a
      // theme switch changes data-theme/class and forces an immediate pass.
      var rootNow = document.documentElement;
      var themeKey = (rootNow.getAttribute("data-theme") || "") + "|" + (rootNow.className || "");
      if (themeKey !== lastThemeKey) {
        lastThemeKey = themeKey;
        iuiThemeForce = true;
        barsForce = true;
      }
      iuiRefreshTheme();
      syncSystemBars();
      // Widget scan: mutations queue the exact blocks they touch; this full
      // sweep is only the slow safety net for records that cannot express a
      // content change (theme re-render, hydration).
      if (Date.now() - iuiLastFullScan > IUI_SCAN_SWEEP_MS) iuiScheduleScan();
      // Settings cards are injected from this throttled pass instead of two
      // always-on document MutationObservers (see ombSettingsInjectors).
      ombSyncSettingsCards();
      // Long-thread paint saving is decided once per pass, never per frame.
      ombUpdateContentVisibility();
      // Predictive back: stay out of the system's way at the root (home page)
      // so Android can play its own back-to-home animation; only claim the
      // gesture while there is an in-app layer to animate (thread -> list,
      // overlays, menus). This is the documented dynamic-enable pattern.
      var target = backTarget();
      var can = Boolean(target);
      syncWebBackWindows(target);
      if (can !== window.__ombLastBackState) {
        window.__ombLastBackState = can;
        if (native.setCanNavigateBack) native.setCanNavigateBack(can);
      }
      ombMaybeShowHome();
      lastChatName();
      // Keep the native bar's page reservation in step with the screen.
      syncNativeShell();
    } catch (e) {
    }
  }

  /**
   * Debounced back-state refresh. `chatOnly` is set by the mutation observer
   * when every pending record is chat content; those bursts are coalesced to at
   * most one pass per BACK_STATE_CHAT_GAP. Anything structural (or a user
   * event) passes false and is scheduled within 90 ms as before.
   */
  function scheduleBackState(chatOnly) {
    if (chatOnly !== true) {
      backStateChatOnly = false;
      // A structural change must not wait behind a long chat-only coalesce.
      if (backStateTimer && backStateDueAt - Date.now() > 90) {
        clearTimeout(backStateTimer);
        backStateTimer = 0;
      }
    }
    if (backStateTimer) return;
    var delay = 90;
    if (backStateChatOnly && backStateLastRun) {
      var wait = BACK_STATE_CHAT_GAP - (Date.now() - backStateLastRun);
      if (wait > delay) delay = wait;
    }
    backStateDueAt = Date.now() + delay;
    backStateTimer = setTimeout(backStateTick, delay);
  }

  function backStateTick() {
    backStateTimer = 0;
    backStateLastRun = Date.now();
    backStateChatOnly = true;
    refreshBackState();
  }

  function mutationIsChatOnly(record) {
    var target = record && record.target;
    var el = target && target.nodeType === 1 ? target : target && target.parentElement;
    if (!el || !el.closest) return false;
    // An expanded disclosure, or anything inside the fullscreen preview, can
    // own the Back gesture; those are never safe to coalesce.
    if (record.type === "attributes" &&
        (record.attributeName === "open" || record.attributeName === "aria-expanded")) {
      return false;
    }
    if (el.closest("#omb-lightbox")) return false;
    return Boolean(el.closest(".chat-column,[data-look=message-bot],.chat-md"));
  }

  function mutationsAreChatOnly(records) {
    if (!records || records.length === 0) return false;
    for (var i = 0; i < records.length; i += 1) {
      if (!mutationIsChatOnly(records[i])) return false;
    }
    return true;
  }

  function installObservers() {
    try {
      var observer = new MutationObserver(function (records) {
        scheduleBackState(BACK_STATE_COALESCE && mutationsAreChatOnly(records));
      });
      observer.observe(document.documentElement, {
        subtree: true,
        childList: true,
        attributes: true,
        attributeFilter: ["class", "style", "open", "aria-expanded", "aria-hidden", "hidden", "inert", "data-sidebar-root", "data-theme"],
      });
    } catch (e) {
    }
    document.addEventListener("click", openWebBackWindowOnClick, true);
    document.addEventListener("click", rememberBackDestination, true);
    window.addEventListener("popstate", scheduleBackState);
    window.addEventListener("hashchange", scheduleBackState);
    window.addEventListener("resize", function () {
      scheduleBackState();
      sampleWindowMode();
    });
    // Split-screen pane drags and floating-window moves often skip a window
    // resize event on Android WebViews; visualViewport catches them.
    try {
      if (window.visualViewport) {
        window.visualViewport.addEventListener("resize", sampleWindowMode);
      }
    } catch (e) {
    }
    // Team Map auto-fit must follow its viewport's size (ColorOS split-screen
    // pane drags) even when the page's own fit logic never re-runs.
    try {
      if (typeof ResizeObserver === "function") {
        var teamObserver = new ResizeObserver(function () {
          applyTeamMapLayout();
        });
        var watch = document.documentElement;
        teamObserver.observe(watch);
      }
    } catch (e) {
    }
    document.addEventListener("click", scheduleBackState, true);
    installLightboxTaps();
    installIuiObservers();
    installScrollSignal();
    setInterval(scheduleBackState, 4000);
    // The native bar follows route changes even when no back-state change
    // fires. While OMB_SHELL_ENABLED is false the sync is a two-line no-op, so
    // the 800 ms wake-up is pure drain: only arm it when the bar is real.
    if (OMB_SHELL_ENABLED) setInterval(scheduleNativeShell, 800);
    document.addEventListener("visibilitychange", function () {
      scheduleNativeShell();
      // refreshBackState bails out while hidden; catch up when the page shows
      // again (theme/system bars may have changed in the meantime).
      if (!document.hidden) {
        iuiThemeForce = true;
        barsForce = true;
        scheduleBackState(false);
      }
    });
    setTimeout(refreshBackState, 300);
    setTimeout(refreshBackState, 1600);
    setTimeout(augmentMenus, 700);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", installObservers, { once: true });
  } else {
    installObservers();
  }
  window.addEventListener("load", function () {
    installMobileCss();
    refreshBackState();
    syncSystemBars();
  });

  // MausBot Cloud account. The renderer reads window.ogb.cloudAccount when
  // this build has no remoteClient: Settings -> Plan/Account, the sidebar plan
  // row and the sign-out menu all do. The page cannot call the local server's
  // cloud routes directly (its fetch is refused as a browser request), so
  // every call goes through the native bridge, which uses the app's owner
  // session. onState() is a 2 s poll while any listener exists; listeners fire
  // only when the JSON changed.
  var cloudListeners = [];
  var cloudPollTimer = null;
  var cloudPolling = false;
  var cloudLastJson = null;
  var cloudVerificationUri = null;

  function cloudDeliver(state) {
    if (!state || typeof state !== "object") return;
    var line;
    try {
      line = JSON.stringify(state);
    } catch (e) {
      line = String(state);
    }
    if (line === cloudLastJson) return;
    cloudLastJson = line;
    for (var i = 0; i < cloudListeners.length; i += 1) {
      try {
        cloudListeners[i](state);
      } catch (e) {
      }
    }
  }

  function cloudPoll() {
    if (cloudPolling || cloudListeners.length === 0) return;
    cloudPolling = true;
    call("cloud.state").then(function (state) {
      cloudPolling = false;
      cloudDeliver(state);
    }, function () {
      cloudPolling = false;
    });
  }

  function cloudTimerSync() {
    if (cloudListeners.length > 0) {
      if (cloudPollTimer === null) {
        cloudPollTimer = setInterval(cloudPoll, 2000);
        cloudPoll();
      }
    } else if (cloudPollTimer !== null) {
      clearInterval(cloudPollTimer);
      cloudPollTimer = null;
    }
  }

  var cloudAccount = {
    state: function () {
      return call("cloud.state");
    },
    signIn: function () {
      return call("cloud.signin").then(function (state) {
        // The route hands the sign-in page over only on this call; the
        // account screen's Reopen button opens it again with the native shell.
        if (state && typeof state.verificationUri === "string" && state.verificationUri) {
          cloudVerificationUri = state.verificationUri;
        }
        return state;
      });
    },
    // The desktop names the same call begin(); the reauth sheet asks for
    // signInAgain(). Both start the device-code sign-in here.
    begin: function () {
      return cloudAccount.signIn();
    },
    signInAgain: function () {
      return cloudAccount.signIn();
    },
    verify: function () {
      return call("cloud.verify");
    },
    signOut: function () {
      return call("cloud.signout");
    },
    // Cancelling a pending device-code sign-in and signing out are the same
    // state change on the server: the enrollment is dropped, signed out.
    cancel: function () {
      return call("cloud.signout");
    },
    reopen: function () {
      if (!cloudVerificationUri) {
        return Promise.reject(new Error("No MausBot Cloud sign-in is waiting."));
      }
      return call("external.open", [cloudVerificationUri]).then(function () {
        return true;
      });
    },
    refresh: function () {
      return call("cloud.state");
    },
    onState: function (callback) {
      if (typeof callback !== "function") return function () {};
      cloudListeners.push(callback);
      cloudTimerSync();
      return function () {
        var index = cloudListeners.indexOf(callback);
        if (index >= 0) cloudListeners.splice(index, 1);
        cloudTimerSync();
      };
    },
    // Sharing computer folders is a desktop feature; absent is honest here.
    files: null,
    openDashboard: function () {
      return call("external.open", ["https://cloud.openmausbot.com/cloud"]).then(function () {
        return true;
      });
    },
    connectHome: function () {
      return Promise.reject(new Error("My Cloud is not available on this device."));
    }
  };

  var ogb = {
    platform: "android",
    arch: info.arch || "arm64",
    softwareRendering: false,
    app: { version: info.versionName || "", ownPage: true },
    runtime: info,

    getCapabilities: function () {
      return call("capabilities");
    },
    onCapabilitiesChanged: notifyUnsubscribe,
    confirm: function (message) {
      return call("confirm", [String(message)]);
    },
    setUnreadCount: function (count) {
      void call("notification.unread", [Number(count) || 0]).catch(function () {});
    },

    workspaces: {
      state: function () {
        return call("workspaces.state");
      },
      menu: function () {
        return call("workspaces.menu");
      },
      line: function () {
        return call("workspaces.line");
      },
      open: function (id) {
        return call("workspaces.open", [String(id)]);
      },
      add: function () {
        return call("workspaces.add");
      },
      onChanged: notifyUnsubscribe,
      onNewLocal: notifyUnsubscribe,
      local: {
        create: function (name, color) {
          return call("workspaces.local.create", [String(name), color]);
        },
        edit: function (id, changes) {
          return call("workspaces.local.edit", [String(id), changes]);
        },
        remove: function (id) {
          return call("workspaces.local.remove", [String(id)]);
        }
      },
      list: function () {
        return call("workspaces.list");
      },
      importFiles: function () {
        return call("workspaces.import");
      }
    },

    environments: {
      state: function () {
        return call("environments.state");
      },
      switch: function (id) {
        return call("environments.switch", [String(id)]);
      },
      addFromLink: function (link, name) {
        return call("environments.addFromLink", [String(link), name]);
      },
      create: function (name, dataDir) {
        return call("environments.create", [String(name), dataDir]);
      },
      pickDir: function () {
        return call("environments.pickDir");
      },
      forget: function (id, purge) {
        return call("environments.forget", [String(id), purge === true]);
      },
      status: function () {
        return call("environments.status");
      },
      retry: function (id) {
        return call("environments.retry", [id]);
      },
      onStatus: notifyUnsubscribe,
      onOpenSettings: notifyUnsubscribe
    },

    // The desktop's company build exposes the Cloud account here; on Android
    // the same state comes from the local server through the native bridge.
    cloudAccount: cloudAccount,

    approvals: {
      setMode: function (botId, mode, options) {
        return call("approvals.setMode", [String(botId), String(mode), options || null]);
      }
    },

    // Optional in the desktop bridge; present here so Settings' key fields save
    // through the Keystore + the server's own config store.
    setCredential: function (name, value, options) {
      return call("credential.set", [String(name), String(value), options || null]);
    },
    getCredential: function (name) {
      return call("credential.get", [String(name)]);
    },
    deleteCredential: function (name) {
      return call("credential.delete", [String(name)]);
    },

    copyText: function (text) {
      return call("clipboard.copy", [String(text)]);
    },
    openExternal: function (url) {
      return call("external.open", [String(url)]);
    },

    desktopNotifications: {
      show: function (note) {
        return call("notification.show", [note || {}]);
      },
      onOpen: function (callback) {
        if (typeof callback !== "function") return function () {};
        notificationListeners.push(callback);
        return function () {
          var index = notificationListeners.indexOf(callback);
          if (index >= 0) notificationListeners.splice(index, 1);
        };
      }
    },
    showNotification: function (note) {
      return call("notification.show", [note || {}]);
    },
    health: function () {
      return call("health");
    },
    restartHarness: function () {
      return call("harness.restart");
    },

    pickFolder: function (current) {
      return call("folder.pick", [current || ""]);
    },
    saveFile: function (filePath) {
      return call("file.save", [String(filePath || "")]);
    },
    exportDiagnostics: function () {
      return call("diagnostics.export");
    },
    importFiles: function () {
      return call("workspaces.import");
    },
    revealInFolder: function (path) {
      return call("folder.reveal", [String(path)]);
    },
    openFolder: function (path) {
      return call("folder.open", [String(path)]);
    },
    openLogsFolder: function () {
      return call("logs.open");
    },
    openHtmlInBrowser: function () {
      return Promise.resolve(false);
    },
    getPathForFile: function () {
      return "";
    },
    relaunch: function () {
      return call("app.relaunch").then(function () { return true; }, function () { return false; });
    },
    applySkin: function (skin) {
      return call("android.applySkin", [String(skin || "")]);
    },
    beginScreenPreviewIntent: function () {
      return false;
    },
    screenFrame: function () {
      return Promise.resolve(null);
    },
    permStatus: function () {
      return call("mic.status");
    },
    permRequestMic: function () {
      return call("mic.request");
    },
    permOpenSettings: function () {
      return call("settings.open").then(function () {}, function () {});
    },

    speechStart: function (options) {
      var endpoint = options && Number(options.endpointMs) > 0 ? Number(options.endpointMs) : 0;
      return call("speech.start", [endpoint]).then(function (started) {
        if (started === false) throw new Error("Speech recognition is not available.");
      });
    },
    speechStop: function () {
      return call("speech.stop");
    },
    speechFinish: function () {
      return call("speech.finish");
    },
    onSpeechTranscript: function (callback) {
      if (typeof callback !== "function") return function () {};
      speechTranscriptListeners.push(callback);
      return function () {
        var index = speechTranscriptListeners.indexOf(callback);
        if (index >= 0) speechTranscriptListeners.splice(index, 1);
      };
    },
    onSpeechEnd: function (callback) {
      if (typeof callback !== "function") return function () {};
      speechEndListeners.push(callback);
      return function () {
        var index = speechEndListeners.indexOf(callback);
        if (index >= 0) speechEndListeners.splice(index, 1);
      };
    },

    // The phone's native browser surface (BrowserActivity). The agent and the
    // page talk to it through this object; state changes arrive onState.
    browser: {
      available: function () {
        return Promise.resolve(true);
      },
      open: function (url, options) {
        return call("browser.open", [
          url === undefined || url === null ? null : String(url),
          options && typeof options === "object" ? options : {}
        ]);
      },
      navigate: function (url) {
        return call("browser.navigate", [String(url || "")]);
      },
      back: function () {
        return call("browser.back");
      },
      forward: function () {
        return call("browser.forward");
      },
      reload: function () {
        return call("browser.reload");
      },
      home: function () {
        return call("browser.home");
      },
      close: function () {
        return call("browser.close");
      },
      state: function () {
        return call("browser.state");
      },
      sites: function (bot) {
        return call("browser.sites", [
          bot === undefined || bot === null ? null : String(bot)
        ]);
      },
      signOut: function (site, bot) {
        return call("browser.signOut", [
          site === undefined || site === null ? null : String(site),
          bot === undefined || bot === null ? null : String(bot)
        ]);
      },
      // Chat split: show 1..3 pages side by side in the right-hand region.
      splitPanes: function (urls) {
        return call("browser.splitPanes", [
          Array.isArray(urls) ? urls.map(String) : []
        ]);
      },
      // Multi-tab: the phone surface has up to 8 real tabs, addressed by the
      // tabId in state.tabs.
      tabs: function () {
        return call("browser.tabs");
      },
      tabNew: function (url) {
        return call("browser.tabNew", [
          url === undefined || url === null ? null : String(url)
        ]);
      },
      tabClose: function (tabId) {
        return call("browser.tabClose", [
          tabId === undefined || tabId === null ? null : String(tabId)
        ]);
      },
      tabSelect: function (tabId) {
        return call("browser.tabSelect", [
          tabId === undefined || tabId === null ? null : String(tabId)
        ]);
      },
      // Find in page.
      find: function (text) {
        return call("browser.find", [String(text || "")]);
      },
      findNext: function (forward) {
        return call("browser.findNext", [forward === false ? false : true]);
      },
      clearFind: function () {
        return call("browser.clearFind");
      },
      // Share sheet with the current page URL and title.
      share: function () {
        return call("browser.share");
      },
      // Page zoom: zoom(percent) sets 50-200, zoom(null, delta) steps it.
      zoom: function (percent, delta) {
        return call("browser.zoom", [
          percent === undefined || percent === null ? null : Number(percent),
          delta === undefined || delta === null ? null : Number(delta)
        ]);
      },
      // "desktop" or "mobile" user agent.
      userAgent: function (mode) {
        return call("browser.userAgent", [String(mode || "mobile")]);
      },
      // PNG of the visible page under the active workspace's captures/ folder.
      screenshot: function () {
        return call("browser.screenshot");
      },
      // The desktop browser panel's command vocabulary (navigate, history,
      // reload, tabNew, tabClose, tabSelect, find, share, zoom, userAgent, ...).
      command: function (command) {
        return call("browser.command", [
          command && typeof command === "object" ? command : {}
        ]);
      },
      onState: addBrowserStateListener
    },

    windowControls: {
      minimize: function () {
        return Promise.resolve(false);
      },
      toggleMaximize: function () {
        return Promise.resolve(false);
      },
      close: function () {
        return Promise.resolve(false);
      },
      state: function () {
        return Promise.resolve({ maximized: false });
      },
      onMaximizedChanged: notifyUnsubscribe
    },
    desktopViewer: {
      open: function () {
        return Promise.resolve(false);
      },
      close: function () {
        return Promise.resolve(false);
      },
      currentState: function () {
        return Promise.resolve({ open: false, contextId: null });
      },
      onState: notifyUnsubscribe
    },
    desktopWorkspace: {
      open: function () {
        return Promise.reject(new Error("Live desktops are not available on Android."));
      },
      layout: function () {
        return Promise.resolve(false);
      },
      setInteractive: function () {
        return Promise.resolve(false);
      },
      close: function () {
        return Promise.resolve(false);
      },
      onState: notifyUnsubscribe
    },

    android: {
      info: info,
      serverUrl: info.url || "http://127.0.0.1:8799",
      health: function () {
        return call("health");
      },
      restartHarness: function () {
        return call("harness.restart");
      },
      stopHarness: function () {
        return call("harness.stop");
      },
      haptic: function (kind) {
        return call("android.haptic", [String(kind || "tap")]);
      },
      snapAndAsk: function (fromGallery) {
        try {
          if (native.snapAndAsk) native.snapAndAsk();
        } catch (e) {
        }
        return Promise.resolve(true);
      },
      setDock: function (visible, autoDim) {
        try {
          if (native.setDockVisible) native.setDockVisible(visible !== false);
          if (native.setDockAutoDim) native.setDockAutoDim(autoDim !== false);
        } catch (e) {
        }
        return Promise.resolve(true);
      },
      setCanNavigateBack: function (can) {
        try {
          if (native.setCanNavigateBack) native.setCanNavigateBack(can === true);
        } catch (e) {
        }
      },
      attachSnap: function (base64, mime, name, prompt, send) {
        return window.__ombAttachSnap(base64, mime, name, prompt, send === true);
      },
      openSidebar: function () {
        return window.__ombOpenSidebar();
      },
      startDictation: function () {
        return window.__ombStartDictation();
      },
      openControlPanel: function () {
        return call("android.openControlPanel");
      },
      setControlPill: function (enabled) {
        return call("android.controlPill", [enabled !== false]);
      },
      openSettings: function () {
        return call("settings.open");
      },
      sharedInbox: function () {
        var pending = window.__ombPendingShare || null;
        window.__ombPendingShare = null;
        return Promise.resolve(pending);
      },
      onShared: function (callback) {
        if (typeof callback !== "function") return function () {};
        sharedListeners.push(callback);
        return function () {
          var index = sharedListeners.indexOf(callback);
          if (index >= 0) sharedListeners.splice(index, 1);
        };
      }
    }
  };

  // =====================================================================
  // Settings gap: the shipped mobile bundle has no entry for an OpenCode Zen
  // API key (the desktop key catalog is stripped), so the phone can never
  // leave the free tier. This adds a small card to Settings -> AI that saves
  // {opencodeGo:{apiKey}} through the local server's own /api/config.
  // =====================================================================
  function installOpenCodeKeyEntry() {
    var CARD_ID = "omb-oc-key-card";
    var injectTimer = 0;

    function api(path, opts) {
      var init = { credentials: "same-origin", headers: { "content-type": "application/json" } };
      if (opts) for (var k in opts) init[k] = opts[k];
      return fetch(path, init).then(function (res) {
        if (!res.ok) throw new Error("HTTP " + res.status);
        return res.json().catch(function () { return {}; });
      });
    }

    function build() {
      var box = document.createElement("div");
      box.id = CARD_ID;
      box.setAttribute("data-omb-settings", "1");
      box.style.cssText = "margin:10px 0 2px;padding:14px 16px 13px;border-radius:12px;" +
        "background:var(--color-menu,var(--color-app));" +
        "box-shadow:inset 0 0 0 .5px var(--settings-edge,rgba(255,255,255,.08));";
      var title = document.createElement("div");
      title.textContent = "OpenCode API key";
      title.style.cssText = "font:600 14px/1.4 system-ui,-apple-system,sans-serif;color:var(--color-ink);";
      box.appendChild(title);
      var hint = document.createElement("div");
      hint.textContent = "Use a paid OpenCode plan instead of the free tier. Create a key at opencode.ai/auth, then paste it here.";
      hint.style.cssText = "font:400 12.5px/1.45 system-ui,-apple-system,sans-serif;color:var(--color-ink-secondary);margin-top:2px;";
      box.appendChild(hint);
      var row = document.createElement("div");
      row.style.cssText = "display:flex;gap:8px;margin-top:10px;align-items:center;";
      var input = document.createElement("input");
      input.type = "password";
      input.autocomplete = "off";
      input.spellcheck = false;
      input.placeholder = "sk-...";
      input.style.cssText = "flex:1;min-width:0;height:36px;border-radius:9px;padding:0 11px;" +
        "border:.5px solid var(--settings-edge,rgba(255,255,255,.12));" +
        "background:var(--color-app);color:var(--color-ink);font:400 13px/1 system-ui,sans-serif;outline:none;";
      row.appendChild(input);
      var save = document.createElement("button");
      save.type = "button";
      save.textContent = "Save";
      save.style.cssText = "flex:none;height:36px;padding:0 15px;border-radius:99px;border:0;" +
        "background:var(--color-ink);color:var(--color-app);font:600 12.5px/1 system-ui,sans-serif;cursor:pointer;";
      row.appendChild(save);
      box.appendChild(row);
      var status = document.createElement("div");
      status.style.cssText = "font:400 11.5px/1.4 system-ui,sans-serif;color:var(--color-ink-secondary);margin-top:7px;min-height:14px;";
      box.appendChild(status);

      save.addEventListener("click", function () {
        var key = input.value.trim();
        if (!key) {
          status.textContent = "Paste an API key first.";
          return;
        }
        save.disabled = true;
        status.textContent = "Saving...";
        api("/api/config", { method: "PUT", body: JSON.stringify({ opencodeGo: { apiKey: key } }) })
          .then(function () {
            input.value = "";
            status.textContent = "Saved. New OpenCode replies will use this key.";
          })
          .catch(function (err) {
            status.textContent = "Could not save: " + (err && err.message ? err.message : err);
          })
          .then(function () { save.disabled = false; });
      });

      api("/api/config").then(function (cfg) {
        var c = cfg && cfg.opencodeGo;
        var configured = !!(c && (c.configured === true || c.keySource === "config" || c.apiKey));
        status.textContent = configured ? "A key is configured. Paste a new one to replace it." : "No key configured yet.";
      }).catch(function () {});

      return box;
    }

    function inject() {
      try {
        if (document.getElementById(CARD_ID)) return;
        var row = document.querySelector('[data-simple-engine="opencodeGo"]');
        if (!row) return;
        var card = row.closest("[data-settings-rows]");
        if (!card || !card.parentElement) return;
        card.parentElement.insertBefore(build(), card.nextSibling);
      } catch (e) {}
    }

    function schedule() {
      if (injectTimer) return;
      injectTimer = setTimeout(function () {
        injectTimer = 0;
        inject();
      }, 220);
    }

    try {
      if (OMB_PERF.settingsHooks) {
        // Driven by the throttled back-state pass instead of a document-wide
        // MutationObserver that woke on every chat mutation.
        ombSettingsInjectors.push(inject);
      } else {
        new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
      }
      setTimeout(inject, 900);
      setTimeout(inject, 2600);
    } catch (e) {}
  }

  installOpenCodeKeyEntry();
  // =====================================================================
  // Intelligence UI frequency: Settings -> AI accepts "always / often /
  // auto / off" and stores it as {ui:{iuiFrequency}} through /api/config.
  // The server rebuilds the prompt from that value on the next turn.
  // =====================================================================
  function installIuiFrequencyEntry() {
    var CARD_ID = "omb-iui-freq-card";
    var OPTIONS = [
      { id: "always", label: "每次都出" },
      { id: "often", label: "经常" },
      { id: "auto", label: "自动" },
      { id: "off", label: "关闭" }
    ];
    var injectTimer = 0;
    var current = "always";

    function api(path, opts) {
      var init = { credentials: "same-origin", headers: { "content-type": "application/json" } };
      if (opts) for (var k in opts) init[k] = opts[k];
      return fetch(path, init).then(function (res) {
        if (!res.ok) throw new Error("HTTP " + res.status);
        return res.json().catch(function () { return {}; });
      });
    }

    function paint(buttons, status) {
      for (var i = 0; i < buttons.length; i += 1) {
        var on = buttons[i].getAttribute("data-freq") === current;
        buttons[i].setAttribute("data-on", on ? "1" : "0");
        buttons[i].style.background = on ? "var(--color-ink)" : "color-mix(in srgb,var(--color-ink) 7%,transparent)";
        buttons[i].style.color = on ? "var(--color-app)" : "var(--color-ink-secondary)";
      }
      if (status) status.textContent = "";
    }

    function build() {
      var box = document.createElement("div");
      box.id = CARD_ID;
      box.setAttribute("data-omb-settings", "1");
      box.style.cssText = "margin:10px 0 2px;padding:14px 16px 13px;border-radius:12px;" +
        "background:var(--color-menu,var(--color-app));" +
        "box-shadow:inset 0 0 0 .5px var(--settings-edge,rgba(255,255,255,.08));";
      var title = document.createElement("div");
      title.textContent = "Intelligence UI 频率";
      title.style.cssText = "font:600 14px/1.4 system-ui,-apple-system,sans-serif;color:var(--color-ink);";
      box.appendChild(title);
      var hint = document.createElement("div");
      hint.textContent = "控制机器人使用交互组件的频率。「每次都出」= 每条回复都带一个组件；「关闭」= 只用纯文字。";
      hint.style.cssText = "font:400 12.5px/1.45 system-ui,-apple-system,sans-serif;color:var(--color-ink-secondary);margin-top:2px;";
      box.appendChild(hint);
      var row = document.createElement("div");
      row.style.cssText = "display:flex;gap:8px;margin-top:10px;flex-wrap:wrap;";
      var buttons = [];
      OPTIONS.forEach(function (option) {
        var button = document.createElement("button");
        button.type = "button";
        button.textContent = option.label;
        button.setAttribute("data-freq", option.id);
        button.style.cssText = "flex:1 1 auto;min-width:64px;height:34px;padding:0 12px;border-radius:99px;border:0;" +
          "font:600 12.5px/1 system-ui,sans-serif;cursor:pointer;" +
          "transition:opacity var(--omb-motion-press) linear,background-color var(--omb-motion-page) var(--omb-motion-ease)," +
          "color var(--omb-motion-page) var(--omb-motion-ease);";
        button.addEventListener("click", function () {
          current = option.id;
          paint(buttons, status);
          api("/api/config", {
            method: "PUT",
            body: JSON.stringify({ ui: { iuiFrequency: option.id } })
          }).then(function () {
            status.textContent = "已保存，下一条回复生效。";
          }).catch(function (err) {
            status.textContent = "保存失败：" + (err && err.message ? err.message : err);
          });
        });
        buttons.push(button);
        row.appendChild(button);
      });
      box.appendChild(row);
      var status = document.createElement("div");
      status.style.cssText = "font:400 11.5px/1.4 system-ui,sans-serif;color:var(--color-ink-secondary);margin-top:7px;min-height:14px;";
      box.appendChild(status);
      paint(buttons, status);
      api("/api/config").then(function (cfg) {
        var value = cfg && cfg.ui && cfg.ui.iuiFrequency;
        if (value && OPTIONS.some(function (option) { return option.id === value; })) {
          current = value;
          paint(buttons, status);
        }
      }).catch(function () {});
      return box;
    }

    function findHost() {
      if (!document.querySelector('input[placeholder*="搜索设置"], input[placeholder*="Search settings"]')) return null;
      var rows = Array.from(document.querySelectorAll("[data-settings-rows]"));
      for (var i = 0; i < rows.length; i += 1) {
        if (/功能|外观|Appearance|Features/.test(rows[i].innerText || "")) {
          return { container: rows[i].parentElement, after: rows[i] };
        }
      }
      var engineRow = document.querySelector('[data-simple-engine="opencodeGo"]');
      if (engineRow) {
        var card = engineRow.closest("[data-settings-rows]");
        if (card && card.parentElement) return { container: card.parentElement, after: card };
      }
      return null;
    }

    function inject() {
      try {
        if (document.getElementById(CARD_ID)) return;
        var host = findHost();
        if (!host || !host.container) return;
        host.container.insertBefore(build(), host.after.nextSibling);
      } catch (e) {}
    }

    function schedule() {
      if (injectTimer) return;
      injectTimer = setTimeout(function () {
        injectTimer = 0;
        inject();
      }, 260);
    }

    try {
      if (OMB_PERF.settingsHooks) {
        ombSettingsInjectors.push(inject);
      } else {
        new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
      }
      setTimeout(inject, 1200);
      setTimeout(inject, 3000);
    } catch (e) {}
  }

  installIuiFrequencyEntry();

  // =====================================================================
  // Craft layer: subtle motion + detail so the WebView shell feels like the
  // native app instead of a web page. Everything degrades under
  // prefers-reduced-motion.
  // =====================================================================
  function installCraftLayer() {
    try {
      document.documentElement.classList.add("omb-polish");
    } catch (e) {}
    // Entrance motion only for messages that are actually new; a blanket
    // animation on every bubble replayed on re-renders and made targets move.
    try {
      var markFresh = function (node) {
        if (!node || node.nodeType !== 1) return;
        var bubbles = null;
        if (node.hasAttribute && node.hasAttribute("data-chat-bubble")) {
          bubbles = [node];
        } else if (node.querySelectorAll && node.firstElementChild) {
          // Only element containers can hold a new bubble; the text nodes a
          // streaming reply keeps rewriting never match and are not scanned.
          bubbles = node.querySelectorAll("[data-chat-bubble]");
        }
        if (!bubbles || !bubbles.length) return;
        for (var i = 0; i < bubbles.length; i += 1) {
          var bubble = bubbles[i];
          if (bubble.__ombFreshSeen) continue;
          bubble.__ombFreshSeen = true;
          bubble.classList.add("omb-fresh");
          setTimeout(function (el) {
            return function () { el.classList.remove("omb-fresh"); };
          }(bubble), 380);
        }
      };
      // Streaming adds nodes far faster than frames arrive. Queue them and run
      // one fresh-bubble pass per animation frame instead of one per node.
      var freshQueue = null;
      var freshScheduled = false;
      var flushFresh = function () {
        freshScheduled = false;
        var nodes = freshQueue;
        freshQueue = null;
        if (!nodes) return;
        for (var i = 0; i < nodes.length; i += 1) markFresh(nodes[i]);
      };
      new MutationObserver(function (records) {
        if (!freshQueue) freshQueue = [];
        for (var i = 0; i < records.length; i += 1) {
          var added = records[i].addedNodes;
          for (var j = 0; j < added.length; j += 1) {
            if (added[j].nodeType === 1) freshQueue.push(added[j]);
          }
        }
        if (!freshQueue.length) return;
        if (document.hidden || freshQueue.length > 400) {
          flushFresh();
          return;
        }
        if (!freshScheduled) {
          freshScheduled = true;
          requestAnimationFrame(flushFresh);
        }
      }).observe(document.documentElement, { childList: true, subtree: true });
    } catch (e) {}
    injectStyle("omb-polish-css", [
      // Motion tokens are defined once in MOBILE_CSS (:root). This layer only
      // uses them: bubble entrance matches the page enter (180ms fade+8dp),
      // press feedback is opacity-only (120ms), and dialogs/menus are covered
      // by the single overlay rule there (no second, conflicting animation).
      ".omb-polish [data-chat-bubble].omb-fresh{animation:omb-bubble-in var(--omb-motion-page) var(--omb-motion-ease)}",
      ".omb-polish textarea:focus{box-shadow:0 0 0 2px color-mix(in srgb,var(--color-accent) 32%,transparent);border-radius:14px}",
      ".omb-polish .chat-md a{text-underline-offset:2px;text-decoration-thickness:1px;transition:opacity var(--omb-motion-press) linear}",
      ".omb-polish .chat-md a:active{opacity:var(--omb-press-alpha)}",
      ".omb-polish *::-webkit-scrollbar{width:0;height:0}",
      // Reduced motion used to only shorten animation-duration, which left
      // every `animation-iteration-count: infinite` loop restarting a 1 ms
      // animation forever - more compositor work, not less. Cap the iteration
      // count as well so infinite loops actually stop, and cover ::before and
      // ::after so pseudo-element effects stop too.
      "@media (prefers-reduced-motion: reduce){.omb-polish *,.omb-polish *::before,.omb-polish *::after{" +
        "animation-duration:.001s!important;animation-delay:0s!important;animation-iteration-count:1!important;" +
        "transition-duration:.001s!important}}"
    ].join(""));
  }

  installCraftLayer();
  // Accessibility service watchdog surface: a one-tap banner that jumps to
  // this app's own accessibility switch instead of walking system settings.
  function installAccessibilityNotice() {
    var ID = "omb-a11y-banner";
    var dismissed = false;
    var lastCheck = 0;
    function hide() {
      var el = document.getElementById(ID);
      if (el) el.remove();
    }
    function show() {
      if (document.getElementById(ID) || dismissed || !document.body) return;
      var bar = document.createElement("div");
      bar.id = ID;
      bar.style.cssText = "position:fixed;left:10px;right:10px;bottom:calc(env(safe-area-inset-bottom,0px) + 82px);" +
        "z-index:2147482000;display:flex;align-items:center;gap:10px;padding:10px 12px;border-radius:15px;" +
        "background:color-mix(in srgb,var(--color-app) 94%,#000);" +
        "box-shadow:0 10px 34px rgba(0,0,0,.4),inset 0 0 0 .5px color-mix(in srgb,var(--color-ink) 14%,transparent);" +
        "animation:omb-overlay-in var(--omb-motion-page) var(--omb-motion-ease)";
      var text = document.createElement("div");
      text.textContent = "无障碍服务已关闭，手机控制用不了";
      text.style.cssText = "flex:1;min-width:0;font:500 12.5px/1.35 system-ui,-apple-system,sans-serif;color:var(--color-ink)";
      var open = document.createElement("button");
      open.type = "button";
      open.textContent = "去开启";
      open.style.cssText = "flex:none;height:32px;padding:0 14px;border-radius:99px;border:0;" +
        "background:var(--color-ink);color:var(--color-app);font:600 12.5px/1 system-ui,sans-serif;cursor:pointer";
      open.addEventListener("click", function () {
        void call("accessibility.open", []).catch(function () {});
      });
      var later = document.createElement("button");
      later.type = "button";
      later.textContent = "稍后";
      later.style.cssText = "flex:none;height:32px;padding:0 10px;border-radius:99px;border:0;" +
        "background:transparent;color:var(--color-ink-secondary);font:500 12px/1 system-ui,sans-serif;cursor:pointer";
      later.addEventListener("click", function () {
        dismissed = true;
        hide();
      });
      bar.appendChild(text);
      bar.appendChild(open);
      bar.appendChild(later);
      document.body.appendChild(bar);
    }
    function refresh() {
      var now = Date.now();
      if (now - lastCheck < 20000) return;
      lastCheck = now;
      call("accessibility.status", []).then(function (res) {
        if (!res || typeof res.enabled !== "boolean") return;
        if (res.enabled) hide();
        else show();
      }).catch(function () {});
    }
    setTimeout(refresh, 3000);
    setTimeout(refresh, 9000);
    document.addEventListener("visibilitychange", function () {
      if (!document.hidden) refresh();
    });
  }

  // Some screens focus a text field while mounting, which pops the soft
  // keyboard and covers the page. Only keep focus that follows a real tap.
  function installKeyboardGuard() {
    var lastPointer = 0;
    function arm() { lastPointer = Date.now(); }
    document.addEventListener("pointerdown", arm, true);
    document.addEventListener("touchstart", arm, true);
    document.addEventListener("focusin", function (event) {
      var el = event.target;
      if (!el || !el.tagName) return;
      var editable = el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable;
      if (!editable) return;
      if (Date.now() - lastPointer < 900) return;
      setTimeout(function () {
        if (Date.now() - lastPointer < 900) return;
        try { el.blur(); } catch (e) {}
      }, 80);
    }, true);
  }

  // Attachment recovery: on this build the composer's attach menu item is
  // wired to an onAttach prop that the mobile composer never receives, so
  // tapping "Attach files" closed the menu and did nothing (no file chooser,
  // no input click). Re-dispatch the item to the hidden file input ourselves,
  // inside the same trusted user gesture so the WebView file chooser opens.
  function installAttachRecovery() {
    var ATTACH_LABEL = /attach files|attach file|附件|添加附件|上传文件|attach/i;
    document.addEventListener("click", function (event) {
      try {
        var target = event.target;
        if (!target || !target.closest) return;
        var item = target.closest("[role=menuitem],[role=option],[data-menu-item]");
        if (!item) return;
        var label = (item.innerText || "").trim();
        if (!label || !ATTACH_LABEL.test(label) || label.length > 40) return;
        var input = document.querySelector('input[type="file"]');
        if (!input) return;
        event.preventDefault();
        event.stopPropagation();
        try {
          input.click();
        } catch (e) {}
        setTimeout(function () {
          if (document.activeElement !== input) {
            try { input.focus({ preventScroll: true }); } catch (e) {}
          }
        }, 0);
      } catch (e) {}
    }, true);
  }

  // Virtual Browser entry. The desktop app opens its bot browser from a panel
  // that needs a Chrome engine the phone's server cannot run, and the web
  // bundle has no bridge call for "open the phone's own browser". The smallest
  // entry that needs no bundle change is one extra row in the avatar ("You")
  // menu, cloned from the native-Settings row so it keeps the menu's look, and
  // calling window.ogb.browser.open().
  function installBrowserEntry() {
    try {
      if (window.__ombBrowserEntryHook) return;
      window.__ombBrowserEntryHook = true;

      var KEY = "omb-browser";
      var LABEL = "Virtual Browser";

      function openVirtualBrowser() {
        try {
          if (window.ogb && window.ogb.browser && typeof window.ogb.browser.open === "function") {
            var pending = window.ogb.browser.open(null);
            if (pending && typeof pending.catch === "function") pending.catch(function () {});
            return true;
          }
        } catch (e) {
        }
        return false;
      }
      window.__ombOpenVirtualBrowser = openVirtualBrowser;

      function relabel(item, text) {
        var spans = item.querySelectorAll("span, div, p");
        for (var i = 0; i < spans.length; i += 1) {
          var value = (spans[i].textContent || "").trim();
          if (/^(Settings|设置|設定)$/i.test(value)) {
            spans[i].textContent = text;
            break;
          }
        }
        var replaced = false;
        for (var j = 0; j < spans.length; j += 1) {
          if ((spans[j].textContent || "").trim() === text) { replaced = true; break; }
        }
        if (!replaced) {
          try {
            var walker = document.createTreeWalker(item, NodeFilter.SHOW_TEXT, null);
            var node = walker.nextNode();
            while (node) {
              if ((node.nodeValue || "").trim()) { node.nodeValue = text; replaced = true; break; }
              node = walker.nextNode();
            }
          } catch (e) {
          }
          if (!replaced) item.appendChild(document.createTextNode(text));
        }
        var kbd = item.querySelector("kbd");
        if (kbd && kbd.parentNode) kbd.parentNode.removeChild(kbd);
        var shortcutSpans = item.querySelectorAll("span");
        for (var k = shortcutSpans.length - 1; k >= 0; k -= 1) {
          var shortcutText = (shortcutSpans[k].textContent || "").trim();
          if (/^(Ctrl|Cmd|⌘|Alt|Shift)\s*[,+]/i.test(shortcutText)) {
            shortcutSpans[k].parentNode.removeChild(shortcutSpans[k]);
          }
        }
      }

      function globeIcon() {
        var NS = "http://www.w3.org/2000/svg";
        var svg = document.createElementNS(NS, "svg");
        svg.setAttribute("viewBox", "0 0 24 24");
        svg.setAttribute("width", "16");
        svg.setAttribute("height", "16");
        svg.setAttribute("fill", "none");
        svg.setAttribute("stroke", "currentColor");
        svg.setAttribute("stroke-width", "1.8");
        svg.setAttribute("stroke-linecap", "round");
        svg.setAttribute("stroke-linejoin", "round");
        svg.setAttribute("aria-hidden", "true");
        var circle = document.createElementNS(NS, "circle");
        circle.setAttribute("cx", "12");
        circle.setAttribute("cy", "12");
        circle.setAttribute("r", "9");
        svg.appendChild(circle);
        var equator = document.createElementNS(NS, "path");
        equator.setAttribute("d", "M3 12h18");
        svg.appendChild(equator);
        var meridians = document.createElementNS(NS, "path");
        meridians.setAttribute("d", "M12 3c3 3.5 3 14.5 0 18M12 3c-3 3.5-3 14.5 0 18");
        svg.appendChild(meridians);
        return svg;
      }

      function ensure() {
        try {
          if (document.querySelector('[data-menu-key="' + KEY + '"]')) return;
          var settings = document.querySelector('[data-menu-key="settings"]');
          if (!settings || !settings.parentNode) return;
          var menu = settings.closest ? settings.closest('[role="menu"]') : null;
          if (!menu) return;
          var item = settings.cloneNode(true);
          item.setAttribute("data-menu-key", KEY);
          item.setAttribute("data-omb-browser-entry", "1");
          item.removeAttribute("id");
          var withIds = item.querySelectorAll("[id]");
          for (var i = 0; i < withIds.length; i += 1) withIds[i].removeAttribute("id");
          var oldIcon = item.querySelector("svg");
          if (oldIcon && oldIcon.parentNode) oldIcon.parentNode.replaceChild(globeIcon(), oldIcon);
          relabel(item, LABEL);
          item.addEventListener("click", function (event) {
            try {
              event.preventDefault();
              event.stopPropagation();
              if (event.stopImmediatePropagation) event.stopImmediatePropagation();
              if (!openVirtualBrowser()) return;
              // Close the avatar popup the same way the native Settings hook does.
              setTimeout(function () {
                try {
                  var close = new PointerEvent("pointerdown", { bubbles: true, clientX: 2, clientY: 2, pointerId: 1, isPrimary: true });
                  document.body.dispatchEvent(close);
                } catch (e) {
                }
              }, 30);
            } catch (e) {
            }
          }, true);
          settings.parentNode.insertBefore(item, settings.nextSibling);
        } catch (e) {
        }
      }

      var scheduled = false;
      function schedule() {
        if (scheduled) return;
        scheduled = true;
        setTimeout(function () {
          scheduled = false;
          ensure();
        }, 40);
      }

      try {
        new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
      } catch (e) {
      }
      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", schedule, { once: true });
      } else {
        schedule();
      }
    } catch (e) {
    }
  }

  // "Open in browser" in a message's own actions menu.
  //
  // The web bundle has no bridge-aware link action, but every message's
  // three-dot menu ("Message actions") is a plain role=menu that is created on
  // demand. When such a menu opens for a message that contains an http(s) link,
  // add one row that opens that link in the phone's native virtual browser
  // (window.ogb.browser), so a link in chat can be handed to the real browser
  // window without retyping its address.
  function installMessageBrowserEntry() {
    try {
      if (window.__ombMessageBrowserHook) return;
      window.__ombMessageBrowserHook = true;

      var MENU_SELECTOR = '[role="menu"][aria-label="Message actions"], [role="menu"][aria-label*="message actions" i]';
      var LABEL = "Open in browser";

      function linkInMessage(row) {
        if (!row || !row.querySelectorAll) return null;
        var links = row.querySelectorAll('a[href^="http://"], a[href^="https://"]');
        for (var i = 0; i < links.length; i += 1) {
          var href = links[i].href || "";
          if (/^https?:\/\//i.test(href)) return href;
        }
        return null;
      }

      function messageRowFor(menu) {
        var node = menu;
        for (var i = 0; i < 9 && node; i += 1) {
          if (node.querySelectorAll && linkInMessage(node)) return node;
          if (node.querySelectorAll && node.querySelector('a[href^="http://"], a[href^="https://"]')) return node;
          node = node.parentElement;
        }
        return null;
      }

      function currentBotId() {
        try {
          var value = localStorage.getItem("openmausbot.lastConversation.v1");
          return value && value.length > 8 ? value : null;
        } catch (e) {
          return null;
        }
      }

      function openInBrowser(url) {
        try {
          if (window.ogb && window.ogb.browser && typeof window.ogb.browser.open === "function") {
            var pending = window.ogb.browser.open(url, { botId: currentBotId() });
            if (pending && typeof pending.catch === "function") pending.catch(function () {});
            return true;
          }
        } catch (e) {
        }
        return false;
      }

      function closeMenu() {
        try {
          document.body.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, clientX: 2, clientY: 2, pointerId: 1, isPrimary: true }));
        } catch (e) {
        }
        try {
          document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
        } catch (e) {
        }
      }

      function globeIcon() {
        var NS = "http://www.w3.org/2000/svg";
        var svg = document.createElementNS(NS, "svg");
        svg.setAttribute("viewBox", "0 0 24 24");
        svg.setAttribute("width", "16");
        svg.setAttribute("height", "16");
        svg.setAttribute("fill", "none");
        svg.setAttribute("stroke", "currentColor");
        svg.setAttribute("stroke-width", "1.8");
        svg.setAttribute("stroke-linecap", "round");
        svg.setAttribute("stroke-linejoin", "round");
        svg.setAttribute("aria-hidden", "true");
        var circle = document.createElementNS(NS, "circle");
        circle.setAttribute("cx", "12");
        circle.setAttribute("cy", "12");
        circle.setAttribute("r", "9");
        svg.appendChild(circle);
        var line = document.createElementNS(NS, "path");
        line.setAttribute("d", "M3 12h18M12 3c3 3.5 3 14.5 0 18M12 3c-3 3.5-3 14.5 0 18");
        svg.appendChild(line);
        return svg;
      }

      function addTo(menu) {
        try {
          if (!menu || menu.getAttribute("data-omb-browser-menu")) return;
          menu.setAttribute("data-omb-browser-menu", "1");
          var row = messageRowFor(menu);
          var href = linkInMessage(row);
          if (!href) return;
          var template = menu.querySelector('[role="menuitem"]');
          if (!template) return;
          var item = template.cloneNode(true);
          item.setAttribute("data-omb-browser-action", "1");
          var withIds = item.querySelectorAll("[id]");
          for (var i = 0; i < withIds.length; i += 1) withIds[i].removeAttribute("id");
          var iconSlot = item.querySelector("svg");
          if (iconSlot && iconSlot.parentNode) iconSlot.parentNode.replaceChild(globeIcon(), iconSlot);
          var replaced = false;
          var spans = item.querySelectorAll("span");
          for (var j = 0; j < spans.length; j += 1) {
            if ((spans[j].textContent || "").trim()) {
              spans[j].textContent = LABEL;
              replaced = true;
              break;
            }
          }
          if (!replaced) item.appendChild(document.createTextNode(LABEL));
          item.addEventListener("click", function (event) {
            try {
              event.preventDefault();
              event.stopPropagation();
              if (event.stopImmediatePropagation) event.stopImmediatePropagation();
            } catch (e) {
            }
            openInBrowser(href);
            closeMenu();
          }, true);
          menu.appendChild(item);
        } catch (e) {
        }
      }

      var scheduled = false;
      function schedule() {
        if (scheduled) return;
        scheduled = true;
        setTimeout(function () {
          scheduled = false;
          try {
            var menus = document.querySelectorAll(MENU_SELECTOR);
            for (var i = 0; i < menus.length; i += 1) addTo(menus[i]);
          } catch (e) {
          }
        }, 20);
      }

      try {
        new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
      } catch (e) {
      }
      schedule();
    } catch (e) {
    }
  }

  installAccessibilityNotice();
  installKeyboardGuard();
  installAttachRecovery();
  installBrowserEntry();
  installMessageBrowserEntry();



  var existing = window.ogb;
  if (existing && typeof existing === "object") {
    for (var key in ogb) {
      if (Object.prototype.hasOwnProperty.call(ogb, key)) existing[key] = ogb[key];
    }
  } else {
    window.ogb = ogb;
  }
})();
