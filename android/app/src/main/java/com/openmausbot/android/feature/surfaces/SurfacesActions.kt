package com.openmausbot.android.feature.surfaces

import android.content.Context
import com.openmausbot.android.SurfacesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * Every write the surfaces perform, in one place.
 *
 * Pages do not call [SurfacesApi] directly: a page renders state and reports
 * intent, and this small action layer owns the endpoint calls, the thread hop
 * and the return value. That keeps the page code testable and makes it obvious
 * which surface can mutate what. Writes still go through the server's own API,
 * exactly like the web page; nothing here writes engine state directly.
 */
object SurfacesActions {

    // -------------------------------------------------------------------- inbox

    suspend fun markInboxRowRead(context: Context, rowId: String): Boolean = withContext(Dispatchers.IO) {
        SurfacesApi.markInboxRowRead(context, rowId)
    }

    suspend fun markAllInboxRead(context: Context): Int = withContext(Dispatchers.IO) {
        SurfacesApi.markAllInboxRead(context)
    }

    suspend fun markThreadRead(context: Context, botId: String, threadId: String): Boolean =
        withContext(Dispatchers.IO) {
            SurfacesApi.markThreadRead(context, botId, threadId)
        }

    // -------------------------------------------------------------------- rooms

    suspend fun createRoom(
        context: Context,
        name: String,
        memberIds: List<String>,
        description: String,
    ): SurfacesApi.ApiResult = withContext(Dispatchers.IO) {
        SurfacesApi.createRoom(context, name, memberIds, description)
    }

    suspend fun createRoomThread(context: Context, roomId: String): SurfacesApi.ApiResult =
        withContext(Dispatchers.IO) {
            SurfacesApi.createRoomThread(context, roomId)
        }

    suspend fun roomGoals(context: Context, room: SurfacesApi.Room): List<SurfacesApi.RoomGoal> =
        withContext(Dispatchers.IO) {
            SurfacesApi.roomGoals(context, room)
        }

    suspend fun deleteRoom(context: Context, roomId: String): SurfacesApi.ApiResult =
        withContext(Dispatchers.IO) {
            SurfacesApi.deleteRoom(context, roomId)
        }

    suspend fun markRoomRead(context: Context, roomId: String, threadId: String?): Boolean =
        withContext(Dispatchers.IO) {
            SurfacesApi.markRoomThreadRead(context, roomId, threadId)
        }

    // ----------------------------------------------------------------- routines

    suspend fun setRoutineEnabled(context: Context, id: String, enabled: Boolean): SurfacesApi.ApiResult =
        withContext(Dispatchers.IO) {
            SurfacesApi.setRoutineEnabled(context, id, enabled)
        }

    suspend fun runRoutine(context: Context, id: String): SurfacesApi.ApiResult =
        withContext(Dispatchers.IO) {
            SurfacesApi.runRoutine(context, id)
        }

    suspend fun saveRoutine(context: Context, id: String?, payload: JSONObject): SurfacesApi.ApiResult =
        withContext(Dispatchers.IO) {
            if (id.isNullOrBlank()) {
                SurfacesApi.createRoutine(context, payload)
            } else {
                SurfacesApi.updateRoutine(context, id, payload)
            }
        }

    suspend fun deleteRoutine(context: Context, id: String): SurfacesApi.ApiResult =
        withContext(Dispatchers.IO) {
            SurfacesApi.deleteRoutine(context, id)
        }

    // -------------------------------------------------------------------- files

    /** Opens a file with the system viewer; must run on the main thread. */
    suspend fun openFile(context: Context, entry: SurfacesApi.FileEntry): Boolean =
        withContext(Dispatchers.Main) {
            SurfacesApi.openFile(context, entry)
        }

    /** Shares a file through the FileProvider; must run on the main thread. */
    suspend fun shareFile(context: Context, entry: SurfacesApi.FileEntry): Boolean =
        withContext(Dispatchers.Main) {
            SurfacesApi.shareFile(context, entry)
        }

    suspend fun readPreviewText(entry: SurfacesApi.FileEntry): String? =
        withContext(Dispatchers.IO) {
            SurfacesApi.readPreviewText(entry)
        }

    // -------------------------------------------------------------------- usage

    suspend fun readBudgetConfig(context: Context): SurfacesApi.BudgetConfig? =
        withContext(Dispatchers.IO) {
            try {
                SurfacesApi.budgetConfig(context)
            } catch (_: Throwable) {
                null
            }
        }

    suspend fun saveBudget(
        context: Context,
        monthlyUsd: Double,
        warnAtPercent: Int?,
    ): SurfacesApi.ApiResult = withContext(Dispatchers.IO) {
        SurfacesApi.saveBudgetConfig(context, monthlyUsd, warnAtPercent)
    }

    fun openWebSurface(context: Context, surface: String) {
        if (context !is android.app.Activity) return
        context.startActivity(
            android.content.Intent(context, com.openmausbot.android.MainActivity::class.java).apply {
                addFlags(android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(
                    com.openmausbot.android.MainActivity.EXTRA_ACTION,
                    com.openmausbot.android.SurfacesActivity.ACTION_OPEN_WEB_SURFACE,
                )
                putExtra(com.openmausbot.android.SurfacesActivity.EXTRA_WEB_SURFACE, surface)
            },
        )
    }
}
