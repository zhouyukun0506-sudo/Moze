package com.openmausbot.android.core.ui

import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import java.util.Locale

/**
 * Shared language preference and Activity Context wrapper so native fallback
 * Activities (Settings, Surfaces) match the user's chosen Flutter language.
 */
object ShellLocale {
    const val PREFS = "openmausbot-language"
    const val KEY = "language"

    fun savedLanguage(context: Context): String =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, "system") ?: "system"

    fun resolveLocale(language: String): Locale = when (language) {
        "zh" -> Locale.SIMPLIFIED_CHINESE
        "en" -> Locale.ENGLISH
        else -> android.content.res.Resources.getSystem().configuration.locales[0]
    }

    fun wrap(base: Context): Context {
        val language = savedLanguage(base)
        if (language == "system") return base
        val locale = resolveLocale(language)
        Locale.setDefault(locale)
        val config = Configuration(base.resources.configuration).apply {
            setLocale(locale)
            if (Build.VERSION.SDK_INT >= 24) setLocales(LocaleList(locale))
        }
        return base.createConfigurationContext(config)
    }

    @Suppress("DEPRECATION")
    fun apply(context: Context, language: String) {
        val locale = resolveLocale(language)
        Locale.setDefault(locale)
        val appResources = context.applicationContext.resources
        val configuration = Configuration(appResources.configuration).apply {
            setLocale(locale)
            if (Build.VERSION.SDK_INT >= 24) setLocales(LocaleList(locale))
        }
        appResources.updateConfiguration(configuration, appResources.displayMetrics)
    }
}
