package com.openmausbot.android.core.ui

import android.view.View
import android.widget.ScrollView
import androidx.core.view.doOnLayout

/**
 * Captures the small amount of scroll state a Kotlin-Views page needs when a
 * data refresh rebuilds its content. Keeping this in the page owner avoids
 * saving Activity-wide bundles for every transient screen.
 */
object OmbScrollMemory {
    fun capture(view: View?): Int = (view as? ScrollView)?.scrollY ?: 0

    fun restore(view: View?, position: Int) {
        val scroll = view as? ScrollView ?: return
        if (position <= 0) return
        scroll.doOnLayout { scroll.scrollTo(0, position) }
    }
}
