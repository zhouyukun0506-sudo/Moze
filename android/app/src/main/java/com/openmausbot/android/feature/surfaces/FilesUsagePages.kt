package com.openmausbot.android.feature.surfaces

import com.openmausbot.android.SurfacesPages
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbScaffold
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.R
import com.openmausbot.android.feature.settings.SettingsRoute
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.state.Resource
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import java.util.Locale

/**
 * Files: the person's workspaces, each bot's own workspace and the artifacts a
 * chat thread left in its task workspace. Every row shows size, date and origin;
 * tapping previews in-app when the file is an image or plain text, and the
 * trailing button shares it through the FileProvider.
 */
class FilesPage : StatefulSurfacePage() {

    override val id: String = SurfacesPages.FILES
    override val title: CharSequence? = null

    private var filter = 0
    private var originFilter = 0
    private var query = ""
    private var dateFilter = 0
    private var sortOrder = 0
    private var activeWorkspace: String? = null
    private var last: Resource<List<SurfacesApi.FileEntry>> = Resource()

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_files_title),
            listOf(
                com.openmausbot.android.OmbScaffoldAction(
                    R.drawable.ic_settings_search,
                    str(host, R.string.surfaces_files_filter_title),
                ) { openFilter(host) },
                com.openmausbot.android.OmbScaffoldAction(
                    R.drawable.ic_add,
                    str(host, R.string.surfaces_files_import),
                ) { openImport(host) },
                menuAction(host),
            ),
        )
        render(host, last)
        val pageScope = startScope()
        pageScope.launch {
            SurfacesState.filesFlow.collect { files ->
                last = files
                render(host, files)
            }
        }
        return shell.root
    }

    private fun refresh(host: OmbPageHost) {
        SurfacesState.refreshFiles(force = true)
        host.toast(str(host, R.string.surfaces_refreshing))
    }

    private fun render(host: OmbPageHost, files: Resource<List<SurfacesApi.FileEntry>>) {
        renderIfChanged(
            host,
            FilesSignature(files, filter, originFilter, query, dateFilter, sortOrder, activeWorkspace),
        ) { buildPage(host, files) }
    }

    private data class FilesSignature(
        val resource: Resource<List<SurfacesApi.FileEntry>>,
        val filter: Int,
        val originFilter: Int,
        val query: String,
        val dateFilter: Int,
        val sortOrder: Int,
        val activeWorkspace: String?,
    )

    private fun buildPage(host: OmbPageHost, resource: Resource<List<SurfacesApi.FileEntry>>): View {
        val ui = host.ui
        val widgets = widgets(host)
        val files = resource.data
        return OmbScaffold.page(ui) {
            when {
                files == null && resource.loading -> {
                    raw(widgets.loadingPage(str(host, R.string.surfaces_loading), 4))
                }
                files == null && resource.error != null -> {
                    raw(widgets.errorState(
                        str(host, R.string.surfaces_error_title),
                        resource.error.orEmpty(),
                        str(host, R.string.surfaces_retry),
                    ) { refresh(host) })
                }
                else -> {
                    raw(widgets.filterChips(
                        listOf(
                            str(host, R.string.surfaces_files_filter_all),
                            str(host, R.string.surfaces_files_filter_workspaces),
                            str(host, R.string.surfaces_files_filter_threads),
                        ),
                        originFilter,
                    ) { index ->
                        originFilter = index
                        activeWorkspace = null
                        update(host)
                    })
                    val originFiles = files.orEmpty().filter { entry ->
                        when (originFilter) {
                            1 -> entry.originKind == "workspace" || entry.originKind == "bot"
                            2 -> entry.originKind == "thread"
                            else -> true
                        }
                    }.filter { entry -> activeWorkspace == null || entry.origin == activeWorkspace }
                    val cutoff = when (dateFilter) {
                        1 -> System.currentTimeMillis() - 7L * 24L * 60L * 60L * 1000L
                        2 -> System.currentTimeMillis() - 30L * 24L * 60L * 60L * 1000L
                        else -> Long.MIN_VALUE
                    }
                    val filtered = originFiles.filter { entry ->
                        val typeMatches = when (filter) {
                            1 -> entry.isImage
                            2 -> entry.isText
                            3 -> !entry.isImage && !entry.isText
                            else -> true
                        }
                        val queryMatches = query.isBlank() ||
                            entry.name.contains(query.trim(), ignoreCase = true) ||
                            entry.origin.contains(query.trim(), ignoreCase = true)
                        typeMatches && queryMatches && entry.modified >= cutoff
                    }.let { matches ->
                        when (sortOrder) {
                            1 -> matches.sortedBy { it.name.lowercase(Locale.ROOT) }
                            2 -> matches.sortedByDescending { it.size }
                            else -> matches.sortedByDescending { it.modified }
                        }
                    }
                    if (resource.error != null) {
                        raw(widgets.inlineError(resource.error.orEmpty(), str(host, R.string.surfaces_retry)) { refresh(host) })
                    }
                    if (files.isNullOrEmpty()) {
                        raw(widgets.emptyState(
                            OmbIllustration.FILES,
                            str(host, R.string.surfaces_files_empty_title),
                            str(host, R.string.surfaces_files_empty_detail),
                            str(host, R.string.surfaces_files_import),
                        ) { openImport(host) })
                    } else {
                        if (activeWorkspace == null && originFilter != 2) {
                            val workspaces = originFiles
                                .filter { it.originKind == "workspace" || it.originKind == "bot" }
                                .groupBy { it.origin }
                                .toList()
                                .sortedBy { it.first.lowercase(Locale.ROOT) }
                            if (workspaces.isNotEmpty()) {
                                section(
                                    str(host, R.string.surfaces_files_group_device),
                                    workspaces.map { (name, entries) -> workspaceRow(host, name, entries.size) },
                                )
                            }
                        } else if (activeWorkspace != null) {
                            section(null, listOf(ui.linkRow(
                                title = str(host, R.string.surfaces_files_workspace_back),
                                leading = ui.iconTile(R.drawable.ic_surface_files, ui.theme.colors.accentText),
                                trailing = ui.chevron(),
                            ) {
                                activeWorkspace = null
                                update(host)
                            }))
                        }
                        if (filtered.isNotEmpty()) {
                            section(
                                activeWorkspace ?: str(host, R.string.surfaces_files_recent),
                                filtered.map { entry -> fileRow(host, entry) },
                            )
                        } else {
                            raw(widgets.emptyState(
                                OmbIllustration.SEARCH,
                                str(host, R.string.surfaces_files_filter_empty_title),
                                str(host, R.string.surfaces_files_filter_empty_detail),
                                str(host, R.string.surfaces_inbox_filter_clear),
                            ) {
                                filter = 0
                                originFilter = 0
                                query = ""
                                dateFilter = 0
                                sortOrder = 0
                                activeWorkspace = null
                                update(host)
                            })
                        }
                    }
                    caption(str(host, R.string.surfaces_files_note))
                }
            }
        }
    }

    private fun update(host: OmbPageHost) {
        invalidateRender()
        render(host, last)
    }

    private fun workspaceRow(host: OmbPageHost, name: String, count: Int): View {
        val ui = host.ui
        return ui.baseRow(
            title = name,
            subtitle = str(host, R.string.surfaces_files_workspace_count, count),
            leading = ui.iconTile(R.drawable.ic_surface_files, ui.theme.colors.sublabel),
            trailing = ui.chevron(),
            onClick = {
                activeWorkspace = name
                update(host)
            },
        )
    }

    private fun fileRow(host: OmbPageHost, entry: SurfacesApi.FileEntry): View {
        val ui = host.ui
        val widgets = widgets(host)
        val icon = when {
            entry.isImage -> R.drawable.ic_photo
            entry.isText -> R.drawable.ic_file_text
            else -> R.drawable.ic_surface_files
        }
        val trailing = widgets.iconButton(
            R.drawable.ic_surface_share,
            str(host, R.string.surfaces_files_share),
            ui.theme.colors.sublabel,
        ) { share(host, entry) }
        return ui.baseRow(
            title = entry.name,
            subtitle = buildString {
                append(SurfacesApi.fileSize(entry.size))
                append(" · ")
                append(SurfacesFormat.dayStamp(entry.modified))
                append(" · ")
                append(entry.origin)
            },
            leading = ui.iconTile(icon, if (entry.isImage) ui.theme.colors.accentText else ui.theme.colors.sublabel),
            trailing = trailing,
            onClick = { FilePreviewSheet(this, entry).show(host) },
        )
    }

    private fun share(host: OmbPageHost, entry: SurfacesApi.FileEntry) {
        val pageScope = scope ?: return
        pageScope.launch {
            val shared = SurfacesActions.shareFile(host.activity, entry)
            if (!shared) host.toast(str(host, R.string.surfaces_files_share_failed))
        }
    }

    private fun openFilter(host: OmbPageHost) {
        FileFilterSheet(
            current = this,
            initial = FileFilterState(filter, originFilter, query, dateFilter, sortOrder),
            onApply = { state ->
                filter = state.type
                originFilter = state.origin
                query = state.query
                dateFilter = state.date
                sortOrder = state.sort
                activeWorkspace = null
                update(host)
            },
        ).show(host)
    }

    private fun openImport(host: OmbPageHost) {
        try {
            (host.activity as? com.openmausbot.android.SurfacesActivity)?.openFilesImport()
                ?: host.toast(str(host, R.string.surfaces_open_failed))
        } catch (_: Throwable) {
            host.toast(str(host, R.string.surfaces_open_failed))
        }
    }
}

/** The values edited together by the file filter sheet. */
data class FileFilterState(
    val type: Int,
    val origin: Int,
    val query: String,
    val date: Int,
    val sort: Int,
)

/** Search, type, source, modified date and sort in one Material 3 sheet. */
class FileFilterSheet(
    private val current: SurfacePage,
    private val initial: FileFilterState,
    private val onApply: (FileFilterState) -> Unit,
) {
    fun show(host: OmbPageHost) {
        val activity = host.activity
        val ui = host.ui
        val widgets = SurfacesWidgets(ui)
        var type = initial.type
        var origin = initial.origin
        var query = initial.query
        var date = initial.date
        var sort = initial.sort
        var controller: com.openmausbot.android.OmbSheetController? = null
        controller = host.openSheet(
            com.openmausbot.android.OmbSheetConfig(
                activity.getString(R.string.surfaces_files_filter_title),
                com.openmausbot.android.OmbSheetDetent.FULL,
            ),
        ) { sheet ->
            com.openmausbot.android.OmbSheet.page(ui) { column ->
                val card = ui.card(0)
                card.addView(widgets.fieldBlock(
                    activity.getString(R.string.surfaces_files_search),
                    widgets.textField(
                        activity.getString(R.string.surfaces_files_search_hint),
                        query,
                        { query = it },
                    ),
                ))
                card.addView(ui.rowDivider())
                card.addView(ui.optionsRow(
                    title = activity.getString(R.string.surfaces_files_filter_title),
                    subtitle = null,
                    options = listOf(
                        activity.getString(R.string.surfaces_files_filter_all),
                        activity.getString(R.string.surfaces_files_filter_images),
                        activity.getString(R.string.surfaces_files_filter_text),
                        activity.getString(R.string.surfaces_files_filter_other),
                    ),
                    selected = type,
                    onSelect = { type = it },
                    forceFull = true,
                ))
                card.addView(ui.rowDivider())
                card.addView(ui.optionsRow(
                    title = activity.getString(R.string.surfaces_files_filter_source),
                    subtitle = null,
                    options = listOf(
                        activity.getString(R.string.surfaces_files_filter_all),
                        activity.getString(R.string.surfaces_files_filter_workspaces),
                        activity.getString(R.string.surfaces_files_filter_threads),
                    ),
                    selected = origin,
                    onSelect = { origin = it },
                    forceFull = true,
                ))
                card.addView(ui.rowDivider())
                card.addView(ui.optionsRow(
                    title = activity.getString(R.string.surfaces_files_filter_date),
                    subtitle = null,
                    options = listOf(
                        activity.getString(R.string.surfaces_files_filter_date_all),
                        activity.getString(R.string.surfaces_files_filter_date_7),
                        activity.getString(R.string.surfaces_files_filter_date_30),
                    ),
                    selected = date,
                    onSelect = { date = it },
                    forceFull = true,
                ))
                card.addView(ui.rowDivider())
                card.addView(ui.optionsRow(
                    title = activity.getString(R.string.surfaces_files_filter_sort),
                    subtitle = null,
                    options = listOf(
                        activity.getString(R.string.surfaces_files_filter_sort_recent),
                        activity.getString(R.string.surfaces_files_filter_sort_name),
                        activity.getString(R.string.surfaces_files_filter_sort_size),
                    ),
                    selected = sort,
                    onSelect = { sort = it },
                    forceFull = true,
                ))
                column.addView(card)
                val buttons = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    setPadding(0, ui.dp(OmbSpace.L), 0, 0)
                }
                buttons.addView(
                    widgets.primaryButton(activity.getString(R.string.surfaces_files_filter_apply)) {
                        sheet.close()
                        onApply(FileFilterState(type, origin, query.trim(), date, sort))
                    },
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                        marginEnd = ui.dp(OmbSpace.S)
                    },
                )
                buttons.addView(
                    widgets.outlinedButton(activity.getString(R.string.surfaces_files_filter_clear)) {
                        sheet.close()
                        onApply(FileFilterState(0, 0, "", 0, 0))
                    },
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                        marginStart = ui.dp(OmbSpace.S)
                    },
                )
                column.addView(buttons)
            }
        }
        current.trackSheet(controller)
    }
}

/**
 * Usage / Spending: today, 7 days and 30 days of turns, tokens and cost, the
 * per-bot breakdown and the monthly budget entry. Totals come from
 * `/api/usage?groupBy=bot`; the budget read/write uses the same
 * `budgets` section the web Settings -> Spending page edits.
 */
class UsagePage : StatefulSurfacePage() {

    override val id: String = SurfacesPages.USAGE
    override val title: CharSequence? = null

    private var rangeIndex = 1
    private var today: Resource<SurfacesApi.UsageData> = Resource()
    private var week: Resource<SurfacesApi.UsageData> = Resource()
    private var month: Resource<SurfacesApi.UsageData> = Resource()
    private var budgetConfig: SurfacesApi.BudgetConfig? = null
    private var budgetLoaded = false

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_usage_title),
            standardActions(host) { refresh(host) },
        )
        render(host)
        val pageScope = startScope()
        pageScope.launch {
            SurfacesState.usageFlow(UsageRange.TODAY).collect { data ->
                today = data
                if (rangeIndex == 0) render(host)
            }
        }
        pageScope.launch {
            SurfacesState.usageFlow(UsageRange.WEEK).collect { data ->
                week = data
                if (rangeIndex == 1) render(host)
            }
        }
        pageScope.launch {
            SurfacesState.usageFlow(UsageRange.MONTH).collect { data ->
                month = data
                if (rangeIndex == 2) render(host)
            }
        }
        pageScope.launch {
            budgetConfig = SurfacesActions.readBudgetConfig(host.activity)
            budgetLoaded = true
            render(host)
        }
        return shell.root
    }

    private fun refresh(host: OmbPageHost) {
        SurfacesState.refreshUsage(UsageRange.TODAY, force = true)
        SurfacesState.refreshUsage(UsageRange.WEEK, force = true)
        SurfacesState.refreshUsage(UsageRange.MONTH, force = true)
        host.toast(str(host, R.string.surfaces_refreshing))
    }

    private fun current(): Resource<SurfacesApi.UsageData> = when (rangeIndex) {
        0 -> today
        2 -> month
        else -> week
    }

    private fun currentRange(): UsageRange = when (rangeIndex) {
        0 -> UsageRange.TODAY
        2 -> UsageRange.MONTH
        else -> UsageRange.WEEK
    }

    private fun render(host: OmbPageHost) {
        renderIfChanged(host, UsageSignature(current(), rangeIndex, budgetLoaded, budgetConfig)) {
            buildPage(host)
        }
    }

    private data class UsageSignature(
        val resource: Resource<SurfacesApi.UsageData>,
        val rangeIndex: Int,
        val budgetLoaded: Boolean,
        val budgetConfig: SurfacesApi.BudgetConfig?,
    )

    private fun buildPage(host: OmbPageHost): View {
        val ui = host.ui
        val widgets = widgets(host)
        val resource = current()
        val data = resource.data

        if (data == null && resource.loading) {
            return widgets.loadingPage(str(host, R.string.surfaces_loading), 4)
        }
        if (data == null && resource.error != null) {
            return widgets.errorState(
                str(host, R.string.surfaces_error_title),
                resource.error.orEmpty(),
                str(host, R.string.surfaces_retry),
            ) { refresh(host) }
        }
        if (data == null) return widgets.loadingPage(str(host, R.string.surfaces_loading), 3)

        return OmbScaffold.page(ui) {
            card(gapTopDp = 0) { card ->
                card.addView(
                    widgets.filterChips(
                        listOf(
                            str(host, R.string.surfaces_usage_today),
                            str(host, R.string.surfaces_usage_week),
                            str(host, R.string.surfaces_usage_month),
                        ),
                        rangeIndex,
                    ) { index ->
                        rangeIndex = index
                        invalidateRender()
                        SurfacesState.refreshUsage(currentRange())
                        render(host)
                    },
                )
                card.addView(
                    widgets.infoRow(
                        str(host, R.string.surfaces_usage_range_total),
                        str(
                            host,
                            R.string.surfaces_usage_range_value,
                            host.activity.resources.getQuantityString(R.plurals.surfaces_usage_turns, data.turns, data.turns),
                            SurfacesApi.tokenCount(data.totalTokens),
                        ),
                    ),
                )
                card.addView(ui.rowDivider())
                card.addView(widgets.infoRow(str(host, R.string.surfaces_usage_input), SurfacesApi.tokenCount(data.input)))
                card.addView(ui.rowDivider())
                card.addView(widgets.infoRow(str(host, R.string.surfaces_usage_output), SurfacesApi.tokenCount(data.output)))
                card.addView(ui.rowDivider())
                card.addView(widgets.infoRow(str(host, R.string.surfaces_usage_cached), SurfacesApi.tokenCount(data.cachedInput)))
                card.addView(ui.rowDivider())
                card.addView(
                    widgets.infoRow(
                        str(host, R.string.surfaces_usage_cost),
                        costLabel(host, data.costUsd, data.estimatedUsd, data.unpriced, data.currency),
                        if (data.costUsd != null) ui.theme.colors.label else ui.theme.colors.sublabel,
                    ),
                )
                if (data.unpriced > 0) {
                    card.addView(ui.rowDivider())
                    card.addView(widgets.infoRow(str(host, R.string.surfaces_usage_unpriced), data.unpriced.toString()))
                }
            }

            if (resource.error != null) {
                raw(widgets.inlineError(resource.error.orEmpty(), str(host, R.string.surfaces_retry)) { refresh(host) })
            }

            if (data.groups.isEmpty()) {
                raw(
                    widgets.emptyState(
                        OmbIllustration.DATA,
                        str(host, R.string.surfaces_usage_empty_title),
                        str(host, R.string.surfaces_usage_empty_detail),
                    ),
                )
            } else {
                section(str(host, R.string.surfaces_usage_by_bot), data.groups.map { group -> groupRow(host, group, data) })
            }

            raw(budgetRows(host, data))
            section(
                str(host, R.string.surfaces_usage_details_title),
                listOf(
                    ui.navigationRow(
                        icon = R.drawable.ic_settings_spending,
                        title = str(host, R.string.surfaces_usage_details_title),
                        subtitle = str(host, R.string.surfaces_usage_details_subtitle),
                        onClick = {
                            android.util.Log.i("OMBUsageDetails", "row tapped -> usage-traces")
                            SettingsRoute.open(host.activity, "usage-traces")
                        },
                    ),
                ),
            )
            caption(str(host, R.string.surfaces_usage_note))
            spacer(OmbSpace.L)
        }
    }

    private fun groupRow(
        host: OmbPageHost,
        group: SurfacesApi.UsageGroup,
        data: SurfacesApi.UsageData,
    ): View {
        val ui = host.ui
        val widgets = widgets(host)
        val maxTokens = data.groups.maxOfOrNull { it.barTokens } ?: 0L
        val column = LinearLayout(host.activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
        }
        val head = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        head.addView(
            ui.text(group.label, ui.theme.type.subheadline, ui.theme.colors.label).apply {
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            },
        )
        val cost = when {
            group.costUsd != null -> SurfacesApi.money(group.costUsd, data.currency)
            group.estimatedUsd != null -> str(
                host,
                R.string.surfaces_usage_estimated,
                String.format(Locale.US, "%.2f", group.estimatedUsd),
            )
            group.unpriced > 0 -> str(host, R.string.surfaces_usage_not_priced)
            else -> ""
        }
        if (cost.isNotBlank()) {
            head.addView(ui.text(cost, ui.theme.type.footnote, ui.theme.colors.sublabel))
        }
        column.addView(head)
        column.addView(
            ui.text(
                host.activity.getString(
                    R.string.surfaces_usage_group_line,
                    host.activity.resources.getQuantityString(R.plurals.surfaces_usage_turns, group.turns, group.turns),
                    SurfacesApi.tokenCount(group.totalTokens),
                ),
                ui.theme.type.footnote,
                ui.theme.colors.sublabel,
            ).apply { setPadding(0, ui.dp(3), 0, 0) },
        )
        if (maxTokens > 0 && group.barTokens > 0) {
            column.addView(widgets.progressBar(group.barTokens.toFloat() / maxTokens.toFloat()))
        }
        return column
    }

    private fun budgetRows(host: OmbPageHost, data: SurfacesApi.UsageData): View {
        val ui = host.ui
        val widgets = widgets(host)
        val card = ui.card()
        val budget = data.budget
        val config = budgetConfig
        card.addView(
            widgets.infoRow(
                str(host, R.string.surfaces_usage_budget_title),
                when {
                    budget != null -> SurfacesApi.money(budget.monthlyUsd, data.currency)
                    config?.configured == true -> SurfacesApi.money(config.monthlyUsd, data.currency)
                    else -> str(host, R.string.surfaces_usage_budget_none)
                },
            ),
        )
        if (budget != null) {
            card.addView(ui.rowDivider())
            card.addView(
                widgets.infoRow(
                    str(host, R.string.surfaces_usage_budget_spent),
                    host.activity.getString(
                        R.string.surfaces_usage_budget_spent_value,
                        SurfacesApi.money(budget.spentUsd, data.currency),
                        budget.percent,
                    ),
                    if (budget.exceeded) ui.theme.colors.danger else ui.theme.colors.label,
                ),
            )
            card.addView(
                LinearLayout(host.activity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(ui.dp(OmbSpace.L), 0, ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                    addView(widgets.progressBar(budget.percent / 100f))
                },
            )
        }
        card.addView(ui.rowDivider())
        card.addView(
            ui.linkRow(
                title = str(host, R.string.surfaces_usage_budget_set),
                subtitle = str(host, R.string.surfaces_usage_budget_set_hint),
                leading = ui.iconTile(R.drawable.ic_settings_spending, ui.theme.colors.accentText),
                trailing = null,
            ) {
                BudgetSheet(this, onSaved = { refreshBudget(host) }).show(host, config ?: SurfacesApi.BudgetConfig(null, null))
            },
        )
        if (budget == null && config?.configured == true) {
            card.addView(
                ui.text(
                    str(host, R.string.surfaces_usage_budget_not_enforced),
                    ui.theme.type.caption,
                    ui.theme.colors.faint,
                    maxLines = 3,
                ).apply {
                    setPadding(ui.dp(OmbSpace.L), 0, ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
                },
            )
        }
        return card
    }

    private fun refreshBudget(host: OmbPageHost) {
        val pageScope = scope ?: return
        pageScope.launch {
            budgetConfig = SurfacesActions.readBudgetConfig(host.activity)
            SurfacesState.refreshUsage(UsageRange.WEEK, force = true)
            SurfacesState.refreshUsage(UsageRange.TODAY, force = true)
            SurfacesState.refreshUsage(UsageRange.MONTH, force = true)
            invalidateRender()
            render(host)
        }
    }

    private fun costLabel(
        host: OmbPageHost,
        cost: Double?,
        estimated: Double?,
        unpriced: Int,
        currency: String,
    ): String = when {
        cost != null -> SurfacesApi.money(cost, currency)
        estimated != null -> str(
            host,
            R.string.surfaces_usage_estimated,
            String.format(Locale.US, "%.2f", estimated),
        )
        unpriced > 0 -> str(host, R.string.surfaces_usage_not_priced)
        else -> "—"
    }
}
