package com.openmausbot.android.feature.chat

import android.content.res.ColorStateList
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ProgressBar
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbScaffold
import com.openmausbot.android.OmbScaffoldHost
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.OmbUiEmptyState
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.dispatchBack
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.models.BotSummary
import com.openmausbot.android.core.ui.ShellFormat
import com.openmausbot.android.core.ui.accentButton
import com.openmausbot.android.core.ui.outlineButton
import com.openmausbot.android.feature.web.WebFallbackRoute
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch

/**
 * The shell's native chat page for one bot — wave 1's bridge to the live chat.
 *
 * This wave does not re-implement the conversation: the WebView still owns
 * messages, streaming, attachments and the composer, and the chat-native wave
 * is building `feature.chat.ChatNativeActivity` beside it. What this page does
 * is prove the shell's page flow and remove the dead end:
 *
 *  - it shows the bot's identity, presence, model and recent threads from the
 *    same [AppState] snapshot Home used (no second fetch);
 *  - "Open chat" hands over to the existing WebView thread (the same
 *    MainActivity/notification path the native surfaces use), so every chat
 *    feature keeps working;
 *  - each recent thread opens directly, and "Web app" is always available.
 *
 * When the native chat lands, only the two route calls at the bottom of this
 * file change; the page, its state binding and the back stack stay as they are.
 */
class ChatPage(private val botId: String) : OmbPage() {

    override val id: String = "chat:$botId"

    override val title: CharSequence
        get() = AppState.bot(botId)?.name.orEmpty()

    private var scaffold: OmbScaffoldHost? = null
    private var scope: CoroutineScope? = null
    private var rendered: BotSummary? = null

    override fun createView(host: OmbPageHost): View {
        val shell = OmbScaffoldHost(
            activity = host.activity,
            theme = host.theme,
            onBack = { host.dispatchBack() },
        )
        scaffold = shell
        shell.setTitle(AppState.bot(botId)?.name ?: host.str(R.string.shell_unknown_bot))
        rendered = AppState.bot(botId)
        render(host)
        val pageScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        scope = pageScope
        pageScope.launch {
            AppState.botsFlow.collect { resource ->
                val bot = resource.data?.bot(botId) ?: return@collect
                if (bot == rendered) return@collect
                rendered = bot
                shell.setTitle(bot.name)
                render(host)
            }
        }
        return shell.root
    }

    override fun onShown(host: OmbPageHost) {
        AppState.refreshIfStale()
    }

    override fun onDestroy() {
        scope?.cancel()
        scope = null
        scaffold = null
    }

    // ------------------------------------------------------------------ render

    private fun render(host: OmbPageHost) {
        val shell = scaffold ?: return
        val bot = rendered
        val ui = host.ui
        if (bot == null) {
            shell.show(
                OmbUiEmptyState(ui).build(
                    illustration = OmbIllustration.ERROR,
                    title = host.str(R.string.shell_chat_missing_title),
                    body = host.str(R.string.shell_chat_missing_body),
                    actionLabel = host.str(R.string.shell_chat_open_web),
                    onAction = { WebFallbackRoute.open(host.activity) },
                    compact = true,
                ),
            )
            return
        }
        val page = OmbScaffold.page(ui) {
            card(gapTopDp = 0) { card -> identity(card, host, bot) }
            raw(actions(host, bot))
            if (bot.threads.isEmpty()) {
                raw(
                    OmbUiEmptyState(ui).build(
                        illustration = OmbIllustration.DATA,
                        title = host.str(R.string.shell_chat_no_threads),
                        body = host.str(R.string.shell_chat_no_threads_body),
                        actionLabel = host.str(R.string.shell_chat_open_web),
                        onAction = { openWebHome(host) },
                        compact = true,
                    ),
                )
            } else {
                section(
                    host.str(R.string.shell_chat_threads),
                    bot.threads.map { thread ->
                        ui.navigationRow(
                            icon = R.drawable.ic_workspace_chat,
                            title = thread.title,
                            subtitle = threadSubtitle(host, thread.updatedAt, thread.unread),
                            onClick = { openWebThread(host, bot, thread.threadId) },
                        )
                    },
                )
            }
            raw(
                host.ui.text(
                    host.str(R.string.shell_chat_note),
                    host.ui.theme.type.caption,
                    host.ui.theme.colors.faint,
                    maxLines = 0,
                ).apply {
                    setPadding(host.ui.dp(OmbSpace.XS), host.ui.dp(OmbSpace.S), host.ui.dp(OmbSpace.XS), 0)
                    setLineSpacing(host.ui.dp(2).toFloat(), 1f)
                },
            )
        }
        shell.show(page)
    }

    private fun identity(card: LinearLayout, host: OmbPageHost, bot: BotSummary) {
        val ui = host.ui
        val row = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.TOP
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L), ui.dp(OmbSpace.L))
        }
        row.addView(ui.identityTile(bot.initials, bot.colorName))
        val column = LinearLayout(host.activity).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = ui.dp(OmbSpace.M)
            }
        }
        column.addView(ui.text(bot.name, ui.theme.type.titleSmall, ui.theme.colors.label))
        column.addView(
            ui.text(
                presenceText(host, bot),
                ui.theme.type.footnote,
                if (bot.working) ui.theme.colors.accentText else ui.theme.colors.sublabel,
            ).apply { setPadding(0, ui.dp(2), 0, 0) },
        )
        val model = ShellFormat.modelName(bot.modelLabel)
        if (model != null) {
            column.addView(
                ui.text(
                    host.activity.getString(R.string.shell_chat_model, model),
                    ui.theme.type.caption,
                    ui.theme.colors.faint,
                ).apply { setPadding(0, ui.dp(OmbSpace.XS), 0, 0) },
            )
        }
        row.addView(column)
        card.addView(row)
    }

    private fun actions(host: OmbPageHost, bot: BotSummary): View {
        val ui = host.ui
        val row = LinearLayout(host.activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.dp(OmbSpace.GUTTER), ui.dp(OmbSpace.L), ui.dp(OmbSpace.GUTTER), 0)
        }
        val open = ui.accentButton(host.str(R.string.shell_chat_open)) {
            openWebThread(host, bot, bot.latestThread?.threadId)
        }
        open.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        val web = ui.outlineButton(host.str(R.string.shell_chat_open_web)) { openWebHome(host) }
        web.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = ui.dp(OmbSpace.M)
        }
        row.addView(open)
        row.addView(web)
        return row
    }

    private fun threadSubtitle(host: OmbPageHost, updatedAt: Long, unread: Boolean): String {
        val relative = ShellFormat.relativeTime(host.activity, updatedAt)
        return when {
            unread && relative.isNotBlank() ->
                host.activity.getString(R.string.shell_chat_thread_unread, relative)
            relative.isNotBlank() -> relative
            else -> host.str(R.string.shell_chat_thread_no_activity)
        }
    }

    private fun presenceText(host: OmbPageHost, bot: BotSummary): String {
        val status = if (bot.working) {
            host.str(R.string.shell_bot_working)
        } else {
            host.str(R.string.shell_bot_idle)
        }
        val relative = ShellFormat.relativeTime(host.activity, bot.lastActivityAt)
        return if (relative.isBlank()) status else "$status · $relative"
    }

    // ------------------------------------------------------------------ routes

    /**
     * Hands over to the live WebView conversation. This is the one integration
     * point with the existing engine path: when the native chat page is ready,
     * this call becomes `NativeChatEntry.open(...)` behind its flag and nothing
     * else on this page changes.
     */
    private fun openWebThread(host: OmbPageHost, bot: BotSummary, threadId: String?) {
        val target = threadId ?: bot.latestThread?.threadId
        // Wave 2 hand-over: when the native chat flag is on, open the shell-native
        // conversation; otherwise (shipped default) keep the live WebView thread.
        val skin = nativeSkinName(host)
        if (NativeChatEntry.open(host.activity, bot.id, target, skin)) return
        WebFallbackRoute.openThread(host.activity, bot.id, target)
    }

    /** OmbUi palette -> the web skin id the native chat page resolves (ink/paper). */
    private fun nativeSkinName(host: OmbPageHost): String? = when {
        host.theme.isAmoled -> "amoled"
        host.theme.dark -> "midnight"
        else -> "daylight"
    }

    private fun openWebHome(host: OmbPageHost) {
        WebFallbackRoute.open(host.activity)
    }
}
