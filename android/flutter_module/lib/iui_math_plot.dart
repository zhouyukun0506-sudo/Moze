import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'features/iui/iui_tokens.dart';

String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? zh
        : en;

String stripFunctionAssignment(String raw) {
  var s = raw.trim();
  final fnAssign = RegExp(
      r'^(?:y|[A-Za-z][A-Za-z0-9_]*\s*\(\s*[A-Za-z][A-Za-z0-9_]*\s*\))\s*=\s*(.+)$');
  final m = fnAssign.firstMatch(s);
  if (m != null) s = m.group(1)!.trim();
  return s;
}

double? evaluateMathExpression(String source, Map<String, double> values) {
  if (source.length > 1024) return null;
  final segments = source.split(RegExp(r'[;\n]'));
  if (segments.length > 16) return null;
  final scope = <String, double>{
    for (final entry in values.entries)
      if (entry.value.isFinite) entry.key: entry.value,
  };
  final lowerScope = <String, double>{
    for (final entry in scope.entries) entry.key.toLowerCase(): entry.value,
  };
  double? last;
  for (final raw in segments) {
    var expr = raw.trim();
    if (expr.isEmpty) continue;
    if (expr.length > 512) return null;
    final fnDef = RegExp(
            r'^(?:y|[A-Za-z][A-Za-z0-9_]*\s*\(\s*x\s*\))\s*=\s*(.+)$',
            caseSensitive: false)
        .firstMatch(expr);
    if (fnDef != null) {
      expr = fnDef.group(1)!.trim();
    } else {
      final assign =
          RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$').firstMatch(expr);
      if (assign != null) {
        final v = _evalSingle(assign.group(2)!.trim(), scope, lowerScope);
        if (v == null || !v.isFinite) return null;
        final key = assign.group(1)!;
        scope[key] = v;
        lowerScope[key.toLowerCase()] = v;
        last = v;
        continue;
      }
      if (expr.contains('=')) {
        double? v;
        for (final candidate in expr
            .split('=')
            .map((p) => p.trim())
            .where((p) => p.isNotEmpty)) {
          v = _evalSingle(candidate, scope, lowerScope);
          if (v != null && v.isFinite) break;
        }
        if (v == null || !v.isFinite) return null;
        last = v;
        continue;
      }
      final colon = RegExp(r'^[^=:]+:\s*(.+)$').firstMatch(expr);
      if (colon != null) expr = colon.group(1)!.trim();
    }
    final v = _evalSingle(expr, scope, lowerScope);
    if (v == null || !v.isFinite) return null;
    last = v;
  }
  return last;
}

double? _evalSingle(
  String raw,
  Map<String, double> scope,
  Map<String, double> lowerScope,
) {
  final source = raw
      .replaceAll('×', '*')
      .replaceAll('÷', '/')
      .replaceAll('−', '-')
      .replaceAll('²', '^2')
      .replaceAll('³', '^3')
      .replaceAll('π', 'pi')
      .replaceAll('math.', '')
      .replaceAll('Math.', '')
      .replaceAll('**', '^')
      .replaceAll('%', '/100')
      .trim();
  if (source.isEmpty || source.length > 512) return null;
  try {
    final result = _MathParser(source, scope, lowerScope).parse();
    return (result.isFinite && result.abs() <= 1e12) ? result : null;
  } catch (_) {
    return null;
  }
}

class _MathParser {
  _MathParser(this.s, this.scope, this.lowerScope);
  final String s;
  final Map<String, double> scope;
  final Map<String, double> lowerScope;
  int pos = 0;
  int _depth = 0;
  static const int _maxDepth = 32;

  static const _functions = <String>{
    'sin',
    'cos',
    'tan',
    'asin',
    'acos',
    'atan',
    'sinh',
    'cosh',
    'tanh',
    'sqrt',
    'abs',
    'log',
    'log10',
    'lg',
    'ln',
    'exp',
    'round',
    'floor',
    'ceil',
    'sign',
    'min',
    'max',
    'pow',
  };

  double parse() {
    final value = _expr();
    _ws();
    if (pos != s.length) throw const FormatException();
    return value;
  }

  void _ws() {
    while (pos < s.length && s.codeUnitAt(pos) <= 32) {
      pos++;
    }
  }

  bool _eat(String ch) {
    _ws();
    if (pos < s.length && s[pos] == ch) {
      pos++;
      return true;
    }
    return false;
  }

  int? _peekNonWs() {
    var i = pos;
    while (i < s.length && s.codeUnitAt(i) <= 32) {
      i++;
    }
    return i < s.length ? s.codeUnitAt(i) : null;
  }

  bool _canStartImplicitFactor() {
    final c = _peekNonWs();
    if (c == null) return false;
    return c == 40 || // (
        (c >= 65 && c <= 90) || // A-Z
        (c >= 97 && c <= 122) || // a-z
        c == 95; // _
  }

  double _expr() {
    if (++_depth > _maxDepth) throw const FormatException();
    try {
      var value = _term();
      while (true) {
        if (_eat('+')) {
          value += _term();
        } else if (_eat('-')) {
          value -= _term();
        } else {
          break;
        }
      }
      return value;
    } finally {
      _depth--;
    }
  }

  double _term() {
    if (++_depth > _maxDepth) throw const FormatException();
    try {
      var value = _unary();
      while (true) {
        if (_eat('*')) {
          value *= _unary();
        } else if (_eat('/')) {
          final denom = _unary();
          if (denom == 0) return double.nan;
          value /= denom;
        } else if (_canStartImplicitFactor()) {
          value *= _unary();
        } else {
          break;
        }
      }
      return value;
    } finally {
      _depth--;
    }
  }

  double _unary() {
    if (++_depth > _maxDepth) throw const FormatException();
    try {
      if (_eat('-')) return -_unary();
      if (_eat('+')) return _unary();
      return _power();
    } finally {
      _depth--;
    }
  }

  double _power() {
    final base = _primary();
    if (_eat('^')) {
      final exp = _unary();
      final p = math.pow(base, exp).toDouble();
      return p.isFinite && p.abs() <= 1e12 ? p : double.nan;
    }
    return base;
  }

  double _primary() {
    _ws();
    if (_eat('(')) {
      final value = _expr();
      if (!_eat(')')) throw const FormatException();
      return value;
    }
    if (_eat('|')) {
      final value = _expr();
      if (!_eat('|')) throw const FormatException();
      return value.abs();
    }
    final numMatch =
        RegExp(r'^(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?').firstMatch(
      s.substring(pos),
    );
    if (numMatch != null) {
      pos += numMatch.group(0)!.length;
      return double.parse(numMatch.group(0)!);
    }
    final idMatch = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*').firstMatch(
      s.substring(pos),
    );
    if (idMatch != null) {
      final ident = idMatch.group(0)!;
      final lower = ident.toLowerCase();
      pos += ident.length;
      if (_functions.contains(lower) && _peekNonWs() == 40) {
        _eat('(');
        final args = <double>[_expr()];
        while (_eat(',')) {
          args.add(_expr());
        }
        if (!_eat(')')) throw const FormatException();
        return _callFunction(lower, args);
      }
      if (lower == 'pi') return math.pi;
      if (lower == 'tau') return math.pi * 2;
      if (lower == 'e') return scope['e'] ?? math.e;
      final val = scope[ident] ?? lowerScope[lower];
      if (val != null) return val;
      throw const FormatException();
    }
    throw const FormatException();
  }

  double _callFunction(String name, List<double> args) {
    final a = args[0];
    final b = args.length > 1 ? args[1] : null;
    switch (name) {
      case 'sin':
        return math.sin(a);
      case 'cos':
        return math.cos(a);
      case 'tan':
        return math.tan(a);
      case 'asin':
        return math.asin(a);
      case 'acos':
        return math.acos(a);
      case 'atan':
        return b != null ? math.atan2(a, b) : math.atan(a);
      case 'sinh':
        return (math.exp(a) - math.exp(-a)) / 2;
      case 'cosh':
        return (math.exp(a) + math.exp(-a)) / 2;
      case 'tanh':
        final ep = math.exp(a);
        final em = math.exp(-a);
        return (ep - em) / (ep + em);
      case 'sqrt':
        return a < 0 ? double.nan : math.sqrt(a);
      case 'abs':
        return a.abs();
      case 'ln':
        return a <= 0 ? double.nan : math.log(a);
      case 'log':
        if (a <= 0) return double.nan;
        if (b != null) return b <= 0 || b == 1 ? double.nan : math.log(a) / math.log(b);
        return math.log(a);
      case 'log10':
      case 'lg':
        return a <= 0 ? double.nan : math.log(a) / math.ln10;
      case 'exp':
        return math.exp(a);
      case 'round':
        return a.roundToDouble();
      case 'floor':
        return a.floorToDouble();
      case 'ceil':
        return a.ceilToDouble();
      case 'sign':
        return a > 0 ? 1 : (a < 0 ? -1 : 0);
      case 'min':
        return args.reduce(math.min);
      case 'max':
        return args.reduce(math.max);
      case 'pow':
        return b == null ? double.nan : math.pow(a, b).toDouble();
      default:
        throw const FormatException();
    }
  }
}

class _CurveSpec {
  const _CurveSpec({
    required this.label,
    required this.expr,
    required this.color,
  });

  final String label;
  final String expr;
  final Color color;
}

class _PlotData {
  const _PlotData({
    required this.curves,
    required this.seriesPoints,
    required this.xMin,
    required this.xMax,
    required this.yMin,
    required this.yMax,
  });

  final List<_CurveSpec> curves;
  final List<List<Offset?>> seriesPoints;
  final double xMin;
  final double xMax;
  final double yMin;
  final double yMax;
}

bool hasPlottableFunctionSpec(Map<String, Object?> root) {
  final kind = '${root['kind'] ?? ''}'.toLowerCase();
  if (kind == 'function') return true;
  if (root['functions'] is List && (root['functions'] as List).isNotEmpty) {
    return true;
  }
  if (root['curves'] is List && (root['curves'] as List).isNotEmpty) {
    return true;
  }
  final plot = root['plot'];
  if (plot is Map &&
      '${plot['mode'] ?? ''}'.toLowerCase() != 'complex-polar' &&
      ('${plot['expr'] ?? plot['expression'] ?? plot['formula'] ?? ''}'
              .trim()
              .isNotEmpty ||
          plot['functions'] is List ||
          plot['curves'] is List)) {
    return true;
  }
  final expr =
      '${root['expr'] ?? root['expression'] ?? root['formula'] ?? ''}'.trim();
  if (expr.isEmpty) return false;
  if (!RegExp(r'\bx\b', caseSensitive: false).hasMatch(expr)) return false;
  if (expr.contains(r'\') && !expr.contains('(')) return false;
  return evaluateMathExpression(stripFunctionAssignment(expr), {'x': 1.0}) !=
      null;
}

class IuiFunctionPlot extends StatefulWidget {
  const IuiFunctionPlot({
    required this.root,
    this.params = const {},
    super.key,
  });

  final Map<String, Object?> root;
  final Map<String, double> params;

  @override
  State<IuiFunctionPlot> createState() => _IuiFunctionPlotState();
}

class _IuiFunctionPlotState extends State<IuiFunctionPlot> {
  double? _cursorX;
  double _zoom = 1.0;
  final Set<int> _hidden = <int>{};

  List<_CurveSpec> _parseCurves(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);
    final out = <_CurveSpec>[];
    final plotMap = widget.root['plot'] is Map
        ? Map<String, Object?>.from(widget.root['plot'] as Map)
        : const <String, Object?>{};
    final listRaw = widget.root['functions'] ??
        widget.root['curves'] ??
        plotMap['functions'] ??
        plotMap['curves'];
    if (listRaw is List) {
      for (var i = 0; i < listRaw.length; i++) {
        final item = listRaw[i];
        String expr = '';
        String label = '';
        if (item is Map) {
          expr =
              '${item['expr'] ?? item['expression'] ?? item['formula'] ?? item['fn'] ?? item['y'] ?? ''}'
                  .trim();
          label = '${item['label'] ?? item['name'] ?? ''}'.trim();
        } else if (item != null) {
          expr = '$item'.trim();
        }
        final clean = stripFunctionAssignment(expr);
        if (clean.isEmpty || out.length >= 6) continue;
        out.add(_CurveSpec(
          label: label.isEmpty ? 'y = $clean' : label,
          expr: clean,
          color: palette[out.length % palette.length],
        ));
      }
    }
    if (out.isEmpty) {
      final raw = '${widget.root['expr'] ?? widget.root['expression'] ?? widget.root['formula'] ?? plotMap['expr'] ?? plotMap['expression'] ?? plotMap['formula'] ?? ''}'
          .trim();
      for (final part in raw.split(RegExp(r'[;\n]'))) {
        final clean = stripFunctionAssignment(part);
        if (clean.isEmpty || out.length >= 6) continue;
        out.add(_CurveSpec(
          label: 'y = $clean',
          expr: clean,
          color: palette[out.length % palette.length],
        ));
      }
    }
    return out;
  }

  (double, double) _rangePair(Object? pair, Object? lo, Object? hi,
      double defMin, double defMax) {
    double? a = lo is num && lo.isFinite ? lo.toDouble() : null;
    double? b = hi is num && hi.isFinite ? hi.toDouble() : null;
    if (pair is List && pair.length >= 2) {
      if (a == null && pair[0] is num && (pair[0] as num).isFinite) {
        a = (pair[0] as num).toDouble();
      }
      if (b == null && pair[1] is num && (pair[1] as num).isFinite) {
        b = (pair[1] as num).toDouble();
      }
    } else if (pair is Map) {
      final pMin = pair['min'];
      final pMax = pair['max'];
      if (a == null && pMin is num && pMin.isFinite) a = pMin.toDouble();
      if (b == null && pMax is num && pMax.isFinite) b = pMax.toDouble();
    }
    final minVal = (a ?? defMin).clamp(-1e6, 1e6).toDouble();
    final rawMax = (b != null && b > minVal) ? b : math.max(defMax, minVal + 2);
    final maxVal = rawMax.clamp(minVal + 1e-3, 1e6).toDouble();
    return (minVal, maxVal);
  }

  _PlotData _compute(BuildContext context) {
    final curves = _parseCurves(context);
    final plotMap = widget.root['plot'] is Map
        ? Map<String, Object?>.from(widget.root['plot'] as Map)
        : const <String, Object?>{};
    final baseDomain = _rangePair(
      widget.root['domain'] ??
          widget.root['xRange'] ??
          plotMap['domain'] ??
          plotMap['xRange'],
      widget.root['xMin'] ?? plotMap['xMin'],
      widget.root['xMax'] ?? plotMap['xMax'],
      -10,
      10,
    );
    final midX = (baseDomain.$1 + baseDomain.$2) / 2;
    final halfSpan = ((baseDomain.$2 - baseDomain.$1) / 2) / _zoom;
    final xMin = midX - halfSpan;
    final xMax = midX + halfSpan;

    const samples = 220;
    final series = <List<Offset?>>[];
    final finiteY = <double>[];
    for (var i = 0; i < curves.length; i++) {
      final pts = <Offset?>[];
      if (!_hidden.contains(i)) {
        for (var s = 0; s <= samples; s++) {
          final x = xMin + (xMax - xMin) * (s / samples);
          final y = evaluateMathExpression(curves[i].expr, {
            ...widget.params,
            'x': x,
          });
          if (y != null && y.isFinite && y.abs() < 1e6) {
            pts.add(Offset(x, y));
            finiteY.add(y);
          } else {
            pts.add(null);
          }
        }
      }
      series.add(pts);
    }

    final explicitY = widget.root['range'] ??
        widget.root['yRange'] ??
        plotMap['range'] ??
        plotMap['yRange'];
    final hasExplicitY = explicitY != null ||
        widget.root['yMin'] != null ||
        widget.root['yMax'] != null;
    double yMin;
    double yMax;
    if (hasExplicitY) {
      final pair = _rangePair(
          explicitY, widget.root['yMin'], widget.root['yMax'], -10, 10);
      yMin = pair.$1;
      yMax = pair.$2;
    } else if (finiteY.isEmpty) {
      yMin = -5;
      yMax = 5;
    } else {
      finiteY.sort();
      final loIdx = math.max(0, (finiteY.length * 0.04).floor());
      final hiIdx =
          math.min(finiteY.length - 1, (finiteY.length * 0.96).ceil());
      var rawMin = finiteY[loIdx];
      var rawMax = finiteY[hiIdx];
      if ((rawMax - rawMin).abs() < 1e-6) {
        rawMin -= 2;
        rawMax += 2;
      }
      final pad = (rawMax - rawMin) * 0.14;
      yMin = math.min(0, rawMin - pad);
      yMax = math.max(0, rawMax + pad);
      if (yMin == 0 && yMax == 0) {
        yMin = -1;
        yMax = 1;
      }
    }

    return _PlotData(
      curves: curves,
      seriesPoints: series,
      xMin: xMin,
      xMax: xMax,
      yMin: yMin,
      yMax: yMax,
    );
  }

  void _updateCursor(Offset local, double width, double xMin, double xMax) {
    const padLeft = 38.0;
    const padRight = 10.0;
    final plotWidth = math.max(1.0, width - padLeft - padRight);
    final fraction = ((local.dx - padLeft) / plotWidth).clamp(0.0, 1.0);
    setState(() => _cursorX = xMin + (xMax - xMin) * fraction);
  }

  String _fmt(double v) {
    if (!v.isFinite) return '—';
    if ((v - v.roundToDouble()).abs() < 1e-4) return '${v.round()}';
    if (v.abs() >= 100) return v.toStringAsFixed(1);
    return v.toStringAsFixed(2);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final data = _compute(context);
    if (data.curves.isEmpty) {
      return Text(_t(context, 'No plottable function', '没有可绘制的函数表达式'));
    }

    final readoutX = _cursorX;
    final readoutWidget = readoutX == null
        ? Text(
            _t(context, 'Drag across graph to inspect (x, y)',
                '左右滑动或点击曲线查看坐标'),
            style: Theme.of(context)
                .textTheme
                .labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          )
        : Wrap(spacing: 8, runSpacing: 4, children: [
            Text('x = ${_fmt(readoutX)}',
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(fontWeight: FontWeight.w600)),
            for (var i = 0; i < data.curves.length; i++)
              if (!_hidden.contains(i))
                Builder(builder: (context) {
                  final y = evaluateMathExpression(data.curves[i].expr, {
                    ...widget.params,
                    'x': readoutX,
                  });
                  return Text(
                    'y${data.curves.length > 1 ? '${i + 1}' : ''} = ${y == null ? '—' : _fmt(y)}',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: data.curves[i].color,
                        fontWeight: FontWeight.w600),
                  );
                }),
          ]);
    final controlsWidget = Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: _t(context, 'Zoom in', '放大'),
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        onPressed: () => setState(() => _zoom = math.min(8.0, _zoom * 1.5)),
        icon: const Icon(Icons.zoom_in),
      ),
      IconButton(
        tooltip: _t(context, 'Zoom out', '缩小'),
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        onPressed: () => setState(() => _zoom = math.max(0.25, _zoom / 1.5)),
        icon: const Icon(Icons.zoom_out),
      ),
      if (_zoom != 1.0 || _cursorX != null)
        IconButton(
          tooltip: _t(context, 'Reset view', '重置视图'),
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: () => setState(() {
            _zoom = 1.0;
            _cursorX = null;
          }),
          icon: const Icon(Icons.refresh),
        ),
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      LayoutBuilder(builder: (context, constraints) {
        final narrow = constraints.maxWidth < 300 ||
            MediaQuery.textScalerOf(context).scale(14) > 19;
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              readoutWidget,
              Align(alignment: Alignment.centerRight, child: controlsWidget),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: readoutWidget),
            controlsWidget,
          ],
        );
      }),
      const SizedBox(height: 6),
      LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : 320.0;
          return Semantics(
            label:
                '${_t(context, 'Function plot', '函数图像')}: ${data.curves.map((c) => c.label).join(', ')}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) =>
                  _updateCursor(d.localPosition, width, data.xMin, data.xMax),
              onHorizontalDragDown: (d) =>
                  _updateCursor(d.localPosition, width, data.xMin, data.xMax),
              onHorizontalDragUpdate: (d) =>
                  _updateCursor(d.localPosition, width, data.xMin, data.xMax),
              child: Container(
                height: 220,
                width: width,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: const BorderRadius.all(Radius.circular(16)),
                ),
                child: CustomPaint(
                  painter: _FunctionPlotPainter(
                    data: data,
                    hidden: _hidden,
                    cursorX: _cursorX,
                    params: widget.params,
                    gridColor: scheme.outlineVariant.withValues(alpha: .45),
                    axisColor: scheme.onSurfaceVariant.withValues(alpha: .75),
                    labelStyle: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant, fontSize: 10) ??
                        const TextStyle(fontSize: 10),
                  ),
                ),
              ),
            ),
          );
        },
      ),
      if (data.curves.isNotEmpty) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (var i = 0; i < data.curves.length; i++)
            IuiQuietChip(
              dense: true,
              dotColor: data.curves[i].color,
              label: data.curves[i].label,
              selected: !_hidden.contains(i),
              onTap: () => setState(() {
                if (_hidden.contains(i)) {
                  _hidden.remove(i);
                } else {
                  _hidden.add(i);
                }
              }),
            ),
        ]),
      ],
    ]);
  }
}

class _FunctionPlotPainter extends CustomPainter {
  _FunctionPlotPainter({
    required this.data,
    required this.hidden,
    required this.cursorX,
    required this.params,
    required this.gridColor,
    required this.axisColor,
    required this.labelStyle,
  });

  final _PlotData data;
  final Set<int> hidden;
  final double? cursorX;
  final Map<String, double> params;
  final Color gridColor;
  final Color axisColor;
  final TextStyle labelStyle;

  static const _padLeft = 38.0;
  static const _padRight = 10.0;
  static const _padTop = 10.0;
  static const _padBottom = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(
      _padLeft,
      _padTop,
      math.max(_padLeft + 10, size.width - _padRight),
      math.max(_padTop + 10, size.height - _padBottom),
    );
    final xSpan = math.max(1e-9, data.xMax - data.xMin);
    final ySpan = math.max(1e-9, data.yMax - data.yMin);
    double toPxX(double x) => plot.left + ((x - data.xMin) / xSpan) * plot.width;
    double toPxY(double y) =>
        plot.bottom - ((y - data.yMin) / ySpan) * plot.height;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final gx = plot.left + plot.width * (i / 4);
      canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), gridPaint);
      final valX = data.xMin + xSpan * (i / 4);
      _drawText(canvas, _tickLabel(valX), Offset(gx, plot.bottom + 3), centerX: true);

      final gy = plot.top + plot.height * (i / 4);
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), gridPaint);
      final valY = data.yMax - ySpan * (i / 4);
      _drawText(canvas, _tickLabel(valY), Offset(plot.left - 4, gy - 6), rightAlign: true);
    }

    final axisPaint = Paint()
      ..color = axisColor
      ..strokeWidth = 1.4;
    if (data.xMin <= 0 && data.xMax >= 0) {
      final ox = toPxX(0);
      canvas.drawLine(Offset(ox, plot.top), Offset(ox, plot.bottom), axisPaint);
    }
    if (data.yMin <= 0 && data.yMax >= 0) {
      final oy = toPxY(0);
      canvas.drawLine(Offset(plot.left, oy), Offset(plot.right, oy), axisPaint);
    }

    canvas.save();
    canvas.clipRect(plot);
    for (var s = 0; s < data.seriesPoints.length; s++) {
      if (hidden.contains(s)) continue;
      final pts = data.seriesPoints[s];
      final paint = Paint()
        ..color = data.curves[s].color
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      Path? path;
      Offset? prevRaw;
      for (final raw in pts) {
        if (raw == null ||
            (prevRaw != null && (raw.dy - prevRaw.dy).abs() > ySpan * 1.35)) {
          if (path != null) canvas.drawPath(path, paint);
          path = null;
          prevRaw = raw;
          if (raw == null) continue;
        }
        final px = Offset(toPxX(raw.dx), toPxY(raw.dy));
        if (path == null) {
          path = Path()..moveTo(px.dx, px.dy);
        } else {
          path.lineTo(px.dx, px.dy);
        }
        prevRaw = raw;
      }
      if (path != null) canvas.drawPath(path, paint);
    }

    final cx = cursorX;
    if (cx != null && cx >= data.xMin && cx <= data.xMax) {
      final cpx = toPxX(cx);
      canvas.drawLine(
        Offset(cpx, plot.top),
        Offset(cpx, plot.bottom),
        Paint()
          ..color = axisColor.withValues(alpha: .65)
          ..strokeWidth = 1.2,
      );
      for (var s = 0; s < data.curves.length; s++) {
        if (hidden.contains(s)) continue;
        final cy = evaluateMathExpression(data.curves[s].expr, {
          ...params,
          'x': cx,
        });
        if (cy != null && cy.isFinite) {
          final py = toPxY(cy);
          if (py >= plot.top - 4 && py <= plot.bottom + 4) {
            canvas.drawCircle(
                Offset(cpx, py), 4.5, Paint()..color = data.curves[s].color);
            canvas.drawCircle(
              Offset(cpx, py),
              2.0,
              Paint()..color = Colors.white,
            );
          }
        }
      }
    }
    canvas.restore();
  }

  String _tickLabel(double v) {
    if (v.abs() < 1e-6) return '0';
    if ((v - v.roundToDouble()).abs() < 0.05) return '${v.round()}';
    return v.toStringAsFixed(1);
  }

  void _drawText(Canvas canvas, String text, Offset pos,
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
  bool shouldRepaint(covariant _FunctionPlotPainter old) =>
      old.data != data ||
      old.cursorX != cursorX ||
      old.hidden.length != hidden.length ||
      old.gridColor != gridColor;
}
