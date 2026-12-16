package com.openmausbot.android

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Per-bot profiles for the Android virtual browser.
 *
 * The desktop app gives every bot its own persistent Chrome profile, so two
 * bots signed into the same site never share a session. The phone gets the
 * same shape from WebView's multi-profile support (Chromium 111+): one
 * persistent WebView [Profile] per bot, named deterministically from the bot
 * id so the mapping survives process restarts without a lookup.
 *
 * - No bot (the person's own "Virtual Browser" window): the shared
 *   [BASE_PROFILE] profile.
 * - A bot/thread: `omb-browser-<12 hex of sha256(botId)>`.
 *
 * Profile data (cookies, localStorage, cache) is stored by Chromium under the
 * app's data directory, so sign-ins persist across app restarts. The names are
 * also recorded in SharedPreferences so `browser.sites` can list a bot's
 * profiles after the browser window is closed.
 *
 * When the WebView provider has no profile support the single default session
 * is used; [isIsolated] then reports false and the browser behaves as the
 * previous single-profile implementation did.
 */
internal object BrowserProfiles {

    private const val TAG = "OMB-BrowserProfile"
    private const val PREFS = "omb-browser"
    private const val KEY_KNOWN_BOTS = "bot-profiles"
    private const val MAX_KNOWN = 32

    const val BASE_PROFILE = "omb-browser"

    /** One profile instance per name for the process lifetime. Failed creations are not cached. */
    private val profiles = HashMap<String, Profile?>()
    private val main = Handler(Looper.getMainLooper())

    /** True when the provider supports multiple WebView profiles at all. */
    private val supported: Boolean by lazy {
        try {
            WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
        } catch (_: Throwable) {
            false
        }
    }

    fun profileNameFor(botId: String?): String {
        val id = botId?.trim().orEmpty()
        if (id.isEmpty()) return BASE_PROFILE
        val digest = try {
            MessageDigest.getInstance("SHA-256").digest(id.toByteArray(Charsets.UTF_8))
        } catch (_: Throwable) {
            id.toByteArray(Charsets.UTF_8)
        }
        val suffix = buildString {
            for (index in 0 until minOf(6, digest.size)) {
                append(String.format("%02x", digest[index]))
            }
        }
        return "$BASE_PROFILE-$suffix"
    }

    /**
     * The persistent profile for [name], or null when profiles are unsupported.
     *
     * `ProfileStore` is main-thread-only (Chromium throws "Must be called on the
     * UI thread"), but this is also read from the state repositories on an IO
     * dispatcher. Creation therefore hops to the main thread and waits briefly;
     * a failed creation is *not* cached, so the next call retries instead of
     * pretending the app has no profile support for the rest of the process.
     */
    fun profile(name: String): Profile? {
        if (!supported) return null
        synchronized(this) { profiles[name]?.let { return it } }
        if (Looper.myLooper() === Looper.getMainLooper()) return createOnMain(name)
        var resolved: Profile? = null
        val latch = CountDownLatch(1)
        val posted = main.post {
            resolved = createOnMain(name)
            latch.countDown()
        }
        if (!posted) return null
        return try {
            latch.await(4, TimeUnit.SECONDS)
            resolved
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            null
        }
    }

    private fun createOnMain(name: String): Profile? {
        synchronized(this) { profiles[name]?.let { return it } }
        val created = try {
            ProfileStore.getInstance().getOrCreateProfile(name)
        } catch (t: Throwable) {
            Log.w(TAG, "could not create WebView profile $name", t)
            null
        }
        if (created != null) synchronized(this) { profiles[name] = created }
        return created
    }

    /**
     * Never creates a profile just to answer this: `ProfileStore` initialises
     * Chromium on the UI thread, and the browser state is read during app
     * startup (browserStore). Creating it there froze the main thread for
     * seconds (input-dispatch ANR on the emulator) and could make the first
     * agent `browser.open` time out. "Isolated" means the provider supports
     * named profiles; the profile itself is created by BrowserActivity when a
     * window actually opens.
     */
    fun isIsolated(): Boolean = supported

    /** True when this name would use a named profile (not the default session). */
    fun isIsolated(name: String?): Boolean = !name.isNullOrBlank() && supported



    /**
     * Remembers which bot a profile name belongs to so `browser.sites` can be
     * asked per bot after the window closed. Cheap and idempotent.
     */
    fun rememberBot(context: Context, botId: String?, profileName: String) {
        val id = botId?.trim()?.takeIf { it.isNotEmpty() } ?: return
        try {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val known = knownBotsOn(context)
            if (known.optString(id) == profileName) return
            known.put(id, profileName)
            while (known.length() > MAX_KNOWN) {
                val first = known.keys().asSequence().firstOrNull() ?: break
                known.remove(first)
            }
            prefs.edit().putString(KEY_KNOWN_BOTS, known.toString()).apply()
        } catch (t: Throwable) {
            Log.w(TAG, "could not remember the bot profile", t)
        }
    }

    fun knownBots(context: Context): JSONObject = knownBotsOn(context)

    /** Resolves a bot id (or an already-hashed profile name) to a profile name. */
    fun profileNameForBotOrName(context: Context, botOrProfile: String?): String {
        val value = botOrProfile?.trim().orEmpty()
        if (value.isEmpty()) return BASE_PROFILE
        if (value == BASE_PROFILE || value.startsWith("$BASE_PROFILE-")) return value
        val known = knownBotsOn(context)
        if (known.has(value)) return known.optString(value)
        return profileNameFor(value)
    }

    /** Every profile name this app has created, for `browser.sites` without a bot. */
    fun allProfileNames(context: Context): List<String> {
        val names = LinkedHashSet<String>()
        names.add(BASE_PROFILE)
        val known = knownBotsOn(context)
        for (key in known.keys()) {
            val value = known.optString(key)
            if (value.isNotBlank()) names.add(value)
        }
        return names.toList()
    }

    fun botIdForProfile(context: Context, profileName: String): String? {
        val known = knownBotsOn(context)
        for (key in known.keys()) {
            if (known.optString(key) == profileName) return key
        }
        return null
    }

    private fun knownBotsOn(context: Context): JSONObject {
        return try {
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_KNOWN_BOTS, null)
            if (raw.isNullOrBlank()) JSONObject() else JSONObject(raw)
        } catch (_: Throwable) {
            JSONObject()
        }
    }

    // ------------------------------------------------------------- per-site data

    fun cookieManager(name: String): android.webkit.CookieManager? = try {
        profile(name)?.cookieManager ?: if (name == BASE_PROFILE) android.webkit.CookieManager.getInstance() else null
    } catch (t: Throwable) {
        Log.w(TAG, "no cookie manager for $name", t)
        null
    }

    fun webStorage(name: String): android.webkit.WebStorage? = try {
        profile(name)?.webStorage
    } catch (_: Throwable) {
        null
    }

    /** Expires cookies for [origins] in one profile, then flushes them. */
    fun expireCookies(manager: android.webkit.CookieManager, origins: Collection<String>, all: Boolean) {
        if (all) {
            try {
                manager.removeAllCookies(null)
            } catch (t: Throwable) {
                Log.w(TAG, "could not clear profile cookies", t)
            }
        } else {
            for (origin in origins) {
                expireCookiesForOrigin(manager, origin)
            }
        }
        try {
            manager.flush()
        } catch (_: Throwable) {
        }
    }

    private fun expireCookiesForOrigin(manager: android.webkit.CookieManager, origin: String) {
        try {
            val raw = manager.getCookie(origin) ?: return
            for (part in raw.split(';')) {
                val name = part.substringBefore('=').trim()
                if (name.isEmpty()) continue
                manager.setCookie(origin, "$name=; Max-Age=0; Path=/")
            }
        } catch (t: Throwable) {
            Log.w(TAG, "could not expire cookies for $origin", t)
        }
    }

    /** Deletes every piece of data a profile kept for [origins] or all of them. */
    fun clearStorage(name: String, origins: Collection<String>, all: Boolean) {
        if (android.os.Build.VERSION.SDK_INT < 33) return
        val storage = webStorage(name) ?: return
        if (all) {
            try {
                storage.deleteAllData()
            } catch (t: Throwable) {
                Log.w(TAG, "could not clear profile storage", t)
            }
            return
        }
        for (origin in origins) {
            try {
                storage.deleteOrigin(origin)
            } catch (t: Throwable) {
                Log.w(TAG, "could not clear storage for $origin", t)
            }
        }
    }

    /** Deletes the whole WebView profile (used when a bot is removed). */
    fun delete(name: String) {
        if (name == BASE_PROFILE) return
        synchronized(this) {
            profiles.remove(name)
        }
        try {
            ProfileStore.getInstance().deleteProfile(name)
        } catch (t: Throwable) {
            Log.w(TAG, "could not delete WebView profile $name", t)
        }
    }

    fun namesJson(names: Collection<String>): JSONArray = JSONArray().apply {
        for (name in names) put(name)
    }
}
