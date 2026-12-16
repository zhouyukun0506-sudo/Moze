#!/usr/bin/env node
/*
 * OpenMausBot's built-in Android device MCP server.
 *
 * Runs as an ordinary MCP stdio server inside the on-device harness (spawned by
 * the OpenMausBot server over config.json's mcpServers entry). It is a thin,
 * permission-respecting client of the app's loopback bridge: the bridge owns
 * Android permissions, notifications, speech, sharing and workspace storage,
 * and authenticates every call with a per-boot bearer token.
 *
 * Nothing here reaches the network beyond 127.0.0.1.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const PROTOCOL_VERSION = "2025-06-18";
const SERVER_INFO = { name: "android-device", title: "Android device", version: "1.0.0" };

const TOOLS = [
  {
    name: "android_device_info",
    title: "Android device info",
    description: "Model, Android version, battery charge and charging state, network type (Wi-Fi or cellular), internal storage free/total, and the active workspace directory.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "android_clipboard",
    title: "Android clipboard",
    description: "Read the phone's clipboard ({ action: \"get\" }) or write text to it ({ action: \"set\", text }).",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["get", "set"] },
        text: { type: "string", description: "Text to place on the clipboard when action is set." },
      },
      required: ["action"],
      additionalProperties: false,
    },
  },
  {
    name: "android_notify",
    title: "Android notification",
    description: "Post a native Android notification that opens OpenMausBot when tapped.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string" },
        body: { type: "string" },
        botId: { type: "string" },
        threadId: { type: "string" },
      },
      required: ["title"],
      additionalProperties: false,
    },
  },
  {
    name: "android_tts",
    title: "Android text to speech",
    description: "Speak text aloud with the phone's own TextToSpeech engine, or stop speaking ({ action: \"stop\" }).",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["speak", "stop"] },
        text: { type: "string" },
        language: { type: "string", description: "BCP-47 language tag, e.g. en-US." },
      },
      required: ["action"],
      additionalProperties: false,
    },
  },
  {
    name: "android_vibrate",
    title: "Android vibrate",
    description: "A gentle haptic alert on the phone.",
    inputSchema: {
      type: "object",
      properties: { durationMs: { type: "number", minimum: 10, maximum: 2000 } },
      additionalProperties: false,
    },
  },
  {
    name: "android_share",
    title: "Android share sheet",
    description: "Open the Android Share Sheet with text, a URL, or a workspace file; a URL with no text opens in the default browser instead.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string" },
        url: { type: "string" },
        filePath: { type: "string" },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_workspace_files",
    title: "Android workspace files",
    description: "List files in the active workspace, or export one to the Android Share Sheet.",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["list", "export"] },
        path: { type: "string", description: "Relative path inside the active workspace (list uses the folder, export uses the file)." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_task_status",
    title: "Android task status",
    description: "Show or update the phone's Live Update status pill (the notification / ColorOS fluid cloud card) for the current AI task. Call with no arguments to read it; pass state/title/detail/progress/target to update it (state: idle | thinking | operating_phone | organizing_files | paused | done | error; progress 0-100).",
    inputSchema: {
      type: "object",
      properties: {
        state: { type: "string", enum: ["idle", "thinking", "operating_phone", "organizing_files", "paused", "done", "error"] },
        title: { type: "string" },
        detail: { type: "string" },
        progress: { type: "integer", minimum: -1, maximum: 100 },
        target: { type: "string", description: "App or bot the task is working on." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_virtual_screen",
    title: "Android virtual screen",
    description:
      "Show one of Moze's virtual screens in the chat: the conversation and the tools are full-screen peers on one horizontal curtain, one visible at a time, and the person swipes between them. Use this to open the chat's Browser screen with a URL, or to bring the Activity, Find, Files or Tasks screen to the front next to the conversation instead of covering it.",
    inputSchema: {
      type: "object",
      properties: {
        screen: {
          type: "string",
          enum: ["chat", "activity", "find", "files", "tasks", "browser"],
          description: "Which virtual screen to show. Defaults to browser.",
        },
        url: {
          type: "string",
          description: "http:// or https:// address to load when screen is browser.",
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_web_open",
    title: "Android web open",
    description: "Open a URL in the phone's built-in virtual browser (an isolated Android WebView inside the OpenMausBot app, no desktop Chrome needed). Waits for the page to finish loading and returns { url, title, loading, elements[], text }. Only http:// and https:// URLs are allowed.",
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", description: "http:// or https:// URL to load." },
        desktopMode: { type: "boolean", description: "Desktop UA + wide viewport (1280x800) instead of the 412x915 phone viewport." },
        width: { type: "number", description: "Viewport width in CSS px (default 412, or 1280 in desktop mode)." },
        height: { type: "number", description: "Viewport height in CSS px (default 915, or 800 in desktop mode)." },
        timeoutMs: { type: "integer", minimum: 2000, maximum: 90000, description: "Load budget (default 20000)." },
      },
      required: ["url"],
      additionalProperties: false,
    },
  },
  {
    name: "android_web_state",
    title: "Android web state",
    description: "Snapshot the virtual browser page: visible interactive elements (ref, tag, role, type, text, placeholder, href, selector, rect - password values are NEVER read and show as \"[REDACTED]\"), a page text excerpt, and with screenshot: true a PNG capture saved into the workspace captures/ folder.",
    inputSchema: {
      type: "object",
      properties: {
        includeText: { type: "boolean", description: "Include the page text excerpt (default true)." },
        includeElements: { type: "boolean", description: "Include interactive elements (default true)." },
        screenshot: { type: "boolean", description: "Capture a PNG into workspace/captures/ (default false). Refused during a human takeover." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_web_act",
    title: "Android web act",
    description: "Act on the virtual browser page and get the settled state in one call. action: click (ref/selector or x/y), type (real focus + value setter + input/change events), scroll (dx/dy), back, eval (script), wait (selector until visible/gone), or sequence (steps array). Returns the post-action page state (url, title, elements[], text).",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["click", "type", "scroll", "back", "eval", "wait", "sequence"] },
        ref: { type: "integer", description: "Element ref from the last android_web_state (used with click/type)." },
        selector: { type: "string", description: "CSS selector alternative to ref." },
        x: { type: "number", description: "Coordinate tap x (click)." },
        y: { type: "number", description: "Coordinate tap y (click)." },
        text: { type: "string", description: "Text to type (action=type)." },
        dx: { type: "number", description: "Horizontal scroll delta (action=scroll)." },
        dy: { type: "number", description: "Vertical scroll delta (action=scroll)." },
        script: { type: "string", description: "JavaScript to evaluate (action=eval)." },
        gone: { type: "boolean", description: "wait until the selector disappears (action=wait)." },
        steps: {
          type: "array",
          maxItems: 10,
          description: "action=sequence: up to 10 steps, each like { action, ref, selector, x, y, text, dx, dy, script }.",
          items: { type: "object" },
        },
        timeoutMs: { type: "integer", minimum: 1000, maximum: 60000, description: "Wait/eval budget (default 12000)." },
      },
      required: ["action"],
      additionalProperties: false,
    },
  },
  {
    name: "android_web_takeover",
    title: "Android web takeover",
    description: "Hand the virtual browser to the human for login / 2FA / captcha / payment: shows the live page fullscreen with a \"Human Takeover Required\" banner and a Done / Hand back to AI button, and pauses agent screenshots. Call with { action: \"close\" } when it is your turn again (or ask the person to tap Done).",
    inputSchema: {
      type: "object",
      properties: {
        reason: { type: "string", description: "Why the human is needed, shown in the banner." },
        action: { type: "string", enum: ["request", "close"], description: "request (default) opens the takeover, close hands back." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "browser_open",
    title: "Open the in-app browser",
    description: "Open a page in the phone's VISIBLE in-app browser: a real, multi-tab native browser window the person can see and touch (tabs, find-in-page, share, zoom, desktop/mobile user agent, downloads and uploads). Use it when the person asks to open or show a site, when a page is part of the answer, or when you need the page's URL/title/screenshot. For invisible automation that must not cover the app use android_web_*. Only http:// and https:// addresses are accepted; loopback addresses (including OpenMausBot's own services) and URLs with embedded credentials are refused. The page opens over the app; the person can watch and take over. Each bot has its own persistent browser profile when botId is given, so sign-ins stay per bot. After opening, read the page with browser_state.",
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", minLength: 1, description: "http:// or https:// address to load." },
        target: {
          type: "string",
          enum: ["auto", "window", "split"],
          description: "Where to show the page. auto (default) uses the chat's embedded browser pane when it is open and the full-screen browser window otherwise; window always opens the full-screen browser; split asks for the chat pane (it falls back to the full-screen window while the curtain is disabled).",
        },
        botId: { type: "string", description: "Bot whose persistent browser profile to use (keeps that bot's site sign-ins separate)." },
        threadId: { type: "string", description: "Thread that asked for the browser; recorded in the browser state." },
        newTab: { type: "boolean", description: "Open the address in a new tab instead of the current tab." },
      },
      required: ["url"],
      additionalProperties: false,
    },
  },
  {
    name: "browser_navigate",
    title: "Navigate the in-app browser",
    description: "Load another http:// or https:// address in the current in-app browser tab and return the settled state (url, title, loading, tabs, error). Same address safety rules as browser_open.",
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", minLength: 1, description: "http:// or https:// address to load." },
      },
      required: ["url"],
      additionalProperties: false,
    },
  },
  {
    name: "browser_state",
    title: "Read the in-app browser",
    description: "Read the visible in-app browser: open, url, title, loading, progress, error, tabs [{tabId, title, url, active, loading}], canGoBack/canGoForward, zoom, userAgent, find result and the per-bot profile. includeText (default true) adds a page-text excerpt; screenshot: true saves a PNG of the page under the workspace captures/ folder and returns its absolute path as screenshot.file (show or report that path - do not claim to see pixels you did not receive).",
    inputSchema: {
      type: "object",
      properties: {
        includeText: { type: "boolean", description: "Include a page-text excerpt (default true)." },
        screenshot: { type: "boolean", description: "Save a PNG of the visible page into workspace captures/ (default false)." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "browser_screenshot",
    title: "Screenshot the in-app browser",
    description: "Capture a PNG of the page visible in the in-app browser into the active workspace's captures/ folder. Returns screenshot.file (absolute path), bytes, url, title and size. Paths are workspace files: report the path or show it with the app's viewers.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "browser_back",
    title: "Go back in the in-app browser",
    description: "Go back one history entry in the active in-app browser tab and return the settled state (url, title, tabs).",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "browser_tab_new",
    title: "Open an in-app browser tab",
    description: "Open a new tab in the in-app browser at an http:// or https:// address (the browser opens first if needed) and return the settled state with the tab list. Use the tabId values from browser_state.",
    inputSchema: {
      type: "object",
      properties: {
        url: { type: "string", minLength: 1, description: "http:// or https:// address for the new tab." },
      },
      required: ["url"],
      additionalProperties: false,
    },
  },
  {
    name: "browser_tab_close",
    title: "Close an in-app browser tab",
    description: "Close one tab of the in-app browser by tabId (from browser_state) and return the settled state. Closing the last tab closes the browser window.",
    inputSchema: {
      type: "object",
      properties: {
        tabId: { type: "string", minLength: 1, description: "tabId from browser_state." },
      },
      required: ["tabId"],
      additionalProperties: false,
    },
  },
  {
    name: "browser_find",
    title: "Find text in the in-app browser",
    description: "Find text in the page shown by the in-app browser (find-in-page), highlight the first match and return the settled state including find {open, query, matches, active}. Use the person's own words for the search text.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string", minLength: 1, maxLength: 500, description: "Text to find in the current page." },
      },
      required: ["text"],
      additionalProperties: false,
    },
  },
  {
    name: "browser_close",
    title: "Close the in-app browser",
    description: "Close the in-app browser window (all its tabs) and return the closed state. Use it when the person is done with the page or when the next step should have the screen back.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "android_files_list",
    title: "Android file list",
    description: "List a folder on the phone inside an authorized scope: the app workspace (always), /storage/emulated/0/Download and Documents (with media permission), or a folder the person granted in the Control Center (pass \"path\": \"saf:0\" for the first granted folder). Includes name, size and modified time.",
    inputSchema: {
      type: "object",
      properties: {
        path: { type: "string", description: "Absolute path, or saf:<index> for a granted SAF folder. Empty = active workspace, else Download." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_files_search",
    title: "Android file search",
    description: "Search files by name fragment, extension and/or recency inside an authorized scope (recursive, capped).",
    inputSchema: {
      type: "object",
      properties: {
        path: { type: "string", description: "Folder to search. Empty = active workspace, else Download." },
        query: { type: "string", description: "Case-insensitive name fragment." },
        ext: { type: "string", description: "Extension without the dot, e.g. pdf." },
        newerThanMs: { type: "number", description: "Only files modified within the last N milliseconds." },
        limit: { type: "integer", minimum: 1, maximum: 200 },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_files_read",
    title: "Android file read",
    description: "Read a text file (or metadata) from an authorized scope with a size limit. Binary files return metadata only.",
    inputSchema: {
      type: "object",
      properties: {
        path: { type: "string" },
        maxBytes: { type: "number", description: "Maximum text bytes to return (default 65536, max 1000000)." },
      },
      required: ["path"],
      additionalProperties: false,
    },
  },
  {
    name: "android_files_organize",
    title: "Android file organizer",
    description: "Organize files inside authorized scopes: mkdir, move, copy or rename. Typical use: tidy /storage/emulated/0/Download into Pictures/Documents/Audio folders.",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["mkdir", "move", "copy", "rename"] },
        from: { type: "string", description: "Source path (mkdir: the folder to create)." },
        to: { type: "string", description: "Destination path (move/copy/rename only)." },
      },
      required: ["action"],
      additionalProperties: false,
    },
  },
  {
    name: "android_files_trash",
    title: "Android file trash",
    description: "Reversibly delete a file or folder: it is moved into the app's .trash folder instead of being destroyed. Restore = move it back.",
    inputSchema: {
      type: "object",
      properties: {
        path: { type: "string" },
      },
      required: ["path"],
      additionalProperties: false,
    },
  },
  {
    name: "android_safety_policy",
    title: "Android safety policy",
    description: "Read the SafetyPolicy state (granted scopes, All-Files toggle, deny-list) or change its mode (action: status | set-mode | refresh; mode: confirm | allow-authorized | read-only). System paths and credentials are always denied.",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["status", "set-mode", "refresh"] },
        mode: { type: "string", enum: ["confirm", "allow-authorized", "read-only"] },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_tree",
    title: "Android UI tree",
    description: "Dump the current screen as a compact node list: bounds [x,y,w,h], center [cx,cy] for tappable nodes, text, contentDescription, viewId, clickable/editable/scrollable flags, foreground package, and paused state. Nodes are pruned (invisible/zero-area dropped, child labels collapsed onto their clickable containers). PREFER the \"tree\" field returned by action tools (tap/swipe/type/launch/wait/scroll_find/sequence return it by default) - only call this for a fresh look without acting. Optional query filters to matching nodes + their clickable ancestors. Requires Accessibility Phone Control; refused on sensitive screens (permission dialogs, password fields, banking).",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "Optional: only nodes whose text/contentDescription/viewId contain this (plus their clickable ancestors)." },
        maxNodes: { type: "integer", minimum: 20, maximum: 260, description: "Node budget (default 160)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_tap",
    title: "Android UI tap",
    description: "Tap the screen at x,y or resolve text/viewId to a node first (a non-clickable match walks up to a clickable ancestor; native views use a fast ACTION_CLICK). The virtual cursor glides there, the Apple Intelligence glow pulses, the tap dispatches, and the call returns after the UI settles - together with the next screen's UI tree when returnTree is true (default). Refused while paused or on sensitive screens.",
    inputSchema: {
      type: "object",
      properties: {
        x: { type: "number" },
        y: { type: "number" },
        text: { type: "string", description: "Alternative to x/y: tap the first node whose text or contentDescription contains this." },
        viewId: { type: "string", description: "Alternative to x/y: tap the first node with this view id." },
        returnTree: { type: "boolean", description: "Include the post-action UI tree in the result (default true). Set false to keep the payload small." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_long_press",
    title: "Android UI long press",
    description: "Long-press at x,y for durationMs (default 600). Same cursor/glow feedback as tap; returns the settled UI tree when returnTree is true (default).",
    inputSchema: {
      type: "object",
      properties: {
        x: { type: "number" },
        y: { type: "number" },
        durationMs: { type: "number", minimum: 400, maximum: 8000 },
        returnTree: { type: "boolean", description: "Include the post-action UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      required: ["x", "y"],
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_swipe",
    title: "Android UI swipe",
    description: "Swipe from x1,y1 to x2,y2 over durationMs. The cursor drags a fading trail along the arc, the gesture dispatches, and the call waits for scroll/content events to quiet before returning (with the settled UI tree when returnTree is true, default).",
    inputSchema: {
      type: "object",
      properties: {
        x1: { type: "number" },
        y1: { type: "number" },
        x2: { type: "number" },
        y2: { type: "number" },
        durationMs: { type: "number", minimum: 120, maximum: 10000 },
        returnTree: { type: "boolean", description: "Include the post-action UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      required: ["x1", "y1", "x2", "y2"],
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_type",
    title: "Android UI type",
    description: "Type text into the focused (or first editable) field via the accessibility set-text action (clipboard paste fallback for WebView/React fields). The cursor glides to the field first; returns the settled UI tree when returnTree is true (default).",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string" },
        returnTree: { type: "boolean", description: "Include the post-action UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      required: ["text"],
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_global",
    title: "Android UI global action",
    description: "Perform a global action: back, home, recents or notifications. Returns the settled UI tree when returnTree is true (default).",
    inputSchema: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["back", "home", "recents", "notifications"] },
        returnTree: { type: "boolean", description: "Include the post-action UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      required: ["action"],
      additionalProperties: false,
    },
  },
  {
    name: "android_launch_app",
    title: "Android launch app",
    description: "Launch an installed app by packageName or by its visible name (resolved through the launcher list). Returns the settled UI tree of the launched app when returnTree is true (default).",
    inputSchema: {
      type: "object",
      properties: {
        packageName: { type: "string" },
        appName: { type: "string" },
        returnTree: { type: "boolean", description: "Include the post-launch UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id (launches onto it, leaving the main screen untouched)." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_scroll_find",
    title: "Android scroll and find",
    description: "Scroll a list until a node matching text/viewId is visible: smooth swipes + event-driven settle + selector scan per step (checks the current screen first). Stops when found, after maxScrolls, or when the viewport stops changing twice. Use this instead of manual swipe-then-android_ui_tree loops. With tap: true it taps the matched element in the same call. Returns { found, scrolls, tapped, match, tree }.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string", description: "Text/contentDescription fragment to find." },
        viewId: { type: "string", description: "View id (without package prefix) to find." },
        direction: { type: "string", enum: ["down", "up"], description: "Scroll direction (default down)." },
        maxScrolls: { type: "integer", minimum: 1, maximum: 12, description: "Scroll attempts (default 5)." },
        tap: { type: "boolean", description: "Tap the matched element once found (default false)." },
        returnTree: { type: "boolean", description: "Include the final UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_wait",
    title: "Android UI wait",
    description: "Wait until a selector (text/viewId) appears or disappears (gone: true), or until a packageName becomes foreground. Wakes on accessibility events instead of fixed polling - faster and cheaper than sleep + android_ui_tree loops. Returns { matched, elapsedMs, tree }.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string", description: "Text/contentDescription fragment to wait for." },
        viewId: { type: "string", description: "View id (without package prefix) to wait for." },
        packageName: { type: "string", description: "Wait until this package is foreground." },
        gone: { type: "boolean", description: "Wait for the selector to disappear (default false)." },
        timeoutMs: { type: "integer", minimum: 300, maximum: 15000, description: "Wait budget (default 5000)." },
        returnTree: { type: "boolean", description: "Include the current UI tree (default true)." },
        displayId: { type: "integer", description: "Optional display: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_ui_sequence",
    title: "Android UI step sequence",
    description: "Run up to 12 deterministic phone steps in ONE call: launch, wait, tap, long_press, swipe, scroll_find, type, global or sleep. The Apple Intelligence glow stays continuously lit and progress updates while it runs. Use this for multi-step UI flows (open app -> wait for screen -> tap -> type) instead of one tool call per step. Steps: { action, packageName/appName, text, viewId, x, y, x1/y1/x2/y2, durationMs, direction, maxScrolls, tap, ms, timeoutMs, gone, optional }. optional: true skips dismissible popups/banners without failing the sequence. stopOnError (default true) aborts at the first failing step.",
    inputSchema: {
      type: "object",
      properties: {
        steps: {
          type: "array",
          maxItems: 12,
          items: {
            type: "object",
            properties: {
              action: { type: "string", enum: ["launch", "wait", "tap", "long_press", "swipe", "scroll_find", "type", "global", "sleep"] },
              packageName: { type: "string" },
              appName: { type: "string" },
              text: { type: "string" },
              viewId: { type: "string" },
              x: { type: "number" },
              y: { type: "number" },
              x1: { type: "number" },
              y1: { type: "number" },
              x2: { type: "number" },
              y2: { type: "number" },
              durationMs: { type: "number" },
              direction: { type: "string", enum: ["down", "up"] },
              maxScrolls: { type: "integer", minimum: 1, maximum: 12 },
              tap: { type: "boolean" },
              ms: { type: "number", description: "sleep step duration (50-5000)." },
              timeoutMs: { type: "integer", minimum: 300, maximum: 15000, description: "wait step budget (default 5000)." },
              gone: { type: "boolean" },
              optional: { type: "boolean", description: "Skip this step on failure (popups/banners)." },
              displayId: { type: "integer", description: "Optional display for this step (default: the sequence-level displayId or the main screen)." },
            },
            required: ["action"],
          },
        },
        stopOnError: { type: "boolean", description: "Abort the sequence at the first failing step (default true)." },
        returnTree: { type: "boolean", description: "Include the final UI tree (default true)." },
        displayId: { type: "integer", description: "Optional default display for every step: 0 = main screen (default), or a controlled VirtualDisplay id." },
      },
      required: ["steps"],
      additionalProperties: false,
    },
  },
  {
    name: "android_vdisplay_status",
    title: "Android virtual display status",
    description: "Wireless debugging pairing/connection state plus the active shell-hosted controlled VirtualDisplay (displayId, dimensions, daemon liveness). Optional feature: enable it in the app's Control Center (Wireless debugging virtual display).",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "android_vdisplay_create",
    title: "Android virtual display create",
    description: "Create (or reuse) a controlled VirtualDisplay through the paired ADB shell (shell-hosted daemon; apps launched onto it do NOT touch the main screen). Returns { displayId, width, height, dpi }.",
    inputSchema: {
      type: "object",
      properties: {
        width: { type: "integer", minimum: 240, maximum: 1920, description: "Default 720." },
        height: { type: "integer", minimum: 240, maximum: 2560, description: "Default 1280." },
        dpi: { type: "integer", minimum: 120, maximum: 640, description: "Default 280." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_vdisplay_launch",
    title: "Android virtual display launch",
    description: "Launch an app ONTO the controlled VirtualDisplay (am start --display <id>), leaving the main screen untouched. Resolve by packageName or visible appName.",
    inputSchema: {
      type: "object",
      properties: {
        packageName: { type: "string" },
        appName: { type: "string", description: "Visible name, resolved through the launcher list." },
        displayId: { type: "integer", description: "Optional target display (default: the active controlled display)." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_vdisplay_screenshot",
    title: "Android virtual display screenshot",
    description: "Capture a PNG frame of the controlled VirtualDisplay into workspace/captures/vdisplay-*.png and return { file, bytes, displayId }.",
    inputSchema: {
      type: "object",
      properties: {
        displayId: { type: "integer", description: "Optional: only the active controlled display is captured." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_vdisplay_close",
    title: "Android virtual display close",
    description: "Tear down the controlled VirtualDisplay cleanly (daemon release + state cleared).",
    inputSchema: {
      type: "object",
      properties: {
        displayId: { type: "integer", description: "Optional: only the active controlled display is closed." },
      },
      additionalProperties: false,
    },
  },
  {
    name: "android_intelligence_ui",
    title: "Android intelligence UI widget",
    description: "Register an interactive ChatGPT-style Intelligence UI widget and get a ready-to-embed ```intelligence-ui fenced block to include in your reply. kind: math-explorer (sliders+readouts+plot), calculator, chart (bar|line|area|donut|pie|scatter), quiz, cards, comparison, table (columns/rows), dashboard (metrics), tasks (checklist items), form (fields), diagram (nodes/edges), gallery (items), map (markers), accordion (sections), actions (prompt buttons), weather, finance, sports, shopping, restaurant, writing, code, or html (self-contained HTML/SVG/Canvas). JSON kinds pass spec; html passes html (no external <script src> - widgets must work offline). Large payloads (>3KB or inlinePreferred=false) embed as a {\"widgetId\"} reference; the widget runtime resolves it on device. Optional state seeds widgetState.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string", description: "Widget title shown in the widget header (max 80 chars)." },
        kind: { type: "string", enum: [
          "math-explorer", "calculator", "chart", "quiz", "cards", "comparison", "table",
          "dashboard", "tasks", "form", "diagram", "gallery", "map", "accordion", "actions",
          "weather", "finance", "sports", "shopping", "restaurant", "writing", "code", "html",
        ] },
        spec: { type: "object", description: "Widget payload for JSON kinds: sliders/readouts/plot, series/labels, questions/options, cards/filters, columns/rows, metrics, items, fields, nodes/edges, markers, sections, actions, hours/days, matches, products, restaurants, body, code." },
        html: { type: "string", description: "Self-contained HTML body for kind=html (no external scripts/styles; inline CSS/SVG/Canvas only)." },
        state: { type: "object", description: "Initial widgetState handed to the widget on first load." },
        inlinePreferred: { type: "boolean", description: "Inline the full payload in the embed block when it fits (default true; >3KB always embeds by widgetId)." },
      },
      required: ["title", "kind"],
      additionalProperties: false,
    },
  },
];

/**
 * Candidate paths for the per-boot bridge descriptor, probed in order until
 * one parses as a live `{port, token}`.
 *
 * The normal path is `OMB_ANDROID_BRIDGE_FILE` (set by AppEnv.environment()),
 * but a driver that spawns this MCP server with a stripped environment (Codex's
 * shell_environment_policy removes OMB_* variables) must still find the
 * descriptor on its own:
 *
 *   - server.mjs always lives at <filesDir>/harnesses/android-mcp/server.mjs,
 *     so `../../device-bridge.json` resolves to <filesDir>/device-bridge.json
 *     with zero environment dependency;
 *   - HOME is <filesDir>/home, so `dirname(HOME)` is also <filesDir>.
 */
function bridgeTarget() {
  const here = dirname(fileURLToPath(import.meta.url));
  const candidates = [
    process.env.OMB_ANDROID_BRIDGE_FILE || "",
    process.env.OMB_DEVICE_BRIDGE_FILE || "",
    process.env.OMB_APP_DIR ? join(process.env.OMB_APP_DIR, "device-bridge.json") : "",
    join(here, "..", "..", "device-bridge.json"),
    process.env.HOME ? join(dirname(process.env.HOME), "device-bridge.json") : "",
  ];
  for (const file of candidates) {
    if (!file) continue;
    try {
      const parsed = JSON.parse(readFileSync(file, "utf8"));
      if (parsed && Number(parsed.port) > 0 && typeof parsed.token === "string") {
        return { port: Number(parsed.port), token: parsed.token };
      }
    } catch {
      // Missing or mid-rewrite descriptor (the service writes it atomically
      // via a .tmp rename); probe the next candidate.
    }
  }
  const port = Number(process.env.OMB_DEVICE_BRIDGE_PORT || 0);
  const token = process.env.OMB_DEVICE_BRIDGE_TOKEN || "";
  return port > 0 && token ? { port, token } : null;
}

const DEFAULT_TIMEOUT_MS = 35_000;
const TOOL_TIMEOUT_MS = {
  // Long-running tools: a wait can hold its whole budget, a sequence can run
  // a dozen steps (several of them waits) inside one bridge call, and a web
  // open can hold its full load budget on a slow page.
  android_ui_wait: 45_000,
  android_ui_sequence: 120_000,
  android_web_open: 100_000,
  android_web_state: 45_000,
  android_web_act: 90_000,
  android_web_takeover: 30_000,
  browser_open: 100_000,
  browser_navigate: 60_000,
  browser_state: 45_000,
  browser_screenshot: 30_000,
  browser_back: 60_000,
  browser_tab_new: 60_000,
  browser_tab_close: 45_000,
  browser_find: 45_000,
  browser_close: 45_000,
  android_virtual_screen: 10_000,
  android_vdisplay_create: 45_000,
  android_vdisplay_launch: 45_000,
  android_vdisplay_screenshot: 30_000,
};

/**
 * The model-facing names are short (`browser_*`) so the tool list stays cheap;
 * the device bridge's own vocabulary is the long-standing `android_browser_*`
 * set (DeviceBridgeServer/WebBridgeServer dispatch on it). One mapping table
 * keeps the model surface and the bridge contract independent.
 */
const BRIDGE_TOOL = {
  android_virtual_screen: "android_virtual_screen",
  browser_open: "android_browser_open",
  browser_navigate: "android_browser_act",
  browser_state: "android_browser_state",
  browser_screenshot: "android_browser_screenshot",
  browser_back: "android_browser_act",
  browser_tab_new: "android_browser_act",
  browser_tab_close: "android_browser_act",
  browser_find: "android_browser_act",
  browser_close: "android_browser_act",
};
const BROWSER_URL_TOOLS = new Set(["browser_open", "browser_navigate", "browser_tab_new"]);

/** Loopback, undefined, link-local and metadata hosts never load: they are either
 * OpenMausBot's own services or not the web. */
const REFUSED_HOST = /^(?:localhost|[\w-]+\.localhost|127(?:\.\d{1,3}){3}|0\.0\.0\.0|169\.254(?:\.\d{1,3}){2}|::1?|0:0:0:0:0:0:0:1|metadata\.google\.internal)$/i;

/** Safe http(s) URL check shared by every tool that takes an address. */
function checkedBrowserUrl(value) {
  const raw = typeof value === "string" ? value.trim() : "";
  if (!raw) throw new Error("An http:// or https:// address is required.");
  let parsed;
  try {
    parsed = new URL(raw);
  } catch {
    throw new Error(`That is not a valid http:// or https:// address: ${raw}`);
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    throw new Error("Only http:// and https:// addresses can open in the in-app browser.");
  }
  if (parsed.username || parsed.password) throw new Error("Addresses with embedded credentials are refused.");
  const host = parsed.hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (!host) throw new Error("That address has no host.");
  if (REFUSED_HOST.test(host) || host.startsWith("fe80:") || host === "::") {
    throw new Error("Loopback and OpenMausBot service addresses are kept out of the in-app browser.");
  }
  return parsed.href;
}

/** Maps a model tool call onto the bridge call: tool name plus bridge args. */
function bridgeCall(name, args) {
  const input = args && typeof args === "object" && !Array.isArray(args) ? { ...args } : {};
  if (BROWSER_URL_TOOLS.has(name)) input.url = checkedBrowserUrl(input.url);
  switch (name) {
    case "browser_open": {
      const target = typeof input.target === "string" ? input.target.trim().toLowerCase() : "auto";
      if (target === "auto") delete input.target;
      else if (target === "window" || target === "split") input.target = target;
      else throw new Error('target must be "auto", "window" or "split".');
      return { tool: BRIDGE_TOOL[name], args: input, timeoutMs: TOOL_TIMEOUT_MS[name] };
    }
    case "browser_navigate":
      return { tool: "android_browser_act", args: { action: "navigate", url: input.url }, timeoutMs: TOOL_TIMEOUT_MS[name] };
    case "browser_back":
      return { tool: "android_browser_act", args: { action: "back" }, timeoutMs: TOOL_TIMEOUT_MS[name] };
    case "browser_tab_new":
      return { tool: "android_browser_act", args: { action: "tab_new", url: input.url }, timeoutMs: TOOL_TIMEOUT_MS[name] };
    case "browser_tab_close":
      return { tool: "android_browser_act", args: { action: "tab_close", tabId: String(input.tabId || "") }, timeoutMs: TOOL_TIMEOUT_MS[name] };
    case "browser_find":
      return { tool: "android_browser_act", args: { action: "find", text: String(input.text || "") }, timeoutMs: TOOL_TIMEOUT_MS[name] };
    case "browser_close":
      return { tool: "android_browser_act", args: { action: "close" }, timeoutMs: TOOL_TIMEOUT_MS[name] };
    default:
      return { tool: BRIDGE_TOOL[name], args: input, timeoutMs: TOOL_TIMEOUT_MS[name] };
  }
}

/** A bridge refusal is a tool error, never a successful empty answer. */
function bridgeResult(name, result) {
  if (name === "browser_state") {
    // A closed browser is a valid state to report, not a tool failure.
    if (result && result.ok === false) {
      const state = result.state && typeof result.state === "object" ? result.state : {};
      return {
        open: false,
        url: state.url ?? null,
        title: state.title ?? null,
        loading: false,
        tabs: Array.isArray(state.tabs) ? state.tabs : [],
        error: result.error || "The in-app browser is not open.",
      };
    }
    return result;
  }
  if (name === "browser_screenshot" && result && result.ok === true && result.screenshot) return result.screenshot;
  if (result && typeof result === "object" && result.ok === false) {
    throw new Error(result.error || "The in-app browser refused the call.");
  }
  return result;
}

async function callBridge(tool, args, timeoutMs) {
  const target = bridgeTarget();
  if (!target) {
    throw new Error("The Android device bridge is not running. Open the OpenMausBot app and try again.");
  }
  const response = await fetch(`http://127.0.0.1:${target.port}/call`, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${target.token}` },
    body: JSON.stringify({ tool, args: args || {} }),
    signal: AbortSignal.timeout(timeoutMs || TOOL_TIMEOUT_MS[tool] || DEFAULT_TIMEOUT_MS),
  });
  const payload = await response.json().catch(() => null);
  if (!response.ok) throw new Error(payload && payload.error ? payload.error : `Android bridge answered ${response.status}`);
  if (!payload || payload.ok !== true) throw new Error(payload && payload.error ? payload.error : "The Android bridge did not answer.");
  return payload.result;
}

function reply(id, result) {
  process.stdout.write(`${JSON.stringify({ jsonrpc: "2.0", id, result })}\n`);
}

function fail(id, code, message) {
  process.stdout.write(`${JSON.stringify({ jsonrpc: "2.0", id, error: { code, message } })}\n`);
}

async function handle(message) {
  const { id, method, params } = message;
  if (id === undefined || id === null) return; // notification
  if (method === "initialize") {
    return reply(id, {
      protocolVersion: params && typeof params.protocolVersion === "string" ? params.protocolVersion : PROTOCOL_VERSION,
      capabilities: { tools: { listChanged: false } },
      serverInfo: SERVER_INFO,
    });
  }
  if (method === "ping") return reply(id, {});
  if (method === "tools/list") return reply(id, { tools: TOOLS });
  if (method === "tools/call") {
    const name = params && typeof params.name === "string" ? params.name : "";
    const tool = TOOLS.find((candidate) => candidate.name === name);
    if (!tool) return reply(id, { content: [{ type: "text", text: `Unknown Android tool: ${name}` }], isError: true });
    try {
      const call = bridgeCall(name, params && typeof params.arguments === "object" ? params.arguments : {});
      const result = bridgeResult(name, await callBridge(call.tool, call.args, call.timeoutMs));
      return reply(id, { content: [{ type: "text", text: typeof result === "string" ? result : JSON.stringify(result, null, 2) }], isError: false });
    } catch (error) {
      return reply(id, { content: [{ type: "text", text: String(error && error.message ? error.message : error) }], isError: true });
    }
  }
  return fail(id, -32601, `Method not found: ${method}`);
}

if (process.argv.includes("--self-test")) {
  process.stdout.write(`${JSON.stringify({ server: SERVER_INFO, tools: TOOLS.map((tool) => tool.name) })}\n`);
  process.exit(0);
}

let buffer = "";
let pending = 0;
let ended = false;
function finishWhenIdle() {
  if (ended && pending === 0) process.exit(0);
}
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buffer += chunk;
  let newline;
  while ((newline = buffer.indexOf("\n")) >= 0) {
    const line = buffer.slice(0, newline).trim();
    buffer = buffer.slice(newline + 1);
    if (!line) continue;
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      continue;
    }
    pending += 1;
    void handle(message)
      .catch((error) => {
        if (message && message.id !== undefined) fail(message.id, -32603, String(error && error.message ? error.message : error));
      })
      .finally(() => {
        pending -= 1;
        finishWhenIdle();
      });
  }
});
process.stdin.on("end", () => {
  ended = true;
  finishWhenIdle();
});
