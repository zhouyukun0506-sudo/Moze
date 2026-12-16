package com.openmausbot.android.feature.home

import android.graphics.Typeface
import android.text.format.DateFormat
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.annotation.DrawableRes
import com.openmausbot.android.HarnessPhase
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbMotion
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.OmbScaffold
import com.openmausbot.android.OmbScaffoldAction
import com.openmausbot.android.OmbScaffoldHost
import com.openmausbot.android.OmbUi
import com.openmausbot.android.OmbUiEmptyState
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbNavigator
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.models.BotSummary
import com.openmausbot.android.core.state.models.ThreadSummary
import com.openmausbot.android.core.ui.OmbScrollMemory
import com.openmausbot.android.core.ui.ShellFormat
import com.openmausbot.android.core.ui.countBadge
import com.openmausbot.android.feature.browser.BrowserRoute
import com.openmausbot.android.feature.chat.ChatPage
import com.openmausbot.android.feature.chat.NativeChatEntry
import com.openmausbot.android.feature.settings.SettingsRoute
import com.openmausbot.android.feature.settings.ShellAppearanceSheet
import com.openmausbot.android.feature.surfaces.SurfacesRoute
import com.openmausbot.android.feature.web.WebFallbackRoute
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Calendar
import java.util.Date
import java.util.Locale

/** FlClash-style Home: real bots first, compact status, recent conversations. */
class HomePage : OmbPage() {
    override val id = "home"
    override val showBack = false

    private var scaffold: OmbScaffoldHost? = null
    private var scope: CoroutineScope? = null
    private var collectJob: Job? = null
    private var host: OmbPageHost? = null
    private var pageHost: FrameLayout? = null
    private var rendered: HomeUiState? = null
    private var query = ""
    private var searchOpen = false
    private var searchFilter = 0
    private var messageHits: List<HomeSearch.Hit> = emptyList()
    private var messageHitsLoading = false
    private var savedScrollY = 0
    private var coldStartRetryJob: Job? = null

    override fun createView(host: OmbPageHost): View {
        this.host = host
        val ui = host.ui
        val shell = OmbScaffoldHost(host.activity, host.theme, onBack = null)
        scaffold = shell
        shell.setTitle(host.str(R.string.app_name))
        shell.setBackVisible(false)
        shell.setHairlineVisible(false)
        shell.setLeading(brandMark(ui))
        shell.setActions(listOf(
            OmbScaffoldAction(R.drawable.ic_settings_search, host.str(R.string.shell_search_hint)) {
                if (shell.isSearchVisible()) {
                    clearSearch(shell)
                } else {
                    openSearchBar(shell, host, autoFocus = true)
                }
                render(host)
            },
            OmbScaffoldAction(R.drawable.ic_shell_you, host.str(R.string.shell_you_title)) {
                ShellAccountSheet(host).show()
            },
        ))
        val content = FrameLayout(host.activity)
        pageHost = content
        shell.show(content)
        if (searchOpen || query.isNotBlank()) {
            openSearchBar(shell, host, autoFocus = false)
            if (query.isNotBlank()) shell.setSearchQuery(query)
        }
        val pageScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        scope = pageScope
        consumeDeepLinks(host)
        collectJob?.cancel()
        collectJob = pageScope.launch {
            HomeViewModel().observe(pageScope).collectLatest { state ->
                rendered = state
                render(host)
            }
        }
        return shell.root
    }

    override fun onBack(host: OmbPageHost): Boolean {
        val shell = scaffold ?: return false
        if (!shell.isSearchVisible()) return false
        clearSearch(shell)
        render(host)
        return true
    }

    private fun openSearchBar(shell: OmbScaffoldHost, host: OmbPageHost, autoFocus: Boolean) {
        searchOpen = true
        shell.setSearch(
            hint = host.str(R.string.shell_search_hint),
            autoFocus = autoFocus,
            onQuery = { value ->
                query = value
                messageHitsLoading = value.isNotBlank()
                if (value.isBlank()) messageHits = emptyList()
                render(host)
                if (value.isNotBlank()) {
                    val submitted = value
                    scope?.launch {
                        val hits = runCatching {
                            withContext(Dispatchers.IO) { HomeSearch.messages(host.activity, submitted) }
                        }.getOrElse { emptyList() }
                        if (query == submitted) {
                            messageHits = hits
                            messageHitsLoading = false
                            render(host)
                        }
                    }
                }
            },
        )
    }

    override fun onHidden() {
        savedScrollY = OmbScrollMemory.capture(pageHost?.getChildAt(0))
        super.onHidden()
    }

    override fun onDestroy() {
        savedScrollY = OmbScrollMemory.capture(pageHost?.getChildAt(0))
        collectJob?.cancel()
        collectJob = null
        scope?.cancel()
        scope = null
        pageHost = null
        scaffold = null
        host = null
        rendered = null
    }

    private fun clearSearch(shell: OmbScaffoldHost) {
        searchOpen = false
        query = ""
        messageHits = emptyList()
        messageHitsLoading = false
        shell.setSearchQuery("")
        shell.hideSearch()
    }

    private fun render(host: OmbPageHost, preserveScroll: Boolean = true) {
        val state = rendered ?: return
        val target = pageHost ?: return
        val currentScroll = OmbScrollMemory.capture(target.getChildAt(0))
        val previousScroll = if (preserveScroll) (if (currentScroll > 0) currentScroll else savedScrollY) else 0
        val ui = host.ui
        val page = OmbScaffold.page(ui) {
            val searching = query.isNotBlank()
            if (!searching) raw(statusLine(host, state))
            if (scaffold?.isSearchVisible() == true || searching) raw(searchSegments(host))
            if (state.showInitialLoading) {
                raw(sectionHeader(host, host.str(R.string.shell_bots)))
                raw(homeCard(ui).apply {
                    addView(ui.caption(host.str(R.string.shell_loading)).apply {
                        setPadding(ui.dp(16), ui.dp(24), ui.dp(16), ui.dp(24))
                    })
                })
            } else if (!state.hasBots && state.botsError == null && query.isBlank()) {
                raw(emptyBots(host))
            } else {
                val bots = state.bots.filter { botMatches(it, query) }
                val threads = state.bots.flatMap { it.threads }
                    .filter { threadMatches(it, query) }
                    .sortedByDescending { it.updatedAt }
                val searching = query.isNotBlank()
                val showBots = !searching || searchFilter == 0
                val showThreads = !searching || searchFilter == 1
                val showMessages = searching && searchFilter == 2
                if (showBots) {
                    raw(sectionHeader(host, host.str(R.string.shell_bots), showNew = true))
                    when {
                        state.botsError != null && state.bots.isEmpty() -> raw(homeCard(ui).apply {
                            addView(ui.caption(state.botsError).apply {
                                setPadding(ui.dp(16), ui.dp(20), ui.dp(16), ui.dp(20))
                            })
                        })
                        bots.isEmpty() && searching -> raw(searchEmpty(host))
                        bots.isNotEmpty() -> raw(homeCard(ui).apply {
                            bots.forEachIndexed { index, bot ->
                                if (index > 0) addView(ui.rowDivider())
                                addView(botRow(host, bot))
                            }
                        })
                    }
                }
                if (!searching) raw(compactEntries(host, state))
                if (showThreads) {
                    if (threads.isNotEmpty()) {
                        raw(sectionHeader(host, host.str(R.string.shell_recent)))
                        raw(homeCard(ui).apply {
                            val visible = if (searching) threads.take(20) else threads.take(4)
                            visible.forEachIndexed { index, thread ->
                                if (index > 0) addView(ui.rowDivider())
                                addView(threadRow(host, thread))
                            }
                        })
                    } else if (searching) {
                        raw(sectionHeader(host, host.str(R.string.shell_recent)))
                        raw(searchEmpty(host))
                    }
                }
                if (showMessages) {
                    raw(sectionHeader(
                        host,
                        host.str(R.string.shell_search_messages_section),
                        host.activity.getString(R.string.shell_results, messageHits.size),
                    ))
                    when {
                        messageHitsLoading -> raw(homeCard(ui).apply {
                            addView(ui.caption(host.str(R.string.shell_search_messages_loading)).apply {
                                setPadding(ui.dp(16), ui.dp(20), ui.dp(16), ui.dp(20))
                            })
                        })
                        messageHits.isEmpty() -> raw(searchEmpty(host, host.str(R.string.shell_search_messages_empty)))
                        else -> raw(homeCard(ui).apply {
                            messageHits.forEachIndexed { index, hit ->
                                if (index > 0) addView(ui.rowDivider())
                                addView(messageHitRow(host, hit))
                            }
                        })
                    }
                }
            }
        }
        target.removeAllViews()
        target.addView(page, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        OmbScrollMemory.restore(page, previousScroll)
        scheduleColdStartRetry(target, state)
    }

    private fun scheduleColdStartRetry(target: FrameLayout, state: HomeUiState) {
        val loaded = state.botsError == null && !state.loading &&
            AppState.botsFlow.value.data != null
        if (loaded) {
            coldStartRetryJob?.cancel()
            coldStartRetryJob = null
            return
        }
        if (coldStartRetryJob?.isActive == true) return
        coldStartRetryJob = scope?.launch {
            repeat(30) {
                delay(2_000L)
                if (!isActive || pageHost !== target) return@launch
                val current = rendered
                if (current != null && current.botsError == null && !current.loading &&
                    AppState.botsFlow.value.data != null
                ) {
                    return@launch
                }
                AppState.refreshBots(force = true)
                AppState.refreshConfig(force = true)
            }
        }
    }

    private fun statusLine(host: OmbPageHost, state: HomeUiState): View {
        val ui = host.ui
        val running = state.server.phase == HarnessPhase.READY
        val row = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(4), ui.dp(6), ui.dp(4), ui.dp(12))
            contentDescription = host.str(R.string.shell_status_detail)
            isClickable = true
            isFocusable = true
            foreground = ui.ripple(OmbRadius.CONTROL)
            setOnClickListener { SettingsRoute.open(host.activity, "devices") }
            installPressFeedback(this)
        }
        row.addView(View(host.activity).apply {
            background = ui.rounded(if (running) ui.theme.colors.success else ui.theme.colors.danger, OmbRadius.PILL)
            layoutParams = LinearLayout.LayoutParams(ui.dp(8), ui.dp(8)).apply { marginEnd = ui.dp(10) }
        })
        row.addView(ui.text(
            host.str(if (running) R.string.shell_status_local_running else R.string.shell_status_local_offline),
            ui.theme.type.footnote,
            ui.theme.colors.sublabel,
        ).apply { layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f) })
        row.addView(ui.text(
            host.activity.getString(R.string.shell_hero_engines, state.config.engines) + "  ›",
            ui.theme.type.mono(12f),
            ui.theme.colors.sublabel,
        ))
        return row
    }

    private fun sectionHeader(
        host: OmbPageHost,
        title: String,
        trailing: String? = null,
        showNew: Boolean = false,
    ): View {
        val ui = host.ui
        val row = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(4), ui.dp(12), 0, ui.dp(10))
        }
        row.addView(ui.text(title, ui.theme.type.title, ui.theme.colors.label).apply {
            typeface = Typeface.create(Typeface.SANS_SERIF, 700, false)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        })
        if (trailing != null) {
            row.addView(ui.text(trailing, ui.theme.type.mono(11f), ui.theme.colors.faint).apply {
                setPadding(0, 0, ui.dp(8), 0)
            })
        }
        if (showNew) {
            row.addView(OmbM3Components.button(
                host.activity,
                ui.theme,
                host.str(R.string.shell_new_bot_short),
                tone = OmbButtonTone.TONAL,
                iconRes = R.drawable.ic_add,
                heightDp = 40,
                cornerRadiusDp = OmbRadius.PILL,
            ) { NewBotSheet(host).show() })
        }
        return row
    }

    private fun botRow(host: OmbPageHost, bot: BotSummary): View {
        val ui = host.ui
        val latest = bot.latestThread
        val subtitle = latest?.title?.takeIf { it.isNotBlank() }
            ?: bot.description.takeIf { it.isNotBlank() }
            ?: host.str(if (bot.working) R.string.shell_bot_working else R.string.shell_bot_idle)
        val unread = maxOf(bot.threads.count { it.unread }, if (bot.unread) 1 else 0)
        val trailing = LinearLayout(host.activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.END
            minimumWidth = ui.dp(72)
            setPadding(ui.dp(8), 0, 0, 0)
        }
        val timestamp = maxOf(bot.lastActivityAt, latest?.updatedAt ?: 0L)
        if (timestamp > 0) {
            trailing.addView(ui.text(homeTime(host, timestamp), ui.theme.type.mono(11f), ui.theme.colors.faint))
        }
        if (unread > 0) {
            trailing.addView(ui.countBadge(unread).apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    gravity = Gravity.END
                    topMargin = ui.dp(5)
                }
            })
        }
        return ui.linkRow(bot.name, subtitle, ui.identityTile(bot.initials, bot.colorName), trailing) { openBot(host, bot) }
    }

    private fun threadRow(host: OmbPageHost, thread: ThreadSummary): View {
        val ui = host.ui
        return ui.linkRow(
            thread.title.ifBlank { host.str(R.string.shell_thread_untitled) },
            null,
            ui.icon(R.drawable.ic_workspace_chat, ui.theme.colors.sublabel),
            if (thread.updatedAt > 0) ui.text(homeTime(host, thread.updatedAt), ui.theme.type.mono(11f), ui.theme.colors.faint) else null,
        ) { openThread(host, thread) }
    }

    private fun messageHitRow(host: OmbPageHost, hit: HomeSearch.Hit): View = host.ui.linkRow(
        hit.title.ifBlank { host.str(R.string.shell_search_messages_hit) },
        hit.snippet,
        host.ui.icon(R.drawable.ic_workspace_chat, host.ui.theme.colors.sublabel),
        null,
    ) {
        val highlight = query.trim().ifBlank { hit.snippet.trim() }
        if (hit.botId.isNotBlank() && !NativeChatEntry.open(
                host.activity,
                hit.botId,
                hit.threadId,
                highlight = highlight,
                messageId = hit.messageId.takeIf { it.isNotBlank() },
            )
        ) {
            WebFallbackRoute.openThread(host.activity, hit.botId, hit.threadId)
        }
    }

    private fun compactEntries(host: OmbPageHost, state: HomeUiState): View {
        val ui = host.ui
        val row = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, ui.dp(16), 0, 0)
        }
        row.addView(compactEntry(host, R.drawable.ic_surface_inbox, host.str(R.string.shell_pending_entry), state.unreadCount.toString()) {
            SurfacesRoute.open(host.activity, SurfacesRoute.INBOX)
        }, LinearLayout.LayoutParams(0, ui.dp(64), 1f).apply { marginEnd = ui.dp(6) })
        row.addView(compactEntry(host, R.drawable.ic_surface_usage, host.str(R.string.shell_today_usage), ShellFormat.tokens(state.todayUsage.totalTokens)) {
            SurfacesRoute.open(host.activity, SurfacesRoute.USAGE)
        }, LinearLayout.LayoutParams(0, ui.dp(64), 1f).apply { marginStart = ui.dp(6) })
        return row
    }

    private fun compactEntry(host: OmbPageHost, @DrawableRes icon: Int, label: String, value: String, onClick: () -> Unit): View {
        val ui = host.ui
        val row = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = ui.rounded(ui.theme.colors.surfaceRaised, OmbRadius.XL)
            foreground = ui.ripple(OmbRadius.XL)
            setPadding(ui.dp(16), 0, ui.dp(12), 0)
            isClickable = true
            isFocusable = true
            contentDescription = "$label $value"
            setOnClickListener { onClick() }
            installPressFeedback(this)
        }
        row.addView(ui.icon(icon, ui.theme.colors.sublabel).apply {
            layoutParams = LinearLayout.LayoutParams(ui.dp(22), ui.dp(22)).apply { marginEnd = ui.dp(10) }
        })
        row.addView(ui.text(label, ui.theme.type.footnote, ui.theme.colors.sublabel).apply {
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        })
        row.addView(ui.text(value, ui.theme.type.mono(14f), ui.theme.colors.label).apply {
            maxLines = 1
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { marginStart = ui.dp(8) }
        })
        return row
    }

    private fun searchSegments(host: OmbPageHost): View {
        val ui = host.ui
        val group = com.openmausbot.android.OmbM3Components.segmentedGroup(host.activity, ui.theme).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                topMargin = ui.dp(4)
                bottomMargin = ui.dp(12)
            }
        }
        val labels = listOf(host.str(R.string.shell_filter_bots), host.str(R.string.shell_filter_threads), host.str(R.string.shell_filter_messages))
        val ids = labels.mapIndexed { index, label ->
            val id = View.generateViewId()
            val button = com.openmausbot.android.OmbM3Components.segmentButton(host.activity, ui.theme, label, heightDp = 40).apply {
                this.id = id
                isChecked = index == searchFilter
            }
            group.addView(button, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            id
        }
        group.check(ids[searchFilter.coerceIn(0, ids.lastIndex)])
        group.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (!isChecked) return@addOnButtonCheckedListener
            val index = ids.indexOf(checkedId)
            if (index >= 0 && searchFilter != index) {
                searchFilter = index
                render(host)
            }
        }
        return group
    }

    private fun emptyBots(host: OmbPageHost): View = OmbUiEmptyState(host.ui).build(
        OmbIllustration.DATA,
        host.str(R.string.shell_empty_bots_title),
        host.str(R.string.shell_empty_bots_body),
        host.str(R.string.shell_new_bot_title),
        { NewBotSheet(host).show() },
    ).apply { setPadding(0, host.ui.dp(48), 0, host.ui.dp(24)) }

    private fun searchEmpty(host: OmbPageHost, message: String? = null): View = OmbUiEmptyState(host.ui).build(
        OmbIllustration.SEARCH,
        message ?: host.str(R.string.shell_no_search_results),
        "",
        compact = true,
    )

    private fun homeCard(ui: OmbUi): OmbM3Components.OmbCardView = ui.card().apply {
        radius = ui.dp(OmbRadius.XL).toFloat()
        cardElevation = 0f
    }

    private fun brandMark(ui: OmbUi): View = TextView(ui.context).apply {
        text = "∞"
        textSize = 25f
        gravity = Gravity.CENTER
        setTextColor(ui.theme.colors.accentInk)
        typeface = Typeface.create(Typeface.SANS_SERIF, 700, false)
        background = ui.rounded(ui.theme.colors.accent, 14)
        layoutParams = LinearLayout.LayoutParams(ui.dp(40), ui.dp(40)).apply {
            marginStart = ui.dp(12)
        }
    }

    private fun openBot(host: OmbPageHost, bot: BotSummary) = openBot(host.navigator, host, bot)

    private fun openThread(host: OmbPageHost, thread: ThreadSummary) {
        if (!NativeChatEntry.open(host.activity, thread.botId, thread.threadId)) {
            WebFallbackRoute.openThread(host.activity, thread.botId, thread.threadId)
        }
    }

    private fun homeTime(host: OmbPageHost, at: Long): String {
        val now = Calendar.getInstance()
        val value = Calendar.getInstance().apply { timeInMillis = at }
        return if (now.get(Calendar.YEAR) == value.get(Calendar.YEAR) && now.get(Calendar.DAY_OF_YEAR) == value.get(Calendar.DAY_OF_YEAR)) {
            java.text.SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(at))
        } else ShellFormat.relativeTime(host.activity, at)
    }

    private fun installPressFeedback(view: View) {
        view.setOnTouchListener { target, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    target.animate().cancel()
                    target.animate().scaleX(0.985f).scaleY(0.985f).setDuration(OmbMotion.FAST_MS).start()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> target.animate().scaleX(1f).scaleY(1f).setDuration(OmbMotion.FAST_MS).start()
            }
            false
        }
    }

    private fun consumeDeepLinks(host: OmbPageHost) {
        pendingPage?.let { page ->
            pendingPage = null
            when (page) {
                "appearance" -> ShellAppearanceSheet(host).show(host::onAppearanceChanged)
                "settings" -> SettingsRoute.open(host.activity)
                "design-system" -> SettingsRoute.open(host.activity, "design-system")
                "surfaces", "inbox" -> SurfacesRoute.open(host.activity, SurfacesRoute.INBOX)
                "browser" -> BrowserRoute.open(host.activity)
                else -> WebFallbackRoute.open(host.activity)
            }
        }
        if (pendingMenu) {
            pendingMenu = false
            ShellAccountSheet(host).show()
        }
        if (pendingNewBot) {
            pendingNewBot = false
            val prefill = pendingNewBotName
            val delete = pendingDeleteBot
            pendingNewBotName = null
            pendingDeleteBot = false
            if (prefill == null && !delete) NewBotSheet(host).show() else WebFallbackRoute.open(host.activity)
        }
    }

    companion object {
        @JvmStatic @Volatile var pendingPage: String? = null
        @JvmStatic @Volatile var pendingMenu = false
        @JvmStatic @Volatile var pendingNewBot = false
        @JvmStatic @Volatile var pendingNewBotName: String? = null
        @JvmStatic @Volatile var pendingDeleteBot = false

        @JvmStatic
        fun openBot(navigator: OmbNavigator, host: OmbPageHost, bot: BotSummary) {
            if (!NativeChatEntry.open(host.activity, bot.id, bot.latestThread?.threadId ?: bot.threadId)) {
                navigator.push(ChatPage(bot.id), host)
            }
        }
    }
}

private fun botMatches(bot: BotSummary, query: String): Boolean {
    if (query.isBlank()) return true
    val q = query.trim()
    return bot.name.contains(q, true) || bot.description.contains(q, true) ||
        bot.modelLabel?.contains(q, true) == true || bot.threads.any { it.title.contains(q, true) }
}

private fun threadMatches(thread: ThreadSummary, query: String): Boolean =
    query.isBlank() || thread.title.contains(query.trim(), true) || thread.botName.contains(query.trim(), true)
