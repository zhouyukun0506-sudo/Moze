package com.openmausbot.android.feature.chat

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.webkit.WebView
import android.widget.Toast
import androidx.core.content.ContextCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.openmausbot.android.BuildConfig

/**
 * The one flag and the one entry point that put native chat in front of the
 * WebView chat.
 *
 * `NATIVE_CHAT = false` keeps the shipped app exactly as it is: the WebView
 * loads its own chat, nothing intercepts clicks, and the deep link is ignored.
 * Flipping the constant turns on three additive paths:
 *
 *  1. [open] starts [ChatNativeActivity] for a bot (and optionally a thread) —
 *     the new native Home calls it from its bot list.
 *  2. `installDocumentStart` adds a capture-phase click listener on the
 *     WebView page that recognises the home's bot rows and asks the native
 *     side to open the chat instead, calling the existing
 *     `window.OgbAndroid.request(...)` bridge (no change to `ogb-shim.js`).
 *  3. `ombnative://chat?botId=...&threadId=...` links go through the exported
 *     MainActivity, which forwards them to [ChatNativeActivity].
 *
 * The thread itself is still reachable by the WebView's own routes when the
 * flag is off; none of these hooks run then.
 */
object NativeChatFlags {
    /** Behind this flag native chat is off and the WebView remains the chat surface. */
    const val NATIVE_CHAT = true

    /**
     * Per-launch opt-in used by the verification scripts, exactly like
     * `AppFlags.EXTRA_FORCE_SHELL`: a debug build launched with
     * `--ez com.openmausbot.android.extra.NATIVE_CHAT true` (on MainActivity)
     * gets the native chat for that process, so `staging-check/native-chat-smoke.sh`
     * can drive the shipped APK without a rebuild. It only ever turns the
     * feature on, never off, and it is compiled out of release builds.
     */
    const val EXTRA_FORCE_CHAT = "com.openmausbot.android.extra.NATIVE_CHAT"

    @Volatile private var launchOverride = false

    internal fun enabled(context: Context): Boolean = NATIVE_CHAT || (BuildConfig.DEBUG && launchOverride)

    /** Reads the opt-in from the launch intent; a later launch can only keep it on. */
    internal fun adoptLaunchOverride(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        if (intent.getBooleanExtra(EXTRA_FORCE_CHAT, false)) launchOverride = true
    }
}

object NativeChatEntry {

    const val ACTION_OPEN_CHAT = "com.openmausbot.android.action.NATIVE_CHAT"
    const val EXTRA_BOT_ID = "com.openmausbot.android.extra.chat.BOT_ID"
    const val EXTRA_GROUP_ID = "com.openmausbot.android.extra.chat.GROUP_ID"
    const val EXTRA_THREAD_ID = "com.openmausbot.android.extra.chat.THREAD_ID"
    const val EXTRA_SKIN = "com.openmausbot.android.extra.chat.SKIN"
    const val EXTRA_HIGHLIGHT = "com.openmausbot.android.extra.chat.HIGHLIGHT"
    const val EXTRA_MESSAGE_ID = "com.openmausbot.android.extra.chat.MESSAGE_ID"

    /** Debug/smoke only: attach this file path and send it once (no picker). */
    const val EXTRA_DEBUG_ATTACH = "com.openmausbot.android.extra.chat.DEBUG_ATTACH"

    /** Debug/smoke only: send this text once the thread is ready. */
    const val EXTRA_DEBUG_SEND = "com.openmausbot.android.extra.chat.DEBUG_SEND"

    /** Debug/smoke only: "goal" to send with goal mode, "steer"/"queue" for followUp. */
    const val EXTRA_DEBUG_MODE = "com.openmausbot.android.extra.chat.DEBUG_MODE"

    /** Debug/smoke only: followUp value ("steer" or "queue"). */
    const val EXTRA_DEBUG_FOLLOW_UP = "com.openmausbot.android.extra.chat.DEBUG_FOLLOW_UP"

    /** Debug dictation callbacks the emulator smoke injects through the launch intent. */
    const val EXTRA_FAKE_SPEECH_PARTIAL = "com.openmausbot.android.extra.chat.FAKE_SPEECH_PARTIAL"
    const val EXTRA_FAKE_SPEECH_FINAL = "com.openmausbot.android.extra.chat.FAKE_SPEECH_FINAL"
    const val EXTRA_FAKE_SPEECH_ERROR = "com.openmausbot.android.extra.chat.FAKE_SPEECH_ERROR"

    /** Read from the launch intent and copied onto the chat activity inside [handleIntent]. */
    private var debugSpeech: Triple<String?, String?, String?>? = null

    /** The page's scheme: `ombnative://chat?botId=<id>&groupId=<id>&threadId=<id>&skin=<id>`. */
    const val DEEP_LINK_SCHEME = "ombnative"
    const val DEEP_LINK_HOST = "chat"

    fun enabled(context: Context): Boolean = NativeChatFlags.enabled(context)

    /**
     * Opens the native chat. Returns false when the flag is off (the caller keeps
     * its WebView path) or nothing identifies a bot.
     */
    fun open(
        context: Context,
        botId: String,
        threadId: String? = null,
        skin: String? = null,
        debugAttach: String? = null,
        debugSend: String? = null,
        debugMode: String? = null,
        debugFollowUp: String? = null,
        highlight: String? = null,
        messageId: String? = null,
    ): Boolean {
        if (!enabled(context) || botId.isBlank()) return false
        val intent = Intent(context, ChatNativeActivity::class.java).apply {
            putExtra(EXTRA_BOT_ID, botId)
            if (!threadId.isNullOrBlank()) putExtra(EXTRA_THREAD_ID, threadId)
            if (!skin.isNullOrBlank()) putExtra(EXTRA_SKIN, skin)
            if (!highlight.isNullOrBlank()) putExtra(EXTRA_HIGHLIGHT, highlight)
            if (!messageId.isNullOrBlank()) putExtra(EXTRA_MESSAGE_ID, messageId)
            if (!debugAttach.isNullOrBlank()) putExtra(EXTRA_DEBUG_ATTACH, debugAttach)
            if (!debugSend.isNullOrBlank()) putExtra(EXTRA_DEBUG_SEND, debugSend)
            if (!debugMode.isNullOrBlank()) putExtra(EXTRA_DEBUG_MODE, debugMode)
            if (!debugFollowUp.isNullOrBlank()) putExtra(EXTRA_DEBUG_FOLLOW_UP, debugFollowUp)
            applyDebugSpeech(this)
            if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            ContextCompat.startActivity(context, intent, null)
            true
        } catch (_: Throwable) {
            false
        }
    }

    /** Opens one of the person's rooms (a multi-bot conversation). */
    fun openGroup(context: Context, groupId: String, threadId: String? = null, skin: String? = null): Boolean {
        if (!enabled(context) || groupId.isBlank()) return false
        val intent = Intent(context, ChatNativeActivity::class.java).apply {
            putExtra(EXTRA_GROUP_ID, groupId)
            if (!threadId.isNullOrBlank()) putExtra(EXTRA_THREAD_ID, threadId)
            if (!skin.isNullOrBlank()) putExtra(EXTRA_SKIN, skin)
            applyDebugSpeech(this)
            if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            ContextCompat.startActivity(context, intent, null)
            true
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * Consumes a launch/deep-link intent when native chat is on. Called from
     * MainActivity's `onCreate` and `onNewIntent`; returns true when the intent
     * was a native-chat request and the window was opened.
     */
    fun handleIntent(activity: Activity, intent: Intent?): Boolean {
        NativeChatFlags.adoptLaunchOverride(intent)
        if (intent == null || !enabled(activity)) return false
        var groupId = ""
        val target: Pair<String, String?> = when {
            intent.action == ACTION_OPEN_CHAT -> {
                groupId = intent.getStringExtra(EXTRA_GROUP_ID).orEmpty()
                Pair(
                    intent.getStringExtra(EXTRA_BOT_ID).orEmpty(),
                    intent.getStringExtra(EXTRA_THREAD_ID),
                )
            }
            intent.action == Intent.ACTION_VIEW && DEEP_LINK_SCHEME.equals(intent.data?.scheme, ignoreCase = true) &&
                DEEP_LINK_HOST.equals(intent.data?.host, ignoreCase = true) -> {
                val uri = intent.data
                groupId = uri?.getQueryParameter("groupId").orEmpty()
                Pair(uri?.getQueryParameter("botId").orEmpty(), uri?.getQueryParameter("threadId"))
            }
            else -> return false
        }
        val skin = intent.data?.getQueryParameter("skin") ?: intent.getStringExtra(EXTRA_SKIN)
        if (BuildConfig.DEBUG) {
            debugSpeech = Triple(
                intent.getStringExtra(EXTRA_FAKE_SPEECH_PARTIAL),
                intent.getStringExtra(EXTRA_FAKE_SPEECH_FINAL),
                intent.getStringExtra(EXTRA_FAKE_SPEECH_ERROR),
            )
        }
        if (groupId.isNotBlank()) return openGroup(activity, groupId, target.second, skin)
        if (target.first.isBlank()) return false
        return open(activity, target.first, target.second, skin)
    }

    /** Copies the debug dictation callbacks onto the chat activity's intent (debug builds only). */
    private fun applyDebugSpeech(intent: Intent) {
        if (!BuildConfig.DEBUG) return
        val speech = debugSpeech ?: return
        debugSpeech = null
        speech.first?.let { intent.putExtra(EXTRA_FAKE_SPEECH_PARTIAL, it) }
        speech.second?.let { intent.putExtra(EXTRA_FAKE_SPEECH_FINAL, it) }
        speech.third?.let { intent.putExtra(EXTRA_FAKE_SPEECH_ERROR, it) }
    }

    /**
     * Runs before the page's modules. The shim's own back-window click handler
     * runs as a document capture listener, so this one sits on `window`
     * (capture runs window-first) and stops the event after the native window
     * is queued; every step is defensive so a future web redesign degrades to
     * the normal WebView chat instead of breaking the page.
     */
    fun installDocumentStart(webView: WebView) {
        // A verification launch can opt in before the page is created (MainActivity
        // installs this hook before it forwards the intent), so read the activity's
        // launch intent here as well as in handleIntent.
        NativeChatFlags.adoptLaunchOverride((webView.context as? Activity)?.intent)
        if (!enabled(webView.context)) return
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return
        try {
            WebViewCompat.addDocumentStartJavaScript(
                webView,
                DOCUMENT_START_SCRIPT,
                com.openmausbot.android.BackendClient.origins,
            )
        } catch (_: Throwable) {
        }
    }

    private val DOCUMENT_START_SCRIPT: String = """
        (function () {
          try {
            if (window.__ombNativeChatHook) return;
            window.__ombNativeChatHook = true;

            function skin() {
              try { return document.documentElement.getAttribute('data-skin') || ''; } catch (e) { return ''; }
            }

            function openChat(botId, threadId) {
              try {
                if (!window.OgbAndroid || typeof window.OgbAndroid.request !== 'function') return false;
                var id = 'omb-chat-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
                window.OgbAndroid.request(id, 'chat.native.open', JSON.stringify([botId || '', threadId || '', skin()]));
                return true;
              } catch (e) { return false; }
            }
            window.__ombOpenNativeChat = openChat;

            // Window capture runs before the shim's document capture handler, so a
            // bot row opened natively never reaches the WebView's own route.
            window.addEventListener('click', function (event) {
              try {
                if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
                var target = event.target;
                if (!target || !target.closest) return;
                var row = target.closest('[data-sidebar-bot-row]');
                if (!row) row = target.closest('[data-sidebar-hero]');
                if (!row) return;
                if (row.closest('[role="menu"]')) return;
                var botId = row.getAttribute('data-sidebar-bot-row') || row.getAttribute('data-sidebar-hero') || '';
                if (!botId) return;
                if (!openChat(botId, '')) return;
                event.preventDefault();
                if (event.stopImmediatePropagation) event.stopImmediatePropagation();
                else event.stopPropagation();
              } catch (e) {}
            }, true);
          } catch (e) {}
        })();
    """.trimIndent()

    /** Toast helper for a page that asked for native chat but cannot open it. */
    fun toastUnavailable(context: Context) {
        Toast.makeText(context, com.openmausbot.android.R.string.chat_native_native_off, Toast.LENGTH_SHORT).show()
    }

    /** Kept for callers that want the deep-link shape without building an Intent. */
    fun deepLink(botId: String, threadId: String? = null, skin: String? = null): Uri =
        Uri.parse("$DEEP_LINK_SCHEME://$DEEP_LINK_HOST").buildUpon().apply {
            appendQueryParameter("botId", botId)
            if (!threadId.isNullOrBlank()) appendQueryParameter("threadId", threadId)
            if (!skin.isNullOrBlank()) appendQueryParameter("skin", skin)
        }.build()
}
