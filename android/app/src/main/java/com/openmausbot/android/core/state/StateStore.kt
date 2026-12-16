package com.openmausbot.android.core.state

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * One asynchronous value plus its load state, the Android-View analogue of a
 * Riverpod `AsyncValue`: the last good [data], whether a load is in flight, and
 * the message of the last failure. Keeping the previous data while a refresh is
 * running is what lets a page repaint without flashing an empty state.
 */
data class Resource<out T>(
    val data: T? = null,
    val loading: Boolean = false,
    val error: String? = null,
    val updatedAt: Long = 0L,
) {
    val ready: Boolean get() = data != null

    fun <R> map(transform: (T) -> R): Resource<R> =
        Resource(data?.let(transform), loading, error, updatedAt)
}

/**
 * A single observable, cached data source.
 *
 * This is the state-layer primitive behind [AppState]: one store per domain
 * object (`bots`, `config`, `usage`, `browser`), each with exactly one loader.
 * A screen never fetches its own copy — it collects [state] and asks
 * [refresh] when a person explicitly retries. Two screens watching the same
 * store therefore always show the same snapshot, which is the property the
 * Riverpod providers give FlClash.
 *
 * Threading: [loader] runs on [scope] (an IO dispatcher), the state is a
 * [MutableStateFlow] so collectors on the main thread never block. Loads
 * coalesce: while one is in flight another [refresh] is ignored unless
 * [force] is set, in which case the older load is cancelled.
 */
class StateStore<T>(
    /** Diagnostic name, used in log messages only. */
    val name: String,
    private val scope: CoroutineScope,
    private val loader: suspend () -> T,
) {

    private val _state = MutableStateFlow(Resource<T>())
    val state: StateFlow<Resource<T>> = _state.asStateFlow()

    private val lock = Any()
    private var job: Job? = null
    private var generation = 0L

    // Some network and file loaders return from a blocking call after their
    // coroutine was cancelled. Only the current generation can publish.
    private fun publish(generationAtStart: Long, transform: () -> Resource<T>) {
        synchronized(lock) {
            if (generation == generationAtStart) _state.value = transform()
        }
    }

    /** Snapshot of the current value; safe to read from any thread. */
    fun peek(): Resource<T> = _state.value

    /**
     * Starts a load unless one is already running.
     *
     * @param force cancel an in-flight load and start over; used by the
     *   explicit pull-to-refresh / retry path, never by background ticks.
     */
    fun refresh(force: Boolean = false) {
        synchronized(lock) {
            if (job?.isActive == true && !force) return
            val issued = ++generation
            job?.cancel()
            val previous = _state.value
            _state.value = previous.copy(loading = true, error = null)
            job = scope.launch {
                try {
                    val value = loader()
                    publish(issued) {
                        Resource(
                            data = value,
                            loading = false,
                            error = null,
                            updatedAt = System.currentTimeMillis(),
                        )
                    }
                } catch (cancel: CancellationException) {
                    throw cancel
                } catch (t: Throwable) {
                    // Keep the last good snapshot on screen; the error is an
                    // annotation on top of it, exactly like AsyncValue.
                    publish(issued) {
                        _state.value.copy(
                            loading = false,
                            error = t.message?.takeIf { it.isNotBlank() }
                                ?: t.javaClass.simpleName,
                        )
                    }
                }
            }
        }
    }

    /**
     * Marks the cached value stale so the next [refresh] reloads it.
     *
     * Screens call this after a mutation they made through their own API call
     * (for example opening a thread clears its unread flag) instead of firing a
     * second fetch from that screen: the store stays the single owner of the
     * data and the next observer gets a consistent snapshot.
     */
    fun invalidate() {
        synchronized(lock) { stale = true }
    }

    /** Cancels any in-flight load and clears cached data so the next load cannot emit stale results. */
    fun clear() {
        synchronized(lock) {
            generation++
            job?.cancel()
            job = null
            stale = true
            _state.value = Resource(loading = true, data = null, error = null)
        }
    }

    @Volatile
    private var stale = false

    /** True when [invalidate] was called and no load has completed since. */
    fun isStale(): Boolean = stale

    /** [refresh] only when [invalidate] asked for it; safe to call on every resume. */
    fun refreshIfStale() {
        if (stale) {
            synchronized(lock) { stale = false }
            refresh()
        }
    }

    /** Replaces the cached value without touching the server (optimistic update). */
    fun mutate(transform: (T) -> T) {
        val current = _state.value.data ?: return
        _state.value = _state.value.copy(data = transform(current), updatedAt = System.currentTimeMillis())
    }

    /** Cancels an in-flight load; called from the owning scope when it closes. */
    fun cancel() {
        synchronized(lock) {
            generation++
            job?.cancel()
            job = null
        }
    }
}
