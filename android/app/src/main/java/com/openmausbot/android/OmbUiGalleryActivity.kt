package com.openmausbot.android

import android.content.Intent
import android.graphics.Rect
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.core.view.WindowCompat

/**
 * The OmbUi component gallery: every design-system component in one screen,
 * in Light, Dark and AMOLED, with a live theme switch.
 *
 * This is the proof surface for the layer in [OmbUiTheme], [OmbUiListItem],
 * [OmbUiScaffoldHost], [OmbUiEmptyState] and [OmbSheet]. It is reachable two
 * ways, both debug-only:
 *  - Settings -> "This app" -> "Design system" (first-class preview/lab row); and
 *  - an explicit `adb` launch for the smoke script:
 *    `adb -s emulator-5554 shell am start -n com.openmausbot.android/.OmbUiGalleryActivity --es omb_mode light`
 *
 * Sections: appearance (live theme + dynamic colour), type ramp, colour roles,
 * motion/shape tokens, every ListItem row type, the scaffold's under-bar search
 * filtering a component index, all eight empty-state illustrations, the sheet
 * detents with nested-page push, scaffold actions, and the explicitly-marked
 * next-pass TODOs (which show an inline note when tapped).
 */
class OmbUiGalleryActivity : ComponentActivity() {

    private lateinit var scaffold: OmbScaffoldHost
    private lateinit var ui: OmbUi
    private var mode: OmbThemeMode = OmbThemeMode.DARK
    private var theme: OmbTheme = OmbTheme.dark()

    private var sheet: OmbSheetController? = null

    // Demo state, preserved across a theme rebuild so the gallery never resets.
    private var useDynamicAccent = false
    private var toggleWifi = true
    private var toggleBeta = false
    private var checkboxAnalytics = true
    private var checkboxBackup = false
    private var frequencyIndex = 2
    private var paletteIndex = 0
    private var densityIndex = 1
    private var layoutIndex = 0
    private var serverUrl = BackendClient.BASE
    private var retryTimeout = "3200"
    private var sheetToggle = true
    private var lastTodo: String? = null
    private var todoNoteView: TextView? = null
    private var searchResultsHost: FrameLayout? = null

    private val componentIndex: List<Pair<String, String>> = listOf(
        "Navigation row" to "Rows",
        "Toggle row" to "Rows",
        "Checkbox row" to "Rows",
        "Select row" to "Rows",
        "Options row" to "Rows",
        "Text field row" to "Rows",
        "Under-bar search" to "Scaffold",
        "Scaffold actions" to "Scaffold",
        "Half sheet (55%)" to "Sheets",
        "Full sheet (90%)" to "Sheets",
        "Nested page push" to "Sheets",
        "Empty states" to "States",
        "Type ramp" to "Tokens",
        "Colour roles" to "Tokens",
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!BuildConfig.DEBUG) {
            // The gallery is a developer surface: never open it in a release build.
            finish()
            return
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        mode = OmbThemeMode.parse(intent?.getStringExtra(EXTRA_MODE))
            ?: OmbThemeStore.mode(this)
            ?: OmbThemeMode.DARK
        theme = resolveTheme()
        ui = OmbUi(this, theme)
        scaffold = OmbScaffoldHost(this, theme, onBack = { finishGallery() })
        setContentView(scaffold.root)
        scaffold.setTitle(titleForMode())
        scaffold.setActions(
            listOf(
                OmbScaffoldAction(R.drawable.ic_settings_appearance, "Theme") { cycleMode() },
                OmbScaffoldAction(R.drawable.ic_more, "Gallery menu") { openGalleryMenu() },
            ),
        )
        scaffold.setSearch("Search components", onQuery = { renderSearchResults() })
        onBackPressedDispatcher.addCallback(this, object : NativePredictivePreview({
            sheet?.backPreviewLayer()
        }) {
            override fun commitBack() {
                val openSheet = sheet
                if (openSheet != null && openSheet.handleBack()) return
                finishGallery()
            }
        })
        renderPage()
        // Deterministic capture hooks for the verification script (debug-only
        // surface): jump to a section or auto-open a sheet after the page lays
        // out, so screenshots do not depend on flaky uiautomator scrolling.
        intent?.getStringExtra(EXTRA_SCROLL)?.let { section ->
            scaffold.scrollHost.postDelayed({ scrollToSection(section) }, 350)
        }
        intent?.getStringExtra(EXTRA_SHEET)?.let { which ->
            scaffold.scrollHost.postDelayed({ openSheetExtra(which) }, 600)
        }
        intent?.getStringExtra(EXTRA_OPEN)?.let { what ->
            if (what.equals("settings", ignoreCase = true)) {
                scaffold.scrollHost.postDelayed({ openSettingsRoot() }, 700)
            }
        }
        // Capture hook: prefill the under-bar search and scroll to its section,
        // so the filtered-result screenshot is deterministic (no soft keyboard).
        intent?.getStringExtra(EXTRA_QUERY)?.let { query ->
            scaffold.scrollHost.postDelayed({
                scaffold.setSearchQuery(query)
                renderSearchResults()
                scrollToSection("search")
            }, 500)
        }
    }

    override fun finish() {
        super.finish()
        overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
    }

    private fun finishGallery() {
        finish()
    }

    // ------------------------------------------------------------------- theme

    private fun resolveTheme(): OmbTheme {
        val base = OmbTheme.forMode(mode)
        return if (useDynamicAccent) OmbTheme.dynamicAccent(base, this) else base
    }

    private fun titleForMode(): String = "Design system · ${modeLabel(mode)}"

    private fun modeLabel(value: OmbThemeMode): String = when (value) {
        OmbThemeMode.LIGHT -> "Light"
        OmbThemeMode.DARK -> "Dark"
        OmbThemeMode.AMOLED -> "AMOLED"
    }

    private fun cycleMode() {
        val next = when (mode) {
            OmbThemeMode.LIGHT -> OmbThemeMode.DARK
            OmbThemeMode.DARK -> OmbThemeMode.AMOLED
            OmbThemeMode.AMOLED -> OmbThemeMode.LIGHT
        }
        applyMode(next)
    }

    private fun applyMode(next: OmbThemeMode) {
        sheet?.close()
        sheet = null
        mode = next
        theme = resolveTheme()
        ui.theme = theme
        OmbThemeStore.setMode(this, next)
        scaffold.retheme(theme)
        scaffold.setTitle(titleForMode())
        renderPage()
        toast("Theme: ${modeLabel(next)}")
    }

    private fun applyAccentSource(dynamic: Boolean) {
        if (useDynamicAccent == dynamic) return
        useDynamicAccent = dynamic
        theme = resolveTheme()
        ui.theme = theme
        scaffold.retheme(theme)
        renderPage()
        toast(if (dynamic) "Dynamic colour on" else "App green")
    }

    // -------------------------------------------------------------------- page

    private fun renderPage() {
        val page = OmbScaffold.page(ui) {
            raw(
                ui.text("OmbUi", theme.type.display, theme.colors.label).apply {
                    setPadding(ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS), 0)
                },
            )
            raw(
                ui.text(
                    "FlClash's design-system model ported to Android Views: one ListItem family, one Scaffold, one sheet layer, one empty state. Switch theme from the bar.",
                    theme.type.footnote,
                    theme.colors.sublabel,
                    maxLines = 0,
                ).apply {
                    setPadding(ui.dp(OmbSpace.XS), ui.dp(4), ui.dp(OmbSpace.XS), 0)
                    setLineSpacing(ui.dp(2).toFloat(), 1f)
                },
            )
            section("Appearance", appearanceRows())
            section("Type ramp", typeRampRows())
            section("Colour roles", colourRoleRows())
            section("Motion & shape", motionRows())
            section("Navigation rows", navigationRows())
            section("Toggle & checkbox", toggleRows() + checkboxRows())
            section("Select rows", selectRows())
            section("Options rows", optionsRows())
            section("Text field rows", textFieldRows())
            section("Under-bar search", searchRows())
            section("Empty states", listOf(illustrationGrid()))
            section("Sheets & nested pages", sheetRows())
            section("Scaffold actions", scaffoldActionRows())
            section("Integrations", integrationRows())
            section("Next wave", todoRows())
            caption("Every control above is live. Debug-only surface: Settings > This app > Design system (preview), or adb am start.")
        }
        scaffold.show(page)
        renderSearchResults()
    }

    // -------------------------------------------------------------- appearances

    private fun appearanceRows(): List<View> = listOf(
        ui.selectRow(
            "Theme",
            "Light / Dark / AMOLED, repainted live",
            options = listOf("Light", "Dark", "AMOLED"),
            selected = mode.ordinal,
            onSelect = { index -> applyMode(OmbThemeMode.values()[index]) },
        ),
        ui.optionsRow(
            "Accent source",
            "Material You accent (dynamic_color port)",
            options = listOf("App green", "Dynamic colour"),
            selected = if (useDynamicAccent) 1 else 0,
            onSelect = { index -> applyAccentSource(index == 1) },
        ),
    )

    // ---------------------------------------------------------------- type ramp

    private fun typeRampRows(): List<View> {
        val entries = listOf(
            Triple("display", theme.type.display, "OmbUi"),
            Triple("title", theme.type.title, "Design system"),
            Triple("titleSmall", theme.type.titleSmall, "Grouped card title"),
            Triple("subheadline", theme.type.subheadline, "Row title"),
            Triple("body", theme.type.body, "Body copy for a paragraph."),
            Triple("footnote", theme.type.footnote, "Row subtitle and caption line"),
            Triple("caption", theme.type.caption, "SECTION LABEL"),
        )
        return entries.map { (role, style, sample) ->
            LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                addView(ui.text(role, theme.type.caption, theme.colors.faint).apply { letterSpacing = 0f })
                addView(
                    ui.text(sample, style, theme.colors.label, maxLines = 0).apply {
                        setPadding(0, ui.dp(2), 0, 0)
                    },
                )
            }
        }
    }

    // ------------------------------------------------------------ colour roles

    private fun colourRoleRows(): List<View> {
        val roles = listOf(
            "surface" to theme.colors.surface,
            "surfaceRaised" to theme.colors.surfaceRaised,
            "surfaceInset" to theme.colors.surfaceInset,
            "hairline" to theme.colors.hairline,
            "label" to theme.colors.label,
            "sublabel" to theme.colors.sublabel,
            "faint" to theme.colors.faint,
            "accent" to theme.colors.accent,
            "accentText" to theme.colors.accentText,
            "danger" to theme.colors.danger,
            "success" to theme.colors.success,
            "warning" to theme.colors.warning,
        )
        return roles.map { (name, color) ->
            LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(ui.dp(OmbSpace.L), ui.dp(10), ui.dp(OmbSpace.L), ui.dp(10))
                minimumHeight = ui.dp(44)
                addView(
                    View(this@OmbUiGalleryActivity).apply {
                        background = ui.rounded(color, 8, theme.colors.hairline)
                        layoutParams = LinearLayout.LayoutParams(ui.dp(28), ui.dp(28))
                    },
                )
                addView(
                    ui.text(name, theme.type.footnote, theme.colors.label).apply {
                        setPadding(ui.dp(OmbSpace.M), 0, 0, 0)
                        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                    },
                )
                addView(ui.text(OmbTheme.hex(color), theme.type.mono(), theme.colors.faint))
            }
        }
    }

    // ------------------------------------------------------------ motion/shape

    private fun motionRows(): List<View> = listOf(
        ui.linkRow("Page enter", "fade + 8dp rise, cubic-bezier(0.2, 0, 0, 1)", trailing = ui.statusPill("180ms", Tone.ACCENT)),
        ui.linkRow("Sheet", "slide + fade on show, drag and dismiss", trailing = ui.statusPill("220ms", Tone.ACCENT)),
        ui.linkRow("State change", "toggle/checkbox/segment repaint", trailing = ui.statusPill("120ms", Tone.ACCENT)),
        ui.linkRow("Radii", "card / control / sheet", trailing = ui.statusPill("16 / 12 / 24", Tone.NEUTRAL)),
        ui.linkRow("Spacing", "the 4dp grid", trailing = ui.statusPill("4 · 8 · 12 · 16 · 20 · 24 · 32", Tone.NEUTRAL)),
    )

    // ------------------------------------------------------------------- rows

    private fun navigationRows(): List<View> = listOf(
        ui.navigationRow(
            R.drawable.ic_settings_ai,
            "Navigation row",
            "Leading icon tile, title, subtitle, chevron, ripple",
        ) { toast("Navigation row tapped") },
        ui.navigationRow(R.drawable.ic_settings_devices, "Navigation row without subtitle") {
            toast("Navigation row tapped")
        },
        ui.navigationRowLeading(
            ui.identityTile("OM", "green"),
            "Caller-built leading",
            "Same row family: identity tile instead of an icon",
        ) { toast("Identity row tapped") },
        ui.linkRow(
            "Plain row with a trailing value",
            "No chevron; the trailing slot is free-form",
            trailing = ui.statusPill("Ready", Tone.SUCCESS),
        ) { toast("Plain row tapped") },
    )

    private fun toggleRows(): List<View> = listOf(
        ui.toggleRow(
            "Toggle row",
            "Tapping anywhere on the row flips the switch",
            checked = toggleWifi,
        ) { toggleWifi = it; toast("Toggle: $it") },
        ui.toggleRow("Toggle row without subtitle", checked = toggleBeta) { toggleBeta = it },
    )

    private fun checkboxRows(): List<View> = listOf(
        ui.checkboxRow(
            "Checkbox row",
            "Independent on/off, same 56dp row",
            checked = checkboxAnalytics,
        ) { checkboxAnalytics = it },
        ui.checkboxRow("Checkbox row, unchecked", checked = checkboxBackup) { checkboxBackup = it },
    )

    private fun selectRows(): List<View> = listOf(
        ui.selectRow(
            "Frequency",
            "Tap to open a sheet list; mirrors the IUI frequency control",
            options = listOf("Off", "Low", "Balanced", "High"),
            selected = frequencyIndex,
            onSelect = { frequencyIndex = it },
        ),
        ui.selectRow(
            "Palette",
            "sectionStarts adds a hairline group break in the option sheet",
            options = listOf("Green", "Blue", "Violet", "Rose", "Slate", "Amber"),
            selected = paletteIndex,
            onSelect = { paletteIndex = it },
            sectionStarts = listOf(3),
        ),
    )

    private fun optionsRows(): List<View> = listOf(
        ui.optionsRow(
            "Density",
            "Selection repaints in place — no layout shift",
            options = listOf("Compact", "Cozy", "Comfortable"),
            selected = densityIndex,
            onSelect = { densityIndex = it },
        ),
        ui.optionsRow(
            "Layout",
            "forceFull gives the options their own full-width line",
            options = listOf("List", "Grid"),
            selected = layoutIndex,
            onSelect = { layoutIndex = it },
            forceFull = true,
        ),
    )

    private fun textFieldRows(): List<View> = listOf(
        ui.textFieldRow(
            "Server URL",
            serverUrl,
            onChanged = { serverUrl = it },
            validator = { value ->
                when {
                    value.isBlank() -> "Required"
                    !value.startsWith("http://") && !value.startsWith("https://") ->
                        "Must start with http:// or https://"
                    else -> null
                }
            },
            maxLength = 80,
            keyboardType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI,
        ),
        ui.textFieldRow(
            "Retry timeout",
            retryTimeout,
            suffixText = "ms",
            onChanged = { retryTimeout = it },
            validator = { value -> if (value.toIntOrNull() == null) "Numbers only" else null },
            maxLength = 5,
            keyboardType = InputType.TYPE_CLASS_NUMBER,
            resetValue = "3200",
        ),
    )

    // ----------------------------------------------------------------- search

    private fun searchRows(): List<View> {
        val host = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        searchResultsHost = host
        return listOf(
            ui.linkRow(
                "Filter the component index",
                "The scaffold calls back on every keystroke",
            ),
            host,
        )
    }

    private fun renderSearchResults() {
        val host = searchResultsHost ?: return
        host.removeAllViews()
        val query = try {
            scaffold.searchQuery().trim()
        } catch (_: Throwable) {
            ""
        }
        val matches = componentIndex.filter { (title, category) ->
            query.isEmpty() ||
                title.contains(query, ignoreCase = true) ||
                category.contains(query, ignoreCase = true)
        }
        if (matches.isEmpty()) {
            host.addView(
                OmbUiEmptyState(ui).build(
                    OmbIllustration.SEARCH,
                    "No components found",
                    "Nothing in the index matches \"$query\".",
                    compact = true,
                ),
            )
            return
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        matches.forEachIndexed { index, (title, category) ->
            if (index > 0) column.addView(ui.rowDivider())
            column.addView(
                ui.baseRow(
                    title = title,
                    subtitle = category,
                    trailing = ui.chevron(),
                    onClick = { toast("$title · $category") },
                ),
            )
        }
        host.addView(column)
    }

    // ------------------------------------------------------------- empty states

    private fun illustrationGrid(): View {
        val labels = linkedMapOf(
            OmbIllustration.DATA to "Data",
            OmbIllustration.FILES to "Files",
            OmbIllustration.LOGS to "Logs",
            OmbIllustration.BROWSER to "Browser",
            OmbIllustration.SETTINGS to "Settings",
            OmbIllustration.SEARCH to "Search",
            OmbIllustration.ERROR to "Error",
            OmbIllustration.NETWORK to "Network",
        )
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        val values = labels.keys.toList()
        var index = 0
        while (index < values.size) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            }
            for (slot in 0 until 2) {
                val illustration = values.getOrNull(index + slot)
                if (illustration == null) {
                    row.addView(View(this).apply {
                        layoutParams = LinearLayout.LayoutParams(0, 1, 1f)
                    })
                } else {
                    val tile = OmbUiEmptyState(ui).tile(illustration, labels.getValue(illustration)) {
                        openEmptyStateSheet(illustration, labels.getValue(illustration))
                    }
                    tile.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                    row.addView(tile)
                }
            }
            column.addView(row)
            index += 2
        }
        column.addView(ui.rowDivider())
        column.addView(
            OmbUiEmptyState(ui).build(
                OmbIllustration.ERROR,
                "Something went wrong",
                "The error variant uses the danger role for the glyph, the headline and the action.",
                actionLabel = "Try again",
                compact = true,
                onAction = { toast("Empty-state action tapped") },
            ),
        )
        return column
    }

    private fun openEmptyStateSheet(illustration: OmbIllustration, label: String) {
        val controller = OmbSheet.show(
            this,
            theme,
            OmbSheetConfig("Empty state · $label", OmbSheetDetent.HALF),
            onDismissed = { sheet = null },
        ) {
            OmbSheet.page(ui) { column ->
                column.addView(
                    OmbUiEmptyState(ui).build(
                        illustration,
                        when (illustration) {
                            OmbIllustration.DATA -> "No data yet"
                            OmbIllustration.FILES -> "No files"
                            OmbIllustration.LOGS -> "No logs"
                            OmbIllustration.BROWSER -> "No pages"
                            OmbIllustration.SETTINGS -> "Nothing configured"
                            OmbIllustration.SEARCH -> "No results"
                            OmbIllustration.ERROR -> "Something went wrong"
                            OmbIllustration.NETWORK -> "Offline"
                        },
                        "OmbIllustration.${illustration.name} maps to one vector glyph and is drawn with the semantic colour roles.",
                        actionLabel = "Primary action",
                        onAction = { toast("Action for $label") },
                    ),
                )
            }
        }
        sheet = controller
    }

    // ------------------------------------------------------------------ sheets

    private fun sheetRows(): List<View> = listOf(
        ui.navigationRow(
            R.drawable.ic_settings_appearance,
            "Half sheet (55%)",
            "Drag handle, scrim dismiss, system Back closes it",
        ) { openSheetDemo(OmbSheetDetent.HALF) },
        ui.navigationRow(
            R.drawable.ic_settings_advanced,
            "Full sheet (90%)",
            "Long scrollable content at the taller detent",
        ) { openSheetDemo(OmbSheetDetent.FULL) },
        ui.navigationRow(
            R.drawable.ic_settings_transfer,
            "Nested page push",
            "Back pops one nested page before it closes the sheet",
        ) { openNestedSheetDemo() },
    )

    private fun openSheetDemo(detent: OmbSheetDetent): OmbSheetController? {
        val title = if (detent == OmbSheetDetent.FULL) "Full sheet · 90%" else "Half sheet · 55%"
        val controller = OmbSheet.show(
            this,
            theme,
            OmbSheetConfig(title, detent),
            onDismissed = { sheet = null },
        ) { sheetController ->
            OmbSheet.page(ui) { column ->
                column.addView(
                    ui.caption(
                        "SheetProps: detent=${if (detent == OmbSheetDetent.FULL) "FULL(0.90)" else "HALF(0.55)"}, " +
                            "dismissible=true. Drag the handle down or tap the scrim to close.",
                    ),
                )
                column.addView(ui.spacer(OmbSpace.S))
                val card = ui.card()
                card.addView(
                    ui.toggleRow(
                        "Live toggle in a sheet",
                        "The same ListItem family, inside the sheet page host",
                        checked = sheetToggle,
                    ) { sheetToggle = it },
                )
                card.addView(ui.rowDivider())
                card.addView(
                    ui.baseRow(
                        "Push a nested page",
                        "A second page inside the same sheet; header back arrow appears",
                        trailing = ui.chevron(),
                        onClick = { sheetController.pushPage(nestedSheetPage(sheetController), "Nested page") },
                    ),
                )
                if (detent == OmbSheetDetent.FULL) {
                    repeat(6) { index ->
                        card.addView(ui.rowDivider())
                        card.addView(
                            ui.baseRow(
                                "Scrollable demo row ${index + 1}",
                                "A long sheet keeps its own scroll position",
                                trailing = ui.statusPill("Row", Tone.NEUTRAL),
                            ),
                        )
                    }
                }
                column.addView(card)
                column.addView(ui.spacer(OmbSpace.L))
                column.addView(
                    ui.baseRow(
                        "Close sheet",
                        "Back or the header close button does the same",
                        trailing = ui.chevron(),
                        onClick = { sheetController.close() },
                    ),
                )
            }
        }
        sheet = controller
        return controller
    }

    private fun openNestedSheetDemo(): OmbSheetController? {
        val controller = OmbSheet.show(
            this,
            theme,
            OmbSheetConfig("Nested sheet flow", OmbSheetDetent.HALF),
            onDismissed = { sheet = null },
        ) { sheetController ->
            OmbSheet.page(ui) { column ->
                column.addView(
                    ui.caption("This root page stays underneath. The nested page below is pushed on top; Back pops it first."),
                )
                column.addView(ui.spacer(OmbSpace.S))
                val card = ui.card()
                card.addView(
                    ui.baseRow(
                        "Open nested page",
                        "Header shows a back arrow; system Back pops this page",
                        trailing = ui.chevron(),
                        onClick = { sheetController.pushPage(nestedSheetPage(sheetController), "Nested page") },
                    ),
                )
                card.addView(ui.rowDivider())
                card.addView(
                    ui.baseRow(
                        "Close sheet",
                        null,
                        trailing = ui.chevron(),
                        onClick = { sheetController.close() },
                    ),
                )
                column.addView(card)
            }
        }
        sheet = controller
        return controller
    }

    private fun nestedSheetPage(controller: OmbSheetController): View = OmbSheet.page(ui) { column ->
        column.addView(ui.caption("Nested page pushed with OmbSheetController.pushPage(). isSheetPage() semantics."))
        column.addView(ui.spacer(OmbSpace.S))
        val card = ui.card()
        card.addView(
            ui.baseRow(
                "Pop this page",
                "Returns to the sheet root",
                trailing = ui.chevron(),
                onClick = { controller.popPage() },
            ),
        )
        card.addView(ui.rowDivider())
        card.addView(
            ui.baseRow(
                "Close the whole sheet",
                "Back on the nested page pops it, a second Back closes the sheet",
                trailing = ui.chevron(),
                onClick = { controller.close() },
            ),
        )
        column.addView(card)
    }

    // ---------------------------------------------------------- scaffold actions

    private fun scaffoldActionRows(): List<View> = listOf(
        ui.linkRow(
            "Theme action",
            "First bar action cycles Light / Dark / AMOLED",
            trailing = ui.statusPill(modeLabel(mode), Tone.ACCENT),
            onClick = { cycleMode() },
        ),
        ui.linkRow(
            "Menu action",
            "Second bar action opens the gallery sheet menu",
            trailing = ui.chevron(),
            onClick = { openGalleryMenu() },
        ),
        ui.linkRow(
            "Under-bar search",
            "Morphs open below the title; results filter live",
            trailing = ui.statusPill("Open", Tone.SUCCESS),
            onClick = { toast("Search is the bar under the title") },
        ),
    )

    private fun integrationRows(): List<View> = listOf(
        ui.navigationRow(
            R.drawable.ic_settings_advanced,
            "Settings root (migrated)",
            "The real Settings root, rebuilt on OmbScaffoldHost + OmbListItem",
        ) { openSettingsRoot() },
        ui.navigationRow(
            R.drawable.ic_settings_appearance,
            "This gallery's entry",
            "Settings > This app > Design system (preview, debug builds only)",
        ) { toast("Settings > This app > Design system") },
    )

    private fun openSettingsRoot() {
        try {
            startActivity(SettingsActivity.intent(this))
        } catch (t: Throwable) {
            toast("Could not open Settings: ${t.message ?: "unknown error"}")
        }
    }

    private fun openGalleryMenu() {
        val controller = OmbSheet.show(
            this,
            theme,
            OmbSheetConfig("Gallery menu", OmbSheetDetent.HALF),
            onDismissed = { sheet = null },
        ) { menu ->
            OmbSheet.page(ui) { column ->
                column.addView(ui.sectionLabel("Theme", firstSection = true))
                val card = ui.card()
                OmbThemeMode.values().forEachIndexed { index, value ->
                    if (index > 0) card.addView(ui.rowDivider())
                    card.addView(
                        ui.baseRow(
                            title = modeLabel(value),
                            subtitle = "OmbTheme.${value.name.lowercase()}()",
                            trailing = if (value == mode) ui.icon(R.drawable.ic_check, theme.colors.accentText, 18) else null,
                            onClick = {
                                menu.close()
                                applyMode(value)
                            },
                        ),
                    )
                }
                column.addView(card)
                column.addView(ui.spacer(OmbSpace.L))
                val aboutCard = ui.card()
                aboutCard.addView(
                    ui.baseRow(
                        "About this gallery",
                        "Component API, token sources and next-pass TODOs",
                        trailing = ui.chevron(),
                        onClick = { menu.pushPage(aboutPage(menu), "About") },
                    ),
                )
                column.addView(aboutCard)
            }
        }
        sheet = controller
    }

    private fun aboutPage(controller: OmbSheetController): View = OmbSheet.page(ui) { column ->
        column.addView(ui.caption("OmbUi is the canonical design-system layer. It ports FlClash's prism_ui tokens + lib/ui widgets to Android Views."))
        column.addView(ui.spacer(OmbSpace.S))
        val card = ui.card()
        listOf(
            "OmbUiTheme.kt" to "OmbTheme, Context.ombTheme, light/dark/AMOLED, dynamic accent",
            "OmbUiListItem.kt" to "one baseRow + navigation/toggle/checkbox/options/select/textfield rows",
            "OmbUiScaffold.kt" to "OmbScaffoldHost chrome + OmbScaffold.page grouped cards + search",
            "OmbUiEmptyState.kt" to "OmbIllustration enum + empty state",
            "OmbUiSheet.kt" to "detents, drag handle, nested page push, back one level",
        ).forEachIndexed { index, (name, detail) ->
            if (index > 0) card.addView(ui.rowDivider())
            card.addView(ui.baseRow(name, detail))
        }
        column.addView(card)
        column.addView(ui.spacer(OmbSpace.L))
        column.addView(
            ui.baseRow(
                "Close",
                null,
                trailing = ui.chevron(),
                onClick = { controller.close() },
            ),
        )
    }

    // ------------------------------------------------------------- NEXT WAVE

    private fun todoRows(): List<View> {
        val items = listOf(
            "PagedSheetRoute" to "swipe between sheet pages (FlClash PagedSheetRoute)",
            "Selectable cards" to "Card(isSelected, fillsSelection) selection state",
            "AppGlyphs" to "the full FlClash glyph icon set",
            "Snackbar host" to "transient bottom messages",
        )
        val rows = ArrayList<View>()
        items.forEach { (title, detail) ->
            rows.add(
                ui.baseRow(
                    title = title,
                    subtitle = "Next wave: $detail",
                    trailing = ui.statusPill("NEXT WAVE", Tone.WARNING),
                    onClick = { showTodoNote(title) },
                ),
            )
        }
        val note = ui.text("", theme.type.footnote, theme.colors.warning, maxLines = 3).apply {
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
            setLineSpacing(ui.dp(2).toFloat(), 1f)
            visibility = if (lastTodo != null) View.VISIBLE else View.GONE
            text = lastTodo?.let { "Coming in the next wave: $it." } ?: ""
        }
        todoNoteView = note
        rows.add(note)
        return rows
    }

    private fun showTodoNote(label: String) {
        lastTodo = label
        val note = todoNoteView ?: return
        note.text = "Coming in the next wave: $label."
        note.visibility = View.VISIBLE
        toast("Next wave: $label")
    }

    // ------------------------------------------------------- capture helpers

    private fun scrollToSection(name: String) {
        val scroll = scaffold.scrollHost.getChildAt(0) as? ScrollView ?: return
        val column = scroll.getChildAt(0) as? ViewGroup ?: return
        val label = when (name.lowercase()) {
            "top" -> return
            "appearance", "appear" -> "APPEARANCE"
            "empty", "states", "empty-states" -> "EMPTY STATES"
            "sheets", "sheet" -> "SHEETS & NESTED PAGES"
            "rows", "navigation", "nav" -> "NAVIGATION ROWS"
            "tokens", "type" -> "TYPE RAMP"
            "colour", "color", "colors", "colours" -> "COLOUR ROLES"
            "motion", "shape" -> "MOTION & SHAPE"
            "toggle", "checkbox", "toggles" -> "TOGGLE & CHECKBOX"
            "select" -> "SELECT ROWS"
            "options" -> "OPTIONS ROWS"
            "text", "fields", "textfield" -> "TEXT FIELD ROWS"
            "search" -> "UNDER-BAR SEARCH"
            "actions", "scaffold", "scaffold-actions" -> "SCAFFOLD ACTIONS"
            "integrations" -> "INTEGRATIONS"
            "todo", "next", "wave" -> "NEXT WAVE"
            else -> name.uppercase()
        }
        val target = findText(column, label) ?: return
        val rect = Rect()
        target.getDrawingRect(rect)
        column.offsetDescendantRectToMyCoords(target, rect)
        scroll.scrollTo(0, (rect.top - ui.dp(OmbSpace.XXL)).coerceAtLeast(0))
    }

    private fun findText(root: View, text: String): View? {
        // The component-index list inside the under-bar-search section repeats
        // most section names, so it must not win the search for the real label.
        val searchHost = searchResultsHost
        if (searchHost != null && root === searchHost) return null
        if (root is TextView && root.text.toString().equals(text, ignoreCase = true)) return root
        if (root is ViewGroup) {
            for (index in 0 until root.childCount) {
                findText(root.getChildAt(index), text)?.let { return it }
            }
        }
        return null
    }

    private fun openSheetExtra(which: String) {
        when (which.lowercase()) {
            "half" -> openSheetDemo(OmbSheetDetent.HALF)
            "full" -> openSheetDemo(OmbSheetDetent.FULL)
            "nested" -> openNestedSheetDemo()
            "nested-page" -> openNestedSheetDemo()?.let { sheet ->
                sheet.pushPage(nestedSheetPage(sheet), "Nested page")
            }
        }
    }

    // ------------------------------------------------------------------ helpers

    private fun toast(text: String) {
        android.widget.Toast.makeText(this, text, android.widget.Toast.LENGTH_SHORT).show()
    }

    companion object {
        const val EXTRA_MODE = "omb_mode"
        const val EXTRA_SCROLL = "omb_scroll"
        const val EXTRA_SHEET = "omb_sheet"
        const val EXTRA_OPEN = "omb_open"
        const val EXTRA_QUERY = "omb_query"

        /** Intent used by the Settings developer row and the capture scripts. */
        fun intent(
            context: android.content.Context,
            mode: OmbThemeMode? = null,
            scrollTo: String? = null,
            openSheet: String? = null,
            open: String? = null,
            query: String? = null,
        ): Intent = Intent(context, OmbUiGalleryActivity::class.java).apply {
            if (context !is ComponentActivity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (mode != null) putExtra(EXTRA_MODE, mode.name.lowercase())
            if (scrollTo != null) putExtra(EXTRA_SCROLL, scrollTo)
            if (openSheet != null) putExtra(EXTRA_SHEET, openSheet)
            if (open != null) putExtra(EXTRA_OPEN, open)
            if (query != null) putExtra(EXTRA_QUERY, query)
        }
    }
}
