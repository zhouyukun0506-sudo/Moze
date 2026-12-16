package com.openmausbot.android.feature.settings

import android.widget.LinearLayout
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbSheetDetent
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbThemeMode
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.core.ui.ShellAppearance

/**
 * The shell's appearance sheet: light / dark / AMOLED plus the Material You
 * accent toggle, the FlClash "nested sheet" pattern for a short choice list.
 *
 * The sheet itself is an [com.openmausbot.android.OmbSheet] overlay owned by
 * the current page's host; the shell's single back callback asks `handleBack()`
 * before popping pages, so closing the sheet never leaves the page. Changing a
 * value persists it and asks the shell to re-theme immediately — the sheet
 * closes first so the person sees the page (not a half-themed sheet) after the
 * tap.
 */
class ShellAppearanceSheet(private val host: OmbPageHost) {

    fun show(onThemeChanged: () -> Unit) {
        host.openSheet(
            OmbSheetConfig(
                title = host.str(R.string.shell_appearance_title),
                detent = OmbSheetDetent.HALF,
            ),
        ) { sheet -> content(sheet, onThemeChanged) }
    }

    private fun content(sheet: OmbSheetController, onThemeChanged: () -> Unit): LinearLayout {
        val ui = host.ui
        val activity = host.activity
        val currentMode = ShellAppearance.mode(activity) ?: OmbThemeMode.DARK
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.L), ui.dp(OmbSpace.XXL))
        }
        val modes = listOf(OmbThemeMode.LIGHT, OmbThemeMode.DARK, OmbThemeMode.AMOLED)
        val labels = listOf(
            host.str(R.string.shell_appearance_light),
            host.str(R.string.shell_appearance_dark),
            host.str(R.string.shell_appearance_amoled),
        )
        column.addView(
            ui.optionsRow(
                title = host.str(R.string.shell_appearance_mode),
                subtitle = host.str(R.string.shell_appearance_mode_hint),
                options = labels,
                selected = modes.indexOf(currentMode).coerceAtLeast(0),
                onSelect = { index ->
                    val mode = modes.getOrNull(index) ?: return@optionsRow
                    ShellAppearance.setMode(activity, mode)
                    sheet.close()
                    onThemeChanged()
                },
            ),
        )
        column.addView(
            ui.toggleRow(
                title = host.str(R.string.shell_appearance_dynamic),
                subtitle = if (ShellAppearance.dynamicSupported()) {
                    host.str(R.string.shell_appearance_dynamic_hint)
                } else {
                    host.str(R.string.shell_appearance_dynamic_unsupported)
                },
                checked = ShellAppearance.dynamicEnabled(activity),
                onCheckedChange = { enabled ->
                    if (!ShellAppearance.dynamicSupported()) return@toggleRow
                    ShellAppearance.setDynamicEnabled(activity, enabled)
                    sheet.close()
                    onThemeChanged()
                },
            ),
        )
        column.addView(
            ui.text(
                host.str(R.string.shell_appearance_note),
                ui.theme.type.caption,
                ui.theme.colors.faint,
                maxLines = 3,
            ).apply {
                setPadding(ui.dp(OmbSpace.XS), ui.dp(OmbSpace.L), ui.dp(OmbSpace.XS), 0)
            },
        )
        return column
    }
}
