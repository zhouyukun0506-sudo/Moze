package com.openmausbot.android.feature.home

import android.view.View
import com.openmausbot.android.OmbScaffoldHost
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.dispatchBack
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.feature.settings.SettingsRoute
import com.openmausbot.android.feature.web.WebFallbackRoute

/** Help / About: build identity plus the places people look for when stuck. */
class HelpPage : OmbPage() {

    override val id: String = "help"
    override val title: CharSequence? = null
    override val showBack: Boolean = true

    override fun createView(host: OmbPageHost): View {
        val shell = OmbScaffoldHost(host.activity, host.theme, onBack = { host.dispatchBack() })
        shell.setTitle(host.str(R.string.shell_help_title))
        val ui = host.ui
        val activity = host.activity
        val version = runCatching {
            activity.packageManager.getPackageInfo(activity.packageName, 0).versionName
        }.getOrNull().orEmpty()
        val page = com.openmausbot.android.OmbScaffold.page(ui) {
            card {
                it.addView(ui.text(host.str(R.string.shell_help_app), ui.theme.type.title, ui.theme.colors.label))
                it.addView(
                    ui.text(
                        host.str(R.string.shell_help_version) + " " + version,
                        ui.theme.type.caption,
                        ui.theme.colors.sublabel,
                    ),
                )
            }
            section(
                host.str(R.string.shell_help_section),
                listOf(
                    ui.navigationRow(
                        icon = R.drawable.ic_settings_appearance,
                        title = host.str(R.string.shell_you_design),
                        subtitle = host.str(R.string.shell_you_design_subtitle),
                        onClick = { activity.startActivity(com.openmausbot.android.OmbUiGalleryActivity.intent(activity)) },
                    ),
                    ui.navigationRow(
                        icon = R.drawable.ic_settings_advanced,
                        title = host.str(R.string.settings_native_title),
                        subtitle = host.str(R.string.shell_entry_settings_subtitle),
                        onClick = { SettingsRoute.open(activity) },
                    ),
                    ui.navigationRow(
                        icon = R.drawable.ic_shell_web,
                        title = host.str(R.string.shell_entry_web),
                        subtitle = host.str(R.string.shell_entry_web_subtitle),
                        onClick = { WebFallbackRoute.open(activity) },
                    ),
                ),
            )
        }
        shell.show(page)
        return shell.root
    }
}
