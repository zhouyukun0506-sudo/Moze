package com.openmausbot.android.feature.settings

import android.content.Context
import com.openmausbot.android.SettingsActivity

/**
 * Entry point from the native shell into the existing native Settings screens.
 *
 * Settings remain their own activity this wave (SettingsActivity owns a deep
 * page stack and the sibling design-system migration); the shell only needs a
 * single typed route so Home and the future shell Settings page call the same
 * thing. The next wave moves these pages onto the shell navigator.
 */
object SettingsRoute {

    fun open(context: Context, page: String? = null) {
        try {
            context.startActivity(SettingsActivity.intent(context, page))
        } catch (_: Throwable) {
            // A missing activity must never take the home screen down.
        }
    }
}
