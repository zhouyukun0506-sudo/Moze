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
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.Tone
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.dispatchBack
import com.openmausbot.android.core.state.Resource
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch

/** Rooms: every group thread, with its members, thread count and last activity. */
class RoomsPage : StatefulSurfacePage() {

    override val id: String = SurfacesPages.ROOMS
    override val title: CharSequence? = null

    private var lastRooms: Resource<List<SurfacesApi.Room>> = Resource()

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_rooms_title),
            listOf(
                com.openmausbot.android.OmbScaffoldAction(
                    R.drawable.ic_add,
                    str(host, R.string.surfaces_rooms_create),
                ) { openCreate(host) },
                menuAction(host),
            ),
        )
        render(host, lastRooms)
        val pageScope = startScope()
        pageScope.launch {
            SurfacesState.roomsFlow.collect { rooms ->
                lastRooms = rooms
                render(host, rooms)
            }
        }
        return shell.root
    }

    private fun refresh(host: OmbPageHost) {
        SurfacesState.refreshEverything(force = true)
        host.toast(str(host, R.string.surfaces_refreshing))
    }

    private fun render(host: OmbPageHost, rooms: Resource<List<SurfacesApi.Room>>) {
        renderIfChanged(host, rooms) { buildPage(host, rooms) }
    }

    private fun buildPage(host: OmbPageHost, resource: Resource<List<SurfacesApi.Room>>): View {
        val ui = host.ui
        val widgets = widgets(host)
        val rooms = resource.data
        val page = OmbScaffold.page(ui) {
            when {
                rooms == null && resource.loading -> {
                    raw(widgets.loadingPage(str(host, R.string.surfaces_loading), 3))
                }
                rooms == null && resource.error != null -> {
                    raw(
                        widgets.errorState(
                            str(host, R.string.surfaces_error_title),
                            resource.error.orEmpty(),
                            str(host, R.string.surfaces_retry),
                        ) { refresh(host) },
                    )
                }
                rooms.isNullOrEmpty() -> {
                    raw(
                        widgets.emptyState(
                            OmbIllustration.DATA,
                            str(host, R.string.surfaces_rooms_empty_title),
                            str(host, R.string.surfaces_rooms_empty_detail),
                            str(host, R.string.surfaces_rooms_create),
                        ) {
                            CreateRoomSheet(this@RoomsPage) { roomId -> openRoom(host, roomId) }.show(host)
                        },
                    )
                }
                else -> {
                    if (resource.error != null) {
                        raw(widgets.inlineError(resource.error.orEmpty(), str(host, R.string.surfaces_retry)) { refresh(host) })
                    }
                    card(gapTopDp = 0) { card ->
                        rooms.orEmpty().forEachIndexed { index, room ->
                            if (index > 0) card.addView(ui.rowDivider())
                            card.addView(roomRow(host, room))
                        }
                    }
                    raw(com.openmausbot.android.OmbM3Components.button(
                        host.activity,
                        host.theme,
                        str(host, R.string.surfaces_rooms_create),
                    ) { openCreate(host) }.apply {
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ui.dp(52),
                        ).apply { topMargin = ui.dp(OmbSpace.S) }
                    })
                }
            }
        }
        return page
    }

    private fun roomRow(host: OmbPageHost, room: SurfacesApi.Room): View {
        val ui = host.ui
        val memberCount = host.activity.resources.getQuantityString(
            R.plurals.surfaces_rooms_member_count,
            room.memberNames.size,
            room.memberNames.size,
        )
        val threadCount = host.activity.resources.getQuantityString(
            R.plurals.surfaces_rooms_threads,
            room.threadCount,
            room.threadCount,
        )
        val subtitle = "$memberCount · $threadCount" + when {
            room.working -> " · ${str(host, R.string.surfaces_rooms_working)}"
            room.unread -> " · ${str(host, R.string.surfaces_inbox_state_unread)}"
            else -> ""
        }
        val status = when {
            room.working -> str(host, R.string.surfaces_rooms_working)
            room.unread -> str(host, R.string.surfaces_inbox_state_unread)
            else -> SurfacesApi.relativeTime(host.activity, room.lastActivity)
        }
        return ui.navigationRowLeading(
            leading = ui.iconTile(
                R.drawable.ic_surface_rooms,
                if (room.unread || room.working) ui.theme.colors.accentText else ui.theme.colors.sublabel,
            ),
            title = room.name,
            subtitle = subtitle,
            trailing = ui.text(status, ui.theme.type.footnote, ui.theme.colors.sublabel),
            onClick = { openRoom(host, room.id) },
        )
    }

    private fun openCreate(host: OmbPageHost) {
        CreateRoomSheet(this) { roomId -> openRoom(host, roomId) }.show(host)
    }

    private fun openRoom(host: OmbPageHost, roomId: String?) {
        val id = roomId?.ifBlank { null } ?: return
        host.navigator.push(SurfacesPages.roomDetail(id), host)
    }
}

/**
 * One room: description, members, threads and the actions the web room page has
 * (open the room thread, mark read, delete). The room itself is a read of the
 * shared rooms snapshot — no detail request exists on the server, so the list
 * snapshot already carries everything this page shows.
 */
class RoomDetailPage(private val roomId: String) : StatefulSurfacePage() {

    override val id: String = "room:$roomId"
    override val title: CharSequence? = null

    private var lastRooms: Resource<List<SurfacesApi.Room>> = Resource()
    private var lastTitle: String? = null
    private var selectedTab = 0
    private var goals: List<SurfacesApi.RoomGoal>? = null
    private var goalsLoading = false
    private var goalsError: String? = null
    private var creatingThread = false

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_rooms_title),
            listOf(
                com.openmausbot.android.OmbScaffoldAction(
                    R.drawable.ic_more,
                    str(host, R.string.surfaces_screens_title),
                ) {
                    currentRoom()?.let { room -> showRoomMenu(host, room) }
                },
            ),
        )
        render(host, lastRooms)
        val pageScope = startScope()
        pageScope.launch {
            SurfacesState.roomsFlow.collect { rooms ->
                lastRooms = rooms
                render(host, rooms)
            }
        }
        return shell.root
    }

    private fun refresh(host: OmbPageHost) {
        SurfacesState.refreshRooms(force = true)
        currentRoom()?.let { room -> if (selectedTab == 1) loadGoals(host, room, force = true) }
        host.toast(str(host, R.string.surfaces_refreshing))
    }

    private fun currentRoom(): SurfacesApi.Room? = lastRooms.data?.firstOrNull { it.id == roomId }

    private fun render(host: OmbPageHost, resource: Resource<List<SurfacesApi.Room>>) {
        renderIfChanged(host, resource) { buildPage(host, resource) }
    }

    private fun buildPage(host: OmbPageHost, resource: Resource<List<SurfacesApi.Room>>): View {
        val ui = host.ui
        val widgets = widgets(host)
        val rooms = resource.data
        val room = rooms?.firstOrNull { it.id == roomId }
        if (room != null && room.name != lastTitle) {
            lastTitle = room.name
            scaffold?.setTitle(room.name)
        }
        if (rooms == null && resource.loading) {
            return widgets.loadingPage(str(host, R.string.surfaces_loading), 3)
        }
        if (room == null) {
            val detail = when {
                resource.error != null -> resource.error.orEmpty()
                else -> str(host, R.string.surfaces_rooms_missing_detail)
            }
            return widgets.emptyState(
                if (resource.error != null) OmbIllustration.ERROR else OmbIllustration.DATA,
                str(host, R.string.surfaces_rooms_missing_title),
                detail,
                str(host, R.string.surfaces_retry),
            ) { refresh(host) }
        }
        val detailActions = ArrayList<com.openmausbot.android.OmbScaffoldAction>()
        detailActions.add(com.openmausbot.android.OmbScaffoldAction(R.drawable.ic_more, str(host, R.string.surfaces_screens_title)) {
            showRoomMenu(host, room)
        })
        if (selectedTab == 0) {
            detailActions.add(com.openmausbot.android.OmbScaffoldAction(R.drawable.ic_shell_you, str(host, R.string.surfaces_rooms_members)) {
                showMembers(host, room)
            })
        }
        scaffold?.setActions(detailActions)

        val page = OmbScaffold.page(ui) {
            if (selectedTab == 0) card(gapTopDp = 0) { card -> header(card, host, room) }
            raw(widgets(host).filterChips(
                listOf(
                    str(host, R.string.surfaces_rooms_tab_conversations),
                    str(host, R.string.surfaces_rooms_tab_goals),
                    str(host, R.string.surfaces_rooms_tab_bulletin),
                ),
                selectedTab,
            ) { index ->
                selectedTab = index
                invalidateRender()
                render(host, lastRooms)
                if (index == 1) loadGoals(host, room)
            })
            when (selectedTab) {
                0 -> {
                    if (room.threads.isNotEmpty()) {
                        card(gapTopDp = OmbSpace.L) { card ->
                            threadRows(host, room).forEachIndexed { index, row ->
                                if (index > 0) card.addView(ui.rowDivider())
                                card.addView(row)
                            }
                        }
                    }
                    raw(newThreadButton(host, room))
                }
                1 -> {
                    raw(goalContent(host, room))
                    if (goals == null && !goalsLoading && goalsError == null) {
                        host.activity.window.decorView.post { loadGoals(host, room) }
                    }
                }
                else -> {
                    card(gapTopDp = OmbSpace.L) { card ->
                        card.addView(ui.baseRow(
                            title = str(host, R.string.surfaces_rooms_tab_bulletin),
                            subtitle = null,
                            leading = ui.iconTile(R.drawable.ic_thread_pin, ui.theme.colors.accentText),
                            onClick = null,
                        ))
                        card.addView(ui.rowDivider())
                        val description = room.bulletin.ifBlank { room.description }
                        card.addView(widgetText(
                            host,
                            description.ifBlank { str(host, R.string.surfaces_rooms_no_description) },
                            faint = description.isBlank(),
                        ))
                    }
                    if (room.threads.isNotEmpty()) {
                        section(str(host, R.string.surfaces_rooms_recent_activity), threadRows(host, room))
                    }
                }
            }
        }
        return page
    }

    private fun newThreadButton(host: OmbPageHost, room: SurfacesApi.Room): View {
        return com.openmausbot.android.OmbM3Components.button(
            host.activity,
            host.theme,
            str(host, R.string.surfaces_rooms_new_thread),
        ) { createThread(host, room) }.apply {
            isEnabled = !creatingThread
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                host.ui.dp(52),
            ).apply { topMargin = host.ui.dp(OmbSpace.L) }
        }
    }

    private fun goalContent(host: OmbPageHost, room: SurfacesApi.Room): View {
        val ui = host.ui
        val widgets = widgets(host)
        if (goalsLoading && goals == null) return widgets.loadingPage(str(host, R.string.surfaces_loading), 2)
        goalsError?.let { error ->
            return widgets.errorState(str(host, R.string.surfaces_error_title), error, str(host, R.string.surfaces_retry)) {
                loadGoals(host, room, force = true)
            }
        }
        val items = goals.orEmpty()
        if (items.isEmpty()) {
            return widgets.emptyState(
                OmbIllustration.DATA,
                str(host, R.string.surfaces_rooms_no_goals),
                str(host, R.string.surfaces_rooms_no_goals_hint),
            )
        }
        return LinearLayout(host.activity).apply {
            orientation = LinearLayout.VERTICAL
            items.forEachIndexed { index, goal ->
                val card = ui.card(if (index == 0) OmbSpace.L else OmbSpace.M)
                val status = when (goal.status) {
                    "working" -> str(host, R.string.surfaces_rooms_goal_working)
                    "completed" -> str(host, R.string.surfaces_rooms_goal_completed)
                    "needs-input", "blocked" -> str(host, R.string.surfaces_rooms_goal_attention)
                    "failed" -> str(host, R.string.surfaces_run_failed)
                    else -> str(host, R.string.surfaces_rooms_goal_stopped)
                }
                val tone = when (goal.status) {
                    "working" -> Tone.ACCENT
                    "completed" -> Tone.SUCCESS
                    "needs-input", "blocked" -> Tone.WARNING
                    "failed" -> Tone.DANGER
                    else -> Tone.NEUTRAL
                }
                card.addView(ui.baseRow(
                    title = goal.goal,
                    subtitle = buildString {
                        if (goal.coordinatorName.isNotBlank()) append(goal.coordinatorName)
                        if (goal.maxTurns > 0) {
                            if (isNotEmpty()) append(" · ")
                            append(str(host, R.string.surfaces_rooms_goal_turns, goal.turnCount, goal.maxTurns))
                        }
                    },
                    leading = ui.iconTile(R.drawable.ic_goal, ui.theme.colors.accentText),
                    trailing = ui.statusPill(status, tone),
                    onClick = { openThread(host, room, goal.threadId) },
                ))
                if (goal.maxTurns > 0) {
                    card.addView(android.widget.ProgressBar(
                        host.activity,
                        null,
                        android.R.attr.progressBarStyleHorizontal,
                    ).apply {
                        max = goal.maxTurns
                        progress = goal.turnCount.coerceIn(0, goal.maxTurns)
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ui.dp(6),
                        ).apply {
                            marginStart = ui.dp(OmbSpace.L)
                            marginEnd = ui.dp(OmbSpace.L)
                            bottomMargin = ui.dp(OmbSpace.M)
                        }
                    })
                }
                if (goal.detail.isNotBlank()) card.addView(widgetText(host, goal.detail, faint = true))
                addView(card)
            }
        }
    }

    private fun header(card: LinearLayout, host: OmbPageHost, room: SurfacesApi.Room) {
        val ui = host.ui
        val head = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.S))
        }
        head.addView(ui.iconTile(R.drawable.ic_surface_rooms, ui.theme.colors.accentText))
        val column = LinearLayout(host.activity).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            setPadding(ui.dp(OmbSpace.M), 0, 0, 0)
        }
        column.addView(ui.text(room.name, ui.theme.type.titleSmall, ui.theme.colors.label))
        column.addView(
            ui.text(
                buildString {
                    append(
                        host.activity.resources.getQuantityString(
                            R.plurals.surfaces_rooms_member_count,
                            room.memberNames.size,
                            room.memberNames.size,
                        ),
                    )
                    append(" · ")
                    append(host.activity.resources.getQuantityString(R.plurals.surfaces_rooms_threads, room.threadCount, room.threadCount))
                },
                ui.theme.type.footnote,
                ui.theme.colors.sublabel,
            ),
        )
        head.addView(column)
        head.addView(
            ui.statusPill(
                when {
                    room.working -> str(host, R.string.surfaces_inbox_state_working)
                    room.unread -> str(host, R.string.surfaces_inbox_state_unread)
                    else -> str(host, R.string.surfaces_inbox_state_read)
                },
                when {
                    room.working -> Tone.WARNING
                    room.unread -> Tone.ACCENT
                    else -> Tone.NEUTRAL
                },
            ),
        )
        card.addView(head)
    }

    private fun widgetText(host: OmbPageHost, text: String, faint: Boolean = false): View {
        val ui = host.ui
        return ui.text(
            text,
            ui.theme.type.body,
            if (faint) ui.theme.colors.faint else ui.theme.colors.label,
            maxLines = 0,
        ).apply {
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.M), ui.dp(OmbSpace.L), ui.dp(OmbSpace.M))
            setLineSpacing(ui.dp(3).toFloat(), 1f)
        }
    }

    private fun threadRows(host: OmbPageHost, room: SurfacesApi.Room): List<View> {
        val ui = host.ui
        return room.threads.map { thread ->
            ui.baseRow(
                title = thread.title,
                subtitle = buildString {
                    append(SurfacesApi.relativeTime(host.activity, thread.updatedAt))
                    if (thread.unread) append(" · ").append(str(host, R.string.surfaces_inbox_state_unread))
                    if (thread.working) append(" · ").append(str(host, R.string.surfaces_inbox_state_working))
                },
                leading = ui.statusDot(
                    if (thread.working) Tone.WARNING else if (thread.unread) Tone.ACCENT else Tone.NEUTRAL,
                    8,
                ),
                trailing = ui.chevron(),
                onClick = { openThread(host, room, thread.threadId) },
            )
        }
    }

    private fun memberRows(host: OmbPageHost, room: SurfacesApi.Room): List<View> {
        val ui = host.ui
        if (room.memberNames.isEmpty()) {
            return listOf(
                ui.baseRow(
                    title = str(host, R.string.surfaces_rooms_members_none),
                    subtitle = null,
                    onClick = null,
                ),
            )
        }
        return room.memberNames.map { name ->
            ui.navigationRowLeading(
                leading = ui.identityTile(initialsOf(name), null),
                title = name,
                subtitle = str(host, R.string.surfaces_rooms_member_subtitle),
                trailing = null,
                onClick = null,
            )
        }
    }

    private fun actionRows(host: OmbPageHost, room: SurfacesApi.Room, before: () -> Unit = {}): List<View> {
        val ui = host.ui
        val rows = ArrayList<View>()
        rows.add(
            ui.linkRow(
                title = str(host, R.string.surfaces_refresh),
                leading = ui.iconTile(R.drawable.ic_settings_refresh),
                trailing = null,
            ) {
                before()
                refresh(host)
            },
        )
        rows.add(
            ui.linkRow(
                title = str(host, R.string.surfaces_rooms_open),
                subtitle = str(host, R.string.surfaces_rooms_open_hint),
                leading = ui.iconTile(R.drawable.ic_chat_send, ui.theme.colors.accentText),
                trailing = null,
            ) {
                before()
                openThread(host, room, room.threadId)
            },
        )
        rows.add(
            ui.linkRow(
                title = str(host, R.string.surfaces_rooms_mark_read),
                leading = ui.iconTile(R.drawable.ic_check),
                trailing = null,
            ) {
                before()
                markRead(host, room)
            },
        )
        rows.add(
            ui.linkRow(
                title = str(host, R.string.surfaces_rooms_delete),
                subtitle = str(host, R.string.surfaces_rooms_delete_hint),
                leading = ui.iconTile(R.drawable.ic_thread_delete, ui.theme.colors.danger),
                trailing = null,
            ) {
                before()
                ConfirmSheet(
                    str(host, R.string.surfaces_rooms_delete),
                    str(host, R.string.surfaces_rooms_delete_confirm, room.name),
                    str(host, R.string.surfaces_delete),
                ) { delete(host, room) }.show(host)
            },
        )
        return rows
    }

    private fun showRoomMenu(host: OmbPageHost, room: SurfacesApi.Room) {
        var controller: com.openmausbot.android.OmbSheetController? = null
        controller = host.openSheet(
            com.openmausbot.android.OmbSheetConfig(
                room.name,
                com.openmausbot.android.OmbSheetDetent.HALF,
            ),
        ) { _ ->
            com.openmausbot.android.OmbSheet.page(host.ui) { column ->
                val card = host.ui.card(OmbSpace.S)
                actionRows(host, room) { controller?.close() }.forEachIndexed { index, row ->
                    if (index > 0) card.addView(host.ui.rowDivider())
                    card.addView(row)
                }
                column.addView(card)
            }
        }
    }

    private fun showMembers(host: OmbPageHost, room: SurfacesApi.Room) {
        host.openSheet(
            com.openmausbot.android.OmbSheetConfig(
                str(host, R.string.surfaces_rooms_members),
                com.openmausbot.android.OmbSheetDetent.HALF,
            ),
        ) { _ ->
            com.openmausbot.android.OmbSheet.page(host.ui) { column ->
                val card = host.ui.card(OmbSpace.S)
                memberRows(host, room).forEachIndexed { index, row ->
                    if (index > 0) card.addView(host.ui.rowDivider())
                    card.addView(row)
                }
                column.addView(card)
            }
        }
    }

    private fun loadGoals(host: OmbPageHost, room: SurfacesApi.Room, force: Boolean = false) {
        if (goalsLoading) return
        goalsLoading = true
        goalsError = null
        scope?.launch {
            try {
                goals = SurfacesActions.roomGoals(host.activity, room)
            } catch (error: Throwable) {
                goalsError = error.message ?: error.javaClass.simpleName
            } finally {
                goalsLoading = false
                invalidateRender()
                currentRoom()?.let { current -> render(host, lastRooms) }
            }
        }
    }

    private fun createThread(host: OmbPageHost, room: SurfacesApi.Room) {
        if (creatingThread) return
        creatingThread = true
        invalidateRender()
        render(host, lastRooms)
        scope?.launch {
            val result = SurfacesActions.createRoomThread(host.activity, room.id)
            creatingThread = false
            if (!result.ok) {
                host.toast("${str(host, R.string.surfaces_action_failed)}: ${result.error}")
            } else {
                host.toast(str(host, R.string.surfaces_rooms_thread_created))
            }
            SurfacesState.refreshRooms(force = true)
            invalidateRender()
            render(host, lastRooms)
            val threadId = result.body?.optJSONObject("task")?.optString("threadId").orEmpty()
            if (result.ok && threadId.isNotBlank()) openThread(host, room, threadId)
        }
    }

    private fun openThread(host: OmbPageHost, room: SurfacesApi.Room, threadId: String?) {
        val pageScope = scope ?: return
        val target = threadId?.takeIf { it.isNotBlank() } ?: room.threadId
        pageScope.launch {
            SurfacesActions.markRoomRead(host.activity, room.id, target)
            SurfacesState.refreshRooms(force = true)
            host.surfaceHost?.openThread(room.memberIds.firstOrNull(), target, room.id)
        }
    }

    private fun markRead(host: OmbPageHost, room: SurfacesApi.Room) {
        val pageScope = scope ?: return
        pageScope.launch {
            val ok = SurfacesActions.markRoomRead(host.activity, room.id, null)
            if (ok) {
                SurfacesState.refreshRooms(force = true)
                host.toast(str(host, R.string.surfaces_inbox_marked_read))
            } else {
                host.toast(str(host, R.string.surfaces_action_failed))
            }
        }
    }

    private fun delete(host: OmbPageHost, room: SurfacesApi.Room) {
        val pageScope = scope ?: return
        pageScope.launch {
            val result = SurfacesActions.deleteRoom(host.activity, room.id)
            if (result.ok) {
                SurfacesState.refreshRooms(force = true)
                SurfacesState.refreshInbox(force = true)
                host.toast(str(host, R.string.surfaces_rooms_deleted))
                host.dispatchBack()
            } else {
                host.toast(result.error ?: str(host, R.string.surfaces_action_failed))
            }
        }
    }

    private fun initialsOf(name: String): String {
        val words = name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return "?"
        if (words.size == 1) return words[0].take(1).uppercase()
        return (words[0].take(1) + words[1].take(1)).uppercase()
    }
}
