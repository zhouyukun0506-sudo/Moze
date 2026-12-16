package com.openmausbot.android.feature.flutter

import android.app.Dialog
import android.app.Activity
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.openmausbot.android.R
import com.google.android.material.button.MaterialButton
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** One-shot QR reader. The camera is opened only after the user taps Scan. */
internal class MozePairingQrScanner(
    private val activity: FlutterHomeActivity,
    private val onResult: (String?, String?) -> Unit,
) {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val scanner = BarcodeScanning.getClient(
        BarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .build(),
    )
    private val dialog = Dialog(activity, R.style.Theme_OpenMausBot)
    private var provider: ProcessCameraProvider? = null
    private var previewUseCase: Preview? = null
    private var analysis: ImageAnalysis? = null
    @Volatile
    private var finished = false
    private var resourcesClosed = false

    fun show() {
        val surface = ContextCompat.getColor(activity, R.color.omb_surface)
        val foreground = ContextCompat.getColor(activity, R.color.omb_text)
        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(surface)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, windowInsets ->
            val bars = windowInsets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
            )
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            windowInsets
        }
        val toolbar = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(56)
            setPadding(dp(8), dp(4), dp(20), dp(4))
        }
        val close = ImageButton(activity).apply {
            contentDescription = activity.getString(android.R.string.cancel)
            setImageResource(R.drawable.ic_close)
            imageTintList = ColorStateList.valueOf(foreground)
            val backgroundAttr = android.util.TypedValue()
            context.theme.resolveAttribute(android.R.attr.selectableItemBackgroundBorderless, backgroundAttr, true)
            setBackgroundResource(backgroundAttr.resourceId)
            setOnClickListener { finish(null, null) }
        }
        val title = TextView(activity).apply {
            setText(R.string.moze_pairing_scan_title)
            setTextColor(foreground)
            textSize = 20f
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(dp(8), 0, 0, 0)
        }
        ViewCompat.setAccessibilityHeading(title, true)
        toolbar.addView(close, LinearLayout.LayoutParams(dp(48), dp(48)))
        toolbar.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val preview = PreviewView(activity).apply {
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FILL_CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val frame = object : View(activity) {
            private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            private val outline = Path()
            private val area = RectF()

            override fun onDraw(canvas: Canvas) {
                val size = minOf(width, height) * 0.68f
                val left = (width - size) / 2f
                val top = (height - size) / 2f
                area.set(left, top, left + size, top + size)
                outline.reset()
                outline.fillType = Path.FillType.EVEN_ODD
                outline.addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
                outline.addRoundRect(area, dp(16).toFloat(), dp(16).toFloat(), Path.Direction.CW)
                paint.style = Paint.Style.FILL
                paint.color = 0x80141418.toInt()
                canvas.drawPath(outline, paint)
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = dp(2).toFloat()
                paint.color = foreground
                canvas.drawRoundRect(area, dp(16).toFloat(), dp(16).toFloat(), paint)
            }
        }.apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }
        val viewfinder = FrameLayout(activity).apply {
            setBackgroundColor(Color.rgb(13, 13, 16))
            addView(preview, FrameLayout.LayoutParams(-1, -1))
            addView(frame, FrameLayout.LayoutParams(-1, -1))
        }
        val hint = TextView(activity).apply {
            setText(R.string.moze_pairing_scan_hint)
            setTextColor(0xffc3c3cd.toInt())
            textSize = 14f
            gravity = Gravity.CENTER
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        val chooseImage = MaterialButton(activity, null, com.google.android.material.R.attr.materialButtonOutlinedStyle).apply {
            setText(R.string.moze_pairing_scan_photo)
            setTextColor(foreground)
            strokeColor = ColorStateList.valueOf(0xff696973.toInt())
            iconTint = ColorStateList.valueOf(foreground)
            setIconResource(R.drawable.ic_photo)
            iconGravity = MaterialButton.ICON_GRAVITY_TEXT_START
            isAllCaps = false
            minHeight = dp(48)
            setOnClickListener {
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    type = "image/*"
                    addCategory(Intent.CATEGORY_OPENABLE)
                }
                activity.startActivityForResult(intent, REQUEST_IMAGE)
            }
        }
        val actions = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), dp(16), dp(24), dp(12))
            addView(hint)
            addView(chooseImage, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(12) })
        }
        root.addView(toolbar)
        root.addView(viewfinder, LinearLayout.LayoutParams(-1, 0, 1f))
        root.addView(actions)
        dialog.setContentView(root)
        dialog.setOnCancelListener { finish(null, null) }
        dialog.setOnDismissListener { unbind() }
        dialog.window?.let { window ->
            window.setBackgroundDrawable(ColorDrawable(surface))
            WindowCompat.setDecorFitsSystemWindows(window, false)
            WindowCompat.getInsetsController(window, root).apply {
                isAppearanceLightStatusBars = false
                isAppearanceLightNavigationBars = false
            }
        }
        dialog.show()
        dialog.window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)

        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            if (finished) return@addListener
            try {
                val camera = future.get()
                provider = camera
                val previewStream = Preview.Builder().build().also {
                    it.setSurfaceProvider(preview.surfaceProvider)
                }
                val analyzer = ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build()
                analyzer.setAnalyzer(executor) { proxy ->
                    val media = proxy.image
                    if (media == null || finished) {
                        proxy.close()
                    } else {
                        scanner.process(InputImage.fromMediaImage(media, proxy.imageInfo.rotationDegrees))
                            .addOnSuccessListener { codes ->
                                val value = pairingLink(codes)
                                if (value != null) finish(value, null)
                            }
                            .addOnFailureListener { /* Keep scanning; malformed frames are not pairing failures. */ }
                            .addOnCompleteListener { proxy.close() }
                    }
                }
                previewUseCase = previewStream
                analysis = analyzer
                val selector = if (camera.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)) {
                    CameraSelector.DEFAULT_BACK_CAMERA
                } else {
                    CameraSelector.DEFAULT_FRONT_CAMERA
                }
                camera.bindToLifecycle(activity, selector, previewStream, analyzer)
            } catch (error: Exception) {
                Log.w(TAG, "Pairing camera could not start", error)
                releaseCamera()
                preview.visibility = View.GONE
                frame.visibility = View.GONE
                hint.setText(R.string.moze_pairing_camera_unavailable)
            }
        }, ContextCompat.getMainExecutor(activity))
    }

    fun cancel() = finish(null, null)

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_IMAGE) return false
        if (resultCode != Activity.RESULT_OK) {
            return true
        }
        val uri: Uri? = data?.data
        if (uri == null) {
            finish(null, "无法读取所选图片。")
            return true
        }
        runCatching { InputImage.fromFilePath(activity, uri) }
            .onSuccess { image ->
                scanner.process(image)
                    .addOnSuccessListener { codes ->
                        val value = pairingLink(codes)
                        if (value != null) finish(value, null)
                        else finish(null, "图片中没有识别到配对二维码。")
                    }
                    .addOnFailureListener { error ->
                        finish(null, error.localizedMessage ?: "无法识别所选二维码。")
                    }
            }
            .onFailure { error -> finish(null, error.localizedMessage ?: "无法读取所选图片。") }
        return true
    }

    private fun finish(value: String?, error: String?) {
        if (finished) return
        finished = true
        unbind()
        dialog.dismiss()
        onResult(value, error)
    }

    private fun unbind() {
        if (resourcesClosed) return
        resourcesClosed = true
        releaseCamera()
        scanner.close()
        executor.shutdown()
    }

    private fun releaseCamera() {
        analysis?.clearAnalyzer()
        val useCases = listOfNotNull(previewUseCase, analysis)
        if (useCases.isNotEmpty()) provider?.unbind(*useCases.toTypedArray())
        previewUseCase = null
        analysis = null
        provider = null
    }

    private fun pairingLink(codes: List<Barcode>): String? =
        codes.asSequence().mapNotNull { it.rawValue }.firstOrNull { value ->
            val link = Uri.parse(value)
            link.scheme == "openmausbot" && link.authority == "pair"
        }

    private fun dp(value: Int): Int = (value * activity.resources.displayMetrics.density).toInt()

    private companion object {
        const val TAG = "MozePairingQrScanner"
        const val REQUEST_IMAGE = 7820
    }
}
