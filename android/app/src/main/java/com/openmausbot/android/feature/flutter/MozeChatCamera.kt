package com.openmausbot.android.feature.flutter

import android.content.Context
import android.view.Surface
import android.view.View
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.core.UseCaseGroup
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.core.view.doOnLayout
import androidx.lifecycle.lifecycleScope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import kotlinx.coroutines.launch

internal class MozeChatCameraFactory(
    private val activity: FlutterHomeActivity,
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        MozeChatCamera(activity, messenger, viewId)
}

private class MozeChatCamera(
    private val activity: FlutterHomeActivity,
    messenger: BinaryMessenger,
    viewId: Int,
) : PlatformView {
    private val view = PreviewView(activity).apply {
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        scaleType = PreviewView.ScaleType.FILL_CENTER
    }
    private val workspace = runCatching { activity.attachmentWorkspace() }.getOrNull()
    private val executor = ContextCompat.getMainExecutor(activity)
    private val channel = MethodChannel(messenger, "com.openmausbot.android/chat-camera/$viewId")
    private var provider: ProcessCameraProvider? = null
    private var preview: Preview? = null
    private var capture: ImageCapture? = null
    private var capturedFile: File? = null
    private var useFront = false
    private var closed = false
    private var uploading = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> start(result)
                "flip" -> flip(result)
                "capture" -> capturePhoto(result)
                "retake" -> {
                    discardPhoto()
                    result.success(null)
                }
                "use" -> attachPhoto(result)
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = view

    private fun start(result: MethodChannel.Result) = view.doOnLayout {
        if (closed) {
            result.error("camera_closed", null, null)
            return@doOnLayout
        }
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            if (closed) {
                result.error("camera_closed", null, null)
                return@addListener
            }
            try {
                val ready = future.get()
                provider = ready
                useFront = !ready.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)
                bind(ready)
                result.success(ready.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) &&
                    ready.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA))
            } catch (error: Exception) {
                result.error("camera_unavailable", error.message, null)
            }
        }, executor)
    }

    private fun flip(result: MethodChannel.Result) {
        val ready = provider ?: return result.error("camera_unavailable", null, null)
        val previous = useFront
        useFront = !useFront
        try {
            bind(ready)
            result.success(null)
        } catch (error: Exception) {
            useFront = previous
            runCatching { bind(ready) }
            result.error("camera_unavailable", error.message, null)
        }
    }

    private fun bind(ready: ProcessCameraProvider) {
        unbind()
        val selector = if (useFront) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
        val nextPreview = Preview.Builder().build().also { it.setSurfaceProvider(view.surfaceProvider) }
        val nextCapture = ImageCapture.Builder()
            .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
            .build()
        val group = UseCaseGroup.Builder()
            .addUseCase(nextPreview)
            .addUseCase(nextCapture)
        view.viewPort?.let(group::setViewPort)
        ready.bindToLifecycle(activity, selector, group.build())
        preview = nextPreview
        capture = nextCapture
    }

    private fun unbind() {
        val current = listOfNotNull(preview, capture)
        if (current.isNotEmpty()) provider?.unbind(*current.toTypedArray())
        preview = null
        capture = null
    }

    private fun capturePhoto(result: MethodChannel.Result) {
        val camera = capture ?: return result.error("camera_unavailable", null, null)
        val file = try {
            activity.newChatCameraFile()
        } catch (error: Exception) {
            return result.error("camera_capture_failed", error.message, null)
        }
        camera.targetRotation = view.display?.rotation ?: Surface.ROTATION_0
        camera.takePicture(
            ImageCapture.OutputFileOptions.Builder(file).setMetadata(
                ImageCapture.Metadata().apply { isReversedHorizontal = useFront },
            ).build(),
            executor,
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(output: ImageCapture.OutputFileResults) {
                    if (closed) {
                        file.delete()
                        result.error("camera_closed", null, null)
                    } else {
                        discardPhoto()
                        capturedFile = file
                        result.success(file.absolutePath)
                    }
                }

                override fun onError(error: ImageCaptureException) {
                    file.delete()
                    result.error("camera_capture_failed", error.message, null)
                }
            },
        )
    }

    private fun attachPhoto(result: MethodChannel.Result) {
        val file = capturedFile ?: return result.error("camera_empty", null, null)
        val expectedWorkspace = workspace ?: return result.error("attachment_workspace_changed", "Reopen the camera in this workspace.", null)
        if (uploading) return result.error("attachment_upload_busy", null, null)
        uploading = true
        activity.lifecycleScope.launch {
            try {
                result.success(activity.uploadChatCameraPhoto(file, expectedWorkspace))
            } catch (error: Exception) {
                result.error("attachment_upload_failed", error.message, null)
            } finally {
                uploading = false
                if (closed) discardPhoto()
            }
        }
    }

    private fun discardPhoto() {
        capturedFile?.delete()
        capturedFile = null
    }

    override fun dispose() {
        closed = true
        channel.setMethodCallHandler(null)
        unbind()
        if (!uploading) discardPhoto()
    }
}
