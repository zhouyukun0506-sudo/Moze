package com.openmausbot.android.feature.flutter

/** Plain text and PDF keep source math, code fences and indentation; only
 * structural headings outside code are promoted to typographic runs. */
internal object DocumentLines {
    data class Line(val text: String, val level: Int)

    fun parse(source: String): Sequence<Line> = sequence {
        var mark: Char? = null
        var count = 0
        for (row in source.lineSequence()) {
            val left = row.trimStart(' ')
            val first = left.firstOrNull()
            val length = left.takeWhile { it == first }.length
            yield(when {
                mark != null -> {
                    if (first == mark && length >= count && left.drop(length).isBlank()) mark = null
                    Line(row, -1)
                }
                (first == '`' || first == '~') && length >= 3 -> {
                    mark = first
                    count = length
                    Line(row, -1)
                }
                row.startsWith("# ") -> Line(row.drop(2), 1)
                row.startsWith("## ") -> Line(row.drop(3), 2)
                row.startsWith("**") && row.endsWith(":**") && row.length >= 5 -> Line(row.drop(2).dropLast(2), 2)
                else -> Line(row, 0)
            })
        }
    }
}
