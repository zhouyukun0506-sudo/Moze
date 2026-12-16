package com.openmausbot.android

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.ImageView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import java.lang.ref.WeakReference

/** Gives routed web screens native windows while preserving one live WebView and its session. */
internal class WebBackWindows(
    private val main: MainActivity,
    private val web: WebView,
) {
    private class Entry(
        val id: Int,
        val previousContent: FrameLayout,
        val preview: ImageView,
        val webLayout: FrameLayout.LayoutParams,
        var activity: WebBackActivity? = null,
    )

    private val entries = mutableListOf<Entry>()
    private val handler = Handler(Looper.getMainLooper())
    private var pending: Entry? = null
    private var opening: Int? = null
    private var disposed = false

    val currentActivity: Activity get() = entries.lastOrNull()?.activity ?: main

    fun open(id: Int) {
        val source = currentActivity
        val container = web.parent as? FrameLayout
        val imeVisible = ViewCompat.getRootWindowInsets(web)?.isVisible(WindowInsetsCompat.Type.ime()) == true
        if (Build.VERSION.SDK_INT < 34 || disposed || opening != null ||
            source.isFinishing || source.isInMultiWindowMode || !source.hasWindowFocus() ||
            web.width < 1 || web.height < 1 || imeVisible || entries.size >= 6 || container == null
        ) {
            opened(id, false)
            return
        }
        val position = IntArray(2)
        web.getLocationInWindow(position)
        val crop = Rect(position[0], position[1], position[0] + web.width, position[1] + web.height)
        val scale = minOf(1f, 1080f / web.width)
        val bitmap = Bitmap.createBitmap(
            (web.width * scale).toInt().coerceAtLeast(1),
            (web.height * scale).toInt().coerceAtLeast(1),
            Bitmap.Config.ARGB_8888,
        )
        opening = id
        val failed = Runnable { fail(id) }
        handler.postDelayed(failed, 1400)
        try {
            PixelCopy.request(source.window, crop, bitmap, { result ->
                if (opening != id) return@request
                if (result != PixelCopy.SUCCESS || web.parent !== container || !source.hasWindowFocus()) {
                    fail(id)
                    return@request
                }
                val preview = ImageView(source).apply {
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    scaleType = ImageView.ScaleType.FIT_XY
                    setImageBitmap(bitmap)
                }
                val layout = FrameLayout.LayoutParams(web.layoutParams as FrameLayout.LayoutParams)
                container.addView(preview, container.indexOfChild(web), FrameLayout.LayoutParams(layout))
                pending = Entry(id, container, preview, layout)
                owner = WeakReference(this)
                try {
                    source.startActivity(Intent(source, WebBackActivity::class.java).putExtra(EXTRA_ID, id))
                    @Suppress("DEPRECATION")
                    source.overridePendingTransition(0, 0)
                } catch (_: RuntimeException) {
                    fail(id)
                }
            }, handler)
        } catch (_: RuntimeException) {
            fail(id)
        }
    }

    private fun fail(id: Int) {
        if (opening != id) return
        opening = null
        pending?.let { it.previousContent.removeView(it.preview) }
        pending = null
        opened(id, false)
    }

    private fun opened(id: Int, success: Boolean) {
        if (!disposed) web.evaluateJavascript("window.__ombNativeWindowOpened?.($id,$success)", null)
    }

    private fun attach(activity: WebBackActivity, content: FrameLayout, id: Int): Boolean {
        val entry = pending?.takeIf { it.id == id && opening == id } ?: return false
        pending = null
        opening = null
        entry.activity = activity
        entries.add(entry)
        moveWebView(content, FrameLayout.LayoutParams(entry.webLayout))
        activity.installBack(web)
        main.installWebWindowInsets(content)
        main.refreshWebWindowBars()
        opened(id, true)
        return true
    }

    fun setLocalBack(id: Int, enabled: Boolean) {
        entries.lastOrNull()?.takeIf { it.id == id }?.activity?.setLocalBack(enabled)
    }

    fun close(id: Int) {
        entries.lastOrNull()?.takeIf { it.id == id }?.activity?.closeAfterWebNavigation()
    }

    fun returning(activity: WebBackActivity, invokeWebBack: Boolean) {
        val entry = entries.lastOrNull()?.takeIf { it.activity === activity } ?: return
        entries.removeAt(entries.lastIndex)
        if (disposed || main.isDestroyed || main.isFinishing) return
        moveWebView(entry.previousContent, entry.webLayout)
        ViewCompat.requestApplyInsets(entry.previousContent)
        main.refreshWebWindowBars()
        web.evaluateJavascript("window.__ombNativeWindowClosed?.(${entry.id},$invokeWebBack)") {
            web.postOnAnimation {
                web.postVisualStateCallback(entry.id.toLong(), object : WebView.VisualStateCallback() {
                    override fun onComplete(requestId: Long) {
                        entry.previousContent.removeView(entry.preview)
                    }
                })
            }
        }
        handler.postDelayed({ entry.previousContent.removeView(entry.preview) }, 450)
    }

    private fun moveWebView(content: FrameLayout, layout: FrameLayout.LayoutParams) {
        (web.parent as? ViewGroup)?.removeView(web)
        content.addView(web, 0, layout)
    }

    fun dispose() {
        disposed = true
        pending?.let { it.previousContent.removeView(it.preview) }
        pending = null
        opening = null
        entries.asReversed().forEach { it.activity?.closeAfterWebNavigation() }
        entries.clear()
    }

    companion object {
        const val EXTRA_ID = "web_back_window"
        private var owner: WeakReference<WebBackWindows>? = null

        fun claim(activity: WebBackActivity, content: FrameLayout, id: Int): WebBackWindows? =
            owner?.get()?.takeIf { it.attach(activity, content, id) }
    }
}
