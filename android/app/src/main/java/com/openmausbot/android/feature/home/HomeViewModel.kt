package com.openmausbot.android.feature.home

import com.openmausbot.android.HarnessStatus
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.Resource
import com.openmausbot.android.core.state.models.AppConfigSummary
import com.openmausbot.android.core.state.models.BotSummary
import com.openmausbot.android.core.state.models.BotsSnapshot
import com.openmausbot.android.core.state.models.BrowserSummary
import com.openmausbot.android.core.state.models.UsageSummary
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn

/** Immutable, real AppState projection rendered by HomePage. */
data class HomeUiState(
    val loading: Boolean = true,
    val bots: List<BotSummary> = emptyList(),
    val botsError: String? = null,
    val unreadCount: Int = 0,
    val threadCount: Int = 0,
    val workingCount: Int = 0,
    val server: HarnessStatus = HarnessStatus(),
    val config: AppConfigSummary = AppConfigSummary(),
    val configError: String? = null,
    val usage: UsageSummary = UsageSummary(),
    val todayUsage: UsageSummary = UsageSummary(),
    val usageLoading: Boolean = false,
    val browser: BrowserSummary = BrowserSummary(),
) {
    val hasBots: Boolean get() = bots.isNotEmpty()
    val showInitialLoading: Boolean get() = loading && bots.isEmpty() && botsError == null
}

class HomeViewModel {
    fun observe(scope: CoroutineScope): StateFlow<HomeUiState> {
        val weekly = combine(
            AppState.botsFlow,
            AppState.configFlow,
            AppState.usageFlow,
            AppState.browserFlow,
            AppState.harnessFlow,
        ) { bots: Resource<BotsSnapshot>, config: Resource<AppConfigSummary>,
            usage: Resource<UsageSummary>, browser: Resource<BrowserSummary>, server: HarnessStatus ->
            HomeUiState(
                loading = bots.loading && bots.data == null,
                bots = bots.data?.bots.orEmpty(),
                botsError = bots.error,
                unreadCount = bots.data?.unreadCount ?: 0,
                threadCount = bots.data?.bots?.sumOf { it.threads.size } ?: 0,
                workingCount = bots.data?.bots?.count { it.working } ?: 0,
                config = config.data ?: AppConfigSummary(),
                configError = config.error,
                usage = usage.data ?: UsageSummary(),
                usageLoading = usage.loading && usage.data == null,
                browser = browser.data ?: BrowserSummary(),
                server = server,
            )
        }
        return combine(weekly, AppState.todayUsageFlow) { state, today ->
            state.copy(
                todayUsage = today.data ?: UsageSummary(),
                usageLoading = state.usageLoading || (today.loading && today.data == null),
            )
        }.stateIn(
            scope,
            SharingStarted.WhileSubscribed(5_000),
            HomeUiState(
                loading = AppState.botsFlow.value.data == null,
                bots = AppState.botsFlow.value.data?.bots.orEmpty(),
                server = AppState.harnessFlow.value,
                config = AppState.configFlow.value.data ?: AppConfigSummary(),
                usage = AppState.usageFlow.value.data ?: UsageSummary(),
                todayUsage = AppState.todayUsageFlow.value.data ?: UsageSummary(),
                usageLoading = AppState.usageFlow.value.loading || AppState.todayUsageFlow.value.loading,
                browser = AppState.browserFlow.value.data ?: BrowserSummary(),
            ),
        )
    }
}
