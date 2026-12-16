import com.openmausbot.android.core.state.StateStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

fun main() = runBlocking {
    for (throwsLate in listOf(false, true)) {
        val owner = SupervisorJob()
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val calls = AtomicInteger()
        val store = StateStore("synthetic-workspace", CoroutineScope(owner + Dispatchers.IO)) {
            if (calls.incrementAndGet() == 1) {
                started.countDown()
                check(release.await(8, TimeUnit.SECONDS))
                if (throwsLate) throw IOException("stale synthetic failure")
                "old workspace"
            } else "new workspace"
        }
        try {
            store.refresh()
            check(started.await(5, TimeUnit.SECONDS))
            val old = owner.children.single()
            store.clear()
            store.refresh(force = true)
            withTimeout(5000) { store.state.first { it.data == "new workspace" && !it.loading } }
            release.countDown()
            withTimeout(5000) { old.join() }
            val current = store.peek()
            check(current.data == "new workspace" && current.error == null) {
                "Retired loader overwrote the active workspace: $current"
            }
            println("PASS late blocking load " + if (throwsLate) "failure" else "success")
        } finally {
            release.countDown()
            owner.cancel()
        }
    }
}
