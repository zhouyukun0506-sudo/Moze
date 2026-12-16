package com.openmausbot.android.feature.flutter

import android.app.AlertDialog
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.MediaController
import android.widget.VideoView
import androidx.core.content.FileProvider
import androidx.lifecycle.lifecycleScope
import com.openmausbot.android.BackendClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

internal class MozeBoardChannel(
    private val activity: FlutterHomeActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "com.openmausbot.android/moze-board")
    private val boardRoot = "/api/moze/boards"
    private val keyPattern = Regex("[A-Za-z0-9_-]{1,100}")

    init {
        channel.setMethodCallHandler(::handle)
    }

    fun close() = channel.setMethodCallHandler(null)

    private class BoardRequestException(message: String, val status: Int) : IOException(message)

    private fun MethodCall.key(name: String): String =
        argument<String>(name)?.takeIf(keyPattern::matches) ?: throw IOException("Invalid board identifier")

    private fun MethodCall.payload(): String = JSONObject(argument<Map<*, *>>("payload") ?: emptyMap<Any, Any>()).toString()

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        activity.lifecycleScope.launch {
            try {
                when (call.method) {
                    "openLink" -> {
                        val raw = call.argument<String>("url").orEmpty().trim()
                        val normalized = if (raw.startsWith("www.", ignoreCase = true)) "https://$raw" else raw
                        val uri = Uri.parse(normalized)
                        val scheme = uri.scheme?.lowercase()
                        if (scheme !in listOf("http", "https") || uri.host.isNullOrBlank()) throw IOException("Invalid web link")
                        val intent = Intent(Intent.ACTION_VIEW, uri)
                            .addCategory(Intent.CATEGORY_BROWSABLE)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        activity.startActivity(intent)
                        result.success(null)
                    }
                    "openAttachment" -> {
                        val file = withContext(Dispatchers.IO) { download(call) }
                        open(file, call.argument<String>("language") == "zh")
                        result.success(null)
                    }
                    "saveAttachment" -> {
                        val file = withContext(Dispatchers.IO) { download(call) }
                        if (Build.VERSION.SDK_INT >= 29) {
                            withContext(Dispatchers.IO) { saveToDownloads(file) }
                            result.success(true)
                        } else {
                            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file.path)
                            val intent = Intent(Intent.ACTION_SEND).setType(file.mime)
                                .putExtra(Intent.EXTRA_STREAM, uri)
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            activity.startActivity(Intent.createChooser(intent, file.label))
                            result.success(false)
                        }
                    }
                    "thumbnail" -> result.success(withContext(Dispatchers.IO) {
                        val file = download(call)
                        try { thumbnail(file) } finally { file.path.delete() }
                    })
                    else -> result.success(withContext(Dispatchers.IO) { request(call) })
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                val details = (error as? BoardRequestException)?.let { mapOf("status" to it.status) }
                result.error("moze_board", error.message ?: "The board could not be opened", details)
            }
        }
    }

    private fun request(call: MethodCall): Any? {
        var method = "GET"
        var body: String? = null
        val path = when (call.method) {
            "list" -> {
                val threadId = call.argument<String>("threadId")
                if (!threadId.isNullOrEmpty()) "$boardRoot?threadId=${call.key("threadId")}" else boardRoot
            }
            "create" -> {
                method = "POST"
                body = call.payload()
                boardRoot
            }
            "get" -> "$boardRoot/${call.key("boardId")}"
            "changes" -> "$boardRoot/${call.key("boardId")}/changes?after=${call.argument<Number>("after")?.toLong() ?: 0}"
            "edit" -> {
                method = "PATCH"
                body = call.payload()
                "$boardRoot/${call.key("boardId")}"
            }
            "putBlock", "removeBlock" -> {
                method = if (call.method == "putBlock") "PUT" else "DELETE"
                if (method == "PUT") body = call.payload()
                "$boardRoot/${call.key("boardId")}/blocks/${call.key("blockId")}"
            }
            "delete" -> {
                method = "DELETE"
                "$boardRoot/${call.key("boardId")}"
            }
            "getUsage" -> "/api/moze/opencode-go/usage?refresh=${if (call.argument<Boolean>("refresh") == true) 1 else 0}"
            "vpsConfig" -> "/api/moze/vps-sites/config"
            "saveVpsConfig" -> {
                method = "PUT"
                body = call.payload()
                "/api/moze/vps-sites/config"
            }
            "vpsOverview" -> "/api/moze/vps-sites/overview"
            "vpsSiteAction" -> {
                method = "POST"
                body = call.payload()
                "/api/moze/vps-sites/${call.key("slug")}/action"
            }
            "vpsSiteLogs" -> "/api/moze/vps-sites/${call.key("slug")}/logs?lines=${call.argument<Number>("lines")?.toInt() ?: 80}"
            "vpsSiteDelete" -> {
                method = "DELETE"
                "/api/moze/vps-sites/${call.key("slug")}"
            }
            "localLlmConfig" -> "/api/moze/local-llm/config"
            "localLlmSaveConfig" -> {
                method = "PUT"
                body = call.payload()
                "/api/moze/local-llm/config"
            }
            "localLlmHumanize" -> {
                method = "POST"
                body = call.payload()
                "/api/moze/local-llm/humanize"
            }
            "localLlmHumanizeMessage" -> {
                method = "POST"
                body = call.payload()
                "/api/moze/local-llm/messages/humanize"
            }
            "localLlmRevertMessage" -> {
                method = "POST"
                body = call.payload()
                "/api/moze/local-llm/messages/revert"
            }
            else -> throw IOException("Unknown board operation")
        }
        val timeout = if (call.method == "localLlmHumanize" || call.method == "localLlmHumanizeMessage") 35_000 else 22_000
        val response = BackendClient.authorized(activity, method, path, body, timeoutMs = timeout)
        val data = JSONObject(response.body)
        if (response.code !in 200..299) throw BoardRequestException(data.optString("error", "Request failed (${response.code})"), response.code)
        if (call.method == "delete") {
            clearHomeBoardPin(call.key("boardId"))
            return jsonMap(jsonValue(data)) + mapOf("deleted" to true)
        }
        return jsonValue(data)
    }

    private fun clearHomeBoardPin(boardId: String) {
        val prefs = activity.getSharedPreferences("moze_home_layout", Context.MODE_PRIVATE)
        val pinned = prefs.getString("pinnedBoard", null)?.let { runCatching { JSONObject(it) }.getOrNull() }
        if (pinned?.optString("boardId") == boardId) prefs.edit().remove("pinnedBoard").commit()
    }

    private fun jsonMap(value: Any?): Map<String, Any?> =
        (value as? Map<*, *>).orEmpty().entries.associate { (key, entry) -> key.toString() to entry }

    private fun jsonValue(value: Any?): Any? = when (value) {
        null, JSONObject.NULL -> null
        is JSONObject -> value.keys().asSequence().associateWith { jsonValue(value.get(it)) }
        is JSONArray -> (0 until value.length()).map { jsonValue(value.get(it)) }
        else -> value
    }

    private data class BoardFile(val path: File, val mime: String, val label: String)

    private fun download(call: MethodCall): BoardFile {
        val index = call.argument<Int>("index")?.takeIf { it in 0..19 } ?: throw IOException("Invalid board attachment")
        val label = call.argument<String>("name").orEmpty().replace(Regex("[\\\\/\\u0000-\\u001f]"), "_").trim().take(130).ifEmpty { "Attachment" }
        val suffix = label.substringAfterLast('.', "").lowercase().takeIf { Regex("[a-z0-9]{1,10}").matches(it) }
        val directory = File(activity.cacheDir, "board-previews").apply { mkdirs() }
        val remote = "$boardRoot/${call.key("boardId")}/blocks/${call.key("blockId")}/files/$index"
        val path = File.createTempFile("board-", suffix?.let { ".$it" } ?: ".bin", directory)
        val activeId = com.openmausbot.android.RemoteComputerLink.shouldRouteToActiveBrain(activity, "GET", remote)
        if (activeId != null) {
            try {
                val reply = com.openmausbot.android.RemoteComputerLink.proxyRawBytes(
                    context = activity,
                    id = activeId,
                    method = "GET",
                    path = remote,
                    accept = "*/*",
                    timeoutMs = 30_000,
                )
                if (reply.code != 200) throw IOException("This attachment could not be downloaded")
                val maxBytes = 110L * 1024 * 1024
                if (reply.bytes.size.toLong() > maxBytes) throw IOException("This attachment is too large to preview")
                val mime = reply.headers["content-type"]?.substringBefore(';') ?: "application/octet-stream"
                path.writeBytes(reply.bytes)
                return BoardFile(path, mime, label)
            } catch (error: Exception) {
                path.delete()
                throw error
            }
        }
        val token = BackendClient.ensureToken(activity)
        val connection = (URL(BackendClient.BASE + remote).openConnection() as HttpURLConnection).apply {
            connectTimeout = 8000
            readTimeout = 30_000
            instanceFollowRedirects = false
            setRequestProperty("Authorization", "Bearer $token")
        }
        try {
            if (connection.responseCode != 200) throw IOException("This attachment could not be downloaded")
            val maxBytes = 110L * 1024 * 1024
            if (connection.contentLengthLong > maxBytes) throw IOException("This attachment is too large to preview")
            val mime = connection.contentType?.substringBefore(';') ?: "application/octet-stream"
            connection.inputStream.use { input ->
                path.outputStream().use { output ->
                    val buffer = ByteArray(32 * 1024)
                    var written = 0L
                    while (true) {
                        val size = input.read(buffer)
                        if (size < 0) break
                        written += size
                        if (written > maxBytes) throw IOException("This attachment is too large to preview")
                        output.write(buffer, 0, size)
                    }
                }
            }
            return BoardFile(path, mime, label)
        } catch (error: Exception) {
            path.delete()
            throw error
        } finally {
            connection.disconnect()
        }
    }

    @androidx.annotation.RequiresApi(29)
    private fun saveToDownloads(file: BoardFile) {
        val resolver = activity.contentResolver
        var saved: Uri? = null
        try {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, file.label)
                put(MediaStore.MediaColumns.MIME_TYPE, file.mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Moze")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            saved = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("Could not create the download")
            val output = resolver.openOutputStream(saved) ?: throw IOException("Could not write the download")
            output.use { stream -> file.path.inputStream().use { it.copyTo(stream) } }
            resolver.update(saved, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (error: Exception) {
            saved?.let { resolver.delete(it, null, null) }
            throw error
        } finally {
            file.path.delete()
        }
    }

    private fun thumbnail(file: BoardFile): ByteArray? {
        val bitmap = when {
            file.mime.startsWith("image/") -> image(file.path, 700)
            file.mime == "application/pdf" -> pdfPage(file.path, 0, 700).first
            else -> null
        } ?: return null
        return try {
            ByteArrayOutputStream().use { output ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, 84, output)
                output.toByteArray()
            }
        } finally { bitmap.recycle() }
    }

    private fun image(path: File, maximum: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path.path, bounds)
        val longest = maxOf(bounds.outWidth, bounds.outHeight)
        if (longest <= 0) return null
        var sample = 1
        while (longest / (sample * 2) >= maximum) sample *= 2
        return BitmapFactory.decodeFile(path.path, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun pdfPage(file: File, page: Int, width: Int): Pair<Bitmap?, Int> {
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = try {
            PdfRenderer(descriptor)
        } catch (error: Exception) {
            runCatching { descriptor.close() }
            throw error
        }
        return renderer.use {
            val count = it.pageCount
            if (page !in 0 until count) return@use null to count
            it.openPage(page).use { pdf ->
                val height = (width.toDouble() * pdf.height / pdf.width).toInt().coerceIn(1, width * 3)
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                bitmap.eraseColor(Color.WHITE)
                pdf.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                bitmap to count
            }
        }
    }

    private fun open(file: BoardFile, chinese: Boolean) {
        when {
            file.mime.startsWith("image/") || file.mime == "application/pdf" -> {
                val picture = ImageView(activity).apply { adjustViewBounds = true; scaleType = ImageView.ScaleType.FIT_CENTER }
                val view = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; addView(picture) }
                var page = 0
                lateinit var dialog: AlertDialog
                fun draw() {
                    val target = page
                    activity.lifecycleScope.launch {
                        val decoded = withContext(Dispatchers.IO) {
                            runCatching {
                                if (file.mime == "application/pdf") pdfPage(file.path, target, 920) else image(file.path, 1450) to 1
                            }.getOrDefault(null to 1)
                        }
                        if (dialog.isShowing && target == page) {
                            picture.setImageBitmap(decoded.first)
                            if (file.mime == "application/pdf") {
                                dialog.setTitle("${file.label}  ·  ${target + 1} / ${decoded.second}")
                                dialog.getButton(AlertDialog.BUTTON_NEUTRAL).isEnabled = target > 0
                                dialog.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = target + 1 < decoded.second
                            }
                        }
                    }
                }
                val builder = AlertDialog.Builder(activity).setTitle(file.label).setView(view)
                    .setNegativeButton(if (chinese) "关闭" else "Close", null)
                if (file.mime == "application/pdf") {
                    builder.setNeutralButton(if (chinese) "上一页" else "Previous", null)
                    builder.setPositiveButton(if (chinese) "下一页" else "Next", null)
                }
                dialog = builder.create()
                dialog.setOnDismissListener { file.path.delete() }
                dialog.show()
                if (file.mime == "application/pdf") {
                    dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener { if (page > 0) { page--; draw() } }
                    dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { page++; draw() }
                }
                draw()
            }
            file.mime.startsWith("audio/") || file.mime.startsWith("video/") -> {
                val video = VideoView(activity)
                val controller = MediaController(activity).apply { setAnchorView(video) }
                video.setMediaController(controller)
                video.setVideoPath(file.path.path)
                video.minimumHeight = (activity.resources.displayMetrics.density * 200).toInt()
                val dialog = AlertDialog.Builder(activity).setTitle(file.label).setView(video)
                    .setNegativeButton(if (chinese) "关闭" else "Close", null).create()
                dialog.setOnDismissListener { video.stopPlayback(); file.path.delete() }
                dialog.show()
                video.setOnPreparedListener { video.start(); controller.show(3000) }
            }
            else -> {
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file.path)
                val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, file.mime)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                activity.startActivity(Intent.createChooser(intent, file.label))
            }
        }
    }
}
