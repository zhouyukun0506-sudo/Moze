package com.openmausbot.android.feature.chat

import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.net.Uri
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.R
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.round
import kotlin.math.sin
import kotlin.math.cos
import kotlin.math.tan
import kotlin.math.asin
import kotlin.math.acos
import kotlin.math.atan
import kotlin.math.atan2
import kotlin.math.sqrt
import kotlin.math.exp

/**
 * Renders the two Intelligence-UI payload families the app's own teaching uses:
 *
 *  1. `intelligence-ui` fenced blocks inside a bot message — the spec in the
 *     seeded `skills/intelligence-ui/SKILL.md` (calculator, math-explorer,
 *     chart, quiz, cards, table, dashboard, tasks, form, actions, ...).
 *  2. `kind:"widget"` messages — the server's widget tree (Card/Row/Text/
 *     Button/Form/...), pressed through `POST /api/bots/<id>/messages` with a
 *     `widgetAction` body, exactly like the WebView widget runtime.
 *
 * Any unknown kind or unparseable payload degrades to readable text; a widget
 * must never blank the transcript.
 */
internal class ChatIuiHost(
    val context: Context,
    val theme: ChatTheme,
    /** State key prefix (message id) used for quiz scores and checklists. */
    val stateKey: String,
    /** Sends words back to the chat (action prompts, "ask the bot to explain"). */
    val onSend: (String) -> Unit,
    /** Presses a server widget action with its field values, when available. */
    val onPressWidget: ((ref: String, values: JSONObject?) -> Unit)? = null,
    /** Copies text (writing/code kinds). */
    val onCopy: (String) -> Unit,
    /** Opens an `html` card in the sandboxed preview or the virtual split. */
    val onOpenHtml: ((title: String, html: String, split: Boolean) -> Unit)? = null,
)

internal object ChatIui {

    private const val FENCE = "intelligence-ui"

    // --------------------------------------------------------------- fences

    /**
     * Splits a message body into the markdown with the IUI fences removed and
     * the parsed widget specs in order. Tolerates a truncated/streaming fence
     * (it stays markdown until it closes).
     */
    fun extract(text: String): Pair<String, List<JSONObject>> {
        if (!text.contains(FENCE)) return text to emptyList()
        val specs = mutableListOf<JSONObject>()
        val kept = StringBuilder()
        val lines = text.replace("\r\n", "\n").split('\n')
        var index = 0
        while (index < lines.size) {
            val line = lines[index]
            val trimmed = line.trimStart()
            if ((trimmed.startsWith("```") || trimmed.startsWith("~~~")) &&
                (trimmed.removePrefix("```").removePrefix("~~~").trim() == FENCE ||
                    trimmed.removePrefix("```").removePrefix("~~~").trimStart().startsWith("$FENCE "))
            ) {
                val fence = trimmed.take(3)
                val body = StringBuilder()
                var cursor = index + 1
                var closed = false
                while (cursor < lines.size) {
                    val next = lines[cursor].trimStart()
                    if (next.startsWith(fence)) {
                        closed = true
                        break
                    }
                    body.append(lines[cursor]).append('\n')
                    cursor += 1
                }
                if (closed) {
                    parseSpec(body.toString())?.let(specs::add)
                    index = cursor + 1
                    continue
                }
                // Streaming/truncated block: keep it as text until it closes.
                kept.append(line).append('\n')
                index += 1
                continue
            }
            kept.append(line).append('\n')
            index += 1
        }
        return kept.toString().trim() to specs
    }

    fun parseSpec(raw: String): JSONObject? {
        val cleaned = raw.trim().removePrefix("```").removeSuffix("```").trim()
        if (cleaned.isEmpty()) return null
        return try {
            val json = JSONObject(cleaned)
            // A widgetId reference means the payload lives in WidgetStore; keep it
            // as a spec and let the caller resolve it when it can.
            json
        } catch (_: Throwable) {
            null
        }
    }

    // ----------------------------------------------------------- text specs

    fun render(container: LinearLayout, host: ChatIuiHost, raw: JSONObject, messageId: String) {
        val spec = resolvePayload(host.context, raw) ?: return
        val kind = spec.optString("kind").lowercase(Locale.US)
        val card = card(host, kind)
        val title = spec.optString("title").takeIf { it.isNotBlank() }
        if (title != null) card.addView(heading(host, title))
        val lead = spec.optString("caption").takeIf { it.isNotBlank() }
            ?: spec.optString("subtitle").takeIf { it.isNotBlank() }
        if (lead != null) card.addView(caption(host, lead))
        when (kind) {
            "text" -> renderMarkdown(card, host, spec.optString("text").ifBlank { spec.optString("body") })
            "calculator", "formula", "math-explorer" -> renderCalculator(card, host, spec)
            "chart" -> renderChart(card, host, spec)
            "quiz" -> renderQuiz(card, host, spec, messageId)
            "cards", "comparison" -> renderCards(card, host, spec)
            "table" -> renderTable(card, host, spec)
            "dashboard" -> renderDashboard(card, host, spec)
            "tasks" -> renderTasks(card, host, spec, messageId)
            "form" -> renderForm(card, host, spec)
            "actions" -> renderActions(card, host, spec)
            "accordion" -> renderAccordion(card, host, spec)
            "diagram" -> renderDiagram(card, host, spec)
            "gallery" -> renderGallery(card, host, spec)
            "map" -> renderMap(card, host, spec)
            "writing" -> renderWriting(card, host, spec)
            "code" -> renderCode(card, host, spec)
            "weather", "finance", "sports", "shopping", "restaurant" -> renderFacts(card, host, spec, kind)
            "html" -> renderHtmlNotice(card, host, spec)
            else -> renderFallbackJson(card, host, spec)
        }
        container.addView(card)
    }

    /** A widgetId reference resolves through the phone's WidgetStore (MCP-registered widgets). */
    private fun resolvePayload(context: Context, spec: JSONObject): JSONObject? {
        if (!spec.has("widgetId")) return spec
        val stored = try {
            com.openmausbot.android.WidgetStore(context).get(spec.optString("widgetId"))
        } catch (_: Throwable) {
            null
        } ?: return null
        val payload = stored.optJSONObject("widget") ?: stored.optJSONObject("payload") ?: stored
        return payload.optJSONObject("root") ?: payload
    }

    // ---------------------------------------------------------- individual kinds

    private fun renderMarkdown(card: LinearLayout, host: ChatIuiHost, text: String) {
        if (text.isBlank()) return
        val body = LinearLayout(card.context).apply { orientation = LinearLayout.VERTICAL }
        ChatMarkdown.render(body, host.theme, text, host.theme.colors.label, 0)
        card.addView(body)
    }

    private fun renderCalculator(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val sliders = spec.optJSONArray("sliders") ?: JSONArray()
        val values = LinkedHashMap<String, Double>()
        val readoutViews = mutableListOf<Pair<JSONObject, TextView>>()
        val sliderRows = mutableListOf<() -> Unit>()

        fun recompute() {
            for ((readout, view) in readoutViews) {
                val expression = readout.optString("expr")
                val unit = readout.optString("unit")
                val value = IuiExpr.eval(expression, values)
                val label = readout.optString("label")
                val format = readout.opt("format")
                view.text = if (value == null) {
                    host.context.getString(R.string.chat_iui_invalid_expression, label)
                } else {
                    val rendered = if (format is String && format.isNotBlank()) {
                        try {
                            String.format(Locale.US, format, value)
                        } catch (_: Throwable) {
                            IuiExpr.format(value)
                        }
                    } else {
                        IuiExpr.format(value)
                    }
                    if (unit.isBlank()) "$label: $rendered" else "$label: $rendered $unit"
                }
            }
        }

        for (index in 0 until sliders.length()) {
            val slider = sliders.optJSONObject(index) ?: continue
            val id = slider.optString("id").ifBlank { "v$index" }
            val min = slider.optDouble("min", 0.0)
            val maxValue = slider.optDouble("max", 1.0).takeIf { it > min } ?: (min + 1.0)
            val step = slider.optDouble("step", 0.0)
            val initial = slider.optDouble("value", (min + maxValue) / 2).coerceIn(min, maxValue)
            values[id] = initial
            val row = LinearLayout(card.context).apply { orientation = LinearLayout.VERTICAL }
            val header = LinearLayout(card.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val label = host.theme.textView(slider.optString("label").ifBlank { id }, host.theme.colors.sublabel, host.theme.type.footnote)
            header.addView(label, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val readout = host.theme.textView("", host.theme.colors.label, host.theme.type.footnote)
            readout.typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            readout.gravity = Gravity.END
            header.addView(readout)
            row.addView(header)
            val seek = android.widget.SeekBar(card.context)
            seek.max = 1000
            seek.progress = (((initial - min) / (maxValue - min)) * 1000).toInt().coerceIn(0, 1000)
            seek.setOnSeekBarChangeListener(object : android.widget.SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: android.widget.SeekBar?, progress: Int, fromUser: Boolean) {
                    var raw = min + (maxValue - min) * progress / 1000.0
                    if (step > 0) raw = round(raw / step) * step
                    values[id] = raw
                    readout.text = "= " + IuiExpr.format(raw)
                    recompute()
                }

                override fun onStartTrackingTouch(bar: android.widget.SeekBar?) = Unit
                override fun onStopTrackingTouch(bar: android.widget.SeekBar?) = Unit
            })
            row.addView(seek, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            readout.text = "= " + IuiExpr.format(initial)
            card.addView(row)
            sliderRows.add { recompute() }
        }

        val readouts = spec.optJSONArray("readouts") ?: JSONArray()
        for (index in 0 until readouts.length()) {
            val readout = readouts.optJSONObject(index) ?: continue
            val view = host.theme.textView("", host.theme.colors.label, host.theme.type.body).apply {
                setTextSize(15f)
                setPadding(0, host.theme.dp(2), 0, host.theme.dp(2))
            }
            readoutViews.add(readout to view)
            card.addView(view)
        }

        val breakdown = spec.optJSONArray("breakdown") ?: JSONArray()
        if (breakdown.length() > 0) {
            card.addView(hairline(host))
            for (index in 0 until breakdown.length()) {
                val item = breakdown.optJSONObject(index) ?: continue
                val value = IuiExpr.eval(item.optString("expr"), values)
                card.addView(
                    factRow(
                        host,
                        item.optString("label"),
                        if (value == null) host.context.getString(R.string.chat_iui_invalid_expression, item.optString("expr"))
                        else IuiExpr.format(value),
                    ),
                )
            }
        }

        val plot = spec.optJSONObject("plot")
        if (plot != null) card.addView(plotView(host, plot))

        sliderRows.forEach { it() }
        if (sliderRows.isEmpty() && readoutViews.isEmpty() && breakdown.length() == 0) {
            card.addView(caption(host, host.context.getString(R.string.chat_iui_empty_calculator)))
        }
    }

    private fun renderChart(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val labels = mutableListOf<String>()
        spec.optJSONArray("labels")?.let { array ->
            for (index in 0 until array.length()) labels.add(array.optString(index))
        }
        val specType = spec.optString("type")
        val baseSeries = mutableListOf<ChartSeries>()
        spec.optJSONArray("series")?.let { array ->
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: continue
                val data = mutableListOf<Double>()
                val points = mutableListOf<Pair<Double, Double>>()
                item.optJSONArray("data")?.let { values ->
                    for (valueIndex in 0 until values.length()) {
                        val entry = values.opt(valueIndex)
                        if (entry is JSONArray) {
                            val x = entry.optDouble(0, valueIndex.toDouble())
                            val y = entry.optDouble(1, 0.0)
                            points.add(x to y)
                            data.add(y)
                        } else {
                            data.add(values.optDouble(valueIndex, 0.0))
                        }
                    }
                }
                baseSeries.add(
                    ChartSeries(
                        name = item.optString("name").ifBlank {
                            host.context.getString(R.string.chat_iui_series, index + 1)
                        },
                        type = item.optString("type").ifBlank { specType.ifBlank { "bar" } },
                        data = data,
                        points = points,
                        target = item.optString("target").takeIf { it.isNotBlank() },
                    ),
                )
            }
        }
        if (baseSeries.isEmpty()) {
            card.addView(caption(host, host.context.getString(R.string.chat_iui_empty_chart)))
            return
        }

        // Sliders multiply the matching series (web: a slider with no target
        // scales every series; a target scales only its own).
        val sliders = spec.optJSONArray("sliders") ?: JSONArray()
        val sliderValues = LinkedHashMap<String, Double>()
        val hidden = mutableSetOf<Int>()
        val chartHost = FrameLayout(card.context)
        val height = host.theme.dp(180)
        fun scaledSeries(): List<ChartSeries> = baseSeries.map { item ->
            if (item.points.isNotEmpty()) return@map item
            var factor = 1.0
            for (index in 0 until sliders.length()) {
                val slider = sliders.optJSONObject(index) ?: continue
                val target = slider.optString("target").takeIf { it.isNotBlank() }
                val name = slider.optString("id").ifBlank { "v$index" }
                if (target == null || target == (item.target ?: item.name)) {
                    factor *= sliderValues[name] ?: 1.0
                }
            }
            if (factor == 1.0) item else item.copy(data = item.data.map { it * factor })
        }
        fun redrawChart() {
            chartHost.removeAllViews()
            chartHost.addView(
                ChatChartView(host.context, host.theme, labels, scaledSeries(), hidden.toSet()),
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, height),
            )
        }
        val sliderBindings = mutableListOf<(Double) -> Unit>()
        for (index in 0 until sliders.length()) {
            val slider = sliders.optJSONObject(index) ?: continue
            val id = slider.optString("id").ifBlank { "v$index" }
            val target = slider.optString("target").takeIf { it.isNotBlank() }
            val min = slider.optDouble("min", 0.0)
            val maxValue = slider.optDouble("max", 1.0).takeIf { it > min } ?: (min + 1.0)
            val step = slider.optDouble("step", 0.0)
            val initial = slider.optDouble("value", (min + maxValue) / 2).coerceIn(min, maxValue)
            sliderValues[id] = initial
            val row = LinearLayout(card.context).apply { orientation = LinearLayout.VERTICAL }
            val label = host.theme.textView(
                slider.optString("label").ifBlank { id },
                host.theme.colors.sublabel,
                host.theme.type.footnote,
            )
            row.addView(label)
            val seek = android.widget.SeekBar(card.context)
            seek.max = 1000
            seek.progress = (((initial - min) / (maxValue - min)) * 1000).toInt().coerceIn(0, 1000)
            val readout = host.theme.textView("= " + IuiExpr.format(initial), host.theme.colors.label, host.theme.type.footnote)
            row.addView(seek, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            row.addView(readout)
            card.addView(row)
            seek.setOnSeekBarChangeListener(object : android.widget.SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: android.widget.SeekBar?, progress: Int, fromUser: Boolean) {
                    var raw = min + (maxValue - min) * progress / 1000.0
                    if (step > 0) raw = round(raw / step) * step
                    sliderValues[id] = raw
                    readout.text = "= " + IuiExpr.format(raw)
                    for (binding in sliderBindings) binding(raw)
                }

                override fun onStartTrackingTouch(bar: android.widget.SeekBar?) = Unit
                override fun onStopTrackingTouch(bar: android.widget.SeekBar?) = Unit
            })
            sliderBindings.add { redrawChart() }
        }
        redrawChart()
        card.addView(chartHost, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, height))

        // The web's series pills: tap a legend row to hide/show its series.
        val legend = LinearLayout(card.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, host.theme.dp(4), 0, 0)
        }
        for ((colorIndex, item) in baseSeries.withIndex()) {
            val dot = View(card.context).apply {
                background = host.theme.circle(ChatChartView.palette(host.theme, colorIndex))
            }
            val label = host.theme.textView(item.name, host.theme.colors.faint, host.theme.type.caption)
            val group = LinearLayout(card.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(host.theme.dp(6), host.theme.dp(2), host.theme.dp(6), host.theme.dp(2))
                isClickable = true
                contentDescription = host.context.getString(R.string.chat_iui_chart_toggle, item.name)
                setOnClickListener {
                    if (!hidden.add(colorIndex)) hidden.remove(colorIndex)
                    label.alpha = if (colorIndex in hidden) 0.4f else 1f
                    redrawChart()
                }
            }
            group.addView(dot, LinearLayout.LayoutParams(host.theme.dp(8), host.theme.dp(8)).apply {
                marginEnd = host.theme.dp(4)
            })
            group.addView(label)
            legend.addView(group)
        }
        card.addView(legend)
    }

    private fun renderHtmlNotice(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val title = spec.optString("title").ifBlank { host.context.getString(R.string.chat_iui_html_title) }
        val html = spec.optString("html").ifBlank { spec.optString("content") }
        if (html.isBlank()) {
            card.addView(caption(host, host.context.getString(R.string.chat_iui_html_empty)))
            return
        }
        val summary = spec.optString("summary").ifBlank {
            com.openmausbot.android.IuiHtmlSandbox.plainText(html)
        }
        if (summary.isNotBlank()) card.addView(caption(host, summary))
        val actions = LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, host.theme.dp(8), 0, 0)
        }
        fun action(label: String, onClick: () -> Unit) {
            val view = host.theme.textView(label, host.theme.colors.accentText, host.theme.type.footnote)
            view.isClickable = true
            view.contentDescription = label
            view.setPadding(0, host.theme.dp(4), host.theme.dp(16), host.theme.dp(4))
            view.setOnClickListener { onClick() }
            actions.addView(view)
        }
        action(host.context.getString(R.string.chat_iui_html_open)) {
            host.onOpenHtml?.invoke(title, html, false)
        }
        action(host.context.getString(R.string.chat_iui_html_split)) {
            host.onOpenHtml?.invoke(title, html, true)
        }
        action(host.context.getString(R.string.chat_iui_copy_html)) { host.onCopy(html) }
        card.addView(actions)
    }

    private fun renderQuiz(card: LinearLayout, host: ChatIuiHost, spec: JSONObject, messageId: String) {
        val questions = spec.optJSONArray("questions") ?: return
        val store = try {
            com.openmausbot.android.WidgetStore(host.context)
        } catch (_: Throwable) {
            null
        }
        val stateKey = "quiz-" + messageId
        val state = store?.getState(stateKey) ?: JSONObject()
        var correct = 0
        var answered = 0
        val total = questions.length()
        val scoreView = host.theme.textView("", host.theme.colors.faint, host.theme.type.caption)
        fun refreshScore() {
            scoreView.text = host.context.getString(R.string.chat_iui_quiz_score, correct, answered, total)
        }
        for (index in 0 until questions.length()) {
            val question = questions.optJSONObject(index) ?: continue
            val block = LinearLayout(card.context).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(0, host.theme.dp(6), 0, 0)
            }
            val prompt = host.theme.textView(
                host.context.getString(R.string.chat_iui_quiz_question, question.optString("q")),
                host.theme.colors.label,
                host.theme.type.body,
            )
            prompt.setTextSize(14.5f)
            block.addView(prompt)
            val options = question.optJSONArray("options") ?: JSONArray()
            val buttons = mutableListOf<TextView>()
            val explanation = host.theme.textView(question.optString("explanation"), host.theme.colors.sublabel, host.theme.type.footnote).apply {
                visibility = View.GONE
                setPadding(0, host.theme.dp(4), 0, 0)
            }
            val saved = state.optInt("q$index", -1)
            fun choose(optionIndex: Int) {
                if (state.has("q$index")) return
                val option = options.optJSONObject(optionIndex) ?: return
                val isCorrect = option.optBoolean("correct", false)
                state.put("q$index", optionIndex)
                if (isCorrect) correct += 1
                answered += 1
                store?.saveState(stateKey, state)
                for ((buttonIndex, button) in buttons.withIndex()) {
                    val target = options.optJSONObject(buttonIndex) ?: continue
                    val targetCorrect = target.optBoolean("correct", false)
                    button.background = host.theme.pill(
                        when {
                            targetCorrect -> host.theme.theme.withAlpha(host.theme.colors.success, 0.22f)
                            buttonIndex == optionIndex -> host.theme.theme.withAlpha(host.theme.colors.danger, 0.20f)
                            else -> host.theme.colors.surfaceInset
                        },
                    )
                    button.isClickable = false
                }
                if (explanation.text.isNotBlank()) explanation.visibility = View.VISIBLE
                refreshScore()
                if (saved < 0 && isCorrect.not()) {
                    // A wrong pick offers the bot's explanation; the person chooses.
                }
            }
            for (optionIndex in 0 until options.length()) {
                val option = options.optJSONObject(optionIndex) ?: continue
                val button = host.theme.textView(
                    option.optString("text").ifBlank { option.optString("label") },
                    host.theme.colors.label,
                    host.theme.type.footnote,
                ).apply {
                    background = host.theme.pill(host.theme.colors.surfaceInset)
                    setPadding(host.theme.dp(12), host.theme.dp(8), host.theme.dp(12), host.theme.dp(8))
                    isClickable = true
                    setOnClickListener { choose(optionIndex) }
                }
                buttons.add(button)
                block.addView(button, LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = host.theme.dp(4) })
            }
            if (saved >= 0) {
                val option = options.optJSONObject(saved)
                val target = options.optJSONObject(saved)
                for ((buttonIndex, button) in buttons.withIndex()) {
                    val current = options.optJSONObject(buttonIndex) ?: continue
                    val targetCorrect = current.optBoolean("correct", false)
                    button.background = host.theme.pill(
                        when {
                            targetCorrect -> host.theme.theme.withAlpha(host.theme.colors.success, 0.22f)
                            buttonIndex == saved -> host.theme.theme.withAlpha(host.theme.colors.danger, 0.20f)
                            else -> host.theme.colors.surfaceInset
                        },
                    )
                    button.isClickable = false
                }
                if (option?.optBoolean("correct", false) == true) correct += 1
                answered += 1
                if (target != null && question.optString("explanation").isNotBlank()) explanation.visibility = View.VISIBLE
            }
            val hint = question.optString("hint").takeIf { it.isNotBlank() }
            if (hint != null) block.addView(host.theme.textView(host.context.getString(R.string.chat_iui_quiz_hint, hint), host.theme.colors.faint, host.theme.type.caption))
            block.addView(explanation)
            val explain = host.theme.textView(host.context.getString(R.string.chat_iui_quiz_explain), host.theme.colors.accentText, host.theme.type.caption)
            explain.setPadding(0, host.theme.dp(4), 0, 0)
            explain.isClickable = true
            explain.setOnClickListener {
                host.onSend(host.context.getString(R.string.chat_iui_quiz_explain_prompt, question.optString("q")))
            }
            block.addView(explain)
            card.addView(block)
        }
        card.addView(scoreView)
        refreshScore()
    }

    private fun renderCards(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val filters = spec.optJSONArray("filters")
        if (filters != null && filters.length() > 0) {
            val chips = LinearLayout(card.context).apply { orientation = LinearLayout.HORIZONTAL }
            for (index in 0 until filters.length()) {
                val label = filters.optString(index).takeIf { it.isNotBlank() } ?: continue
                chips.addView(host.theme.textView(label, host.theme.colors.sublabel, host.theme.type.caption).apply {
                    background = host.theme.pill(host.theme.colors.surfaceInset)
                    setPadding(host.theme.dp(10), host.theme.dp(5), host.theme.dp(10), host.theme.dp(5))
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginEnd = host.theme.dp(6)
                })
            }
            card.addView(chips)
        }
        val cards = spec.optJSONArray("cards") ?: return
        for (index in 0 until cards.length()) {
            val item = cards.optJSONObject(index) ?: continue
            val tile = LinearLayout(card.context).apply {
                orientation = LinearLayout.VERTICAL
                background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
                setPadding(host.theme.dp(12), host.theme.dp(10), host.theme.dp(12), host.theme.dp(10))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = host.theme.dp(6) }
            }
            val header = LinearLayout(card.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val title = host.theme.textView(item.optString("title"), host.theme.colors.label, host.theme.type.body)
            title.typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            header.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val badge = item.optString("badge").takeIf { it.isNotBlank() }
            if (badge != null) {
                header.addView(host.theme.textView(badge, host.theme.colors.accentText, host.theme.type.caption).apply {
                    background = host.theme.pill(host.theme.theme.withAlpha(host.theme.colors.accent, 0.18f))
                    setPadding(host.theme.dp(8), host.theme.dp(3), host.theme.dp(8), host.theme.dp(3))
                })
            }
            tile.addView(header)
            val subtitle = item.optString("subtitle").takeIf { it.isNotBlank() }
            if (subtitle != null) tile.addView(caption(host, subtitle))
            item.optJSONArray("fields")?.let { fields ->
                for (fieldIndex in 0 until fields.length()) {
                    val field = fields.optJSONObject(fieldIndex) ?: continue
                    tile.addView(factRow(host, field.optString("label"), field.optString("value")))
                }
            }
            val prompt = item.optString("actionPrompt").takeIf { it.isNotBlank() }
            if (prompt != null) {
                tile.isClickable = true
                tile.background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
                tile.setOnClickListener { host.onSend(prompt) }
                tile.addView(host.theme.textView(host.context.getString(R.string.chat_iui_card_open), host.theme.colors.accentText, host.theme.type.caption))
            }
            card.addView(tile)
        }
    }

    private fun renderTable(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val columns = mutableListOf<String>()
        spec.optJSONArray("columns")?.let { array ->
            for (index in 0 until array.length()) columns.add(array.optString(index))
        }
        val rows = spec.optJSONArray("rows") ?: return
        if (columns.isNotEmpty()) {
            card.addView(tableRow(host, columns, header = true))
        }
        for (index in 0 until rows.length()) {
            val row = rows.optJSONArray(index) ?: continue
            val cells = mutableListOf<String>()
            for (cellIndex in 0 until row.length()) {
                val cell = row.opt(cellIndex)
                cells.add(
                    when (cell) {
                        null, JSONObject.NULL -> ""
                        is Boolean -> if (cell) "\u2713" else "\u2014"
                        else -> cell.toString()
                    },
                )
            }
            card.addView(tableRow(host, cells, header = false))
        }
    }

    private fun renderDashboard(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val metrics = spec.optJSONArray("metrics") ?: return
        var row: LinearLayout? = null
        for (index in 0 until metrics.length()) {
            val metric = metrics.optJSONObject(index) ?: continue
            if (index % 2 == 0) {
                row = LinearLayout(card.context).apply {
                    orientation = LinearLayout.HORIZONTAL
                }
                card.addView(row)
            }
            val tile = LinearLayout(card.context).apply {
                orientation = LinearLayout.VERTICAL
                background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
                setPadding(host.theme.dp(10), host.theme.dp(8), host.theme.dp(10), host.theme.dp(8))
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                    marginStart = if (index % 2 == 1) host.theme.dp(6) else 0
                    topMargin = host.theme.dp(6)
                    marginEnd = if (index % 2 == 0) host.theme.dp(6) else 0
                }
            }
            tile.addView(host.theme.textView(metric.optString("label"), host.theme.colors.faint, host.theme.type.caption))
            val value = host.theme.textView(metric.optString("value"), host.theme.colors.label, host.theme.type.titleSmall).apply {
                setTextSize(20f)
            }
            tile.addView(value)
            val delta = metric.optString("delta").takeIf { it.isNotBlank() }
            if (delta != null) {
                val tone = metric.optString("tone")
                tile.addView(
                    host.theme.textView(delta, when (tone) {
                        "up" -> host.theme.colors.success
                        "down" -> host.theme.colors.danger
                        else -> host.theme.colors.faint
                    }, host.theme.type.caption),
                )
            }
            row?.addView(tile)
        }
        val note = spec.optString("note").takeIf { it.isNotBlank() }
        if (note != null) card.addView(caption(host, note))
    }

    private fun renderTasks(card: LinearLayout, host: ChatIuiHost, spec: JSONObject, messageId: String) {
        val items = spec.optJSONArray("items") ?: return
        val store = try {
            com.openmausbot.android.WidgetStore(host.context)
        } catch (_: Throwable) {
            null
        }
        val stateKey = "tasks-" + messageId
        val state = store?.getState(stateKey) ?: JSONObject()
        val progress = ProgressBar(card.context, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = items.length().coerceAtLeast(1)
        }
        val done = host.theme.textView("", host.theme.colors.faint, host.theme.type.caption)
        fun refresh() {
            var count = 0
            for (index in 0 until items.length()) if (state.optBoolean("d$index", items.optJSONObject(index)?.optBoolean("done") == true)) count += 1
            progress.progress = count
            done.text = host.context.getString(R.string.chat_iui_tasks_done, count, items.length())
        }
        for (index in 0 until items.length()) {
            val item = items.optJSONObject(index) ?: continue
            val checked = state.optBoolean("d$index", item.optBoolean("done", false))
            val row = LinearLayout(card.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, host.theme.dp(5), 0, host.theme.dp(5))
                isClickable = true
            }
            val tick = host.theme.textView(
                if (checked) "\u2713" else "\u25cb",
                if (checked) host.theme.colors.success else host.theme.colors.faint,
                host.theme.type.body,
            )
            row.addView(tick, LinearLayout.LayoutParams(host.theme.dp(24), ViewGroup.LayoutParams.WRAP_CONTENT))
            val label = host.theme.textView(item.optString("label"), host.theme.colors.label, host.theme.type.body)
            row.addView(label, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            row.setOnClickListener {
                val next = !state.optBoolean("d$index", item.optBoolean("done", false))
                state.put("d$index", next)
                store?.saveState(stateKey, state)
                tick.text = if (next) "\u2713" else "\u25cb"
                tick.setTextColor(if (next) host.theme.colors.success else host.theme.colors.faint)
                refresh()
            }
            card.addView(row)
        }
        card.addView(progress, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, host.theme.dp(6)))
        card.addView(done)
        refresh()
    }

    private fun renderForm(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val fields = spec.optJSONArray("fields") ?: return
        val values = JSONObject()
        for (index in 0 until fields.length()) {
            val field = fields.optJSONObject(index) ?: continue
            val id = field.optString("id").ifBlank { "f$index" }
            val label = field.optString("label").ifBlank { id }
            val type = field.optString("type").ifBlank { "text" }
            values.put(id, field.optString("value"))
            if (type == "select") {
                val options = mutableListOf<String>()
                field.optJSONArray("options")?.let { array ->
                    for (optionIndex in 0 until array.length()) {
                        val entry = array.opt(optionIndex)
                        options.add(if (entry is JSONObject) entry.optString("label").ifBlank { entry.optString("value") } else entry.toString())
                    }
                }
                val block = LinearLayout(card.context).apply { orientation = LinearLayout.VERTICAL }
                block.addView(host.theme.textView(label, host.theme.colors.faint, host.theme.type.caption))
                val chips = LinearLayout(card.context).apply { orientation = LinearLayout.HORIZONTAL }
                var selected = field.optString("value").ifBlank { options.firstOrNull().orEmpty() }
                values.put(id, selected)
                for (option in options) {
                    val chip = host.theme.textView(option, host.theme.colors.label, host.theme.type.caption).apply {
                        background = host.theme.pill(if (option == selected) host.theme.theme.withAlpha(host.theme.colors.accent, 0.22f) else host.theme.colors.surfaceInset)
                        setPadding(host.theme.dp(10), host.theme.dp(6), host.theme.dp(10), host.theme.dp(6))
                        setOnClickListener {
                            selected = option
                            values.put(id, option)
                            chips.children().forEachIndexed { chipIndex, child ->
                                child.background = host.theme.pill(
                                    if (options.getOrNull(chipIndex) == option) host.theme.theme.withAlpha(host.theme.colors.accent, 0.22f)
                                    else host.theme.colors.surfaceInset,
                                )
                            }
                        }
                    }
                    chips.addView(chip, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                        marginEnd = host.theme.dp(6)
                    })
                }
                block.addView(chips)
                card.addView(block)
            } else {
                val block = LinearLayout(card.context).apply { orientation = LinearLayout.VERTICAL }
                block.addView(host.theme.textView(label, host.theme.colors.faint, host.theme.type.caption))
                val input = EditText(card.context).apply {
                    hint = field.optString("placeholder")
                    setText(field.optString("value"))
                    setTextColor(host.theme.colors.label)
                    setHintTextColor(host.theme.colors.faint)
                    background = host.theme.pill(host.theme.colors.surfaceInset)
                    setPadding(host.theme.dp(12), host.theme.dp(8), host.theme.dp(12), host.theme.dp(8))
                    setSingleLine(type != "textarea")
                    inputType = if (type == "number") InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
                    else InputType.TYPE_CLASS_TEXT
                    addTextChangedListener(object : android.text.TextWatcher {
                        override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                        override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                            values.put(id, s?.toString().orEmpty())
                        }
                        override fun afterTextChanged(s: android.text.Editable?) = Unit
                    })
                }
                block.addView(input)
                card.addView(block)
            }
        }
        val useLabel = spec.optString("useLabel").takeIf { it.isNotBlank() }
            ?: spec.optString("outputLabel").takeIf { it.isNotBlank() }
            ?: host.context.getString(R.string.chat_iui_form_send)
        val submit = host.theme.textView(useLabel, host.theme.colors.accentInk, host.theme.type.footnote).apply {
            background = host.theme.pill(host.theme.colors.accent)
            setPadding(host.theme.dp(14), host.theme.dp(8), host.theme.dp(14), host.theme.dp(8))
            gravity = Gravity.CENTER
            isClickable = true
            setOnClickListener { host.onSend(values.toString()) }
        }
        card.addView(submit, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = host.theme.dp(8)
        })
    }

    private fun renderActions(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val actions = spec.optJSONArray("actions") ?: return
        val row = LinearLayout(card.context).apply {
            orientation = LinearLayout.VERTICAL
        }
        for (index in 0 until actions.length()) {
            val action = actions.optJSONObject(index) ?: continue
            val label = action.optString("label").ifBlank { action.optString("prompt") }
            val prompt = action.optString("prompt").ifBlank { label }
            if (label.isBlank()) continue
            val button = host.theme.textView(label, host.theme.colors.accentText, host.theme.type.footnote).apply {
                background = host.theme.pill(host.theme.theme.withAlpha(host.theme.colors.accent, 0.14f))
                setPadding(host.theme.dp(14), host.theme.dp(8), host.theme.dp(14), host.theme.dp(8))
                setOnClickListener { host.onSend(prompt) }
            }
            row.addView(button, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                topMargin = host.theme.dp(4)
            })
        }
        card.addView(row)
    }

    private fun renderAccordion(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val sections = spec.optJSONArray("sections") ?: return
        for (index in 0 until sections.length()) {
            val section = sections.optJSONObject(index) ?: continue
            val block = LinearLayout(card.context).apply { orientation = LinearLayout.VERTICAL }
            val header = LinearLayout(card.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, host.theme.dp(8), 0, host.theme.dp(8))
            }
            val title = host.theme.textView(section.optString("title"), host.theme.colors.label, host.theme.type.body)
            header.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val chevron = ImageView(card.context).apply {
                setImageResource(R.drawable.ic_chevron_right)
                imageTintList = android.content.res.ColorStateList.valueOf(host.theme.colors.faint)
            }
            header.addView(chevron, LinearLayout.LayoutParams(host.theme.dp(18), host.theme.dp(18)))
            val body = host.theme.textView(section.optString("body"), host.theme.colors.sublabel, host.theme.type.footnote).apply {
                visibility = View.GONE
                setPadding(0, host.theme.dp(2), 0, host.theme.dp(8))
            }
            block.addView(header)
            block.addView(body)
            header.isClickable = true
            header.setOnClickListener {
                val open = body.visibility != View.VISIBLE
                body.visibility = if (open) View.VISIBLE else View.GONE
                chevron.rotation = if (open) 90f else 0f
            }
            card.addView(block)
            card.addView(hairline(host))
        }
    }

    private fun renderDiagram(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val nodes = spec.optJSONArray("nodes") ?: return
        for (index in 0 until nodes.length()) {
            val node = nodes.optJSONObject(index) ?: continue
            val block = LinearLayout(card.context).apply {
                orientation = LinearLayout.VERTICAL
                background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
                setPadding(host.theme.dp(12), host.theme.dp(8), host.theme.dp(12), host.theme.dp(8))
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = host.theme.dp(6) }
            }
            val title = host.theme.textView(node.optString("label"), host.theme.colors.label, host.theme.type.body)
            title.typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            block.addView(title)
            val detail = node.optString("detail").takeIf { it.isNotBlank() }
            if (detail != null) block.addView(caption(host, detail))
            card.addView(block)
        }
        val edges = spec.optJSONArray("edges") ?: return
        if (edges.length() > 0) {
            val lines = host.theme.textView("", host.theme.colors.faint, host.theme.type.caption).apply {
                val text = StringBuilder()
                for (index in 0 until edges.length()) {
                    val edge = edges.optJSONObject(index) ?: continue
                    if (text.isNotEmpty()) text.append("  \u00b7  ")
                    text.append(edge.optString("from")).append(" \u2192 ").append(edge.optString("to"))
                    val label = edge.optString("label")
                    if (label.isNotBlank()) text.append(" (").append(label).append(')')
                }
                setText(text.toString())
                setPadding(0, host.theme.dp(6), 0, 0)
            }
            card.addView(lines)
        }
    }

    private fun renderGallery(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val items = spec.optJSONArray("items") ?: return
        for (index in 0 until items.length()) {
            val item = items.optJSONObject(index) ?: continue
            val row = LinearLayout(card.context).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(0, host.theme.dp(6), 0, host.theme.dp(6))
            }
            val header = LinearLayout(card.context).apply { orientation = LinearLayout.HORIZONTAL }
            val title = host.theme.textView(item.optString("title"), host.theme.colors.label, host.theme.type.body)
            header.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            val tag = item.optString("tag").takeIf { it.isNotBlank() }
            if (tag != null) header.addView(host.theme.textView(tag, host.theme.colors.accentText, host.theme.type.caption))
            row.addView(header)
            val subtitle = item.optString("subtitle").takeIf { it.isNotBlank() }
            if (subtitle != null) row.addView(caption(host, subtitle))
            card.addView(row)
        }
    }

    private fun renderMap(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val markers = spec.optJSONArray("markers") ?: return
        card.addView(
            caption(host, host.context.getString(R.string.chat_iui_map_note)),
        )
        for (index in 0 until markers.length()) {
            val marker = markers.optJSONObject(index) ?: continue
            card.addView(factRow(host, marker.optString("label"), marker.optString("detail")))
        }
    }

    private fun renderWriting(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val body = spec.optString("body").ifBlank { spec.optString("text") }
        if (body.isNotBlank()) renderMarkdown(card, host, body)
        val copy = host.theme.textView(host.context.getString(R.string.chat_iui_copy), host.theme.colors.accentText, host.theme.type.caption)
        copy.setPadding(0, host.theme.dp(4), 0, 0)
        copy.isClickable = true
        copy.setOnClickListener { host.onCopy(body) }
        card.addView(copy)
    }

    private fun renderCode(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val code = spec.optString("code")
        if (code.isBlank()) return
        val block = host.theme.textView(code, host.theme.colors.label, host.theme.type.mono(12.5f)).apply {
            typeface = host.theme.monoTypeface()
            background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
            setPadding(host.theme.dp(10), host.theme.dp(8), host.theme.dp(10), host.theme.dp(10))
            setTextIsSelectable(true)
        }
        card.addView(block)
        val lang = spec.optString("lang").takeIf { it.isNotBlank() }
        if (lang != null) card.addView(caption(host, lang))
    }

    /** Weather/finance/sports/shopping/restaurant: labelled value rows. */
    private fun renderFacts(card: LinearLayout, host: ChatIuiHost, spec: JSONObject, kind: String) {
        val scalarKeys = listOf("location", "temp", "condition", "total", "totalLabel", "change", "currency")
        for (key in scalarKeys) {
            val value = spec.optString(key).takeIf { it.isNotBlank() } ?: continue
            card.addView(factRow(host, key.replaceFirstChar { it.uppercase() }, value))
        }
        for (arrayKey in listOf("items", "matches", "products", "restaurants")) {
            val array = spec.optJSONArray(arrayKey) ?: continue
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: continue
                val title = item.optString("label").ifBlank {
                    item.optString("name").ifBlank {
                        listOf(item.optString("home"), item.optString("away")).filter { it.isNotBlank() }.joinToString(" vs ")
                    }
                }
                val subtitle = item.optString("sub").ifBlank {
                    item.optString("cuisine").ifBlank { item.optString("status").ifBlank { item.optString("cta") } }
                }
                val value = item.optString("value").ifBlank {
                    item.optString("price").ifBlank {
                        item.optString("rating").ifBlank {
                            listOf(item.optString("homeScore"), item.optString("awayScore")).filter { it.isNotBlank() }.joinToString(" - ")
                        }
                    }
                }
                card.addView(factRow(host, listOf(title, subtitle).filter { it.isNotBlank() }.joinToString(" \u00b7 "), value))
            }
        }
        if (card.childCount <= 1) card.addView(caption(host, host.context.getString(R.string.chat_iui_card_generic, kind)))
    }

    private fun renderFallbackJson(card: LinearLayout, host: ChatIuiHost, spec: JSONObject) {
        val text = spec.optString("text").ifBlank { spec.optString("fallback_text") }
        if (text.isNotBlank()) {
            renderMarkdown(card, host, text)
            return
        }
        val pretty = try {
            spec.toString(2)
        } catch (_: Throwable) {
            spec.toString()
        }
        val toggle = host.theme.textView(
            host.context.getString(R.string.chat_iui_unknown_kind, spec.optString("kind").ifBlank { "?" }),
            host.theme.colors.faint,
            host.theme.type.caption,
        )
        val detail = host.theme.textView(pretty, host.theme.colors.sublabel, host.theme.type.mono(11.5f)).apply {
            visibility = if (pretty.length < 600) View.VISIBLE else View.GONE
            setTextIsSelectable(true)
            background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
            setPadding(host.theme.dp(10), host.theme.dp(8), host.theme.dp(10), host.theme.dp(8))
        }
        toggle.isClickable = true
        toggle.setOnClickListener {
            detail.visibility = if (detail.visibility == View.VISIBLE) View.GONE else View.VISIBLE
        }
        card.addView(toggle)
        card.addView(detail)
    }

    // -------------------------------------------------------------- server tree

    fun renderWidgetTree(container: LinearLayout, host: ChatIuiHost, widget: ChatWidget) {
        val root = widget.root ?: return
        val notice = LinearLayout(container.context).apply {
            orientation = LinearLayout.VERTICAL
            background = host.theme.card()
            setPadding(host.theme.dp(14), host.theme.dp(12), host.theme.dp(14), host.theme.dp(12))
        }
        val card = LinearLayout(container.context).apply { orientation = LinearLayout.VERTICAL }
        notice.addView(card)
        // Each rendered scope keeps its own field values; the server validates
        // that the pressed action's scope only receives its own fields.
        val scopeValues = linkedMapOf<String, MutableMap<String, Any>>()
        fun valuesFor(scopeId: String): JSONObject {
            val out = JSONObject()
            scopeValues[scopeId]?.forEach { (key, value) -> out.put(key, value) }
            return out
        }
        fun valuesSink(scopeId: String): (String, Any) -> Unit = { name, value ->
            scopeValues.getOrPut(scopeId) { linkedMapOf() }[name] = value
        }
        val settled = widget.settledText
        val rootScope = root.optString("id").ifBlank { "root" }
        val press: (String) -> Unit = { ref ->
            if (settled == null) host.onPressWidget?.invoke(ref, valuesFor(scopeOf(root, ref)))
        }
        buildWidgetNode(
            card, host, root,
            scopeId = rootScope,
            valuesSink = { name, value -> valuesSink(rootScope)(name, value) },
            onPress = press,
            settled = settled,
        )
        // A ListView root carries confirm/cancel at the root too.
        if (settled == null && root.optString("type") != "Card") {
            widgetButton(card, host, root.optJSONObject("confirm"), "confirm", press)
            widgetButton(card, host, root.optJSONObject("cancel"), "cancel", press)
        }
        if (settled != null) {
            val line = host.theme.textView(
                host.context.getString(R.string.chat_iui_widget_settled, settled),
                host.theme.colors.success,
                host.theme.type.caption,
            )
            line.setPadding(0, host.theme.dp(8), 0, 0)
            notice.addView(line)
        } else if (widget.rev > 0) {
            val hint = host.theme.textView(
                host.context.getString(R.string.chat_iui_widget_live),
                host.theme.colors.faint,
                host.theme.type.caption,
            )
            hint.setPadding(0, host.theme.dp(8), 0, 0)
            notice.addView(hint)
        }
        container.addView(notice)
    }

    /** The server scopes actions to their nearest Form (or the root). */
    private fun scopeOf(root: JSONObject, ref: String): String {
        var found: String? = null
        fun walk(node: JSONObject, scope: String) {
            if (found != null) return
            val id = node.optString("id")
            if (id.isNotEmpty() && id == ref) {
                found = scope
                return
            }
            val next = if (node.optString("type") == "Form" && node.optString("id").isNotBlank()) node.optString("id") else scope
            node.optJSONArray("children")?.let { children ->
                for (index in 0 until children.length()) {
                    children.optJSONObject(index)?.let { walk(it, next) }
                }
            }
            node.optJSONObject("confirm")?.let { confirm ->
                val action = confirm.optJSONObject("action")
                if (action != null) Unit
                if (ref == "confirm" || ref == "cancel") found = scope
            }
        }
        walk(root, root.optString("id").ifBlank { "root" })
        // Card-level confirm/cancel use the root scope.
        if (ref == "confirm" || ref == "cancel") return root.optString("id").ifBlank { "root" }
        return found ?: root.optString("id").ifBlank { "root" }
    }

    private fun buildWidgetNode(
        parent: LinearLayout,
        host: ChatIuiHost,
        node: JSONObject,
        scopeId: String,
        valuesSink: (String, Any) -> Unit,
        onPress: (String) -> Unit,
        settled: String?,
    ) {
        val type = node.optString("type")
        when (type) {
            "Card" -> {
                val cardId = node.optString("id").ifBlank { scopeId }
                val box = LinearLayout(host.context).apply { orientation = LinearLayout.VERTICAL }
                val title = node.optString("title").takeIf { it.isNotBlank() }
                if (title != null) box.addView(heading(host, title))
                val caption = node.optString("caption").takeIf { it.isNotBlank() }
                if (caption != null) box.addView(caption(host, caption))
                node.optJSONArray("children")?.let { children ->
                    for (index in 0 until children.length()) {
                        children.optJSONObject(index)?.let {
                            buildWidgetNode(box, host, it, cardId, { name, value -> valuesSink(name, value) }, onPress, settled)
                        }
                    }
                }
                if (settled == null) {
                    widgetButton(box, host, node.optJSONObject("confirm"), "confirm", onPress)
                    widgetButton(box, host, node.optJSONObject("cancel"), "cancel", onPress)
                }
                parent.addView(box)
            }
            "ListView" -> {
                val listId = node.optString("id").ifBlank { scopeId }
                val title = node.optString("title").takeIf { it.isNotBlank() }
                if (title != null) parent.addView(heading(host, title))
                node.optJSONArray("children")?.let { children ->
                    for (index in 0 until children.length()) {
                        val item = children.optJSONObject(index) ?: continue
                        val row = LinearLayout(host.context).apply {
                            orientation = LinearLayout.HORIZONTAL
                            gravity = Gravity.CENTER_VERTICAL
                            background = host.theme.card(host.theme.colors.surfaceInset, OmbRadius.TILE)
                            setPadding(host.theme.dp(10), host.theme.dp(8), host.theme.dp(10), host.theme.dp(8))
                            layoutParams = LinearLayout.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.WRAP_CONTENT,
                            ).apply { topMargin = host.theme.dp(4) }
                        }
                        val texts = LinearLayout(host.context).apply { orientation = LinearLayout.VERTICAL }
                        item.optJSONArray("children")?.let { itemChildren ->
                            for (childIndex in 0 until itemChildren.length()) {
                                val child = itemChildren.optJSONObject(childIndex) ?: continue
                                if (child.optString("type") in setOf("Text", "Title", "Caption", "Markdown", "Label")) {
                                    texts.addView(widgetText(host, child))
                                }
                            }
                        }
                        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                        if (settled == null && item.optString("id").isNotBlank()) {
                            val selectable = item.optString("value").isNotBlank()
                            val listName = node.optString("name")
                            if (selectable && listName.isNotBlank()) {
                                row.isClickable = true
                                row.setOnClickListener {
                                    valuesSink(listName, item.optString("value"))
                                    onPress(item.optString("id"))
                                }
                            }
                        }
                        parent.addView(row)
                    }
                }
                if (settled == null) widgetButton(parent, host, node.optJSONObject("confirm"), "confirm", onPress)
            }
            "Row" -> {
                val row = LinearLayout(host.context).apply { orientation = LinearLayout.HORIZONTAL }
                node.optJSONArray("children")?.let { children ->
                    for (index in 0 until children.length()) {
                        val child = children.optJSONObject(index) ?: continue
                        val cell = LinearLayout(host.context).apply { orientation = LinearLayout.VERTICAL }
                        buildWidgetNode(cell, host, child, scopeId, valuesSink, onPress, settled)
                        row.addView(cell, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                    }
                }
                parent.addView(row)
            }
            "Col", "Box", "Form" -> {
                val nextScope = if (type == "Form" && node.optString("id").isNotBlank()) node.optString("id") else scopeId
                val sink: (String, Any) -> Unit = { name, value -> valuesSink(name, value) }
                node.optJSONArray("children")?.let { children ->
                    for (index in 0 until children.length()) {
                        children.optJSONObject(index)?.let {
                            buildWidgetNode(parent, host, it, nextScope, sink, onPress, settled)
                        }
                    }
                }
                if (type == "Form") {
                    val submit = node.optJSONObject("onSubmitAction")
                    if (settled == null && submit != null) {
                        val button = host.theme.textView(host.context.getString(R.string.chat_iui_form_send), host.theme.colors.accentInk, host.theme.type.footnote).apply {
                            background = host.theme.pill(host.theme.colors.accent)
                            setPadding(host.theme.dp(14), host.theme.dp(8), host.theme.dp(14), host.theme.dp(8))
                            gravity = Gravity.CENTER
                            setOnClickListener { onPress(nextScope) }
                        }
                        parent.addView(button, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                            topMargin = host.theme.dp(6)
                        })
                    }
                }
            }
            "Spacer" -> parent.addView(View(host.context), LinearLayout.LayoutParams(1, host.theme.dp(8)))
            "Divider" -> parent.addView(hairline(host))
            "Text", "Title", "Caption", "Markdown", "Label" -> parent.addView(widgetText(host, node))
            "Badge" -> {
                val label = node.optString("label")
                if (label.isNotBlank()) {
                    parent.addView(host.theme.textView(label, host.theme.colors.accentText, host.theme.type.caption).apply {
                        background = host.theme.pill(host.theme.theme.withAlpha(host.theme.colors.accent, 0.16f))
                        setPadding(host.theme.dp(8), host.theme.dp(3), host.theme.dp(8), host.theme.dp(3))
                    })
                }
            }
            "Progress" -> {
                val progress = ProgressBar(host.context, null, android.R.attr.progressBarStyleHorizontal).apply {
                    max = 100
                    this.progress = (node.optDouble("value", 0.0) * 100).toInt().coerceIn(0, 100)
                }
                parent.addView(progress, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, host.theme.dp(6)).apply {
                    topMargin = host.theme.dp(4)
                    bottomMargin = host.theme.dp(4)
                })
            }
            "Chart" -> {
                val series = mutableListOf<ChartSeries>()
                node.optJSONArray("series")?.let { array ->
                    for (index in 0 until array.length()) {
                        val item = array.optJSONObject(index) ?: continue
                        val data = mutableListOf<Double>()
                        item.optJSONArray("data")?.let { values ->
                            for (valueIndex in 0 until values.length()) data.add(values.optDouble(valueIndex, 0.0))
                        }
                        series.add(
                            ChartSeries(
                                item.optString("dataKey").ifBlank {
                                    host.context.getString(R.string.chat_iui_series, index + 1)
                                },
                                item.optString("type").ifBlank { "bar" },
                                data,
                            ),
                        )
                    }
                }
                if (series.isNotEmpty()) {
                    parent.addView(ChatChartView(host.context, host.theme, emptyList(), series), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, host.theme.dp(160)))
                }
            }
            "Button" -> {
                if (settled != null) return
                val action = node.optJSONObject("onClickAction")
                val label = node.optString("label").ifBlank { node.optString("title") }
                if (label.isBlank() || node.optString("id").isBlank()) return
                val client = action?.optString("type") == "open_url"
                val button = host.theme.textView(label, host.theme.colors.accentText, host.theme.type.footnote).apply {
                    background = host.theme.pill(host.theme.theme.withAlpha(host.theme.colors.accent, 0.14f))
                    setPadding(host.theme.dp(14), host.theme.dp(8), host.theme.dp(14), host.theme.dp(8))
                    gravity = Gravity.CENTER
                    setOnClickListener {
                        if (client) {
                            val url = action?.optJSONObject("payload")?.optString("url")
                            if (!url.isNullOrBlank()) openUrl(host.context, url)
                        } else {
                            onPress(node.optString("id"))
                        }
                    }
                }
                parent.addView(button, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    topMargin = host.theme.dp(4)
                })
            }
            "Input", "Textarea", "Select", "RadioGroup", "Checkbox", "DatePicker", "TimePicker", "DayPicker" -> {
                widgetField(parent, host, node, valuesSink)
            }
            else -> {
                val text = node.optString("text").ifBlank { node.optString("label") }
                if (text.isNotBlank()) parent.addView(widgetText(host, node))
            }
        }
    }

    private fun widgetText(host: ChatIuiHost, node: JSONObject): TextView {
        val type = node.optString("type")
        val text = node.optString("text").ifBlank { node.optString("value").ifBlank { node.optString("label") } }
        val style = when (type) {
            "Title" -> host.theme.type.titleSmall
            "Caption" -> host.theme.type.caption
            else -> host.theme.type.body
        }
        val color = when (type) {
            "Caption" -> host.theme.colors.faint
            "Markdown" -> host.theme.colors.label
            else -> host.theme.colors.label
        }
        val view = host.theme.textView(text, color, style)
        if (type == "Markdown") {
            view.text = ChatMarkdown.inline(text, host.theme, color)
        }
        view.setPadding(0, host.theme.dp(2), 0, host.theme.dp(2))
        return view
    }

    private fun widgetField(parent: LinearLayout, host: ChatIuiHost, node: JSONObject, valuesSink: (String, Any) -> Unit) {
        val name = node.optString("name")
        if (name.isBlank()) return
        val label = node.optString("label").ifBlank { name }
        val type = node.optString("type")
        if (type == "Checkbox") {
            val row = LinearLayout(host.context).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, host.theme.dp(4), 0, host.theme.dp(4))
            }
            val toggle = android.widget.CheckBox(host.context).apply {
                isChecked = node.optBoolean("defaultChecked", false)
                setOnCheckedChangeListener { _, checked -> valuesSink(name, checked) }
            }
            row.addView(toggle, LinearLayout.LayoutParams(host.theme.dp(32), host.theme.dp(32)))
            row.addView(host.theme.textView(label, host.theme.colors.label, host.theme.type.body))
            valuesSink(name, toggle.isChecked)
            parent.addView(row)
            return
        }
        parent.addView(host.theme.textView(label, host.theme.colors.faint, host.theme.type.caption))
        val options = mutableListOf<String>()
        node.optJSONArray("options")?.let { array ->
            for (index in 0 until array.length()) {
                val entry = array.opt(index)
                options.add(if (entry is JSONObject) entry.optString("value").ifBlank { entry.optString("label") } else entry.toString())
            }
        }
        if (options.isNotEmpty()) {
            val chips = LinearLayout(host.context).apply { orientation = LinearLayout.HORIZONTAL }
            var selected = node.optString("defaultValue").ifBlank { options.first() }
            valuesSink(name, selected)
            for (option in options) {
                val chip = host.theme.textView(option, host.theme.colors.label, host.theme.type.caption).apply {
                    background = host.theme.pill(if (option == selected) host.theme.theme.withAlpha(host.theme.colors.accent, 0.22f) else host.theme.colors.surfaceInset)
                    setPadding(host.theme.dp(10), host.theme.dp(6), host.theme.dp(10), host.theme.dp(6))
                    setOnClickListener {
                        selected = option
                        valuesSink(name, option)
                        chips.children().forEachIndexed { index, child ->
                            child.background = host.theme.pill(
                                if (options.getOrNull(index) == option) host.theme.theme.withAlpha(host.theme.colors.accent, 0.22f)
                                else host.theme.colors.surfaceInset,
                            )
                        }
                    }
                }
                chips.addView(chip, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginEnd = host.theme.dp(6)
                })
            }
            parent.addView(chips)
            return
        }
        val input = EditText(host.context).apply {
            hint = node.optString("placeholder")
            setText(node.optString("defaultValue"))
            valuesSink(name, node.optString("defaultValue"))
            setTextColor(host.theme.colors.label)
            setHintTextColor(host.theme.colors.faint)
            background = host.theme.pill(host.theme.colors.surfaceInset)
            setPadding(host.theme.dp(12), host.theme.dp(8), host.theme.dp(12), host.theme.dp(8))
            setSingleLine(type != "Textarea")
            inputType = if (type == "Input" && node.optString("inputType") == "number") {
                InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
            } else {
                InputType.TYPE_CLASS_TEXT
            }
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    valuesSink(name, s?.toString().orEmpty())
                }
                override fun afterTextChanged(s: android.text.Editable?) = Unit
            })
        }
        parent.addView(input)
    }

    private fun widgetButton(
        parent: LinearLayout,
        host: ChatIuiHost,
        spec: JSONObject?,
        ref: String,
        onPress: (String) -> Unit,
    ) {
        if (spec == null) return
        val label = spec.optString("label")
        if (label.isBlank()) return
        val button = host.theme.textView(label, host.theme.colors.accentInk, host.theme.type.footnote).apply {
            background = host.theme.pill(host.theme.colors.accent)
            setPadding(host.theme.dp(14), host.theme.dp(8), host.theme.dp(14), host.theme.dp(8))
            gravity = Gravity.CENTER
            setOnClickListener { onPress(ref) }
        }
        parent.addView(button, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = host.theme.dp(6)
        })
    }

    // ------------------------------------------------------------------ atoms

    private fun card(host: ChatIuiHost, kind: String): LinearLayout = LinearLayout(host.context).apply {
        orientation = LinearLayout.VERTICAL
        background = host.theme.card()
        setPadding(host.theme.dp(14), host.theme.dp(12), host.theme.dp(14), host.theme.dp(12))
        layoutParams = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply {
            topMargin = host.theme.dp(8)
            bottomMargin = host.theme.dp(4)
        }
        if (kind.isNotBlank()) contentDescription = kind
    }

    private fun heading(host: ChatIuiHost, text: String): TextView =
        host.theme.textView(text, host.theme.colors.label, host.theme.type.subheadline).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(0, 0, 0, host.theme.dp(4))
        }

    private fun caption(host: ChatIuiHost, text: String): TextView =
        host.theme.textView(text, host.theme.colors.sublabel, host.theme.type.footnote).apply {
            setLineSpacing(host.theme.dpFloat(2), 1f)
            setPadding(0, 0, 0, host.theme.dp(4))
        }

    private fun hairline(host: ChatIuiHost): View = View(host.context).apply {
        setBackgroundColor(host.theme.theme.withAlpha(host.theme.colors.hairline, 0.8f))
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1).apply {
            topMargin = host.theme.dp(6)
            bottomMargin = host.theme.dp(6)
        }
    }

    private fun factRow(host: ChatIuiHost, label: String, value: String): LinearLayout =
        LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.TOP
            setPadding(0, host.theme.dp(3), 0, host.theme.dp(3))
            addView(host.theme.textView(label, host.theme.colors.faint, host.theme.type.footnote), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 0.45f))
            addView(host.theme.textView(value, host.theme.colors.label, host.theme.type.footnote), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 0.55f))
        }

    private fun tableRow(host: ChatIuiHost, cells: List<String>, header: Boolean): LinearLayout =
        LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, host.theme.dp(5), 0, host.theme.dp(5))
            for (cell in cells) {
                val view = host.theme.textView(
                    cell,
                    if (header) host.theme.colors.faint else host.theme.colors.label,
                    if (header) host.theme.type.caption else host.theme.type.footnote,
                )
                if (header) view.typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                addView(view, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            }
            if (header) {
                setBackgroundColor(host.theme.theme.withAlpha(host.theme.colors.surfaceInset, 0.6f))
            }
        }

    private fun plotView(host: ChatIuiHost, plot: JSONObject): View {
        val mode = plot.optString("mode")
        val curves = plot.optJSONArray("curves") ?: JSONArray()
        val series = mutableListOf<ChartSeries>()
        for (index in 0 until curves.length()) {
            val curve = curves.optJSONObject(index) ?: continue
            val fn = curve.optString("fn")
            val xMin = plot.optDouble("xMin", -5.0)
            val xMax = plot.optDouble("xMax", 5.0)
            val points = mutableListOf<Double>()
            val steps = 60
            for (step in 0..steps) {
                val x = xMin + (xMax - xMin) * step / steps
                val value = IuiExpr.eval(fn, mapOf("x" to x))
                points.add(value ?: 0.0)
            }
            series.add(ChartSeries(curve.optString("label").ifBlank { "f$index" }, "line", points))
        }
        val title = when (mode) {
            "complex-polar" -> host.context.getString(R.string.chat_iui_plot_complex)
            "geometry" -> host.context.getString(R.string.chat_iui_plot_geometry)
            else -> host.context.getString(R.string.chat_iui_plot_cartesian)
        }
        return if (series.isEmpty()) {
            host.theme.textView(title, host.theme.colors.faint, host.theme.type.caption)
        } else {
            ChatChartView(host.context, host.theme, emptyList(), series).apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, host.theme.dp(150))
            }
        }
    }

    private fun openUrl(context: Context, url: String) {
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        } catch (_: Throwable) {
        }
    }

    private fun LinearLayout.children(): List<View> = (0 until childCount).map { getChildAt(it) }

}

internal data class ChartSeries(
    val name: String,
    val type: String,
    val data: List<Double>,
    /** Scatter points (`[x, y]` rows of the wire); `data` also holds their y values. */
    val points: List<Pair<Double, Double>> = emptyList(),
    /** Slider target this series reacts to (web `target`; defaults to its name). */
    val target: String? = null,
)

/**
 * The IUI chart renderer: bar / line / area / scatter series plus the pie and
 * donut types, matching the web widget runtime's chart (including the series
 * on/off pills the shim draws and the per-series colours).
 */
internal class ChatChartView(
    context: Context,
    private val theme: ChatTheme,
    private val labels: List<String>,
    private val series: List<ChartSeries>,
    private val hidden: Set<Int> = emptySet(),
) : View(context) {

    private val gridPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = theme.theme.withAlpha(theme.colors.hairline, 0.7f)
        strokeWidth = 1f
    }
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = theme.colors.faint
        textSize = theme.dpFloat(9)
    }
    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeWidth = theme.dpFloat(2)
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val barPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }

    private fun typeOf(index: Int): String = series[index].type.lowercase(Locale.US).ifBlank { "bar" }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val visible = series.withIndex().filter { it.index !in hidden }
        if (visible.isEmpty()) return
        val types = visible.map { typeOf(it.index) }
        when {
            types.any { it == "pie" || it == "donut" } -> drawCircular(canvas, visible, types)
            types.any { it == "scatter" } -> drawScatter(canvas, visible)
            else -> drawAxes(canvas, visible)
        }
    }

    /** The bar / line / area plot on shared axes, like the web's default chart branch. */
    private fun drawAxes(canvas: Canvas, visible: List<IndexedValue<ChartSeries>>) {
        val points = visible.flatMap { it.value.data.filterIndexed { index, _ -> true } }
        if (points.isEmpty()) return
        var minValue = points.minOrNull() ?: 0.0
        var maxValue = points.maxOrNull() ?: 1.0
        if (minValue > 0) minValue = 0.0
        if (maxValue < 0) maxValue = 0.0
        if (abs(maxValue - minValue) < 1e-9) maxValue = minValue + 1.0
        val left = theme.dp(6).toFloat()
        val right = width - theme.dp(6).toFloat()
        val top = theme.dp(10).toFloat()
        val bottom = height - theme.dp(18).toFloat()
        if (right <= left || bottom <= top) return
        fun yFor(value: Double): Float =
            (bottom - ((value - minValue) / (maxValue - minValue) * (bottom - top))).toFloat()
        val steps = 4
        for (step in 0..steps) {
            val y = top + (bottom - top) * step / steps
            canvas.drawLine(left, y, right, y, gridPaint)
        }
        canvas.drawLine(left, yFor(0.0), right, yFor(0.0), gridPaint)
        val bars = visible.filter { typeOf(it.index) == "bar" }
        var barIndex = 0
        for (entry in visible) {
            val color = palette(theme, entry.index)
            val values = entry.value.data
            if (values.isEmpty()) continue
            val slot = (right - left) / values.size
            when (typeOf(entry.index)) {
                "line", "area" -> {
                    val path = Path()
                    for ((index, value) in values.withIndex()) {
                        val x = left + slot * index + slot / 2
                        val y = yFor(value)
                        if (index == 0) path.moveTo(x, y) else path.lineTo(x, y)
                    }
                    if (typeOf(entry.index) == "area") {
                        val fill = Path(path)
                        fill.lineTo(left + slot * (values.size - 1) + slot / 2, bottom)
                        fill.lineTo(left + slot / 2, bottom)
                        fill.close()
                        barPaint.color = theme.theme.withAlpha(color, 0.18f)
                        canvas.drawPath(fill, barPaint)
                    }
                    linePaint.color = color
                    canvas.drawPath(path, linePaint)
                    barPaint.color = color
                    for ((index, value) in values.withIndex()) {
                        canvas.drawCircle(left + slot * index + slot / 2, yFor(value), theme.dpFloat(2), barPaint)
                    }
                }
                else -> {
                    barPaint.color = color
                    val widthPerSeries = slot / bars.size.coerceAtLeast(1)
                    val offset = widthPerSeries * barIndex
                    for ((index, value) in values.withIndex()) {
                        val x = left + slot * index + offset
                        val y = yFor(value)
                        val zero = yFor(0.0)
                        canvas.drawRect(
                            x + 1,
                            min(y, zero),
                            x + widthPerSeries - 1,
                            max(y, zero),
                            barPaint,
                        )
                    }
                    barIndex += 1
                }
            }
        }
        val shownLabels = if (labels.size == series.firstOrNull()?.data?.size) labels else emptyList()
        if (shownLabels.isNotEmpty()) {
            val slot = (right - left) / shownLabels.size
            for ((index, label) in shownLabels.withIndex()) {
                if (shownLabels.size > 6 && index % 2 == 1) continue
                val x = left + slot * index + slot / 2
                canvas.drawText(label, x - labelPaint.measureText(label) / 2, height - theme.dpFloat(4), labelPaint)
            }
        }
    }

    /** Pie / donut arcs: one slice per visible series, its data summed like the web. */
    private fun drawCircular(canvas: Canvas, visible: List<IndexedValue<ChartSeries>>, types: List<String>) {
        val slices = visible.map { entry ->
            entry.index to (entry.value.data.sum())
        }.filter { it.second > 0.0 }
        if (slices.isEmpty()) return
        val total = slices.sumOf { it.second }.coerceAtLeast(1e-9)
        val cx = width / 2f
        val cy = height / 2f
        val radius = min(cx, cy) - theme.dpFloat(8)
        if (radius <= 0f) return
        val isDonut = types.any { it == "donut" } || types.any { it == "pie" }.not()
        val inner = if (isDonut) radius * 0.58f else 0f
        val rect = android.graphics.RectF(cx - radius, cy - radius, cx + radius, cy + radius)
        var angle = -90f
        barPaint.style = Paint.Style.FILL
        for ((seriesIndex, value) in slices) {
            val sweep = (value / total * 360.0).toFloat()
            barPaint.color = palette(theme, seriesIndex)
            canvas.drawArc(rect, angle, sweep - 1f, true, barPaint)
            angle += sweep
        }
        if (inner > 0f) {
            // Punch the donut hole in the card colour so the hole follows the theme.
            barPaint.color = theme.colors.surfaceRaised
            canvas.drawCircle(cx, cy, inner, barPaint)
            val totalPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = theme.colors.label
                textSize = theme.dpFloat(13)
                textAlign = Paint.Align.CENTER
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            }
            canvas.drawText(formatChartValue(total), cx, cy + theme.dpFloat(4), totalPaint)
        }
        // Series names under the slices (the shim's hover pill).
        labelPaint.textAlign = Paint.Align.CENTER
        val parts = slices.joinToString(" · ") { (index, value) ->
            series[index].name + " " + formatChartValue(value)
        }
        if (parts.length <= 46) {
            canvas.drawText(parts, cx, height - theme.dpFloat(2), labelPaint)
        }
    }

    /** Scatter: `[x, y]` points in their own axis box (no line joining them). */
    private fun drawScatter(canvas: Canvas, visible: List<IndexedValue<ChartSeries>>) {
        val points = visible.flatMap { entry ->
            val source = if (entry.value.points.isNotEmpty()) {
                entry.value.points
            } else {
                entry.value.data.mapIndexed { index, value -> index.toDouble() to value }
            }
            source.map { (x, y) -> Triple(x, y, entry.index) }
        }
        if (points.isEmpty()) return
        var maxX = points.maxOf { it.first }
        var maxY = points.maxOf { it.second }
        if (maxX < 0) maxX = 0.0
        if (maxY < 0) maxY = 0.0
        maxX = (maxX * 1.08).coerceAtLeast(1e-9)
        maxY = (maxY * 1.08).coerceAtLeast(1e-9)
        val left = theme.dp(10).toFloat()
        val right = width - theme.dp(10).toFloat()
        val top = theme.dp(10).toFloat()
        val bottom = height - theme.dp(18).toFloat()
        if (right <= left || bottom <= top) return
        for (step in 0..4) {
            val y = top + (bottom - top) * step / 4
            canvas.drawLine(left, y, right, y, gridPaint)
            val x = left + (right - left) * step / 4
            canvas.drawLine(x, top, x, bottom, gridPaint)
        }
        for ((x, y, seriesIndex) in points) {
            val px = left + (x / maxX * (right - left)).toFloat()
            val py = bottom - (y / maxY * (bottom - top)).toFloat()
            barPaint.color = palette(theme, seriesIndex)
            canvas.drawCircle(px, py, theme.dpFloat(4), barPaint)
        }
    }

    companion object {
        fun palette(theme: ChatTheme, index: Int): Int {
            val colors = intArrayOf(
                theme.colors.accent,
                theme.colors.success,
                theme.colors.warning,
                theme.colors.danger,
                theme.colors.accentText,
                theme.colors.sublabel,
            )
            return colors[index % colors.size]
        }

        fun formatChartValue(value: Double): String {
            if (abs(value - round(value)) < 1e-6 && abs(value) < 1e12) return round(value).toLong().toString()
            return String.format(Locale.US, "%.1f", value)
        }
    }
}

/**
 * The safe expression evaluator behind calculator/math-explorer readouts: the
 * operators and functions the IUI skill documents, no reflection, no arbitrary
 * code. Returns null on a malformed expression so the card can say so.
 */
internal object IuiExpr {

    fun eval(expression: String, variables: Map<String, Double>): Double? {
        val parser = Parser(expression, variables)
        return try {
            val value = parser.parseExpression()
            if (parser.remaining().isNotBlank()) null
            else if (value.isNaN() || value.isInfinite()) null
            else value
        } catch (_: Throwable) {
            null
        }
    }

    fun format(value: Double): String {
        if (value.isNaN() || value.isInfinite()) return "\u2014"
        if (abs(value - round(value)) < 1e-9 && abs(value) < 1e12) return round(value).toLong().toString()
        val abs = abs(value)
        if (abs != 0.0 && (abs < 1e-4 || abs >= 1e9)) return String.format(Locale.US, "%.4g", value)
        return String.format(Locale.US, "%.4f", value).trimEnd('0').trimEnd('.')
    }

    private class Parser(private val source: String, private val variables: Map<String, Double>) {
        private var index = 0

        fun remaining(): String = source.substring(index).trim()

        fun parseExpression(): Double {
            var value = parseTerm()
            while (true) {
                skipSpaces()
                when {
                    take('+') -> value += parseTerm()
                    take('-') -> value -= parseTerm()
                    else -> return value
                }
            }
        }

        private fun parseTerm(): Double {
            var value = parsePower()
            while (true) {
                skipSpaces()
                when {
                    peek('*') && peekAt('*', 1) -> return value // `**` is consumed in parsePower
                    take('*') -> value *= parsePower()
                    take('/') -> value /= parsePower()
                    take('%') -> value %= parsePower()
                    else -> return value
                }
            }
        }

        private fun parsePower(): Double {
            // Right-associative; supports both `^` and `**`.
            val base = parseUnary()
            skipSpaces()
            return when {
                take('^') -> base.pow(parsePower())
                peek('*') && peekAt('*', 1) -> {
                    index += 2
                    base.pow(parsePower())
                }
                else -> base
            }
        }

        private fun parseUnary(): Double {
            skipSpaces()
            if (take('-')) return -parseUnary()
            if (take('+')) return parseUnary()
            return parsePrimary()
        }

        private fun parsePrimary(): Double {
            skipSpaces()
            if (take('(')) {
                val value = parseExpression()
                skipSpaces()
                take(')')
                return value
            }
            if (peekDigit()) return parseNumber()
            if (peekLetter()) {
                val name = parseName()
                val lowered = name.lowercase(Locale.US)
                skipSpaces()
                if (take('(')) {
                    val args = mutableListOf<Double>()
                    skipSpaces()
                    if (!peek(')')) {
                        while (true) {
                            args.add(parseExpression())
                            skipSpaces()
                            if (take(',')) continue
                            break
                        }
                    }
                    skipSpaces()
                    take(')')
                    return call(lowered, args)
                }
                return when (lowered) {
                    "pi" -> Math.PI
                    "e" -> Math.E
                    else -> variables[lowered] ?: variables[name]
                        ?: throw IllegalArgumentException("unknown: $name")
                }
            }
            throw IllegalArgumentException("unexpected at $index")
        }

        private fun call(name: String, args: List<Double>): Double {
            fun one(): Double = args.getOrNull(0) ?: throw IllegalArgumentException("$name needs an argument")
            return when (name) {
                "sin" -> sin(one())
                "cos" -> cos(one())
                "tan" -> tan(one())
                "asin" -> asin(one())
                "acos" -> acos(one())
                "atan" -> atan(one())
                "atan2" -> atan2(args.getOrElse(0) { 0.0 }, args.getOrElse(1) { 0.0 })
                "sqrt" -> sqrt(one())
                "abs" -> abs(one())
                "exp" -> exp(one())
                "log", "ln" -> ln(one())
                "log10" -> log10(one())
                "pow" -> args.getOrElse(0) { 0.0 }.pow(args.getOrElse(1) { 0.0 })
                "min" -> args.minOrNull() ?: 0.0
                "max" -> args.maxOrNull() ?: 0.0
                "floor" -> floor(one())
                "ceil" -> ceil(one())
                "round" -> round(one())
                else -> throw IllegalArgumentException("unknown function: $name")
            }
        }

        private fun parseNumber(): Double {
            val start = index
            while (index < source.length && (source[index].isDigit() || source[index] == '.')) index += 1
            if (index < source.length && (source[index] == 'e' || source[index] == 'E')) {
                index += 1
                if (index < source.length && (source[index] == '+' || source[index] == '-')) index += 1
                while (index < source.length && source[index].isDigit()) index += 1
            }
            return source.substring(start, index).toDouble()
        }

        private fun parseName(): String {
            val start = index
            while (index < source.length && (source[index].isLetterOrDigit() || source[index] == '_')) index += 1
            return source.substring(start, index)
        }

        private fun skipSpaces() {
            while (index < source.length && source[index].isWhitespace()) index += 1
        }

        private fun take(char: Char): Boolean {
            skipSpaces()
            if (index < source.length && source[index] == char) {
                index += 1
                return true
            }
            return false
        }

        private fun peek(char: Char): Boolean {
            skipSpaces()
            return index < source.length && source[index] == char
        }

        private fun peekAt(char: Char, offset: Int): Boolean {
            val at = index + offset
            return at < source.length && source[at] == char
        }

        private fun peekDigit(): Boolean {
            skipSpaces()
            return index < source.length && source[index].isDigit()
        }

        private fun peekLetter(): Boolean {
            skipSpaces()
            return index < source.length && source[index].isLetter()
        }
    }
}
