package com.openmausbot.android.feature.surfaces

import com.openmausbot.android.SurfacesPages
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbSheet
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbSheetDetent
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbThemeMode
import com.openmausbot.android.R
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.Tone
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.ui.ShellAppearance
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

private data class ScreensEntry(
    val icon: Int,
    val title: String,
    val subtitle: String,
    val run: () -> Unit,
)

// --------------------------------------------------------------- screens menu

/**
 * The one "go elsewhere" sheet: every surface, the appearance switch and the
 * web fallback. It replaces the old activity hub for in-app navigation and keeps
 * the shell-style sheet-first model.
 */
class ScreensMenuSheet(private val current: SurfacePage) {

    fun show(host: OmbPageHost) {
        val surfaceHost = host.surfaceHost
        val activity = host.activity
        val ui = host.ui
        val widgets = SurfacesWidgets(ui)
        var controller: OmbSheetController? = null
        controller = host.openSheet(
            OmbSheetConfig(activity.getString(R.string.surfaces_screens_title), OmbSheetDetent.FULL),
        ) { sheet ->
            OmbSheet.page(ui) { column ->
                val card = ui.card(0)
                val entries = listOf(
                    ScreensEntry(R.drawable.ic_settings_refresh, activity.getString(R.string.surfaces_refresh), activity.getString(R.string.surfaces_refreshing)) {
                        SurfacesState.refreshEverything(force = true)
                        surfaceHost?.toast(activity.getString(R.string.surfaces_refreshing))
                    },
                    ScreensEntry(R.drawable.ic_workspace_grid, activity.getString(R.string.surfaces_hub_title), activity.getString(R.string.surfaces_hub_section)) {
                        surfaceHost?.openSurface(SurfacesPages.HUB)
                    },
                    ScreensEntry(R.drawable.ic_surface_inbox, activity.getString(R.string.surfaces_inbox_title), activity.getString(R.string.surfaces_inbox_subtitle)) {
                        surfaceHost?.openSurface(SurfacesPages.INBOX)
                    },
                    ScreensEntry(R.drawable.ic_surface_rooms, activity.getString(R.string.surfaces_rooms_title), activity.getString(R.string.surfaces_rooms_subtitle)) {
                        surfaceHost?.openSurface(SurfacesPages.ROOMS)
                    },
                    ScreensEntry(R.drawable.ic_surface_routines, activity.getString(R.string.surfaces_routines_title), activity.getString(R.string.surfaces_routines_subtitle)) {
                        surfaceHost?.openSurface(SurfacesPages.ROUTINES)
                    },
                    ScreensEntry(R.drawable.ic_surface_files, activity.getString(R.string.surfaces_files_title), activity.getString(R.string.surfaces_files_subtitle)) {
                        surfaceHost?.openSurface(SurfacesPages.FILES)
                    },
                    ScreensEntry(R.drawable.ic_surface_usage, activity.getString(R.string.surfaces_usage_title), activity.getString(R.string.surfaces_usage_subtitle)) {
                        surfaceHost?.openSurface(SurfacesPages.USAGE)
                    },
                )
                entries.forEach { entry ->
                    if (card.childCount > 0) card.addView(ui.rowDivider())
                    card.addView(
                        ui.navigationRow(entry.icon, entry.title, entry.subtitle) {
                            sheet.close()
                            entry.run()
                        },
                    )
                }
                card.addView(ui.rowDivider())
                card.addView(
                    ui.navigationRow(
                        R.drawable.ic_settings_appearance,
                        activity.getString(R.string.surfaces_appearance_title),
                        activity.getString(R.string.surfaces_appearance_subtitle),
                    ) {
                        sheet.close()
                        AppearanceSheet(current).show(host)
                    },
                )
                card.addView(ui.rowDivider())
                card.addView(
                    ui.navigationRow(
                        R.drawable.ic_shell_web,
                        activity.getString(R.string.shell_entry_web),
                        activity.getString(R.string.surfaces_screens_web_subtitle),
                    ) {
                        sheet.close()
                        surfaceHost?.openWebApp()
                    },
                )
                column.addView(card)
                column.addView(widgets.caption(activity.getString(R.string.surfaces_screens_note)))
            }
        }
        current.trackSheet(controller)
    }
}

// ---------------------------------------------------------------- appearance

/** Live Light / Dark / AMOLED switch using the design system's own store. */
class AppearanceSheet(private val current: SurfacePage) {

    fun show(host: OmbPageHost) {
        val activity = host.activity
        val ui = host.ui
        var controller: OmbSheetController? = null
        controller = host.openSheet(
            OmbSheetConfig(activity.getString(R.string.surfaces_appearance_title), OmbSheetDetent.HALF),
        ) { sheet ->
            val stored = ShellAppearance.mode(activity) ?: OmbThemeMode.DARK
            val selected = when (stored) {
                OmbThemeMode.LIGHT -> 0
                OmbThemeMode.AMOLED -> 2
                else -> 1
            }
            val options = listOf(
                activity.getString(R.string.surfaces_appearance_light),
                activity.getString(R.string.surfaces_appearance_dark),
                activity.getString(R.string.surfaces_appearance_amoled),
            )
            OmbSheet.page(ui) { column ->
                val card = ui.card(0)
                var currentIndex = selected
                val row = ui.optionsRow(
                    title = activity.getString(R.string.surfaces_appearance_mode),
                    subtitle = activity.getString(R.string.surfaces_appearance_hint),
                    options = options,
                    selected = currentIndex,
                    onSelect = { index ->
                        currentIndex = index
                        val mode = when (index) {
                            0 -> OmbThemeMode.LIGHT
                            2 -> OmbThemeMode.AMOLED
                            else -> OmbThemeMode.DARK
                        }
                        ShellAppearance.setMode(activity, mode)
                        host.onAppearanceChanged()
                        sheet.retheme(host.theme)
                    },
                    forceFull = true,
                )
                card.addView(row)
                column.addView(card)
                column.addView(SurfacesWidgets(ui).caption(activity.getString(R.string.surfaces_appearance_note)))
            }
        }
        current.trackSheet(controller)
    }
}

// --------------------------------------------------------------- create room

/**
 * The fully native "new room" form: name, description and the member bots
 * (checkbox rows). Posts the same body the web app's New group chat dialog
 * sends to `POST /api/groups`.
 */
class CreateRoomSheet(private val current: SurfacePage, private val onCreated: (String?) -> Unit) {

    fun show(host: OmbPageHost) {
        val activity = host.activity
        val ui = host.ui
        val widgets = SurfacesWidgets(ui)
        val bots = AppState.botsFlow.value.data?.bots.orEmpty()
        val members = LinkedHashSet<String>()
        var name = ""
        var description = ""
        var saving = false
        var controller: OmbSheetController? = null

        val errorView = ui.text("", ui.theme.type.caption, ui.theme.colors.danger, maxLines = 3).apply {
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.L), 0)
            visibility = View.GONE
        }
        lateinit var createButton: TextView

        fun validate(): String? {
            if (name.trim().isEmpty()) return activity.getString(R.string.surfaces_rooms_form_name_required)
            if (members.isEmpty()) return activity.getString(R.string.surfaces_rooms_form_members_required)
            return null
        }

        fun submit() {
            if (saving) return
            val problem = validate()
            if (problem != null) {
                errorView.text = problem
                errorView.visibility = View.VISIBLE
                return
            }
            saving = true
            errorView.visibility = View.GONE
            createButton.isEnabled = false
            createButton.alpha = 0.6f
            current.runAction {
                val result = SurfacesActions.createRoom(
                    activity,
                    name.trim(),
                    members.toList(),
                    description.trim(),
                )
                saving = false
                createButton.isEnabled = true
                createButton.alpha = 1f
                if (result.ok) {
                    SurfacesState.refreshRooms(force = true)
                    SurfacesState.refreshInbox(force = true)
                    AppState.invalidateBots()
                    AppState.refreshBots(force = true)
                    val roomId = result.body?.optJSONObject("group")?.optString("id")
                    controller?.close()
                    activity.let { host.toast(it.getString(R.string.surfaces_rooms_created)) }
                    onCreated(roomId?.ifBlank { null })
                } else {
                    errorView.text = result.error ?: activity.getString(R.string.surfaces_action_failed)
                    errorView.visibility = View.VISIBLE
                }
            }
        }

        controller = host.openSheet(
            OmbSheetConfig(activity.getString(R.string.surfaces_rooms_create), OmbSheetDetent.FULL),
        ) { sheet ->
            OmbSheet.page(ui) { column ->
                val form = ui.card(0)
                form.addView(
                    widgets.fieldBlock(
                        activity.getString(R.string.surfaces_rooms_form_name),
                        widgets.textField(
                            activity.getString(R.string.surfaces_rooms_form_name_hint),
                            "",
                            { name = it },
                            maxLength = 100,
                        ),
                    ),
                )
                form.addView(ui.rowDivider())
                form.addView(
                    widgets.fieldBlock(
                        activity.getString(R.string.surfaces_rooms_form_description),
                        widgets.textField(
                            activity.getString(R.string.surfaces_rooms_form_description_hint),
                            "",
                            { description = it },
                            singleLine = false,
                            lines = 3,
                        ),
                        activity.getString(R.string.surfaces_rooms_form_description_hint_long),
                    ),
                )
                column.addView(form)

                column.addView(widgets.sectionLabel(activity.getString(R.string.surfaces_rooms_form_members)))
                val memberCard = ui.card(0)
                if (bots.isEmpty()) {
                    memberCard.addView(
                        ui.baseRow(
                            title = activity.getString(R.string.surfaces_rooms_form_no_bots),
                            subtitle = activity.getString(R.string.surfaces_rooms_form_no_bots_hint),
                            onClick = null,
                        ),
                    )
                }
                bots.forEachIndexed { index, bot ->
                    if (index > 0) memberCard.addView(ui.rowDivider())
                    memberCard.addView(
                        ui.checkboxRow(
                            title = bot.name,
                            subtitle = bot.description.takeIf { it.isNotBlank() },
                            leading = ui.identityTile(bot.initials, bot.colorName),
                            checked = false,
                        ) { checked ->
                            if (checked) members.add(bot.id) else members.remove(bot.id)
                        },
                    )
                }
                column.addView(memberCard)
                column.addView(errorView)

                createButton = widgets.primaryButton(activity.getString(R.string.surfaces_rooms_form_create)) { submit() }
                column.addView(createButton.apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(OmbSpace.L)
                })
                column.addView(widgets.caption(activity.getString(R.string.surfaces_rooms_form_note)))
            }
        }
        current.trackSheet(controller)
    }
}

// -------------------------------------------------------------------- budget

/**
 * Monthly budget entry for the Usage screen: writes the same
 * `PUT /api/config {budgets:{monthlyUsd,warnAtPercent}}` the web Settings ->
 * Spending page writes, then asks the page to reload `/api/usage`.
 */
class BudgetSheet(private val current: SurfacePage, private val onSaved: () -> Unit) {

    fun show(host: OmbPageHost, initial: SurfacesApi.BudgetConfig?) {
        val activity = host.activity
        val ui = host.ui
        val widgets = SurfacesWidgets(ui)
        var monthly = initial?.monthlyUsd?.let { formatNumber(it) }.orEmpty()
        var warn = initial?.warnAtPercent?.toString() ?: "80"
        var saving = false
        var controller: OmbSheetController? = null

        val errorView = ui.text("", ui.theme.type.caption, ui.theme.colors.danger, maxLines = 3).apply {
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.L), 0)
            visibility = View.GONE
        }
        lateinit var saveButton: TextView

        fun save(clear: Boolean) {
            if (saving) return
            val amount = if (clear) 0.0 else monthly.trim().replace(",", ".").toDoubleOrNull()
            if (amount == null || amount < 0 || amount > 1_000_000) {
                errorView.text = activity.getString(R.string.surfaces_usage_budget_invalid)
                errorView.visibility = View.VISIBLE
                return
            }
            val warnPercent = warn.trim().toIntOrNull()?.coerceIn(1, 100)
            saving = true
            errorView.visibility = View.GONE
            saveButton.isEnabled = false
            saveButton.alpha = 0.6f
            current.runAction {
                val result = SurfacesActions.saveBudget(activity, amount, warnPercent)
                saving = false
                saveButton.isEnabled = true
                saveButton.alpha = 1f
                if (result.ok) {
                    SurfacesState.refreshUsage(UsageRange.WEEK, force = true)
                    SurfacesState.refreshUsage(UsageRange.TODAY, force = true)
                    SurfacesState.refreshUsage(UsageRange.MONTH, force = true)
                    controller?.close()
                    host.toast(activity.getString(R.string.surfaces_usage_budget_saved))
                    onSaved()
                } else {
                    errorView.text = result.error ?: activity.getString(R.string.surfaces_action_failed)
                    errorView.visibility = View.VISIBLE
                }
            }
        }

        controller = host.openSheet(
            OmbSheetConfig(activity.getString(R.string.surfaces_usage_budget_title), OmbSheetDetent.HALF),
        ) { sheet ->
            OmbSheet.page(ui) { column ->
                val form = ui.card(0)
                form.addView(
                    widgets.fieldBlock(
                        activity.getString(R.string.surfaces_usage_budget_monthly),
                        widgets.textField(
                            activity.getString(R.string.surfaces_usage_budget_monthly_hint),
                            monthly,
                            { monthly = it },
                            keyboardType = android.text.InputType.TYPE_CLASS_NUMBER or
                                android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL,
                        ),
                        activity.getString(R.string.surfaces_usage_budget_monthly_hint_long),
                    ),
                )
                form.addView(ui.rowDivider())
                form.addView(
                    widgets.fieldBlock(
                        activity.getString(R.string.surfaces_usage_budget_warn),
                        widgets.textField(
                            activity.getString(R.string.surfaces_usage_budget_warn_hint),
                            warn,
                            { warn = it },
                            keyboardType = android.text.InputType.TYPE_CLASS_NUMBER,
                            maxLength = 3,
                        ),
                    ),
                )
                column.addView(form)
                column.addView(errorView)
                saveButton = widgets.primaryButton(activity.getString(R.string.surfaces_usage_budget_save)) { save(false) }
                column.addView(saveButton.apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(OmbSpace.L)
                })
                val clear = widgets.outlinedButton(activity.getString(R.string.surfaces_usage_budget_clear)) { save(true) }
                column.addView(clear.apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(OmbSpace.S)
                })
                column.addView(widgets.caption(activity.getString(R.string.surfaces_usage_budget_note)))
            }
        }
        current.trackSheet(controller)
    }

    private fun formatNumber(value: Double): String =
        if (value == value.toLong().toDouble()) value.toLong().toString() else String.format(java.util.Locale.US, "%.2f", value)
}

// --------------------------------------------------------------- confirm sheet

/** A destructive action always asks first, in the shared sheet layer. */
class ConfirmSheet(
    private val title: String,
    private val body: String,
    private val confirmLabel: String,
    private val onConfirm: () -> Unit,
) {

    fun show(host: OmbPageHost) {
        val activity = host.activity
        val ui = host.ui
        val widgets = SurfacesWidgets(ui)
        host.openSheet(OmbSheetConfig(title, OmbSheetDetent.HALF)) { sheet ->
            OmbSheet.page(ui) { column ->
                column.addView(
                    widgets.emptyState(
                        OmbIllustration.ERROR,
                        title,
                        body,
                    ),
                )
                val confirm = widgets.primaryButton(confirmLabel) {
                    sheet.close()
                    onConfirm()
                }
                confirm.background = ui.ripple(
                    com.openmausbot.android.OmbRadius.CONTROL,
                    ui.rounded(ui.theme.colors.danger, com.openmausbot.android.OmbRadius.CONTROL),
                )
                column.addView(confirm)
                val cancel = widgets.outlinedButton(activity.getString(R.string.surfaces_cancel)) { sheet.close() }
                column.addView(cancel.apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(OmbSpace.S)
                })
            }
        }
    }
}

// --------------------------------------------------------------- file preview

/**
 * In-app preview for what this screen can draw itself: images and plain text.
 * Everything else hands over to the system viewer, exactly like the old page.
 */
class FilePreviewSheet(private val current: SurfacePage, private val entry: SurfacesApi.FileEntry) {

    fun show(host: OmbPageHost) {
        val activity = host.activity
        val ui = host.ui
        val widgets = SurfacesWidgets(ui)
        var controller: OmbSheetController? = null

        controller = host.openSheet(
            OmbSheetConfig(entry.name, OmbSheetDetent.FULL),
        ) { sheet ->
            OmbSheet.page(ui) { column ->
                column.addView(widgets.caption(activity.getString(R.string.surfaces_files_preview_meta, entry.origin, SurfacesApi.fileSize(entry.size))))
                val hostBox = FrameLayout(activity).apply {
                    background = ui.rounded(ui.theme.colors.surfaceInset, com.openmausbot.android.OmbRadius.CARD, ui.theme.colors.hairline)
                    layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ui.dp(240)).apply {
                        topMargin = ui.dp(OmbSpace.S)
                    }
                }
                val status = ui.text(
                    activity.getString(R.string.surfaces_files_preview_loading),
                    ui.theme.type.footnote,
                    ui.theme.colors.sublabel,
                ).apply {
                    gravity = Gravity.CENTER
                    layoutParams = FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        Gravity.CENTER,
                    )
                }
                hostBox.addView(status)
                column.addView(hostBox)

                if (entry.isImage) {
                    current.runAction {
                        val bitmap = withContext(Dispatchers.IO) { decodeSampled(entry) }
                        withContext(Dispatchers.Main) {
                            status.visibility = View.GONE
                            if (bitmap != null) {
                                hostBox.removeAllViews()
                                hostBox.addView(
                                    ImageView(activity).apply {
                                        setImageBitmap(bitmap)
                                        scaleType = ImageView.ScaleType.FIT_CENTER
                                        contentDescription = entry.name
                                        layoutParams = FrameLayout.LayoutParams(
                                            ViewGroup.LayoutParams.MATCH_PARENT,
                                            ViewGroup.LayoutParams.MATCH_PARENT,
                                        )
                                        setPadding(ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XS))
                                    },
                                )
                            } else {
                                status.text = activity.getString(R.string.surfaces_files_preview_failed)
                            }
                        }
                    }
                } else if (entry.isText) {
                    current.runAction {
                        val text = SurfacesActions.readPreviewText(entry)
                        withContext(Dispatchers.Main) {
                            status.visibility = View.GONE
                            hostBox.removeAllViews()
                            if (text.isNullOrBlank()) {
                                hostBox.addView(
                                    ui.text(
                                        activity.getString(R.string.surfaces_files_preview_empty),
                                        ui.theme.type.footnote,
                                        ui.theme.colors.sublabel,
                                    ).apply {
                                        gravity = Gravity.CENTER
                                        layoutParams = FrameLayout.LayoutParams(
                                            ViewGroup.LayoutParams.MATCH_PARENT,
                                            ViewGroup.LayoutParams.WRAP_CONTENT,
                                            Gravity.CENTER,
                                        )
                                    },
                                )
                            } else {
                                hostBox.background = ui.rounded(ui.theme.colors.surfaceInset, com.openmausbot.android.OmbRadius.CARD)
                                hostBox.addView(
                                    android.widget.ScrollView(activity).apply {
                                        layoutParams = FrameLayout.LayoutParams(
                                            ViewGroup.LayoutParams.MATCH_PARENT,
                                            ViewGroup.LayoutParams.MATCH_PARENT,
                                        )
                                        addView(
                                            ui.text(text, ui.theme.type.mono(11.5f), ui.theme.colors.label, maxLines = 0).apply {
                                                setPadding(ui.dp(OmbSpace.M), ui.dp(OmbSpace.M), ui.dp(OmbSpace.M), ui.dp(OmbSpace.M))
                                            },
                                        )
                                    },
                                )
                            }
                        }
                    }
                } else {
                    hostBox.removeAllViews()
                    hostBox.addView(
                        ui.text(
                            activity.getString(R.string.surfaces_files_preview_unavailable, entry.mime),
                            ui.theme.type.footnote,
                            ui.theme.colors.sublabel,
                            maxLines = 4,
                        ).apply {
                            gravity = Gravity.CENTER
                            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L))
                            layoutParams = FrameLayout.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.WRAP_CONTENT,
                                Gravity.CENTER,
                            )
                        },
                    )
                }

                val open = widgets.primaryButton(activity.getString(R.string.surfaces_files_open)) {
                    current.runAction {
                        val opened = SurfacesActions.openFile(activity, entry)
                        if (!opened) host.toast(activity.getString(R.string.surfaces_files_open_failed))
                    }
                }
                column.addView(open.apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(OmbSpace.L)
                })
                val share = widgets.outlinedButton(activity.getString(R.string.surfaces_files_share)) {
                    current.runAction {
                        val shared = SurfacesActions.shareFile(activity, entry)
                        if (!shared) host.toast(activity.getString(R.string.surfaces_files_share_failed))
                    }
                }
                column.addView(share.apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(OmbSpace.S)
                })
                column.addView(widgets.caption(entry.path))
            }
        }
        current.trackSheet(controller)
    }

    private fun decodeSampled(entry: SurfacesApi.FileEntry): Bitmap? = try {
        val file = File(entry.path)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        val target = 1080
        var sample = 1
        while (bounds.outWidth / sample > target * 2 || bounds.outHeight / sample > target * 2) {
            sample *= 2
        }
        BitmapFactory.decodeFile(
            file.absolutePath,
            BitmapFactory.Options().apply { inSampleSize = sample },
        )
    } catch (_: Throwable) {
        null
    }
}
