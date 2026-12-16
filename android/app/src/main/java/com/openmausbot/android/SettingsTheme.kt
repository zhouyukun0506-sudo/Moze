package com.openmausbot.android

import android.content.Context
import android.graphics.Color

/**
 * The design-token layer for the native Settings surfaces.
 *
 * Every colour, spacing step, corner radius, type size and motion duration the
 * native pages draw with lives here. [SettingsUi] is the only consumer that
 * turns these tokens into views, so a change here moves every page at once and
 * the pages never carry literal colours again.
 *
 * Colour roles are theme-aware: [dark] mirrors the app's own ink palette
 * (background 20/20/20, text 244/244/246) and [light] mirrors the web app's
 * daylight surfaces. The accent is the app's chat green (the identity-green
 * wordmark/bubble colour), not an unrelated accent hue; `accentText` is the
 * same green lifted (dark) or deepened (light) so small accent labels keep
 * their contrast.
 */
class SettingsTheme(
    val dark: Boolean,
    /** Page background, behind the cards. */
    val background: Int,
    /** Card surface, the one raised step above the page. */
    val surface: Int,
    /** Inset control/field/tile surface, above a card. */
    val surfaceRaised: Int,
    /** Hairline outline drawn around cards. */
    val hairline: Int,
    /** Separator line between rows inside one card. */
    val divider: Int,
    /** Primary text: page titles, row titles, body copy. */
    val label: Int,
    /** Secondary text: row subtitles, captions, values. */
    val sublabel: Int,
    /** Tertiary text: section labels, hints, placeholders. */
    val faint: Int,
    /** Row chevrons and decorative icons. */
    val chevron: Int,
    /** Accent fill (primary button, toggle track, selected segment). */
    val accent: Int,
    /** Text/icon colour drawn on top of [accent]. */
    val accentInk: Int,
    /** Accent-tinted text/icons drawn on a normal surface. */
    val accentText: Int,
    /** Success status (status dots, "Ready" pills). */
    val success: Int,
    /** Warning status ("Needs setup"). */
    val warning: Int,
    /** Danger status (errors, destructive buttons). */
    val danger: Int,
    /** Neutral leading-tile background for row icons. */
    val iconTile: Int,
    /** Unchecked toggle track. */
    val switchTrackOff: Int,
    /** Unchecked toggle thumb. */
    val switchThumbOff: Int,
    /** Ripple colour for pressed rows/buttons. */
    val pressRipple: Int,
) {

    /** Same palette with an explicit dark/light switch; used by cached prefs. */
    fun withMode(darkMode: Boolean): SettingsTheme = if (darkMode) dark() else light()

    // ------------------------------------------------------------- spacing
        /** 4dp grid: every margin/padding in the native pages is one of these. */
        object Space {
            const val xs = 4
            const val s = 8
            const val m = 12
            const val l = 16
            const val xl = 20
            const val xxl = 24
            const val sectionTop = 24
            const val pageBottom = 32
        }

        // -------------------------------------------------------------- shapes
        object Radius {
            const val card = 16
            const val control = 12
            const val field = 12
            const val tile = 10
            const val pill = 99
        }

        // ------------------------------------------------------------ geometry
        object Dimen {
            const val topBar = 56
            const val rowMin = 56
            const val rowIdentity = 64
            const val icon = 20
            const val tile = 36
            const val buttonMin = 48
            const val touch = 40
        }

        // ---------------------------------------------------------- typography
        /** Type ramp: one size per role, weights from the system sans family. */
        object Type {
            /** Top-bar screen title. */
            const val title = 22f

            /** Row title (two-line rows and navigable rows). */
            const val rowTitle = 16f

            /** Row subtitle / captions / explanatory copy. */
            const val subtitle = 13f

            /** Uppercase section label above a card. */
            const val section = 11f

            /** Body copy inside a card. */
            const val body = 14f

            /** Small helper text under a card. */
            const val caption = 12.5f

            /** Button label. */
            const val button = 15f

            /** Masked values and raw diagnostics. */
            const val mono = 12f

            const val sectionTracking = 0.08f
        }

        // -------------------------------------------------------------- motion
        /**
         * The one motion spec of the app.
         *
         *   page enter / exit    180ms  fade + 8dp rise (decelerate)
         *   overlays (sheet/menu) 180ms fade + 8dp rise (decelerate)
         *   small state changes   140ms (segment thumb, switch track)
         *   press feedback        120ms opacity only, never transform
         *   toggles               160ms spring on the thumb only
         *
         * The web shell mirrors the same numbers through the `--omb-motion-*`
         * custom properties in ogb-shim.js; the activity transitions mirror
         * the page pair in res/anim/omb_sheet_in.xml + omb_fade_out.xml.
         */
        object Motion {
            /** Page enter/exit: fade + 8dp rise. */
            const val pageMs = 180L
            const val pageOffsetDp = 8

            /** Overlays: a dialog or bottom sheet uses the page pair too. */
            const val overlayMs = pageMs
            const val overlayOffsetDp = pageOffsetDp

            /** Small state changes (segment thumb, pressed feedback). */
            const val fastMs = 140L

            /** Press feedback is opacity-only so the hit target never moves. */
            const val pressMs = 120L
            const val pressAlpha = 0.72f

            /** Toggle bounce. */
            const val toggleMs = 160L

            /** The shared easing: cubic-bezier(0.2, 0, 0, 1) (decelerate). */
            fun standard(): android.view.animation.Interpolator =
                android.view.animation.PathInterpolator(0.2f, 0f, 0f, 1f)

            fun decelerate(): android.view.animation.Interpolator =
                android.view.animation.DecelerateInterpolator(1.6f)
        }

    companion object {

        /** Accent and signal colours the app already ships in its web palette. */
        private val GREEN = 0xFF009957.toInt()
        private val GREEN_LIGHT = 0xFF007F48.toInt()
        private val GREEN_TEXT_DARK = 0xFF35C77F.toInt()
        private val GREEN_TEXT_LIGHT = 0xFF006B3C.toInt()
        private val SUCCESS_DARK = 0xFF38D591.toInt()
        private val SUCCESS_LIGHT = 0xFF007C49.toInt()
        private val WARNING_DARK = 0xFFFF9800.toInt()
        private val WARNING_LIGHT = 0xFF8C5900.toInt()
        private val DANGER_DARK = 0xFFFF5667.toInt()
        private val DANGER_LIGHT = 0xFFC81332.toInt()

        fun dark(): SettingsTheme = SettingsTheme(
            dark = true,
            background = Color.rgb(20, 20, 20),
            surface = Color.rgb(27, 27, 30),
            surfaceRaised = Color.rgb(37, 37, 42),
            hairline = Color.rgb(48, 48, 56),
            divider = Color.rgb(40, 40, 47),
            label = Color.rgb(244, 244, 246),
            sublabel = Color.rgb(158, 158, 168),
            faint = Color.rgb(114, 114, 124),
            chevron = Color.rgb(110, 110, 120),
            accent = GREEN,
            accentInk = Color.rgb(3, 24, 14),
            accentText = GREEN_TEXT_DARK,
            success = SUCCESS_DARK,
            warning = WARNING_DARK,
            danger = DANGER_DARK,
            iconTile = Color.rgb(38, 38, 44),
            switchTrackOff = Color.rgb(58, 58, 66),
            switchThumbOff = Color.rgb(160, 160, 168),
            pressRipple = Color.argb(38, 255, 255, 255),
        )

        fun light(): SettingsTheme = SettingsTheme(
            dark = false,
            background = Color.rgb(244, 245, 242),
            surface = Color.rgb(255, 255, 255),
            surfaceRaised = Color.rgb(239, 240, 236),
            hairline = Color.rgb(224, 225, 220),
            divider = Color.rgb(235, 236, 231),
            label = Color.rgb(26, 27, 25),
            sublabel = Color.rgb(93, 95, 88),
            faint = Color.rgb(138, 140, 132),
            chevron = Color.rgb(160, 162, 154),
            accent = GREEN_LIGHT,
            accentInk = Color.WHITE,
            accentText = GREEN_TEXT_LIGHT,
            success = SUCCESS_LIGHT,
            warning = WARNING_LIGHT,
            danger = DANGER_LIGHT,
            iconTile = Color.rgb(241, 242, 238),
            switchTrackOff = Color.rgb(214, 215, 210),
            switchThumbOff = Color.rgb(255, 255, 255),
            pressRipple = Color.argb(30, 0, 0, 0),
        )

        fun forMode(darkMode: Boolean): SettingsTheme = if (darkMode) dark() else light()

        fun forOmb(omb: OmbTheme): SettingsTheme {
            val base = forMode(omb.dark)
            val c = omb.colors
            return SettingsTheme(
                dark = omb.dark,
                background = c.surface,
                surface = c.surfaceRaised,
                surfaceRaised = c.surfaceInset,
                hairline = c.hairline,
                divider = c.divider,
                label = c.label,
                sublabel = c.sublabel,
                faint = c.faint,
                chevron = c.chevron,
                accent = c.accent,
                accentInk = c.accentInk,
                accentText = c.accentText,
                success = c.success,
                warning = c.warning,
                danger = c.danger,
                iconTile = c.surfaceInset,
                switchTrackOff = base.switchTrackOff,
                switchThumbOff = base.switchThumbOff,
                pressRipple = c.pressRipple,
            )
        }

        /** Skins the web app renders on a light surface (mirrors MainActivity.applySkin). */
        private val LIGHT_SKINS = setOf(
            "atelier", "lagoon", "linen", "daylight", "meadow", "pop", "light", "paper", "day", "white",
        )

        /**
         * Resolves the native Settings mode from the web's stored skin.
         *
         * `system` (or no stored value) follows the OS night mode, the same way
         * the web app resolves it; a fixed light skin gets the daylight tokens
         * and every other fixed skin the ink tokens. Unknown values fall back to
         * the system setting instead of guessing a fixed theme.
         */
        fun resolveDark(context: Context, skin: String?): Boolean {
            val name = skin?.trim()?.lowercase()
            return when {
                // The app shell is an ink surface and its WebView resolves "system"
                // to the midnight skin, so following the system here would put a
                // daylight Settings page next to a dark chat. Keep the two in step.
                name.isNullOrEmpty() || name == "system" -> true
                LIGHT_SKINS.contains(name) -> false
                else -> true
            }
        }

        /** `#RRGGBB` for the web-host chrome injection (CSS cannot read ARGB ints). */
        fun hex(color: Int): String = String.format("#%06X", color and 0xFFFFFF)
    }
}
