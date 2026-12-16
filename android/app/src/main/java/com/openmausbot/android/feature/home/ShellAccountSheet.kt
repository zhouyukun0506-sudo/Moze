package com.openmausbot.android.feature.home

import android.widget.LinearLayout
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbSheetDetent
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbUiGalleryActivity
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.feature.browser.BrowserRoute
import com.openmausbot.android.feature.settings.SettingsRoute
import com.openmausbot.android.feature.surfaces.SurfacesRoute
import com.openmausbot.android.feature.web.WebFallbackRoute

/**
 * The shell menu ("You"/drawer): every native destination in one place, the
 * FlClash-style list of places rather than an avatar pop-over.
 */
class ShellAccountSheet(private val host: OmbPageHost) {

    fun show() {
        host.openSheet(
            OmbSheetConfig(
                title = host.str(R.string.shell_menu_title),
                detent = OmbSheetDetent.FULL,
            ),
        ) { sheet -> content(sheet) }
    }

    private fun content(sheet: OmbSheetController): LinearLayout {
        val ui = host.ui
        val activity = host.activity
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.L), ui.dp(OmbSpace.XXL))
        }
        fun row(icon: Int, title: Int, subtitle: Int, action: () -> Unit) {
            column.addView(
                ui.navigationRow(
                    icon = icon,
                    title = host.str(title),
                    subtitle = host.str(subtitle),
                    onClick = {
                        sheet.close()
                        action()
                    },
                ),
            )
        }

        column.addView(ui.sectionLabel(host.str(R.string.shell_menu_places), firstSection = true))
        row(R.drawable.ic_surface_inbox, R.string.surfaces_inbox_title, R.string.surfaces_inbox_subtitle) {
            SurfacesRoute.open(activity, SurfacesRoute.INBOX)
        }
        row(R.drawable.ic_surface_rooms, R.string.surfaces_rooms_title, R.string.surfaces_rooms_subtitle) {
            SurfacesRoute.open(activity, SurfacesRoute.ROOMS)
        }
        row(R.drawable.ic_surface_routines, R.string.shell_entry_tasks, R.string.surfaces_routines_subtitle) {
            SurfacesRoute.open(activity, SurfacesRoute.ROUTINES)
        }
        row(R.drawable.ic_surface_files, R.string.surfaces_files_title, R.string.surfaces_files_subtitle) {
            SurfacesRoute.open(activity, SurfacesRoute.FILES)
        }
        row(R.drawable.ic_surface_usage, R.string.surfaces_usage_title, R.string.surfaces_usage_subtitle) {
            SurfacesRoute.open(activity, SurfacesRoute.USAGE)
        }
        row(R.drawable.ic_workspace_globe, R.string.shell_entry_browser, R.string.shell_entry_browser_subtitle) {
            BrowserRoute.open(activity)
        }

        column.addView(ui.sectionLabel(host.str(R.string.shell_menu_workspace), firstSection = false))
        row(R.drawable.ic_settings_features, R.string.shell_new_bot_title, R.string.shell_new_bot_body) {
            NewBotSheet(host).show()
        }
        row(R.drawable.ic_settings_advanced, R.string.settings_native_title, R.string.shell_entry_settings_subtitle) {
            SettingsRoute.open(activity)
        }
        row(R.drawable.ic_settings_appearance, R.string.shell_you_design, R.string.shell_you_design_subtitle) {
            activity.startActivity(OmbUiGalleryActivity.intent(activity))
        }
        row(R.drawable.ic_shell_web, R.string.shell_entry_web, R.string.shell_entry_web_subtitle) {
            WebFallbackRoute.open(activity)
        }

        column.addView(ui.sectionLabel(host.str(R.string.shell_menu_more), firstSection = false))
        column.addView(
            ui.navigationRow(
                icon = R.drawable.ic_shell_web,
                title = host.str(R.string.shell_announcements_title),
                subtitle = host.str(R.string.shell_announcements_subtitle),
                onClick = {
                    sheet.close()
                    host.navigator.push(AnnouncementsPage(), host)
                },
            ),
        )
        column.addView(
            ui.navigationRow(
                icon = R.drawable.ic_settings_ai,
                title = host.str(R.string.shell_tools_title),
                subtitle = host.str(R.string.shell_tools_subtitle),
                onClick = {
                    sheet.close()
                    host.navigator.push(ToolsPage(), host)
                },
            ),
        )
        column.addView(
            ui.navigationRow(
                icon = R.drawable.ic_shell_web,
                title = host.str(R.string.shell_published_apps_title),
                subtitle = host.str(R.string.shell_published_apps_subtitle),
                onClick = {
                    sheet.close()
                    host.navigator.push(PublishedAppsPage(), host)
                },
            ),
        )

        column.addView(
            ui.navigationRow(
                icon = R.drawable.ic_settings_appearance,
                title = host.str(R.string.shell_help_title),
                subtitle = host.str(R.string.shell_help_subtitle),
                onClick = {
                    sheet.close()
                    host.navigator.push(HelpPage(), host)
                },
            ),
        )

        column.addView(ui.sectionLabel(host.str(R.string.shell_menu_account), firstSection = false))
        row(R.drawable.ic_settings_plan, R.string.shell_you_account, R.string.shell_you_account_subtitle) {
            SettingsRoute.open(activity, "account")
        }
        row(R.drawable.ic_settings_spending, R.string.shell_you_plan, R.string.shell_you_plan_subtitle) {
            SettingsRoute.open(activity, "plan")
        }
        return column
    }
}
