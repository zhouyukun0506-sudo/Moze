import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

/// Category B: Advanced Data Visualizations
/// - Radar, Heatmap, Box Plot, Waterfall, Treemap, Sankey, Gantt, Calendar Heatmap.
/// All rendered natively with CustomPainter, calm Moze palette, RepaintBoundary,
/// interactive tap/hover selection, and responsive sizing.

class IuiRadarChart extends StatefulWidget {
  const IuiRadarChart({required this.spec, this.onSelect, super.key});
  final Map<String, Object?> spec;
  final void Function(String label, double value)? onSelect;

  @override
  State<IuiRadarChart> createState() => _IuiRadarChartState();
}

class _IuiRadarChartState extends State<IuiRadarChart> {
  final Set<int> _hidden = {};
  int? _activeAxis;

  @override
  Widget build(BuildContext context) {
    final labels = (widget.spec['axes'] ?? widget.spec['labels']) is List
        ? ((widget.spec['axes'] ?? widget.spec['labels']) as List)
            .map((e) => '$e')
            .toList()
        : const <String>[];
    final series = iuiMapList(widget.spec['series'], stringKey: 'name');
    if (labels.length < 3 || series.isEmpty) {
      return IuiStateView.empty(
        mozeT(context, 'Radar chart needs at least 3 axes and 1 series.',
            '雷达图至少需要 3 个维度和 1 组数据。'),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);
    final explicitMax = iuiAsFiniteDouble(widget.spec['max']);
    var maxVal = explicitMax ?? 0.0;
    if (explicitMax == null) {
      for (final s in series) {
        final d = s['data'] as List? ?? const [];
        for (final v in d) {
          final n = iuiAsFiniteDouble(v);
          if (n != null && n > maxVal) maxVal = n;
        }
      }
      if (maxVal <= 0) maxVal = 100;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_activeAxis != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  labels[_activeAxis!],
                  style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 14),
                ),
                for (var i = 0; i < series.length; i++)
                  if (!_hidden.contains(i))
                    Text(
                      '${iuiString(series[i]['name'])}: ${IuiFormat.number(iuiAsFiniteDouble((series[i]['data'] as List?)?.elementAtOrNull(_activeAxis!)) ?? 0)}',
                      style: IuiTokens.metaStyle(
                        context,
                        color: palette[i % palette.length],
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
              ],
            ),
          ),
        RepaintBoundary(
          child: SizedBox(
            height: 240,
            child: LayoutBuilder(builder: (context, c) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  final center = Offset(c.maxWidth / 2, 120);
                  final angle = math.atan2(
                    d.localPosition.dy - center.dy,
                    d.localPosition.dx - center.dx,
                  );
                  var norm = angle + math.pi / 2;
                  if (norm < 0) norm += math.pi * 2;
                  final idx = ((norm / (math.pi * 2)) * labels.length).round() %
                      labels.length;
                  setState(() => _activeAxis = idx);
                  final firstData = series.first['data'] as List?;
                  final val = iuiAsFiniteDouble(firstData?.elementAtOrNull(idx));
                  if (val != null) widget.onSelect?.call(labels[idx], val);
                },
                child: CustomPaint(
                  painter: _RadarPainter(
                    labels: labels,
                    series: series,
                    hidden: _hidden,
                    maxVal: maxVal,
                    activeAxis: _activeAxis,
                    palette: palette,
                    gridColor: IuiTokens.hairline(scheme),
                    textColor: scheme.onSurfaceVariant,
                    fontFamily:
                        DefaultTextStyle.of(context).style.fontFamily ??
                            'GoogleSans',
                  ),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (var i = 0; i < series.length; i++)
              IuiQuietChip(
                dense: true,
                dotColor: palette[i % palette.length],
                label: iuiString(series[i]['name']),
                selected: !_hidden.contains(i),
                onTap: () => setState(() {
                  if (!_hidden.remove(i)) _hidden.add(i);
                }),
              ),
          ],
        ),
      ],
    );
  }
}

class _RadarPainter extends CustomPainter {
  const _RadarPainter({
    required this.labels,
    required this.series,
    required this.hidden,
    required this.maxVal,
    required this.activeAxis,
    required this.palette,
    required this.gridColor,
    required this.textColor,
    this.fontFamily,
  });

  final List<String> labels;
  final List<Map<String, Object?>> series;
  final Set<int> hidden;
  final double maxVal;
  final int? activeAxis;
  final List<Color> palette;
  final Color gridColor;
  final Color textColor;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    final n = labels.length;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) * 0.34;
    final gridPaint = Paint()
      ..color = gridColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    Offset vertex(int i, double frac) {
      final a = -math.pi / 2 + (math.pi * 2 * i) / n;
      return center + Offset(math.cos(a) * radius * frac, math.sin(a) * radius * frac);
    }

    for (var ring = 1; ring <= 4; ring++) {
      final f = ring / 4;
      final path = Path()..moveTo(vertex(0, f).dx, vertex(0, f).dy);
      for (var i = 1; i < n; i++) {
        final p = vertex(i, f);
        path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(path, gridPaint);
    }
    for (var i = 0; i < n; i++) {
      final p = vertex(i, 1.0);
      canvas.drawLine(
        center,
        p,
        Paint()
          ..color = i == activeAxis ? palette.first.withValues(alpha: 0.55) : gridColor
          ..strokeWidth = i == activeAxis ? 1.5 : 1,
      );
      final lp = vertex(i, 1.24);
      final tp = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: TextStyle(
            fontFamily: fontFamily,
            fontFamilyFallback: const ['NotoSansSC', 'PingFang SC'],
            fontSize: 11.5,
            fontWeight: i == activeAxis ? FontWeight.w700 : FontWeight.w500,
            color: i == activeAxis ? palette.first : textColor,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 88);
      tp.paint(canvas, lp - Offset(tp.width / 2, tp.height / 2));
    }

    for (var si = 0; si < series.length; si++) {
      if (hidden.contains(si)) continue;
      final color = palette[si % palette.length];
      final raw = series[si]['data'] as List? ?? const [];
      final path = Path();
      for (var i = 0; i < n; i++) {
        final v = (iuiAsFiniteDouble(raw.elementAtOrNull(i)) ?? 0).clamp(0, maxVal) /
            maxVal;
        final p = vertex(i, v);
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      path.close();
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.16));
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      for (var i = 0; i < n; i++) {
        final v = (iuiAsFiniteDouble(raw.elementAtOrNull(i)) ?? 0).clamp(0, maxVal) /
            maxVal;
        canvas.drawCircle(vertex(i, v), i == activeAxis ? 4.5 : 3, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) =>
      old.activeAxis != activeAxis ||
      old.hidden.length != hidden.length ||
      old.gridColor != gridColor;
}

class IuiHeatmapChart extends StatefulWidget {
  const IuiHeatmapChart({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiHeatmapChart> createState() => _IuiHeatmapChartState();
}

class _IuiHeatmapChartState extends State<IuiHeatmapChart> {
  (int, int)? _selected;

  @override
  Widget build(BuildContext context) {
    final rows = (widget.spec['rows'] as List?)?.map((e) => '$e').toList() ?? const [];
    final cols = (widget.spec['columns'] ?? widget.spec['cols']) is List
        ? ((widget.spec['columns'] ?? widget.spec['cols']) as List).map((e) => '$e').toList()
        : const <String>[];
    final values = widget.spec['values'] as List? ?? const [];
    if (rows.isEmpty || cols.isEmpty || values.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No heatmap matrix data.', '暂无热力图矩阵数据。'));
    }
    var minV = double.infinity;
    var maxV = double.negativeInfinity;
    for (final row in values) {
      if (row is! List) continue;
      for (final cell in row) {
        final v = iuiAsFiniteDouble(cell);
        if (v == null) continue;
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
      }
    }
    if (!minV.isFinite || !maxV.isFinite) {
      return IuiStateView.empty(mozeT(context, 'No numeric values.', '暂无数值。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final dark = IuiTokens.isDark(context);
    final baseColor = IuiTokens.dataPalette(scheme).first;
    final span = math.max(1e-9, maxV - minV);
    final unit = iuiString(widget.spec['unit']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selected != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Builder(builder: (context) {
              final (r, c) = _selected!;
              final v = iuiAsFiniteDouble(
                (values.elementAtOrNull(r) as List?)?.elementAtOrNull(c),
              );
              return Text(
                '${rows[r]} · ${cols[c]}  →  ${v == null ? "—" : IuiFormat.unit(v, unit)}',
                style: IuiTokens.metricStyle(context).copyWith(fontSize: 14),
              );
            }),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const SizedBox(width: 68),
                  for (final col in cols)
                    SizedBox(
                      width: 48,
                      child: Text(
                        col,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: IuiTokens.metaStyle(context),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              for (var r = 0; r < rows.length; r++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 64,
                        child: Text(
                          rows[r],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: IuiTokens.metaStyle(context),
                        ),
                      ),
                      const SizedBox(width: 4),
                      for (var c = 0; c < cols.length; c++)
                        () {
                          final v = iuiAsFiniteDouble(
                            (values.elementAtOrNull(r) as List?)?.elementAtOrNull(c),
                          );
                          final t = v == null ? 0.0 : ((v - minV) / span).clamp(0.0, 1.0);
                          final selected = _selected == (r, c);
                          final bg = v == null
                              ? IuiTokens.softSurface(scheme)
                              : baseColor.withValues(
                                  alpha: dark ? 0.14 + t * 0.72 : 0.08 + t * 0.76,
                                );
                          final textColor = t > 0.58
                              ? (dark ? const Color(0xFF0E1116) : Colors.white)
                              : scheme.onSurface;
                          return Padding(
                            padding: const EdgeInsets.only(right: 3),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(5),
                              onTap: () => setState(() => _selected = (r, c)),
                              child: Container(
                                width: 45,
                                height: 34,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: bg,
                                  borderRadius: BorderRadius.circular(5),
                                  border: selected
                                      ? Border.all(color: scheme.onSurface, width: 1.5)
                                      : null,
                                ),
                                child: Text(
                                  v == null ? '—' : IuiFormat.compact(v),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: IuiTokens.tabular,
                                    color: textColor,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }(),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(IuiFormat.unit(minV, unit), style: IuiTokens.metaStyle(context)),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                height: 6,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: LinearGradient(
                    colors: [
                      baseColor.withValues(alpha: 0.10),
                      baseColor.withValues(alpha: 0.85),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(IuiFormat.unit(maxV, unit), style: IuiTokens.metaStyle(context)),
          ],
        ),
      ],
    );
  }
}

class IuiBoxPlotChart extends StatefulWidget {
  const IuiBoxPlotChart({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiBoxPlotChart> createState() => _IuiBoxPlotChartState();
}

class _IuiBoxPlotChartState extends State<IuiBoxPlotChart> {
  int? _active;

  @override
  Widget build(BuildContext context) {
    final groups = iuiMapList(widget.spec['groups'] ?? widget.spec['items'], stringKey: 'label');
    if (groups.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No distribution groups.', '暂无箱线图分组数据。'));
    }
    final parsed = <({String label, double min, double q1, double med, double q3, double max})>[];
    for (final g in groups) {
      final min = iuiAsFiniteDouble(g['min']);
      final q1 = iuiAsFiniteDouble(g['q1']);
      final med = iuiAsFiniteDouble(g['median'] ?? g['med']);
      final q3 = iuiAsFiniteDouble(g['q3']);
      final max = iuiAsFiniteDouble(g['max']);
      if (min != null && q1 != null && med != null && q3 != null && max != null) {
        parsed.add((label: iuiString(g['label']), min: min, q1: q1, med: med, q3: q3, max: max));
      }
    }
    if (parsed.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'Invalid box plot statistics.', '箱线图统计字段不完整。'));
    }
    final lo = parsed.map((e) => e.min).reduce(math.min);
    final hi = parsed.map((e) => e.max).reduce(math.max);
    final ticks = IuiFormat.niceTicks(lo, hi, target: 4);
    final unit = iuiString(widget.spec['unit']);
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_active != null && _active! < parsed.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Builder(builder: (context) {
              final g = parsed[_active!];
              return Text(
                '${g.label}: min ${IuiFormat.unit(g.min, unit)} · Q1 ${IuiFormat.number(g.q1)} · med ${IuiFormat.number(g.med)} · Q3 ${IuiFormat.number(g.q3)} · max ${IuiFormat.unit(g.max, unit)}',
                style: IuiTokens.metaStyle(context, color: scheme.onSurface),
              );
            }),
          ),
        for (var i = 0; i < parsed.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => setState(() => _active = i),
              child: Row(
                children: [
                  SizedBox(
                    width: 68,
                    child: Text(
                      parsed[i].label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: IuiTokens.metaStyle(
                        context,
                        color: _active == i ? scheme.onSurface : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 28,
                      child: CustomPaint(
                        painter: _BoxRowPainter(
                          data: parsed[i],
                          lo: ticks.first,
                          hi: ticks.last,
                          color: accent,
                          muted: IuiTokens.hairline(scheme),
                          active: _active == i,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 52,
                    child: Text(
                      IuiFormat.unit(parsed[i].med, unit),
                      textAlign: TextAlign.end,
                      style: IuiTokens.metaStyle(context, color: scheme.onSurface),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(left: 68, right: 60),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(IuiFormat.number(ticks.first), style: IuiTokens.metaStyle(context)),
              Text(IuiFormat.number((ticks.first + ticks.last) / 2), style: IuiTokens.metaStyle(context)),
              Text(IuiFormat.number(ticks.last), style: IuiTokens.metaStyle(context)),
            ],
          ),
        ),
      ],
    );
  }
}

class _BoxRowPainter extends CustomPainter {
  const _BoxRowPainter({
    required this.data,
    required this.lo,
    required this.hi,
    required this.color,
    required this.muted,
    required this.active,
  });

  final ({String label, double min, double q1, double med, double q3, double max}) data;
  final double lo;
  final double hi;
  final Color color;
  final Color muted;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final span = math.max(1e-9, hi - lo);
    double xOf(double v) => 4 + ((v - lo) / span).clamp(0.0, 1.0) * (size.width - 8);
    final cy = size.height / 2;
    canvas.drawLine(Offset(4, cy), Offset(size.width - 4, cy), Paint()..color = muted);
    final whisker = Paint()
      ..color = color.withValues(alpha: 0.72)
      ..strokeWidth = 1.6;
    canvas.drawLine(Offset(xOf(data.min), cy), Offset(xOf(data.max), cy), whisker);
    canvas.drawLine(Offset(xOf(data.min), cy - 6), Offset(xOf(data.min), cy + 6), whisker);
    canvas.drawLine(Offset(xOf(data.max), cy - 6), Offset(xOf(data.max), cy + 6), whisker);
    final box = Rect.fromLTRB(xOf(data.q1), cy - 9, xOf(data.q3), cy + 9);
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(3)),
      Paint()..color = color.withValues(alpha: active ? 0.36 : 0.20),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(3)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = active ? 2.0 : 1.4,
    );
    canvas.drawLine(
      Offset(xOf(data.med), cy - 9),
      Offset(xOf(data.med), cy + 9),
      Paint()
        ..color = color
        ..strokeWidth = 2.4,
    );
  }

  @override
  bool shouldRepaint(covariant _BoxRowPainter old) =>
      old.active != active || old.data != data;
}

class IuiWaterfallChart extends StatelessWidget {
  const IuiWaterfallChart({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final steps = iuiMapList(spec['steps'] ?? spec['items'], stringKey: 'label');
    if (steps.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No waterfall steps.', '暂无瀑布图数据。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final upColor = IuiTokens.semanticInk(context, 'ok');
    final downColor = IuiTokens.semanticInk(context, 'error');
    final totalColor = IuiTokens.dataPalette(scheme).first;
    final unit = iuiString(spec['unit']);

    var running = 0.0;
    final bars = <({String label, double from, double to, double delta, bool isTotal})>[];
    var lo = 0.0;
    var hi = 0.0;
    for (final s in steps) {
      final isTotal = s['total'] == true || s['type'] == 'total';
      final val = iuiAsFiniteDouble(s['value'] ?? s['delta']) ?? 0;
      if (isTotal) {
        final end = s['value'] != null ? val : running;
        bars.add((label: iuiString(s['label']), from: 0, to: end, delta: end, isTotal: true));
        running = end;
      } else {
        final next = running + val;
        bars.add((label: iuiString(s['label']), from: running, to: next, delta: val, isTotal: false));
        running = next;
      }
      lo = math.min(lo, math.min(bars.last.from, bars.last.to));
      hi = math.max(hi, math.max(bars.last.from, bars.last.to));
    }
    final span = math.max(1e-9, hi - lo);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final b in bars)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              children: [
                SizedBox(
                  width: 82,
                  child: Text(
                    b.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: IuiTokens.metaStyle(
                      context,
                      color: b.isTotal ? scheme.onSurface : scheme.onSurfaceVariant,
                    ).copyWith(fontWeight: b.isTotal ? FontWeight.w600 : FontWeight.w400),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(builder: (context, c) {
                    final left = ((math.min(b.from, b.to) - lo) / span) * c.maxWidth;
                    final width = math.max(3.0, ((b.to - b.from).abs() / span) * c.maxWidth);
                    final color = b.isTotal
                        ? totalColor
                        : (b.delta >= 0 ? upColor : downColor);
                    return SizedBox(
                      height: 18,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: Align(
                              alignment: Alignment.center,
                              child: Container(height: 1, color: IuiTokens.hairline(scheme)),
                            ),
                          ),
                          Positioned(
                            left: left,
                            width: width,
                            top: 2,
                            bottom: 2,
                            child: Container(
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: b.isTotal ? 0.88 : 0.78),
                                borderRadius: BorderRadius.circular(3.5),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 68,
                  child: Text(
                    b.isTotal
                        ? IuiFormat.unit(b.to, unit)
                        : '${b.delta >= 0 ? "+" : ""}${IuiFormat.unit(b.delta, unit)}',
                    textAlign: TextAlign.end,
                    style: IuiTokens.metaStyle(
                      context,
                      color: b.isTotal
                          ? scheme.onSurface
                          : (b.delta >= 0 ? upColor : downColor),
                    ).copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class IuiTreemapChart extends StatefulWidget {
  const IuiTreemapChart({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiTreemapChart> createState() => _IuiTreemapChartState();
}

class _IuiTreemapChartState extends State<IuiTreemapChart> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final items = iuiMapList(widget.spec['items'], stringKey: 'label')
        .where((e) => (iuiAsFiniteDouble(e['value']) ?? 0) > 0)
        .toList()
      ..sort((a, b) =>
          (iuiAsFiniteDouble(b['value']) ?? 0).compareTo(iuiAsFiniteDouble(a['value']) ?? 0));
    if (items.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No positive treemap items.', '暂无有效的树状图数值。'));
    }
    final total = items.fold<double>(0, (s, e) => s + (iuiAsFiniteDouble(e['value']) ?? 0));
    final unit = iuiString(widget.spec['unit']);
    final palette = IuiTokens.dataPalette(Theme.of(context).colorScheme);
    final dark = IuiTokens.isDark(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selected != null && _selected! < items.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Builder(builder: (context) {
              final it = items[_selected!];
              final v = iuiAsFiniteDouble(it['value']) ?? 0;
              return Text(
                '${iuiString(it['label'])}: ${IuiFormat.unit(v, unit)} (${((v / total) * 100).toStringAsFixed(1)}%)',
                style: IuiTokens.metricStyle(context).copyWith(fontSize: 14),
              );
            }),
          ),
        LayoutBuilder(builder: (context, c) {
          const height = 180.0;
          final rects = _layoutTreemap(
            items.map((e) => iuiAsFiniteDouble(e['value']) ?? 0).toList(),
            Rect.fromLTWH(0, 0, c.maxWidth, height),
          );
          return SizedBox(
            height: height,
            child: Stack(
              children: [
                for (var i = 0; i < items.length; i++)
                  Positioned.fromRect(
                    rect: rects[i].deflate(1.5),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => setState(() => _selected = i),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: palette[i % palette.length].withValues(
                            alpha: _selected == i ? 0.90 : (dark ? 0.56 : 0.72),
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: rects[i].width > 54 && rects[i].height > 34
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    iuiString(items[i]['label']),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: dark ? const Color(0xFF0E1116) : Colors.white,
                                    ),
                                  ),
                                  Text(
                                    '${(((iuiAsFiniteDouble(items[i]['value']) ?? 0) / total) * 100).round()}%',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontFeatures: IuiTokens.tabular,
                                      color: (dark ? const Color(0xFF0E1116) : Colors.white)
                                          .withValues(alpha: 0.85),
                                    ),
                                  ),
                                ],
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }),
      ],
    );
  }

  List<Rect> _layoutTreemap(List<double> values, Rect bounds) {
    final out = <Rect>[];
    var remaining = bounds;
    var leftTotal = values.fold<double>(0, (a, b) => a + b);
    for (var i = 0; i < values.length; i++) {
      final frac = leftTotal <= 0 ? 1.0 : values[i] / leftTotal;
      if (remaining.width >= remaining.height) {
        final w = remaining.width * frac;
        out.add(Rect.fromLTWH(remaining.left, remaining.top, w, remaining.height));
        remaining = Rect.fromLTWH(remaining.left + w, remaining.top, remaining.width - w, remaining.height);
      } else {
        final h = remaining.height * frac;
        out.add(Rect.fromLTWH(remaining.left, remaining.top, remaining.width, h));
        remaining = Rect.fromLTWH(remaining.left, remaining.top + h, remaining.width, remaining.height - h);
      }
      leftTotal -= values[i];
    }
    return out;
  }
}

class IuiSankeyChart extends StatelessWidget {
  const IuiSankeyChart({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final links = iuiMapList(spec['links'] ?? spec['flows'], stringKey: 'from');
    if (links.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No flow links.', '暂无桑基图流向数据。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);
    final unit = iuiString(spec['unit']);

    return RepaintBoundary(
      child: SizedBox(
        height: math.max(160.0, links.length * 36.0),
        child: CustomPaint(
          painter: _SankeyPainter(
            links: links,
            palette: palette,
            textColor: scheme.onSurface,
            mutedColor: scheme.onSurfaceVariant,
            unit: unit,
          ),
        ),
      ),
    );
  }
}

class _SankeyPainter extends CustomPainter {
  const _SankeyPainter({
    required this.links,
    required this.palette,
    required this.textColor,
    required this.mutedColor,
    required this.unit,
  });

  final List<Map<String, Object?>> links;
  final List<Color> palette;
  final Color textColor;
  final Color mutedColor;
  final String unit;

  @override
  void paint(Canvas canvas, Size size) {
    final sources = <String, double>{};
    final targets = <String, double>{};
    var total = 0.0;
    for (final l in links) {
      final f = iuiString(l['from']);
      final t = iuiString(l['to']);
      final v = (iuiAsFiniteDouble(l['value']) ?? 0).clamp(0.0, 1e9).toDouble();
      if (f.isEmpty || t.isEmpty || v <= 0) continue;
      sources[f] = (sources[f] ?? 0) + v;
      targets[t] = (targets[t] ?? 0) + v;
      total += v;
    }
    if (total <= 0) return;

    const labelW = 84.0;
    const nodeW = 10.0;
    final leftX = labelW;
    final rightX = math.max(leftX + 40, size.width - labelW - nodeW);
    final usableH = size.height - 20;
    final srcGap = 8.0;
    final tgtGap = 8.0;

    final srcRects = <String, Rect>{};
    var sy = 10.0;
    final srcScale = (usableH - srcGap * math.max(0, sources.length - 1)) /
        sources.values.fold<double>(0, (a, b) => a + b);
    var si = 0;
    final srcColors = <String, Color>{};
    for (final e in sources.entries) {
      final h = math.max(8.0, e.value * srcScale);
      srcRects[e.key] = Rect.fromLTWH(leftX, sy, nodeW, h);
      srcColors[e.key] = palette[si++ % palette.length];
      _paintText(canvas, e.key, Offset(leftX - 8, sy + h / 2), alignRight: true, color: textColor);
      canvas.drawRRect(
        RRect.fromRectAndRadius(srcRects[e.key]!, const Radius.circular(3)),
        Paint()..color = srcColors[e.key]!,
      );
      sy += h + srcGap;
    }

    final tgtRects = <String, Rect>{};
    var ty = 10.0;
    final tgtScale = (usableH - tgtGap * math.max(0, targets.length - 1)) /
        targets.values.fold<double>(0, (a, b) => a + b);
    for (final e in targets.entries) {
      final h = math.max(8.0, e.value * tgtScale);
      tgtRects[e.key] = Rect.fromLTWH(rightX, ty, nodeW, h);
      _paintText(canvas, '${e.key} (${IuiFormat.compact(e.value)}${unit.isEmpty ? "" : " $unit"})',
          Offset(rightX + nodeW + 8, ty + h / 2),
          alignRight: false, color: textColor);
      canvas.drawRRect(
        RRect.fromRectAndRadius(tgtRects[e.key]!, const Radius.circular(3)),
        Paint()..color = mutedColor.withValues(alpha: 0.55),
      );
      ty += h + tgtGap;
    }

    final srcOffset = <String, double>{for (final k in sources.keys) k: 0};
    final tgtOffset = <String, double>{for (final k in targets.keys) k: 0};
    for (final l in links) {
      final f = iuiString(l['from']);
      final t = iuiString(l['to']);
      final v = iuiAsFiniteDouble(l['value']) ?? 0;
      final sr = srcRects[f];
      final tr = tgtRects[t];
      if (sr == null || tr == null || v <= 0) continue;
      final sh = v * srcScale;
      final th = v * tgtScale;
      final y1 = sr.top + srcOffset[f]!;
      final y2 = tr.top + tgtOffset[t]!;
      srcOffset[f] = srcOffset[f]! + sh;
      tgtOffset[t] = tgtOffset[t]! + th;
      final midX = (sr.right + tr.left) / 2;
      final path = Path()
        ..moveTo(sr.right, y1)
        ..cubicTo(midX, y1, midX, y2, tr.left, y2)
        ..lineTo(tr.left, y2 + th)
        ..cubicTo(midX, y2 + th, midX, y1 + sh, sr.right, y1 + sh)
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = (srcColors[f] ?? palette.first).withValues(alpha: 0.30),
      );
    }
  }

  void _paintText(Canvas canvas, String text, Offset anchor,
      {required bool alignRight, required Color color}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w500)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 74);
    tp.paint(canvas, Offset(alignRight ? anchor.dx - tp.width : anchor.dx, anchor.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _SankeyPainter old) => old.links != links;
}

class IuiGanttChart extends StatelessWidget {
  const IuiGanttChart({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final tasks = iuiMapList(spec['tasks'] ?? spec['items'], stringKey: 'label');
    if (tasks.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No timeline tasks.', '暂无甘特图任务。'));
    }
    var minStart = double.infinity;
    var maxEnd = double.negativeInfinity;
    for (final t in tasks) {
      final s = iuiAsFiniteDouble(t['start']) ?? 0;
      final e = iuiAsFiniteDouble(t['end']) ?? (s + 1);
      if (s < minStart) minStart = s;
      if (e > maxEnd) maxEnd = e;
    }
    final span = math.max(1e-6, maxEnd - minStart);
    final unit = iuiString(spec['unit']).isEmpty ? 'd' : iuiString(spec['unit']);
    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < tasks.length; i++)
          () {
            final t = tasks[i];
            final s = iuiAsFiniteDouble(t['start']) ?? 0;
            final e = iuiAsFiniteDouble(t['end']) ?? (s + 1);
            final prog = (iuiAsFiniteDouble(t['progress']) ?? 0).clamp(0.0, 1.0);
            final color = palette[i % palette.length];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  SizedBox(
                    width: 88,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          iuiString(t['label']),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: IuiTokens.metaStyle(context, color: scheme.onSurface)
                              .copyWith(fontWeight: FontWeight.w500),
                        ),
                        Text(
                          '${IuiFormat.number(s)}–${IuiFormat.number(e)}$unit',
                          style: IuiTokens.metaStyle(context).copyWith(fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: LayoutBuilder(builder: (context, c) {
                      final left = ((s - minStart) / span) * c.maxWidth;
                      final width = math.max(8.0, ((e - s) / span) * c.maxWidth);
                      return Container(
                        height: 18,
                        decoration: BoxDecoration(
                          color: IuiTokens.softSurface(scheme),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Stack(
                          children: [
                            Positioned(
                              left: left,
                              width: width,
                              top: 2,
                              bottom: 2,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: 0.25),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                alignment: Alignment.centerLeft,
                                child: FractionallySizedBox(
                                  widthFactor: prog > 0 ? prog : 0.0,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: color,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ),
                ],
              ),
            );
          }(),
      ],
    );
  }
}

class IuiCalendarHeatmap extends StatefulWidget {
  const IuiCalendarHeatmap({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiCalendarHeatmap> createState() => _IuiCalendarHeatmapState();
}

class _IuiCalendarHeatmapState extends State<IuiCalendarHeatmap> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final days = iuiMapList(widget.spec['days'] ?? widget.spec['items'], stringKey: 'date');
    if (days.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No activity days.', '暂无日历活动记录。'));
    }
    final maxVal = days
        .map((d) => iuiAsFiniteDouble(d['value'] ?? d['count']) ?? 0)
        .fold<double>(1, math.max);
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.semanticInk(context, 'ok');
    final unit = iuiString(widget.spec['unit']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_selected != null && _selected! < days.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '${iuiString(days[_selected!]['date'])}  ·  ${IuiFormat.unit(iuiAsFiniteDouble(days[_selected!]['value'] ?? days[_selected!]['count']) ?? 0, unit)}',
              style: IuiTokens.metaStyle(context, color: scheme.onSurface),
            ),
          ),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (var i = 0; i < days.length; i++)
              () {
                final v = (iuiAsFiniteDouble(days[i]['value'] ?? days[i]['count']) ?? 0)
                    .clamp(0, maxVal);
                final frac = v / maxVal;
                return GestureDetector(
                  onTap: () => setState(() => _selected = i),
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: v <= 0
                          ? IuiTokens.softSurface(scheme)
                          : accent.withValues(alpha: 0.22 + frac * 0.72),
                      borderRadius: BorderRadius.circular(3),
                      border: _selected == i
                          ? Border.all(color: scheme.onSurface, width: 1.4)
                          : null,
                    ),
                  ),
                );
              }(),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '${mozeT(context, 'Total active days', '活跃天数')}: ${days.where((d) => (iuiAsFiniteDouble(d['value'] ?? d['count']) ?? 0) > 0).length} / ${days.length}',
          style: IuiTokens.metaStyle(context),
        ),
      ],
    );
  }
}
