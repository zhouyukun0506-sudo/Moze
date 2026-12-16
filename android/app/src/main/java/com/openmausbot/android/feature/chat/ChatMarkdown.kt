package com.openmausbot.android.feature.chat

import com.openmausbot.android.OmbRadius
import android.graphics.Typeface
import android.text.SpannableString
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.view.Gravity
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView

/**
 * The markdown the native chat draws in the first wave.
 *
 * The transcript's text is model-authored markdown. The first wave renders the
 * two structures that must never be lost, plus the inline emphasis common in
 * replies:
 *
 *  - paragraphs, separated by blank lines, with line breaks preserved;
 *  - fenced code blocks (``` and ~~~), monospace on an inset surface with their
 *    language label;
 *  - inline `code`, **bold**, ~~strike~~ and [label](url) links (shown as their
 *    label; opening links is the next wave's job with a proper chooser).
 *
 * Tables, images, nested lists and rich widgets stay plain text for now; a
 * reply must read correctly even when it is not styled.
 */
internal object ChatMarkdown {

    internal sealed class Block {
        data class Paragraph(val text: String) : Block()
        data class Code(val language: String?, val code: String) : Block()
    }

    fun blocks(source: String): List<Block> {
        val blocks = mutableListOf<Block>()
        val paragraph = StringBuilder()
        val code = StringBuilder()
        var language: String? = null
        var inCode = false
        var fence = ""
        fun flushParagraph() {
            if (paragraph.isNotEmpty()) {
                blocks.add(Block.Paragraph(paragraph.toString().trimEnd()))
                paragraph.setLength(0)
            }
        }
        for (rawLine in source.replace("\r\n", "\n").split('\n')) {
            val trimmed = rawLine.trimStart()
            if (inCode) {
                if (trimmed.startsWith(fence)) {
                    blocks.add(Block.Code(language, code.toString().trimEnd('\n')))
                    code.setLength(0)
                    inCode = false
                    language = null
                } else {
                    code.append(rawLine).append('\n')
                }
                continue
            }
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) {
                flushParagraph()
                fence = trimmed.take(3)
                language = trimmed.removePrefix(fence).trim().takeIf { it.isNotEmpty() }
                inCode = true
                continue
            }
            if (rawLine.isBlank()) {
                flushParagraph()
            } else {
                paragraph.append(rawLine).append('\n')
            }
        }
        if (inCode) {
            // An unclosed fence (a reply still streaming) is shown as code, never as broken prose.
            blocks.add(Block.Code(language, code.toString().trimEnd('\n')))
        } else {
            flushParagraph()
        }
        return blocks
    }

    fun inline(text: String, theme: ChatTheme, color: Int): CharSequence {
        val builder = SpannableStringBuilder(text)
        applySpan(builder, theme, color, Regex("`([^`\\n]+)`"), TYPE_CODE) { match ->
            ForegroundColorSpan(theme.colors.accentText)
        }
        applySpan(builder, theme, color, Regex("\\*\\*([^*\\n]+)\\*\\*"), TYPE_BOLD) { null }
        applySpan(builder, theme, color, Regex("~~([^~\\n]+)~~"), TYPE_STRIKE) { null }
        applySpan(builder, theme, color, Regex("\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)"), TYPE_LINK) {
            ForegroundColorSpan(theme.colors.accentText)
        }
        return builder
    }

    private const val TYPE_CODE = 0
    private const val TYPE_BOLD = 1
    private const val TYPE_STRIKE = 2
    private const val TYPE_LINK = 3

    private fun applySpan(
        builder: SpannableStringBuilder,
        theme: ChatTheme,
        color: Int,
        pattern: Regex,
        type: Int,
        extra: (MatchResult) -> Any?,
    ) {
        val matches = pattern.findAll(builder.toString()).toList()
        // Apply from the end so replacing a matched region never shifts an earlier match.
        for (match in matches.asReversed()) {
            val content = match.groupValues[1]
            val replacement = if (type == TYPE_LINK) content else content
            builder.replace(match.range.first, match.range.last + 1, replacement)
            val start = match.range.first
            val end = start + replacement.length
            if (start >= end) continue
            when (type) {
                TYPE_CODE -> {
                    builder.setSpan(
                        TypefaceSpan("monospace"),
                        start,
                        end,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                    builder.setSpan(
                        ForegroundColorSpan(theme.colors.accentText),
                        start,
                        end,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                }
                TYPE_BOLD -> builder.setSpan(
                    StyleSpan(Typeface.BOLD),
                    start,
                    end,
                    Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                )
                TYPE_STRIKE -> builder.setSpan(
                    android.text.style.StrikethroughSpan(),
                    start,
                    end,
                    Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                )
                TYPE_LINK -> {
                    builder.setSpan(
                        ForegroundColorSpan(theme.colors.accentText),
                        start,
                        end,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                }
            }
        }
        if (type == TYPE_LINK) return
        val unused = extra
    }

    /**
     * Draws a message body into [container]. [bubble] is the width ceiling for
     * code and quote blocks so they never force the row wider than the screen.
     */
    fun render(container: LinearLayout, theme: ChatTheme, text: String, color: Int, maxWidthPx: Int) {
        for (block in blocks(text)) {
            when (block) {
                is Block.Paragraph -> {
                    val view = theme.textView(inline("", theme, color), color, theme.type.body)
                    view.text = inline(block.text, theme, color)
                    view.setTextColor(color)
                    view.setTextSize(15f)
                    view.setLineSpacing(theme.dpFloat(3), 1.08f)
                    view.setTextIsSelectable(true)
                    view.layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply { topMargin = theme.dp(2); bottomMargin = theme.dp(2) }
                    container.addView(view)
                }
                is Block.Code -> {
                    val card = LinearLayout(container.context).apply {
                        orientation = LinearLayout.VERTICAL
                        background = theme.card(theme.colors.surfaceInset, OmbRadius.TILE)
                        setPadding(theme.dp(10), theme.dp(8), theme.dp(10), theme.dp(10))
                        layoutParams = LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                        ).apply { topMargin = theme.dp(4); bottomMargin = theme.dp(4) }
                    }
                    block.language?.let { lang ->
                        val label = theme.textView(lang, theme.colors.faint, theme.type.caption)
                        label.letterSpacing = 0.06f
                        card.addView(label)
                    }
                    val code = theme.textView(block.code, color, theme.type.mono(12.5f))
                    code.setTextIsSelectable(true)
                    code.typeface = theme.monoTypeface()
                    code.setLineSpacing(theme.dpFloat(2), 1f)
                    code.layoutParams = LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply { if (block.language != null) topMargin = theme.dp(2) }
                    card.addView(code)
                    if (card.layoutParams is LinearLayout.LayoutParams) {
                        (card.layoutParams as LinearLayout.LayoutParams).width =
                            if (maxWidthPx > 0) minOf(maxWidthPx, ViewGroup.LayoutParams.MATCH_PARENT) else ViewGroup.LayoutParams.MATCH_PARENT
                    }
                    container.addView(card)
                }
            }
        }
        if (container.childCount == 0) {
            val empty = theme.textView(text, color, theme.type.body)
            empty.setTextSize(15f)
            container.addView(empty)
        }
    }

    /** A compact one-line form for a collapsed tool row. */
    fun firstLine(text: String, limit: Int = 160): String {
        val first = text.lineSequence().firstOrNull { it.isNotBlank() }.orEmpty().trim()
        return if (first.length > limit) first.take(limit - 1) + "\u2026" else first
    }

    fun centered(container: LinearLayout) {
        container.gravity = Gravity.CENTER
    }

    /** A background span for inline code; kept separate from [inline] for callers that need it alone. */
    fun codeSpan(theme: ChatTheme, text: String): SpannableString =
        SpannableString(text).apply {
            setSpan(
                BackgroundColorSpan(theme.colors.surfaceInset),
                0,
                length,
                Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
            )
            setSpan(TypefaceSpan("monospace"), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }

    fun toolTextView(theme: ChatTheme, text: String, color: Int): TextView =
        theme.textView(text, color, theme.type.mono(12f)).apply {
            setTextIsSelectable(true)
            setLineSpacing(theme.dpFloat(2), 1f)
        }
}
