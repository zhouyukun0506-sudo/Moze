package com.openmausbot.android.core.ui

import android.content.Context
import android.os.Build
import com.openmausbot.android.OmbTheme
import com.openmausbot.android.OmbThemeMode
import com.openmausbot.android.OmbThemeStore

/**
 * The shell's appearance policy: which OmbUi palette the native shell uses.
 *
 * OmbUi already owns the palettes ([OmbTheme.light]/[OmbTheme.dark]/
 * [OmbTheme.amoled]) and the Material You accent transform
 * ([OmbTheme.dynamicAccent]). This object only decides *which* of them applies
 * right now and persists that choice, so the page code never picks a palette
 * itself and the switch is one call for the whole shell.
 *
 *   light / dark / AMOLED   stored in OmbThemeStore (the design system's key)
 *   dynamic colour          a separate shell toggle; off by default so the app
 *                           keeps its chat-green identity, on makes the accent
 *                           follow the wallpaper (Android 12+ only)
 *
 * It intentionally does not touch the legacy `settings_native_dark` boolean:
 * the native Settings screens keep their own theme state while they migrate.
 */
object ShellAppearance {

    private const val PREFS = "omb_ui"
    private const val KEY_DYNAMIC = "omb_shell_dynamic_color"

    /** The stored mode, or null when the shell has never been told (default dark). */
    fun mode(context: Context): OmbThemeMode? = OmbThemeStore.mode(context)

    fun rawMode(context: Context): String = OmbThemeStore.rawMode(context)

    fun setMode(context: Context, mode: OmbThemeMode) = OmbThemeStore.setMode(context, mode)

    fun setRawMode(context: Context, raw: String) = OmbThemeStore.setRawMode(context, raw)

    /** Wallpaper accent (Material You), available only on Android 12+. */
    fun dynamicSupported(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

    fun dynamicEnabled(context: Context): Boolean = dynamicSupported() && OmbThemeStore.dynamicEnabled(context)

    fun setDynamicEnabled(context: Context, enabled: Boolean) {
        if (!dynamicSupported()) return
        OmbThemeStore.setDynamicEnabled(context, enabled)
    }

    /** The palette the shell should draw with right now. */
    fun resolve(context: Context): OmbTheme {
        val base = OmbTheme.resolve(context)
        return if (dynamicEnabled(context)) OmbTheme.dynamicAccent(base, context) else base
    }
}
