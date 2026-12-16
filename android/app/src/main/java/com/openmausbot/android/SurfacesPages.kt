package com.openmausbot.android

import android.content.Context
import com.openmausbot.android.core.nav.OmbPage
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.feature.surfaces.FilesPage
import com.openmausbot.android.feature.surfaces.HubPage
import com.openmausbot.android.feature.surfaces.InboxPage
import com.openmausbot.android.feature.surfaces.RoomDetailPage
import com.openmausbot.android.feature.surfaces.RoomsPage
import com.openmausbot.android.feature.surfaces.RoutineEditorPage
import com.openmausbot.android.feature.surfaces.RoutineHistoryPage
import com.openmausbot.android.feature.surfaces.RoutineRunPage
import com.openmausbot.android.feature.surfaces.RoutinesPage
import com.openmausbot.android.feature.surfaces.UsagePage

/**
 * The surface page registry: which screen a surface id maps to and how the
 * activity gets a root page for its launch intent.
 *
 * The bodies live in `feature/surfaces` (one file per surface family) and are
 * plain `OmbPage`s; this object only keeps the ids, the titles and the typed
 * constructors the activity and the in-app navigation use.
 */
object SurfacesPages {

    const val HUB = "hub"
    const val INBOX = "inbox"
    const val ROOMS = "rooms"
    const val ROUTINES = "routines"
    const val FILES = "files"
    const val USAGE = "usage"

    /** Every root surface id the web bridge and the shell may ask for. */
    val ROOTS: Set<String> = setOf(HUB, INBOX, ROOMS, ROUTINES, FILES, USAGE)

    fun isKnown(surface: String?): Boolean = surface?.trim()?.lowercase() in ROOTS

    /** The root page for a launch: a specific surface, or the hub for "hub"/unknown. */
    fun root(surface: String?): OmbPage = when (surface?.trim()?.lowercase()) {
        INBOX -> InboxPage()
        ROOMS -> RoomsPage()
        ROUTINES -> RoutinesPage()
        FILES -> FilesPage()
        USAGE -> UsagePage()
        else -> HubPage()
    }

    /** A page pushed from another surface ("go to X" in the screens sheet). */
    fun page(surface: String): OmbPage? = when (surface.trim().lowercase()) {
        HUB -> HubPage()
        INBOX -> InboxPage()
        ROOMS -> RoomsPage()
        ROUTINES -> RoutinesPage()
        FILES -> FilesPage()
        USAGE -> UsagePage()
        else -> null
    }

    fun roomDetail(roomId: String): OmbPage = RoomDetailPage(roomId)

    fun routineEditor(routineId: String?): OmbPage = RoutineEditorPage(routineId)

    fun routineHistory(routineId: String): OmbPage = RoutineHistoryPage(routineId)

    fun routineRun(routineId: String, runId: String): OmbPage = RoutineRunPage(routineId, runId)

    fun title(context: Context, surface: String?): String = when (surface?.trim()?.lowercase()) {
        INBOX -> context.getString(R.string.surfaces_inbox_title)
        ROOMS -> context.getString(R.string.surfaces_rooms_title)
        ROUTINES -> context.getString(R.string.surfaces_routines_title)
        FILES -> context.getString(R.string.surfaces_files_title)
        USAGE -> context.getString(R.string.surfaces_usage_title)
        else -> context.getString(R.string.surfaces_hub_title)
    }

    /** The current page as a route id, for the hosting activity's diagnostics. */
    fun idOf(page: OmbPage): String = page.id
}
