package com.openmausbot.android.feature.flutter

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.TimeZone
import java.util.UUID
import java.util.zip.Inflater

/**
 * Moze 0.7.0 F1/F5 intake: real Android share intake copied into app-private
 * storage, local-only text/PDF extraction, and SAF directory snapshots.
 * No network, no upload, no paid OCR service.
 */
object MozeV070Intake {
    private const val PREFS = "moze_v070_intake_v1"
    private const val KEY_PENDING = "pending_shares"
    private const val KEY_GRANTS = "watch_grants"
    private const val MAX_SHARE_FILES = 20
    private const val MAX_SHARE_BYTES = 120L * 1024L * 1024L
    private const val MAX_TEXT_BYTES = 512L * 1024L
    private const val MAX_WATCH_FILES = 200
    private const val MAX_WATCH_DEPTH = 4
    private const val MAX_HASH_BYTES = 120L * 1024L * 1024L
    private const val DUP_WINDOW_MS = 8_000L

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    fun sha256File(file: File): String? = try {
        if (!file.isFile || file.length() > MAX_HASH_BYTES) null else {
            val md = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    md.update(buf, 0, n)
                }
            }
            md.digest().joinToString("") { "%02x".format(it) }
        }
    } catch (_: Throwable) { null }

    private fun safeLeaf(raw: String?, fallback: String): String {
        var name = (raw ?: "").trim().substringAfterLast('/').substringAfterLast('\\')
        name = name.replace(Regex("[\\u0000-\\u001f\\u007f]"), "").trim().trimStart('.')
        if (name.isEmpty()) name = fallback
        if (name.length > 120) {
            val dot = name.lastIndexOf('.')
            name = if (dot > 4 && dot < name.length - 2 && name.length - dot <= 12) {
                name.substring(0, 100) + name.substring(dot)
            } else name.substring(0, 120)
        }
        return name.ifEmpty { fallback }
    }

    private fun displayName(resolver: ContentResolver, uri: Uri): String? = try {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    } catch (_: Throwable) { null }

    private fun mimeOf(resolver: ContentResolver, uri: Uri, name: String): String {
        val fromResolver = runCatching { resolver.getType(uri) }.getOrNull()
        if (!fromResolver.isNullOrBlank()) return fromResolver
        val ext = name.substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
    }

    /** Copies one content URI into app-private storage while hashing it. */
    private fun copyUri(context: Context, uri: Uri, dir: File, index: Int): JSONObject {
        val resolver = context.contentResolver
        val name = safeLeaf(displayName(resolver, uri), "shared_${index + 1}")
        var target = File(dir, name)
        var n = 1
        while (target.exists()) {
            val base = name.substringBeforeLast('.', name)
            val ext = name.substringAfterLast('.', "")
            target = File(dir, if (ext.isEmpty()) "$base (${++n})" else "$base (${++n}).$ext")
        }
        val part = File(dir, target.name + ".part")
        val md = MessageDigest.getInstance("SHA-256")
        var total = 0L
        val input: InputStream? = try { resolver.openInputStream(uri) } catch (_: Throwable) { null }
        if (input == null) {
            return JSONObject().put("ok", false).put("name", name).put("error", "unreadable_uri")
        }
        input.use { src ->
            FileOutputStream(part).use { out ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val r = src.read(buf)
                    if (r < 0) break
                    total += r
                    if (total > MAX_SHARE_BYTES) throw IllegalStateException("file_too_large")
                    md.update(buf, 0, r)
                    out.write(buf, 0, r)
                }
            }
        }
        if (!part.renameTo(target)) { part.delete(); throw IllegalStateException("stage_failed") }
        return JSONObject()
            .put("ok", true).put("path", target.absolutePath).put("name", target.name)
            .put("mime", mimeOf(resolver, uri, target.name)).put("bytes", total)
            .put("sha256", md.digest().joinToString("") { "%02x".format(it) })
            .put("sourceUri", uri.toString())
    }

    private fun pending(context: Context): JSONArray {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_PENDING, "[]") ?: "[]"
        return runCatching { JSONArray(raw) }.getOrElse { JSONArray() }
    }

    private fun savePending(context: Context, rows: JSONArray) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_PENDING, rows.toString()).apply()
    }

    /** Called from the Flutter host's onCreate/onNewIntent with a share Intent. */
    @Synchronized
    fun intakeShareIntent(context: Context, intent: Intent): JSONObject? {
        val action = intent.action ?: return null
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null
        val text = (intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() ?: "").trim().take(20000)
        val subject = (intent.getStringExtra(Intent.EXTRA_SUBJECT) ?: "").trim().take(300)
        val uris = LinkedHashSet<Uri>()
        if (action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.forEach { uris.add(it) }
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.add(it) }
        }
        intent.clipData?.let { clip ->
            for (i in 0 until minOf(clip.itemCount, MAX_SHARE_FILES)) clip.getItemAt(i)?.uri?.let { uris.add(it) }
        }
        if (text.isEmpty() && subject.isEmpty() && uris.isEmpty()) return null
        val now = System.currentTimeMillis()
        val existing = pending(context)
        // Re-read pending event identities; drop expired items after 24h.
        val fresh = JSONArray()
        val cutoff = now - 24L * 3600_000L
        for (i in 0 until existing.length()) {
            val row = existing.optJSONObject(i) ?: continue
            if (row.optLong("receivedAtMs", 0) >= cutoff) fresh.put(row)
        }
        val listed = uris.take(MAX_SHARE_FILES).toList()
        val dir = File(context.filesDir, "v070_inbox/${UUID.randomUUID().toString().take(8)}")
        val files = JSONArray()
        // Stage files first so the fingerprint reflects copied content identities.
        if (listed.isNotEmpty() && !dir.mkdirs() && !dir.isDirectory) return null
        for ((index, uri) in listed.withIndex()) {
            try {
                val copied = copyUri(context, uri, dir, index)
                if (copied.optBoolean("ok")) files.put(copied) else {
                    val errs = JSONObject(copied.toString()); files.put(errs)
                }
            } catch (e: Throwable) {
                files.put(JSONObject().put("ok", false).put("name", "item_${index + 1}").put("error", e.message ?: "stage_failed"))
            }
        }
        val fps = StringBuilder(text).append('\u0000').append(subject)
        val fileDigests = mutableListOf<String>()
        for (i in 0 until files.length()) {
            val f = files.optJSONObject(i) ?: continue
            fileDigests.add(f.optString("sha256", f.optString("error", "")))
        }
        fileDigests.sort()
        fps.append('\u0000').append(fileDigests.joinToString(","))
        val fingerprint = sha256(fps.toString().toByteArray(Charsets.UTF_8))
        for (i in 0 until fresh.length()) {
            val row = fresh.optJSONObject(i) ?: continue
            if (row.optString("fingerprint") == fingerprint && now - row.optLong("receivedAtMs", 0) in 0..DUP_WINDOW_MS) {
                // Same share delivered twice while still pending: do not replay.
                savePending(context, fresh)
                return null
            }
        }
        val event = JSONObject()
            .put("eventId", "share_${UUID.randomUUID().toString().take(12)}")
            .put("fingerprint", fingerprint)
            .put("receivedAtMs", now)
            .put("tzOffsetMinutes", TimeZone.getDefault().getOffset(now) / 60_000)
            .put("text", text).put("subject", subject)
            .put("files", files)
            .put("platform", "android")
        fresh.put(event)
        savePending(context, fresh)
        return event
    }

    @Synchronized
    fun takePending(context: Context): JSONArray {
        val existing = pending(context)
        val now = System.currentTimeMillis()
        val fresh = JSONArray()
        val cutoff = now - 24L * 3600_000L
        for (i in 0 until existing.length()) {
            val row = existing.optJSONObject(i) ?: continue
            if (row.optLong("receivedAtMs", 0) >= cutoff) fresh.put(row)
        }
        if (fresh.length() != existing.length()) savePending(context, fresh)
        return fresh
    }

    @Synchronized
    fun ack(context: Context, eventId: String): Boolean {
        if (eventId.isBlank()) return false
        val existing = pending(context)
        val next = JSONArray()
        var removed = false
        for (i in 0 until existing.length()) {
            val row = existing.optJSONObject(i) ?: continue
            if (row.optString("eventId") == eventId) { removed = true; continue }
            next.put(row)
        }
        if (removed) savePending(context, next)
        return removed
    }

    /** Stages explicit user-picked files (existing draft attachment/import path). */
    fun stagePicked(context: Context, uris: List<Uri>): List<Map<String, Any?>> {
        if (uris.isEmpty()) return emptyList()
        val dir = File(context.filesDir, "v070_inbox/pick_${UUID.randomUUID().toString().take(8)}")
        if (!dir.mkdirs() && !dir.isDirectory) return emptyList()
        val out = mutableListOf<Map<String, Any?>>()
        for ((index, uri) in uris.take(MAX_SHARE_FILES).withIndex()) {
            try {
                val copied = copyUri(context, uri, dir, index)
                if (!copied.optBoolean("ok")) continue
                out.add(mapOf(
                    "path" to copied.getString("path"), "name" to copied.getString("name"),
                    "mime" to copied.getString("mime"), "bytes" to copied.getLong("bytes"),
                    "sha256" to copied.getString("sha256"), "sourceUri" to copied.getString("sourceUri"),
                ))
            } catch (_: Throwable) { }
        }
        return out
    }

    /** Keeps an app-private original for chat attachments/camera before any
     * upload attempt, so offline extraction still has a real file. */
    fun stageBytes(
        context: Context,
        name: String,
        mimeArg: String,
        bytes: ByteArray,
        sourceUri: String? = null,
    ): Map<String, Any?>? {
        if (bytes.isEmpty() || bytes.size.toLong() > MAX_SHARE_BYTES) return null
        val dir = File(context.filesDir, "v070_inbox/attach_${UUID.randomUUID().toString().take(8)}")
        if (!dir.mkdirs() && !dir.isDirectory) return null
        val leaf = safeLeaf(name, "attachment")
        val target = File(dir, leaf)
        val part = File(dir, "$leaf.part")
        return try {
            FileOutputStream(part).use { it.write(bytes) }
            if (!part.renameTo(target)) {
                part.delete()
                return null
            }
            mapOf(
                "ok" to true,
                "path" to target.absolutePath,
                "name" to target.name,
                "mime" to mimeArg.ifBlank {
                    MimeTypeMap.getSingleton().getMimeTypeFromExtension(target.extension.lowercase())
                        ?: "application/octet-stream"
                },
                "bytes" to bytes.size.toLong(),
                "sha256" to sha256(bytes),
                "sourceUri" to sourceUri,
            )
        } catch (_: Throwable) {
            part.delete()
            null
        }
    }

    /** A normal F1 intake event for locally staged chat/camera files when the
     * chat upload service is unavailable. The file never leaves the device. */
    fun localIntakeEvent(
        staged: List<Map<String, Any?>>,
        source: String,
    ): Map<String, Any?> {
        val now = System.currentTimeMillis()
        return mapOf(
            "eventId" to "${source}_${UUID.randomUUID().toString().take(12)}",
            "fingerprint" to sha256(staged.joinToString("|") { it["sha256"] as? String ?: "" }.toByteArray()),
            "receivedAtMs" to now,
            "tzOffsetMinutes" to TimeZone.getDefault().getOffset(now) / 60_000,
            "text" to "",
            "subject" to "",
            "files" to staged,
            "platform" to "android",
            "source" to source,
        )
    }

    // ------------------------------------------------------------- content
    fun analyzeFile(context: Context, path: String, name: String, mimeArg: String): Map<String, Any?> {
        val file = runCatching { File(path).canonicalFile }.getOrNull()
            ?: return mapOf("ok" to false, "code" to "file_unreadable", "error" to "文件不可读或过大")
        val allowedRoots = listOf(context.filesDir, context.cacheDir)
            .mapNotNull { runCatching { it.canonicalFile }.getOrNull() }
        val authorized = file.isFile &&
            allowedRoots.any { file.path.startsWith(it.path + File.separator) }
        if (!authorized || file.length() > MAX_SHARE_BYTES) {
            return mapOf("ok" to false, "code" to "file_unreadable", "error" to "文件不可读或过大")
        }
        val nameSafe = safeLeaf(name.ifBlank { file.name }, file.name)
        val mime = mimeArg.ifBlank { MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream" }
        val sha = sha256File(file).orEmpty()
        val info = linkedMapOf<String, Any?>(
            "path" to file.absolutePath, "name" to nameSafe, "mime" to mime,
            "bytes" to file.length(), "sha256" to sha, "ok" to true,
        )
        val ext = nameSafe.substringAfterLast('.', "").lowercase()
        val textLike = mime.startsWith("text/") || mime in setOf("application/json", "application/xml", "text/csv") ||
            ext in setOf("txt", "md", "csv", "json", "log", "xml", "ics", "yaml", "yml")
        if (textLike) {
            val bytes = file.readBytes()
            val clipped = if (bytes.size > MAX_TEXT_BYTES) bytes.copyOf(MAX_TEXT_BYTES.toInt()) else bytes
            val text = String(clipped, Charsets.UTF_8).removePrefix("\uFEFF").trim()
            info["kind"] = "text"; info["text"] = text
            info["pages"] = listOf(mapOf("page" to 1, "text" to text))
            if (bytes.size > MAX_TEXT_BYTES) info["truncated"] = true
            return info
        }
        if (mime == "application/pdf" || ext == "pdf") {
            val pages = try { PdfTextExtractor.extract(file) } catch (_: Throwable) { emptyList() }
            val text = pages.joinToString("\n\n") { it.second }.trim()
            if (text.isNotEmpty()) {
                info["kind"] = "pdf"; info["text"] = text
                info["pages"] = pages.map { mapOf("page" to it.first, "text" to it.second) }
            } else {
                info["kind"] = "pdf_no_text"; info["text"] = ""
                info["pages"] = emptyList<Map<String, Any?>>()
                info["errorCode"] = "pdf_no_text"
                info["error"] = "PDF 未提取到可用文字，已保留原件供手动填写"
            }
            return info
        }
        if (mime.startsWith("image/") || ext in setOf("png", "jpg", "jpeg", "webp", "heic", "bmp")) {
            info["kind"] = "image_pending_ocr"; info["text"] = ""
            return info
        }
        info["kind"] = "binary"; info["text"] = ""
        return info
    }
}

/** Small offline text extractor for common PDFs. No network, no paid OCR. */
object PdfTextExtractor {
    private data class StreamObj(val dict: String, val data: ByteArray)
    private data class CMap(val map: Map<String, String>, val lengths: List<Int>)

    private fun inflate(bytes: ByteArray): ByteArray? {
        for (nowrap in listOf(false, true)) {
            try {
                val inf = Inflater(nowrap)
                inf.setInput(bytes)
                val out = ByteArrayOutputStream()
                val buf = ByteArray(16 * 1024)
                while (!inf.finished()) {
                    val n = inf.inflate(buf)
                    if (n <= 0) {
                        if (inf.needsInput() || inf.needsDictionary()) break
                    } else out.write(buf, 0, n)
                    if (out.size() > 8 * 1024 * 1024) break
                }
                inf.end()
                if (out.size() > 0) return out.toByteArray()
            } catch (_: Throwable) { }
        }
        return null
    }

    private fun decodeStream(dict: String, raw: ByteArray): ByteArray {
        return if (Regex("/Filter\\s*(?:\\[[^\\]]*FlateDecode|/FlateDecode)").containsMatchIn(dict)) {
            inflate(raw) ?: raw
        } else raw
    }

    private fun parseCMap(text: String): Map<String, String> {
        val map = HashMap<String, String>()
        val bfchar = Regex("beginbfchar([\\s\\S]*?)endbfchar").findAll(text)
        for (block in bfchar) {
            val pairs = Regex("<([0-9A-Fa-f]+)>\\s*<([0-9A-Fa-f]+)>").findAll(block.groupValues[1])
            for (p in pairs) {
                val src = p.groupValues[1].uppercase()
                val dstHex = p.groupValues[2]
                map[src] = hexToUnicode(dstHex)
            }
        }
        val bfrange = Regex("beginbfrange([\\s\\S]*?)endbfrange").findAll(text)
        for (block in bfrange) {
            val rangeRe = Regex("<([0-9A-Fa-f]+)>\\s*<([0-9A-Fa-f]+)>\\s*(?:<([0-9A-Fa-f]+)>|\\[([^\\]]*)\\])")
            for (m in rangeRe.findAll(block.groupValues[1])) {
                val startHex = m.groupValues[1]
                val endHex = m.groupValues[2]
                val start = startHex.toLong(16)
                val end = endHex.toLong(16)
                if (end < start || end - start > 4096) continue
                val width = startHex.length
                val arrayItems = Regex("<([0-9A-Fa-f]+)>").findAll(m.groupValues[4]).map { it.groupValues[1] }.toList()
                if (m.groupValues[3].isNotEmpty()) {
                    val base = m.groupValues[3].toLong(16)
                    for (code in start..end) {
                        val srcHex = code.toString(16).uppercase().padStart(width, '0')
                        val dstHex = (base + (code - start)).toString(16).uppercase().padStart(m.groupValues[3].length, '0')
                        map[srcHex] = hexToUnicode(dstHex)
                    }
                } else {
                    for ((idx, item) in arrayItems.withIndex()) {
                        val code = start + idx
                        if (code > end) break
                        val srcHex = code.toString(16).uppercase().padStart(width, '0')
                        map[srcHex] = hexToUnicode(item)
                    }
                }
            }
        }
        return map
    }

    private fun hexToUnicode(hex: String): String {
        if (hex.isEmpty()) return ""
        val clean = if (hex.length % 4 == 0) hex else hex.padStart(((hex.length + 3) / 4) * 4, '0')
        return try {
            val bytes = ByteArray(clean.length / 2) { i -> clean.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
            String(bytes, Charsets.UTF_16BE)
        } catch (_: Throwable) { "" }
    }

    private fun decodeLiteral(s: String): ByteArray {
        val out = ByteArrayOutputStream()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c != '\\') { out.write(c.code and 0xFF); i++; continue }
            i++
            if (i >= s.length) break
            val e = s[i]
            when (e) {
                'n' -> { out.write('\n'.code); i++ }
                'r' -> { out.write('\r'.code); i++ }
                't' -> { out.write('\t'.code); i++ }
                'b' -> { out.write('\b'.code); i++ }
                'f' -> { out.write(0x0c); i++ }
                '(', ')', '\\' -> { out.write(e.code and 0xFF); i++ }
                '\r' -> { i++; if (i < s.length && s[i] == '\n') i++ }
                '\n' -> { i++ }
                in '0'..'7' -> {
                    var v = 0; var count = 0
                    while (i < s.length && count < 3 && s[i] in '0'..'7') {
                        v = v * 8 + (s[i] - '0'); i++; count++
                    }
                    out.write(v and 0xFF)
                }
                else -> { out.write(e.code and 0xFF); i++ }
            }
        }
        return out.toByteArray()
    }

    private fun decodeBytes(raw: ByteArray, cmap: Map<String, String>, codeLengths: List<Int>): String {
        if (cmap.isNotEmpty()) {
            val sb = StringBuilder()
            var i = 0
            while (i < raw.size) {
                var matched = false
                for (len in codeLengths) {
                    if (i + len > raw.size) continue
                    val key = (0 until len).joinToString("") { "%02X".format(raw[i + it]) }
                    val hit = cmap[key]
                    if (hit != null) { sb.append(hit); i += len; matched = true; break }
                }
                if (!matched) {
                    if (i + 1 < raw.size) {
                        val key2 = "%02X%02X".format(raw[i], raw[i + 1])
                        val hit = cmap[key2]
                        if (hit != null) { sb.append(hit); i += 2; continue }
                    }
                    val b = raw[i].toInt() and 0xFF
                    if (b in 32..126) sb.append(b.toChar())
                    i++
                }
            }
            if (sb.isNotBlank()) return sb.toString()
        }
        if (raw.size >= 2 && raw[0] == 0xFE.toByte() && raw[1] == 0xFF.toByte()) {
            return String(raw, 2, raw.size - 2, Charsets.UTF_16BE)
        }
        return String(raw, Charsets.ISO_8859_1)
    }

    private fun inlineDictionary(body: String, key: String): String? {
        val head = Regex("/${Regex.escape(key)}\\s+").find(body) ?: return null
        var i = head.range.last + 1
        while (i < body.length && body[i].isWhitespace()) i++
        if (i + 1 >= body.length || body[i] != '<' || body[i + 1] != '<') return null
        val start = i + 2
        var depth = 1
        i += 2
        while (i + 1 < body.length && depth > 0) {
            if (body[i] == '<' && body[i + 1] == '<') {
                depth++
                i += 2
            } else if (body[i] == '>' && body[i + 1] == '>') {
                depth--
                if (depth == 0) return body.substring(start, i)
                i += 2
            } else {
                i++
            }
        }
        return null
    }

    private fun dictionaryOrRef(body: String, key: String, bodies: Map<Int, String>): String? {
        val ref = Regex("/${Regex.escape(key)}\\s+(\\d+)\\s+\\d+\\s+R").find(body)
        if (ref != null) return ref.groupValues[1].toIntOrNull()?.let { bodies[it] }
        return inlineDictionary(body, key)
    }

    private fun pageResources(body: String, bodies: Map<Int, String>): String? {
        var current = body
        repeat(8) {
            val resources = dictionaryOrRef(current, "Resources", bodies)
            if (!resources.isNullOrBlank()) return resources
            val parent = Regex("/Parent\\s+(\\d+)\\s+\\d+\\s+R").find(current)
                ?.groupValues?.get(1)?.toIntOrNull() ?: return null
            current = bodies[parent] ?: return null
        }
        return null
    }

    private fun pageFontMaps(
        pageBody: String,
        bodies: Map<Int, String>,
        streams: Map<Int, StreamObj>,
    ): Map<String, CMap> {
        val resources = pageResources(pageBody, bodies) ?: return emptyMap()
        val fontDict = dictionaryOrRef(resources, "Font", bodies) ?: return emptyMap()
        val out = LinkedHashMap<String, CMap>()
        val refs = Regex("/([A-Za-z0-9_.+-]+)\\s+(\\d+)\\s+\\d+\\s+R").findAll(fontDict)
        for (ref in refs) {
            val fontName = ref.groupValues[1]
            val fontObj = ref.groupValues[2].toIntOrNull() ?: continue
            val fontBody = bodies[fontObj] ?: continue
            val toUnicode = Regex("/ToUnicode\\s+(\\d+)\\s+\\d+\\s+R").find(fontBody)
                ?.groupValues?.get(1)?.toIntOrNull() ?: continue
            val stream = streams[toUnicode] ?: continue
            val map = parseCMap(String(stream.data, Charsets.ISO_8859_1))
            if (map.isNotEmpty()) {
                val lengths = map.keys.map { it.length / 2 }.filter { it > 0 }.distinct().sorted()
                out[fontName] = CMap(map, lengths)
            }
        }
        return out
    }

    private fun orderedPageIds(bodies: Map<Int, String>): List<Int> {
        val catalog = bodies.values.firstOrNull {
            Regex("/Type\\s*/Catalog\\b").containsMatchIn(it)
        } ?: return emptyList()
        val root = Regex("/Pages\\s+(\\d+)\\s+\\d+\\s+R").find(catalog)
            ?.groupValues?.get(1)?.toIntOrNull() ?: return emptyList()
        val out = mutableListOf<Int>()
        val seen = HashSet<Int>()
        fun visit(id: Int, depth: Int) {
            if (depth > 64 || !seen.add(id)) return
            val body = bodies[id] ?: return
            if (Regex("/Type\\s*/Pages\\b").containsMatchIn(body)) {
                val kids = Regex("/Kids\\s*\\[([^\\]]*)\\]").find(body)?.groupValues?.get(1)
                    ?: return
                for (ref in Regex("(\\d+)\\s+\\d+\\s+R").findAll(kids)) {
                    ref.groupValues[1].toIntOrNull()?.let { visit(it, depth + 1) }
                }
            } else if (Regex("/Type\\s*/Page(?![sA-Za-z])").containsMatchIn(body)) {
                out.add(id)
            }
        }
        visit(root, 0)
        return out
    }

    private fun extractStreamText(
        content: String,
        fonts: Map<String, CMap>,
        fallback: CMap,
    ): String {
        val sb = StringBuilder()
        val blockRe = Regex("BT([\\s\\S]*?)ET")
        for (block in blockRe.findAll(content)) {
            val body = block.groupValues[1]
            val tokenRe = Regex("\\((?:\\\\.|[^\\\\()])*\\)|<[0-9A-Fa-f\\s]+>|/[^\\s/<>\\[\\]()]+|\\bTj\\b|\\bTJ\\b|\\bTd\\b|\\bTD\\b|\\bT\\*\\b|\\bTm\\b|\\bTf\\b|'|\"")
            var pending = StringBuilder()
            var currentFont: String? = null
            var lastName: String? = null
            for (t in tokenRe.findAll(body)) {
                val v = t.value
                when {
                    v.startsWith("/") -> lastName = v.substring(1)
                    v == "Tf" -> {
                        currentFont = lastName
                        lastName = null
                    }
                    v.startsWith("(") -> {
                        val active = currentFont?.let { fonts[it] } ?: fallback
                        pending.append(
                            decodeBytes(
                                decodeLiteral(v.substring(1, v.length - 1)),
                                active.map,
                                active.lengths,
                            )
                        )
                    }
                    v.startsWith("<") -> {
                        val hex = v.substring(1, v.length - 1).replace(Regex("\\s+"), "")
                        val bytes = ByteArray(hex.length / 2) { i -> hex.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
                        val active = currentFont?.let { fonts[it] } ?: fallback
                        pending.append(decodeBytes(bytes, active.map, active.lengths))
                    }
                    v == "Tj" || v == "TJ" || v == "'" || v == "\"" -> { sb.append(pending); pending = StringBuilder() }
                    v == "Td" || v == "TD" || v == "T*" || v == "Tm" -> {
                        if (pending.isNotEmpty()) { sb.append(pending); pending = StringBuilder() }
                        sb.append('\n')
                    }
                }
            }
            if (pending.isNotEmpty()) sb.append(pending)
            sb.append('\n')
        }
        return sb.toString().replace(Regex("[\\u0000-\\u0008\\u000b\\u000c\\u000e-\\u001f]"), "")
            .lines().joinToString("\n") { it.trimEnd() }.replace(Regex("\\n{3,}"), "\n\n").trim()
    }

    fun extract(file: File): List<Pair<Int, String>> {
        val bytes = file.readBytes()
        if (bytes.size > 80 * 1024 * 1024) return emptyList()
        val text = String(bytes, Charsets.ISO_8859_1)
        val objects = HashMap<Int, StreamObj>()
        val bodies = HashMap<Int, String>()
        val headerRe = Regex("(\\d+)\\s+\\d+\\s+obj\\b")
        val all = headerRe.findAll(text).toList()
        for (m in all) {
            val objNum = m.groupValues[1].toIntOrNull() ?: continue
            val endIdx = text.indexOf("endobj", m.range.last + 1).let { if (it < 0) text.length else it }
            val body = text.substring(m.range.last + 1, endIdx)
            bodies[objNum] = body
            val sIdx = body.indexOf("stream")
            if (sIdx < 0) continue
            var start = sIdx + "stream".length
            if (start < body.length && body[start] == '\r') start++
            if (start < body.length && body[start] == '\n') start++
            val eIdx = body.lastIndexOf("endstream")
            if (eIdx < start) continue
            val dict = body.substring(0, sIdx)
            val raw = body.substring(start, eIdx).toByteArray(Charsets.ISO_8859_1)
            objects[objNum] = StreamObj(dict, decodeStream(dict, raw))
        }
        // Build a document-level ToUnicode map from all CMap streams.
        val cmap = HashMap<String, String>()
        for (obj in objects.values) {
            val s = String(obj.data, Charsets.ISO_8859_1)
            if (s.contains("beginbfchar") || s.contains("beginbfrange")) cmap.putAll(parseCMap(s))
        }
        val codeLengths = cmap.keys.map { it.length / 2 }.filter { it > 0 }.distinct().sorted()
        val fallback = CMap(cmap, codeLengths)
        // Map pages to their /Contents streams in page order.
        val pages = mutableListOf<Pair<Int, String>>()
        val pageObjRe = Regex("/Type\\s*/Page(?![sA-Za-z])")
        val pagesObjRe = Regex("/Type\\s*/Pages\\b")
        val contentRefRe = Regex("/Contents\\s+(?:(\\d+)\\s+\\d+\\s+R|\\[([^\\]]*)\\])")
        val orderedIds = orderedPageIds(bodies)
        val actualPages = if (orderedIds.isNotEmpty()) {
            orderedIds.mapNotNull { id -> bodies[id]?.let { id to it } }
        } else {
            bodies.entries
                .filter {
                    pageObjRe.containsMatchIn(it.value) &&
                        !pagesObjRe.containsMatchIn(it.value.substring(0, minOf(it.value.length, 600)))
                }
                .sortedBy { it.key }
                .map { it.key to it.value }
        }
        if (actualPages.isNotEmpty()) {
            for (entry in actualPages) {
                val dict = entry.second
                val fonts = pageFontMaps(dict, bodies, objects)
                val refs = mutableListOf<Int>()
                for (cm in contentRefRe.findAll(dict)) {
                    val single = cm.groupValues[1]
                    if (single.isNotEmpty()) refs.add(single.toIntOrNull() ?: continue)
                    else Regex("(\\d+)\\s+\\d+\\s+R").findAll(cm.groupValues[2]).forEach { refs.add(it.groupValues[1].toIntOrNull() ?: 0) }
                }
                val content = refs.mapNotNull { objects[it] }.joinToString("\n") { String(it.data, Charsets.ISO_8859_1) }
                val extracted = if (content.isNotEmpty()) extractStreamText(content, fonts, fallback) else ""
                if (extracted.isNotBlank() && extracted.any { it.isLetterOrDigit() || it.code > 0x2E80 }) {
                    pages.add((pages.size + 1) to extracted)
                }
            }
        }
        if (pages.isEmpty()) {
            // Fallback: parse all streams containing text operators, assigning page order.
            Regex("/Type\\s*/Page\\b").findAll(text).count()
            for (entry in objects.entries.sortedBy { it.key }) {
                val s = String(entry.value.data, Charsets.ISO_8859_1)
                if (!s.contains("BT") || !(s.contains("Tj") || s.contains("TJ"))) continue
                val extracted = extractStreamText(s, emptyMap(), fallback)
                if (extracted.isNotBlank() && extracted.any { it.isLetterOrDigit() || it.code > 0x2E80 }) {
                    pages.add((pages.size + 1) to extracted)
                }
                if (pages.size >= 60) break
            }
        }
        // Filter out streams that are clearly CMaps or fonts.
        return pages.filter { it.second.isNotBlank() }.take(80)
    }
}

/** SAF directory snapshots for F5; permissions are persisted grants only. */
object MozeV070Watch {
    private const val PREFS = "moze_v070_watch_v1"
    private const val KEY_GRANTS = "grants"
    private const val MAX_TEXT = 512 * 1024
    private val observers = LinkedHashMap<String, ContentObserver>()
    private val lastEmitAt = HashMap<String, Long>()
    private val mainHandler = Handler(Looper.getMainLooper())

    private fun grants(context: Context): JSONObject {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_GRANTS, "{}") ?: "{}"
        return runCatching { JSONObject(raw) }.getOrElse { JSONObject() }
    }

    private fun save(context: Context, obj: JSONObject) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_GRANTS, obj.toString()).apply()
    }

    fun rememberGrant(context: Context, treeUri: Uri, purpose: String): Map<String, Any?> {
        val resolver = context.contentResolver
        try {
            resolver.takePersistableUriPermission(treeUri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) { }
        val id = "tree_" + MessageDigest.getInstance("SHA-256").digest(treeUri.toString().toByteArray())
            .joinToString("") { "%02x".format(it) }.take(12)
        val label = uriDisplayName(context, treeUri) ?: treeUri.lastPathSegment?.take(60) ?: "已选目录"
        val all = grants(context)
        all.put(id, JSONObject().put("uri", treeUri.toString()).put("label", label).put("purpose", purpose))
        save(context, all)
        if (purpose == "watch") startObserver(context, id, treeUri)
        return mapOf("ok" to true, "grantId" to id, "label" to label, "purpose" to purpose, "platform" to "android")
    }

    fun release(context: Context, grantId: String): Boolean {
        val all = grants(context)
        val row = all.optJSONObject(grantId) ?: return false
        val uri = Uri.parse(row.optString("uri"))
        stopObserver(context, grantId)
        try { context.contentResolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch (_: Throwable) { }
        all.remove(grantId)
        save(context, all)
        return true
    }

    private fun startObserver(context: Context, grantId: String, treeUri: Uri) {
        if (observers.containsKey(grantId)) return
        val observer = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean, uri: Uri?) {
                emitChange(grantId)
            }
        }
        try {
            context.contentResolver.registerContentObserver(treeUri, true, observer)
            // Some providers send notifications on the tree's document URI
            // rather than the tree URI itself; register both when they differ.
            val rootDocId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull()
            if (!rootDocId.isNullOrBlank()) {
                val rootUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
                if (rootUri != treeUri) {
                    context.contentResolver.registerContentObserver(rootUri, true, observer)
                }
            }
            observers[grantId] = observer
        } catch (_: Throwable) {
            runCatching { context.contentResolver.unregisterContentObserver(observer) }
        }
    }

    private fun stopObserver(context: Context, grantId: String) {
        val observer = observers.remove(grantId) ?: return
        runCatching { context.contentResolver.unregisterContentObserver(observer) }
        lastEmitAt.remove(grantId)
    }

    private fun emitChange(grantId: String) {
        val now = System.currentTimeMillis()
        val previous = lastEmitAt[grantId] ?: 0L
        if (now - previous < 180L) return
        lastEmitAt[grantId] = now
        MozeV070Bridge.emitEvent(mapOf(
            "type" to "watch",
            "grantId" to grantId,
            "atMs" to now,
        ))
    }

    fun shutdown(context: Context) {
        for (id in observers.keys.toList()) stopObserver(context, id)
    }

    private fun uriDisplayName(context: Context, uri: Uri): String? = try {
        context.contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    } catch (_: Throwable) { null }

    private fun hasGrant(context: Context, uri: Uri): Boolean {
        val persisted = context.contentResolver.persistedUriPermissions
        return persisted.any { it.uri == uri && it.isReadPermission }
    }

    /**
     * Resolves a relative path only inside the persisted SAF tree grant. This
     * is never a general filesystem path resolver: absolute paths, dot
     * segments, control characters and overly deep paths are rejected.
     */
    private fun resolveDocumentUri(
        context: Context,
        treeUri: Uri,
        relativePath: String,
    ): Uri? {
        val clean = relativePath.replace('\\', '/').trim().trim('/')
        if (clean.isEmpty() || clean.length > 1024) return null
        val parts = clean.split('/').filter { it.isNotEmpty() }
        if (parts.isEmpty() || parts.size > 8) return null
        if (parts.any { it == "." || it == ".." || it.any { ch -> ch.code < 0x20 || ch.code == 0x7f } }) {
            return null
        }
        var docId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull()
        if (docId.isNullOrBlank()) return null
        val resolver = context.contentResolver
        for (part in parts) {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            )
            var nextId: String? = null
            try {
                resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                    while (cursor.moveToNext()) {
                        if (cursor.getString(1) == part) {
                            nextId = cursor.getString(0)
                            break
                        }
                    }
                }
            } catch (_: SecurityException) {
                return null
            } catch (_: Throwable) {
                return null
            }
            if (nextId.isNullOrBlank()) return null
            docId = nextId
        }
        return DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
    }

    /** Opens the verified original file with the system viewer, never by shell. */
    fun openOriginal(
        context: Context,
        grantId: String,
        relativePath: String,
    ): Map<String, Any?> {
        val row = grants(context).optJSONObject(grantId)
            ?: return mapOf(
                "ok" to false,
                "code" to "missing",
                "error" to "监听目录授权不存在",
            )
        val treeUri = runCatching { Uri.parse(row.optString("uri")) }.getOrNull()
            ?: return mapOf("ok" to false, "code" to "bad_grant", "error" to "监听目录授权无效")
        if (!hasGrant(context, treeUri)) {
            return mapOf(
                "ok" to false,
                "code" to "permission_revoked",
                "error" to "目录权限已撤销，无法打开原件",
            )
        }
        val docUri = resolveDocumentUri(context, treeUri, relativePath)
            ?: return mapOf(
                "ok" to false,
                "code" to "not_found",
                "error" to "原件已移动、改名或不再位于已授权目录",
            )
        val mime = runCatching { context.contentResolver.getType(docUri) }.getOrNull()
            ?.takeIf { it.isNotBlank() } ?: "*/*"
        if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
            return mapOf("ok" to false, "code" to "is_directory", "error" to "目标是目录，不是文件")
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(docUri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            mapOf("ok" to true, "opened" to true, "mime" to mime)
        } catch (_: Throwable) {
            mapOf(
                "ok" to false,
                "code" to "no_handler",
                "error" to "系统没有可用应用打开此文件类型；原件仍保留在监听目录",
            )
        }
    }

    fun snapshot(context: Context, grantId: String): Map<String, Any?> {
        val row = grants(context).optJSONObject(grantId)
            ?: return mapOf("ok" to false, "code" to "missing", "error" to "监听目录不存在", "granted" to false, "files" to emptyList<Any?>())
        val treeUri = Uri.parse(row.optString("uri"))
        if (!hasGrant(context, treeUri)) {
            stopObserver(context, grantId)
            return mapOf("ok" to false, "code" to "permission_revoked", "error" to "目录权限已撤销，停止读取和预览",
                "granted" to false, "files" to emptyList<Any?>())
        }
        startObserver(context, grantId, treeUri)
        val files = mutableListOf<Map<String, Any?>>()
        var truncated = false
        fun walk(parentDocId: String, relDir: String, depth: Int) {
            if (depth > 4 || files.size >= 200) { truncated = true; return }
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            )
            try {
                context.contentResolver.query(childrenUri, projection, null, null, null)?.use { c ->
                    while (c.moveToNext()) {
                        if (files.size >= 200) { truncated = true; break }
                        val docId = c.getString(0) ?: continue
                        val name = c.getString(1) ?: continue
                        val mime = c.getString(2) ?: ""
                        val size = if (c.isNull(3)) 0L else c.getLong(3)
                        val modified = if (c.isNull(4)) 0L else c.getLong(4)
                        val rel = if (relDir.isEmpty()) name else "$relDir/$name"
                        if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                            walk(docId, rel, depth + 1)
                            continue
                        }
                        if (name.startsWith(".") || name.endsWith(".tmp") || name.endsWith(".part")) continue
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                        val md = MessageDigest.getInstance("SHA-256")
                        var bytes = 0L
                        var content: String? = null
                        val textLike = mime.startsWith("text/") || mime == "application/json" ||
                            name.lowercase().endsWith(".csv") || name.lowercase().endsWith(".txt") || name.lowercase().endsWith(".md")
                        val textBuf = if (textLike) ByteArrayOutputStream() else null
                        try {
                            context.contentResolver.openInputStream(docUri)?.use { input ->
                                val buf = ByteArray(64 * 1024)
                                while (true) {
                                    val n = input.read(buf)
                                    if (n <= 0) break
                                    bytes += n
                                    if (bytes > 120L * 1024L * 1024L) break
                                    md.update(buf, 0, n)
                                    if (textBuf != null && textBuf.size() < MAX_TEXT) {
                                        val remain = MAX_TEXT - textBuf.size()
                                        textBuf.write(buf, 0, minOf(n, remain))
                                    }
                                }
                            }
                        } catch (_: Throwable) { continue }
                        if (textBuf != null) {
                            content = String(textBuf.toByteArray(), Charsets.UTF_8).removePrefix("\uFEFF")
                        }
                        val digest = md.digest().joinToString("") { "%02x".format(it) }
                        files.add(mapOf(
                            "path" to rel, "name" to name, "relativePath" to rel,
                            "modifiedMs" to modified, "bytes" to bytes, "mime" to mime,
                            if (content != null) "content" to content else "content" to null,
                            "version" to digest, "sha256" to digest,
                        ))
                    }
                }
            } catch (_: SecurityException) {
                truncated = true
            } catch (_: Throwable) { }
        }
        val rootDocId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull()
        if (rootDocId.isNullOrBlank()) {
            return mapOf("ok" to false, "code" to "bad_grant", "error" to "目录授权无效", "granted" to false, "files" to emptyList<Any?>())
        }
        walk(rootDocId, "", 0)
        // Deterministic ordering for stable diffs.
        val sorted = files.sortedBy { it["path"] as String }
        return mapOf(
            "ok" to true, "granted" to true, "files" to sorted,
            "truncated" to truncated, "checkedAtMs" to System.currentTimeMillis(),
            "label" to row.optString("label"),
        )
    }
}
