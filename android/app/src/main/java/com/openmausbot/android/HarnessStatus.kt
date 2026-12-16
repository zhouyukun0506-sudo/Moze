package com.openmausbot.android

import android.content.Context
import android.content.Intent
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** The lifecycle the UI shows while the harness boots. `wire` is what the JS/status file sees. */
enum class HarnessPhase(val wire: String) {
    STARTING("starting"),
    EXTRACTING("extracting"),
    STARTING_SERVER("starting-server"),
    READY("ready"),
    ERROR("error"),
    STOPPED("stopped");

    companion object {
        fun of(wire: String?): HarnessPhase = entries.firstOrNull { it.wire == wire } ?: STARTING
    }
}

/**
 * One snapshot of the `:harness` process. It crosses the process boundary twice:
 * as the status JSON file (a cold UI start) and as a broadcast (live updates).
 */
data class HarnessStatus(
    val phase: HarnessPhase = HarnessPhase.STARTING,
    val message: String = "",
    /** 0..100 while extracting, -1 when there is no meaningful percentage. */
    val progress: Int = -1,
    val port: Int = BackendClient.PORT,
    val pid: Int = -1,
    val logs: List<String> = emptyList(),
    val updatedAt: Long = System.currentTimeMillis(),
    /** True while the harness is still starting but has been at it long enough to offer Restart. */
    val retryable: Boolean = false,
) {
    fun toJson(): String = JSONObject().apply {
        put("phase", phase.wire)
        put("message", message)
        put("progress", progress)
        put("port", port)
        put("pid", pid)
        put("updatedAt", updatedAt)
        put("retryable", retryable)
        put("logs", JSONArray(logs))
    }.toString()

    companion object {
        fun fromJson(raw: String): HarnessStatus? = try {
            val json = JSONObject(raw)
            val logs = json.optJSONArray("logs")?.let { array ->
                buildList { for (i in 0 until array.length()) array.optString(i)?.let(::add) }
            } ?: emptyList()
            HarnessStatus(
                phase = HarnessPhase.of(json.optString("phase")),
                message = json.optString("message"),
                progress = json.optInt("progress", -1),
                port = json.optInt("port", BackendClient.PORT),
                pid = json.optInt("pid", -1),
                logs = logs,
                updatedAt = json.optLong("updatedAt", System.currentTimeMillis()),
                retryable = json.optBoolean("retryable", false),
            )
        } catch (_: Throwable) {
            null
        }
    }
}

/** Where the harness writes the last snapshot, so a cold UI can render it before any broadcast arrives. */
object HarnessStatusStore {
    private fun file(context: Context) = File(context.filesDir, "logs/status.json")

    @Synchronized
    fun read(context: Context): HarnessStatus? {
        val target = file(context)
        if (!target.isFile) return null
        return try {
            HarnessStatus.fromJson(target.readText())
        } catch (_: Throwable) {
            null
        }
    }

    @Synchronized
    fun write(context: Context, status: HarnessStatus) {
        val target = file(context)
        target.parentFile?.mkdirs()
        val temp = File(target.parentFile, "${target.name}.tmp")
        try {
            temp.writeText(status.toJson())
            if (!temp.renameTo(target)) {
                target.delete()
                temp.renameTo(target)
            }
        } catch (_: Throwable) {
            temp.delete()
        }
    }
}

/** The live channel between `:harness` and `:app` (package-scoped, never exported). */
object HarnessStatusBus {
    const val ACTION = "com.openmausbot.android.action.HARNESS_STATUS"
    const val EXTRA_STATUS = "status"

    fun publish(context: Context, status: HarnessStatus) {
        try {
            HarnessStatusStore.write(context, status)
            context.sendBroadcast(
                Intent(ACTION)
                    .setPackage(context.packageName)
                    .putExtra(EXTRA_STATUS, status.toJson()),
            )
        } catch (_: Throwable) {
            // A broadcast is a nicety; the status file is the durable copy.
        }
    }
}
