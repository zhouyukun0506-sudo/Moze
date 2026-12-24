package com.openmausbot.android

import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import com.openmausbot.android.feature.flutter.FlutterHomeActivity
import com.openmausbot.android.feature.flutter.MozeCliTerminalChannel
import com.openmausbot.android.feature.flutter.PhoneSharePhotos
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.Base64
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** A saved grant is never itself permission to start work. Only an explicit local
 * opt-in/resume creates an in-memory run. Process death, force-stop and reboot do
 * not silently restart collaboration. One sealed record per paired computer. */
internal object PhoneCollaboration {
    private const val PREFIX = "phone.collaboration.v1."
    private val jobs = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val active = PhoneCollaborationRuns()
    private val pendingEnables = mutableSetOf<String>()
    private val responding = mutableMapOf<String, Long>()
    // The grant object is a generation. A late callback cannot close a new
    // session for the same peer. Stop signals are synchronous; I/O runs off-lock.
    private val onStop = mutableMapOf<PhoneCollaborationGrant, () -> Unit>()

    @Synchronized fun observeStop(grant: PhoneCollaborationGrant, stop: () -> Unit): Boolean {
        if (!active.current(grant) || onStop.containsKey(grant)) return false
        onStop[grant] = stop
        return true
    }
    @Synchronized fun offline(grant: PhoneCollaborationGrant) {
        if (active.current(grant)) responding.remove(grant.mac)
    }
    fun releaseTransport(block: () -> Unit) { jobs.launch { block() } }

    private var terminal: WeakReference<MozeCliTerminalChannel>? = null
    private var owner: WeakReference<FlutterHomeActivity>? = null
    private var generation = 0L

    @Synchronized fun bind(activity: FlutterHomeActivity, channel: MozeCliTerminalChannel?) {
        owner = WeakReference(activity)
        terminal = channel?.let { WeakReference(it) }
    }

    @Synchronized fun unbind(activity: FlutterHomeActivity) {
        if (owner?.get() === activity) {
            terminal = null
            owner = null
        }
    }

    @Synchronized fun terminalRead(sessionId: String?): Map<String, Any?> =
        checkNotNull(terminal?.get()).relaySnapshot(sessionId)

    private fun boot(context: Context) = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)

    fun left(context: Context, grant: PhoneCollaborationGrant) =
        grant.remaining(System.currentTimeMillis(), SystemClock.elapsedRealtime(), boot(context))

    @Synchronized fun running() = active.list()
    @Synchronized fun current(grant: PhoneCollaborationGrant) = active.current(grant)
    @Synchronized fun seen(grant: PhoneCollaborationGrant, live: () -> Boolean) {
        if (current(grant) && live()) responding[grant.mac] = SystemClock.elapsedRealtime()
    }

    private fun read(context: Context, id: String): PhoneCollaborationGrant? {
        val raw = SecureCredentialStore(context).get(PREFIX + id) ?: return null
        val obj = JSONObject(raw)
        require(obj.getString("mac") == id)
        val scopes = obj.getJSONArray("scopes")
        return PhoneCollaborationGrant(
            id, obj.getString("phone"), obj.getLong("pairedAt"), obj.getString("id"),
            obj.getLong("startedWall"), obj.getLong("startedElapsed"), obj.getInt("boot"),
            obj.getInt("hours"), List(scopes.length()) { scopes.getString(it) },
            Base64.getDecoder().decode(obj.getString("binding")),
        )
    }

    private fun save(context: Context, grant: PhoneCollaborationGrant) {
        val raw = JSONObject().put("mac",grant.mac).put("phone",grant.phone).put("id",grant.id)
            .put("pairedAt",grant.pairedAt).put("startedWall",grant.startedWall)
            .put("startedElapsed",grant.startedElapsed).put("boot",grant.boot).put("hours",grant.hours)
            .put("scopes", JSONArray(grant.scopes.toList()))
            .put("binding",Base64.getEncoder().encodeToString(grant.bindingCopy())).toString()
        val store = SecureCredentialStore(context)
        store.put(PREFIX + grant.mac, raw)
        check(store.get(PREFIX + grant.mac) == raw)
    }

    /** Invalidates active leases synchronously. A best-effort disconnect can only
     * invalidate this captured generation; a newer grant must never be cleared. */
    @Synchronized private fun stop(context: Context, id: String, erase: Boolean) {
        val app = context.applicationContext
        responding.remove(id)
        generation++
        val old = active.remove(id)
        if (old != null) onStop.remove(old)?.invoke()
        if (erase) {
            PhoneSharePhotos.clear(id)
            SecureCredentialStore(app).remove(PREFIX + id)
        }
        if (old != null) jobs.launch {
            runCatching {
                val wifi = PhoneCollaborationService.wifi(app) ?: return@runCatching
                PhoneRelayPipe(old, { 0L }, wifi).disconnect(app, old.mac) { 0L }
            }
        }
        if (active.isEmpty()) app.stopService(Intent(app, PhoneCollaborationService::class.java))
    }

    @Synchronized fun pause(context: Context, id: String) {
        if (PhoneSnapshotRows.identifier(id) != null) stop(context, id, false)
    }

    @Synchronized fun revoke(context: Context, id: String) {
        if (PhoneSnapshotRows.identifier(id) != null) stop(context, id, true)
    }

    @Synchronized fun pauseAll(context: Context) {
        PhoneWorkspaceRelay.freezeManual()
        owner?.get()?.let { home -> home.runOnUiThread { home.closeLocalRelayGrants() } }
        generation++
        active.list().forEach { stop(context, it.mac, false) }
    }

    @Synchronized fun stale(context: Context, grant: PhoneCollaborationGrant, erase: Boolean) {
        if (current(grant)) stop(context, grant.mac, erase)
    }

    @Synchronized fun stopped(context: Context, grants: List<PhoneCollaborationGrant>) {
        grants.forEach { stale(context, it, false) }
    }

    @Synchronized private fun status(context: Context, id: String): Map<String, Any?> {
        val saved = active[id] ?: read(context, id)
        val grant = saved?.takeIf { left(context, it) > 0L }
        if (saved != null && grant == null) stop(context, id, true)
        val running = grant != null && current(grant)
        val last = responding[id]
        return mapOf(
            "manualPaused" to PhoneWorkspaceRelay.blocked(id),
            "enabled" to (grant != null), "peerId" to id, "expiresAt" to (grant?.expiresAt ?: 0L),
            "scopes" to (grant?.scopes?.toList() ?: emptyList<String>()),
            "paused" to (grant != null && !running), "running" to running,
            "online" to (running && last != null && SystemClock.elapsedRealtime() - last in 0L..14_999L),
        )
    }

    private fun foreground(activity: FlutterHomeActivity) {
        check(!activity.isFinishing && !activity.isDestroyed && activity.hasWindowFocus() &&
            activity.getSystemService(KeyguardManager::class.java)?.isDeviceLocked == false)
    }

    fun handle(activity: FlutterHomeActivity, call: MethodCall, result: MethodChannel.Result) {
        val app = activity.applicationContext
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
        if (call.method == "pausePhoneCollaboration" && args.isEmpty()) {
            pauseAll(app)
            result.success(mapOf("paused" to true, "manualClosed" to true, "activeCount" to 0))
            return
        }
        val id = PhoneSnapshotRows.identifier(args["id"])
        if (id == null) {
            result.error("phone_grant","请选择已配对的电脑。",null)
            return
        }
        val manual = call.method == "resumePhoneCollaboration" && args["manualOnly"] == true
        val enable = call.method == "resumePhoneCollaboration" && !manual ||
            call.method == "setPhoneCollaboration" && args["enabled"] == true
        val revision = synchronized(this) { generation }
        if (enable && (!runCatching { foreground(activity) }.isSuccess || !PhoneCollaborationService.canNotify(app))) {
            result.error("phone_grant_notification", "请解锁手机，并在系统设置中允许 Moze 显示协同通知。", null)
            return
        }
        if (manual && runCatching { foreground(activity) }.isFailure) {
            result.error("phone_privacy","请解锁并返回手机协同页面。",null)
            return
        }
        if ((enable || manual) && !synchronized(this) { pendingEnables.add(id) }) {
            result.error("phone_busy","正在处理该电脑的授权。",null)
            return
        }
        jobs.launch {
            try {
                when {
                    manual -> {
                        // No old one-shot requests cross the privacy boundary. A separately
                        // paused durable grant remains paused, and an old callback cannot reopen.
                        check(PhoneWorkspaceRelay.blocked(id))
                        val leaseEpoch = PhoneWorkspaceRelay.generation()
                        val peer = requireNotNull(PhoneSnapshotRows.identifier(args["deviceId"]))
                        val pairedAt = (args["pairedAt"] as Number).toLong()
                        val binding = PhoneWorkspaceRelay.grantBinding(app, id, peer, pairedAt)
                        val wifi = requireNotNull(PhoneCollaborationService.wifi(app))
                        PhoneRelayPipe(network = wifi).disconnect(app, id) {
                            check(PhoneWorkspaceRelay.generation() == leaseEpoch &&
                                PhoneCollaborationService.wifi(app) == wifi)
                            check(binding.contentEquals(PhoneWorkspaceRelay.grantBinding(app, id, peer, pairedAt)))
                            leaseEpoch
                        }
                        withContext(Dispatchers.Main.immediate) {
                            foreground(activity)
                            synchronized(this@PhoneCollaboration) {
                                check(generation == revision)
                                PhoneWorkspaceRelay.resumeManual(id, leaseEpoch)
                            }
                        }
                    }
                    enable -> {
                        val peer = requireNotNull(PhoneSnapshotRows.identifier(args["deviceId"]))
                        val pairedAt = (args["pairedAt"] as Number).toLong()
                        val binding = PhoneWorkspaceRelay.grantBinding(app, id, peer, pairedAt)
                        val grant = if (call.method == "resumePhoneCollaboration") {
                            val saved = requireNotNull(read(app, id))
                            check(saved.boundTo(id, peer, pairedAt, binding) && left(app, saved) > 0)
                            saved.resume()
                        } else {
                            val scopes = (args["scopes"] as List<*>).map { it as String }
                            PhoneCollaborationGrant(id, peer, pairedAt, UUID.randomUUID().toString(),
                                System.currentTimeMillis(), SystemClock.elapsedRealtime(), boot(app),
                                args["durationHours"] as Int, scopes, binding)
                        }
                        synchronized(this@PhoneCollaboration) {
                            check(generation == revision && active.canStart(id))
                            save(app, grant)
                        }
                        withContext(Dispatchers.Main.immediate) {
                            foreground(activity)
                            synchronized(this@PhoneCollaboration) {
                                check(generation == revision && active.canStart(id))
                                check(PhoneCollaborationService.canNotify(app))
                                generation++
                                active.start(grant)
                                try {
                                    checkNotNull(app.startForegroundService(Intent(app, PhoneCollaborationService::class.java)))
                                } catch (e: Exception) {
                                    stale(app, grant, false)
                                    throw e
                                }
                            }
                        }
                    }
                    call.method == "setPhoneCollaboration" && args["enabled"] == false -> revoke(app, id)
                    call.method == "pausePhoneCollaboration" -> stop(app, id, false)
                    else -> require(call.method == "getPhoneCollaboration")
                }
                val state = status(app, id)
                withContext(Dispatchers.Main.immediate) { result.success(state) }
            } catch (_: Exception) {
                withContext(Dispatchers.Main.immediate) {
                    result.error("phone_grant","请核对手机工作区、配对和授权期限。",null)
                }
            } finally {
                if (enable || manual) synchronized(this@PhoneCollaboration) { pendingEnables.remove(id) }
            }
        }
    }
}
