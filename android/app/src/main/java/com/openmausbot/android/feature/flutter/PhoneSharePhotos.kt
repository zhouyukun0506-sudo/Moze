package com.openmausbot.android.feature.flutter

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.exifinterface.media.ExifInterface
import androidx.lifecycle.lifecycleScope
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.feature.chat.ChatApi
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Only a phone-side tap opens the platform photo picker. Neither operation
 * below is part of the background grant. Both still require foreground review. */
internal object PhoneSharePhotos {
    private const val REQUEST = 6021
    private val picker = ActivityResultContracts.PickMultipleVisualMedia(PhoneShareVault.COUNT)
    private val vault = PhoneShareVault(SystemClock::elapsedRealtime)
    private val main = Handler(Looper.getMainLooper())
    private data class Pending(val activity: FlutterHomeActivity, val id: String, val pair: String,
                               val reply: MethodChannel.Result, var returning: Boolean = false)
    private var pending: Pending? = null

    private fun binding(activity: FlutterHomeActivity, id: String): String {
        check(RemoteComputerLink.activeComputerId(activity) == null)
        return MozeOutbox.pairing(activity,id)
    }

    fun clear(id: String) {
        vault.clear(id)
        main.post {
            pending?.takeIf { it.id == id }?.let {
                pending = null
                it.reply.error("photo_share_cancelled", "Photo sharing stopped.", null)
            }
        }
    }
    fun release(activity: FlutterHomeActivity) {
        pending?.takeIf { it.activity === activity }?.let {
            pending = null
            it.reply.error("photo_share_cancelled", "Photo sharing stopped.", null)
        }
        vault.clear()
    }

    @Suppress("DEPRECATION")
    fun handle(activity: FlutterHomeActivity, call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id").orEmpty()
        if (call.method == "clearRelayPhotos") {
            clear(id)
            result.success(true)
            return
        }
        if (call.method != "chooseRelayPhotos" || pending != null || !activity.hasWindowFocus()) {
            result.error("photo_share_unavailable", "Open Moze on this phone.", null)
            return
        }
        try {
            val lease = Pending(activity,id,binding(activity,id),result)
            val request = picker.createIntent(activity,
                PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
            pending = lease
            activity.startActivityForResult(request, REQUEST)
        } catch (_: Exception) {
            pending = null
            result.error("photo_share_unavailable", "Photo picker unavailable.", null)
        }
    }

    fun onResult(activity: FlutterHomeActivity, requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val lease = pending?.takeIf { it.activity === activity && !it.returning } ?: return true
        lease.returning = true
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending = null
            lease.reply.success(0)
            return true
        }
        activity.lifecycleScope.launch {
            val photos = mutableListOf<Pair<ByteArray,ByteArray>>()
            try {
                val selected = picker.parseResult(resultCode,data)
                require(selected.size in 1..PhoneShareVault.COUNT &&
                    selected.toSet().size == selected.size && selected.all { it.scheme == "content" })
                withContext(Dispatchers.IO) {
                    check(binding(activity,lease.id) == lease.pair)
                    selected.forEach { photos.add(decode(activity,it)) }
                }
                if (pending === lease) {
                    check(binding(activity,lease.id) == lease.pair)
                    val token = vault.replace(lease.id,lease.pair,photos)
                    main.postDelayed({ vault.clear(lease.id,token) },PhoneShareVault.LIFE)
                    pending = null
                    lease.reply.success(photos.size)
                }
            } catch (_: Exception) {
                if (pending === lease) {
                    pending = null
                    lease.reply.error("photo_share_failed", "Select 1–6 smaller images.", null)
                }
            } finally {
                photos.forEach { it.first.fill(0); it.second.fill(0) }
            }
        }
        return true
    }

    private fun decode(activity: FlutterHomeActivity, uri: Uri): Pair<ByteArray,ByteArray> {
        val encoded = requireNotNull(activity.contentResolver.openInputStream(uri)).use { stream ->
            val sink = ByteArrayOutputStream()
            val buffer = ByteArray(32768)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                require(count > 0 && sink.size() + count <= 12 * 1024 * 1024)
                sink.write(buffer,0,count)
            }
            sink.toByteArray()
        }
        try {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(encoded,0,encoded.size,options)
            val w = options.outWidth
            val h = options.outHeight
            require(w in 1..32000 && h in 1..32000 && w.toLong()*h <= 128_000_000L)
            while (maxOf(w,h) / options.inSampleSize.coerceAtLeast(1) > 2048) {
                options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
            }
            options.inJustDecodeBounds = false
            val orientation = runCatching { ExifInterface(encoded.inputStream()) }.getOrNull()
            val matrix = Matrix().apply {
                if (orientation?.isFlipped == true) postScale(-1f,1f)
                postRotate((orientation?.rotationDegrees ?: 0).toFloat())
            }
            val decoded = requireNotNull(BitmapFactory.decodeByteArray(encoded,0,encoded.size,options))
            try {
                val image = Bitmap.createBitmap(decoded,0,0,decoded.width,decoded.height,matrix,true)
                try {
                    return jpeg(image,1600,PhoneShareVault.PHOTO) to jpeg(image,168,PhoneShareVault.THUMB)
                } finally { if (decoded !== image) image.recycle() }
            } finally { decoded.recycle() }
        } finally { encoded.fill(0) }
    }

    private fun jpeg(bitmap: Bitmap, max: Int, limit: Int): ByteArray {
        for (edge in listOf(max, max*2/3, max/2)) {
            val scale = minOf(1.0,edge.toDouble()/maxOf(bitmap.width,bitmap.height))
            val image = Bitmap.createScaledBitmap(bitmap,(bitmap.width*scale).toInt().coerceAtLeast(1),
                (bitmap.height*scale).toInt().coerceAtLeast(1),true)
            try {
                for (quality in listOf(88, 72, 56)) {
                    val out = ByteArrayOutputStream()
                    check(image.compress(Bitmap.CompressFormat.JPEG,quality,out))
                    if (out.size() <= limit) return out.toByteArray().also { check(PhoneShareVault.jpeg(it,limit)) }
                }
            } finally { if (bitmap !== image) image.recycle() }
        }
        error("image too large")
    }

    fun execute(activity: FlutterHomeActivity, id: String, requestId: String, kind: String,
                body: Map<String,Any?>, gate: () -> Unit): Map<String,Any?> {
        gate()
        require(requestId.isNotBlank())
        val pair = binding(activity,id)
        if (kind == "photo.recent") {
            require(body.isEmpty())
            val rows = vault.recent(id,pair)
            gate()
            return mapOf("items" to rows)
        }
        val photo = kind == "chat.photo"
        require((photo && body.keys == setOf("botId","threadId","photoId","text","clientId")) ||
            (kind == "chat.file" && body.keys == setOf("botId","threadId","name","data","text","clientId")))
        val botId = body["botId"] as String
        val threadId = body["threadId"] as String
        val text = body["text"] as String
        val client = body["clientId"] as String
        require(Regex("moze_[0-9a-f]{64}").matches(client) &&
            listOf(botId,threadId).all { it.matches(Regex("[A-Za-z0-9_-]{1,120}")) } &&
            text.toByteArray().size <= 8192 && '\u0000' !in text &&
            !text.contains("<attached-", ignoreCase=true))
        val api = ChatApi(activity,"local")
        val bot = requireNotNull(api.bot(botId))
        check(bot.id == botId && bot.threads.singleOrNull { it.threadId == threadId && !it.archived } != null)
        gate()
        val (generation, bytes, name) = if (photo) {
            val photoId = body["photoId"] as String
            val (epoch, image) = vault.consume(id,pair,photoId)
            Triple(epoch, image, "Moze-$photoId.jpg")
        } else {
            val name = body["name"] as String
            require(name.isNotBlank() && name == name.trim() && !name.startsWith(".") &&
                name.length <= 180 && name.toByteArray().size <= 220 &&
                name.none { it.isISOControl() || it in "\"<>/\\" || Character.getType(it) == Character.FORMAT.toInt() })
            val encoded = body["data"] as String
            require(encoded.length <= 349528)
            val data = Base64.getDecoder().decode(encoded)
            require(data.size in 1..262144 && Base64.getEncoder().encodeToString(data) == encoded)
            Triple(null, data, name)
        }
        fun validate() {
            gate()
            check(binding(activity,id) == pair)
            if (generation != null) vault.checkLive(id,pair,generation)
        }
        try {
            validate()
            val imageMime = if (photo) "image/jpeg" else PhoneRelayImages.mime(name, bytes)
            val uploaded = if (imageMime != null) api.uploadImage(bytes,imageMime,name)
                else api.uploadFile(bytes,"application/octet-stream",name)
            if (!photo) require(uploaded.bytes == bytes.size.toLong())
            require(uploaded.path.isNotBlank() && uploaded.path != name &&
                uploaded.path.none { it.isISOControl() || it in "\"<>" })
            validate()
            val tag = (if (imageMime != null) "<attached-image" else "<attached-file") +
                " path=\"" + uploaded.path.replace("&", "&amp;") +
                "\" name=\"" + name.replace("&", "&amp;") + "\" />"
            val receipt = api.sendFlutterChat(mapOf("botId" to botId, "threadId" to threadId,
                "sendWorkspace" to "local", "sendId" to client,
                "text" to (if (text.isBlank()) tag else text + "\n\n" + tag)))
            check(receipt["ok"] == true && receipt["threadId"] == threadId &&
                !(receipt[if (receipt["queued"] == true) "queueId" else "messageId"] as? String).isNullOrBlank())
            validate()
            return mapOf("accepted" to true)
        } finally { bytes.fill(0) }
    }
}
