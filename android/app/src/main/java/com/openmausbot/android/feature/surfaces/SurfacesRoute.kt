package com.openmausbot.android.feature.surfaces

import android.content.Context
import com.openmausbot.android.SurfacesActivity

/**
 * Entry point from the shell into the native phone-first surfaces
 * (Inbox / Rooms / Routines / Files / Usage).
 *
 * The surfaces still live in [SurfacesActivity] this wave; they are real native
 * pages already, so Home links to them instead of duplicating their data reads.
 * Wave 3 lifts their bodies onto the shell navigator (see
 * docs/ARCHITECTURE_MIGRATION.md).
 */
object SurfacesRoute {

    const val INBOX = "inbox"
    const val ROOMS = "rooms"
    const val ROUTINES = "routines"
    const val FILES = "files"
    const val USAGE = "usage"

    fun open(context: Context, surface: String) {
        try {
            context.startActivity(SurfacesActivity.intent(context, surface, fromHub = true))
        } catch (_: Throwable) {
            // Keep the app usable if the surface cannot be started.
        }
    }
}
