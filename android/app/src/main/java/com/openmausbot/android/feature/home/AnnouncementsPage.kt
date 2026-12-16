package com.openmausbot.android.feature.home

import android.view.View
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbScaffoldHost
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.dispatchBack
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.core.state.repositories.Loopback
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** Announcements from `GET /api/announcements`, native list on the shared scaffold. */
class AnnouncementsPage : OmbPage() {

    override val id: String = "announcements"
    override val title: CharSequence? = null
    override val showBack: Boolean = true

    private var scope: CoroutineScope? = null
    private var scaffold: OmbScaffoldHost? = null
    private var items: List<Item> = emptyList()
    private var loading = true
    private var error: String? = null

    data class Item(val title: String, val body: String, val whenText: String)

    override fun createView(host: OmbPageHost): View {
        val shell = OmbScaffoldHost(host.activity, host.theme, onBack = { host.dispatchBack() })
        scaffold = shell
        shell.setTitle(host.str(R.string.shell_announcements_title))
        shell.setActions(
            listOf(
                com.openmausbot.android.OmbScaffoldAction(
                    R.drawable.ic_settings_refresh,
                    host.str(R.string.shell_action_refresh),
                ) { load(host) },
            ),
        )
        val pageScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        scope = pageScope
        load(host)
        return shell.root
    }

    private fun load(host: OmbPageHost) {
        loading = items.isEmpty()
        error = null
        render(host)
        scope?.launch {
            // The bundled server may still be booting on a cold start: wait for
            // it instead of stranding the person on a connection error.
            var result = withContext(Dispatchers.IO) { runCatching { fetch(host) } }
            val deadline = System.currentTimeMillis() + 45_000
            while (result.isFailure && System.currentTimeMillis() < deadline &&
                result.exceptionOrNull()?.message?.contains("Failed to connect", ignoreCase = true) == true
            ) {
                kotlinx.coroutines.delay(1500)
                result = withContext(Dispatchers.IO) { runCatching { fetch(host) } }
            }
            loading = false
            result.onSuccess { items = it }.onFailure { error = it.message }
            render(host)
        }
    }

    private fun fetch(host: OmbPageHost): List<Item> {
        val root = Loopback.get(host.activity, "/api/announcements")
        val array = root.optJSONArray("announcements") ?: root.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<Item>(array.length())
        for (index in 0 until array.length()) {
            val node = array.optJSONObject(index) ?: continue
            val title = node.optString("title").ifBlank { node.optString("name") }
            val body = node.optString("body").ifBlank { node.optString("text") }
            val whenText = node.optString("publishedAt").ifBlank { node.optString("at") }
            if (title.isBlank() && body.isBlank()) continue
            out.add(Item(title, body, whenText))
        }
        return out
    }

    private fun render(host: OmbPageHost) {
        val shell = scaffold ?: return
        val ui = host.ui
        val page = com.openmausbot.android.OmbScaffold.page(ui) {
            when {
                loading -> caption(host.str(R.string.surfaces_loading))
                error != null -> raw(
                    com.openmausbot.android.OmbUiEmptyState(ui).build(
                        illustration = OmbIllustration.ERROR,
                        title = host.str(R.string.surfaces_error_title),
                        body = error.orEmpty(),
                        actionLabel = host.str(R.string.surfaces_retry),
                        onAction = { load(host) },
                    ),
                )
                items.isEmpty() -> raw(
                    com.openmausbot.android.OmbUiEmptyState(ui).build(
                        illustration = OmbIllustration.DATA,
                        title = host.str(R.string.shell_announcements_empty_title),
                        body = host.str(R.string.shell_announcements_empty_body),
                    ),
                )
                else -> items.forEach { item ->
                    card { block ->
                        block.addView(ui.text(item.title, ui.theme.type.subheadline, ui.theme.colors.label))
                        if (item.body.isNotBlank()) {
                            block.addView(ui.text(item.body, ui.theme.type.body, ui.theme.colors.sublabel))
                        }
                        if (item.whenText.isNotBlank()) {
                            block.addView(ui.text(item.whenText, ui.theme.type.caption, ui.theme.colors.faint))
                        }
                    }
                }
            }
        }
        shell.show(page)
    }

    override fun onDestroy() {
        scope?.cancel()
        scope = null
        scaffold = null
        super.onDestroy()
    }
}
