package com.openmausbot.android

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import android.widget.TextView
import android.view.animation.Interpolator
import android.view.animation.PathInterpolator

/**
 * The canonical OpenMausBot design-system token layer.
 *
 * This is the Android-View port of the parts of FlClash's UI stack that are a
 * real design system rather than page code:
 *
 *  - `prism_ui` (external package) supplies semantic, context-based tokens:
 *    `context.colorScheme`, `AppTextStyle.<role>.of(context)`, card/row
 *    primitives and an icon set. Here that is [OmbTheme] + the `Context.ombTheme`
 *    accessor + the [OmbUi] component factory.
 *  - `lib/ui/ui.dart` re-exports the design system plus the app-specific row,
 *    scaffold, sheet and empty-state widgets. Here those are
 *    [OmbUiListItem], [OmbScaffoldHost]/[OmbScaffold], [OmbSheet] and
 *    [OmbUiEmptyState].
 *
 * Relationship to [SettingsTheme] (legacy):
 *  - [SettingsTheme] stays the token source for the already-shipped native
 *    pages (Settings detail pages, Inbox/Rooms/Routines/Files/Usage) until they
 *    migrate. Its palettes and the OmbTheme palettes are deliberately identical
 *    for light/dark, so a migrated page and a legacy page sit next to each
 *    other without a visual seam.
 *  - From this pass on, **OmbTheme is the canonical layer**: new screens and
 *    every migrated screen read tokens from `context.ombTheme` / [OmbUi], never
 *    from [SettingsTheme] directly. Any future token change lands here first and
 *    is mirrored in [SettingsTheme] only while legacy pages remain.
 *  - OmbTheme adds what the legacy layer does not have: an AMOLED palette, the
 *    FlClash type-ramp role names, and the sheet motion spec.
 *
 * Colours are semantic, not literal: a component asks for `label`, `accent` or
 * `hairline`, so the light / dark / AMOLED palettes and the future dynamic-colour
 * (Material You) variant only change data here, never a component.
 */
enum class OmbThemeMode {
    LIGHT,
    DARK,
    AMOLED;

    companion object {
        /** Parses the web skin ids as well, so the native layer can follow them. */
        fun parse(raw: String?): OmbThemeMode? = when (raw?.trim()?.lowercase()) {
            "light", "daylight", "day", "paper", "linen" -> LIGHT
            "dark", "midnight", "ink" -> DARK
            "amoled", "oled", "black" -> AMOLED
            else -> null
        }
    }
}

/**
 * The semantic colour roles every OmbUi component draws with.
 *
 * Three surface steps, matching FlClash's use of Material roles:
 *  - [surface]       page background (behind the cards)
 *  - [surfaceRaised] card / grouped list surface
 *  - [surfaceInset]  control, field and icon-tile surface inside a card
 */
data class OmbColors(
    val surface: Int,
    val surfaceRaised: Int,
    val surfaceInset: Int,
    val hairline: Int,
    val divider: Int,
    val label: Int,
    val sublabel: Int,
    val faint: Int,
    val chevron: Int,
    val accent: Int,
    val accentInk: Int,
    val accentText: Int,
    val danger: Int,
    val success: Int,
    val warning: Int,
    val iconTile: Int,
    val switchTrackOff: Int,
    val switchThumbOff: Int,
    val pressRipple: Int,
    val scrim: Int,
    /** True for both DARK and AMOLED (white-on-dark contrast decisions). */
    val dark: Boolean,
)

/**
 * One entry of the type ramp, mirroring FlClash's `AppTextStyle.<role>`.
 *
 * Views apply it with [apply]; pages never set a literal sp size.
 */
class OmbTextStyle(
    val sizeSp: Float,
    val weight: Int = 400,
    val letterSpacing: Float = 0f,
    val lineSpacingDp: Int = 0,
    private val technical: Boolean = false,
) {
    fun typeface(): Typeface = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        Typeface.create(if (technical) Typeface.MONOSPACE else Typeface.SANS_SERIF, weight, false)
    } else {
        Typeface.create(
            if (technical) Typeface.MONOSPACE else Typeface.SANS_SERIF,
            if (weight >= 600) Typeface.BOLD else Typeface.NORMAL,
        )
    }

    /** Applies size/weight/spacing; the caller still owns the colour role. */
    fun apply(view: TextView) {
        view.textSize = sizeSp
        view.typeface = if (technical) openMono(view.context, weight) else typeface()
        view.letterSpacing = letterSpacing
        view.includeFontPadding = false
        if (lineSpacingDp > 0) {
            view.setLineSpacing(view.resources.displayMetrics.density * lineSpacingDp, 1f)
        }
    }

    companion object {
        @Volatile private var regular: Typeface? = null
        @Volatile private var bold: Typeface? = null

        /** OpenMono 1.001 is bundled for code and technical values only. */
        private fun openMono(context: Context, weight: Int): Typeface {
            val boldRequested = weight >= 600
            val cached = if (boldRequested) bold else regular
            if (cached != null) return cached
            val loaded = runCatching {
                Typeface.createFromAsset(
                    context.assets,
                    if (boldRequested) "fonts/OpenMono-Bold.ttf" else "fonts/OpenMono-Regular.ttf",
                )
            }.getOrElse {
                Typeface.create(Typeface.MONOSPACE, if (boldRequested) Typeface.BOLD else Typeface.NORMAL)
            }
            if (boldRequested) bold = loaded else regular = loaded
            return loaded
        }
    }
}

/** The FlClash-style type ramp: display / title / titleSmall / subheadline / body / footnote / caption. */
class OmbType {
    /** Marketing / hero line, e.g. the gallery's first card. */
    val display = OmbTextStyle(28f, 700, -0.01f, 2)

    /** Large screen title (top bar of a scaffold). */
    val title = OmbTextStyle(22f, 600, 0f, 1)

    /** Card title, sheet title, empty-state headline. */
    val titleSmall = OmbTextStyle(17f, 600, 0f, 1)

    /** Row title (FlClash's ListItem title style). */
    val subheadline = OmbTextStyle(16f, 500, 0f, 1)

    /** Wrapping body copy. */
    val body = OmbTextStyle(14f, 400, 0f, 2)

    /** Row subtitle / caption line. */
    val footnote = OmbTextStyle(13f, 400, 0f, 1)

    /** Uppercase section label, hint text, status pill. */
    val caption = OmbTextStyle(11.5f, 600, 0.06f, 0)

    /** Monospace values (paths, versions, diagnostics). */
    /** OpenMono 1.001: code and technical data only, never proportional prose. */
    fun mono(sizeSp: Float = 12f): OmbTextStyle = OmbTextStyle(sizeSp, 400, 0f, 1, technical = true)
}

/** The 4dp spacing grid, 4..32. */
object OmbSpace {
    const val XS = 4
    const val S = 8
    const val M = 12
    const val L = 16
    const val XL = 20
    const val XXL = 24
    const val XXXL = 32

    /** Horizontal page gutter. */
    const val GUTTER = L

    /** Bottom breathing room of a page. */
    const val PAGE_BOTTOM = XXXL
}

object OmbRadius {
    // FlClash's AppCorner scale (lib/ui/shape.dart): 4 / 8 / 16 / 20 / 24 / 28,
    // plus the alert corner. Keep the semantic aliases on top of that scale.
    const val XS = 4
    const val SM = 8
    const val MD = 16
    const val LG = 20
    const val XL = 24
    const val XXL = 28
    const val ALERT = 34

    const val CARD = MD
    const val CONTROL = 12
    const val SHEET = XXL
    const val TILE = 12
    const val PILL = 999
}

/**
 * The one motion spec of the app, matching the legacy SettingsTheme values and
 * the web shell's `--omb-motion-*` custom properties:
 *
 *  - page enter/exit: 180ms fade + 8dp rise (ease: cubic-bezier(0.2, 0, 0, 1))
 *  - sheet enter/exit: 220ms slide + fade
 *  - small state changes: 120ms
 */
object OmbMotion {
    const val PAGE_MS = 180L
    const val PAGE_RISE_DP = 8
    const val SHEET_MS = 220L
    const val FAST_MS = 120L

    /** cubic-bezier(0.2, 0, 0, 1), the shared decelerating ease. */
    fun standard(): Interpolator = PathInterpolator(0.2f, 0f, 0f, 1f)

    /** Slightly stronger ease-out for the sheet's physical slide. */
    fun sheet(): Interpolator = PathInterpolator(0.05f, 0.7f, 0.1f, 1f)
}

/**
 * The theme object: a mode plus one resolved palette and the shared ramp.
 *
 * Variants are immutable; a screen swaps the whole object when the person
 * switches appearance, which is the Android-View analogue of FlClash reading a
 * new `colorScheme` from Riverpod.
 */
class OmbTheme(
    val mode: OmbThemeMode,
    val colors: OmbColors,
) {
    val type: OmbType = OmbType()

    val dark: Boolean get() = colors.dark
    val isAmoled: Boolean get() = mode == OmbThemeMode.AMOLED

    /** Accent fill at a low alpha, for selected chips / soft pills. */
    fun accentSoft(base: Int = colors.accentText): Int =
        withAlpha(base, if (dark) 0.24f else 0.16f)

    /** Tone colours map to the semantic status roles, never to raw hues. */
    fun toneColor(tone: Tone): Int = when (tone) {
        Tone.SUCCESS -> colors.success
        Tone.WARNING -> colors.warning
        Tone.DANGER -> colors.danger
        Tone.ACCENT -> colors.accentText
        Tone.NEUTRAL -> colors.sublabel
    }

    fun withAlpha(color: Int, alpha: Float): Int = Color.argb(
        (alpha.coerceIn(0f, 1f) * 255).toInt(),
        Color.red(color),
        Color.green(color),
        Color.blue(color),
    )

    /** A `#RRGGBB` string for the web-host chrome bridge (CSS cannot read ARGB ints). */
    fun hex(color: Int): String = String.format("#%06X", color and 0xFFFFFF)

    companion object {

        private fun palette(
            mode: OmbThemeMode,
            surface: Int,
            surfaceRaised: Int,
            surfaceInset: Int,
            hairline: Int,
            divider: Int,
            label: Int,
            sublabel: Int,
            faint: Int,
            chevron: Int,
            accent: Int,
            accentInk: Int,
            accentText: Int,
            danger: Int,
            success: Int,
            warning: Int,
            iconTile: Int,
            switchTrackOff: Int,
            switchThumbOff: Int,
            pressRipple: Int,
            scrim: Int,
        ): OmbTheme = OmbTheme(
            mode,
            OmbColors(
                surface = surface,
                surfaceRaised = surfaceRaised,
                surfaceInset = surfaceInset,
                hairline = hairline,
                divider = divider,
                label = label,
                sublabel = sublabel,
                faint = faint,
                chevron = chevron,
                accent = accent,
                accentInk = accentInk,
                accentText = accentText,
                danger = danger,
                success = success,
                warning = warning,
                iconTile = iconTile,
                switchTrackOff = switchTrackOff,
                switchThumbOff = switchThumbOff,
                pressRipple = pressRipple,
                scrim = scrim,
                dark = mode != OmbThemeMode.LIGHT,
            ),
        )

        /** Daylight palette: the web app's light surfaces (same values as SettingsTheme.light()). */
        fun light(): OmbTheme = palette(
            OmbThemeMode.LIGHT,
            surface = Color.rgb(244, 245, 242),
            surfaceRaised = Color.rgb(255, 255, 255),
            surfaceInset = Color.rgb(239, 240, 236),
            hairline = Color.rgb(224, 225, 220),
            divider = Color.rgb(235, 236, 231),
            label = Color.rgb(26, 27, 25),
            sublabel = Color.rgb(93, 95, 88),
            faint = Color.rgb(138, 140, 132),
            chevron = Color.rgb(160, 162, 154),
            accent = Color.rgb(37, 99, 235),
            accentInk = Color.WHITE,
            accentText = Color.rgb(29, 78, 216),
            danger = Color.rgb(200, 19, 50),
            success = Color.rgb(0, 124, 73),
            warning = Color.rgb(140, 89, 0),
            iconTile = Color.rgb(241, 242, 238),
            switchTrackOff = Color.rgb(214, 215, 210),
            switchThumbOff = Color.WHITE,
            pressRipple = Color.argb(30, 0, 0, 0),
            scrim = Color.argb(115, 0, 0, 0),
        )

        /** Ink palette: the app shell's midnight surfaces (same values as SettingsTheme.dark()). */
        fun dark(): OmbTheme = palette(
            OmbThemeMode.DARK,
            surface = Color.rgb(16, 17, 20),
            surfaceRaised = Color.rgb(29, 30, 34),
            surfaceInset = Color.rgb(39, 40, 45),
            hairline = Color.rgb(48, 50, 56),
            divider = Color.rgb(43, 44, 50),
            label = Color.rgb(241, 243, 247),
            sublabel = Color.rgb(166, 170, 180),
            faint = Color.rgb(130, 136, 148),
            chevron = Color.rgb(130, 136, 148),
            accent = Color.rgb(43, 132, 246),
            accentInk = Color.WHITE,
            accentText = Color.rgb(116, 172, 255),
            danger = Color.rgb(255, 106, 122),
            success = Color.rgb(77, 214, 151),
            warning = Color.rgb(255, 152, 0),
            iconTile = Color.rgb(38, 38, 44),
            switchTrackOff = Color.rgb(58, 58, 66),
            switchThumbOff = Color.rgb(160, 160, 168),
            pressRipple = Color.argb(38, 255, 255, 255),
            scrim = Color.argb(140, 0, 0, 0),
        )

        /**
         * AMOLED palette: true-black page so the panel's pixels switch off. The
         * ink palette is already dark; this variant raises the surface contrast
         * one step and lifts accent/signal colours so they stay legible on black.
         */
        fun amoled(): OmbTheme = palette(
            OmbThemeMode.AMOLED,
            surface = Color.BLACK,
            surfaceRaised = Color.rgb(11, 11, 12),
            surfaceInset = Color.rgb(22, 22, 24),
            hairline = Color.rgb(38, 38, 43),
            divider = Color.rgb(30, 30, 34),
            label = Color.rgb(247, 247, 248),
            sublabel = Color.rgb(168, 168, 178),
            faint = Color.rgb(122, 122, 132),
            chevron = Color.rgb(117, 117, 127),
            accent = Color.rgb(43, 132, 246),
            accentInk = Color.WHITE,
            accentText = Color.rgb(116, 172, 255),
            danger = Color.rgb(255, 107, 123),
            success = Color.rgb(76, 224, 160),
            warning = Color.rgb(255, 176, 32),
            iconTile = Color.rgb(25, 25, 28),
            switchTrackOff = Color.rgb(51, 51, 56),
            switchThumbOff = Color.rgb(176, 176, 184),
            pressRipple = Color.argb(48, 255, 255, 255),
            scrim = Color.argb(179, 0, 0, 0),
        )

        fun forMode(mode: OmbThemeMode): OmbTheme = when (mode) {
            OmbThemeMode.LIGHT -> light()
            OmbThemeMode.DARK -> dark()
            OmbThemeMode.AMOLED -> amoled()
        }

        /** Legacy bridge: the boolean every existing native screen already carries. */
        fun forDark(isDark: Boolean): OmbTheme = if (isDark) dark() else light()

        /** Follows the OS night mode (no AMOLED without an explicit choice). */
        fun system(context: Context): OmbTheme {
            val night = (context.resources.configuration.uiMode and
                Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
            return if (night) dark() else light()
        }

        /**
         * Resolves the stored mode from the unified [OmbThemeStore].
         * Supports "system", "light", "dark", and "amoled"; defaults to DARK.
         */
        fun resolve(context: Context): OmbTheme {
            val raw = OmbThemeStore.rawMode(context)
            return when (raw) {
                "system" -> system(context)
                "light" -> light()
                "amoled" -> amoled()
                else -> dark()
            }
        }

        /**
         * Material You (dynamic colour) opt-in, the Android-View port of the
         * `dynamic_color` plugin FlClash uses.
         *
         * On API 31+ this reads the system accent ramp and returns [base] with
         * `accent` / `accentInk` / `accentText` replaced; below API 31 (or if the
         * platform colours are unavailable) it returns [base] unchanged. Keeping
         * it explicit means a page can choose wallpaper colour or the app's own
         * chat-green identity without two competing "current accent" states.
         */
        fun dynamicAccent(base: OmbTheme, context: Context): OmbTheme {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return base
            return try {
                if (base.dark) {
                    val accent = context.getColor(android.R.color.system_accent1_400)
                    val text = context.getColor(android.R.color.system_accent1_300)
                    OmbTheme(
                        base.mode,
                        base.colors.copy(
                            accent = accent,
                            accentInk = Color.rgb(10, 10, 12),
                            accentText = text,
                        ),
                    )
                } else {
                    val accent = context.getColor(android.R.color.system_accent1_600)
                    OmbTheme(
                        base.mode,
                        base.colors.copy(
                            accent = accent,
                            accentInk = Color.WHITE,
                            accentText = context.getColor(android.R.color.system_accent1_700),
                        ),
                    )
                }
            } catch (_: Throwable) {
                base
            }
        }

        /** [resolve] + Material You accent when the platform supports it. */
        fun resolveDynamic(context: Context): OmbTheme = dynamicAccent(resolve(context), context)

        fun hex(color: Int): String = String.format("#%06X", color and 0xFFFFFF)
    }
}

/**
 * Pref-backed theme selection used by `Context.ombTheme` and the gallery.
 *
 * The legacy native screens keep their own `settings_native_dark` boolean; this
 * key is the forward-looking one. It is only read by OmbUi components, so
 * writing it can never desynchronise the legacy SettingsTheme pages.
 */
object OmbThemeStore {
    private const val FILE = "omb_ui"
    private const val KEY_MODE = "omb_theme_mode"
    private const val KEY_SETTINGS_MODE = "settings_theme_mode"
    private const val KEY_LEGACY_DARK = "settings_native_dark"
    private const val KEY_DYNAMIC = "omb_shell_dynamic_color"
    private const val KEY_SETTINGS_DYNAMIC = "settings_dynamic_accent"
    private const val KEY_MIGRATED = "omb_theme_unified_v1"

    private val VALID_RAW = setOf("system", "light", "dark", "amoled")

    fun ensureMigrated(context: Context) {
        try {
            val sp = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            if (sp.getBoolean(KEY_MIGRATED, false)) return
            val settingsMode = sp.getString(KEY_SETTINGS_MODE, null)?.trim()?.lowercase()
                ?.takeIf { it in VALID_RAW }
            val ombMode = sp.getString(KEY_MODE, null)?.trim()?.lowercase()
                ?.takeIf { it in VALID_RAW }
            val chosenMode = settingsMode
                ?: ombMode
                ?: if (sp.contains(KEY_LEGACY_DARK)) {
                    if (sp.getBoolean(KEY_LEGACY_DARK, true)) "dark" else "light"
                } else {
                    "dark"
                }
            val chosenDynamic = when {
                sp.contains(KEY_SETTINGS_DYNAMIC) -> sp.getBoolean(KEY_SETTINGS_DYNAMIC, false)
                sp.contains(KEY_DYNAMIC) -> sp.getBoolean(KEY_DYNAMIC, false)
                else -> false
            }
            val isDark = when (chosenMode) {
                "light" -> false
                "system" -> OmbTheme.system(context).dark
                else -> true
            }
            sp.edit()
                .putString(KEY_MODE, chosenMode)
                .putString(KEY_SETTINGS_MODE, chosenMode)
                .putBoolean(KEY_LEGACY_DARK, isDark)
                .putBoolean(KEY_DYNAMIC, chosenDynamic)
                .putBoolean(KEY_SETTINGS_DYNAMIC, chosenDynamic)
                .putBoolean(KEY_MIGRATED, true)
                .apply()
        } catch (_: Throwable) {
        }
    }

    fun hasStoredMode(context: Context): Boolean = try {
        val sp = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        sp.getBoolean(KEY_MIGRATED, false) ||
            sp.getString(KEY_SETTINGS_MODE, null)?.trim()?.lowercase() in VALID_RAW ||
            sp.getString(KEY_MODE, null)?.trim()?.lowercase() in VALID_RAW
    } catch (_: Throwable) {
        false
    }

    fun rawMode(context: Context): String {
        ensureMigrated(context)
        return try {
            val raw = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
                .getString(KEY_MODE, null)?.trim()?.lowercase()
            if (raw in VALID_RAW) raw!! else "dark"
        } catch (_: Throwable) {
            "dark"
        }
    }

    fun setRawMode(context: Context, rawMode: String) {
        val normalized = rawMode.trim().lowercase().let { if (it in VALID_RAW) it else "dark" }
        val isDark = when (normalized) {
            "light" -> false
            "system" -> OmbTheme.system(context).dark
            else -> true
        }
        try {
            context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
                .putString(KEY_MODE, normalized)
                .putString(KEY_SETTINGS_MODE, normalized)
                .putBoolean(KEY_LEGACY_DARK, isDark)
                .putBoolean(KEY_MIGRATED, true)
                .apply()
        } catch (_: Throwable) {
        }
    }

    fun mode(context: Context): OmbThemeMode? {
        return when (rawMode(context)) {
            "system" -> if (OmbTheme.system(context).dark) OmbThemeMode.DARK else OmbThemeMode.LIGHT
            "light" -> OmbThemeMode.LIGHT
            "amoled" -> OmbThemeMode.AMOLED
            else -> OmbThemeMode.DARK
        }
    }

    fun setMode(context: Context, mode: OmbThemeMode) {
        setRawMode(context, mode.name.lowercase())
    }

    fun dynamicEnabled(context: Context): Boolean {
        ensureMigrated(context)
        return try {
            context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
                .getBoolean(KEY_DYNAMIC, false)
        } catch (_: Throwable) {
            false
        }
    }

    fun setDynamicEnabled(context: Context, enabled: Boolean) {
        ensureMigrated(context)
        try {
            context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
                .putBoolean(KEY_DYNAMIC, enabled)
                .putBoolean(KEY_SETTINGS_DYNAMIC, enabled)
                .putBoolean(KEY_MIGRATED, true)
                .apply()
        } catch (_: Throwable) {
        }
    }

    fun resolved(context: Context): OmbTheme = OmbTheme.resolve(context)
}

/**
 * The `context.colorScheme` analogue from FlClash's prism_ui: any component can
 * ask its context for the semantic palette without a theme parameter.
 */
val Context.ombTheme: OmbTheme
    get() = OmbTheme.resolve(this)

/** Density helper shared by the component layer. */
fun Context.ombDp(value: Int): Int =
    (value * resources.displayMetrics.density).toInt()

/** The shared hairline thickness: one physical pixel-ish, never 0. */
val Context.ombHairlinePx: Int
    get() = (resources.displayMetrics.density * 0.5f).toInt().coerceAtLeast(1)
