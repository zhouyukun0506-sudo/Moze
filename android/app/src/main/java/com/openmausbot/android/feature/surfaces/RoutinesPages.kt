package com.openmausbot.android.feature.surfaces

import com.openmausbot.android.SurfacesPages
import android.content.Context
import android.net.Uri
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import com.google.android.material.textfield.TextInputLayout
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbScaffold
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.R
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.dispatchBack
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.Resource
import com.openmausbot.android.core.state.models.BotSummary
import com.openmausbot.android.feature.chat.ChatApi
import com.openmausbot.android.feature.chat.ChatFiles
import com.openmausbot.android.feature.chat.NativeChatEntry
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Routines: the web app's Automations, on a phone.
 *
 * Each row carries the two quick controls the screen needs — an enable switch
 * and a "run now" button — plus the last run's status. Tapping the row opens
 * the native editor ([RoutineEditorPage]), which also serves as the detail page
 * (prompt, trigger, target, duration, run history, pause/resume, delete).
 */
class RoutinesPage : StatefulSurfacePage() {

    override val id: String = SurfacesPages.ROUTINES
    override val title: CharSequence? = null

    private var last: Resource<SurfacesApi.RoutinesData> = Resource()
    private var selectedFilter = 0

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_routines_title),
            listOf(
                com.openmausbot.android.OmbScaffoldAction(
                    R.drawable.ic_add,
                    str(host, R.string.surfaces_routines_new),
                ) { openEditor(host, null) },
                menuAction(host),
            ),
        )
        render(host, last)
        val pageScope = startScope()
        pageScope.launch {
            SurfacesState.routinesFlow.collect { data ->
                last = data
                render(host, data)
            }
        }
        return shell.root
    }

    private fun refresh(host: OmbPageHost) {
        SurfacesState.refreshEverything(force = true)
        host.toast(str(host, R.string.surfaces_refreshing))
    }

    private fun render(host: OmbPageHost, data: Resource<SurfacesApi.RoutinesData>) {
        renderIfChanged(host, data) { buildPage(host, data) }
    }

    private fun buildPage(host: OmbPageHost, resource: Resource<SurfacesApi.RoutinesData>): View {
        val ui = host.ui
        val widgets = widgets(host)
        val data = resource.data
        return OmbScaffold.page(ui) {
            if (data != null) {
                raw(widgets.filterChips(
                    listOf(
                        str(host, R.string.surfaces_inbox_filter_all),
                        str(host, R.string.surfaces_routines_filter_enabled),
                        str(host, R.string.surfaces_routines_paused),
                    ),
                    selectedFilter,
                ) { index ->
                    selectedFilter = index
                    resetScroll()
                    invalidateRender()
                    render(host, last)
                })
            }
            when {
                data == null && resource.loading -> {
                    raw(widgets.loadingPage(str(host, R.string.surfaces_loading), 3))
                }
                data == null && resource.error != null -> {
                    raw(
                        widgets.errorState(
                            str(host, R.string.surfaces_error_title),
                            resource.error.orEmpty(),
                            str(host, R.string.surfaces_retry),
                        ) { refresh(host) },
                    )
                }
                data == null || data.routines.isEmpty() -> {
                    raw(
                        widgets.emptyState(
                            OmbIllustration.DATA,
                            str(host, R.string.surfaces_routines_empty_title),
                            str(host, R.string.surfaces_routines_empty_detail),
                            str(host, R.string.surfaces_routines_create),
                        ) { openEditor(host, null) },
                    )
                }
                else -> {
                    if (resource.error != null) {
                        raw(widgets.inlineError(resource.error.orEmpty(), str(host, R.string.surfaces_retry)) { refresh(host) })
                    }
                    val filtered = data.routines.filter {
                        when (selectedFilter) {
                            1 -> it.enabled
                            2 -> !it.enabled
                            else -> true
                        }
                    }
                    if (filtered.isEmpty()) {
                        raw(widgets.emptyState(
                            OmbIllustration.SEARCH,
                            str(host, R.string.surfaces_routines_filter_empty),
                            str(host, R.string.surfaces_routines_filter_empty_hint),
                        ))
                    } else {
                        section(
                            str(host, R.string.surfaces_routines_next_run),
                            filtered.map { routine -> routineRow(host, routine, data.latestRun(routine.id)) },
                        )
                    }
                    raw(com.openmausbot.android.OmbM3Components.button(
                        host.activity,
                        host.theme,
                        str(host, R.string.surfaces_routines_create),
                        heightDp = 52,
                        onClick = { openEditor(host, null) },
                    ).apply {
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ui.dp(52),
                        ).apply {
                            topMargin = ui.dp(OmbSpace.L)
                        }
                    })
                }
            }
        }
    }

    private fun routineRow(
        host: OmbPageHost,
        routine: SurfacesApi.Routine,
        latestRun: SurfacesApi.RoutineRun?,
    ): View {
        val ui = host.ui
        val widgets = widgets(host)
        val subtitle = buildString {
            append(SurfacesFormat.scheduleLabel(host.activity, routine))
            val bot = routine.botName
            if (!bot.isNullOrBlank()) append(" · ").append(bot)
        }
        val toggle = widgets.toggle(routine.enabled) { checked -> setEnabled(host, routine, checked) }
        val leadingTint = when {
            routine.needsYou -> ui.theme.colors.danger
            !routine.enabled -> ui.theme.colors.faint
            else -> ui.theme.colors.sublabel
        }
        return ui.baseRow(
            title = routine.name,
            subtitle = subtitle,
            leading = ui.iconTile(R.drawable.ic_surface_routines, leadingTint),
            trailing = toggle,
            onClick = { openEditor(host, routine.id) },
        )
    }

    private fun openEditor(host: OmbPageHost, routineId: String?) {
        host.navigator.push(SurfacesPages.routineEditor(routineId), host)
    }

    private fun runNow(host: OmbPageHost, routine: SurfacesApi.Routine) {
        val pageScope = scope ?: return
        pageScope.launch {
            val result = SurfacesActions.runRoutine(host.activity, routine.id)
            host.toast(
                str(
                    host,
                    if (result.ok) R.string.surfaces_routines_started else R.string.surfaces_action_failed,
                ),
            )
            if (result.ok) SurfacesState.refreshRoutines(force = true)
        }
    }

    private fun setEnabled(host: OmbPageHost, routine: SurfacesApi.Routine, enabled: Boolean) {
        val pageScope = scope ?: return
        pageScope.launch {
            val result = SurfacesActions.setRoutineEnabled(host.activity, routine.id, enabled)
            host.toast(
                str(
                    host,
                    when {
                        !result.ok -> R.string.surfaces_action_failed
                        enabled -> R.string.surfaces_routines_enabled
                        else -> R.string.surfaces_routines_paused
                    },
                ),
            )
            SurfacesState.refreshRoutines(force = true)
        }
    }
}

/**
 * The native routine editor, also the routine detail page.
 *
 * The editor owns the draft while its trigger and advanced child pages are open.
 * Fields mirror the body the web editor sends to `POST/PATCH /api/routines`:
 * name, prompt, target, bot, runOn, enabled, schedule, duration and attachments.
 */
internal data class RoutineAttachment(
    val id: String,
    val kind: String,
    val name: String,
    val path: String,
    val size: Long,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("kind", kind)
        .put("name", name)
        .put("path", path)
        .put("size", size)
}

internal data class RoutineAttachmentSnapshot(
    val attachments: List<RoutineAttachment>,
    val pending: Int,
    val error: String?,
)

class RoutineEditorPage(private val routineId: String?) : SurfacePage() {

    override val id: String = if (routineId.isNullOrBlank()) "routine:new" else "routine:$routineId"
    override val title: CharSequence? = null

    private var loaded = false
    private var loadError: String? = null
    private var advancedSchedule = false
    private var waitingForData = true

    internal var name = ""
    internal var prompt = ""
    internal var botIndex = 0
    internal var target = 0
    internal var roomIndex = 0
    internal var trigger = 0
    internal var timeText = "09:00"
    internal val weekdays = LinkedHashSet(SurfaceTime.defaultWeekdays())
    internal var intervalText = "30"
    internal var onceDay = ""
    internal var onceClock = ""
    internal var cronText = "0 9 * * *"
    internal var cronTimeZone = java.util.TimeZone.getDefault().id
    internal var limitEngine = "opencode"
    internal var limitRepeat = 0
    internal var durationText = "30"
    internal var timeoutText = ""
    internal var enabled = true
    internal var runOn = "maus"
    internal var runOnStartup = false
    internal var allowOverlap = false
    internal var sameConversation = false
    internal var continuity = false
    internal var attachments = JSONArray()
    private var saveError: String? = null
    private var saving = false
    private var editMode = false
    private var loadedRoutineName = ""

    private var observeJob: Job? = null
    private var pendingUploads = 0
    private var attachmentError: String? = null
    private var attachmentEpoch = 0
    private val attachmentListeners = LinkedHashSet<(RoutineAttachmentSnapshot) -> Unit>()

    /**
     * The two summary subtitles a subpage can change (trigger / advanced).
     *
     * The stack keeps this page's view attached while a subpage is pushed, so
     * returning must refresh these two rows in place instead of rebuilding the
     * whole form (which would drop scroll position and field focus).
     */
    private var triggerSummaryView: TextView? = null
    private var advancedSummaryView: TextView? = null

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(
                host,
                if (routineId.isNullOrBlank()) R.string.surfaces_routines_new else R.string.surfaces_routines_edit,
            ),
            listOf(menuAction(host)),
        )
        render(host)
        observeOnce(host)
        return shell.root
    }

    /** Collects both stores until the routine (or the default draft) is ready. */
    private fun observeOnce(host: OmbPageHost) {
        val pageScope = startScope()
        observeJob?.cancel()
        observeJob = pageScope.launch {
            combine(
                AppState.botsFlow,
                SurfacesState.roomsFlow,
                SurfacesState.routinesFlow,
            ) { bots, rooms, routines -> Triple(bots, rooms, routines) }
                .collect { (bots, rooms, routines) ->
                    if (loaded) return@collect
                    val editing = !routineId.isNullOrBlank()
                    val botsReady = bots.data != null || bots.error != null
                    val routinesReady = routines.data != null || routines.error != null
                    if (!botsReady || (editing && !routinesReady)) {
                        waitingForData = true
                        loadError = bots.error ?: routines.error
                        render(host)
                        return@collect
                    }
                    if (editing) {
                        val routine = routines.data?.routine(routineId)
                        if (routine == null) {
                            if (routines.loading) {
                                waitingForData = true
                                render(host)
                            } else {
                                loadError = routines.error
                                    ?: str(host, R.string.surfaces_routines_missing)
                                waitingForData = false
                                render(host)
                            }
                            return@collect
                        }
                        applyRoutine(host, routine, bots.data?.bots.orEmpty(), rooms.data.orEmpty())
                    } else {
                        applyDefaults(bots.data?.bots.orEmpty(), rooms.data.orEmpty())
                    }
                    loaded = true
                    waitingForData = false
                    render(host)
                }
        }
    }

    private fun applyDefaults(bots: List<BotSummary>, rooms: List<SurfacesApi.Room>) {
        botIndex = if (bots.isEmpty()) -1 else 0
        roomIndex = if (rooms.isEmpty()) -1 else 0
        name = ""
        prompt = ""
        target = 0
        trigger = 0
        timeText = "09:00"
        weekdays.clear()
        weekdays.addAll(SurfaceTime.defaultWeekdays())
        intervalText = "30"
        onceDay = SurfaceTime.todayText()
        onceClock = SurfaceTime.nextHourClock()
        cronText = "0 9 * * *"
        cronTimeZone = java.util.TimeZone.getDefault().id
        limitEngine = "opencode"
        limitRepeat = 0
        durationText = "30"
        timeoutText = ""
        enabled = true
        runOn = "maus"
        runOnStartup = false
        allowOverlap = false
        sameConversation = false
        continuity = false
        attachments = JSONArray()
        advancedSchedule = false
    }

    private fun applyRoutine(
        host: OmbPageHost,
        routine: SurfacesApi.Routine,
        bots: List<BotSummary>,
        rooms: List<SurfacesApi.Room>,
    ) {
        editMode = true
        loadedRoutineName = routine.name
        name = routine.name
        prompt = routine.prompt
        target = if (routine.target == "room-goal") 1 else 0
        enabled = routine.enabled
        runOn = routine.runOn
        runOnStartup = routine.runOnStartup
        allowOverlap = routine.overlap == "queue"
        sameConversation = routine.sameConversation
        continuity = routine.continuity
        attachments = JSONArray(routine.attachments.toString())
        durationText = routine.durationMinutes.toString()
        timeoutText = routine.timeoutMinutes?.toString().orEmpty()
        cronText = routine.cronExpression ?: "0 9 * * *"
        cronTimeZone = routine.cronTimeZone
        limitEngine = routine.limitEngine ?: "opencode"
        limitRepeat = if (routine.limitRepeat == "every_reset") 1 else 0
        timeText = routine.scheduleTime ?: "09:00"
        intervalText = if (routine.everyMinutes > 0) routine.everyMinutes.toString() else "30"
        botIndex = bots.indexOfFirst { it.id == routine.botId }.coerceAtLeast(0)
        roomIndex = rooms.indexOfFirst { it.id == routine.groupId }.coerceAtLeast(0)
        when (routine.scheduleType) {
            "daily" -> {
                trigger = 0
                weekdays.clear()
                weekdays.addAll(
                    if (routine.weekdays.isEmpty() || routine.weekdays.size >= 7) {
                        SurfaceTime.defaultWeekdays()
                    } else {
                        routine.weekdays.toSet()
                    },
                )
            }
            "weekly" -> {
                trigger = 1
                weekdays.clear()
                weekdays.addAll(routine.weekdays.ifEmpty { SurfaceTime.defaultWeekdays() })
            }
            "interval" -> trigger = 2
            "once" -> {
                trigger = 3
                onceDay = SurfaceTime.dayText(routine.scheduleAt)
                onceClock = SurfaceTime.clockText(routine.scheduleAt)
            }
            "cron" -> {
                trigger = 4
                advancedSchedule = false
            }
            "limit_reset" -> {
                trigger = 5
                advancedSchedule = false
            }
            else -> {
                trigger = 0
                advancedSchedule = true
                weekdays.clear()
                weekdays.addAll(SurfaceTime.defaultWeekdays())
            }
        }
        if (routine.scheduleAt > 0 && routine.scheduleType == "once") {
            onceDay = SurfaceTime.dayText(routine.scheduleAt)
            onceClock = SurfaceTime.clockText(routine.scheduleAt)
        }
    }

    // ------------------------------------------------------------------ render

    private fun render(host: OmbPageHost) {
        val shell = scaffold ?: return
        if (loaded) {
            if (editMode && loadedRoutineName.isNotBlank()) shell.setTitle(loadedRoutineName)
            shell.show(buildForm(host))
            return
        }
        if (loadError != null && !waitingForData) {
            shell.show(
                widgets(host).errorState(
                    str(host, R.string.surfaces_error_title),
                    loadError.orEmpty(),
                    str(host, R.string.surfaces_retry),
                ) {
                    loaded = false
                    loadError = null
                    waitingForData = true
                    observeOnce(host)
                },
            )
            return
        }
        shell.show(widgets(host).loadingPage(str(host, R.string.surfaces_loading), 3))
    }

    private fun rerender(host: OmbPageHost) {
        render(host)
    }

    /**
     * The subtitle `TextView` of a `baseRow` (title column → second child).
     * Rows keep the shared component; this only finds the view to update.
     */
    private fun rowSubtitle(row: View): TextView? {
        val rowLayout = row as? ViewGroup ?: return null
        for (index in 0 until rowLayout.childCount) {
            val column = rowLayout.getChildAt(index)
            if (column is LinearLayout && column.orientation == LinearLayout.VERTICAL) {
                return column.getChildAt(1) as? TextView
            }
        }
        return null
    }

    /**
     * Returning from the trigger / advanced subpage keeps this page's view, so
     * the two summaries a subpage can change are refreshed in place.
     */
    override fun onShown(host: OmbPageHost) {
        if (!loaded) return
        triggerSummaryView?.text = triggerSummary(host)
        advancedSummaryView?.text = advancedSummary(host)
    }

    private fun buildForm(host: OmbPageHost): View {
        val ui = host.ui
        val widgets = widgets(host)
        val bots = AppState.botsFlow.value.data?.bots.orEmpty()
        val rooms = SurfacesState.roomsFlow.value.data.orEmpty()
        val runs = routineId?.let { id -> SurfacesState.routinesFlow.value.data?.runsFor(id).orEmpty() }
            .orEmpty()
            .take(5)

        val runsOnRows = buildList<View> {
            if (bots.isEmpty()) {
                add(
                    ui.baseRow(
                        title = str(host, R.string.surfaces_routines_form_no_bots),
                        subtitle = str(host, R.string.surfaces_routines_form_no_bots_hint),
                        onClick = null,
                    ),
                )
            } else {
                val selectedBot = bots.getOrElse(botIndex.coerceIn(0, bots.lastIndex)) { bots.first() }
                add(
                    pickerRow(
                        host = host,
                        title = str(host, R.string.surfaces_routines_form_bot),
                        subtitle = str(host, R.string.surfaces_routines_form_bot_hint),
                        leading = ui.identityTile(selectedBot.initials, selectedBot.colorName),
                        options = bots.map { it.name },
                        selected = botIndex.coerceIn(0, bots.lastIndex),
                        onSelect = { index -> botIndex = index },
                    ),
                )
            }
            add(
                ui.optionsRow(
                    title = str(host, R.string.surfaces_routines_form_target),
                    subtitle = str(host, R.string.surfaces_routines_form_target_hint),
                    options = listOf(
                        str(host, R.string.surfaces_routines_form_target_bot),
                        str(host, R.string.surfaces_routines_form_target_room),
                    ),
                    selected = target,
                    onSelect = { index ->
                        target = index
                        rerender(host)
                    },
                ),
            )
            if (target == 1) {
                if (rooms.isEmpty()) {
                    add(
                        ui.baseRow(
                            title = str(host, R.string.surfaces_routines_form_no_rooms),
                            subtitle = str(host, R.string.surfaces_routines_form_no_rooms_hint),
                            onClick = null,
                        ),
                    )
                } else {
                    add(
                        pickerRow(
                            host = host,
                            title = str(host, R.string.surfaces_routines_form_room),
                            options = rooms.map { it.name },
                            selected = roomIndex.coerceIn(0, rooms.lastIndex),
                            onSelect = { index -> roomIndex = index },
                        ),
                    )
                }
            }
        }

        val triggerRows = listOf(
            ui.baseRow(
                title = str(host, R.string.surfaces_routines_form_trigger),
                subtitle = triggerSummary(host),
                leading = ui.iconTile(triggerIcon(), ui.theme.colors.accentText),
                trailing = ui.chevron(),
                onClick = { host.navigator.push(RoutineTriggerPage(this@RoutineEditorPage), host) },
            ).also { triggerSummaryView = rowSubtitle(it) },
        )
        val advancedRows = listOf(
            ui.baseRow(
                title = str(host, R.string.surfaces_routines_advanced_link),
                subtitle = advancedSummary(host),
                leading = ui.iconTile(R.drawable.ic_settings_advanced, ui.theme.colors.accentText),
                trailing = ui.chevron(),
                onClick = { host.navigator.push(RoutineAdvancedPage(this@RoutineEditorPage), host) },
            ).also { advancedSummaryView = rowSubtitle(it) },
        )

        return OmbScaffold.page(ui) {
            if (saveError != null) {
                raw(widgets.errorNote(saveError.orEmpty()))
            }
            if (advancedSchedule) {
                raw(widgets.errorNote(str(host, R.string.surfaces_routines_advanced_warning)))
            }
            card(gapTopDp = 0) { card ->
                card.addView(
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_form_name),
                        widgets.textField(
                            str(host, R.string.surfaces_routines_form_name_hint),
                            name,
                            { value -> name = value },
                            maxLength = 120,
                        ),
                    ),
                )
                card.addView(ui.rowDivider())
                card.addView(
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_form_prompt),
                        widgets.textField(
                            str(host, R.string.surfaces_routines_form_prompt_hint),
                            prompt,
                            { value -> prompt = value },
                            singleLine = false,
                            lines = 5,
                        ),
                        str(host, R.string.surfaces_routines_form_prompt_note),
                    ),
                )
            }
            section(str(host, R.string.surfaces_routines_form_runs_on), runsOnRows)
            section(str(host, R.string.surfaces_routines_form_trigger_section), triggerRows)
            section(str(host, R.string.surfaces_routines_advanced_link), advancedRows)
            if (editMode && routineId != null) {
                section(null, buildList {
                    add(ui.linkRow(
                        title = str(host, R.string.surfaces_routines_history),
                        leading = ui.iconTile(R.drawable.ic_surface_run, ui.theme.colors.accentText),
                        trailing = ui.chevron(),
                    ) { host.navigator.push(SurfacesPages.routineHistory(routineId), host) })
                    add(ui.linkRow(
                        title = str(host, R.string.surfaces_routines_run_now),
                        leading = ui.iconTile(R.drawable.ic_surface_run, ui.theme.colors.accentText),
                        trailing = null,
                    ) { runExisting(host, routineId) })
                })
            }
            raw(buttonRow(host))
            if (editMode && routineId != null) {
                section(null, listOf(
                    ui.linkRow(
                        title = str(host, R.string.surfaces_routines_delete),
                        subtitle = str(host, R.string.surfaces_routines_delete_hint),
                        leading = ui.iconTile(R.drawable.ic_thread_delete, ui.theme.colors.danger),
                        trailing = null,
                    ) {
                        ConfirmSheet(
                            str(host, R.string.surfaces_routines_delete),
                            str(host, R.string.surfaces_routines_delete_confirm, loadedRoutineName),
                            str(host, R.string.surfaces_delete),
                        ) { delete(host) }.show(host)
                    },
                ))
            }
            if (runs.isNotEmpty()) {
                section(
                    str(host, R.string.surfaces_routines_form_history),
                    runs.map { run -> runRow(host, run) },
                )
            }
            caption(str(host, R.string.surfaces_routines_editor_note))
            spacer(OmbSpace.L)
        }
    }

    private fun runRow(host: OmbPageHost, run: SurfacesApi.RoutineRun): View {
        val ui = host.ui
        val status = SurfacesFormat.runStatusLabel(host.activity, run.status)
        val whenText = SurfacesApi.relativeTime(host.activity, run.stamp)
        val detail = run.error ?: run.attention
        return ui.baseRow(
            title = status,
            subtitle = buildString {
                if (whenText.isNotBlank()) append(whenText)
                if (!detail.isNullOrBlank()) {
                    if (isNotEmpty()) append(" · ")
                    append(detail.take(160))
                }
            },
            leading = ui.statusDot(
                when {
                    run.needsYou -> com.openmausbot.android.Tone.DANGER
                    run.status == "completed" -> com.openmausbot.android.Tone.SUCCESS
                    run.status == "running" || run.status == "queued" -> com.openmausbot.android.Tone.ACCENT
                    else -> com.openmausbot.android.Tone.NEUTRAL
                },
                8,
            ),
            trailing = ui.chevron(),
            onClick = { host.navigator.push(SurfacesPages.routineRun(run.routineId, run.id), host) },
        )
    }

    private fun buttonRow(host: OmbPageHost): View {
        val widgets = widgets(host)
        val save = widgets.primaryButton(
            str(host, if (saving) R.string.surfaces_saving else R.string.surfaces_save),
        ) { save(host) }.apply {
            isEnabled = !saving
            alpha = if (saving) 0.6f else 1f
        }
        val cancel = widgets.outlinedButton(str(host, R.string.surfaces_cancel)) { back(host) }
        return LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(host.ui.dp(OmbSpace.GUTTER), host.ui.dp(OmbSpace.L), host.ui.dp(OmbSpace.GUTTER), 0)
            addView(save, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(cancel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = host.ui.dp(OmbSpace.S)
            })
        }
    }

    // ------------------------------------------------------------ shared draft

    internal fun triggerSummary(host: OmbPageHost): String = when (trigger) {
        0 -> str(host, R.string.surfaces_routines_daily_at, timeText)
        1 -> str(
            host,
            R.string.surfaces_routines_weekly_at,
            timeText,
            weekdays.sorted().joinToString(", "),
        )
        2 -> str(host, R.string.surfaces_routines_every, intervalText.toIntOrNull() ?: 0)
        3 -> str(host, R.string.surfaces_routines_once_at, "$onceDay $onceClock".trim())
        4 -> "$cronText · $cronTimeZone"
        else -> "${str(host, R.string.surfaces_routines_limit_reset)} · $limitEngine"
    }

    internal fun advancedSummary(host: OmbPageHost): String {
        val parts = ArrayList<String>()
        parts += if (enabled) {
            str(host, R.string.surfaces_routines_filter_enabled)
        } else {
            str(host, R.string.surfaces_routines_paused)
        }
        if (runOnStartup) parts += str(host, R.string.surfaces_routines_advanced_run_startup)
        if (allowOverlap) parts += str(host, R.string.surfaces_routines_advanced_allow_overlap)
        val count = parsedAttachments().size
        if (count > 0) parts += str(host, R.string.surfaces_routines_advanced_attachments_count, count)
        return parts.joinToString(" · ")
    }

    internal fun triggerIcon(): Int = when (trigger) {
        1 -> R.drawable.ic_surface_routines
        2 -> R.drawable.ic_settings_refresh
        3 -> R.drawable.ic_surface_run
        4 -> R.drawable.ic_file_text
        5 -> R.drawable.ic_surface_usage
        else -> R.drawable.ic_surface_routines
    }

    internal fun attachmentSnapshot(): RoutineAttachmentSnapshot = RoutineAttachmentSnapshot(
        attachments = parsedAttachments(),
        pending = pendingUploads,
        error = attachmentError,
    )

    internal fun observeAttachments(listener: (RoutineAttachmentSnapshot) -> Unit) {
        attachmentListeners.add(listener)
        listener(attachmentSnapshot())
    }

    internal fun removeAttachmentListener(listener: (RoutineAttachmentSnapshot) -> Unit) {
        attachmentListeners.remove(listener)
    }

    private fun notifyAttachments() {
        val snapshot = attachmentSnapshot()
        attachmentListeners.toList().forEach { it(snapshot) }
    }

    private fun parsedAttachments(): List<RoutineAttachment> = buildList {
        for (index in 0 until attachments.length()) {
            val item = attachments.optJSONObject(index) ?: continue
            val id = item.optString("id").trim()
            val kind = item.optString("kind").trim()
            val name = item.optString("name").trim()
            val path = item.optString("path").trim()
            if (id.isEmpty() || kind.isEmpty() || name.isEmpty() || path.isEmpty()) continue
            add(
                RoutineAttachment(
                    id = id,
                    kind = kind,
                    name = name,
                    path = path,
                    size = item.optLong("size", 0),
                ),
            )
        }
    }

    internal fun addAttachments(context: Context, uris: List<Uri>) {
        val unique = uris.distinct()
        if (unique.isEmpty()) return
        if (parsedAttachments().size + pendingUploads + unique.size > 50) {
            attachmentError = context.getString(R.string.surfaces_routines_attachment_limit)
            notifyAttachments()
            return
        }
        attachmentError = null
        pendingUploads += unique.size
        notifyAttachments()
        val epoch = attachmentEpoch
        startScope().launch {
            for (uri in unique) {
                val result = withContext(Dispatchers.IO) {
                    runCatching {
                        val picked = ChatFiles.read(context, uri)
                            ?: throw java.io.IOException("read failed")
                        val api = ChatApi(context)
                        val uploaded = if (picked.image) {
                            api.uploadImage(picked.bytes, picked.mime, picked.name)
                        } else {
                            api.uploadFile(picked.bytes, picked.mime, picked.name)
                        }
                        if (uploaded.path.isBlank()) throw java.io.IOException("upload returned no path")
                        RoutineAttachment(
                            id = UUID.randomUUID().toString(),
                            kind = if (picked.image) "image" else "file",
                            name = uploaded.name.ifBlank { picked.name },
                            path = uploaded.path,
                            size = uploaded.bytes,
                        )
                    }
                }
                // The draft was restored (subpage abandoned) while this upload was
                // in flight: the uploaded file stays on the server, but it must not
                // re-enter the draft the user already walked away from.
                if (epoch != attachmentEpoch) return@launch
                pendingUploads = (pendingUploads - 1).coerceAtLeast(0)
                result.onSuccess { attachments.put(it.toJson()) }
                    .onFailure {
                        attachmentError = context.getString(R.string.surfaces_routines_attachment_upload_failed)
                    }
                notifyAttachments()
            }
        }
    }

    internal fun removeAttachment(id: String) {
        val next = JSONArray()
        parsedAttachments().filterNot { it.id == id }.forEach { next.put(it.toJson()) }
        attachments = next
        notifyAttachments()
    }

    /** Raw attachment draft, used by a subpage to snapshot what it entered with. */
    internal fun attachmentsRaw(): String = attachments.toString()

    /**
     * Puts the attachment draft back to [raw] and drops uploads still in flight.
     *
     * Abandoning the advanced subpage must leave the editor exactly as it was on
     * entry, including attachments the subpage removed and uploads it started.
     */
    internal fun restoreAttachments(raw: String) {
        attachmentEpoch++
        attachments = if (raw.isBlank()) JSONArray() else runCatching { JSONArray(raw) }.getOrElse { JSONArray() }
        pendingUploads = 0
        attachmentError = null
        notifyAttachments()
    }

    override fun onDestroy() {
        attachmentListeners.clear()
        super.onDestroy()
    }

    // -------------------------------------------------------------------- save

    private fun save(host: OmbPageHost) {
        if (saving) return
        if (pendingUploads > 0) {
            saveError = str(host, R.string.surfaces_routines_attachment_uploading)
            rerender(host)
            return
        }
        val bots = AppState.botsFlow.value.data?.bots.orEmpty()
        val rooms = SurfacesState.roomsFlow.value.data.orEmpty()
        val problems = ArrayList<String>()
        val cleanName = name.trim()
        if (cleanName.isEmpty()) problems.add(str(host, R.string.surfaces_routines_error_name))
        if (prompt.trim().isEmpty()) problems.add(str(host, R.string.surfaces_routines_error_prompt))
        val bot = bots.getOrNull(botIndex.coerceIn(0, (bots.size - 1).coerceAtLeast(0)))
        if (target == 0 && bot == null) problems.add(str(host, R.string.surfaces_routines_error_bot))
        val room = rooms.getOrNull(roomIndex.coerceIn(0, (rooms.size - 1).coerceAtLeast(0)))
        if (target == 1 && room == null) problems.add(str(host, R.string.surfaces_routines_error_room))
        val duration = (durationText.toIntOrNull() ?: 30).coerceIn(5, 240)
        val schedule = JSONObject()
        when (trigger) {
            0 -> {
                if (!validClock(timeText)) problems.add(str(host, R.string.surfaces_routines_error_time)) else {
                    schedule.put("type", "daily")
                    schedule.put("time", timeText.trim())
                    schedule.put("weekdays", JSONArray(listOf(0, 1, 2, 3, 4, 5, 6)))
                }
            }
            1 -> {
                if (!validClock(timeText)) problems.add(str(host, R.string.surfaces_routines_error_time))
                if (weekdays.isEmpty()) problems.add(str(host, R.string.surfaces_routines_error_weekdays)) else {
                    schedule.put("type", "weekly")
                    schedule.put("time", timeText.trim())
                    schedule.put("weekdays", JSONArray(weekdays.sorted()))
                }
            }
            2 -> {
                val every = intervalText.toIntOrNull() ?: 0
                if (every < 5 || every > 1440) problems.add(str(host, R.string.surfaces_routines_error_interval)) else {
                    schedule.put("type", "interval")
                    schedule.put("everyMinutes", every)
                    schedule.put("anchorAt", System.currentTimeMillis())
                }
            }
            3 -> {
                val at = SurfaceTime.millisAt(onceDay, onceClock)
                if (at == null) {
                    problems.add(str(host, R.string.surfaces_routines_error_once))
                } else if (at <= System.currentTimeMillis()) {
                    problems.add(str(host, R.string.surfaces_routines_error_once_past))
                } else {
                    schedule.put("type", "once")
                    schedule.put("at", at)
                }
            }
            4 -> {
                if (!isValidCronExpression(cronText) || cronTimeZone.isBlank()) {
                    problems.add(str(host, R.string.surfaces_routines_error_cron))
                } else {
                    schedule.put("type", "cron")
                    schedule.put("expression", cronText.trim())
                    schedule.put("timeZone", cronTimeZone.trim())
                }
            }
            else -> {
                if (limitEngine.isBlank()) {
                    problems.add(str(host, R.string.surfaces_routines_error_limit_engine))
                } else {
                    schedule.put("type", "limit_reset")
                    schedule.put("engine", limitEngine.trim())
                    schedule.put("repeat", if (limitRepeat == 1) "every_reset" else "once")
                }
            }
        }
        if (problems.isNotEmpty()) {
            saveError = problems.joinToString("\n")
            rerender(host)
            return
        }
        val payload = JSONObject().apply {
            put("name", cleanName)
            put("prompt", prompt.trim())
            put("target", if (target == 1) "room-goal" else "bot")
            put("botId", bot?.id.orEmpty())
            if (target == 1 && room != null) put("groupId", room.id) else put("groupId", JSONObject.NULL)
            put("runOn", runOn)
            put("enabled", enabled)
            put("runOnStartup", runOnStartup)
            put("overlap", if (allowOverlap) "queue" else "skip")
            put("sameConversation", if (trigger == 5) false else sameConversation)
            put("continuity", continuity)
            put("durationMinutes", duration)
            put("timeoutMinutes", timeoutText.toIntOrNull()?.coerceIn(5, 1440) ?: JSONObject.NULL)
            put("schedule", schedule)
            put("attachments", attachments)
        }
        saving = true
        saveError = null
        rerender(host)
        val pageScope = scope ?: return
        pageScope.launch {
            val result = SurfacesActions.saveRoutine(host.activity, routineId, payload)
            saving = false
            if (result.ok) {
                SurfacesState.refreshRoutines(force = true)
                host.toast(str(host, R.string.surfaces_routines_saved))
                back(host)
            } else {
                saveError = result.error ?: str(host, R.string.surfaces_action_failed)
                rerender(host)
            }
        }
    }

    private fun runExisting(host: OmbPageHost, id: String) {
        scope?.launch {
            val result = SurfacesActions.runRoutine(host.activity, id)
            host.toast(str(host, if (result.ok) R.string.surfaces_routines_started else R.string.surfaces_action_failed))
            SurfacesState.refreshRoutines(force = true)
        }
    }

    private fun delete(host: OmbPageHost) {
        val id = routineId ?: return
        val pageScope = scope ?: return
        pageScope.launch {
            val result = SurfacesActions.deleteRoutine(host.activity, id)
            if (result.ok) {
                SurfacesState.refreshRoutines(force = true)
                host.toast(str(host, R.string.surfaces_routines_deleted))
                back(host)
            } else {
                host.toast(result.error ?: str(host, R.string.surfaces_action_failed))
            }
        }
    }

    private fun back(host: OmbPageHost) {
        host.dispatchBack()
    }

    private fun validClock(value: String): Boolean =
        Regex("^([01]\\d|2[0-3]):[0-5]\\d$").matches(value.trim())

    /** Weekday chip order for the form: Monday first, the server's Sunday last. */
    private object SurfaceTimeOrdinal {
        fun names(context: android.content.Context): List<CharSequence> =
            SurfacesFormat.weekdayOrder().map { day -> SurfacesFormat.weekdayShort(context, day) }

        fun serverDay(ordinal: Int): Int = SurfacesFormat.weekdayOrder().getOrElse(ordinal) { 0 }
    }
}

/** Trigger choices and their fields, kept as a true child page over the editor draft. */
class RoutineTriggerPage(private val editor: RoutineEditorPage) : SurfacePage() {
    override val id: String = "routine-trigger:${editor.id}"
    override val title: CharSequence? = null

    private lateinit var host: OmbPageHost
    private var tab = when (editor.trigger) {
        5 -> 1
        4 -> 2
        else -> 0
    }
    private var error: String? = null
    private var cronError: String? = null
    private var timezoneError: String? = null
    private var cronField: TextInputLayout? = null
    private var timezoneField: TextInputLayout? = null

    /** The 触发摘要 row title, refreshed in place while the fields are typed into. */
    private var summaryView: TextView? = null

    private fun rowTitle(row: View): TextView? {
        val rowLayout = row as? ViewGroup ?: return null
        for (index in 0 until rowLayout.childCount) {
            val column = rowLayout.getChildAt(index)
            if (column is LinearLayout && column.orientation == LinearLayout.VERTICAL) {
                return column.getChildAt(0) as? TextView
            }
        }
        return null
    }

    private fun refreshSummary() {
        summaryView?.text = editor.triggerSummary(host)
    }

    /** What the editor looked like when this subpage was opened. */
    private var entry: TriggerDraft? = null

    /** Set by 保存触发条件; a back press without it restores [entry]. */
    private var committed = false

    private data class TriggerDraft(
        val trigger: Int,
        val timeText: String,
        val weekdays: List<Int>,
        val intervalText: String,
        val onceDay: String,
        val onceClock: String,
        val cronText: String,
        val cronTimeZone: String,
        val limitEngine: String,
        val limitRepeat: Int,
        val sameConversation: Boolean,
    )

    override fun createView(host: OmbPageHost): View {
        this.host = host
        // Kept across a theme rebuild (the navigator reuses page objects), so an
        // appearance change while this subpage is open cannot lose the entry state.
        if (entry == null) {
            entry = TriggerDraft(
                trigger = editor.trigger,
                timeText = editor.timeText,
                weekdays = editor.weekdays.toList(),
                intervalText = editor.intervalText,
                onceDay = editor.onceDay,
                onceClock = editor.onceClock,
                cronText = editor.cronText,
                cronTimeZone = editor.cronTimeZone,
                limitEngine = editor.limitEngine,
                limitRepeat = editor.limitRepeat,
                sameConversation = editor.sameConversation,
            )
        }
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_routines_trigger_title),
            emptyList(),
        )
        renderBody(host)
        return shell.root
    }

    /**
     * Abandoning the subpage (top arrow, system gesture, cancel gesture) puts the
     * editor back to the values it had on entry; only 保存触发条件 keeps the edits.
     */
    override fun onBack(host: OmbPageHost): Boolean {
        if (!committed) {
            entry?.let { draft ->
                editor.trigger = draft.trigger
                editor.timeText = draft.timeText
                editor.weekdays.clear()
                editor.weekdays.addAll(draft.weekdays)
                editor.intervalText = draft.intervalText
                editor.onceDay = draft.onceDay
                editor.onceClock = draft.onceClock
                editor.cronText = draft.cronText
                editor.cronTimeZone = draft.cronTimeZone
                editor.limitEngine = draft.limitEngine
                editor.limitRepeat = draft.limitRepeat
                editor.sameConversation = draft.sameConversation
            }
        }
        return false
    }

    private fun renderBody(host: OmbPageHost) {
        scaffold?.show(buildPage(host))
    }

    private fun buildPage(host: OmbPageHost): View {
        val ui = host.ui
        val widgets = widgets(host)
        return OmbScaffold.page(ui) {
            error?.let { raw(widgets.errorNote(it)) }
            raw(widgets.filterChips(
                listOf(
                    str(host, R.string.surfaces_routines_trigger_tab_schedule),
                    str(host, R.string.surfaces_routines_trigger_tab_event),
                    str(host, R.string.surfaces_routines_trigger_tab_custom),
                ),
                tab,
            ) {
                tab = it
                error = null
                cronError = null
                timezoneError = null
                renderBody(host)
            })
            val options = when (tab) {
                1 -> listOf(
                    TriggerOption(5, str(host, R.string.surfaces_routines_trigger_limit_reset), str(host, R.string.surfaces_routines_trigger_limit_reset_hint), R.drawable.ic_surface_usage),
                )
                2 -> listOf(
                    TriggerOption(4, str(host, R.string.surfaces_routines_trigger_cron), str(host, R.string.surfaces_routines_trigger_cron_hint), R.drawable.ic_file_text),
                )
                else -> listOf(
                    TriggerOption(0, str(host, R.string.surfaces_trigger_daily), str(host, R.string.surfaces_routines_trigger_daily_hint), R.drawable.ic_surface_routines),
                    TriggerOption(1, str(host, R.string.surfaces_trigger_weekly), str(host, R.string.surfaces_routines_trigger_weekly_hint), R.drawable.ic_surface_routines),
                    TriggerOption(2, str(host, R.string.surfaces_trigger_interval), str(host, R.string.surfaces_routines_trigger_interval_hint), R.drawable.ic_settings_refresh),
                    TriggerOption(3, str(host, R.string.surfaces_trigger_once), str(host, R.string.surfaces_routines_trigger_once_hint), R.drawable.ic_surface_run),
                )
            }
            card { card ->
                options.forEachIndexed { index, option ->
                    if (index > 0) card.addView(ui.rowDivider())
                    val selected = editor.trigger == option.key
                    val row = ui.baseRow(
                        title = option.title,
                        subtitle = option.subtitle,
                        leading = ui.iconTile(
                            option.icon,
                            if (selected) ui.theme.colors.accentText else ui.theme.colors.sublabel,
                        ),
                        trailing = if (selected) {
                            ui.icon(R.drawable.ic_check, ui.theme.colors.accentText, 20)
                        } else {
                            null
                        },
                        onClick = {
                            editor.trigger = option.key
                            if (option.key == 5) editor.sameConversation = false
                            error = null
                            cronError = null
                            timezoneError = null
                            renderBody(host)
                        },
                    )
                    if (selected) {
                        row.background = ui.ripple(
                            com.openmausbot.android.OmbRadius.CONTROL,
                            ui.rounded(ui.theme.accentSoft(), com.openmausbot.android.OmbRadius.CONTROL),
                        )
                    }
                    card.addView(row)
                }
            }
            when (editor.trigger) {
                0, 1 -> {
                    section(null, listOf(widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_form_time),
                        widgets.textField("HH:MM", editor.timeText, { editor.timeText = it.take(5); refreshSummary() }, maxLength = 5),
                    )))
                    if (editor.trigger == 1) {
                        section(null, listOf(widgets.fieldBlock(
                            str(host, R.string.surfaces_routines_form_weekdays),
                            widgets.multiChips(
                                SurfacesFormat.weekdayOrder().map { SurfacesFormat.weekdayShort(host.activity, it) },
                                editor.weekdays,
                            ) { ordinal, on ->
                                val day = SurfacesFormat.weekdayOrder().getOrElse(ordinal) { 0 }
                                if (on) editor.weekdays.add(day) else editor.weekdays.remove(day)
                                refreshSummary()
                            },
                            str(host, R.string.surfaces_routines_form_weekdays_hint),
                        )))
                    }
                }
                2 -> section(null, listOf(widgets.fieldBlock(
                    str(host, R.string.surfaces_routines_form_interval),
                    widgets.textField(
                        str(host, R.string.surfaces_routines_form_interval_hint),
                        editor.intervalText,
                        { editor.intervalText = it.filter(Char::isDigit).take(4); refreshSummary() },
                        keyboardType = InputType.TYPE_CLASS_NUMBER,
                        maxLength = 4,
                        suffixText = str(host, R.string.surfaces_routines_form_duration_hint),
                    ),
                    str(host, R.string.surfaces_routines_form_interval_note),
                )))
                3 -> section(null, listOf(
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_form_once_date),
                        widgets.textField("YYYY-MM-DD", editor.onceDay, { editor.onceDay = it.take(10); refreshSummary() }, maxLength = 10),
                    ),
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_form_once_time),
                        widgets.textField("HH:MM", editor.onceClock, { editor.onceClock = it.take(5); refreshSummary() }, maxLength = 5),
                    ),
                ))
                4 -> section(null, listOf(
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_trigger_cron),
                        widgets.textField("0 9 * * *", editor.cronText, {
                            editor.cronText = it
                            if (cronError != null) {
                                cronError = null
                                cronField?.error = null
                            }
                            refreshSummary()
                        }, maxLength = 256).also { cronField = it },
                        str(host, R.string.surfaces_routines_trigger_cron_hint),
                        cronError,
                    ),
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_trigger_cron_timezone),
                        widgets.textField("Asia/Shanghai", editor.cronTimeZone, {
                            editor.cronTimeZone = it
                            if (timezoneError != null) {
                                timezoneError = null
                                timezoneField?.error = null
                            }
                            refreshSummary()
                        }, maxLength = 128).also { timezoneField = it },
                        null,
                        timezoneError,
                    ),
                ))
                5 -> section(null, listOf(
                    widgets.fieldBlock(
                        str(host, R.string.surfaces_routines_trigger_limit_engine),
                        widgets.textField("opencode", editor.limitEngine, { editor.limitEngine = it.take(128); refreshSummary() }, maxLength = 128),
                        str(host, R.string.surfaces_routines_trigger_limit_reset_hint),
                    ),
                    ui.optionsRow(
                        title = str(host, R.string.surfaces_routines_trigger_limit_repeat),
                        options = listOf(
                            str(host, R.string.surfaces_routines_trigger_limit_once),
                            str(host, R.string.surfaces_routines_trigger_limit_every),
                        ),
                        selected = editor.limitRepeat,
                        onSelect = { editor.limitRepeat = it; refreshSummary() },
                    ),
                ))
            }
            section(str(host, R.string.surfaces_routines_trigger_summary), listOf(
                ui.baseRow(
                    title = editor.triggerSummary(host),
                    leading = ui.iconTile(editor.triggerIcon(), ui.theme.colors.accentText),
                    onClick = null,
                ).also { summaryView = rowTitle(it) },
            ))
            raw(widgets.primaryButton(str(host, R.string.surfaces_routines_trigger_save)) {
                val problem = validate(host)
                if (problem == null) {
                    committed = true
                    host.dispatchBack()
                } else {
                    error = problem
                    cronError = null
                    timezoneError = null
                    if (editor.trigger == 4) {
                        // 字段级错误直接写到 TextInputLayout，避免与顶部错误条重复
                        if (!isValidCronExpression(editor.cronText)) cronError = problem
                        if (editor.cronTimeZone.isBlank()) timezoneError = problem
                        if (cronError != null || timezoneError != null) error = null
                    }
                    renderBody(host)
                }
            }.apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    topMargin = ui.dp(OmbSpace.L)
                }
            })
            spacer(OmbSpace.L)
        }
    }

    private fun validate(host: OmbPageHost): String? = when (editor.trigger) {
        0, 1 -> if (!Regex("^([01]\\d|2[0-3]):[0-5]\\d$").matches(editor.timeText.trim())) {
            str(host, R.string.surfaces_routines_error_time)
        } else if (editor.trigger == 1 && editor.weekdays.isEmpty()) {
            str(host, R.string.surfaces_routines_error_weekdays)
        } else null
        2 -> if ((editor.intervalText.toIntOrNull() ?: 0) !in 5..1440) {
            str(host, R.string.surfaces_routines_error_interval)
        } else null
        3 -> if (SurfaceTime.millisAt(editor.onceDay, editor.onceClock) == null) {
            str(host, R.string.surfaces_routines_error_once)
        } else null
        4 -> if (!isValidCronExpression(editor.cronText) || editor.cronTimeZone.isBlank()) {
            str(host, R.string.surfaces_routines_error_cron)
        } else null
        else -> if (editor.limitEngine.isBlank()) {
            str(host, R.string.surfaces_routines_error_limit_engine)
        } else null
    }

    private data class TriggerOption(val key: Int, val title: String, val subtitle: String, val icon: Int)
}

/** Advanced runtime fields and real attachment upload over the same editor draft. */
class RoutineAdvancedPage(private val editor: RoutineEditorPage) : SurfacePage() {
    override val id: String = "routine-advanced:${editor.id}"
    override val title: CharSequence? = null

    private lateinit var host: OmbPageHost
    private var snapshot = editor.attachmentSnapshot()
    private var error: String? = null
    private val listener: (RoutineAttachmentSnapshot) -> Unit = {
        snapshot = it
        if (::host.isInitialized) renderBody(host)
    }

    /** What the editor looked like when this subpage was opened. */
    private var entry: AdvancedDraft? = null

    /** Set by 保存; a back press without it restores [entry]. */
    private var committed = false

    private data class AdvancedDraft(
        val enabled: Boolean,
        val runOnStartup: Boolean,
        val allowOverlap: Boolean,
        val sameConversation: Boolean,
        val continuity: Boolean,
        val durationText: String,
        val timeoutText: String,
        val attachments: String,
    )

    override fun createView(host: OmbPageHost): View {
        this.host = host
        if (entry == null) {
            entry = AdvancedDraft(
                enabled = editor.enabled,
                runOnStartup = editor.runOnStartup,
                allowOverlap = editor.allowOverlap,
                sameConversation = editor.sameConversation,
                continuity = editor.continuity,
                durationText = editor.durationText,
                timeoutText = editor.timeoutText,
                attachments = editor.attachmentsRaw(),
            )
        }
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_routines_advanced_title),
            emptyList(),
        )
        editor.observeAttachments(listener)
        renderBody(host)
        return shell.root
    }

    /**
     * Abandoning the subpage restores the editor draft — switches, limits and
     * attachments — to what it was on entry. Uploads started here keep their file
     * on the server but never re-enter the abandoned draft.
     */
    override fun onBack(host: OmbPageHost): Boolean {
        if (!committed) {
            // Detach first: restoring notifies listeners, and this page is going away.
            editor.removeAttachmentListener(listener)
            entry?.let { draft ->
                editor.enabled = draft.enabled
                editor.runOnStartup = draft.runOnStartup
                editor.allowOverlap = draft.allowOverlap
                editor.sameConversation = draft.sameConversation
                editor.continuity = draft.continuity
                editor.durationText = draft.durationText
                editor.timeoutText = draft.timeoutText
                editor.restoreAttachments(draft.attachments)
            }
        }
        return false
    }

    override fun onDestroy() {
        editor.removeAttachmentListener(listener)
        super.onDestroy()
    }

    private fun renderBody(host: OmbPageHost) {
        val shell = scaffold ?: return
        val previous = shell.scrollHost.getChildAt(shell.scrollHost.childCount - 1) as? android.widget.ScrollView
        val scrollY = previous?.scrollY ?: 0
        val next = buildPage(host)
        shell.show(next)
        next.post { next.scrollTo(0, scrollY) }
    }

    private fun buildPage(host: OmbPageHost): View {
        val ui = host.ui
        val widgets = widgets(host)
        val limitReset = editor.trigger == 5
        return OmbScaffold.page(ui) {
            error?.let { raw(widgets.errorNote(it)) }
            snapshot.error?.let { raw(widgets.errorNote(it)) }
            section(str(host, R.string.surfaces_routines_advanced_runtime), listOf(
                ui.toggleRow(
                    title = str(host, R.string.surfaces_routines_form_enabled),
                    subtitle = str(host, R.string.surfaces_routines_form_enabled_hint),
                    checked = editor.enabled,
                ) { editor.enabled = it },
                ui.toggleRow(
                    title = str(host, R.string.surfaces_routines_advanced_run_startup),
                    subtitle = str(host, R.string.surfaces_routines_advanced_run_startup_hint),
                    checked = editor.runOnStartup,
                ) { editor.runOnStartup = it },
                ui.toggleRow(
                    title = str(host, R.string.surfaces_routines_advanced_allow_overlap),
                    subtitle = str(host, R.string.surfaces_routines_advanced_allow_overlap_hint),
                    checked = editor.allowOverlap,
                ) { editor.allowOverlap = it },
                ui.toggleRow(
                    title = str(host, R.string.surfaces_routines_advanced_same_conversation),
                    subtitle = str(
                        host,
                        if (limitReset) R.string.surfaces_routines_advanced_same_conversation_limit
                        else R.string.surfaces_routines_advanced_same_conversation_hint,
                    ),
                    checked = if (limitReset) false else editor.sameConversation,
                ) { editor.sameConversation = it }.apply {
                    isEnabled = !limitReset
                    alpha = if (limitReset) 0.45f else 1f
                    for (index in 0 until childCount) getChildAt(index).isEnabled = !limitReset
                },
                ui.toggleRow(
                    title = str(host, R.string.surfaces_routines_advanced_continuity),
                    subtitle = str(host, R.string.surfaces_routines_advanced_continuity_hint),
                    checked = editor.continuity,
                ) { editor.continuity = it },
            ))
            section(str(host, R.string.surfaces_routines_advanced_limits), listOf(
                widgets.fieldBlock(
                    str(host, R.string.surfaces_routines_form_duration),
                    widgets.textField(
                        str(host, R.string.surfaces_routines_form_duration_hint),
                        editor.durationText,
                        { editor.durationText = it.filter(Char::isDigit).take(3) },
                        keyboardType = InputType.TYPE_CLASS_NUMBER,
                        maxLength = 3,
                        suffixText = str(host, R.string.surfaces_routines_form_duration_hint),
                    ),
                    str(host, R.string.surfaces_routines_form_duration_note),
                ),
                widgets.fieldBlock(
                    str(host, R.string.surfaces_routines_advanced_timeout),
                    widgets.textField(
                        "30",
                        editor.timeoutText,
                        { editor.timeoutText = it.filter(Char::isDigit).take(4) },
                        keyboardType = InputType.TYPE_CLASS_NUMBER,
                        maxLength = 4,
                        suffixText = str(host, R.string.surfaces_routines_form_duration_hint),
                    ),
                ),
            ))
            section(str(host, R.string.surfaces_routines_advanced_integrations), buildList {
                add(ui.baseRow(
                    title = str(host, R.string.surfaces_routines_advanced_webhook),
                    subtitle = str(host, R.string.surfaces_routines_advanced_webhook_hint),
                    leading = ui.iconTile(R.drawable.ic_workspace_globe, ui.theme.colors.sublabel),
                    trailing = ui.chevron(),
                    onClick = { host.surfaceHost?.openWebSurface("automations") },
                ))
                add(ui.baseRow(
                    title = str(host, R.string.surfaces_routines_advanced_add_attachment),
                    subtitle = str(host, R.string.surfaces_routines_advanced_add_attachment_hint),
                    leading = ui.iconTile(R.drawable.ic_add, ui.theme.colors.accentText),
                    trailing = ui.chevron(),
                    onClick = { host.surfaceHost?.pickFiles { editor.addAttachments(host.activity, it) } },
                ))
                if (snapshot.pending > 0) {
                    add(ui.baseRow(
                        title = str(host, R.string.surfaces_routines_attachment_uploading_count, snapshot.pending),
                        leading = ui.iconTile(R.drawable.ic_settings_refresh, ui.theme.colors.accentText),
                        onClick = null,
                    ))
                }
                snapshot.attachments.forEach { attachment ->
                    add(ui.baseRow(
                        title = attachment.name,
                        subtitle = "${str(host, if (attachment.kind == "image") R.string.surfaces_routines_attachment_kind_image else R.string.surfaces_routines_attachment_kind_file)} · ${android.text.format.Formatter.formatShortFileSize(host.activity, attachment.size)}",
                        leading = ui.iconTile(
                            if (attachment.kind == "image") R.drawable.ic_photo else R.drawable.ic_file_text,
                            ui.theme.colors.sublabel,
                        ),
                        trailing = widgets.iconButton(
                            R.drawable.ic_close,
                            str(host, R.string.surfaces_routines_advanced_remove_attachment),
                        ) { editor.removeAttachment(attachment.id) },
                        onClick = null,
                    ))
                }
            })
            if (snapshot.attachments.isEmpty()) {
                caption(str(host, R.string.surfaces_routines_advanced_attachments_empty))
            }
            raw(widgets.primaryButton(str(host, R.string.surfaces_routines_advanced_save)) {
                if (snapshot.pending > 0) {
                    error = str(host, R.string.surfaces_routines_attachment_uploading)
                    renderBody(host)
                } else {
                    committed = true
                    host.dispatchBack()
                }
            }.apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    topMargin = ui.dp(OmbSpace.L)
                }
            })
            spacer(OmbSpace.L)
        }
    }
}

/** Filterable, real run ledger for one routine. */
class RoutineHistoryPage(private val routineId: String) : StatefulSurfacePage() {
    override val id: String = "routine-history:$routineId"
    override val title: CharSequence? = null

    private var last: Resource<SurfacesApi.RoutinesData> = Resource()
    private var selectedFilter = 0
    private var starting = false

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_routines_history),
            listOf(menuAction(host)),
        )
        render(host, last)
        startScope().launch {
            SurfacesState.routinesFlow.collect {
                last = it
                render(host, it)
            }
        }
        return shell.root
    }

    private fun render(host: OmbPageHost, data: Resource<SurfacesApi.RoutinesData>) {
        renderIfChanged(host, data) { buildPage(host, data) }
    }

    private fun buildPage(host: OmbPageHost, resource: Resource<SurfacesApi.RoutinesData>): View {
        val ui = host.ui
        val widgets = widgets(host)
        val data = resource.data
        return OmbScaffold.page(ui) {
            when {
                data == null && resource.loading -> raw(widgets.loadingPage(str(host, R.string.surfaces_loading), 3))
                data == null -> raw(widgets.errorState(
                    str(host, R.string.surfaces_error_title),
                    resource.error ?: str(host, R.string.surfaces_routines_missing),
                    str(host, R.string.surfaces_retry),
                ) { SurfacesState.refreshRoutines(force = true) })
                else -> {
                    raw(widgets.filterChips(
                        listOf(
                            str(host, R.string.surfaces_inbox_filter_all),
                            str(host, R.string.surfaces_routines_history_success),
                            str(host, R.string.surfaces_run_failed),
                        ),
                        selectedFilter,
                    ) {
                        selectedFilter = it
                        invalidateRender()
                        render(host, last)
                    })
                    val runs = data.runsFor(routineId).filter {
                        when (selectedFilter) {
                            1 -> it.status == "completed"
                            2 -> it.status in setOf("failed", "missed", "cancelled", "waiting")
                            else -> true
                        }
                    }
                    when {
                        data.runsFor(routineId).isEmpty() -> raw(widgets.emptyState(
                            OmbIllustration.DATA,
                            str(host, R.string.surfaces_routines_history_empty),
                            str(host, R.string.surfaces_routines_history_empty_hint),
                        ))
                        runs.isEmpty() -> raw(widgets.emptyState(
                            OmbIllustration.SEARCH,
                            str(host, R.string.surfaces_routines_history_filter_empty),
                            str(host, R.string.surfaces_routines_history_empty_hint),
                        ))
                        else -> card { card ->
                            runs.forEachIndexed { index, run ->
                                if (index > 0) card.addView(ui.rowDivider())
                                card.addView(historyRow(host, run))
                            }
                        }
                    }
                    raw(com.openmausbot.android.OmbM3Components.button(
                        host.activity,
                        host.theme,
                        str(host, R.string.surfaces_routines_run_now),
                        heightDp = 52,
                        onClick = { runNow(host) },
                    ).apply {
                        isEnabled = !starting
                        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ui.dp(52)).apply {
                            topMargin = ui.dp(OmbSpace.L)
                        }
                    })
                }
            }
        }
    }

    private fun historyRow(host: OmbPageHost, run: SurfacesApi.RoutineRun): View {
        val ui = host.ui
        val status = SurfacesFormat.runStatusLabel(host.activity, run.status)
        val detail = run.error ?: run.attention ?: run.output
        val seconds = if (run.startedAt > 0 && run.finishedAt >= run.startedAt) {
            (run.finishedAt - run.startedAt) / 1000
        } else null
        return ui.baseRow(
            title = routineFormatTime(run.stamp),
            subtitle = buildString {
                if (!detail.isNullOrBlank()) append(detail.take(160)) else append(status)
                if (seconds != null) {
                    append(" · ")
                    append(str(host, R.string.surfaces_routines_duration_seconds, seconds))
                }
            },
            leading = ui.iconTile(
                if (run.needsYou) R.drawable.ic_diagnostics else R.drawable.ic_check,
                if (run.needsYou) ui.theme.colors.danger else ui.theme.colors.sublabel,
            ),
            trailing = ui.text(
                status,
                ui.theme.type.footnote,
                if (run.needsYou) ui.theme.colors.danger else ui.theme.colors.success,
            ),
            onClick = { host.navigator.push(SurfacesPages.routineRun(run.routineId, run.id), host) },
        )
    }

    private fun runNow(host: OmbPageHost) {
        if (starting) return
        starting = true
        invalidateRender()
        render(host, last)
        scope?.launch {
            val result = SurfacesActions.runRoutine(host.activity, routineId)
            starting = false
            host.toast(str(host, if (result.ok) R.string.surfaces_routines_started else R.string.surfaces_action_failed))
            SurfacesState.refreshRoutines(force = true)
            invalidateRender()
            render(host, last)
        }
    }
}

/** Actual timestamps, output and execution thread for one run; no synthetic steps. */
class RoutineRunPage(private val routineId: String, private val runId: String) : StatefulSurfacePage() {
    override val id: String = "routine-run:$runId"
    override val title: CharSequence? = null
    private var last: Resource<SurfacesApi.RoutinesData> = Resource()

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(host, str(host, R.string.surfaces_routines_run_detail), listOf(menuAction(host)))
        render(host, last)
        startScope().launch {
            SurfacesState.routinesFlow.collect {
                last = it
                render(host, it)
            }
        }
        return shell.root
    }

    private fun render(host: OmbPageHost, data: Resource<SurfacesApi.RoutinesData>) {
        renderIfChanged(host, data) { buildPage(host, data) }
    }

    private fun buildPage(host: OmbPageHost, resource: Resource<SurfacesApi.RoutinesData>): View {
        val ui = host.ui
        val widgets = widgets(host)
        val data = resource.data
        val run = data?.runsFor(routineId)?.firstOrNull { it.id == runId }
        val routine = data?.routine(routineId)
        if (run == null) {
            return widgets.errorState(
                str(host, R.string.surfaces_error_title),
                resource.error ?: str(host, R.string.surfaces_routines_run_missing),
                str(host, R.string.surfaces_retry),
            ) { SurfacesState.refreshRoutines(force = true) }
        }
        val status = SurfacesFormat.runStatusLabel(host.activity, run.status)
        val duration = if (run.startedAt > 0 && run.finishedAt >= run.startedAt) {
            str(host, R.string.surfaces_routines_duration_seconds, (run.finishedAt - run.startedAt) / 1000)
        } else {
            str(host, R.string.surfaces_routines_not_recorded)
        }
        return OmbScaffold.page(ui) {
            card(gapTopDp = 0) { card ->
                card.addView(ui.baseRow(
                    title = run.routineName.ifBlank { routine?.name.orEmpty() },
                    subtitle = buildString {
                        append(routineFormatTime(run.stamp))
                        routine?.botName?.let { append(" · ").append(it) }
                    },
                    leading = ui.iconTile(R.drawable.ic_surface_run, ui.theme.colors.sublabel),
                    trailing = ui.statusPill(
                        status,
                        when {
                            run.status == "completed" -> com.openmausbot.android.Tone.SUCCESS
                            run.needsYou -> com.openmausbot.android.Tone.DANGER
                            else -> com.openmausbot.android.Tone.ACCENT
                        },
                    ),
                    onClick = null,
                ))
            }
            card { card ->
                val rows = listOf(
                    Triple(str(host, R.string.surfaces_routines_run_scheduled), routineFormatTime(run.scheduledFor), true),
                    Triple(str(host, R.string.surfaces_routines_run_started), routineFormatTime(run.startedAt), true),
                    Triple(str(host, R.string.surfaces_routines_run_finished), routineFormatTime(run.finishedAt), true),
                    Triple(str(host, R.string.surfaces_routines_run_duration), duration, false),
                )
                rows.forEach { (label, value, divider) ->
                    card.addView(widgets.infoRow(label, value))
                    if (divider) card.addView(ui.rowDivider())
                }
            }
            val detail = run.error ?: run.attention ?: run.output
            section(str(host, R.string.surfaces_routines_run_output), listOf(
                ui.text(
                    detail?.ifBlank { null } ?: str(host, R.string.surfaces_routines_run_no_output),
                    ui.theme.type.body,
                    if (detail.isNullOrBlank()) ui.theme.colors.faint else ui.theme.colors.label,
                    maxLines = 0,
                ).apply {
                    setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L))
                },
            ))
            val threadId = run.threadId?.takeIf { it.isNotBlank() } ?: routine?.resultsThreadId
            if (!threadId.isNullOrBlank()) {
                section(null, listOf(ui.linkRow(
                    title = str(host, R.string.surfaces_routines_run_open_thread),
                    subtitle = str(host, R.string.surfaces_routines_run_open_thread_hint),
                    leading = ui.iconTile(R.drawable.ic_chat_send, ui.theme.colors.accentText),
                    trailing = ui.chevron(),
                ) {
                    val opened = when {
                        !routine?.groupId.isNullOrBlank() -> NativeChatEntry.openGroup(host.activity, routine!!.groupId!!, threadId)
                        !routine?.botId.isNullOrBlank() -> NativeChatEntry.open(host.activity, routine!!.botId!!, threadId)
                        else -> false
                    }
                    if (!opened) host.surfaceHost?.openThread(routine?.botId, threadId, routine?.groupId)
                }))
            }
        }
    }
}

private fun routineFormatTime(millis: Long): String {
    if (millis <= 0) return "—"
    return java.text.DateFormat.getDateTimeInstance(
        java.text.DateFormat.MEDIUM,
        java.text.DateFormat.SHORT,
    ).format(java.util.Date(millis))
}

private val CRON_MONTH_NAMES = listOf("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")
private val CRON_DAY_NAMES = listOf("sun", "mon", "tue", "wed", "thu", "fri", "sat")

private enum class CronFieldKind(
    val range: IntRange,
    val stepLimit: Int,
    val names: List<String>?,
    val nameOffset: Int,
) {
    MINUTE(0..59, 60, null, 0),
    HOUR(0..23, 24, null, 0),
    DAY_OF_MONTH(1..31, 31, null, 0),
    MONTH(1..12, 12, CRON_MONTH_NAMES, 1),
    DAY_OF_WEEK(0..7, 7, CRON_DAY_NAMES, 0),
}

private val CRON_FIELDS = listOf(
    CronFieldKind.MINUTE,
    CronFieldKind.HOUR,
    CronFieldKind.DAY_OF_MONTH,
    CronFieldKind.MONTH,
    CronFieldKind.DAY_OF_WEEK,
)

/**
 * Shared Cron validation used by both the trigger sub-page and the editor save path, so an
 * expression can never be rejected on the sub-page yet still be persisted from the editor.
 *
 * The grammar mirrors the server's `CronPattern` (the app's own pre-check plus cron-parser):
 * exactly five fields, no macros, `*` / `?` / lists / ranges / steps, three-letter month and
 * weekday names, and the Quartz modifiers the server understands (`L`, `W`, `#`). Anything
 * the server accepts must pass here, otherwise a legitimate schedule would be blocked on save;
 * the exotic modifier forms stay structural here and the server keeps the final say.
 */
internal fun isValidCronExpression(expression: String): Boolean {
    val raw = expression.trim()
    if (raw.isEmpty() || raw.contains('@')) return false
    val fields = raw.split(Regex("\\s+"))
    if (fields.size != 5) return false
    return fields.withIndex().all { (index, field) -> cronFieldOk(field, CRON_FIELDS[index]) }
}

private fun cronFieldOk(field: String, kind: CronFieldKind): Boolean {
    if (field.isEmpty()) return false
    val extra = when (kind) {
        CronFieldKind.DAY_OF_MONTH -> "WwLl"
        CronFieldKind.DAY_OF_WEEK -> "#Ll"
        else -> ""
    }
    val letters = if (kind.names != null) "A-Za-z" else ""
    if (Regex("[^/*0-9,\\-?$extra$letters]").containsMatchIn(field)) return false
    return field.split(',').all { part -> cronPartOk(part, kind) }
}

private fun cronPartOk(part: String, kind: CronFieldKind): Boolean {
    if (part.isEmpty()) return false
    if (part == "*" || part == "?") return true
    // Quartz modifiers: the server owns their exact semantics, so accept them
    // structurally rather than risk blocking a schedule it understands.
    if (part.any { it in "LWlw#" }) return true
    val pieces = part.split('/')
    if (pieces.size > 2) return false
    if (pieces.size == 2) {
        val step = pieces[1].toIntOrNull() ?: return false
        if (step <= 0 || step > kind.stepLimit) return false
    }
    val base = pieces[0].trim()
    if (base.isEmpty()) return false
    if (base == "*" || base == "?") return true
    // The server rejects stepping with a numeric prefix ("5/10"); only */n and a-b/n are legal.
    if (pieces.size == 2 && '-' !in base) return false
    if ('-' in base) {
        val ends = base.split('-')
        if (ends.size != 2) return false
        val start = cronFieldValue(ends[0], kind) ?: return false
        val end = cronFieldValue(ends[1], kind) ?: return false
        return start in kind.range && end in kind.range && start <= end
    }
    val value = cronFieldValue(base, kind) ?: return false
    return value in kind.range
}

private fun cronFieldValue(token: String, kind: CronFieldKind): Int? {
    val raw = token.trim().lowercase()
    if (raw.isEmpty()) return null
    raw.toIntOrNull()?.let { return it }
    val names = kind.names ?: return null
    val at = names.indexOf(raw)
    return if (at < 0) null else at + kind.nameOffset
}
