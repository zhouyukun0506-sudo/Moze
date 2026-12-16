package com.openmausbot.android.feature.flutter

import android.Manifest
import android.app.Dialog
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.view.Gravity
import android.view.Surface
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** No file path or provider URI can enter this flow. Only the newly encoded
 * JPEG actually shown for review can be released, and only once. */
internal class PhonePhotoReview {
    private enum class Step { READY, CAPTURING, REVIEW, CLOSED }
    private var step = Step.READY
    private var image: ByteArray? = null

    fun shutter() {
        check(step == Step.READY)
        step = Step.CAPTURING
    }

    fun preview(jpeg: ByteArray) {
        check(step == Step.CAPTURING)
        require(jpeg.size in 4..MAX_BYTES && jpeg[0] == 0xff.toByte() && jpeg[1] == 0xd8.toByte() &&
            jpeg[jpeg.lastIndex - 1] == 0xff.toByte() && jpeg.last() == 0xd9.toByte())
        // Only accept our fresh Bitmap.compress output. Reject APP1 markers
        // (EXIF/XMP) as an additional guard against accidental passthrough.
        for (i in 1 until jpeg.lastIndex) {
            require(jpeg[i] != 0xff.toByte() || jpeg[i + 1] != 0xe1.toByte())
        }
        image = jpeg.copyOf()
        step = Step.REVIEW
    }

    fun retake() {
        check(step == Step.REVIEW)
        close()
        step = Step.READY
    }

    fun send(checkLive: () -> Unit): Map<String, Any?> {
        check(step == Step.REVIEW)
        try {
            checkLive()
            val data = Base64.getEncoder().encodeToString(checkNotNull(image))
            checkLive()
            return mapOf("name" to "Moze-${UUID.randomUUID()}.jpg", "data" to data)
        } finally {
            close()
        }
    }

    fun close() {
        image?.fill(0)
        image = null
        step = Step.CLOSED
    }

    companion object {
        const val MAX_BYTES = 256 * 1024
    }
}

/** Called after the phone has approved the paired Mac request. The camera
 * never launches a different Activity or creates a photo in shared storage. */
internal object PhoneRelayPhoto {
    suspend fun capture(activity: FlutterHomeActivity, gate: () -> Unit): Map<String, Any?> =
        withContext(Dispatchers.Main.immediate) {
            val zh = activity.resources.configuration.locales[0].language == "zh"
            fun t(en: String, cn: String) = if (zh) cn else en
            withContext(Dispatchers.IO) { gate() }
            check(activity.hasWindowFocus() && !activity.isFinishing && !activity.isDestroyed &&
                activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
            if (activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                Toast.makeText(activity, t("Allow Camera in Settings → Apps → Moze → Permissions, then try again.",
                    "请在系统设置 → 应用 → Moze → 权限中允许相机，然后重试。"), Toast.LENGTH_LONG).show()
                error("camera_permission")
            }

            val scope = CoroutineScope(coroutineContext + SupervisorJob(coroutineContext[Job]))
            val done = CompletableDeferred<Map<String, Any?>>()
            val executor = ContextCompat.getMainExecutor(activity)
            val review = PhonePhotoReview()
            val preview = PreviewView(activity).apply {
                scaleType = PreviewView.ScaleType.FIT_CENTER
                implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            }
            val still = ImageView(activity).apply {
                scaleType = ImageView.ScaleType.FIT_CENTER
                visibility = View.GONE
                contentDescription = t("Photo to send", "待发送照片")
            }
            val label = TextView(activity).apply {
                gravity = Gravity.CENTER
                textSize = 17f
                setTextColor(Color.WHITE)
                text = t("Take a photo for the paired Mac", "拍照发给已配对的 Mac")
            }
            fun button(en: String, cn: String) = Button(activity).apply {
                text = t(en, cn)
                isAllCaps = false
                filterTouchesWhenObscured = true
            }
            val cancel = button("Cancel", "取消")
            val shutter = button("Take photo", "拍照").apply { isEnabled = false }
            val retake = button("Retake", "重拍").apply { visibility = View.GONE; isEnabled = false }
            val send = button("Send", "确认发送").apply { visibility = View.GONE; isEnabled = false }
            val bar = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                listOf(cancel, shutter, retake, send).forEach {
                    addView(it, LinearLayout.LayoutParams(0, -2, 1f))
                }
            }
            val content = LinearLayout(activity).apply {
                setBackgroundColor(Color.BLACK)
                orientation = LinearLayout.VERTICAL
                val p = (12 * resources.displayMetrics.density).toInt()
                setPadding(p, p, p, p)
                addView(label, -1, -2)
                addView(FrameLayout(activity).apply {
                    addView(preview, -1, -1)
                    addView(still, -1, -1)
                }, LinearLayout.LayoutParams(-1, 0, 1f))
                addView(bar, -1, -2)
            }

            var provider: ProcessCameraProvider? = null
            var live: Preview? = null
            var camera: ImageCapture? = null
            fun unbind() {
                val owned = listOfNotNull(live, camera)
                live = null
                camera = null
                if (owned.isNotEmpty()) runCatching { provider?.unbind(*owned.toTypedArray()) }
            }
            fun stop() {
                unbind()
                review.close()
                done.completeExceptionally(IllegalStateException("camera_closed"))
            }
            var started = false
            var start: () -> Unit = {}
            val dialog = object : Dialog(activity, android.R.style.Theme_Material_NoActionBar) {
                override fun onWindowFocusChanged(hasFocus: Boolean) {
                    super.onWindowFocusChanged(hasFocus)
                    if (hasFocus && !started && !done.isCompleted) {
                        started = true
                        start()
                    } else if (!hasFocus && started) stop()
                }
            }
            dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            dialog.setContentView(content)
            dialog.setOnDismissListener { stop() }
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_DESTROY) stop()
            }

            fun foreground() {
                check(!done.isCompleted && dialog.isShowing && content.hasWindowFocus() &&
                    activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                    !activity.isFinishing && !activity.isDestroyed &&
                    activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
            }
            suspend fun verify() {
                withContext(Dispatchers.IO) { gate() }
                foreground()
            }
            fun guarded(action: suspend () -> Unit) {
                scope.launch {
                    try {
                        verify()
                        action()
                    } catch (_: Exception) { stop() }
                }
            }
            start = {
                guarded {
                    val future = ProcessCameraProvider.getInstance(activity)
                    future.addListener({
                        guarded {
                            val ready = future.get()
                            provider = ready
                            val selector = if (ready.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA))
                                CameraSelector.DEFAULT_BACK_CAMERA else CameraSelector.DEFAULT_FRONT_CAMERA
                            val finder = Preview.Builder().build().also { it.setSurfaceProvider(preview.surfaceProvider) }
                            val shot = ImageCapture.Builder()
                                .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY).build()
                            live = finder
                            camera = shot
                            ready.bindToLifecycle(activity, selector, finder, shot)
                            shutter.isEnabled = true
                        }
                    }, executor)
                }
            }

            cancel.setOnClickListener { stop() }
            retake.setOnClickListener {
                retake.isEnabled = false
                send.isEnabled = false
                guarded {
                    review.retake()
                    still.setImageDrawable(null)
                    still.visibility = View.GONE
                    preview.visibility = View.VISIBLE
                    send.visibility = View.GONE
                    retake.visibility = View.GONE
                    shutter.visibility = View.VISIBLE
                    label.text = t("Take a photo for the paired Mac", "拍照发给已配对的 Mac")
                    start()
                }
            }
            send.setOnClickListener {
                send.isEnabled = false
                retake.isEnabled = false
                guarded {
                    val value = review.send(::foreground)
                    verify()
                    done.complete(value)
                }
            }
            shutter.setOnClickListener {
                shutter.isEnabled = false
                guarded {
                    review.shutter()
                    val shot = checkNotNull(camera)
                    shot.targetRotation = preview.display?.rotation ?: Surface.ROTATION_0
                    shot.takePicture(executor, object : ImageCapture.OnImageCapturedCallback() {
                        override fun onCaptureSuccess(image: ImageProxy) {
                            if (done.isCompleted || !scope.isActive) {
                                image.close()
                                return
                            }
                            try {
                                foreground()
                                check(image.format == ImageFormat.JPEG)
                                val rotation = image.imageInfo.rotationDegrees
                                val buffer = image.planes.single().buffer
                                check(buffer.remaining() in 1..(24 * 1024 * 1024))
                                val raw = ByteArray(buffer.remaining()).also { buffer.get(it) }
                                unbind()
                                guarded {
                                    val jpeg = try { withContext(Dispatchers.Default) { encode(raw, rotation) } }
                                        finally { raw.fill(0) }
                                    try {
                                        verify()
                                        review.preview(jpeg)
                                        still.setImageBitmap(checkNotNull(BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)))
                                    } finally { jpeg.fill(0) }
                                    still.visibility = View.VISIBLE
                                    preview.visibility = View.GONE
                                    label.text = t("Send this photo to the paired Mac?", "发送这张照片到已配对的 Mac？")
                                    shutter.visibility = View.GONE
                                    retake.visibility = View.VISIBLE
                                    send.visibility = View.VISIBLE
                                    // A second tap of the shutter must not confirm an unseen frame.
                                    still.postDelayed({
                                        if (!done.isCompleted && still.isShown) {
                                            retake.isEnabled = true
                                            send.isEnabled = true
                                        }
                                    }, 400L)
                                }
                            } catch (_: Exception) { stop() } finally { image.close() }
                        }

                        override fun onError(exception: ImageCaptureException) = stop()
                    })
                }
            }
            try {
                activity.lifecycle.addObserver(observer)
                dialog.show()
                dialog.window?.setLayout(-1, -1)
                scope.launch {
                    while (isActive && !done.isCompleted) {
                        delay(1500)
                        if (started && !done.isCompleted) {
                            try { verify() } catch (_: Exception) { stop() }
                        }
                    }
                }
                val value = checkNotNull(withTimeoutOrNull(55_000) { done.await() })
                withContext(Dispatchers.IO) { gate() }
                check(activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                    dialog.isShowing && content.hasWindowFocus())
                value
            } finally {
                scope.cancel()
                review.close()
                activity.lifecycle.removeObserver(observer)
                unbind()
                still.setImageDrawable(null)
                dialog.setOnDismissListener(null)
                if (dialog.isShowing) dialog.dismiss()
            }
        }

    private fun encode(raw: ByteArray, rotation: Int): ByteArray {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(raw, 0, raw.size, options)
        check(options.outWidth in 1..32768 && options.outHeight in 1..32768)
        options.inJustDecodeBounds = false
        while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize.coerceAtLeast(1) > 1600) {
            options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
        }
        var image = checkNotNull(BitmapFactory.decodeByteArray(raw, 0, raw.size, options))
        try {
            if (rotation != 0) {
                check(rotation == 90 || rotation == 180 || rotation == 270)
                val rotated = Bitmap.createBitmap(image, 0, 0, image.width, image.height,
                    Matrix().apply { postRotate(rotation.toFloat()) }, true)
                if (rotated !== image) image.recycle()
                image = rotated
            }
            repeat(4) {
                for (quality in listOf(87, 76, 65, 50)) {
                    val out = ByteArrayOutputStream()
                    check(image.compress(Bitmap.CompressFormat.JPEG, quality, out))
                    if (out.size() <= PhonePhotoReview.MAX_BYTES) return out.toByteArray()
                }
                val small = Bitmap.createScaledBitmap(image, maxOf(1, image.width / 2), maxOf(1, image.height / 2), true)
                if (small !== image) image.recycle()
                image = small
            }
            error("photo_limit")
        } finally { image.recycle() }
    }
}
