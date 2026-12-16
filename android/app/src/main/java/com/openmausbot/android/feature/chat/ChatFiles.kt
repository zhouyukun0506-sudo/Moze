package com.openmausbot.android.feature.chat

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import com.openmausbot.android.R
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * Local file work for the native chat: reading a picked attachment, decoding an
 * image for an inline thumbnail, copying text, and sharing an exported
 * transcript as a markdown file through the app's existing FileProvider.
 *
 * The chosen files are read into memory before upload because the server's
 * attachment endpoints take a raw body with the file's own content type (the
 * web composer does exactly the same with `arrayBuffer()`), so no multipart
 * request or second HTTP stack is involved.
 */
internal object ChatFiles {

    data class Picked(
        val name: String,
        val mime: String,
        val bytes: ByteArray,
        val image: Boolean,
    )

    private val IMAGE_TYPES = setOf("image/png", "image/jpeg", "image/gif", "image/webp")
    private val DOCUMENT_TYPES = mapOf(
        "pdf" to "application/pdf",
        "txt" to "text/plain",
        "md" to "text/markdown",
        "csv" to "text/csv",
        "json" to "application/json",
        "doc" to "application/msword",
        "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls" to "application/vnd.ms-excel",
        "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt" to "application/vnd.ms-powerpoint",
        "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "zip" to "application/zip",
        "mp3" to "audio/mpeg",
        "m4a" to "audio/mp4",
        "wav" to "audio/wav",
        "mp4" to "video/mp4",
    )

    fun read(context: Context, uri: Uri): Picked? {
        // Debug/smoke attachments (and any future file:// hand-offs) bypass the
        // content resolver, which only understands content:// documents.
        if (uri.scheme == "file") {
            val file = uri.path?.let { java.io.File(it) } ?: return null
            if (!file.isFile) return null
            val extension = file.name.substringAfterLast('.', "").lowercase()
            val mime = DOCUMENT_TYPES[extension] ?: "application/octet-stream"
            val bytes = runCatching { file.readBytes() }.getOrNull() ?: return null
            return Picked(
                name = file.name,
                mime = mime,
                bytes = bytes,
                image = mime in IMAGE_TYPES,
            )
        }
        val resolver = context.contentResolver
        val name = displayName(context, uri)
            ?: uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
            ?: context.getString(R.string.chat_file_unnamed)
        val provided = resolver.getType(uri)
        val extension = name.substringAfterLast('.', "").lowercase()
        val mime = provided?.substringBefore(';')?.trim()?.takeIf { it.isNotBlank() }
            ?: DOCUMENT_TYPES[extension]
            ?: "application/octet-stream"
        val bytes = try {
            resolver.openInputStream(uri)?.use { stream ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(32 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                }
                out.toByteArray()
            }
        } catch (_: Throwable) {
            null
        } ?: return null
        val image = mime in IMAGE_TYPES || extension in setOf("png", "jpg", "jpeg", "gif", "webp")
        return Picked(name = name, mime = mime, bytes = bytes, image = image)
    }

    private fun displayName(context: Context, uri: Uri): String? = try {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    } catch (_: Throwable) {
        null
    }

    /** Gallery photos in formats the attachment preview cannot render use JPEG. */
    fun readPhoto(context: Context, uri: Uri): Picked? {
        val photo = read(context, uri) ?: return null
        if (photo.image) return photo
        val bitmap = try {
            if (Build.VERSION.SDK_INT >= 28) {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val largest = maxOf(info.size.width, info.size.height)
                    if (largest > 2560) {
                        val scale = 2560.0 / largest
                        decoder.setTargetSize(
                            (info.size.width * scale).toInt().coerceAtLeast(1),
                            (info.size.height * scale).toInt().coerceAtLeast(1),
                        )
                    }
                }
            } else {
                decode(photo.bytes, 2048)
            }
        } catch (_: Exception) {
            null
        } ?: return null
        return try {
            val jpeg = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 90, jpeg)) return null
            Picked("${photo.name.substringBeforeLast('.')}.jpg", "image/jpeg", jpeg.toByteArray(), true)
        } finally {
            bitmap.recycle()
        }
    }

    fun draftThumbnail(context: Context, path: String): ByteArray? {
        val directory = File(context.filesDir, "omb-data/attachments").canonicalFile
        val trimmed = path.trim()
        val candidate = if (trimmed.isEmpty()) return null
        else if (trimmed.startsWith("/api/attachments/")) File(directory, trimmed.substringAfterLast('/'))
        else if (!trimmed.contains('/')) File(directory, trimmed)
        else File(trimmed)
        val file = candidate.canonicalFile
        if (file.parentFile != directory || !file.isFile) return null
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, options)
        val longest = maxOf(options.outWidth, options.outHeight)
        if (longest <= 0) return null
        var sample = 1
        while (longest / sample > 320) sample *= 2
        val photo = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply {
            inSampleSize = sample
        }) ?: return null
        return try {
            ByteArrayOutputStream().use { bytes ->
                if (photo.compress(Bitmap.CompressFormat.PNG, 100, bytes)) bytes.toByteArray() else null
            }
        } finally {
            photo.recycle()
        }
    }

    fun decode(bytes: ByteArray, maxWidth: Int): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        var sample = 1
        if (bounds.outWidth > 0 && maxWidth > 0) {
            while (bounds.outWidth / (sample * 2) >= maxWidth) sample *= 2
        }
        BitmapFactory.decodeByteArray(
            bytes,
            0,
            bytes.size,
            BitmapFactory.Options().apply { inSampleSize = sample },
        )
    } catch (_: Throwable) {
        null
    }

    fun copyText(context: Context, text: String) {
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        manager.setPrimaryClip(ClipData.newPlainText("OpenMausBot", text))
    }

    /** Writes the exported transcript to the cache and opens the system share sheet. */
    fun shareMarkdown(context: Context, title: String, markdown: String) {
        val safeTitle = title.replace(Regex("[^\\w\\- ]+"), "").trim().ifBlank { "conversation" }.take(60)
        val directory = File(context.cacheDir, "exports").apply { mkdirs() }
        val file = try {
            val item = File.createTempFile("M-$safeTitle-", ".md", directory)
            try {
                item.writeText(markdown)
                item
            } catch (error: Exception) {
                item.delete()
                throw error
            }
        } catch (_: Exception) {
            return
        }
        val uri = try {
            FileProvider.getUriForFile(context, com.openmausbot.android.DiagnosticsExporter.AUTHORITY, file)
        } catch (_: Throwable) {
            return
        }
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/markdown"
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, title)
            putExtra(Intent.EXTRA_TEXT, markdown.take(8000))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            val chooser = Intent.createChooser(send, title).apply {
                if (context !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(chooser)
        } catch (_: Throwable) {
        }
    }
}
