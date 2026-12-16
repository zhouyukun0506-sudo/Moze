package com.openmausbot.android.feature.surfaces

import android.content.Context
import com.openmausbot.android.SurfacesApi
import com.openmausbot.android.core.state.AppState
import com.openmausbot.android.core.state.Resource
import com.openmausbot.android.core.state.StateStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn

/** The three ranges the Usage screen offers; same endpoint, different window. */
enum class UsageRange(val days: Int) {
    TODAY(1),
    WEEK(7),
    MONTH(30),
}

/**
 * One conversation row of the Inbox: a bot thread or a room thread.
 *
 * This is a pure derived read model: the bot conversations come from
 * [AppState.threadsFlow] (the same snapshot Home renders, zero extra requests)
 * and the room conversations come from [SurfacesState.roomsFlow].
 */
data class Conversation(
    val ownerKind: String,
    val ownerId: String,
    val ownerName: String,
    val threadId: String,
    val title: String,
    val unread: Boolean,
    val working: Boolean,
    val updatedAt: Long,
    /** Set when the server created this thread for a routine run. */
    val routineRunId: String? = null,
) {
    val isRoom: Boolean get() = ownerKind == "room"
}

/**
 * The shared state for the five native surfaces — the same single-owner
 * [StateStore] model as [AppState], one store per surface.
 *
 * Why this is a sibling of [AppState] rather than a few more fields inside it:
 * AppState today owns bots/threads/config/usage(last 7 days)/browser/harness.
 * The surfaces need `inbox`, `rooms`, `routines`, `files` and three usage
 * ranges, none of which AppState exposes, and AppState is outside this wave's
 * edit scope. The stores below are the same primitive, process-wide and
 * observed by every page, so the "no screen fetches its own copy" rule still
 * holds: opening Inbox twice does not make two requests, and after a mutation
 * the next read sees the same snapshot everywhere.
 *
 * The recommended follow-up (recorded in docs/MIGRATION_STATE.md) is folding
 * these stores into AppState when its file is in scope; until then the Inbox is
 * already AppState-driven (thread list + unread counts come from
 * [AppState.threadsFlow]) and the other four read through this object.
 */
object SurfacesState {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var appContext: Context? = null

    private fun context(): Context = appContext
        ?: throw IllegalStateException("SurfacesState.init(context) was not called")

    // ------------------------------------------------------------------ stores

    private val inboxStore = StateStore("surfaces-inbox", scope) { SurfacesApi.inboxRows(context()) }
    private val roomsStore = StateStore("surfaces-rooms", scope) { SurfacesApi.rooms(context()) }
    private val routinesStore = StateStore("surfaces-routines", scope) { SurfacesApi.routines(context()) }
    private val filesStore = StateStore("surfaces-files", scope) { loadFiles() }

    private val usageStores: Map<UsageRange, StateStore<SurfacesApi.UsageData>> =
        UsageRange.entries.associateWith { range ->
            StateStore("surfaces-usage-${range.name.lowercase()}", scope) {
                SurfacesApi.usage(context(), range.days)
            }
        }

    /** The server's Inbox (`/api/inbox`): needs-you rows, approvals, notices. */
    val inboxFlow: StateFlow<Resource<SurfacesApi.InboxData>> = inboxStore.state

    /** Every room with its members and threads (`/api/bots` groups). */
    val roomsFlow: StateFlow<Resource<List<SurfacesApi.Room>>> = roomsStore.state

    /** Every routine plus its recent runs (`/api/routines`). */
    val routinesFlow: StateFlow<Resource<SurfacesApi.RoutinesData>> = routinesStore.state

    /** Workspace + bot task-workspace files (on-device). */
    val filesFlow: StateFlow<Resource<List<SurfacesApi.FileEntry>>> = filesStore.state

    fun usageFlow(range: UsageRange): StateFlow<Resource<SurfacesApi.UsageData>> =
        usageStores.getValue(range).state

    /**
     * All conversations of all bots and rooms, derived from the two stores:
     * bot threads from [AppState.threadsFlow] (never fetched here), room threads
     * from [roomsFlow]. This is what the Inbox list renders.
     */
    val conversationsFlow: StateFlow<Resource<List<Conversation>>> =
        combine(AppState.threadsFlow, roomsStore.state) { threads, rooms ->
            val conversations = ArrayList<Conversation>()
            val botData = threads.data
            if (botData != null) {
                for (thread in botData.threads) {
                    if (thread.threadId.isBlank()) continue
                    conversations.add(
                        Conversation(
                            ownerKind = "bot",
                            ownerId = thread.botId,
                            ownerName = thread.botName,
                            threadId = thread.threadId,
                            title = thread.title.ifBlank { thread.botName },
                            unread = thread.unread || thread.threadId in queuedThreads(),
                            working = thread.busy,
                            updatedAt = thread.updatedAt,
                            routineRunId = thread.routineRunId,
                        ),
                    )
                }
            }
            val roomData = rooms.data
            if (roomData != null) {
                for (room in roomData) {
                    for (roomThread in room.threads) {
                        conversations.add(
                            Conversation(
                                ownerKind = "room",
                                ownerId = room.id,
                                ownerName = room.name,
                                threadId = roomThread.threadId,
                                title = roomThread.title,
                                unread = roomThread.unread || room.unread,
                                working = roomThread.working || room.working,
                                updatedAt = roomThread.updatedAt,
                            ),
                        )
                    }
                }
            }
            Resource(
                data = if (botData != null || roomData != null) conversations else null,
                loading = threads.loading || rooms.loading,
                error = threads.error ?: rooms.error,
                updatedAt = maxOf(threads.updatedAt, rooms.updatedAt),
            )
        }.stateIn(scope, SharingStarted.WhileSubscribed(5_000), Resource())

    private fun queuedThreads(): Set<String> =
        AppState.botsFlow.value.data?.queuedThreadIds.orEmpty()

    private fun loadFiles(): List<SurfacesApi.FileEntry> {
        val snapshot = AppState.botsFlow.value.data
        val botNames = HashMap<String, String>()
        val threadTitles = HashMap<String, String>()
        snapshot?.bots?.forEach { bot ->
            botNames[bot.id] = bot.name
            bot.threads.forEach { thread ->
                if (thread.title.isNotBlank()) threadTitles[thread.threadId] = thread.title
            }
        }
        return SurfacesApi.files(context(), botNames, threadTitles)
    }

    // -------------------------------------------------------------------- init

    /** Binds the process-wide stores to the application context. Idempotent. */
    @Synchronized
    fun init(context: Context) {
        appContext = context.applicationContext ?: context
    }

    // ------------------------------------------------------------------ loads

    /** Refreshes every surface store. */
    fun refreshAll(force: Boolean = false) {
        inboxStore.refresh(force)
        roomsStore.refresh(force)
        routinesStore.refresh(force)
        filesStore.refresh(force)
        usageStores.values.forEach { it.refresh(force) }
    }

    /**
     * Refreshes the surfaces and the state they derive from: bots (Inbox
     * conversations) and config (server reachability + edition copy).
     */
    fun refreshEverything(force: Boolean = false) {
        AppState.refreshBots(force)
        AppState.refreshConfig(force)
        refreshAll(force)
    }

    /** Invalidate the old device's values before the newly selected device loads. */
    fun clearAll() {
        inboxStore.clear()
        roomsStore.clear()
        routinesStore.clear()
        filesStore.clear()
        usageStores.values.forEach { it.clear() }
    }

    fun refreshInbox(force: Boolean = false) = inboxStore.refresh(force)
    fun refreshRooms(force: Boolean = false) = roomsStore.refresh(force)
    fun refreshRoutines(force: Boolean = false) = routinesStore.refresh(force)
    fun refreshFiles(force: Boolean = false) = filesStore.refresh(force)

    fun refreshUsage(range: UsageRange, force: Boolean = false) =
        usageStores.getValue(range).refresh(force)

    /** Marks the given surface stores stale so the next resume reloads them. */
    fun invalidate(vararg stores: Store) {
        for (store in stores) when (store) {
            Store.INBOX -> inboxStore.invalidate()
            Store.ROOMS -> roomsStore.invalidate()
            Store.ROUTINES -> routinesStore.invalidate()
            Store.FILES -> filesStore.invalidate()
            Store.USAGE -> usageStores.values.forEach { it.invalidate() }
        }
    }

    /** Reloads only what a mutation invalidated; safe to call on every resume. */
    fun refreshIfStale() {
        inboxStore.refreshIfStale()
        roomsStore.refreshIfStale()
        routinesStore.refreshIfStale()
        filesStore.refreshIfStale()
        usageStores.values.forEach { it.refreshIfStale() }
    }

    enum class Store { INBOX, ROOMS, ROUTINES, FILES, USAGE }
}
