package com.openmausbot.android.app

import android.app.Activity
import android.content.Intent
import android.util.Log
import com.openmausbot.android.feature.chat.NativeChatEntry
import com.openmausbot.android.feature.chat.NativeChatFlags

/**
 * The rollout stage of the native frontend.
 *
 * One line in [AppFlags.NATIVE_DEFAULT_STAGE] moves the shipped default; nothing
 * else has to change and no data/config migration is involved.
 *
 *  - [WEBVIEW]                 rollback / pre-cutover: the WebView app is the launch
 *                              surface, the shell only opens for the opt-in extra.
 *  - [SHELL_OPT_IN]            same behaviour as [WEBVIEW], recorded as the phase
 *                              where the native shell was verified through the
 *                              per-launch extra before it became the default.
 *  - [SHELL_DEFAULT]           shipped (wave 4 stage 2): the native shell is the
 *                              app's launch surface; the WebView stays one Back
 *                              away and every conversation/share route still
 *                              falls back to it while native chat is off.
 *  - [SHELL_AND_CHAT_DEFAULT]  as [SHELL_DEFAULT] and the native chat window is the
 *                              conversation surface. This stage also requires
 *                              `NativeChatFlags.NATIVE_CHAT = true` (second one-line
 *                              flip; the shell logs a warning if the two disagree).
 */
enum class NativeDefaultStage(
    /** Stable name used by the cutover smoke log; never translated. */
    val label: String,
    /** The shell is the default launch surface when no opt-in extra is present. */
    val shellByDefault: Boolean,
    /** The native chat window is the declared default conversation surface. */
    val chatByDefault: Boolean,
) {
    WEBVIEW("webview", shellByDefault = false, chatByDefault = false),
    SHELL_OPT_IN("shell-opt-in", shellByDefault = false, chatByDefault = false),
    SHELL_DEFAULT("shell-default", shellByDefault = true, chatByDefault = false),
    SHELL_AND_CHAT_DEFAULT("shell-and-chat-default", shellByDefault = true, chatByDefault = true),
    ;

    companion object {
        /** Parses the smoke script's `--stage` name (or the enum name). */
        fun fromLabel(value: String?): NativeDefaultStage? = entries.firstOrNull { stage ->
            stage.label.equals(value, ignoreCase = true) || stage.name.equals(value, ignoreCase = true)
        }
    }
}

/**
 * The migration/default flags for the native shell and native chat.
 *
 * [NATIVE_DEFAULT_STAGE] is the **single** staging switch. [NATIVE_SHELL_V2] is
 * kept only as the wave-1 name for "the shell ships by default"; it is derived
 * from the stage, so the old one-line flip is now the stage line below:
 *
 *   rollback (WebView home)     -> NATIVE_DEFAULT_STAGE = NativeDefaultStage.WEBVIEW
 *   current shipped stage       -> NATIVE_DEFAULT_STAGE = NativeDefaultStage.SHELL_DEFAULT
 *   next (owner-gated)          -> NATIVE_DEFAULT_STAGE = NativeDefaultStage.SHELL_AND_CHAT_DEFAULT
 *                                  (plus NativeChatFlags.NATIVE_CHAT = true)
 *
 * The shell is still opt-in without a rebuild, whatever the stage:
 *
 *   cold start:
 *     adb shell am force-stop com.openmausbot.android
 *     adb shell am start -n com.openmausbot.android/.MainActivity --ez native_shell true
 *   warm (app already running):
 *     adb shell am start -n com.openmausbot.android/.MainActivity --ez native_shell true
 *
 * The long form `--ez com.openmausbot.android.extra.NATIVE_SHELL_V2 true` still
 * works (that is the name the wave-1 smoke scripts use).
 *
 * When the shell launches the fallback WebView instance, MainActivity is started
 * with [EXTRA_WEB_FALLBACK] and [resolveDefaults] refuses to bounce back to the
 * shell for that launch (no launch loop). Cutover plan and rollback:
 * docs/CUTOVER_PLAN.md; wave-1 checklist: docs/ARCHITECTURE_MIGRATION.md §10.
 */
object AppFlags {

    /**
     * THE staged rollout line.
     *
     * Shipped: [NativeDefaultStage.SHELL_DEFAULT] (wave 4 stage 2 - the native
     * shell is the launch surface, the WebView app stays one Back away and owns
     * conversations while `NativeChatFlags.NATIVE_CHAT` stays false).
     *
     * Rollback is this one line back to [NativeDefaultStage.WEBVIEW] plus a
     * rebuild; no data or config migration. [NativeDefaultStage.SHELL_OPT_IN]
     * also restores the pre-cutover behaviour (opt-in only) while recording the
     * verified phase.
     */
    val NATIVE_DEFAULT_STAGE: NativeDefaultStage = NativeDefaultStage.SHELL_AND_CHAT_DEFAULT

    /**
     * Wave-1 name for "the shell ships by default", derived from the stage so
     * there is exactly one switch to move (and one place to roll back).
     */
    val NATIVE_SHELL_V2: Boolean
        get() = NATIVE_DEFAULT_STAGE.shellByDefault

    /** Per-launch override used by the verification scripts. */
    const val EXTRA_FORCE_SHELL = "com.openmausbot.android.extra.NATIVE_SHELL_V2"

    /**
     * Short per-launch alias, for a live demo:
     * `adb shell am start -n com.openmausbot.android/.MainActivity --ez native_shell true`
     */
    const val EXTRA_NATIVE_SHELL = "native_shell"

    /** Marks a MainActivity started by the shell as the fallback WebView page. */
    const val EXTRA_WEB_FALLBACK = "com.openmausbot.android.extra.WEB_FALLBACK"

    private const val TAG = "OMB-Defaults"

    /**
     * Every default resolved for one launch, in one object so the activities and
     * the cutover smoke reason from the same values instead of re-deriving them.
     */
    data class Defaults(
        val stage: NativeDefaultStage,
        /** This launch resumes AppShellActivity instead of the WebView home. */
        val shell: Boolean,
        /** The native chat window is the conversation surface for this process. */
        val chat: Boolean,
        /** The launch carried the per-launch shell opt-in extra. */
        val shellRequested: Boolean,
        /** This launch is the shell's fallback WebView page (never bounces back). */
        val webFallback: Boolean,
    ) {
        /** The surface this launch starts on; used by the cutover log and smoke. */
        val surface: String
            get() = when {
                webFallback -> "WEBVIEW_FALLBACK"
                shell -> "NATIVE_SHELL"
                else -> "WEBVIEW"
            }
    }

    /** True when this launch (cold start or warm `am start`) asks for the shell. */
    fun requested(intent: Intent?): Boolean =
        intent?.getBooleanExtra(EXTRA_FORCE_SHELL, false) == true ||
            intent?.getBooleanExtra(EXTRA_NATIVE_SHELL, false) == true

    /**
     * Pure shell-default rule: the fallback WebView page never starts a shell (no
     * launch loop); otherwise the stage default or the per-launch opt-in wins.
     */
    fun resolveShell(
        stage: NativeDefaultStage,
        shellRequested: Boolean,
        webFallback: Boolean,
    ): Boolean = !webFallback && (shellRequested || stage.shellByDefault)

    /** True when this launch should show the native shell instead of the WebView home. */
    fun shellEnabled(activity: Activity): Boolean = resolveDefaults(activity).shell

    /**
     * Resolves and logs every default for this launch. The log line is what the
     * cutover smoke uses to prove which stage the installed build declares:
     *
     *   cutover: defaults: stage=webview NATIVE_SHELL_V2=false NATIVE_CHAT=false
     *            shell=false requested=false webFallback=false chat=false surface=WEBVIEW
     */
    fun resolveDefaults(activity: Activity): Defaults {
        val intent: Intent? = activity.intent
        // A debug build can opt native chat in per launch; adopt it before the
        // defaults are resolved so routing and logging agree.
        NativeChatFlags.adoptLaunchOverride(intent)
        val webFallback = intent?.getBooleanExtra(EXTRA_WEB_FALLBACK, false) == true
        val shellRequested = requested(intent)
        val stage = NATIVE_DEFAULT_STAGE
        val shell = resolveShell(stage, shellRequested, webFallback)
        val chat = NativeChatEntry.enabled(activity)
        val defaults = Defaults(
            stage = stage,
            shell = shell,
            chat = chat,
            shellRequested = shellRequested,
            webFallback = webFallback,
        )
        Log.i(
            TAG,
            "cutover: defaults: stage=${stage.label} NATIVE_SHELL_V2=$NATIVE_SHELL_V2 " +
                "NATIVE_CHAT=${NativeChatFlags.NATIVE_CHAT} shell=$shell " +
                "requested=$shellRequested webFallback=$webFallback chat=$chat " +
                "surface=${defaults.surface}",
        )
        if (stage.chatByDefault && !chat) {
            Log.w(
                TAG,
                "cutover: stage ${stage.label} declares native chat as the default but " +
                    "NativeChatFlags.NATIVE_CHAT is false; the WebView keeps the conversation. " +
                    "Flip NativeChatFlags.NATIVE_CHAT = true to finish this stage.",
            )
        }
        return defaults
    }
}
