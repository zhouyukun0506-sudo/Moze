import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import '../../iui_math_plot.dart';
import 'iui_choice.dart';
import 'iui_compiler.dart';
import 'iui_revision.dart';
import 'iui_tokens.dart';
import 'iui_trend.dart';
import '../../widgets/chat_markdown.dart';
import '../../core/moze_bridge.dart';

typedef FlowBlock = Map<String, Object?>;

String _str(Object? v) => v is String ? v.trim() : '';
double? _number(Object? v) =>
    v is num && v.isFinite && v.abs() <= 1e9 ? v.toDouble() : null;
String _fmt(double n) =>
    n.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
String _time(int minutes) {
  final m = minutes % 1440;
  final day = (minutes - m) ~/ 1440;
  return '${(m ~/ 60).toString().padLeft(2, "0")}:${(m % 60).toString().padLeft(2, "0")}${day == 0 ? "" : " (${day > 0 ? "+" : ""}${day}d)"}';
}

class IuiFlow extends StatelessWidget {
  const IuiFlow(
      {super.key,
      required this.spec,
      required this.values,
      required this.change,
      required this.native,
      required this.readOnly});
  final FlowBlock spec;
  final Map<String, Object?> values;
  final void Function(String key, num value, bool save) change;
  final Widget Function(FlowBlock) native;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final labels = <String, String>{};
    final vars = <String, double>{};
    final children = <Widget>[];
    String t(String en, String zh) => mozeT(context, en, zh);
    Widget prose(String s) =>
        ChatMarkdown(data: s, allowExternalResources: false);
    Widget fallback(FlowBlock b) => prose(_str(b['fallback']).isNotEmpty
        ? _str(b['fallback'])
        : t('This part could not be displayed.', '这部分暂时无法显示。'));
    final labelStyle = theme.textTheme.bodyLarge?.copyWith(height: 1.45);
    final numberStyle = theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()]);
    Widget pair(String name, String value) => Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(name, style: labelStyle),
              Text(value, style: numberStyle)
            ]);
    final validId = RegExp(r'^[a-z][a-z0-9_]{0,19}$');
    final token = RegExp(r'\{\{([^{}]{1,160})\}\}');
    final compiled = IuiCompiler.compile(spec);
    double? evaluate(Object? expr) {
      if (expr is num) return _number(expr);
      if (expr is! String || expr.length > 160) return null;
      final scope = <String, Object?>{...compiled.initialVars, ...vars};
      for (final d in compiled.derivedOrder) {
        final v = d.expr.evalNumber(scope);
        if (v != null && v.isFinite) scope[d.id] = v;
      }
      final compiledExpr = IuiExprCompiler.compile(expr);
      if (compiledExpr.isValid) return compiledExpr.evalNumber(scope);
      return evaluateMathExpression(expr, vars);
    }
    String expand(String source) {
      var count = 0;
      return source.replaceAllMapped(token, (m) {
        if (++count > 24) return '—';
        final expression = m[1]!.trim();
        if (expression.startsWith('label:')) {
          final raw = labels[expression.substring(6).trim()];
          return raw?.replaceAllMapped(RegExp(r'[^a-zA-Z0-9\s\u4e00-\u9fff]'),
                  (match) => '\\${match[0]}') ??
              '—';
        }
        final clock = expression.startsWith('time:');
        final money = expression.startsWith('money:');
        final rawExpr = clock
            ? expression.substring(5)
            : money
                ? expression.substring(6)
                : expression;
        final value = evaluate(rawExpr);
        return value == null
            ? '—'
            : clock
                ? _time(value.round())
                : money
                    ? IuiFormat.money(value, '¥')
                    : _fmt(value);
      });
    }

    Widget render(FlowBlock b, int i) {
      final kind = _str(b['kind']),
          label = expand(_str(b['label'])),
          unit = b['unit'] is String ? b['unit'] as String : '';
      final id = _str(b['id']);
      final text = expand(_str(b['text'])),
          key = id.isEmpty ? 'flow.$i' : 'flow.$kind.$id';
      switch (kind) {
        case 'text':
          return prose(text);
        case 'heading':
          return Semantics(
              header: true,
              child: Text(text,
                  style: theme.textTheme.titleLarge?.copyWith(
                      fontSize: 21,
                      height: 1.32,
                      fontWeight: FontWeight.w700)));
        case 'guide':
          final steps = b['steps'];
          if (steps is! List ||
              steps.isEmpty ||
              steps.length > 32 ||
              steps.any((s) => _str(s).isEmpty)) {
            return fallback(b);
          }
          final index =
              (_number(values[key]) ?? 0).round().clamp(0, steps.length - 1);
          if (id.isNotEmpty) vars[id] = index + 1.0;
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Expanded(
                      child: Text('$label  ${index + 1} / ${steps.length}',
                          style: numberStyle)),
                  IconButton(
                      tooltip: t('Previous step', '上一步'),
                      onPressed: readOnly || index == 0
                          ? null
                          : () => change(key, index - 1, true),
                      icon: const Icon(Icons.chevron_left)),
                  IconButton(
                      tooltip: t('Next step', '下一步'),
                      onPressed: readOnly || index + 1 == steps.length
                          ? null
                          : () => change(key, index + 1, true),
                      icon: const Icon(Icons.chevron_right))
                ]),
                Semantics(
                    liveRegion: true,
                    child: prose(expand(steps[index] as String)))
              ]);
        case 'choice':
          final options = b['options'];
          if (!validId.hasMatch(id) ||
              vars.containsKey(id) ||
              options is! List ||
              options.isEmpty ||
              options.length > 8 ||
              options.any((item) =>
                  item is! Map ||
                  _str(item['label']).isEmpty ||
                  _number(item['value']) == null)) {
            return fallback(b);
          }
          final k = 'flow.$id';
          final index =
              (_number(values[k]) ?? 0).round().clamp(0, options.length - 1);
          vars[id] = _number(options[index]['value'])!;
          labels[id] = _str(options[index]['label']);
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (label.isNotEmpty) Text(label, style: labelStyle),
                Wrap(spacing: 6, runSpacing: 4, children: [
                  for (var j = 0; j < options.length; j++)
                    IuiChoice(
                        label: Text(_str(options[j]['label'])),
                        selected: j == index,
                        onSelected:
                            readOnly ? null : (_) => change(k, j, true)),
                ])
              ]);
        case 'range':
          final lo = _number(b['min']), hi = _number(b['max']);
          if (!validId.hasMatch(id) ||
              vars.containsKey(id) ||
              lo == null ||
              hi == null ||
              hi <= lo ||
              label.isEmpty) {
            return fallback(b);
          }
          final k = 'flow.$id';
          final initial = (_number(b['value']) ?? lo).clamp(lo, hi).toDouble();
          final current =
              (_number(values[k]) ?? initial).clamp(lo, hi).toDouble();
          vars[id] = current;
          final steps = _number(b['divisions'])?.round().clamp(1, 1000);
          return IuiQuietSlider(
            label: label,
            value: current,
            valueText: IuiFormat.unit(current, unit),
            min: lo,
            max: hi,
            divisions: steps,
            onChanged: readOnly ? null : (v) => change(k, v, false),
            onChangeEnd: readOnly ? null : (v) => change(k, v, true),
          );
        case 'result':
        case 'time':
        case 'bar':
          final v = evaluate(b['expr']);
          if (v == null) return fallback(b);
          if (id.isNotEmpty) vars[id] = v;
          final line = pair(
              label, kind == 'time' ? _time(v.round()) : '${_fmt(v)}$unit');
          if (kind != 'bar') return line;
          final max = evaluate(b['max']);
          if (max == null || max <= 0) return fallback(b);
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                line,
                const SizedBox(height: 7),
                LinearProgressIndicator(
                    value: (v / max).clamp(0, 1),
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                    backgroundColor: colors.surfaceContainerHighest)
              ]);
        case 'check':
          final done = values[key] == 1;
          if (id.isNotEmpty) vars[id] = done ? 1 : 0;
          return CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(label,
                  style: labelStyle?.copyWith(
                      decoration: done ? TextDecoration.lineThrough : null)),
              value: done,
              onChanged: readOnly
                  ? null
                  : (v) => change(key, v == true ? 1 : 0, true));
        case 'revision':
          if (b['before'] is! String || b['after'] is! String) {
            return fallback(b);
          }
          return IuiRevision(
              before: b['before'] as String,
              after: b['after'] as String,
              mode: (_number(values[key]) ?? 0).round().clamp(0, 2),
              select: (v) => change(key, v, false));
        case 'detail':
          final open = values[key] == 1;
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextButton.icon(
                    onPressed: () => change(key, open ? 0 : 1, false),
                    icon: Icon(open ? Icons.expand_less : Icons.expand_more,
                        size: 18),
                    label: Text(label)),
                if (open) prose(text),
              ]);
        case 'trend':
          final rows = b['points'];
          if (rows is! List ||
              rows.length < 2 ||
              rows.length > 128 ||
              label.isEmpty) {
            return fallback(b);
          }
          final points = <(String, double)>[];
          for (final row in rows) {
            if (row is! List || row.length != 2 || _str(row[0]).isEmpty) {
              return fallback(b);
            }
            final v = evaluate(row[1]);
            if (v == null) return fallback(b);
            points.add((_str(row[0]), v));
          }
          final index = (_number(values[key]) ?? (points.length - 1))
              .round()
              .clamp(0, points.length - 1);
          if (id.isNotEmpty) {
            vars[id] = points[index].$2;
            labels[id] = points[index].$1;
          }
          return IuiTrend(
              points: points,
              index: index,
              label: label,
              unit: unit,
              change: readOnly ? null : (i, save) => change(key, i, save));
        case 'sketch':
          final lines = b['lines'];
          if (lines is! List ||
              lines.isEmpty ||
              lines.length > 32 ||
              label.isEmpty) {
            return fallback(b);
          }
          final strokes = <(Offset, Offset, bool)>[];
          for (final line in lines) {
            if (line is! List || line.length != 4) return fallback(b);
            final coords = line.map(evaluate).whereType<double>().toList();
            if (coords.length != 4 || coords.any((n) => n < 0 || n > 100)) {
              return fallback(b);
            }
            strokes.add((
              Offset(coords[0], coords[1]),
              Offset(coords[2], coords[3]),
              line.any((v) => v is String)
            ));
          }
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RepaintBoundary(
                    child: CustomPaint(
                        size: const Size(double.infinity, 160),
                        painter: _Sketch(
                            strokes, colors.onSurfaceVariant, colors.primary))),
                Text(label,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: colors.onSurfaceVariant)),
              ]);
        case 'row':
        case 'split':
          final items = b['children'] ?? b['blocks'];
          if (items is! List || items.isEmpty) return fallback(b);
          return LayoutBuilder(builder: (context, c) {
            final built = [
              for (var j = 0; j < items.length; j++)
                if (items[j] is FlowBlock)
                  render(Map<String, Object?>.from(items[j] as Map), i * 100 + j),
            ];
            if (c.maxWidth < 560 || built.length > 3) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = 0; j < built.length; j++) ...[
                    if (j > 0) const SizedBox(height: 12),
                    built[j],
                  ],
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = 0; j < built.length; j++) ...[
                  if (j > 0) const SizedBox(width: 20),
                  Expanded(child: built[j]),
                ],
              ],
            );
          });
        case 'inline-var':
          final lo = _number(b['min']) ?? 0;
          final hi = _number(b['max']) ?? 100;
          final initial = (_number(b['value']) ?? lo).clamp(lo, hi).toDouble();
          final k = 'flow.$id';
          final current = (_number(values[k]) ?? initial).clamp(lo, hi).toDouble();
          if (id.isNotEmpty) vars[id] = current;
          return native({
            ...b,
            'value': current,
            '_onStep': (double next) => change(k, next, true),
          });
        case 'visual':
        case 'chart':
        case 'function':
        case 'diagram':
        case 'table':
        case 'glossary':
        case 'callout':
        case 'toc':
        case 'bilingual':
        case 'editable-snippet':
        case 'ask-followup':
        case 'radar':
        case 'heatmap':
        case 'box-plot':
        case 'waterfall':
        case 'treemap':
        case 'sankey':
        case 'gantt':
        case 'calendar-heatmap':
        case 'parametric':
        case 'surface-3d':
        case 'schematic':
        case 'canvas':
        case 'animator':
        case 'unit-converter':
        case 'date-calc':
        case 'timezone':
        case 'timer':
        case 'code':
        case 'code-tabs':
        case 'file-tree':
        case 'file-diff':
        case 'task-log':
        case 'error-card':
        case 'device-status':
        case 'handoff':
        case 'permission-confirm':
        case 'sources':
        case 'kv':
        case 'metric':
        case 'usage':
        case 'progress':
        case 'status':
        case 'tasks':
        case 'cards':
        case 'comparison':
        case 'budget':
        case 'agenda':
        case 'week-plan':
        case 'habit-tracker':
        case 'weather':
        case 'weather-compare':
        case 'itinerary':
        case 'map':
        case 'booking':
        case 'goal-review':
        case 'email-draft':
        case 'file-preview':
        case 'doc-review':
        case 'spreadsheet':
        case 'meeting-notes':
        case 'source-matrix':
        case 'report':
        case 'batch-preview':
        case 'dynamic-form':
        case 'wizard':
        case 'recipe':
        case 'decision':
        case 'mind-map':
        case 'language-study':
        case 'history-timeline':
        case 'quiz':
        case 'flashcards':
        case 'accordion':
        case 'actions':
          return native(b);
        default:
          return fallback(b);
      }
    }

    final rawBlocks = spec['blocks'];
    if (rawBlocks is! List || rawBlocks.isEmpty || rawBlocks.length > 64) {
      return fallback(spec);
    }
    final blocks = [for (final blk in compiled.blocks) blk.spec];
    final ids = <String>{};
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final id = _str(block['id']);
      final invalid = id.isNotEmpty && (!validId.hasMatch(id) || !ids.add(id));
      final condition = block['when'];
      final match = condition == null ? 1.0 : evaluate(condition);
      if (!invalid && match != null && match <= 0) continue;
      final compact = block['kind'] == 'check' || block['kind'] == 'result';
      children.add(Padding(
          key: ValueKey(invalid || id.isEmpty ? 'position.$i' : 'id.$id'),
          padding: EdgeInsets.only(
              top: children.isEmpty
                  ? 0
                  : compact
                      ? 4
                      : block['kind'] == 'heading'
                          ? 22
                          : 12),
          child:
              invalid || match == null ? fallback(block) : render(block, i)));
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

class _Sketch extends CustomPainter {
  const _Sketch(this.strokes, this.ink, this.accent);
  final List<(Offset, Offset, bool)> strokes;
  final Color ink, accent;
  @override
  void paint(Canvas canvas, Size size) {
    final width = (size.width - 16).clamp(0.0, 304.0);
    Offset point(Offset p) => Offset(
        (size.width - width) / 2 + p.dx * width / 100,
        6 + p.dy * (size.height - 12) / 100);
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (final (start, end, dynamicLine) in strokes) {
      paint
        ..color = dynamicLine ? accent : ink
        ..strokeWidth = dynamicLine ? 3 : 1.6;
      canvas.drawLine(point(start), point(end), paint);
      if (dynamicLine) canvas.drawCircle(point(end), 3.5, paint);
    }
  }

  @override
  bool shouldRepaint(_Sketch old) =>
      old.ink != ink ||
      old.accent != accent ||
      !listEquals(old.strokes, strokes);
}
