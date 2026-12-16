package com.openmausbot.android.feature.chat

import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import com.openmausbot.android.OmbColors
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.OmbTextStyle
import com.openmausbot.android.OmbTheme
import com.openmausbot.android.OmbThemeMode
import com.openmausbot.android.OmbThemeStore
import com.openmausbot.android.OmbType
import com.openmausbot.android.core.ui.ShellAppearance
import com.openmausbot.android.OmbM3Components
import com.google.android.material.shape.MaterialShapeDrawable
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * The chat surface's view vocabulary: the app's semantic tokens turned into the
 * shapes a conversation needs (bubbles, chips, cards, hairline rows).
 *
 * Colours always come from [OmbTheme] (the canonical token layer), so the
 * light / dark / AMOLED palettes and the 180ms motion spec are the same ones the
 * rest of the native app uses. The web skin the page was on is passed through
 * the launch intent so the native thread opens in the same appearance.
 */
internal class ChatTheme(private val context: Context, skin: String?) {

    val theme: OmbTheme = resolve(context, skin)
    val colors: OmbColors get() = theme.colors
    val type: OmbType get() = theme.type

    private val density = context.resources.displayMetrics.density
    private val scaledDensity = context.resources.displayMetrics.scaledDensity

    fun dp(value: Int): Int = (value * density).toInt()
    fun dpFloat(value: Int): Float = value * density

    /** Whether the system asks for motion (the animator duration scale is not 0). */
    fun motionEnabled(): Boolean = try {
        android.provider.Settings.Global.getFloat(
            context.contentResolver,
            android.provider.Settings.Global.ANIMATOR_DURATION_SCALE,
            1f,
        ) != 0f
    } catch (_: Throwable) {
        true
    }

    /** Bundled OpenMono for code, terminal output and technical data (FlClash ships it too). */
    private val openMono: Typeface by lazy {
        try {
            Typeface.createFromAsset(context.assets, "fonts/OpenMono-Regular.ttf")
        } catch (_: Throwable) {
            Typeface.MONOSPACE
        }
    }
    private val openMonoBold: Typeface by lazy {
        try {
            Typeface.createFromAsset(context.assets, "fonts/OpenMono-Bold.ttf")
        } catch (_: Throwable) {
            Typeface.create(openMono, Typeface.BOLD)
        }
    }

    /** OpenMono is only used for code and technical values; body text stays proportional. */
    fun monoTypeface(bold: Boolean = false): Typeface = if (bold) openMonoBold else openMono

    /** Keeps text readable at the person's font scale while the layout stays on the 4dp grid. */
    fun sp(value: Float): Float = value * scaledDensity

    // ------------------------------------------------------------------ shapes

    /** How much of the accent tint a user bubble keeps (the rest is the surface). */
    private val userBubbleTint = 0.18f

    /** Blend [overlay] into [base]; keeps the accent recognisable but low-energy. */
    fun blend(overlay: Int, base: Int, fraction: Float): Int {
        val f = fraction.coerceIn(0f, 1f)
        fun channel(shift: Int): Int {
            val a = (overlay shr shift) and 0xFF
            val b = (base shr shift) and 0xFF
            return (a * f + b * (1f - f)).toInt().coerceIn(0, 255)
        }
        return Color.argb(0xFF, channel(16), channel(8), channel(0))
    }

    fun bubbleUser(): MaterialShapeDrawable = OmbM3Components.surface(
        context = context,
        // FlClash-style surface tint keeps the app accent present without
        // letting it dominate a long conversation.
        color = blend(colors.accent, colors.surfaceRaised, userBubbleTint),
        radiusDp = OmbRadius.XL,
        strokeColor = theme.withAlpha(colors.accentText, if (theme.dark) 0.26f else 0.20f),
    )

    fun bubbleBot(): MaterialShapeDrawable = OmbM3Components.surface(
        context = context,
        color = colors.surfaceRaised,
        radiusDp = OmbRadius.XL,
        strokeColor = theme.withAlpha(colors.hairline, 0.9f),
    )

    fun card(background: Int = colors.surfaceRaised, radius: Int = OmbRadius.CARD): MaterialShapeDrawable =
        OmbM3Components.surface(
            context = context,
            color = background,
            radiusDp = radius,
            strokeColor = colors.hairline,
        )

    fun pill(background: Int = colors.surfaceInset): MaterialShapeDrawable =
        OmbM3Components.surface(context, background, OmbRadius.PILL)

    fun interactiveSurface(
        background: Int = colors.surfaceInset,
        radius: Int = OmbRadius.CARD,
        stroke: Int = colors.hairline,
    ): RippleDrawable {
        val content = OmbM3Components.surface(context, background, radius, stroke)
        val mask = OmbM3Components.surface(context, Color.WHITE, radius)
        return RippleDrawable(ColorStateList.valueOf(colors.pressRipple), content, mask)
    }

    fun circle(color: Int): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.OVAL
        setColor(color)
    }

    fun ripple(radius: Int): RippleDrawable = RippleDrawable(
        ColorStateList.valueOf(colors.pressRipple),
        GradientDrawable().apply {
            setColor(Color.TRANSPARENT)
            cornerRadius = dpFloat(radius)
        },
        GradientDrawable().apply { cornerRadius = dpFloat(radius) },
    )

    fun rippleCircle(): RippleDrawable = RippleDrawable(
        ColorStateList.valueOf(colors.pressRipple),
        GradientDrawable().apply { setColor(Color.TRANSPARENT) },
        GradientDrawable().apply { shape = GradientDrawable.OVAL },
    )

    // ---------------------------------------------------------------- type/text

    fun textView(text: CharSequence = "", color: Int = colors.label, style: OmbTextStyle = type.body): TextView =
        TextView(context).apply {
            this.text = text
            setTextColor(color)
            style.apply(this)
        }

    fun title(text: CharSequence = ""): TextView = textView(text, colors.label, type.titleSmall)

    fun label(text: CharSequence = ""): TextView = textView(text, colors.label, type.body)

    fun sublabel(text: CharSequence = ""): TextView = textView(text, colors.sublabel, type.footnote)

    fun caption(text: CharSequence = ""): TextView = textView(text, colors.faint, type.caption)

    fun mono(text: CharSequence = ""): TextView = textView(text, colors.label, type.mono(12.5f)).apply {
        setTextIsSelectable(true)
    }

    fun singleLine(view: TextView, ellipsize: TextUtils.TruncateAt = TextUtils.TruncateAt.END) {
        view.maxLines = 1
        view.ellipsize = ellipsize
        view.setSingleLine(true)
        view.setIncludeFontPadding(false)
    }

    // ------------------------------------------------------------------- layout

    fun column(matchWidth: Boolean = true): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        layoutParams = ViewGroup.LayoutParams(
            if (matchWidth) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    fun row(): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        )
    }

    fun space(heightDp: Int): View = View(context).apply {
        layoutParams = LinearLayout.LayoutParams(1, dp(heightDp))
    }

    // -------------------------------------------------------------------- time

    fun threadTime(at: Long): String {
        if (at <= 0) return ""
        val now = Calendar.getInstance()
        val then = Calendar.getInstance().apply { timeInMillis = at }
        val sameDay = now.get(Calendar.YEAR) == then.get(Calendar.YEAR) &&
            now.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR)
        if (sameDay) return SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(at))
        val yesterday = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -1) }
        val wasYesterday = yesterday.get(Calendar.YEAR) == then.get(Calendar.YEAR) &&
            yesterday.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR)
        if (wasYesterday) return context.getString(com.openmausbot.android.R.string.chat_native_yesterday)
        val thisYear = now.get(Calendar.YEAR) == then.get(Calendar.YEAR)
        return SimpleDateFormat(if (thisYear) "MMM d" else "MMM d, yyyy", Locale.getDefault()).format(Date(at))
    }

    fun daySeparator(at: Long): String {
        if (at <= 0) return ""
        val now = Calendar.getInstance()
        val then = Calendar.getInstance().apply { timeInMillis = at }
        return when {
            now.get(Calendar.YEAR) == then.get(Calendar.YEAR) &&
                now.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR) ->
                context.getString(com.openmausbot.android.R.string.chat_native_today)
            else -> SimpleDateFormat("EEEE, MMM d", Locale.getDefault()).format(Date(at))
        }
    }

    fun dayKey(at: Long): Long {
        if (at <= 0) return 0L
        return Calendar.getInstance().apply {
            timeInMillis = at
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
    }

    companion object {
        private val LIGHT_SKINS = setOf(
            "atelier", "lagoon", "linen", "daylight", "meadow", "pop", "light", "paper", "day", "white",
        )

        /**
         * Maps the web app's skin id (or an [OmbThemeMode] name) to a palette.
         * An absent skin keeps the native default (ink), matching
         * [OmbTheme.resolve] and the rest of the native surfaces. "system"
         * resolves to ink for the same reason the shell does: the home WebView
         * itself resolves midnight, so a daylight chat would sit next to an ink
         * home.
         */
        fun resolve(context: Context, skin: String?): OmbTheme {
            if (OmbThemeStore.hasStoredMode(context)) {
                return ShellAppearance.resolve(context)
            }
            val name = skin?.trim()?.lowercase(Locale.US)
            if (name.isNullOrEmpty() || name == "system") {
                return ShellAppearance.resolve(context)
            }
            OmbThemeMode.parse(name)?.let { return OmbTheme.forMode(it) }
            if (LIGHT_SKINS.contains(name)) return OmbTheme.light()
            return OmbTheme.dark()
        }

        /** The accent-coloured initial tile used for a bot without an avatar. */
        fun initial(context: Context, theme: OmbTheme, name: String): TextView {
            val view = TextView(context)
            view.text = name.trim().take(1).uppercase(Locale.getDefault()).ifBlank { "M" }
            view.setTextColor(theme.colors.accentInk)
            view.gravity = Gravity.CENTER
            view.typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            view.textSize = 18f
            view.background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(theme.colors.accent)
            }
            return view
        }
    }
}
