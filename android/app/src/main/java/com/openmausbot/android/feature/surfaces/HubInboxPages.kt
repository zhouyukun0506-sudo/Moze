package com.openmausbot.android.feature.surfaces

import com.openmausbot.android.SurfacesPages
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbScaffold
import com.openmausbot.android.OmbScaffoldAction
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbUi
import com.openmausbot.android.R
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.Tone
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.Resource
import com.openmausbot.android.core.ui.countBadge
import com.openmausbot.android.core.ui.heroLine
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/**
 * The "All screens" hub: one grouped card with every native surface plus the
 * appearance switch and the web fallback. It is the root page when the activity
 * is opened without a specific surface (the web app's "All screens" row), and a
 * normal pushable page inside the shell.
 */
class HubPage : SurfacePage() {

    override val id: String = SurfacesPages.HUB
    override val title: CharSequence? = null

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_hub_title),
            listOf(
                refreshAction(host) {
                    SurfacesState.refreshEverything(force = true)
                    host.toast(str(host, R.string.surfaces_refreshing))
                },
                OmbScaffoldAction(
                    R.drawable.ic_settings_appearance,
                    str(host, R.string.surfaces_appearance_title),
                ) { AppearanceSheet(this).show(host) },
            ),
        )
        render(host)
        return shell.root
    }

    private fun render(host: OmbPageHost) {
        val ui = host.ui
        val unread = AppState.botsFlow.value.data?.unreadCount ?: 0
        val rows = listOf(
            ui.navigationRow(
                R.drawable.ic_surface_inbox,
                str(host, R.string.surfaces_inbox_title),
                str(host, R.string.surfaces_inbox_subtitle),
                trailing = if (unread > 0) ui.countBadge(unread) else null,
            ) { host.surfaceHost?.openSurface(SurfacesPages.INBOX) },
            ui.navigationRow(
                R.drawable.ic_surface_rooms,
                str(host, R.string.surfaces_rooms_title),
                str(host, R.string.surfaces_rooms_subtitle),
            ) { host.surfaceHost?.openSurface(SurfacesPages.ROOMS) },
            ui.navigationRow(
                R.drawable.ic_surface_routines,
                str(host, R.string.surfaces_routines_title),
                str(host, R.string.surfaces_routines_subtitle),
            ) { host.surfaceHost?.openSurface(SurfacesPages.ROUTINES) },
            ui.navigationRow(
                R.drawable.ic_surface_files,
                str(host, R.string.surfaces_files_title),
                str(host, R.string.surfaces_files_subtitle),
            ) { host.surfaceHost?.openSurface(SurfacesPages.FILES) },
            ui.navigationRow(
                R.drawable.ic_surface_usage,
                str(host, R.string.surfaces_usage_title),
                str(host, R.string.surfaces_usage_subtitle),
            ) { host.surfaceHost?.openSurface(SurfacesPages.USAGE) },
        )
        val page = OmbScaffold.page(ui) {
            section(null, rows)
            caption(str(host, R.string.surfaces_hub_note))
        }
        show(page)
    }
}

/**
 * Inbox: every bot and room conversation the person can act on, plus the
 * server's own Inbox rows for questions and approvals.
 *
 * Data: [AppState.threadsFlow] for bot conversations (same snapshot as Home,
 * zero extra requests), [SurfacesState.roomsFlow] for room conversations and
 * [SurfacesState.inboxFlow] for the needs-you rows. Filters are local UI state;
 * opening a thread marks it read first, the one write this page performs.
 */
class InboxPage : StatefulSurfacePage() {

    override val id: String = SurfacesPages.INBOX
    override val title: CharSequence? = null

    private var filter = 0
    private var lastInbox: Resource<SurfacesApi.InboxData> = Resource()
    private var lastConversations: Resource<List<Conversation>> = Resource()
    private var markingAll = false

    override fun createView(host: OmbPageHost): View {
        val shell = buildScaffold(
            host,
            str(host, R.string.surfaces_inbox_title),
            listOf(
                OmbScaffoldAction(R.drawable.ic_check, str(host, R.string.surfaces_inbox_mark_all_read)) {
                    markAllRead(host)
                },
                menuAction(host),
            ),
        )
        render(host, lastInbox, lastConversations)
        val pageScope = startScope()
        pageScope.launch {
            combine(SurfacesState.inboxFlow, SurfacesState.conversationsFlow) { inbox, conversations ->
                inbox to conversations
            }.collect { (inbox, conversations) ->
                lastInbox = inbox
                lastConversations = conversations
                render(host, inbox, conversations)
            }
        }
        return shell.root
    }

    private fun refresh(host: OmbPageHost) {
        SurfacesState.refreshEverything(force = true)
        host.toast(str(host, R.string.surfaces_refreshing))
    }

    private fun render(
        host: OmbPageHost,
        inbox: Resource<SurfacesApi.InboxData>,
        conversations: Resource<List<Conversation>>,
    ) {
        val signature = Triple(inbox, conversations, filter)
        renderIfChanged(host, signature) { buildPage(host, inbox, conversations) }
    }

    private fun buildPage(
        host: OmbPageHost,
        inbox: Resource<SurfacesApi.InboxData>,
        conversations: Resource<List<Conversation>>,
    ): View {
        val ui = host.ui
        val widgets = widgets(host)
        val inboxData = inbox.data
        val all = conversations.data
        val error = conversations.error ?: inbox.error
        val loading = (conversations.data == null && conversations.loading) ||
            (inbox.data == null && inbox.loading)

        if (all == null && inboxData == null) {
            if (error != null) {
                return LinearLayout(host.activity).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.S), ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.PAGE_BOTTOM))
                    addView(
                        widgets.errorState(
                            str(host, R.string.surfaces_error_title),
                            error,
                            str(host, R.string.surfaces_retry),
                        ) { refresh(host) },
                    )
                }
            }
            if (loading) return widgets.loadingPage(str(host, R.string.surfaces_loading), 4)
        }

        val conversationList = all.orEmpty()
        val waiting = inboxData?.needsYou.orEmpty()
        val filteredWaiting = when (filter) {
            1 -> waiting.filter { it.unread }
            2 -> emptyList()
            else -> waiting
        }
        val filtered = when (filter) {
            1 -> conversationList.filter { it.unread }
            2 -> conversationList.filter { it.working }
            else -> conversationList
        }

        return OmbScaffold.page(ui) {
            raw(widgets.filterChips(
                listOf(
                    str(host, R.string.surfaces_inbox_filter_all),
                    str(host, R.string.surfaces_inbox_filter_unread),
                    str(host, R.string.surfaces_inbox_filter_working),
                ),
                filter,
            ) { index ->
                filter = index
                resetScroll()
                invalidateRender()
                render(host, lastInbox, lastConversations)
            })
            if (error != null && (conversationList.isNotEmpty() || waiting.isNotEmpty())) {
                raw(widgets.inlineError(error, str(host, R.string.surfaces_retry)) { refresh(host) })
            }
            if (filteredWaiting.isNotEmpty()) {
                raw(sectionHeading(host, str(host, R.string.surfaces_inbox_summary), filteredWaiting.size))
                card(gapTopDp = 0) { card ->
                    waitingRows(host, filteredWaiting).forEachIndexed { index, row ->
                        if (index > 0) card.addView(ui.rowDivider())
                        card.addView(row)
                    }
                }
            }
            if (filtered.isNotEmpty()) {
                raw(sectionHeading(host, str(host, R.string.surfaces_inbox_conversations)))
                card(gapTopDp = 0) { card ->
                    conversationRows(host, filtered).forEachIndexed { index, row ->
                        if (index > 0) card.addView(ui.rowDivider())
                        card.addView(row)
                    }
                }
            }
            if (filteredWaiting.isEmpty() && filtered.isEmpty() && all != null) {
                if (filter != 0 && (conversationList.isNotEmpty() || waiting.isNotEmpty())) {
                    raw(widgets.emptyState(
                        OmbIllustration.SEARCH,
                        str(host, R.string.surfaces_inbox_filter_empty_title),
                        str(host, R.string.surfaces_inbox_filter_empty_detail),
                        str(host, R.string.surfaces_inbox_filter_clear),
                    ) {
                        filter = 0
                        resetScroll()
                        invalidateRender()
                        render(host, lastInbox, lastConversations)
                    })
                } else {
                    raw(widgets.emptyState(
                        OmbIllustration.DATA,
                        str(host, R.string.surfaces_inbox_empty_title),
                        str(host, R.string.surfaces_inbox_empty_detail),
                    ))
                }
            }
        }
    }

    private fun sectionHeading(host: OmbPageHost, title: String, count: Int? = null): View {
        val ui = host.ui
        return LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = android.view.Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.XS), ui.dp(OmbSpace.XXL), ui.dp(OmbSpace.XS), ui.dp(OmbSpace.S))
            addView(ui.text(title, ui.theme.type.titleSmall, ui.theme.colors.label).apply {
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            })
            if (count != null) {
                addView(ui.text(
                    host.activity.getString(R.string.surfaces_inbox_waiting_count, count),
                    ui.theme.type.footnote,
                    ui.theme.colors.sublabel,
                ))
            }
        }
    }

    private fun waitingRows(host: OmbPageHost, rows: List<SurfacesApi.InboxRow>): List<View> {
        val ui = host.ui
        return rows.map { row ->
            ui.baseRow(
                title = row.title,
                subtitle = buildString {
                    append(row.fromName)
                    append(" · ")
                    append(SurfacesFormat.inboxKindLabel(host.activity, row.kind))
                    val relative = SurfacesApi.relativeTime(host.activity, row.at)
                    if (relative.isNotBlank()) append(" · ").append(relative)
                },
                leading = ui.iconTile(
                    if (row.kind.contains("approv", ignoreCase = true)) R.drawable.ic_check else R.drawable.ic_surface_inbox,
                    if (row.unread) ui.theme.colors.accentText else ui.theme.colors.sublabel,
                ),
                trailing = ui.statusPill(
                    SurfacesFormat.inboxKindLabel(host.activity, row.kind),
                    if (row.unread) Tone.WARNING else Tone.NEUTRAL,
                ),
                onClick = { openInboxRow(host, row) },
            ).apply {
                if (row.unread) {
                    setOnLongClickListener {
                        markRowReadOnly(host, row)
                        true
                    }
                }
            }
        }
    }

    private fun conversationRows(host: OmbPageHost, conversations: List<Conversation>): List<View> {
        val ui = host.ui
        return conversations.map { conversation ->
            val leading = if (conversation.isRoom) {
                ui.iconTile(R.drawable.ic_surface_rooms, if (conversation.unread) ui.theme.colors.accentText else ui.theme.colors.sublabel)
            } else {
                ui.identityTile(initialsOf(conversation.ownerName), null)
            }
            val trailing = LinearLayout(host.activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = android.view.Gravity.CENTER_VERTICAL
                if (conversation.unread) addView(ui.statusDot(Tone.ACCENT, 7))
                val relative = SurfacesApi.relativeTime(host.activity, conversation.updatedAt)
                if (relative.isNotBlank()) {
                    addView(ui.text(relative, ui.theme.type.footnote, ui.theme.colors.sublabel))
                }
            }
            ui.baseRow(
                title = conversation.ownerName,
                subtitle = buildString {
                    append(conversation.title)
                    val state = SurfacesFormat.conversationState(
                        host.activity,
                        conversation.unread,
                        conversation.working,
                    )
                    if (state.isNotBlank()) append(" · ").append(state)
                },
                leading = leading,
                trailing = trailing,
                onClick = { openConversation(host, conversation) },
            )
        }
    }

    private fun openInboxRow(host: OmbPageHost, row: SurfacesApi.InboxRow) {
        val pageScope = scope ?: return
        pageScope.launch {
            SurfacesActions.markInboxRowRead(host.activity, row.id)
            SurfacesState.refreshInbox(force = true)
            AppState.invalidateBots()
            AppState.refreshBots(force = true)
            host.surfaceHost?.openThread(row.botId, row.threadId)
        }
    }

    private fun markRowReadOnly(host: OmbPageHost, row: SurfacesApi.InboxRow) {
        val pageScope = scope ?: return
        pageScope.launch {
            SurfacesActions.markInboxRowRead(host.activity, row.id)
            SurfacesState.refreshInbox(force = true)
            host.toast(str(host, R.string.surfaces_inbox_marked_read))
        }
    }

    private fun openConversation(host: OmbPageHost, conversation: Conversation) {
        val pageScope = scope ?: return
        pageScope.launch {
            if (conversation.isRoom) {
                SurfacesActions.markRoomRead(host.activity, conversation.ownerId, conversation.threadId)
                SurfacesState.refreshRooms(force = true)
            } else {
                SurfacesActions.markThreadRead(host.activity, conversation.ownerId, conversation.threadId)
                AppState.invalidateBots()
                AppState.refreshBots(force = true)
            }
            val room = if (conversation.isRoom) {
                SurfacesState.roomsFlow.value.data?.firstOrNull { it.id == conversation.ownerId }
            } else {
                null
            }
            host.surfaceHost?.openThread(
                if (conversation.isRoom) room?.memberIds?.firstOrNull() else conversation.ownerId,
                conversation.threadId,
                if (conversation.isRoom) conversation.ownerId else null,
            )
        }
    }

    private fun markAllRead(host: OmbPageHost) {
        if (markingAll) return
        val pageScope = scope ?: return
        markingAll = true
        invalidateRender()
        render(host, lastInbox, lastConversations)
        pageScope.launch {
            val inboxCount = SurfacesActions.markAllInboxRead(host.activity)
            var threadCount = 0
            val conversations = lastConversations.data.orEmpty()
            for (conversation in conversations) {
                if (!conversation.unread) continue
                val ok = if (conversation.isRoom) {
                    SurfacesActions.markRoomRead(host.activity, conversation.ownerId, conversation.threadId) ||
                        SurfacesActions.markRoomRead(host.activity, conversation.ownerId, null)
                } else {
                    SurfacesActions.markThreadRead(host.activity, conversation.ownerId, conversation.threadId)
                }
                if (ok) threadCount++
            }
            markingAll = false
            SurfacesState.refreshEverything(force = true)
            host.toast(str(host, R.string.surfaces_inbox_marked_all, inboxCount + threadCount))
            invalidateRender()
            render(host, lastInbox, lastConversations)
        }
    }

    private fun initialsOf(name: String): String {
        val words = name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return "?"
        if (words.size == 1) return words[0].take(1).uppercase()
        return (words[0].take(1) + words[1].take(1)).uppercase()
    }
}
