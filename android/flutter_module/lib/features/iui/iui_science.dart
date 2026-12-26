import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../v060/context_folder.dart';
import '../v060/source_ref.dart';
import 'iui_batch_action.dart';
import '../../core/moze_bridge.dart';
import '../../iui_math_plot.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';
import '../../core/moze_diagnostics_log.dart';

/// Category B: Scientific & Interactive Visualization
/// - Parametric & Polar plots
/// - Interactive 3D Surface / Wireframe with drag rotation
/// - Physics Schematics (Circuit Ohm's law, Optics thin lens, Mechanics projectile/spring)
/// - Declarative Expression-bound Vector Canvas
/// - Playback Animation Engine (respects reduced motion!)

class IuiParametricPlot extends StatefulWidget {
  const IuiParametricPlot({
    required this.spec,
    this.allowScenarioSave = false,
    this.scenarioStorageKey = '',
    this.scenarioHost,
    this.sourceMessageId = '',
    this.workspaceScope = 'local',
    super.key,
  });
  final Map<String, Object?> spec;
  final bool allowScenarioSave;
  final String scenarioStorageKey;
  final IuiBatchHost? scenarioHost;
  final String sourceMessageId;
  final String workspaceScope;

  @override
  State<IuiParametricPlot> createState() => _IuiParametricPlotState();
}

class _IuiParametricPlotState extends State<IuiParametricPlot> {
  double _cursorT = 0.0;
  final Map<String, double> _params = {};
  List<Map<String, Object?>> _scenarios = const [];
  bool _savingScenario = false;
  String? _scenarioMessage;

  IuiBatchHost get _host => widget.scenarioHost ?? const ChannelIuiBatchHost();

  @override
  void initState() {
    super.initState();
    if (widget.allowScenarioSave && widget.scenarioStorageKey.isNotEmpty) {
      unawaited(_loadScenarios());
    }
  }

  Future<void> _loadScenarios() async {
    try {
      final saved = await _host.getWidgetState(widget.scenarioStorageKey);
      final list = saved?['scenarios'];
      if (!mounted || list is! List) return;
      setState(() {
        _scenarios = [
          for (final e in list)
            if (e is Map) Map<String, Object?>.from(e),
        ];
      });
    } catch (e, st) {
          mozeLog.warn('iui_science', 'caught exception in iui_science.from', e, st);
        }
  }

  String _summaryOf(Map<String, double> params) => [
        for (final e in params.entries) '${e.key}=${e.value.toStringAsFixed(2)}',
      ].join(' · ');

  Future<void> _confirmSaveScenario(Map<String, double> scope) async {
    if (_savingScenario) return;
    final summary = _summaryOf(scope);
    final title = iuiString(widget.spec['title']).isEmpty
        ? mozeT(context, 'Parametric plan', '参数方案')
        : iuiString(widget.spec['title']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('确认保存当前试算方案？'),
        content: SingleChildScrollView(
          child: Text("将写入以下参数生成独立方案对象：\n\n$summary\n\n来源消息：${widget.sourceMessageId.isEmpty ? '本机卡片' : widget.sourceMessageId}\n保存不会覆盖原回答的当时方案。"),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('确认生成方案')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _savingScenario = true;
      _scenarioMessage = '正在写入并回读核对…';
    });
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final obj = <String, Object?>{
      'id': 'scenario_$nowMs',
      'title': title,
      'params': Map<String, double>.from(scope),
      'cursorT': _cursorT,
      'summary': summary,
      'savedAtMs': nowMs,
      'sourceMessageId': widget.sourceMessageId,
    };
    try {
      final next = [..._scenarios, obj];
      await _host.saveWidgetState(widget.scenarioStorageKey, {'version': 1, 'scenarios': next});
      final back = await _host.getWidgetState(widget.scenarioStorageKey);
      final backList = back?['scenarios'];
      final verified = backList is List && backList.length == next.length &&
          backList.isNotEmpty && (backList.last as Map)['id'] == obj['id'];
      if (!verified) throw StateError('scenario_readback_mismatch');
      // Also persist a project material note for cross-session lookup.
      var noteAdded = false;
      try {
        MozeContextFolderStore.shared.addItem(
          workspace: widget.workspaceScope,
          kind: MozeContextItemKind.note,
          title: '试算方案：$title',
          content: '参数：$summary\n时间：$nowMs',
          source: MozeSourceRef(workspace: widget.workspaceScope, messageId: widget.sourceMessageId.isEmpty ? null : widget.sourceMessageId),
        );
        noteAdded = true;
      } catch (e, st) {
          mozeLog.warn('iui_science', 'caught exception in iui_science.MozeSourceRef', e, st);
        }
      if (!mounted) return;
      setState(() {
        _scenarios = next;
        _savingScenario = false;
        _scenarioMessage = noteAdded ? '方案已生成并回读核实，已同步到项目资料记录' : '方案已生成并回读核实（原回答当时方案保留）';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _savingScenario = false;
          _scenarioMessage = '方案保存回读未通过，未标记成功（原方案未改动）';
        });
      }
    }
  }

  void _showSavedScenario(Map<String, Object?> sc) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${sc['title'] ?? '已存方案'}', style: Theme.of(sheet).textTheme.titleMedium),
              const SizedBox(height: 6),
              Text('参数快照：${sc['summary'] ?? ''}'),
              Text('保存时间：${DateTime.fromMillisecondsSinceEpoch((sc['savedAtMs'] as num?)?.toInt() ?? 0)}', style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                FilledButton.tonal(
                  onPressed: () {
                    Navigator.pop(sheet);
                    final p = sc['params'];
                    if (p is Map) {
                      setState(() {
                        _params
                          ..clear()
                          ..addAll({for (final e in p.entries) '${e.key}': (e.value as num).toDouble()});
                        _cursorT = ((sc['cursorT'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0);
                      });
                    }
                  },
                  child: const Text('载入预览（不覆盖原记录）'),
                ),
                TextButton(onPressed: () => Navigator.pop(sheet), child: const Text('关闭')),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mode = iuiString(widget.spec['mode']).toLowerCase();
    final isPolar = mode == 'polar' || widget.spec['rExpr'] != null;
    final tMin = iuiAsFiniteDouble(widget.spec['tMin']) ?? 0.0;
    final tMax = iuiAsFiniteDouble(widget.spec['tMax']) ?? (math.pi * 2);
    final sliders = iuiMapList(widget.spec['sliders'], stringKey: 'label');
    final scope = <String, double>{
      for (var i = 0; i < sliders.length; i++)
        iuiString(sliders[i]['id']).isEmpty ? 'p$i' : iuiString(sliders[i]['id']):
            _params[iuiString(sliders[i]['id']).isEmpty ? 'p$i' : iuiString(sliders[i]['id'])] ??
                iuiAsFiniteDouble(sliders[i]['value']) ??
                iuiAsFiniteDouble(sliders[i]['min']) ??
                1.0,
    };

    final xExpr = iuiString(widget.spec['xExpr'] ?? widget.spec['x']);
    final yExpr = iuiString(widget.spec['yExpr'] ?? widget.spec['y']);
    final rExpr = iuiString(widget.spec['rExpr'] ?? widget.spec['r'] ?? widget.spec['expr']);

    final points = <Offset>[];
    const samples = 240;
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    for (var i = 0; i <= samples; i++) {
      final t = tMin + (tMax - tMin) * (i / samples);
      final local = {...scope, 't': t, 'theta': t};
      double? x;
      double? y;
      if (isPolar) {
        final r = evaluateMathExpression(rExpr, local);
        if (r != null && r.isFinite) {
          x = r * math.cos(t);
          y = r * math.sin(t);
        }
      } else {
        x = evaluateMathExpression(xExpr, local);
        y = evaluateMathExpression(yExpr, local);
      }
      if (x != null && y != null && x.isFinite && y.isFinite && x.abs() < 1e4 && y.abs() < 1e4) {
        points.add(Offset(x, y));
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
    if (points.length < 2) {
      return IuiStateView.empty(
        mozeT(context, 'Invalid parametric/polar expression.', '参数方程或极坐标表达式无效。'),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);
    final activeIdx = (_cursorT.clamp(0.0, 1.0) * (points.length - 1)).round();
    final activePt = points[activeIdx];
    final activeT = tMin + (tMax - tMin) * (activeIdx / (points.length - 1));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sliders.length; i++)
          () {
            final s = sliders[i];
            final id = iuiString(s['id']).isEmpty ? 'p$i' : iuiString(s['id']);
            final min = iuiAsFiniteDouble(s['min']) ?? 0;
            final max = iuiAsFiniteDouble(s['max']) ?? 10;
            final val = scope[id]!;
            return IuiQuietSlider(
              label: iuiString(s['label']),
              value: val,
              valueText: IuiFormat.unit(val, iuiString(s['unit'])),
              min: min,
              max: max,
              onChanged: (v) => setState(() => _params[id] = v),
            );
          }(),
        RepaintBoundary(
          child: AspectRatio(
            aspectRatio: 1.35,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (d) =>
                  setState(() => _cursorT = (_cursorT + d.delta.dx / 240).clamp(0.0, 1.0)),
              child: CustomPaint(
                painter: _ParametricPainter(
                  points: points,
                  activeIndex: activeIdx,
                  minX: minX,
                  maxX: maxX,
                  minY: minY,
                  maxY: maxY,
                  isPolar: isPolar,
                  curveColor: palette.first,
                  axisColor: IuiTokens.hairline(scheme),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '${isPolar ? "θ" : "t"} = ${IuiFormat.number(activeT)}  ·  (${IuiFormat.number(activePt.dx)}, ${IuiFormat.number(activePt.dy)})',
          style: IuiTokens.metaStyle(context),
        ),
        if (widget.allowScenarioSave) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonal(
                onPressed: _savingScenario ? null : () => _confirmSaveScenario(scope),
                child: Text(_savingScenario
                    ? mozeT(context, 'Saving…', '保存核对中…')
                    : mozeT(context, 'Save scenario', '保存为方案')),
              ),
              if (_params.isNotEmpty || _cursorT != 0.0)
                TextButton(
                  onPressed: () => setState(() {
                    _params.clear();
                    _cursorT = 0.0;
                  }),
                  child: Text(mozeT(context, 'Reset defaults', '恢复当时原值')),
                ),
            ],
          ),
          if (_scenarioMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_scenarioMessage!, style: IuiTokens.metaStyle(context)),
            ),
          if (_scenarios.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final sc in _scenarios.reversed.take(4))
                    ActionChip(
                      label: Text('方案 ${IuiFormat.number(((sc['savedAtMs'] as num?)?.toInt() ?? 0) % 100000 / 1000)} · ${sc['summary']}',
                          overflow: TextOverflow.ellipsis),
                      onPressed: () => _showSavedScenario(sc),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _ParametricPainter extends CustomPainter {
  const _ParametricPainter({
    required this.points,
    required this.activeIndex,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.isPolar,
    required this.curveColor,
    required this.axisColor,
  });

  final List<Offset> points;
  final int activeIndex;
  final double minX, maxX, minY, maxY;
  final bool isPolar;
  final Color curveColor;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final spanX = math.max(1e-4, maxX - minX);
    final spanY = math.max(1e-4, maxY - minY);
    final scale = math.min((size.width - 36) / spanX, (size.height - 36) / spanY) * 0.92;
    final midX = (minX + maxX) / 2;
    final midY = (minY + maxY) / 2;
    Offset toPx(Offset p) => Offset(
          size.width / 2 + (p.dx - midX) * scale,
          size.height / 2 - (p.dy - midY) * scale,
        );

    final origin = toPx(Offset.zero);
    final axisPaint = Paint()..color = axisColor..strokeWidth = 1;
    canvas.drawLine(Offset(12, origin.dy.clamp(12, size.height - 12)),
        Offset(size.width - 12, origin.dy.clamp(12, size.height - 12)), axisPaint);
    canvas.drawLine(Offset(origin.dx.clamp(12, size.width - 12), 12),
        Offset(origin.dx.clamp(12, size.width - 12), size.height - 12), axisPaint);
    if (isPolar) {
      final maxR = math.max(maxX.abs(), math.max(minX.abs(), math.max(maxY.abs(), minY.abs())));
      for (final f in [0.5, 1.0]) {
        canvas.drawCircle(origin, maxR * f * scale, axisPaint..style = PaintingStyle.stroke);
      }
    }

    final path = Path()..moveTo(toPx(points.first).dx, toPx(points.first).dy);
    for (final p in points.skip(1)) {
      final px = toPx(p);
      path.lineTo(px.dx, px.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = curveColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round,
    );
    final dot = toPx(points[activeIndex]);
    canvas.drawCircle(dot, 7, Paint()..color = curveColor.withValues(alpha: 0.22));
    canvas.drawCircle(dot, 4, Paint()..color = curveColor);
  }

  @override
  bool shouldRepaint(covariant _ParametricPainter old) =>
      old.activeIndex != activeIndex || old.points != points;
}

class IuiSurface3dPlot extends StatefulWidget {
  const IuiSurface3dPlot({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiSurface3dPlot> createState() => _IuiSurface3dPlotState();
}

class _IuiSurface3dPlotState extends State<IuiSurface3dPlot> {
  double _yaw = 0.65;
  double _pitch = 0.52;

  @override
  Widget build(BuildContext context) {
    final expr = iuiString(widget.spec['expr'] ?? widget.spec['expression']).isEmpty
        ? 'sin(sqrt(x^2 + y^2))'
        : iuiString(widget.spec['expr'] ?? widget.spec['expression']);
    final scheme = Theme.of(context).colorScheme;
    final dark = IuiTokens.isDark(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          child: SizedBox(
            height: 230,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (d) => setState(() {
                _yaw += d.delta.dx * 0.012;
                _pitch = (_pitch + d.delta.dy * 0.012).clamp(-1.2, 1.3);
              }),
              child: CustomPaint(
                painter: _Surface3dPainter(
                  expr: expr,
                  yaw: _yaw,
                  pitch: _pitch,
                  lowColor: dark ? const Color(0xFF3E6385) : const Color(0xFF4F7EA6),
                  highColor: dark ? const Color(0xFF7BC7B5) : const Color(0xFF2E8E7E),
                  strokeColor: scheme.onSurface.withValues(alpha: dark ? 0.25 : 0.18),
                ),
              ),
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                'z = $expr  ·  ${mozeT(context, "Drag to rotate", "拖动旋转视角")}',
                style: IuiTokens.metaStyle(context),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: () => setState(() {
                _yaw = 0.65;
                _pitch = 0.52;
              }),
              child: Text(mozeT(context, 'Reset', '重置视角')),
            ),
          ],
        ),
      ],
    );
  }
}

class _Surface3dPainter extends CustomPainter {
  const _Surface3dPainter({
    required this.expr,
    required this.yaw,
    required this.pitch,
    required this.lowColor,
    required this.highColor,
    required this.strokeColor,
  });

  final String expr;
  final double yaw;
  final double pitch;
  final Color lowColor;
  final Color highColor;
  final Color strokeColor;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 15;
    const domain = 3.0;
    final grid = List.generate(n, (_) => List.filled(n, 0.0));
    var minZ = double.infinity;
    var maxZ = double.negativeInfinity;
    for (var i = 0; i < n; i++) {
      final x = -domain + (2 * domain * i) / (n - 1);
      for (var j = 0; j < n; j++) {
        final y = -domain + (2 * domain * j) / (n - 1);
        final z = evaluateMathExpression(expr, {'x': x, 'y': y}) ?? 0.0;
        final clamped = z.isFinite ? z.clamp(-5.0, 5.0).toDouble() : 0.0;
        grid[i][j] = clamped;
        if (clamped < minZ) minZ = clamped;
        if (clamped > maxZ) maxZ = clamped;
      }
    }
    final zSpan = math.max(1e-4, maxZ - minZ);
    final cy = math.cos(yaw);
    final sy = math.sin(yaw);
    final cp = math.cos(pitch);
    final sp = math.sin(pitch);
    final scale = math.min(size.width, size.height) * 0.135;

    (Offset pt, double depth) project(double x, double y, double z) {
      final x1 = x * cy - y * sy;
      final y1 = x * sy + y * cy;
      final z1 = z;
      final y2 = y1 * cp - z1 * sp;
      final z2 = y1 * sp + z1 * cp;
      final persp = 9.0 / (9.0 + y2 * 0.45);
      return (
        Offset(size.width / 2 + x1 * scale * persp, size.height / 2 - z2 * scale * persp),
        y2,
      );
    }

    final quads = <({List<Offset> pts, double depth, double t})>[];
    for (var i = 0; i < n - 1; i++) {
      final x0 = -domain + (2 * domain * i) / (n - 1);
      final x1 = -domain + (2 * domain * (i + 1)) / (n - 1);
      for (var j = 0; j < n - 1; j++) {
        final y0 = -domain + (2 * domain * j) / (n - 1);
        final y1 = -domain + (2 * domain * (j + 1)) / (n - 1);
        final p0 = project(x0, y0, grid[i][j]);
        final p1 = project(x1, y0, grid[i + 1][j]);
        final p2 = project(x1, y1, grid[i + 1][j + 1]);
        final p3 = project(x0, y1, grid[i][j + 1]);
        final avgZ = (grid[i][j] + grid[i + 1][j] + grid[i + 1][j + 1] + grid[i][j + 1]) / 4;
        quads.add((
          pts: [p0.$1, p1.$1, p2.$1, p3.$1],
          depth: (p0.$2 + p1.$2 + p2.$2 + p3.$2) / 4,
          t: ((avgZ - minZ) / zSpan).clamp(0.0, 1.0),
        ));
      }
    }
    quads.sort((a, b) => b.depth.compareTo(a.depth));
    final wire = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7;
    for (final q in quads) {
      final path = Path()
        ..moveTo(q.pts[0].dx, q.pts[0].dy)
        ..lineTo(q.pts[1].dx, q.pts[1].dy)
        ..lineTo(q.pts[2].dx, q.pts[2].dy)
        ..lineTo(q.pts[3].dx, q.pts[3].dy)
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = Color.lerp(lowColor, highColor, q.t)!.withValues(alpha: 0.78),
      );
      canvas.drawPath(path, wire);
    }
  }

  @override
  bool shouldRepaint(covariant _Surface3dPainter old) =>
      old.yaw != yaw || old.pitch != pitch || old.expr != expr;
}

class IuiSchematicView extends StatefulWidget {
  const IuiSchematicView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiSchematicView> createState() => _IuiSchematicViewState();
}

class _IuiSchematicViewState extends State<IuiSchematicView> {
  double _a = 0;
  double _b = 0;
  bool _switchClosed = true;

  @override
  void initState() {
    super.initState();
    final mode = iuiString(widget.spec['schematic'] ?? widget.spec['mode']).toLowerCase();
    if (mode == 'optics') {
      _a = iuiAsFiniteDouble(widget.spec['focalLength']) ?? 20;
      _b = iuiAsFiniteDouble(widget.spec['objectDistance']) ?? 45;
    } else if (mode == 'mechanics' || mode == 'projectile') {
      _a = iuiAsFiniteDouble(widget.spec['speed']) ?? 24;
      _b = iuiAsFiniteDouble(widget.spec['angleDeg']) ?? 42;
    } else {
      _a = iuiAsFiniteDouble(widget.spec['voltage']) ?? 12;
      _b = iuiAsFiniteDouble(widget.spec['resistance']) ?? 6;
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = iuiString(widget.spec['schematic'] ?? widget.spec['mode']).toLowerCase();
    if (mode == 'optics') return _buildOptics(context);
    if (mode == 'mechanics' || mode == 'projectile') return _buildProjectile(context);
    return _buildCircuit(context);
  }

  Widget _buildCircuit(BuildContext context) {
    final v = _a;
    final r = math.max(1.0, _b);
    final i = _switchClosed ? v / r : 0.0;
    final p = _switchClosed ? v * i : 0.0;
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          child: SizedBox(
            height: 150,
            child: CustomPaint(
              painter: _CircuitPainter(
                closed: _switchClosed,
                voltage: v,
                resistance: r,
                current: i,
                ink: scheme.onSurface,
                accent: accent,
                muted: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        IuiQuietSlider(
          label: mozeT(context, 'Voltage (V)', '电压 V'),
          value: v,
          valueText: '${IuiFormat.number(v)} V',
          min: 1,
          max: 24,
          divisions: 23,
          onChanged: (next) => setState(() => _a = next),
        ),
        IuiQuietSlider(
          label: mozeT(context, 'Resistance (R)', '电阻 R'),
          value: r,
          valueText: '${IuiFormat.number(r)} Ω',
          min: 1,
          max: 30,
          divisions: 29,
          onChanged: (next) => setState(() => _b = next),
        ),
        Wrap(
          spacing: 16,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IuiQuietChip(
              dense: true,
              label: _switchClosed
                  ? mozeT(context, 'Switch: Closed', '开关：闭合')
                  : mozeT(context, 'Switch: Open', '开关：断开'),
              selected: _switchClosed,
              onTap: () => setState(() => _switchClosed = !_switchClosed),
            ),
            Text('I = ${IuiFormat.number(i)} A', style: IuiTokens.metricStyle(context)),
            Text('P = ${IuiFormat.number(p)} W', style: IuiTokens.metaStyle(context)),
          ],
        ),
      ],
    );
  }

  Widget _buildOptics(BuildContext context) {
    final f = math.max(8.0, _a);
    final u = math.max(f + 4, _b);
    final v = 1.0 / (1.0 / f - 1.0 / u);
    final mag = -v / u;
    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          child: SizedBox(
            height: 150,
            child: CustomPaint(
              painter: _OpticsPainter(
                f: f,
                u: u,
                v: v,
                ink: scheme.onSurface,
                accent: palette.first,
                rayColor: palette[2],
              ),
            ),
          ),
        ),
        IuiQuietSlider(
          label: mozeT(context, 'Focal length f', '焦距 f'),
          value: f,
          valueText: '${IuiFormat.number(f)} cm',
          min: 10,
          max: 35,
          onChanged: (next) => setState(() => _a = next),
        ),
        IuiQuietSlider(
          label: mozeT(context, 'Object distance u', '物距 u'),
          value: u,
          valueText: '${IuiFormat.number(u)} cm',
          min: 18,
          max: 80,
          onChanged: (next) => setState(() => _b = next),
        ),
        Text(
          'v = ${IuiFormat.number(v)} cm  ·  M = ${IuiFormat.number(mag)}×',
          style: IuiTokens.metaStyle(context, color: scheme.onSurface),
        ),
      ],
    );
  }

  Widget _buildProjectile(BuildContext context) {
    final v0 = _a;
    final deg = _b;
    final rad = deg * math.pi / 180;
    const g = 9.81;
    final range = (v0 * v0 * math.sin(2 * rad)) / g;
    final maxH = (v0 * v0 * math.pow(math.sin(rad), 2)) / (2 * g);
    final tFlight = (2 * v0 * math.sin(rad)) / g;
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          child: SizedBox(
            height: 150,
            child: CustomPaint(
              painter: _ProjectilePainter(
                v0: v0,
                rad: rad,
                maxRange: math.max(range, 1),
                maxH: math.max(maxH, 1),
                accent: accent,
                axisColor: IuiTokens.hairline(scheme),
              ),
            ),
          ),
        ),
        IuiQuietSlider(
          label: mozeT(context, 'Launch speed v₀', '初速度 v₀'),
          value: v0,
          valueText: '${IuiFormat.number(v0)} m/s',
          min: 5,
          max: 45,
          onChanged: (next) => setState(() => _a = next),
        ),
        IuiQuietSlider(
          label: mozeT(context, 'Launch angle θ', '抛射角 θ'),
          value: deg,
          valueText: '${IuiFormat.number(deg)}°',
          min: 10,
          max: 80,
          onChanged: (next) => setState(() => _b = next),
        ),
        Wrap(
          spacing: 16,
          children: [
            Text('${mozeT(context, "Range", "射程")} ${IuiFormat.number(range)} m', style: IuiTokens.metaStyle(context, color: scheme.onSurface)),
            Text('${mozeT(context, "Peak", "最高")} ${IuiFormat.number(maxH)} m', style: IuiTokens.metaStyle(context)),
            Text('T = ${IuiFormat.number(tFlight)} s', style: IuiTokens.metaStyle(context)),
          ],
        ),
      ],
    );
  }
}

class _CircuitPainter extends CustomPainter {
  const _CircuitPainter({
    required this.closed,
    required this.voltage,
    required this.resistance,
    required this.current,
    required this.ink,
    required this.accent,
    required this.muted,
  });

  final bool closed;
  final double voltage, resistance, current;
  final Color ink, accent, muted;

  @override
  void paint(Canvas canvas, Size size) {
    final wire = Paint()
      ..color = closed ? accent : muted
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;
    final left = size.width * 0.16;
    final right = size.width * 0.84;
    final top = 28.0;
    final bottom = size.height - 28.0;
    final midY = (top + bottom) / 2;

    // Loop segments
    canvas.drawLine(Offset(left, top), Offset(size.width * 0.44, top), wire);
    // Switch gap
    if (closed) {
      canvas.drawLine(Offset(size.width * 0.44, top), Offset(size.width * 0.56, top), wire);
    } else {
      canvas.drawLine(Offset(size.width * 0.44, top), Offset(size.width * 0.54, top - 16), wire);
    }
    canvas.drawLine(Offset(size.width * 0.56, top), Offset(right, top), wire);
    canvas.drawLine(Offset(right, top), Offset(right, midY - 22), wire);
    canvas.drawLine(Offset(right, midY + 22), Offset(right, bottom), wire);
    canvas.drawLine(Offset(right, bottom), Offset(left, bottom), wire);
    canvas.drawLine(Offset(left, bottom), Offset(left, midY + 12), wire);
    canvas.drawLine(Offset(left, midY - 12), Offset(left, top), wire);

    // Battery plates
    final bat = Paint()..color = ink..strokeWidth = 2.5;
    canvas.drawLine(Offset(left - 14, midY - 8), Offset(left + 14, midY - 8), bat);
    canvas.drawLine(Offset(left - 7, midY + 8), Offset(left + 7, midY + 8), bat..strokeWidth = 3.5);

    // Resistor box
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(right, midY), width: 20, height: 44), const Radius.circular(4)),
      Paint()..color = ink..style = PaintingStyle.stroke..strokeWidth = 2,
    );
    _label(canvas, '${IuiFormat.number(voltage)}V', Offset(left - 24, midY), right: true);
    _label(canvas, '${IuiFormat.number(resistance)}Ω', Offset(right + 18, midY), right: false);
    if (closed) {
      _label(canvas, 'I = ${IuiFormat.number(current)} A →', Offset(size.width / 2, bottom + 14), center: true);
    }
  }

  void _label(Canvas canvas, String text, Offset at, {bool right = false, bool center = false}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(fontSize: 11.5, color: ink, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = center ? at.dx - tp.width / 2 : (right ? at.dx - tp.width : at.dx);
    tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _CircuitPainter old) =>
      old.closed != closed || old.voltage != voltage || old.resistance != resistance;
}

class _OpticsPainter extends CustomPainter {
  const _OpticsPainter({
    required this.f,
    required this.u,
    required this.v,
    required this.ink,
    required this.accent,
    required this.rayColor,
  });

  final double f, u, v;
  final Color ink, accent, rayColor;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width * 0.48;
    final cy = size.height / 2;
    final scale = math.min(size.width * 0.4 / math.max(u, v.abs()), 4.0);
    // Principal axis
    canvas.drawLine(Offset(12, cy), Offset(size.width - 12, cy), Paint()..color = ink.withValues(alpha: 0.25));
    // Lens
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, cy), width: 10, height: 108),
      Paint()..color = accent.withValues(alpha: 0.22),
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, cy), width: 10, height: 108),
      Paint()..color = accent..style = PaintingStyle.stroke..strokeWidth = 1.6,
    );
    // Focal points
    for (final sgn in [-1.0, 1.0]) {
      final fx = cx + sgn * f * scale;
      canvas.drawCircle(Offset(fx, cy), 3, Paint()..color = accent);
    }
    const objH = 34.0;
    final ox = (cx - u * scale).clamp(18.0, cx - 12);
    final ix = (cx + v * scale).clamp(cx + 12, size.width - 18);
    final imgH = (objH * (v / u)).clamp(-52.0, 52.0);
    // Object arrow
    canvas.drawLine(Offset(ox, cy), Offset(ox, cy - objH), Paint()..color = ink..strokeWidth = 2.4);
    // Image arrow
    canvas.drawLine(Offset(ix, cy), Offset(ix, cy + imgH), Paint()..color = accent..strokeWidth = 2.4);
    // Principal rays
    final ray = Paint()..color = rayColor..strokeWidth = 1.3;
    canvas.drawLine(Offset(ox, cy - objH), Offset(cx, cy - objH), ray);
    canvas.drawLine(Offset(cx, cy - objH), Offset(ix, cy + imgH), ray);
    canvas.drawLine(Offset(ox, cy - objH), Offset(ix, cy + imgH), ray);
  }

  @override
  bool shouldRepaint(covariant _OpticsPainter old) =>
      old.f != f || old.u != u || old.v != v;
}

class _ProjectilePainter extends CustomPainter {
  const _ProjectilePainter({
    required this.v0,
    required this.rad,
    required this.maxRange,
    required this.maxH,
    required this.accent,
    required this.axisColor,
  });

  final double v0, rad, maxRange, maxH;
  final Color accent, axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final left = 18.0;
    final bottom = size.height - 22.0;
    final w = size.width - 36.0;
    final h = size.height - 38.0;
    canvas.drawLine(Offset(left, bottom), Offset(left + w, bottom), Paint()..color = axisColor);
    const g = 9.81;
    final tMax = (2 * v0 * math.sin(rad)) / g;
    final path = Path();
    for (var i = 0; i <= 60; i++) {
      final t = tMax * (i / 60);
      final x = v0 * math.cos(rad) * t;
      final y = v0 * math.sin(rad) * t - 0.5 * g * t * t;
      final px = left + (x / math.max(maxRange, 1)) * w;
      final py = bottom - (y / math.max(maxH, 1)) * h * 0.9;
      if (i == 0) {
        path.moveTo(px, py);
      } else {
        path.lineTo(px, py);
      }
    }
    canvas.drawPath(
      path,
      Paint()..color = accent..style = PaintingStyle.stroke..strokeWidth = 2.4,
    );
    canvas.drawCircle(Offset(left, bottom), 4, Paint()..color = accent);
    canvas.drawCircle(Offset(left + w, bottom), 4, Paint()..color = accent);
  }

  @override
  bool shouldRepaint(covariant _ProjectilePainter old) =>
      old.v0 != v0 || old.rad != rad;
}

class IuiDeclarativeCanvas extends StatelessWidget {
  const IuiDeclarativeCanvas({required this.spec, this.vars = const {}, super.key});
  final Map<String, Object?> spec;
  final Map<String, double> vars;

  @override
  Widget build(BuildContext context) {
    final primitives = iuiMapList(spec['primitives'] ?? spec['shapes'], stringKey: 'type');
    if (primitives.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No canvas shapes.', '暂无图形元素。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final capped = primitives.take(128).toList();
    return RepaintBoundary(
      child: AspectRatio(
        aspectRatio: (iuiAsFiniteDouble(spec['aspectRatio']) ?? 1.8).clamp(0.8, 3.0),
        child: CustomPaint(
          painter: _DeclarativeCanvasPainter(
            primitives: capped,
            vars: vars,
            ink: scheme.onSurface,
            palette: IuiTokens.dataPalette(scheme),
          ),
        ),
      ),
    );
  }
}

class _DeclarativeCanvasPainter extends CustomPainter {
  const _DeclarativeCanvasPainter({
    required this.primitives,
    required this.vars,
    required this.ink,
    required this.palette,
  });

  final List<Map<String, Object?>> primitives;
  final Map<String, double> vars;
  final Color ink;
  final List<Color> palette;

  double _val(Object? raw, double fallback) {
    if (raw is num && raw.isFinite) return raw.toDouble();
    if (raw is String) return evaluateMathExpression(raw, vars) ?? fallback;
    return fallback;
  }

  Color _color(Object? raw) {
    final idx = raw is num ? raw.round() : int.tryParse('$raw');
    if (idx != null) return palette[idx.abs() % palette.length];
    return switch ('$raw'.toLowerCase()) {
      'accent' || 'primary' => palette.first,
      'muted' => ink.withValues(alpha: 0.45),
      'ok' || 'green' => palette[1],
      'warn' || 'amber' => palette[2],
      _ => ink,
    };
  }

  @override
  void paint(Canvas canvas, Size size) {
    double px(double v) => v * size.width / 100.0;
    double py(double v) => v * size.height / 100.0;
    for (final p in primitives) {
      final type = iuiString(p['type']).toLowerCase();
      final color = _color(p['color']);
      final fill = p['fill'] == true;
      final paint = Paint()
        ..color = fill ? color.withValues(alpha: 0.24) : color
        ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = (iuiAsFiniteDouble(p['stroke']) ?? 2.0).clamp(0.5, 8.0)
        ..strokeCap = StrokeCap.round;
      switch (type) {
        case 'line':
        case 'arrow':
          final a = Offset(px(_val(p['x1'], 0)), py(_val(p['y1'], 0)));
          final b = Offset(px(_val(p['x2'], 50)), py(_val(p['y2'], 50)));
          canvas.drawLine(a, b, paint..style = PaintingStyle.stroke);
          if (type == 'arrow') {
            final ang = math.atan2(b.dy - a.dy, b.dx - a.dx);
            canvas.drawLine(b, b - Offset(math.cos(ang - 0.5) * 9, math.sin(ang - 0.5) * 9), paint);
            canvas.drawLine(b, b - Offset(math.cos(ang + 0.5) * 9, math.sin(ang + 0.5) * 9), paint);
          }
        case 'circle':
          canvas.drawCircle(
            Offset(px(_val(p['cx'] ?? p['x'], 50)), py(_val(p['cy'] ?? p['y'], 50))),
            _val(p['r'], 10) * math.min(size.width, size.height) / 100.0,
            paint,
          );
        case 'rect':
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(px(_val(p['x'], 10)), py(_val(p['y'], 10)),
                  px(_val(p['w'], 20)), py(_val(p['h'], 20))),
              Radius.circular(iuiAsFiniteDouble(p['radius']) ?? 4),
            ),
            paint,
          );
        case 'text':
          final tp = TextPainter(
            text: TextSpan(
              text: iuiString(p['text']),
              style: TextStyle(fontSize: 12, color: ink, fontWeight: FontWeight.w500),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(canvas, Offset(px(_val(p['x'], 50)) - tp.width / 2, py(_val(p['y'], 50)) - tp.height / 2));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DeclarativeCanvasPainter old) =>
      old.vars != vars || old.primitives != primitives;
}

class IuiAnimatorView extends StatefulWidget {
  const IuiAnimatorView({
    required this.spec,
    this.onFrameChanged,
    super.key,
  });

  final Map<String, Object?> spec;
  final ValueChanged<double>? onFrameChanged;

  @override
  State<IuiAnimatorView> createState() => _IuiAnimatorViewState();
}

class _IuiAnimatorViewState extends State<IuiAnimatorView>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  bool _playing = false;
  double _t = 0.0;
  double _speed = 1.0;
  Duration _lastElapsed = Duration.zero;

  double get _min => iuiAsFiniteDouble(widget.spec['min']) ?? 0.0;
  double get _max => iuiAsFiniteDouble(widget.spec['max']) ?? (math.pi * 2);

  @override
  void initState() {
    super.initState();
    _t = iuiAsFiniteDouble(widget.spec['value']) ?? _min;
    _ticker = createTicker((elapsed) {
      final dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
      _lastElapsed = elapsed;
      if (!_playing || dt <= 0) return;
      final duration = (iuiAsFiniteDouble(widget.spec['durationSec']) ?? 4.0).clamp(0.5, 30.0);
      setState(() {
        _t += ((_max - _min) / duration) * dt * _speed;
        if (_t > _max) _t = _min + (_t - _max);
      });
      widget.onFrameChanged?.call(_t);
    });
  }

  void _toggle() {
    if (IuiTokens.reduceMotion(context)) {
      setState(() {
        _t = _t + (_max - _min) / 12;
        if (_t > _max) _t = _min;
      });
      widget.onFrameChanged?.call(_t);
      return;
    }
    setState(() => _playing = !_playing);
    if (_playing) {
      _lastElapsed = Duration.zero;
      _ticker.start();
    } else {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expr = iuiString(widget.spec['expr']).isEmpty ? 'sin(x - t)' : iuiString(widget.spec['expr']);
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    final step = (_max - _min) / 24;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          child: SizedBox(
            height: 150,
            child: CustomPaint(
              painter: _WaveFramePainter(
                expr: expr,
                t: _t,
                accent: accent,
                axisColor: IuiTokens.hairline(scheme),
              ),
            ),
          ),
        ),
        IuiQuietSlider(
          label: iuiString(widget.spec['label']).isEmpty ? 't' : iuiString(widget.spec['label']),
          value: _t,
          valueText: IuiFormat.number(_t),
          min: _min,
          max: _max,
          onChanged: (v) {
            setState(() => _t = v);
            widget.onFrameChanged?.call(v);
          },
        ),
        Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IuiQuietChip(
              dense: true,
              leading: AppIcon(_playing ? Icons.pause : Icons.play_arrow, size: 16),
              label: _playing
                  ? mozeT(context, 'Pause', '暂停')
                  : mozeT(context, 'Play', '播放'),
              selected: _playing,
              onTap: _toggle,
            ),
            IconButton(
              tooltip: mozeT(context, 'Previous frame', '上一帧'),
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _t = (_t - step).clamp(_min, _max).toDouble()),
              icon: const AppIcon(Icons.skip_previous, size: 18),
            ),
            IconButton(
              tooltip: mozeT(context, 'Next frame', '下一帧'),
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _t = (_t + step).clamp(_min, _max).toDouble()),
              icon: const AppIcon(Icons.skip_next, size: 18),
            ),
            for (final s in [0.5, 1.0, 2.0])
              IuiQuietChip(
                dense: true,
                label: '${IuiFormat.number(s)}×',
                selected: _speed == s,
                onTap: () => setState(() => _speed = s),
              ),
          ],
        ),
      ],
    );
  }
}

class _WaveFramePainter extends CustomPainter {
  const _WaveFramePainter({
    required this.expr,
    required this.t,
    required this.accent,
    required this.axisColor,
  });

  final String expr;
  final double t;
  final Color accent, axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    canvas.drawLine(Offset(10, cy), Offset(size.width - 10, cy), Paint()..color = axisColor);
    final path = Path();
    const n = 120;
    for (var i = 0; i <= n; i++) {
      final frac = i / n;
      final x = -math.pi * 2 + frac * math.pi * 4;
      final y = (evaluateMathExpression(expr, {'x': x, 't': t}) ?? 0).clamp(-2.5, 2.5);
      final px = 10 + frac * (size.width - 20);
      final py = cy - y * (size.height * 0.34);
      if (i == 0) {
        path.moveTo(px, py);
      } else {
        path.lineTo(px, py);
      }
    }
    canvas.drawPath(
      path,
      Paint()..color = accent..style = PaintingStyle.stroke..strokeWidth = 2.4,
    );
  }

  @override
  bool shouldRepaint(covariant _WaveFramePainter old) =>
      old.t != t || old.expr != expr;
}
