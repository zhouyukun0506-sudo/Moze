package com.openmausbot.android

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.webkit.WebView
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.WindowCompat

/**
 * Each captured web route gets a native window. With no local callback active,
 * Android owns the entire cross-activity back gesture and its animation.
 */
internal class WebBackActivity : ComponentActivity() {
    private var stack: WebBackWindows? = null
    private var localBack: WebPredictiveBack? = null
    private var webAlreadyNavigated = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val content = FrameLayout(this)
        setContentView(content)
        stack = WebBackWindows.claim(this, content, intent.getIntExtra(WebBackWindows.EXTRA_ID, -1))
        if (stack == null) finish()
    }

    fun installBack(web: WebView) {
        localBack = WebPredictiveBack(this, web)
    }

    fun setLocalBack(enabled: Boolean) {
        localBack?.setAvailable(enabled)
    }

    private var micHandler: ((Boolean) -> Unit)? = null
    private val micPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val handler = micHandler
        micHandler = null
        handler?.invoke(granted)
    }

    /** Mic permission asked from this window, so the dialog really appears and reports back. */
    fun requestMicPermission(handler: (Boolean) -> Unit) {
        if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            handler(true)
            return
        }
        micHandler = handler
        micPermission.launch(android.Manifest.permission.RECORD_AUDIO)
    }

    private var pickHandler: ((Int, Intent?) -> Unit)? = null
    private val filePicker = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val handler = pickHandler
        pickHandler = null
        handler?.invoke(result.resultCode, result.data)
    }

    /** A file chooser launched while this window is on top; the result must come back here. */
    fun pickFile(intent: Intent, handler: (Int, Intent?) -> Unit) {
        pickHandler = handler
        filePicker.launch(intent)
    }

    fun closeAfterWebNavigation() {
        webAlreadyNavigated = true
        finish()
    }

    /**
     * The web view performs the visible transition behind a still-image preview,
     * so the window switch itself must be instant. The platform's default
     * cross-fade showed both screens half-transparent for a few frames (the
     * "flash"); matching the open path's override keeps the reveal seamless.
     */
    override fun finish() {
        super.finish()
        overridePendingTransition(0, 0)
    }

    private fun returnWebView() {
        stack?.returning(this, invokeWebBack = !webAlreadyNavigated)
        stack = null
    }

    override fun onStop() {
        if (isFinishing) returnWebView()
        super.onStop()
    }

    override fun onDestroy() {
        if (isFinishing) returnWebView()
        super.onDestroy()
    }
}
