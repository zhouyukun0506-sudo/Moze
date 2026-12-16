package com.openmausbot.android.core.nav

import androidx.activity.ComponentActivity

/**
 * Single entry point for every visible back affordance.
 *
 * Top-bar back buttons call this instead of popping a navigator directly, so
 * sheets, page-local overlays and the page stack are handled by the same
 * OnBackPressedDispatcher as the system gesture.
 */
fun ComponentActivity.dispatchOmbBack() {
    onBackPressedDispatcher.onBackPressed()
}

fun OmbPageHost.dispatchBack() {
    activity.dispatchOmbBack()
}
