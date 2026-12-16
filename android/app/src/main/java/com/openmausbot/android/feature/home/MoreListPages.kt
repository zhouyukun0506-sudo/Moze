package com.openmausbot.android.feature.home

import android.view.View
import com.openmausbot.android.OmbIllustration
import com.openmausbot.android.OmbScaffoldAction
import com.openmausbot.android.OmbScaffoldHost
import com.openmausbot.android.OmbUiEmptyState
import com.openmausbot.android.R
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.dispatchBack
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.core.state.repositories.Loopback
import com.openmausbot.android.feature.browser.BrowserRoute
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * Small native list pages behind the shell menu "More" section: one server
 * read, a shared loading/empty/error treatment and rows that either show info
 * or open a URL in the in-app browser.
 */
abstract class MoreListPage(
    private val pageId: String,
    private val titleRes: Int,
    private val emptyTitleRes: Int,
    private val emptyBodyRes: Int,
) : OmbPage() {

    override val id: String get() = pageId
    override val title: CharSequence? = null
    override val showBack: Boolean = true

    data class Row(val title: String, val subtitle: String, val url: String = "")

    private var scope: CoroutineScope? = null
    private var scaffold: OmbScaffoldHost? = null
    private var items: List<Row> = emptyList()
    private var loading = true
    private var error: String? = null

    protected abstract fun path(): String

    protected abstract fun parse(root: JSONObject): List<Row>

    override fun createView(host: OmbPageHost): View {
        val shell = OmbScaffoldHost(host.activity, host.theme, onBack = { host.dispatchBack() })
        scaffold = shell
        shell.setTitle(host.str(titleRes))
        shell.setActions(
            listOf(OmbScaffoldAction(R.drawable.ic_settings_refresh, host.str(R.string.shell_action_refresh)) { load(host) }),
        )
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        load(host)
        return shell.root
    }

    private fun load(host: OmbPageHost) {
        loading = items.isEmpty()
        error = null
        render(host)
        scope?.launch {
            var result = withContext(Dispatchers.IO) { runCatching { fetch(host) } }
            val deadline = System.currentTimeMillis() + 45_000
            while (result.isFailure && System.currentTimeMillis() < deadline &&
                result.exceptionOrNull()?.message?.contains("Failed to connect", ignoreCase = true) == true
            ) {
                delay(1500)
                result = withContext(Dispatchers.IO) { runCatching { fetch(host) } }
            }
            loading = false
            result.onSuccess { items = it }.onFailure { error = it.message }
            render(host)
        }
    }

    private fun fetch(host: OmbPageHost): List<Row> =
        parse(Loopback.get(host.activity, path()))

    private fun render(host: OmbPageHost) {
        val shell = scaffold ?: return
        val ui = host.ui
        val page = com.openmausbot.android.OmbScaffold.page(ui) {
            when {
                loading -> caption(host.str(R.string.surfaces_loading))
                error != null -> raw(
                    OmbUiEmptyState(ui).build(
                        illustration = OmbIllustration.ERROR,
                        title = host.str(R.string.surfaces_error_title),
                        body = error.orEmpty(),
                        actionLabel = host.str(R.string.surfaces_retry),
                        onAction = { load(host) },
                    ),
                )
                items.isEmpty() -> raw(
                    OmbUiEmptyState(ui).build(
                        illustration = OmbIllustration.DATA,
                        title = host.str(emptyTitleRes),
                        body = host.str(emptyBodyRes),
                    ),
                )
                else -> section(
                    null,
                    items.map { item ->
                        ui.navigationRow(
                            icon = R.drawable.ic_settings_features,
                            title = item.title,
                            subtitle = item.subtitle,
                            onClick = {
                                if (item.url.isNotBlank()) BrowserRoute.open(host.activity, item.url)
                            },
                        )
                    },
                )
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

/** `GET /api/connectors/tools` — connectors/tools enabled for this workspace. */
class ToolsPage : MoreListPage(
    "tools",
    R.string.shell_tools_title,
    R.string.shell_tools_empty_title,
    R.string.shell_tools_empty_body,
) {
    override fun path(): String = "/api/connectors/tools"

    override fun parse(root: JSONObject): List<Row> {
        val array = root.optJSONArray("tools") ?: root.optJSONArray("items") ?: root.optJSONArray("connectors")
            ?: return emptyList()
        val out = ArrayList<Row>(array.length())
        for (index in 0 until array.length()) {
            val node = array.optJSONObject(index) ?: continue
            val title = node.optString("name").ifBlank { node.optString("title") }
            val subtitle = node.optString("description").ifBlank {
                node.optString("summary").ifBlank { node.optString("id") }
            }
            if (title.isBlank()) continue
            out.add(Row(title, subtitle))
        }
        return out
    }
}

/** `GET /api/published-apps` — published pages; tapping one opens it in the browser. */
class PublishedAppsPage : MoreListPage(
    "published-apps",
    R.string.shell_published_apps_title,
    R.string.shell_published_apps_empty_title,
    R.string.shell_published_apps_empty_body,
) {
    override fun path(): String = "/api/published-apps"

    override fun parse(root: JSONObject): List<Row> {
        val array = root.optJSONArray("apps") ?: root.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<Row>(array.length())
        for (index in 0 until array.length()) {
            val node = array.optJSONObject(index) ?: continue
            val title = node.optString("title").ifBlank { node.optString("name") }
            val url = node.optString("url").ifBlank { node.optString("path") }
            if (title.isBlank()) continue
            out.add(Row(title, url, url))
        }
        return out
    }
}
