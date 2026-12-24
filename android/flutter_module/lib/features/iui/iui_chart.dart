import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

typedef _ChartPoint = ({double? x, double? y});

class _PreparedSeries {
  const _PreparedSeries({
    required this.index,
    required this.name,
    required this.type,
    required this.points,
    required this.color,
    this.target,
    this.rightAxis = false,
  });

  final int index;
  final String name;
  final String type;
  final List<_ChartPoint> points;
  final Color color;
  final String? target;
  final bool rightAxis;
}

class IuiChartView extends StatefulWidget {
  const IuiChartView({
    required this.root,
    this.sliderValues = const {},
    this.onSliderChanged,
    super.key,
  });

  final Map<String, Object?> root;
  final Map<String, double> sliderValues;
  final void Function(String id, double value)? onSliderChanged;

  @override
  State<IuiChartView> createState() => _IuiChartViewState();
}

class _IuiChartViewState extends State<IuiChartView> {
  final Set<int> _hiddenSeries = <int>{};
  int? _selectedSlot;
  int? _selectedSlice;
  ({int seriesIndex, int pointIndex, double x, double y})? _selectedScatter;
  bool _showDataTable = false;

  static String _normType(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'line':
      case 'lines':
        return 'line';
      case 'area':
      case 'stacked-area':
        return 'area';
      case 'stacked-bar':
      case 'stacked':
        return 'bar';
      case 'pie':
        return 'pie';
      case 'donut':
      case 'doughnut':
      case 'ring':
        return 'donut';
      case 'scatter':
      case 'point':
      case 'points':
        return 'scatter';
      default:
        return 'bar';
    }
  }

  List<Color> _palette(ColorScheme scheme) => IuiTokens.dataPalette(scheme);

  List<_PreparedSeries> _prepareSeries(
      BuildContext context, List<Map<String, Object?>> rawSeries) {
    final scheme = Theme.of(context).colorScheme;
    final palette = _palette(scheme);
    final sliders = iuiMapList(widget.root['sliders'], stringKey: 'label');
    final defaultType = _normType('${widget.root['type'] ?? 'bar'}');

    final prepared = <_PreparedSeries>[];
    for (var i = 0; i < rawSeries.length; i++) {
      final s = rawSeries[i];
      final type = _normType('${s['type'] ?? defaultType}');
      final name =
          '${s['name'] ?? mozeT(context, 'Series ${i + 1}', '系列 ${i + 1}')}';
      final target = s['target']?.toString().trim();

      var factor = 1.0;
      if (sliders.isNotEmpty && type != 'scatter') {
        for (var si = 0; si < sliders.length; si++) {
          final slider = sliders[si];
          final sid = '${slider['id'] ?? 'v$si'}';
          final sTarget = slider['target']?.toString().trim();
          if (sTarget == null ||
              sTarget.isEmpty ||
              sTarget == (target?.isNotEmpty == true ? target : name)) {
            final min = iuiAsFiniteDouble(slider['min']) ?? 0;
            final val = widget.sliderValues[sid] ??
                iuiAsFiniteDouble(slider['value']) ??
                min;
            factor *= val;
          }
        }
      }

      final rawData = s['data'] as List? ?? const [];
      final points = <_ChartPoint>[];
      for (final entry in rawData) {
        if (entry == null) {
          points.add((x: null, y: null));
        } else if (entry is List && entry.length >= 2) {
          final x = iuiAsFiniteDouble(entry[0]);
          final y = iuiAsFiniteDouble(entry[1]);
          points.add((x: x, y: y != null ? y * factor : null));
        } else {
          final y = iuiAsFiniteDouble(entry);
          points.add((x: null, y: y != null ? y * factor : null));
        }
      }
      prepared.add(_PreparedSeries(
        index: i,
        name: name,
        type: type,
        points: points,
        color: palette[i % palette.length],
        target: target,
        rightAxis: '${s['axis'] ?? s['yAxis'] ?? ''}'.trim().toLowerCase() ==
            'right',
      ));
    }
    return prepared;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rawSeries = iuiMapList(widget.root['series'], stringKey: 'name');
    final labels =
        (widget.root['labels'] as List?)?.map((e) => '$e').toList() ??
            const <String>[];
    final invalidCount =
        (widget.root['_invalidPointCount'] as num?)?.toInt() ?? 0;
    final sliders = iuiMapList(widget.root['sliders'], stringKey: 'label');

    if (rawSeries.isEmpty) {
      return _emptyState(
        context,
        mozeT(context, 'No chart series available.', '暂无可绘制的图表数据。'),
      );
    }

    final allSeries = _prepareSeries(context, rawSeries);
    final activeSeries = [
      for (final s in allSeries)
        if (!_hiddenSeries.contains(s.index)) s,
    ];

    final isRadial = allSeries.isNotEmpty &&
        allSeries.every((s) => s.type == 'pie' || s.type == 'donut');
    final isScatter = !isRadial &&
        activeSeries.isNotEmpty &&
        activeSeries.every((s) => s.type == 'scatter');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sliders.isNotEmpty) ...[
          _buildSliders(context, sliders),
          const SizedBox(height: 6),
        ],
        if (isRadial)
          _buildRadialChart(context, allSeries, activeSeries, labels)
        else if (isScatter)
          _buildScatterChart(context, allSeries, activeSeries, labels)
        else
          _buildCartesianChart(context, allSeries, activeSeries, labels),
        if (invalidCount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              mozeT(
                context,
                '$invalidCount missing or non-numeric point(s) skipped.',
                '已跳过 $invalidCount 个缺失或非数值数据点。',
              ),
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (!isRadial && allSeries.length > 1) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final s in allSeries)
                IuiQuietChip(
                  dense: true,
                  dotColor: s.color,
                  label: s.name,
                  selected: !_hiddenSeries.contains(s.index),
                  onTap: () => setState(() {
                    if (_hiddenSeries.contains(s.index)) {
                      _hiddenSeries.remove(s.index);
                    } else {
                      _hiddenSeries.add(s.index);
                    }
                    _selectedScatter = null;
                  }),
                ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('iui-chart-table-toggle'),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => setState(() => _showDataTable = !_showDataTable),
            icon: AppIcon(
              _showDataTable ? Icons.table_rows : Icons.table_rows_outlined,
              size: 16,
            ),
            label: Text(
              _showDataTable
                  ? mozeT(context, 'Hide data table', '收起数值列表')
                  : mozeT(context, 'Data table', '数值列表'),
            ),
          ),
        ),
        if (_showDataTable)
          _buildAccessibleTable(context, activeSeries, labels, isScatter),
      ],
    );
  }

  Widget _buildSliders(
      BuildContext context, List<Map<String, Object?>> sliders) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sliders.length; i++)
          Builder(builder: (context) {
            final s = sliders[i];
            final id = '${s['id'] ?? 'v$i'}';
            final min = iuiAsFiniteDouble(s['min']) ?? 0;
            final rawMax = iuiAsFiniteDouble(s['max']) ?? 1;
            final max = rawMax > min ? rawMax : min + 1;
            final step = iuiAsFiniteDouble(s['step']);
            final value = (widget.sliderValues[id] ??
                    iuiAsFiniteDouble(s['value']) ??
                    min)
                .clamp(min, max)
                .toDouble();
            final unit = '${s['unit'] ?? ''}'.trim();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${s['label'] ?? id}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Text(
                      '${iuiFormatNumber(value)}${unit.isEmpty ? '' : ' $unit'}',
                      style: Theme.of(context)
                          .textTheme
                          .labelMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                SliderTheme(
                  data: IuiTokens.sliderTheme(context),
                  child: Slider(
                    min: min,
                    max: max,
                    divisions: (step != null &&
                            step > 0 &&
                            ((max - min) / step).round() >= 1 &&
                            ((max - min) / step).round() <= 500)
                        ? ((max - min) / step).round()
                        : null,
                    value: value,
                    onChanged: (next) => widget.onSliderChanged?.call(id, next),
                  ),
                ),
              ],
            );
          }),
      ],
    );
  }

  Widget _emptyState(BuildContext context, String message) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        message,
        style: Theme.of(context)
            .textTheme
            .bodyMedium
            ?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }

  // ----------------------------------------------------------------- Radial
  Widget _buildRadialChart(
    BuildContext context,
    List<_PreparedSeries> allSeries,
    List<_PreparedSeries> activeSeries,
    List<String> labels,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final palette = _palette(scheme);
    final isDonut = allSeries.first.type == 'donut';

    // Build slices: either multiple single-value series without labels, or the first active series.
    final slices = <({String label, double? value, Color color})>[];
    if (labels.isEmpty &&
        allSeries.length > 1 &&
        allSeries.every((s) => s.points.length == 1)) {
      for (var i = 0; i < allSeries.length; i++) {
        slices.add((
          label: allSeries[i].name,
          value: allSeries[i].points.first.y,
          color: palette[i % palette.length],
        ));
      }
    } else {
      final src = activeSeries.isNotEmpty ? activeSeries.first : allSeries.first;
      final count = math.max(labels.length, src.points.length);
      for (var i = 0; i < count; i++) {
        final label = i < labels.length && labels[i].trim().isNotEmpty
            ? labels[i]
            : '${i + 1}';
        final v = i < src.points.length ? src.points[i].y : null;
        slices.add((
          label: label,
          value: v,
          color: palette[i % palette.length],
        ));
      }
    }

    final finiteValues =
        slices.map((s) => s.value).whereType<double>().toList();
    if (finiteValues.isEmpty) {
      return _emptyState(
        context,
        mozeT(context, 'No valid values to plot.', '没有可绘制的有效数值。'),
      );
    }

    final hasNegative = finiteValues.any((v) => v < 0);
    if (hasNegative) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                AppIcon(Icons.info_outline, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    mozeT(
                      context,
                      'Pie and donut charts cannot represent negative values accurately. View the data table below.',
                      '饼图与环形图无法准确表达负值，请参考下方数值列表。',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _buildAccessibleTable(context, allSeries, labels, false),
        ],
      );
    }

    final total = finiteValues.fold<double>(0, (sum, v) => sum + v);
    if (total <= 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _emptyState(
            context,
            mozeT(
              context,
              'All values are zero — no proportional slices to display.',
              '数值全为 0，暂无占比分段可显示。',
            ),
          ),
          _buildAccessibleTable(context, allSeries, labels, false),
        ],
      );
    }

    final selected = (_selectedSlice != null &&
            _selectedSlice! >= 0 &&
            _selectedSlice! < slices.length)
        ? _selectedSlice
        : null;

    final semanticsDesc = [
      for (final s in slices)
        if (s.value != null)
          '${s.label}: ${iuiFormatNumber(s.value!)} (${(s.value! / total * 100).toStringAsFixed(1)}%)'
    ].join(', ');

    return Semantics(
      label: semanticsDesc,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final diameter = math.min(
                  190.0,
                  math.max(130.0, constraints.maxWidth * 0.62),
                );
                return GestureDetector(
                  onTapUp: (details) {
                    final hit = _hitTestRadialSlice(
                      details.localPosition,
                      Size.square(diameter),
                      slices,
                      total,
                      isDonut,
                    );
                    setState(() {
                      _selectedSlice = (_selectedSlice == hit) ? null : hit;
                    });
                  },
                  child: SizedBox(
                    width: diameter,
                    height: diameter,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        CustomPaint(
                          size: Size.square(diameter),
                          painter: _RadialChartPainter(
                            slices: slices,
                            total: total,
                            isDonut: isDonut,
                            selectedIndex: selected,
                            dividerColor: scheme.surface,
                          ),
                        ),
                        if (isDonut)
                          SizedBox(
                            width: diameter * 0.50,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  selected != null
                                      ? slices[selected].label
                                      : mozeT(context, 'Total', '合计'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                                Text(
                                  selected != null &&
                                          slices[selected].value != null
                                      ? iuiFormatNumber(slices[selected].value!)
                                      : iuiFormatNumber(total),
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                if (selected != null &&
                                    slices[selected].value != null)
                                  Text(
                                    '${(slices[selected].value! / total * 100).toStringAsFixed(1)}%',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(color: scheme.primary),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < slices.length; i++)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(
                  () => _selectedSlice = (_selectedSlice == i) ? null : i),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: selected == i
                      ? scheme.primaryContainer.withValues(alpha: 0.32)
                      : null,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: slices[i].color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        slices[i].label,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontWeight:
                                  selected == i ? FontWeight.w700 : null,
                            ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      slices[i].value == null
                          ? '—'
                          : '${iuiFormatNumber(slices[i].value!)}  (${(slices[i].value! / total * 100).toStringAsFixed(1)}%)',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  int? _hitTestRadialSlice(
    Offset pos,
    Size size,
    List<({String label, double? value, Color color})> slices,
    double total,
    bool isDonut,
  ) {
    final center = Offset(size.width / 2, size.height / 2);
    final delta = pos - center;
    final dist = delta.distance;
    final outerR = size.width / 2 - 4;
    final innerR = isDonut ? outerR * 0.56 : 0.0;
    if (dist < innerR || dist > outerR) return null;
    var angle = math.atan2(delta.dy, delta.dx) + math.pi / 2;
    if (angle < 0) angle += math.pi * 2;
    var acc = 0.0;
    for (var i = 0; i < slices.length; i++) {
      final v = slices[i].value;
      if (v == null || v <= 0) continue;
      final sweep = (v / total) * math.pi * 2;
      if (angle >= acc && angle <= acc + sweep) return i;
      acc += sweep;
    }
    return null;
  }

  // ---------------------------------------------------------------- Scatter
  Widget _buildScatterChart(
    BuildContext context,
    List<_PreparedSeries> allSeries,
    List<_PreparedSeries> activeSeries,
    List<String> labels,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final coords =
        <({int seriesIndex, int pointIndex, double x, double y, Color color, String seriesName})>[];
    for (final s in activeSeries) {
      for (var i = 0; i < s.points.length; i++) {
        final pt = s.points[i];
        if (pt.y == null) continue;
        final x = pt.x ?? i.toDouble();
        coords.add((
          seriesIndex: s.index,
          pointIndex: i,
          x: x,
          y: pt.y!,
          color: s.color,
          seriesName: s.name,
        ));
      }
    }
    if (coords.isEmpty) {
      return _emptyState(
        context,
        mozeT(context, 'No valid scatter points.', '暂无有效的散点数据。'),
      );
    }

    var xMin = coords.map((c) => c.x).reduce(math.min);
    var xMax = coords.map((c) => c.x).reduce(math.max);
    var yMin = coords.map((c) => c.y).reduce(math.min);
    var yMax = coords.map((c) => c.y).reduce(math.max);
    if ((xMax - xMin).abs() < 1e-6) {
      xMin -= 1;
      xMax += 1;
    } else {
      final px = (xMax - xMin) * 0.1;
      xMin -= px;
      xMax += px;
    }
    if ((yMax - yMin).abs() < 1e-6) {
      yMin -= 1;
      yMax += 1;
    } else {
      final py = (yMax - yMin) * 0.12;
      yMin -= py;
      yMax += py;
    }

    final sel = _selectedScatter;
    final readout = sel == null
        ? Text(
            mozeT(context, 'Tap a point to inspect (x, y)', '点击或滑动散点查看 (x, y) 读数'),
            style: Theme.of(context)
                .textTheme
                .labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          )
        : Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                '${allSeries[sel.seriesIndex].name}'
                '${sel.pointIndex < labels.length ? ' · ${labels[sel.pointIndex]}' : ''}',
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              Text(
                '(${iuiFormatNumber(sel.x)}, ${iuiFormatNumber(sel.y)})',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: allSeries[sel.seriesIndex].color,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          );

    const padLeft = 44.0;
    const padRight = 14.0;
    const padTop = 12.0;
    const padBottom = 26.0;
    const chartHeight = 196.0;

    void pickNearest(Offset local, double width) {
      final plot = Rect.fromLTRB(
        padLeft,
        padTop,
        math.max(padLeft + 10, width - padRight),
        chartHeight - padBottom,
      );
      final xSpan = math.max(1e-9, xMax - xMin);
      final ySpan = math.max(1e-9, yMax - yMin);
      var bestDist = double.infinity;
      ({int seriesIndex, int pointIndex, double x, double y})? best;
      for (final c in coords) {
        final px = plot.left + ((c.x - xMin) / xSpan) * plot.width;
        final py = plot.bottom - ((c.y - yMin) / ySpan) * plot.height;
        final d = (Offset(px, py) - local).distance;
        if (d < bestDist) {
          bestDist = d;
          best = (
            seriesIndex: c.seriesIndex,
            pointIndex: c.pointIndex,
            x: c.x,
            y: c.y,
          );
        }
      }
      if (best != null && mounted) {
        setState(() => _selectedScatter = best);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.only(bottom: 6), child: readout),
        LayoutBuilder(
          builder: (context, constraints) {
            final width =
                constraints.maxWidth.isFinite && constraints.maxWidth > 0
                    ? constraints.maxWidth
                    : 300.0;
            return Semantics(
              label:
                  'Scatter chart with ${coords.length} points, x from ${iuiFormatNumber(xMin)} to ${iuiFormatNumber(xMax)}, y from ${iuiFormatNumber(yMin)} to ${iuiFormatNumber(yMax)}',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => pickNearest(d.localPosition, width),
                onHorizontalDragUpdate: (d) =>
                    pickNearest(d.localPosition, width),
                child: SizedBox(
                  height: chartHeight,
                  width: width,
                  child: CustomPaint(
                    painter: _ScatterChartPainter(
                      coords: coords,
                      xMin: xMin,
                      xMax: xMax,
                      yMin: yMin,
                      yMax: yMax,
                      selected: sel,
                      gridColor: scheme.outlineVariant.withValues(alpha: 0.45),
                      axisColor: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      labelStyle: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant) ??
                          const TextStyle(fontSize: 10),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  // ------------------------------------------------------------- Cartesian
  Widget _buildCartesianChart(
    BuildContext context,
    List<_PreparedSeries> allSeries,
    List<_PreparedSeries> activeSeries,
    List<String> labels,
  ) {
    final scheme = Theme.of(context).colorScheme;
    if (activeSeries.isEmpty) {
      return _emptyState(
        context,
        mozeT(
          context,
          'All series hidden — tap a legend pill below to show.',
          '已隐藏全部系列，点击下方图例即可恢复显示。',
        ),
      );
    }

    final pointCount = activeSeries.fold<int>(
        0, (count, s) => math.max(count, s.points.length));
    final slots = math.max(labels.length, pointCount);
    if (slots == 0) {
      return _emptyState(
        context,
        mozeT(context, 'No chart data points.', '暂无可绘制的数据点。'),
      );
    }

    final rawRootType = '${widget.root['type'] ?? ''}'.trim().toLowerCase();
    final isStacked = widget.root['stacked'] == true ||
        rawRootType == 'stacked-bar' ||
        rawRootType == 'stacked';
    final rightSeries = [
      for (final s in activeSeries)
        if (s.rightAxis) s,
    ];
    final leftSeries = [
      for (final s in activeSeries)
        if (!s.rightAxis) s,
    ];
    final hasDualAxis = rightSeries.isNotEmpty && leftSeries.isNotEmpty && !isStacked;

    List<double> valuesForRange(List<_PreparedSeries> group, {required bool stacked}) {
      if (!stacked) {
        return [
          for (final s in group)
            for (final p in s.points)
              if (p.y != null) p.y!,
        ];
      }
      final vals = <double>[];
      final barGroup = [for (final s in group) if (s.type == 'bar') s];
      for (var i = 0; i < slots; i++) {
        var pos = 0.0;
        var neg = 0.0;
        for (final s in barGroup) {
          final v = i < s.points.length ? s.points[i].y : null;
          if (v == null) continue;
          if (v >= 0) {
            pos += v;
          } else {
            neg += v;
          }
        }
        vals.add(pos);
        vals.add(neg);
      }
      for (final s in group) {
        if (s.type == 'bar') continue;
        for (final p in s.points) {
          if (p.y != null) vals.add(p.y!);
        }
      }
      return vals;
    }

    final leftValues = valuesForRange(hasDualAxis ? leftSeries : activeSeries,
        stacked: isStacked);
    final rightValues = hasDualAxis
        ? valuesForRange(rightSeries, stacked: false)
        : const <double>[];

    if (leftValues.isEmpty && rightValues.isEmpty) {
      return _emptyState(
        context,
        mozeT(context, 'No finite numeric values to plot.', '没有有效的数值数据。'),
      );
    }

    final allZero =
        leftValues.every((v) => v == 0) && rightValues.every((v) => v == 0);
    final rawMin = leftValues.isEmpty ? 0.0 : math.min(0.0, leftValues.reduce(math.min));
    final rawMax = leftValues.isEmpty ? 1.0 : math.max(0.0, leftValues.reduce(math.max));
    final ticks = IuiFormat.niceTicks(
        rawMin, (rawMax - rawMin).abs() < 1e-9 ? rawMin + 1 : rawMax,
        target: 4);
    final minValue = ticks.first;
    final maxValue = ticks.last;

    double? rightMin;
    double? rightMax;
    if (hasDualAxis && rightValues.isNotEmpty) {
      final rrMin = math.min(0.0, rightValues.reduce(math.min));
      final rrMax = math.max(0.0, rightValues.reduce(math.max));
      final rTicks = IuiFormat.niceTicks(
          rrMin, (rrMax - rrMin).abs() < 1e-9 ? rrMin + 1 : rrMax,
          target: 4);
      rightMin = rTicks.first;
      rightMax = rTicks.last;
    }

    final selectedIdx = (_selectedSlot != null &&
            _selectedSlot! >= 0 &&
            _selectedSlot! < slots)
        ? _selectedSlot!
        : null;

    const yAxisWidth = 44.0;
    const plotHeight = 168.0;
    const topPad = 10.0;
    const bottomPad = 8.0;
    const hPad = 10.0;

    Widget readoutBanner() {
      if (selectedIdx == null) {
        return Text(
          allZero
              ? mozeT(context, 'All values are 0 · Tap chart to inspect',
                  '数值全为 0 · 点击图表可查看明细')
              : mozeT(context, 'Tap or drag across chart to inspect values',
                  '点击或左右滑动图表查看对应读数'),
          style: Theme.of(context)
              .textTheme
              .labelSmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        );
      }
      final catLabel = selectedIdx < labels.length &&
              labels[selectedIdx].trim().isNotEmpty
          ? labels[selectedIdx]
          : '#${selectedIdx + 1}';
      return Wrap(
        spacing: 10,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            catLabel,
            style: Theme.of(context)
                .textTheme
                .labelMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          for (final s in activeSeries)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: s.color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  '${s.name}: ${selectedIdx < s.points.length && s.points[selectedIdx].y != null ? iuiFormatNumber(s.points[selectedIdx].y!) : '—'}',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
        ],
      );
    }

    final labelStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ) ??
        const TextStyle(fontSize: 10);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: readoutBanner(),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth =
                constraints.maxWidth.isFinite && constraints.maxWidth > 0
                    ? constraints.maxWidth
                    : 300.0;
            final availablePlotW =
                math.max(120.0, maxWidth - yAxisWidth - (hasDualAxis ? yAxisWidth : 0));
            final plotAreaWidth =
                math.max(availablePlotW, slots * 58.0 + hPad * 2);
            final slotWidth = (plotAreaWidth - hPad * 2) / slots;

            void updateSlot(Offset local) {
              final rel = ((local.dx - hPad) / math.max(1.0, slotWidth)).floor();
              final clamped = rel.clamp(0, slots - 1);
              if (clamped != _selectedSlot) {
                setState(() => _selectedSlot = clamped);
              }
            }

            final semanticsList = [
              for (var i = 0; i < slots; i++)
                '${i < labels.length ? labels[i] : '#${i + 1}'}: ${[
                      for (final s in activeSeries)
                        '${s.name} ${i < s.points.length && s.points[i].y != null ? iuiFormatNumber(s.points[i].y!) : 'missing'}'
                    ].join(' / ')}'
            ].join('; ');

            return Semantics(
              label: semanticsList,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: yAxisWidth,
                    height: plotHeight,
                    child: CustomPaint(
                      painter: _YAxisPainter(
                        minValue: minValue,
                        maxValue: maxValue,
                        ticks: ticks,
                        topPad: topPad,
                        bottomPad: bottomPad,
                        labelStyle: labelStyle,
                      ),
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: plotAreaWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapDown: (d) => updateSlot(d.localPosition),
                              onHorizontalDragDown: (d) =>
                                  updateSlot(d.localPosition),
                              onHorizontalDragUpdate: (d) =>
                                  updateSlot(d.localPosition),
                              child: SizedBox(
                                height: plotHeight,
                                width: plotAreaWidth,
                                child: CustomPaint(
                                  painter: _CartesianChartPainter(
                                    series: activeSeries,
                                    slots: slots,
                                    minValue: minValue,
                                    maxValue: maxValue,
                                    yTicks: ticks,
                                    rightMin: rightMin,
                                    rightMax: rightMax,
                                    stacked: isStacked,
                                    topPad: topPad,
                                    bottomPad: bottomPad,
                                    hPad: hPad,
                                    selectedSlot: selectedIdx,
                                    gridColor: scheme.outlineVariant
                                        .withValues(alpha: 0.42),
                                    zeroAxisColor: scheme.onSurfaceVariant
                                        .withValues(alpha: 0.68),
                                    highlightColor:
                                        scheme.primary.withValues(alpha: 0.10),
                                  ),
                                ),
                              ),
                            ),
                            if (labels.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: hPad),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (var i = 0; i < slots; i++)
                                      SizedBox(
                                        width: slotWidth,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 2),
                                          child: Text(
                                            i < labels.length ? labels[i] : '',
                                            textAlign: TextAlign.center,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: labelStyle.copyWith(
                                              fontWeight: selectedIdx == i
                                                  ? FontWeight.w700
                                                  : null,
                                              color: selectedIdx == i
                                                  ? scheme.primary
                                                  : scheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (hasDualAxis && rightMin != null && rightMax != null)
                    SizedBox(
                      width: yAxisWidth,
                      height: plotHeight,
                      child: CustomPaint(
                        painter: _YAxisPainter(
                          minValue: rightMin,
                          maxValue: rightMax,
                          topPad: topPad,
                          bottomPad: bottomPad,
                          alignRight: false,
                          labelStyle: labelStyle.copyWith(
                              color: rightSeries.first.color),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildAccessibleTable(
    BuildContext context,
    List<_PreparedSeries> series,
    List<String> labels,
    bool isScatter,
  ) {
    final scheme = Theme.of(context).colorScheme;
    if (series.isEmpty) return const SizedBox.shrink();
    final maxCount = math.max(
      labels.length,
      series.fold<int>(0, (n, s) => math.max(n, s.points.length)),
    );
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < maxCount; i++) ...[
            if (i > 0) Divider(height: 10, color: scheme.outlineVariant.withValues(alpha: 0.3)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 4,
                  child: Text(
                    i < labels.length && labels[i].trim().isNotEmpty
                        ? labels[i]
                        : '#${i + 1}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final s in series)
                        if (i < s.points.length)
                          Text(
                            series.length > 1
                                ? '${s.name}: ${_formatPoint(s.points[i], isScatter)}'
                                : _formatPoint(s.points[i], isScatter),
                            textAlign: TextAlign.end,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _formatPoint(_ChartPoint pt, bool isScatter) {
    if (pt.y == null) return '—';
    if (isScatter && pt.x != null) {
      return '(${iuiFormatNumber(pt.x!)}, ${iuiFormatNumber(pt.y!)})';
    }
    return iuiFormatNumber(pt.y!);
  }
}

class _YAxisPainter extends CustomPainter {
  const _YAxisPainter({
    required this.minValue,
    required this.maxValue,
    required this.topPad,
    required this.bottomPad,
    required this.labelStyle,
    this.ticks,
    this.alignRight = true,
  });

  final double minValue;
  final double maxValue;
  final List<double>? ticks;
  final double topPad;
  final double bottomPad;
  final TextStyle labelStyle;
  final bool alignRight;

  @override
  void paint(Canvas canvas, Size size) {
    final plotHeight = math.max(10.0, size.height - topPad - bottomPad);
    final range = math.max(1e-9, maxValue - minValue);
    final candidates = ticks ?? IuiFormat.niceTicks(minValue, maxValue, target: 4);
    final placedYs = <double>[];
    for (final v in candidates) {
      final y = topPad + (1.0 - (v - minValue) / range) * plotHeight;
      final tp = TextPainter(
        text: TextSpan(text: _shortTick(v), style: labelStyle),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: size.width - 4);
      final dy = (y - tp.height / 2).clamp(0.0, size.height - tp.height);
      if (placedYs.any((prev) => (prev - dy).abs() < tp.height + 2)) continue;
      placedYs.add(dy);
      final dx = alignRight ? size.width - tp.width - 4 : 4.0;
      tp.paint(canvas, Offset(dx, dy));
    }
  }

  String _shortTick(double v) {
    if (v.abs() < 1e-6) return '0';
    if (v.abs() >= 1000000) {
      final s = (v / 1000000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
      return '${s}M';
    }
    if (v.abs() >= 1000) {
      final s = (v / 1000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
      return '${s}k';
    }
    return iuiFormatNumber(v, maxDecimals: 1);
  }

  @override
  bool shouldRepaint(covariant _YAxisPainter old) =>
      old.minValue != minValue ||
      old.maxValue != maxValue ||
      old.labelStyle != labelStyle;
}

class _CartesianChartPainter extends CustomPainter {
  const _CartesianChartPainter({
    required this.series,
    required this.slots,
    required this.minValue,
    required this.maxValue,
    required this.topPad,
    required this.bottomPad,
    required this.hPad,
    required this.selectedSlot,
    required this.gridColor,
    required this.zeroAxisColor,
    required this.highlightColor,
    this.yTicks,
    this.rightMin,
    this.rightMax,
    this.stacked = false,
  });

  final List<_PreparedSeries> series;
  final int slots;
  final double minValue;
  final double maxValue;
  final List<double>? yTicks;
  final double? rightMin;
  final double? rightMax;
  final bool stacked;
  final double topPad;
  final double bottomPad;
  final double hPad;
  final int? selectedSlot;
  final Color gridColor;
  final Color zeroAxisColor;
  final Color highlightColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (series.isEmpty || slots == 0) return;
    final plot = Rect.fromLTRB(
      hPad,
      topPad,
      math.max(hPad + 10, size.width - hPad),
      math.max(topPad + 10, size.height - bottomPad),
    );
    final range = math.max(1e-9, maxValue - minValue);
    double yFor(double v) =>
        plot.bottom - ((v - minValue) / range) * plot.height;
    double yForSeries(_PreparedSeries s, double v) {
      if (s.rightAxis && rightMin != null && rightMax != null) {
        final rr = math.max(1e-9, rightMax! - rightMin!);
        return plot.bottom - ((v - rightMin!) / rr) * plot.height;
      }
      return yFor(v);
    }
    final zeroY = yFor(0).clamp(plot.top, plot.bottom);

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    final gridValues = yTicks ?? IuiFormat.niceTicks(minValue, maxValue, target: 4);
    for (final v in gridValues) {
      final gy = yFor(v);
      if (gy < plot.top - 1 || gy > plot.bottom + 1) continue;
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), gridPaint);
    }
    canvas.drawLine(
      Offset(plot.left, zeroY),
      Offset(plot.right, zeroY),
      Paint()
        ..color = zeroAxisColor
        ..strokeWidth = 1.2,
    );

    final slotW = plot.width / slots;
    if (selectedSlot != null && selectedSlot! >= 0 && selectedSlot! < slots) {
      final sx = plot.left + slotW * selectedSlot!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(sx + 2, plot.top, math.max(4.0, slotW - 4), plot.height),
          const Radius.circular(6),
        ),
        Paint()..color = highlightColor,
      );
    }

    final barSeries = [
      for (final s in series)
        if (s.type == 'bar') s,
    ];

    // Draw areas first, then bars, then lines/scatters so strokes stay crisp.
    for (final s in series) {
      if (s.type != 'area') continue;
      _paintLineOrArea(
          canvas, s, slotW, plot, (v) => yForSeries(s, v), zeroY,
          fillArea: true);
    }
    if (barSeries.isNotEmpty) {
      if (stacked) {
        final barW = math.min(slotW * 0.56, 36.0);
        for (var i = 0; i < slots; i++) {
          var posBase = 0.0;
          var negBase = 0.0;
          final cx = plot.left + slotW * (i + 0.5);
          for (var b = 0; b < barSeries.length; b++) {
            final s = barSeries[b];
            final v = i < s.points.length ? s.points[i].y : null;
            if (v == null || v == 0) continue;
            final startVal = v > 0 ? posBase : negBase;
            final endVal = startVal + v;
            if (v > 0) {
              posBase = endVal;
            } else {
              negBase = endVal;
            }
            final top = math.min(yFor(startVal), yFor(endVal));
            final bot = math.max(yFor(startVal), yFor(endVal));
            final r = b == barSeries.length - 1 ? 3.5 : 1.0;
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTRB(cx - barW / 2, top, cx + barW / 2,
                    math.max(top + 1.0, bot)),
                Radius.circular(r),
              ),
              Paint()..color = s.color,
            );
          }
        }
      } else {
        final barCount = barSeries.length;
        final groupW = math.min(slotW * 0.72, barCount * 26.0);
        final singleW = math.max(3.0, groupW / barCount);
        for (var b = 0; b < barCount; b++) {
          final s = barSeries[b];
          final paint = Paint()..color = s.color;
          for (var i = 0; i < s.points.length && i < slots; i++) {
            final v = s.points[i].y;
            if (v == null) continue;
            final cx = plot.left + slotW * (i + 0.5);
            final bx = cx + (b - (barCount - 1) / 2) * singleW - singleW * 0.44;
            final y = yForSeries(s, v);
            final top = math.min(y, zeroY);
            final bot = math.max(y, zeroY);
            if ((bot - top) < 1.5 && v != 0) {
              canvas.drawRect(
                Rect.fromLTWH(bx, v > 0 ? zeroY - 1.5 : zeroY, singleW * 0.88, 1.5),
                paint,
              );
            } else {
              canvas.drawRRect(
                RRect.fromRectAndRadius(
                  Rect.fromLTRB(bx, top, bx + singleW * 0.88, bot),
                  const Radius.circular(3.5),
                ),
                paint,
              );
            }
          }
        }
      }
    }
    for (final s in series) {
      if (s.type == 'line') {
        _paintLineOrArea(
            canvas, s, slotW, plot, (v) => yForSeries(s, v), zeroY,
            fillArea: false);
      } else if (s.type == 'scatter') {
        final paint = Paint()..color = s.color;
        for (var i = 0; i < s.points.length && i < slots; i++) {
          final v = s.points[i].y;
          if (v == null) continue;
          final cx = plot.left + slotW * (i + 0.5);
          canvas.drawCircle(Offset(cx, yForSeries(s, v)), 4.5, paint);
        }
      }
    }
  }

  void _paintLineOrArea(
    Canvas canvas,
    _PreparedSeries s,
    double slotW,
    Rect plot,
    double Function(double) yFor,
    double zeroY, {
    required bool fillArea,
  }) {
    final stroke = Paint()
      ..color = s.color
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final fillPaint = Paint()
      ..color = s.color.withValues(alpha: 0.18)
      ..style = PaintingStyle.fill;

    var segment = <Offset>[];
    void flush() {
      if (segment.isEmpty) return;
      if (fillArea && segment.length >= 2) {
        final area = Path()..moveTo(segment.first.dx, zeroY);
        for (final p in segment) {
          area.lineTo(p.dx, p.dy);
        }
        area.lineTo(segment.last.dx, zeroY);
        area.close();
        canvas.drawPath(area, fillPaint);
      }
      if (segment.length >= 2) {
        final line = Path()..moveTo(segment.first.dx, segment.first.dy);
        for (final p in segment.skip(1)) {
          line.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(line, stroke);
      }
      for (final p in segment) {
        canvas.drawCircle(p, 3.5, Paint()..color = s.color);
      }
      segment = <Offset>[];
    }

    for (var i = 0; i < s.points.length && i < slots; i++) {
      final v = s.points[i].y;
      if (v == null) {
        flush();
        continue;
      }
      final x = plot.left + slotW * (i + 0.5);
      segment.add(Offset(x, yFor(v)));
    }
    flush();
  }

  @override
  bool shouldRepaint(covariant _CartesianChartPainter old) =>
      old.series != series ||
      old.slots != slots ||
      old.minValue != minValue ||
      old.maxValue != maxValue ||
      old.rightMin != rightMin ||
      old.rightMax != rightMax ||
      old.stacked != stacked ||
      old.selectedSlot != selectedSlot ||
      old.gridColor != gridColor;
}

class _RadialChartPainter extends CustomPainter {
  const _RadialChartPainter({
    required this.slices,
    required this.total,
    required this.isDonut,
    required this.selectedIndex,
    required this.dividerColor,
  });

  final List<({String label, double? value, Color color})> slices;
  final double total;
  final bool isDonut;
  final int? selectedIndex;
  final Color dividerColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (total <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = size.width / 2 - 8;
    var startAngle = -math.pi / 2;
    final strokeDivider = Paint()
      ..color = dividerColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    for (var i = 0; i < slices.length; i++) {
      final v = slices[i].value;
      if (v == null || v <= 0) continue;
      final sweep = (v / total) * math.pi * 2;
      final isSel = selectedIndex == i;
      final radius = isSel ? baseRadius + 4 : baseRadius;
      final rect = Rect.fromCircle(center: center, radius: radius);

      if (isDonut) {
        final ringW = radius * 0.36;
        final midR = radius - ringW / 2;
        final donutRect = Rect.fromCircle(center: center, radius: midR);
        canvas.drawArc(
          donutRect,
          startAngle,
          sweep,
          false,
          Paint()
            ..color = slices[i].color
            ..style = PaintingStyle.stroke
            ..strokeWidth = ringW,
        );
      } else {
        canvas.drawArc(
          rect,
          startAngle,
          sweep,
          true,
          Paint()..color = slices[i].color,
        );
        if (slices.where((s) => (s.value ?? 0) > 0).length > 1) {
          canvas.drawArc(rect, startAngle, sweep, true, strokeDivider);
        }
      }
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _RadialChartPainter old) =>
      old.slices != slices ||
      old.total != total ||
      old.isDonut != isDonut ||
      old.selectedIndex != selectedIndex;
}

class _ScatterChartPainter extends CustomPainter {
  const _ScatterChartPainter({
    required this.coords,
    required this.xMin,
    required this.xMax,
    required this.yMin,
    required this.yMax,
    required this.selected,
    required this.gridColor,
    required this.axisColor,
    required this.labelStyle,
  });

  final List<
      ({
        int seriesIndex,
        int pointIndex,
        double x,
        double y,
        Color color,
        String seriesName
      })> coords;
  final double xMin;
  final double xMax;
  final double yMin;
  final double yMax;
  final ({int seriesIndex, int pointIndex, double x, double y})? selected;
  final Color gridColor;
  final Color axisColor;
  final TextStyle labelStyle;

  static const _padLeft = 44.0;
  static const _padRight = 14.0;
  static const _padTop = 12.0;
  static const _padBottom = 26.0;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(
      _padLeft,
      _padTop,
      math.max(_padLeft + 10, size.width - _padRight),
      math.max(_padTop + 10, size.height - _padBottom),
    );
    final xSpan = math.max(1e-9, xMax - xMin);
    final ySpan = math.max(1e-9, yMax - yMin);
    double px(double x) => plot.left + ((x - xMin) / xSpan) * plot.width;
    double py(double y) => plot.bottom - ((y - yMin) / ySpan) * plot.height;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final gx = plot.left + plot.width * (i / 4);
      canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), gridPaint);
      _drawLabel(canvas, iuiFormatNumber(xMin + xSpan * (i / 4), maxDecimals: 1),
          Offset(gx, plot.bottom + 4),
          centerX: true);

      final gy = plot.top + plot.height * (i / 4);
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), gridPaint);
      _drawLabel(canvas, iuiFormatNumber(yMax - ySpan * (i / 4), maxDecimals: 1),
          Offset(plot.left - 5, gy - 6),
          rightAlign: true);
    }

    final axisPaint = Paint()
      ..color = axisColor
      ..strokeWidth = 1.2;
    if (xMin <= 0 && xMax >= 0) {
      final ox = px(0);
      canvas.drawLine(Offset(ox, plot.top), Offset(ox, plot.bottom), axisPaint);
    }
    if (yMin <= 0 && yMax >= 0) {
      final oy = py(0);
      canvas.drawLine(Offset(plot.left, oy), Offset(plot.right, oy), axisPaint);
    }

    for (final c in coords) {
      final pt = Offset(px(c.x), py(c.y));
      final isSel = selected != null &&
          selected!.seriesIndex == c.seriesIndex &&
          selected!.pointIndex == c.pointIndex;
      if (isSel) {
        canvas.drawCircle(
          pt,
          8,
          Paint()..color = c.color.withValues(alpha: 0.24),
        );
      }
      canvas.drawCircle(pt, isSel ? 5.5 : 4.2, Paint()..color = c.color);
    }
  }

  void _drawLabel(Canvas canvas, String text, Offset pos,
      {bool centerX = false, bool rightAlign = false}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: labelStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    var dx = pos.dx;
    if (centerX) dx -= tp.width / 2;
    if (rightAlign) dx -= tp.width;
    tp.paint(canvas, Offset(dx, pos.dy));
  }

  @override
  bool shouldRepaint(covariant _ScatterChartPainter old) =>
      old.coords != coords ||
      old.xMin != xMin ||
      old.xMax != xMax ||
      old.yMin != yMin ||
      old.yMax != yMax ||
      old.selected != selected;
}
