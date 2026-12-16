package com.openmausbot.android.feature.flutter

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.AbsoluteSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import com.openmausbot.android.BackendClient
import java.io.File
import java.io.FileOutputStream

/** Export only a requested active transcript or a visible task detail. Never
 * interpret content as a filename, HTML, a resource URI or an attachment. */
internal object MozeDocumentOutput {
    data class Document(val file: File, val mime: String)

    fun create(context: Context, args: Map<*, *>, workspace: String, verify: () -> Unit): Document {
        val format = args["format"] as? String ?: error("format")
        val mime = when (format) {
            "md" -> "text/markdown"
            "txt" -> "text/plain"
            "pdf" -> "application/pdf"
            else -> error("format")
        }
        verify()
        val thread = args["threadId"]
        val body = if (thread != null) {
            require(thread is String && thread.matches(Regex("[A-Za-z0-9_-]{1,128}")) && !args.containsKey("body"))
            val reply = BackendClient.authorized(context, "GET", "/api/threads/$thread/export",
                timeoutMs = 30_000, expectedChatWorkspace = workspace)
            check(reply.code in 200..299)
            reply.body
        } else args["body"] as? String ?: error("empty")
        verify()
        require(body.startsWith("# ") && body.toByteArray().size <= 4_194_304)
        val folder = File(context.cacheDir, "diagnostics/moze-documents")
        check((folder.mkdirs() || folder.isDirectory) && folder.canonicalFile == folder)
        // Only expire cache files minted here; never touch originals or other exports.
        val cutoff = System.currentTimeMillis() - 86_400_000L
        folder.listFiles()?.forEach {
            if (it.name.matches(Regex("""Moze-(Chat|Task)-[0-9]+\.(txt|pdf|md)""")) &&
                it.isFile && it.lastModified() in 1L until cutoff && it.canonicalFile == it) it.delete()
        }
        val file = File.createTempFile(if (thread == null) "Moze-Task-" else "Moze-Chat-", ".$format", folder)
        var ok = false
        try {
            FileOutputStream(file).use { stream ->
                when (format) {
                    "pdf" -> pdf(body, stream)
                    "txt" -> stream.write(DocumentLines.parse(body).joinToString("\n") { it.text }.toByteArray())
                    else -> stream.write(body.toByteArray())
                }
                stream.fd.sync()
            }
            verify()
            check(file.length() > 0)
            ok = true
            return Document(file, mime)
        } finally {
            if (!ok) file.delete()
        }
    }

    private fun pdf(source: String, output: FileOutputStream) {
        require(source.toByteArray().size <= 1_048_576 && source.count { it == '\n' } <= 30_000)
        val content = SpannableStringBuilder()
        for ((text, level) in DocumentLines.parse(source)) {
            val start = content.length
            content.append(text).append('\n')
            fun span(value: Any) = content.setSpan(value, start, content.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            when (level) {
                1, 2 -> { span(StyleSpan(Typeface.BOLD)); span(AbsoluteSizeSpan(if (level == 1) 19 else 12)) }
                -1 -> { span(TypefaceSpan("monospace")); span(AbsoluteSizeSpan(10)) }
            }
        }
        val paint = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply { textSize = 11f; color = Color.BLACK }
        val layout = StaticLayout.Builder.obtain(content, 0, content.length, paint, 507)
            .setIncludePad(false).setLineSpacing(2f, 1f)
            .setBreakStrategy(Layout.BREAK_STRATEGY_SIMPLE).build()
        val footer = TextPaint(paint).apply { textSize = 9f; color = Color.DKGRAY }
        val doc = PdfDocument()
        try {
            var pageNumber = 0
            var line = 0
            // Clip only on measured line boundaries, not fixed canvas offsets.
            while (line < layout.lineCount) {
                check(++pageNumber <= 500)
                val top = layout.getLineTop(line)
                var last = line
                while (last + 1 < layout.lineCount && layout.getLineBottom(last + 1) - top <= 746) last++
                val height = layout.getLineBottom(last) - top
                check(height in 1..746)
                val page = doc.startPage(PdfDocument.PageInfo.Builder(595, 842, pageNumber).create())
                try {
                    page.canvas.apply {
                        save()
                        translate(44f, 48f)
                        clipRect(0, 0, 507, height)
                        translate(0f, -top.toFloat())
                        layout.draw(this)
                        restore()
                        drawText("Moze  ·  $pageNumber", 44f, 818f, footer)
                    }
                } finally {
                    doc.finishPage(page)
                }
                line = last + 1
            }
            doc.writeTo(output)
        } finally {
            doc.close()
        }
    }
}
