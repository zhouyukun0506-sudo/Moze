package com.openmausbot.android.feature.chat

import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.R
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * The rich tool rows: a terminal/command block, a diff card, a browser action
 * card, and the generic collapsed tool row (pretty JSON when the result is
 * structured).
 *
 * The wire's `tool` record carries `name`, `label`, `summary`, `input` and
 * `output`; `input`/`output` are the harness's JSON strings when the tool has
 * structured data. Each card is collapsed to its one-line summary and expands
 * on tap; a row whose output was clipped is fetched lazily through
 * `/api/threads/<thread>/messages/<message>/tool`, like the WebView does.
 */
internal class ChatToolHost(
    val context: android.content.Context,
    val theme: ChatTheme,
    val message: ChatMsg,
    val initialOutput: String?,
    val toolOutput: (String) -> String?,
    val fetchOutput: ((callback: (String?) -> Unit) -> Unit),
    val onCopy: (String) -> Unit,
)

internal object ChatToolViews {

    fun build(host: ChatToolHost): View {
        val tool = host.message.tool ?: return systemLine(host, host.message.text.ifBlank { host.message.kind })
        return when {
            tool.isError -> errorRow(host, tool)
            tool.looksLikeTerminal -> terminalCard(host, tool)
            tool.looksLikeDiff -> diffCard(host, tool)
            tool.looksLikeBrowser -> browserCard(host, tool)
            else -> genericRow(host, tool)
        }
    }

    // ------------------------------------------------------------------ error

    private fun errorRow(host: ChatToolHost, tool: ChatTool): View {
        val theme = host.theme
        val name = tool.label ?: tool.stepTitle ?: tool.name
        val shell = shell(host, danger = true)
        val header = headerRow(host, name, theme.colors.danger, showChevron = true)
        shell.addView(header.row)
        val detail = monospace(host, tool.summary ?: tool.output ?: "", theme.colors.sublabel)
        detail.visibility = View.GONE
        shell.addView(detail)
        attachExpand(host, shell, header.chevron, detail, tool)
        return shell
    }

    // --------------------------------------------------------------- terminal

    private fun terminalCard(host: ChatToolHost, tool: ChatTool): View {
        val theme = host.theme
        val input = json(tool.input)
        val command = firstString(input, "command", "cmd", "script", "code")
            ?: tool.summary?.takeIf { it.isNotBlank() }
            ?: tool.label
            ?: tool.name
        val shell = shell(host, danger = false)
        val header = headerRow(
            host,
            host.context.getString(R.string.chat_tool_terminal),
            theme.colors.sublabel,
            showChevron = true,
        )
        shell.addView(header.row)
        val commandView = theme.textView("$ " + oneLine(command, 180), theme.colors.label, theme.type.mono(11.5f)).apply {
            typeface = theme.monoTypeface()
            background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
            setPadding(theme.dp(10), theme.dp(8), theme.dp(10), theme.dp(8))
            setTextIsSelectable(true)
        }
        shell.addView(commandView, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = theme.dp(6) })
        val output = monospace(
            host,
            tool.output?.takeIf { it.isNotBlank() } ?: host.context.getString(R.string.chat_native_tool_loading),
            if (tool.output.isNullOrBlank()) theme.colors.faint else theme.colors.sublabel,
        )
        output.visibility = View.GONE
        shell.addView(output, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = theme.dp(4) })
        attachExpand(host, shell, header.chevron, output, tool) { fetched ->
            output.setTextColor(theme.colors.sublabel)
            output.text = fetched
        }
        return shell
    }

    // ------------------------------------------------------------------- diff

    private fun diffCard(host: ChatToolHost, tool: ChatTool): View {
        val theme = host.theme
        val input = json(tool.input)
        val path = firstString(input, "path", "file", "filename", "target")
        val patch = firstString(input, "diff", "patch", "new_string", "content")
            ?: tool.output?.takeIf { it.contains("@@") || it.contains("*** Begin Patch") }
        val shell = shell(host, danger = false)
        val header = headerRow(
            host,
            host.context.getString(R.string.chat_tool_diff),
            theme.colors.sublabel,
            showChevron = true,
        )
        shell.addView(header.row)
        if (path != null) {
            shell.addView(
                theme.textView(path, theme.colors.faint, theme.type.mono(11f)).apply {
                    typeface = theme.monoTypeface()
                    setPadding(theme.dp(26), 0, 0, theme.dp(2))
                },
            )
        }
        val lines = diffLines(host, tool, patch)
        val body = LinearLayout(host.context).apply { orientation = LinearLayout.VERTICAL }
        if (lines.isEmpty()) {
            body.addView(monospace(host, tool.summary ?: tool.output ?: "", theme.colors.sublabel))
        } else {
            for (line in lines.take(MAX_DIFF_LINES)) {
                val rendered = theme.textView(line.text, diffColor(host, line.kind), theme.type.mono(11.5f)).apply {
                    typeface = theme.monoTypeface()
                    setPadding(theme.dp(8), theme.dp(1), theme.dp(8), theme.dp(1))
                    if (line.kind != DiffKind.CONTEXT) {
                        setBackgroundColor(
                            theme.theme.withAlpha(
                                if (line.kind == DiffKind.ADD) theme.colors.success else theme.colors.danger,
                                if (theme.theme.dark) 0.16f else 0.10f,
                            ),
                        )
                    }
                }
                body.addView(rendered, LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ))
            }
            if (lines.size > MAX_DIFF_LINES) {
                body.addView(theme.textView(host.context.getString(R.string.chat_tool_more_lines, lines.size - MAX_DIFF_LINES), theme.colors.faint, theme.type.caption))
            }
        }
        body.visibility = View.GONE
        shell.addView(body)
        if (patch != null) {
            val copy = theme.textView(host.context.getString(R.string.chat_tool_copy), theme.colors.accentText, theme.type.caption)
            copy.setPadding(theme.dp(26), theme.dp(4), 0, 0)
            copy.isClickable = true
            copy.setOnClickListener { host.onCopy(patch) }
            shell.addView(copy)
        }
        attachExpand(host, shell, header.chevron, body, tool)
        return shell
    }

    // ---------------------------------------------------------------- browser

    private fun browserCard(host: ChatToolHost, tool: ChatTool): View {
        val theme = host.theme
        val input = json(tool.input)
        val url = firstString(input, "url", "href", "link")
        val action = firstString(input, "action", "type", "name") ?: tool.name
        val shell = shell(host, danger = false)
        val header = headerRow(
            host,
            host.context.getString(R.string.chat_tool_browser),
            theme.colors.sublabel,
            showChevron = true,
        )
        shell.addView(header.row)
        if (url != null) {
            shell.addView(
                theme.textView(url, theme.colors.accentText, theme.type.footnote).apply {
                    setPadding(theme.dp(26), 0, 0, theme.dp(2))
                    maxLines = 2
                },
            )
        }
        if (action.isNotBlank() && action != tool.name) {
            shell.addView(
                theme.textView(action, theme.colors.faint, theme.type.caption).apply {
                    setPadding(theme.dp(26), 0, 0, 0)
                },
            )
        }
        val body = LinearLayout(host.context).apply { orientation = LinearLayout.VERTICAL }
        body.addView(monospace(host, tool.summary ?: tool.output ?: "", theme.colors.sublabel))
        body.visibility = View.GONE
        shell.addView(body)
        attachExpand(host, shell, header.chevron, body, tool)
        return shell
    }

    // ---------------------------------------------------------------- generic

    private fun genericRow(host: ChatToolHost, tool: ChatTool): View {
        val theme = host.theme
        val shell = shell(host, danger = false)
        val name = tool.label ?: tool.stepTitle ?: tool.name
        val header = headerRow(host, name, theme.colors.sublabel, showChevron = true)
        shell.addView(header.row)
        val summary = tool.summary ?: tool.output?.let { ChatMarkdown.firstLine(it, 200) }
        if (summary != null) {
            val sub = theme.textView(summary, theme.colors.faint, theme.type.mono(11f))
            theme.singleLine(sub)
            sub.setPadding(theme.dp(26), theme.dp(2), 0, 0)
            shell.addView(sub)
        }
        val detail = detailedBody(host, tool)
        detail.visibility = View.GONE
        shell.addView(detail)
        attachExpand(host, shell, header.chevron, detail, tool) { fetched ->
            if (detail is LinearLayout) {
                detail.addView(label(host, host.context.getString(R.string.chat_tool_output)))
                detail.addView(monospace(host, prettyJson(fetched) ?: fetched, theme.colors.sublabel))
            }
        }
        return shell
    }

    private fun detailedBody(host: ChatToolHost, tool: ChatTool): View {
        val theme = host.theme
        val column = LinearLayout(host.context).apply { orientation = LinearLayout.VERTICAL }
        val input = prettyJson(tool.input)
        val output = prettyJson(tool.output)
        if (input != null && input != "{}") {
            column.addView(label(host, host.context.getString(R.string.chat_tool_input)))
            column.addView(monospace(host, input, theme.colors.sublabel))
        }
        if (output != null && output.isNotBlank()) {
            column.addView(label(host, host.context.getString(R.string.chat_tool_output)))
            column.addView(monospace(host, output, theme.colors.sublabel))
        } else if (input == null && !tool.output.isNullOrBlank()) {
            column.addView(monospace(host, tool.output.orEmpty(), theme.colors.sublabel))
        } else if (input == null && tool.clipped != true) {
            column.addView(
                theme.textView(
                    host.context.getString(R.string.chat_tool_tap_to_load),
                    theme.colors.faint,
                    theme.type.caption,
                ),
            )
        }
        return column
    }

    // ---------------------------------------------------------------- helpers

    private fun attachExpand(
        host: ChatToolHost,
        shell: LinearLayout,
        chevron: ImageView,
        detail: View,
        tool: ChatTool,
        onFetched: ((String) -> Unit)? = null,
    ) {
        shell.isClickable = true
        var expanded = false
        var loading = false
        shell.setOnClickListener {
            expanded = !expanded
            if (expanded) {
                detail.visibility = View.VISIBLE
                chevron.rotation = 90f
                val hasLocal = !tool.output.isNullOrBlank() || !tool.input.isNullOrBlank()
                if (!hasLocal && onFetched != null && !loading) {
                    loading = true
                    host.fetchOutput { fetched ->
                        loading = false
                        if (!fetched.isNullOrBlank()) {
                            onFetched(fetched)
                        } else {
                            detail.visibility = View.VISIBLE
                            if (detail is LinearLayout) {
                                detail.addView(
                                    host.theme.textView(
                                        host.context.getString(R.string.chat_native_tool_empty),
                                        host.theme.colors.faint,
                                        host.theme.type.caption,
                                    ),
                                )
                            }
                        }
                    }
                }
            } else {
                detail.visibility = View.GONE
                chevron.rotation = 0f
            }
        }
    }

    private fun body(host: ChatToolHost, tool: ChatTool): TextView {
        val output = tool.output?.takeIf { it.isNotBlank() }
        return if (output != null) {
            monospace(host, output, host.theme.colors.sublabel)
        } else {
            val view = monospace(host, host.context.getString(R.string.chat_native_tool_loading), host.theme.colors.faint)
            host.fetchOutput { fetched ->
                view.text = fetched?.takeIf { it.isNotBlank() }
                    ?: host.context.getString(R.string.chat_native_tool_empty)
            }
            view
        }
    }

    private data class Header(val row: LinearLayout, val chevron: ImageView)

    private fun headerRow(host: ChatToolHost, title: String, color: Int, showChevron: Boolean): Header {
        val theme = host.theme
        val row = LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val chevron = ImageView(host.context).apply {
            setImageResource(R.drawable.ic_chevron_right)
            imageTintList = android.content.res.ColorStateList.valueOf(color)
            setPadding(theme.dp(2), theme.dp(2), theme.dp(2), theme.dp(2))
        }
        if (showChevron) {
            row.addView(chevron, LinearLayout.LayoutParams(theme.dp(18), theme.dp(18)).apply {
                marginEnd = theme.dp(8)
            })
        }
        val view = TextView(host.context).apply {
            text = title
            setTextColor(color)
            textSize = 12.5f
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            setIncludeFontPadding(false)
        }
        row.addView(view, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        return Header(row, chevron)
    }

    private fun shell(host: ChatToolHost, danger: Boolean): LinearLayout {
        val theme = host.theme
        val shell = LinearLayout(host.context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(theme.dp(10), theme.dp(9), theme.dp(10), theme.dp(9))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = theme.dp(6) }
        }
        if (danger) {
            shell.background = android.graphics.drawable.GradientDrawable().apply {
                setColor(theme.theme.withAlpha(theme.colors.danger, if (theme.theme.dark) 0.07f else 0.04f))
                setStroke(theme.dp(1).coerceAtLeast(1), theme.theme.withAlpha(theme.colors.danger, 0.26f))
                cornerRadius = theme.dpFloat(OmbRadius.TILE)
            }
        } else {
            shell.background = theme.card(theme.colors.surfaceRaised, OmbRadius.TILE)
        }
        return shell
    }

    private fun label(host: ChatToolHost, text: String): TextView =
        host.theme.textView(text, host.theme.colors.faint, host.theme.type.caption).apply {
            setPadding(host.theme.dp(26), host.theme.dp(6), 0, host.theme.dp(2))
        }

    private fun monospace(host: ChatToolHost, text: String, color: Int): TextView {
        val theme = host.theme
        val view = TextView(host.context).apply {
            this.text = text
            setTextColor(color)
            textSize = 12f
            typeface = theme.monoTypeface()
            setTextIsSelectable(true)
            setPadding(theme.dp(26), theme.dp(6), 0, 0)
            setLineSpacing(theme.dpFloat(2), 1f)
            background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
            val pad = theme.dp(8)
            setPadding(theme.dp(26) + pad, theme.dp(6) + pad / 2, pad, theme.dp(6) + pad / 2)
        }
        view.layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = theme.dp(4) }
        return view
    }

    private fun systemLine(host: ChatToolHost, text: String): View =
        host.theme.textView(text, host.theme.colors.faint, host.theme.type.footnote).apply {
            gravity = Gravity.CENTER
            setPadding(host.theme.dp(12), host.theme.dp(8), host.theme.dp(12), host.theme.dp(8))
        }

    // -------------------------------------------------------------- json utils

    private fun json(raw: String?): JSONObject? {
        if (raw.isNullOrBlank()) return null
        return try {
            JSONObject(raw)
        } catch (_: Throwable) {
            null
        }
    }

    private fun prettyJson(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        return try {
            JSONObject(raw).toString(2)
        } catch (_: Throwable) {
            raw
        }
    }

    private fun firstString(json: JSONObject?, vararg keys: String): String? {
        if (json == null) return null
        for (key in keys) {
            val value = json.optString(key)
            if (value.isNotBlank()) return value
        }
        return null
    }

    private fun oneLine(text: String, limit: Int): String {
        val line = text.lineSequence().firstOrNull { it.isNotBlank() }?.trim().orEmpty()
        return if (line.length > limit) line.take(limit - 1) + "\u2026" else line
    }

    private enum class DiffKind { ADD, REMOVE, CONTEXT, META }

    private data class DiffLine(val kind: DiffKind, val text: String)

    private fun diffLines(host: ChatToolHost, tool: ChatTool, patch: String?): List<DiffLine> {
        val input = json(tool.input)
        val lines = mutableListOf<DiffLine>()
        val old = firstString(input, "old_string", "oldString", "before")
        val new = firstString(input, "new_string", "newString", "after")
        if (patch.isNullOrBlank() && old != null && new != null) {
            old.split('\n').forEach { lines.add(DiffLine(DiffKind.REMOVE, "- $it")) }
            new.split('\n').forEach { lines.add(DiffLine(DiffKind.ADD, "+ $it")) }
            return lines
        }
        val source = patch ?: tool.output
        if (source.isNullOrBlank()) {
            val raw = prettyJson(tool.input)
            return if (raw == null) emptyList() else raw.lines().map { DiffLine(DiffKind.CONTEXT, it) }
        }
        for (line in source.replace("\r\n", "\n").split('\n')) {
            val kind = when {
                line.startsWith("+++") || line.startsWith("---") || line.startsWith("*** ") ||
                    line.startsWith("diff ") || line.startsWith("index ") || line.startsWith("@@") -> DiffKind.META
                line.startsWith("+") -> DiffKind.ADD
                line.startsWith("-") -> DiffKind.REMOVE
                else -> DiffKind.CONTEXT
            }
            if (line.isBlank() && lines.isNotEmpty() && lines.last().text.isBlank()) continue
            lines.add(DiffLine(kind, line))
        }
        return lines
    }

    private fun diffColor(host: ChatToolHost, kind: DiffKind): Int = when (kind) {
        DiffKind.ADD -> host.theme.colors.success
        DiffKind.REMOVE -> host.theme.colors.danger
        DiffKind.META -> host.theme.colors.faint
        DiffKind.CONTEXT -> host.theme.colors.sublabel
    }

    private const val MAX_DIFF_LINES = 240
}
