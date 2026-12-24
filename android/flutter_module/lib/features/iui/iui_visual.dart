import 'dart:math' as math;

import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../iui_math_plot.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

const int _kMaxCurves = 6;
const int _kMaxPoints = 24;
const int _kMaxShades = 4;
const int _kMaxTangents = 6;
const int _kMaxVLines = 8;
const int _kMaxSegments = 32;
const int _kMaxPolygons = 8;
const int _kMaxPolyVertices = 24;
const int _kMaxCircles = 8;
const int _kMaxAngles = 16;
const int _kMaxRightAngles = 16;
const int _kMaxVectors = 16;
const int _kMaxIntervals = 16;
const int _kMaxRegions = 16;
const double _kMaxCoord = 1e6;
const int _kCurveSamples = 140;
const int _kShadeSamples = 64;

double? _finiteCoord(Object? raw) {
  final v = iuiAsFiniteDouble(raw);
  if (v == null || !v.isFinite || v.abs() > _kMaxCoord) return null;
  return v;
}

Offset? _parseOffset(Object? raw, [Map<String, Offset>? named]) {
  if (raw is String && named != null) {
    return named[raw.trim()];
  }
  if (raw is List && raw.length >= 2) {
    final x = _finiteCoord(raw[0]);
    final y = _finiteCoord(raw[1]);
    if (x != null && y != null) return Offset(x, y);
    return null;
  }
  if (raw is Map) {
    final x = _finiteCoord(raw['x']);
    final y = _finiteCoord(raw['y']);
    if (x != null && y != null) return Offset(x, y);
  }
  return null;
}

String _fmtNum(double v) {
  if (!v.isFinite) return '—';
  final clean = v.abs() < 1e-7 ? 0.0 : v;
  if ((clean - clean.roundToDouble()).abs() < 1e-4) return '${clean.round()}';
  if (clean.abs() >= 100) return clean.toStringAsFixed(1);
  final s = clean.toStringAsFixed(2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

String _shortText(String raw, [int maxChars = 48]) {
  final s = raw.trim();
  if (s.length <= maxChars) return s;
  return '${s.substring(0, maxChars - 1)}…';
}

/// Infers one of the 4 teaching visual types (`function`, `geometry`,
/// `vector`, `number-line`) or returns an explicit unrecognized type string
/// so callers never silently draw a wrong figure.
String? inferIuiVisualType(Map<String, Object?> raw) {
  final explicit = iuiString(
    raw['visualType'] ??
        raw['diagramType'] ??
        raw['plotType'] ??
        raw['chartType'] ??
        raw['variant'] ??
        raw['type'],
  ).toLowerCase();

  if (explicit.isNotEmpty &&
      explicit != 'visual' &&
      explicit != 'figure' &&
      explicit != 'intelligence-ui') {
    return switch (explicit) {
      'function' ||
      'curve' ||
      'curves' ||
      'integral' ||
      'calculus' ||
      'cartesian' ||
      'fx' ||
      'graph' =>
        'function',
      'geometry' ||
      'polygon' ||
      'triangle' ||
      'circle-geometry' ||
      'plane-geometry' ||
      'shape' =>
        'geometry',
      'vector' ||
      'vectors' ||
      'force' ||
      'forces' ||
      'physics' ||
      'fbd' ||
      'free-body' =>
        'vector',
      'number-line' ||
      'numberline' ||
      'number_line' ||
      'interval' ||
      'intervals' ||
      'inequality' ||
      'inequalities' =>
        'number-line',
      _ => explicit,
    };
  }

  if (raw['intervals'] is List || raw['regions'] is List || raw['signs'] is List) {
    return 'number-line';
  }
  if (raw['vectors'] is List || raw['forces'] is List) {
    return 'vector';
  }
  if (raw['polygons'] is List ||
      raw['rightAngles'] is List ||
      raw['segments'] is List ||
      raw['circles'] is List ||
      raw['vertices'] != null) {
    return 'geometry';
  }
  if (raw['curves'] is List ||
      raw['functions'] is List ||
      raw['shade'] != null ||
      raw['shaded'] != null ||
      raw['integrals'] is List ||
      raw['tangents'] is List ||
      iuiString(raw['expr'] ?? raw['expression'] ?? raw['formula'] ?? raw['fn'])
          .isNotEmpty) {
    return 'function';
  }
  return null;
}

sealed class IuiVisualPlan {
  const IuiVisualPlan({required this.visualType, required this.caption});
  final String visualType;
  final String caption;
}

final class IuiInvalidVisualPlan extends IuiVisualPlan {
  const IuiInvalidVisualPlan({
    required super.visualType,
    required super.caption,
    required this.reasonEn,
    required this.reasonZh,
    this.altText = '',
  });
  final String reasonEn;
  final String reasonZh;
  final String altText;
}

final class IuiFunctionCurve {
  const IuiFunctionCurve({
    required this.expr,
    required this.label,
    required this.dashed,
    required this.samples,
    this.minX,
    this.maxX,
  });
  final String expr;
  final String label;
  final bool dashed;
  final double? minX;
  final double? maxX;
  final List<Offset?> samples;
}

final class IuiFunctionShade {
  const IuiFunctionShade({
    required this.from,
    required this.to,
    required this.expr,
    required this.label,
    required this.upper,
    required this.lower,
    this.lowerExpr,
  });
  final double from;
  final double to;
  final String expr;
  final String? lowerExpr;
  final String label;
  final List<Offset> upper;
  final List<Offset> lower;
}

final class IuiFunctionTangent {
  const IuiFunctionTangent({
    required this.atX,
    required this.atY,
    required this.slope,
    required this.label,
    required this.p1,
    required this.p2,
  });
  final double atX;
  final double atY;
  final double slope;
  final String label;
  final Offset p1;
  final Offset p2;
}

final class IuiFunctionPoint {
  const IuiFunctionPoint({
    required this.x,
    required this.y,
    required this.label,
    required this.hollow,
    required this.dropLines,
    required this.note,
  });
  final double x;
  final double y;
  final String label;
  final bool hollow;
  final bool dropLines;
  final String note;
}

final class IuiFunctionVisualPlan extends IuiVisualPlan {
  const IuiFunctionVisualPlan({
    required super.caption,
    required this.curves,
    required this.shades,
    required this.tangents,
    required this.points,
    required this.vlines,
    required this.hlines,
    required this.xMin,
    required this.xMax,
    required this.yMin,
    required this.yMax,
    required this.xLabel,
    required this.yLabel,
  }) : super(visualType: 'function');

  final List<IuiFunctionCurve> curves;
  final List<IuiFunctionShade> shades;
  final List<IuiFunctionTangent> tangents;
  final List<IuiFunctionPoint> points;
  final List<({double x, String label})> vlines;
  final List<({double y, String label})> hlines;
  final double xMin;
  final double xMax;
  final double yMin;
  final double yMax;
  final String xLabel;
  final String yLabel;
}

final class IuiGeoPoint {
  const IuiGeoPoint({
    required this.id,
    required this.pos,
    required this.label,
    required this.showCoord,
    required this.hollow,
    required this.note,
  });
  final String id;
  final Offset pos;
  final String label;
  final bool showCoord;
  final bool hollow;
  final String note;
}

final class IuiGeoSegment {
  const IuiGeoSegment({
    required this.a,
    required this.b,
    required this.label,
    required this.style,
    required this.tickMarks,
    required this.note,
  });
  final Offset a;
  final Offset b;
  final String label;
  final String style;
  final int tickMarks;
  final String note;
}

final class IuiGeoPolygon {
  const IuiGeoPolygon({
    required this.vertices,
    required this.fill,
    required this.dashed,
    required this.label,
  });
  final List<Offset> vertices;
  final bool fill;
  final bool dashed;
  final String label;
}

final class IuiGeoCircle {
  const IuiGeoCircle({
    required this.center,
    required this.radius,
    required this.label,
    required this.dashed,
  });
  final Offset center;
  final double radius;
  final String label;
  final bool dashed;
}

final class IuiGeoRightAngle {
  const IuiGeoRightAngle({
    required this.vertex,
    required this.p1,
    required this.p2,
    required this.label,
  });
  final Offset vertex;
  final Offset p1;
  final Offset p2;
  final String label;
}

final class IuiGeoAngle {
  const IuiGeoAngle({
    required this.vertex,
    required this.p1,
    required this.p2,
    required this.label,
    required this.doubleArc,
    required this.reflex,
    required this.note,
  });
  final Offset vertex;
  final Offset p1;
  final Offset p2;
  final String label;
  final bool doubleArc;
  final bool reflex;
  final String note;
}

final class IuiGeometryVisualPlan extends IuiVisualPlan {
  const IuiGeometryVisualPlan({
    required super.caption,
    required this.points,
    required this.polygons,
    required this.segments,
    required this.circles,
    required this.rightAngles,
    required this.angles,
    required this.showAxes,
    required this.showGrid,
    required this.xMin,
    required this.xMax,
    required this.yMin,
    required this.yMax,
  }) : super(visualType: 'geometry');

  final List<IuiGeoPoint> points;
  final List<IuiGeoPolygon> polygons;
  final List<IuiGeoSegment> segments;
  final List<IuiGeoCircle> circles;
  final List<IuiGeoRightAngle> rightAngles;
  final List<IuiGeoAngle> angles;
  final bool showAxes;
  final bool showGrid;
  final double xMin;
  final double xMax;
  final double yMin;
  final double yMax;
}

final class IuiVectorItem {
  const IuiVectorItem({
    required this.id,
    required this.label,
    required this.origin,
    required this.dx,
    required this.dy,
    required this.magnitude,
    required this.angleDeg,
    required this.dashed,
    required this.role,
    required this.showComponents,
    required this.componentAxisDeg,
    required this.xCompLabel,
    required this.yCompLabel,
    required this.note,
  });
  final String id;
  final String label;
  final Offset origin;
  final double dx;
  final double dy;
  final double magnitude;
  final double angleDeg;
  final bool dashed;
  final String role;
  final bool showComponents;
  final double componentAxisDeg;
  final String xCompLabel;
  final String yCompLabel;
  final String note;
}

final class IuiVectorVisualPlan extends IuiVisualPlan {
  const IuiVectorVisualPlan({
    required super.caption,
    required this.vectors,
    required this.angles,
    required this.showAxes,
    required this.axesAngleDeg,
    required this.xLabel,
    required this.yLabel,
    required this.bodyType,
    required this.bodyLabel,
    required this.bodyAt,
    required this.slopeDeg,
    required this.xMin,
    required this.xMax,
    required this.yMin,
    required this.yMax,
  }) : super(visualType: 'vector');

  final List<IuiVectorItem> vectors;
  final List<({Offset origin, double fromDeg, double toDeg, String label})>
      angles;
  final bool showAxes;
  final double axesAngleDeg;
  final String xLabel;
  final String yLabel;
  final String? bodyType;
  final String bodyLabel;
  final Offset bodyAt;
  final double? slopeDeg;
  final double xMin;
  final double xMax;
  final double yMin;
  final double yMax;
}

final class IuiIntervalItem {
  const IuiIntervalItem({
    required this.from,
    required this.to,
    required this.leftOpen,
    required this.rightOpen,
    required this.label,
    required this.row,
    required this.role,
    required this.note,
  });
  final double? from;
  final double? to;
  final bool leftOpen;
  final bool rightOpen;
  final String label;
  final int row;
  final String role;
  final String note;
}

final class IuiNumberRegion {
  const IuiNumberRegion({
    required this.from,
    required this.to,
    required this.sign,
    required this.label,
  });
  final double? from;
  final double? to;
  final String sign;
  final String label;
}

final class IuiNumberPoint {
  const IuiNumberPoint({
    required this.x,
    required this.label,
    required this.open,
    required this.note,
  });
  final double x;
  final String label;
  final bool open;
  final String note;
}

final class IuiNumberLineVisualPlan extends IuiVisualPlan {
  const IuiNumberLineVisualPlan({
    required super.caption,
    required this.minX,
    required this.maxX,
    required this.ticks,
    required this.intervals,
    required this.regions,
    required this.points,
    required this.axisLabel,
  }) : super(visualType: 'number-line');

  final double minX;
  final double maxX;
  final List<double> ticks;
  final List<IuiIntervalItem> intervals;
  final List<IuiNumberRegion> regions;
  final List<IuiNumberPoint> points;
  final String axisLabel;
}

/// Validates and compiles a visual spec into a safe, bounded render plan.
IuiVisualPlan buildIuiVisualPlan(Map<String, Object?> raw) {
  final caption = iuiString(raw['caption'] ?? raw['subtitle'] ?? raw['title']);
  final alt = iuiString(raw['alt'] ?? raw['altText'] ?? raw['description']);
  final type = inferIuiVisualType(raw);
  if (type == null) {
    return IuiInvalidVisualPlan(
      visualType: 'unknown',
      caption: caption,
      altText: alt,
      reasonEn: 'Figure specification is incomplete.',
      reasonZh: '示意图缺少必要参数。',
    );
  }
  return switch (type) {
    'function' => _buildFunctionPlan(raw, caption, alt),
    'geometry' => _buildGeometryPlan(raw, caption, alt),
    'vector' => _buildVectorPlan(raw, caption, alt),
    'number-line' => _buildNumberLinePlan(raw, caption, alt),
    _ => IuiInvalidVisualPlan(
        visualType: type,
        caption: caption,
        altText: alt,
        reasonEn: 'Unsupported figure type: $type.',
        reasonZh: '暂不支持该示意图类型：$type。',
      ),
  };
}

bool isValidIuiVisualSpec(Map<String, Object?> raw) =>
    buildIuiVisualPlan(raw) is! IuiInvalidVisualPlan;

(double, double)? _parseRangePair(Object? pair, Object? lo, Object? hi) {
  if (pair != null && pair is! List && pair is! Map) return null;
  double? a;
  double? b;
  if (lo != null) {
    a = _finiteCoord(lo);
    if (a == null) return null;
  }
  if (hi != null) {
    b = _finiteCoord(hi);
    if (b == null) return null;
  }
  if (pair is List) {
    if (pair.length < 2) return null;
    a ??= _finiteCoord(pair[0]);
    b ??= _finiteCoord(pair[1]);
    if (a == null || b == null) return null;
  } else if (pair is Map) {
    a ??= _finiteCoord(pair['min'] ?? pair['from']);
    b ??= _finiteCoord(pair['max'] ?? pair['to']);
    if (a == null || b == null) return null;
  }
  if (a == null || b == null) return null;
  if (b <= a) return null;
  return (a, b);
}

IuiVisualPlan _buildFunctionPlan(
    Map<String, Object?> raw, String caption, String alt) {
  final rawCurves = raw['curves'] ?? raw['functions'];
  if (rawCurves != null && rawCurves is! List) {
    return IuiInvalidVisualPlan(
      visualType: 'function',
      caption: caption,
      altText: alt,
      reasonEn: 'Invalid curves list.',
      reasonZh: '函数曲线列表格式无效。',
    );
  }
  final parsedCurveSpecs = <({
    String expr,
    String label,
    bool dashed,
    double? minX,
    double? maxX
  })>[];

  if (rawCurves is List) {
    if (rawCurves.length > _kMaxCurves) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many curves in one figure.',
        reasonZh: '单张函数图的曲线数量超出上限。',
      );
    }
    for (final item in rawCurves) {
      String expr = '';
      String label = '';
      bool dashed = false;
      double? cMin;
      double? cMax;
      if (item is Map) {
        expr = iuiString(
            item['expr'] ?? item['expression'] ?? item['formula'] ?? item['fn']);
        label = iuiString(item['label'] ?? item['name']);
        dashed = iuiString(item['style']).toLowerCase() == 'dashed' ||
            item['dashed'] == true;
        if (item['domain'] != null) {
          final pair = _parseRangePair(item['domain'], null, null);
          if (pair == null) {
            return IuiInvalidVisualPlan(
              visualType: 'function',
              caption: caption,
              altText: alt,
              reasonEn: 'Invalid curve domain.',
              reasonZh: '曲线定义域无效。',
            );
          }
          cMin = pair.$1;
          cMax = pair.$2;
        }
      } else if (item is String) {
        expr = item.trim();
      }
      final clean = stripFunctionAssignment(expr);
      if (clean.isEmpty || clean.length > 512) {
        return IuiInvalidVisualPlan(
          visualType: 'function',
          caption: caption,
          altText: alt,
          reasonEn: 'Missing or invalid function expression.',
          reasonZh: '函数表达式缺失或格式无效。',
        );
      }
      parsedCurveSpecs.add((
        expr: clean,
        label: label.isEmpty ? 'y = $clean' : label,
        dashed: dashed,
        minX: cMin,
        maxX: cMax,
      ));
    }
  } else {
    final singleExpr = stripFunctionAssignment(
        iuiString(raw['expr'] ?? raw['expression'] ?? raw['formula'] ?? raw['fn']));
    if (singleExpr.isNotEmpty) {
      parsedCurveSpecs.add((
        expr: singleExpr,
        label: iuiString(raw['exprLabel']).isEmpty
            ? 'y = $singleExpr'
            : iuiString(raw['exprLabel']),
        dashed: false,
        minX: null,
        maxX: null,
      ));
    }
  }

  // Validate domain
  double xMin = -5;
  double xMax = 5;
  final hasExplicitX = raw['domain'] != null ||
      raw['xRange'] != null ||
      raw['xMin'] != null ||
      raw['xMax'] != null;
  if (hasExplicitX) {
    final pair = _parseRangePair(
        raw['domain'] ?? raw['xRange'], raw['xMin'], raw['xMax']);
    if (pair == null) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Invalid x-axis domain.',
        reasonZh: '函数图像 x 轴区间无效。',
      );
    }
    xMin = pair.$1;
    xMax = pair.$2;
  }

  final rawShades = raw['shade'] ?? raw['shaded'] ?? raw['integrals'];
  final shadeSpecs = <Map<String, Object?>>[];
  if (rawShades is Map) {
    shadeSpecs.add(Map<String, Object?>.from(rawShades));
  } else if (rawShades is List) {
    if (rawShades.length > _kMaxShades) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many shaded regions.',
        reasonZh: '阴影区间数量超出上限。',
      );
    }
    for (final s in rawShades) {
      if (s is Map) shadeSpecs.add(Map<String, Object?>.from(s));
    }
  } else if (rawShades != null) {
    return IuiInvalidVisualPlan(
      visualType: 'function',
      caption: caption,
      altText: alt,
      reasonEn: 'Invalid shaded region specification.',
      reasonZh: '阴影区域参数无效。',
    );
  }

  final rawTangents = raw['tangents'] ?? raw['tangent'];
  final tangentSpecs = <Map<String, Object?>>[];
  if (rawTangents is Map) {
    tangentSpecs.add(Map<String, Object?>.from(rawTangents));
  } else if (rawTangents is List) {
    if (rawTangents.length > _kMaxTangents) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many tangents.',
        reasonZh: '切线数量超出上限。',
      );
    }
    for (final t in rawTangents) {
      if (t is Map) tangentSpecs.add(Map<String, Object?>.from(t));
    }
  } else if (rawTangents != null) {
    return IuiInvalidVisualPlan(
      visualType: 'function',
      caption: caption,
      altText: alt,
      reasonEn: 'Invalid tangent specification.',
      reasonZh: '切线参数无效。',
    );
  }

  final rawPoints = raw['points'] ?? raw['keyPoints'] ?? raw['markers'];
  if (rawPoints != null && rawPoints is! List) {
    return IuiInvalidVisualPlan(
      visualType: 'function',
      caption: caption,
      altText: alt,
      reasonEn: 'Invalid key points list.',
      reasonZh: '关键点列表格式无效。',
    );
  }
  final pointSpecs = (rawPoints is List) ? rawPoints : const [];
  if (pointSpecs.length > _kMaxPoints) {
    return IuiInvalidVisualPlan(
      visualType: 'function',
      caption: caption,
      altText: alt,
      reasonEn: 'Too many key points.',
      reasonZh: '关键点数量超出上限。',
    );
  }

  // If domain not explicit, infer around shades/tangents/points
  if (!hasExplicitX) {
    final xs = <double>[];
    for (final s in shadeSpecs) {
      final a = _finiteCoord(s['from'] ?? s['a']);
      final b = _finiteCoord(s['to'] ?? s['b']);
      if (a != null) xs.add(a);
      if (b != null) xs.add(b);
    }
    for (final t in tangentSpecs) {
      final at = _finiteCoord(t['at'] ?? t['x']);
      if (at != null) xs.add(at);
    }
    for (final p in pointSpecs) {
      if (p is Map) {
        final px = _finiteCoord(p['x']);
        if (px != null) xs.add(px);
      } else if (p is List && p.isNotEmpty) {
        final px = _finiteCoord(p[0]);
        if (px != null) xs.add(px);
      }
    }
    if (xs.isNotEmpty) {
      final lo = xs.reduce(math.min);
      final hi = xs.reduce(math.max);
      final span = math.max(2.0, hi - lo);
      xMin = lo - span * 0.35;
      xMax = hi + span * 0.35;
    }
  }

  final finiteY = <double>[];
  final compiledCurves = <IuiFunctionCurve>[];
  for (final spec in parsedCurveSpecs) {
    final cMin = spec.minX ?? xMin;
    final cMax = spec.maxX ?? xMax;
    if (cMax <= cMin) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Invalid curve domain.',
        reasonZh: '曲线定义域区间无效。',
      );
    }
    final pts = <Offset?>[];
    var validCount = 0;
    for (var s = 0; s <= _kCurveSamples; s++) {
      final x = cMin + (cMax - cMin) * (s / _kCurveSamples);
      final y = evaluateMathExpression(spec.expr, {'x': x});
      if (y != null && y.isFinite && y.abs() <= _kMaxCoord) {
        pts.add(Offset(x, y));
        finiteY.add(y);
        validCount++;
      } else {
        pts.add(null);
      }
    }
    if (validCount < 2) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Expression "${spec.expr}" could not be evaluated.',
        reasonZh: '表达式 "${spec.expr}" 无法求值。',
      );
    }
    compiledCurves.add(IuiFunctionCurve(
      expr: spec.expr,
      label: spec.label,
      dashed: spec.dashed,
      minX: spec.minX,
      maxX: spec.maxX,
      samples: pts,
    ));
  }

  final fallbackExpr =
      compiledCurves.isNotEmpty ? compiledCurves.first.expr : '';

  final compiledShades = <IuiFunctionShade>[];
  for (final s in shadeSpecs) {
    final from = _finiteCoord(s['from'] ?? s['a'] ?? s['min']);
    final to = _finiteCoord(s['to'] ?? s['b'] ?? s['max']);
    final expr = stripFunctionAssignment(
        iuiString(s['expr'] ?? s['upperExpr'] ?? s['fn']).isNotEmpty
            ? iuiString(s['expr'] ?? s['upperExpr'] ?? s['fn'])
            : fallbackExpr);
    final lowerExprRaw = stripFunctionAssignment(iuiString(s['lowerExpr']));
    if (from == null || to == null || to <= from || expr.isEmpty) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Shaded interval bounds are invalid.',
        reasonZh: '阴影积分上下限无效。',
      );
    }
    final upper = <Offset>[];
    final lower = <Offset>[];
    for (var i = 0; i <= _kShadeSamples; i++) {
      final x = from + (to - from) * (i / _kShadeSamples);
      final yu = evaluateMathExpression(expr, {'x': x});
      final yl = lowerExprRaw.isEmpty
          ? 0.0
          : evaluateMathExpression(lowerExprRaw, {'x': x});
      if (yu == null ||
          !yu.isFinite ||
          yu.abs() > _kMaxCoord ||
          yl == null ||
          !yl.isFinite ||
          yl.abs() > _kMaxCoord) {
        return IuiInvalidVisualPlan(
          visualType: 'function',
          caption: caption,
          altText: alt,
          reasonEn: 'Shaded region is undefined on [$from, $to].',
          reasonZh: '阴影函数在区间 [${_fmtNum(from)}, ${_fmtNum(to)}] 内无定义。',
        );
      }
      upper.add(Offset(x, yu));
      lower.add(Offset(x, yl));
      finiteY.add(yu);
      finiteY.add(yl);
    }
    compiledShades.add(IuiFunctionShade(
      from: from,
      to: to,
      expr: expr,
      lowerExpr: lowerExprRaw.isEmpty ? null : lowerExprRaw,
      label: iuiString(s['label']),
      upper: upper,
      lower: lower,
    ));
  }

  final compiledTangents = <IuiFunctionTangent>[];
  for (final t in tangentSpecs) {
    final atX = _finiteCoord(t['at'] ?? t['x']);
    final expr = stripFunctionAssignment(
        iuiString(t['expr'] ?? t['fn']).isNotEmpty
            ? iuiString(t['expr'] ?? t['fn'])
            : fallbackExpr);
    if (atX == null) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Tangent point x is invalid.',
        reasonZh: '切点坐标无效。',
      );
    }
    final atY = _finiteCoord(t['y']) ??
        (expr.isEmpty ? null : evaluateMathExpression(expr, {'x': atX}));
    double? slope = _finiteCoord(t['slope'] ?? t['m']);
    if (slope == null && expr.isNotEmpty) {
      final h = math.max(1e-4, (xMax - xMin) * 1e-4);
      final yPlus = evaluateMathExpression(expr, {'x': atX + h});
      final yMinus = evaluateMathExpression(expr, {'x': atX - h});
      if (yPlus != null && yMinus != null && yPlus.isFinite && yMinus.isFinite) {
        slope = (yPlus - yMinus) / (2 * h);
      }
    }
    if (atY == null || slope == null || !slope.isFinite) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Could not determine tangent line at x = ${_fmtNum(atX)}.',
        reasonZh: '无法确定 x = ${_fmtNum(atX)} 处的切线斜率。',
      );
    }
    final halfSpan = (_finiteCoord(t['span']) ?? (xMax - xMin) * 0.32).abs();
    final x1 = math.max(xMin, atX - halfSpan);
    final x2 = math.min(xMax, atX + halfSpan);
    final y1 = atY + slope * (x1 - atX);
    final y2 = atY + slope * (x2 - atX);
    finiteY.addAll([atY, y1, y2]);
    compiledTangents.add(IuiFunctionTangent(
      atX: atX,
      atY: atY,
      slope: slope,
      label: iuiString(t['label']),
      p1: Offset(x1, y1),
      p2: Offset(x2, y2),
    ));
  }

  final compiledPoints = <IuiFunctionPoint>[];
  for (final p in pointSpecs) {
    double? px;
    double? py;
    String label = '';
    bool hollow = false;
    bool dropLines = false;
    String note = '';
    String expr = fallbackExpr;
    if (p is Map) {
      px = _finiteCoord(p['x']);
      if (p['expr'] != null) expr = stripFunctionAssignment(iuiString(p['expr']));
      py = p['y'] != null
          ? _finiteCoord(p['y'])
          : (px != null && expr.isNotEmpty
              ? evaluateMathExpression(expr, {'x': px})
              : null);
      label = iuiString(p['label'] ?? p['name']);
      hollow = p['hollow'] == true || p['open'] == true;
      dropLines = p['dropLines'] == true || p['guides'] == true;
      note = iuiString(p['note']);
    } else if (p is List && p.length >= 2) {
      px = _finiteCoord(p[0]);
      py = _finiteCoord(p[1]);
    }
    if (px == null || py == null || !py.isFinite || py.abs() > _kMaxCoord) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Key point coordinates are invalid.',
        reasonZh: '关键点坐标无效。',
      );
    }
    finiteY.add(py);
    compiledPoints.add(IuiFunctionPoint(
      x: px,
      y: py,
      label: label.isEmpty ? '(${_fmtNum(px)}, ${_fmtNum(py)})' : label,
      hollow: hollow,
      dropLines: dropLines,
      note: note,
    ));
  }

  final vlines = <({double x, String label})>[];
  if (raw['vlines'] is List) {
    for (final v in (raw['vlines'] as List).take(_kMaxVLines)) {
      final x = v is Map ? _finiteCoord(v['x'] ?? v['value']) : _finiteCoord(v);
      if (x != null) {
        vlines.add((x: x, label: v is Map ? iuiString(v['label']) : 'x=${_fmtNum(x)}'));
      }
    }
  }
  final hlines = <({double y, String label})>[];
  if (raw['hlines'] is List) {
    for (final h in (raw['hlines'] as List).take(_kMaxVLines)) {
      final y = h is Map ? _finiteCoord(h['y'] ?? h['value']) : _finiteCoord(h);
      if (y != null) {
        finiteY.add(y);
        hlines.add((y: y, label: h is Map ? iuiString(h['label']) : 'y=${_fmtNum(y)}'));
      }
    }
  }

  if (compiledCurves.isEmpty &&
      compiledShades.isEmpty &&
      compiledTangents.isEmpty &&
      compiledPoints.isEmpty) {
    return IuiInvalidVisualPlan(
      visualType: 'function',
      caption: caption,
      altText: alt,
      reasonEn: 'No plottable curves or points provided.',
      reasonZh: '没有可绘制的函数或关键点。',
    );
  }

  double yMin = -4;
  double yMax = 4;
  final hasExplicitY = raw['range'] != null ||
      raw['yRange'] != null ||
      raw['yMin'] != null ||
      raw['yMax'] != null;
  if (hasExplicitY) {
    final pair = _parseRangePair(
        raw['range'] ?? raw['yRange'], raw['yMin'], raw['yMax']);
    if (pair == null) {
      return IuiInvalidVisualPlan(
        visualType: 'function',
        caption: caption,
        altText: alt,
        reasonEn: 'Invalid y-axis range.',
        reasonZh: '函数图像 y 轴区间无效。',
      );
    }
    yMin = pair.$1;
    yMax = pair.$2;
  } else if (finiteY.isNotEmpty) {
    finiteY.sort();
    final lo = finiteY[math.max(0, (finiteY.length * 0.02).floor())];
    final hi = finiteY[math.min(finiteY.length - 1, (finiteY.length * 0.98).ceil())];
    var minV = math.min(0.0, lo);
    var maxV = math.max(0.0, hi);
    if ((maxV - minV).abs() < 1e-3) {
      minV -= 2;
      maxV += 2;
    }
    final pad = (maxV - minV) * 0.16;
    yMin = minV - pad;
    yMax = maxV + pad;
  }

  return IuiFunctionVisualPlan(
    caption: caption,
    curves: compiledCurves,
    shades: compiledShades,
    tangents: compiledTangents,
    points: compiledPoints,
    vlines: vlines,
    hlines: hlines,
    xMin: xMin,
    xMax: xMax,
    yMin: yMin,
    yMax: yMax,
    xLabel: iuiString(raw['xLabel']).ifEmpty(() => 'x'),
    yLabel: iuiString(raw['yLabel']).ifEmpty(() => 'y'),
  );
}

IuiVisualPlan _buildGeometryPlan(
    Map<String, Object?> raw, String caption, String alt) {
  final named = <String, Offset>{};
  final points = <IuiGeoPoint>[];
  final allXs = <double>[];
  final allYs = <double>[];

  void addBounds(Offset p) {
    allXs.add(p.dx);
    allYs.add(p.dy);
  }

  final rawPts = raw['points'] ?? raw['vertices'];
  if (rawPts is Map) {
    if (rawPts.length > _kMaxPoints) {
      return IuiInvalidVisualPlan(
        visualType: 'geometry',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many geometry points.',
        reasonZh: '几何顶点数量超出上限。',
      );
    }
    for (final entry in rawPts.entries) {
      final id = '${entry.key}'.trim();
      final pos = _parseOffset(entry.value);
      if (id.isEmpty || pos == null) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Invalid vertex coordinates.',
          reasonZh: '几何顶点坐标无效。',
        );
      }
      named[id] = pos;
      addBounds(pos);
      points.add(IuiGeoPoint(
        id: id,
        pos: pos,
        label: id,
        showCoord: false,
        hollow: false,
        note: '',
      ));
    }
  } else if (rawPts is List) {
    if (rawPts.length > _kMaxPoints) {
      return IuiInvalidVisualPlan(
        visualType: 'geometry',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many geometry points.',
        reasonZh: '几何顶点数量超出上限。',
      );
    }
    for (var i = 0; i < rawPts.length; i++) {
      final item = rawPts[i];
      final pos = _parseOffset(item);
      if (pos == null) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Invalid vertex coordinates.',
          reasonZh: '几何顶点坐标无效。',
        );
      }
      final map = item is Map ? item : const <String, Object?>{};
      final id = iuiString(map['id'] ?? map['name']).ifEmpty(() => 'P${i + 1}');
      final label = iuiString(map['label'] ?? map['name'] ?? map['id']).ifEmpty(() => id);
      named[id] = pos;
      if (label != id) named[label] = pos;
      addBounds(pos);
      points.add(IuiGeoPoint(
        id: id,
        pos: pos,
        label: label,
        showCoord: map['showCoord'] == true,
        hollow: map['hollow'] == true,
        note: iuiString(map['note']),
      ));
    }
  } else if (rawPts != null) {
    return IuiInvalidVisualPlan(
      visualType: 'geometry',
      caption: caption,
      altText: alt,
      reasonEn: 'Invalid geometry points collection.',
      reasonZh: '几何点集格式无效。',
    );
  }

  final polygons = <IuiGeoPolygon>[];
  if (raw['polygons'] is List) {
    final rawPolys = raw['polygons'] as List;
    if (rawPolys.length > _kMaxPolygons) {
      return IuiInvalidVisualPlan(
        visualType: 'geometry',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many polygons.',
        reasonZh: '多边形数量超出上限。',
      );
    }
    for (final p in rawPolys) {
      if (p is! Map) continue;
      final vList = p['points'] ?? p['vertices'];
      if (vList is! List || vList.length < 3 || vList.length > _kMaxPolyVertices) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Invalid polygon vertices.',
          reasonZh: '多边形顶点数据无效。',
        );
      }
      final coords = <Offset>[];
      for (final v in vList) {
        final pos = _parseOffset(v, named);
        if (pos == null) {
          return IuiInvalidVisualPlan(
            visualType: 'geometry',
            caption: caption,
            altText: alt,
            reasonEn: 'Unknown polygon vertex reference.',
            reasonZh: '多边形引用了未定义的顶点。',
          );
        }
        coords.add(pos);
        addBounds(pos);
      }
      polygons.add(IuiGeoPolygon(
        vertices: coords,
        fill: p['fill'] != false,
        dashed: iuiString(p['style']).toLowerCase() == 'dashed' || p['dashed'] == true,
        label: iuiString(p['label']),
      ));
    }
  }

  final segments = <IuiGeoSegment>[];
  final rawSegs = raw['segments'] ?? raw['lines'];
  if (rawSegs is List) {
    if (rawSegs.length > _kMaxSegments) {
      return IuiInvalidVisualPlan(
        visualType: 'geometry',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many segments.',
        reasonZh: '线段数量超出上限。',
      );
    }
    for (final s in rawSegs) {
      if (s is! Map) continue;
      final a = _parseOffset(s['from'] ?? s['p1'] ?? s['a'], named);
      final b = _parseOffset(s['to'] ?? s['p2'] ?? s['b'], named);
      if (a == null || b == null || (a - b).distance < 1e-6) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Invalid segment endpoints.',
          reasonZh: '线段端点无效或重合。',
        );
      }
      addBounds(a);
      addBounds(b);
      segments.add(IuiGeoSegment(
        a: a,
        b: b,
        label: iuiString(s['label']),
        style: iuiString(s['style']).toLowerCase().ifEmpty(
            () => s['dashed'] == true ? 'dashed' : 'solid'),
        tickMarks: (iuiAsFiniteDouble(s['tickMarks'] ?? s['ticks']) ?? 0)
            .round()
            .clamp(0, 3),
        note: iuiString(s['note']),
      ));
    }
  }

  final circles = <IuiGeoCircle>[];
  if (raw['circles'] is List) {
    final rawCircles = raw['circles'] as List;
    if (rawCircles.length > _kMaxCircles) {
      return IuiInvalidVisualPlan(
        visualType: 'geometry',
        caption: caption,
        altText: alt,
        reasonEn: 'Too many circles.',
        reasonZh: '圆的数量超出上限。',
      );
    }
    for (final c in rawCircles) {
      if (c is! Map) continue;
      final center = _parseOffset(c['center'] ?? c['c'] ?? [0, 0], named);
      final r = _finiteCoord(c['radius'] ?? c['r']);
      if (center == null || r == null || r <= 0) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Invalid circle center or radius.',
          reasonZh: '圆心或半径无效。',
        );
      }
      allXs.addAll([center.dx - r, center.dx + r]);
      allYs.addAll([center.dy - r, center.dy + r]);
      circles.add(IuiGeoCircle(
        center: center,
        radius: r,
        label: iuiString(c['label']),
        dashed: iuiString(c['style']).toLowerCase() == 'dashed' || c['dashed'] == true,
      ));
    }
  }

  final rightAngles = <IuiGeoRightAngle>[];
  if (raw['rightAngles'] is List) {
    for (final ra in (raw['rightAngles'] as List).take(_kMaxRightAngles)) {
      if (ra is! Map) continue;
      final v = _parseOffset(ra['vertex'] ?? ra['at'] ?? ra['v'], named);
      final p1 = _parseOffset(ra['p1'] ?? ra['from'] ?? ra['a'], named);
      final p2 = _parseOffset(ra['p2'] ?? ra['to'] ?? ra['b'], named);
      if (v == null || p1 == null || p2 == null) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Right-angle marker references missing vertex.',
          reasonZh: '直角标记引用了缺失顶点。',
        );
      }
      final u = p1 - v;
      final w = p2 - v;
      final lu = u.distance;
      final lw = w.distance;
      if (lu < 1e-6 || lw < 1e-6) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Degenerate right angle.',
          reasonZh: '直角顶点与邻点重合。',
        );
      }
      final cosTheta = (u.dx * w.dx + u.dy * w.dy) / (lu * lw);
      if (cosTheta.abs() > 0.14) {
        return IuiInvalidVisualPlan(
          visualType: 'geometry',
          caption: caption,
          altText: alt,
          reasonEn: 'Coordinates marked as a right angle are not perpendicular.',
          reasonZh: '标为直角的顶点坐标实际并不垂直。',
        );
      }
      rightAngles.add(IuiGeoRightAngle(
        vertex: v,
        p1: p1,
        p2: p2,
        label: iuiString(ra['label']),
      ));
    }
  }

  final angles = <IuiGeoAngle>[];
  if (raw['angles'] is List) {
    for (final ang in (raw['angles'] as List).take(_kMaxAngles)) {
      if (ang is! Map) continue;
      final v = _parseOffset(ang['vertex'] ?? ang['at'] ?? ang['v'], named);
      final p1 = _parseOffset(ang['p1'] ?? ang['from'] ?? ang['a'], named);
      final p2 = _parseOffset(ang['p2'] ?? ang['to'] ?? ang['b'], named);
      if (v == null || p1 == null || p2 == null) continue;
      if ((p1 - v).distance < 1e-6 || (p2 - v).distance < 1e-6) continue;
      angles.add(IuiGeoAngle(
        vertex: v,
        p1: p1,
        p2: p2,
        label: iuiString(ang['label']),
        doubleArc: ang['doubleArc'] == true,
        reflex: ang['reflex'] == true,
        note: iuiString(ang['note']),
      ));
    }
  }

  if (points.isEmpty &&
      polygons.isEmpty &&
      segments.isEmpty &&
      circles.isEmpty) {
    return IuiInvalidVisualPlan(
      visualType: 'geometry',
      caption: caption,
      altText: alt,
      reasonEn: 'No geometry primitives provided.',
      reasonZh: '缺少几何图形元素。',
    );
  }

  var xMin = allXs.reduce(math.min);
  var xMax = allXs.reduce(math.max);
  var yMin = allYs.reduce(math.min);
  var yMax = allYs.reduce(math.max);
  if ((xMax - xMin).abs() < 1e-3) {
    xMin -= 1;
    xMax += 1;
  }
  if ((yMax - yMin).abs() < 1e-3) {
    yMin -= 1;
    yMax += 1;
  }

  return IuiGeometryVisualPlan(
    caption: caption,
    points: points,
    polygons: polygons,
    segments: segments,
    circles: circles,
    rightAngles: rightAngles,
    angles: angles,
    showAxes: raw['axes'] == true || raw['showAxes'] == true,
    showGrid: raw['grid'] == true || raw['showGrid'] == true,
    xMin: xMin,
    xMax: xMax,
    yMin: yMin,
    yMax: yMax,
  );
}

IuiVisualPlan _buildVectorPlan(
    Map<String, Object?> raw, String caption, String alt) {
  final rawVectors = raw['vectors'] ?? raw['forces'];
  if (rawVectors is! List || rawVectors.isEmpty) {
    return IuiInvalidVisualPlan(
      visualType: 'vector',
      caption: caption,
      altText: alt,
      reasonEn: 'No vectors provided.',
      reasonZh: '缺少向量或受力数据。',
    );
  }
  if (rawVectors.length > _kMaxVectors) {
    return IuiInvalidVisualPlan(
      visualType: 'vector',
      caption: caption,
      altText: alt,
      reasonEn: 'Too many vectors.',
      reasonZh: '向量数量超出上限。',
    );
  }

  final axesRaw = raw['axes'];
  var showAxes = true;
  double axesAngleDeg = 0;
  var xLabel = 'x';
  var yLabel = 'y';
  if (axesRaw is bool) {
    showAxes = axesRaw;
  } else if (axesRaw is Map) {
    showAxes = axesRaw['show'] != false;
    axesAngleDeg = _finiteCoord(axesRaw['angleDeg']) ?? 0;
    xLabel = iuiString(axesRaw['xLabel']).ifEmpty(() => 'x');
    yLabel = iuiString(axesRaw['yLabel']).ifEmpty(() => 'y');
  }

  String? bodyType;
  String bodyLabel = '';
  Offset bodyAt = Offset.zero;
  double? slopeDeg;
  if (raw['body'] is Map) {
    final b = raw['body'] as Map;
    bodyType = iuiString(b['type']).ifEmpty(() => 'point');
    bodyLabel = iuiString(b['label']);
    bodyAt = _parseOffset(b['at'] ?? b['origin']) ?? Offset.zero;
    slopeDeg = _finiteCoord(
        b['slopeDeg'] ?? b['slope'] ?? b['angleDeg'] ?? b['angle']);
  } else if (raw['slopeDeg'] != null || raw['slope'] != null) {
    slopeDeg = _finiteCoord(raw['slopeDeg'] ?? raw['slope']);
    bodyType = 'block';
  }

  final vectors = <IuiVectorItem>[];
  final xs = <double>[bodyAt.dx];
  final ys = <double>[bodyAt.dy];

  for (var i = 0; i < rawVectors.length; i++) {
    final item = rawVectors[i];
    if (item is! Map) continue;
    final origin = _parseOffset(item['origin'] ?? item['from']) ?? bodyAt;
    double? dx = _finiteCoord(item['dx']);
    double? dy = _finiteCoord(item['dy']);
    if ((dx == null || dy == null) && item['to'] != null) {
      final to = _parseOffset(item['to']);
      if (to != null) {
        dx = to.dx - origin.dx;
        dy = to.dy - origin.dy;
      }
    }
    double? mag = _finiteCoord(item['magnitude'] ?? item['length']);
    double? angDeg = _finiteCoord(item['angleDeg'] ?? item['angle']);
    if ((dx == null || dy == null) && mag != null && angDeg != null) {
      final rad = angDeg * math.pi / 180.0;
      dx = mag * math.cos(rad);
      dy = mag * math.sin(rad);
    }
    if (dx == null || dy == null) {
      return IuiInvalidVisualPlan(
        visualType: 'vector',
        caption: caption,
        altText: alt,
        reasonEn: 'Vector ${i + 1} is missing direction or magnitude.',
        reasonZh: '第 ${i + 1} 个向量缺少方向或大小。',
      );
    }
    final norm = math.sqrt(dx * dx + dy * dy);
    if (!norm.isFinite || norm < 1e-6 || norm > _kMaxCoord) {
      return IuiInvalidVisualPlan(
        visualType: 'vector',
        caption: caption,
        altText: alt,
        reasonEn: 'Vector ${i + 1} has zero or invalid length.',
        reasonZh: '第 ${i + 1} 个向量长度为零或超出范围。',
      );
    }
    final resolvedMag = mag ?? norm;
    angDeg ??= math.atan2(dy, dx) * 180.0 / math.pi;

    final compRaw = item['components'];
    final showComponents = compRaw == true || compRaw is Map;
    final compAxisDeg = _finiteCoord(
            item['componentAxisDeg'] ?? (compRaw is Map ? compRaw['axisDeg'] : null)) ??
        axesAngleDeg;
    final id = iuiString(item['id']).ifEmpty(() => 'v${i + 1}');
    final label = iuiString(item['label'] ?? item['name']).ifEmpty(() => id);
    final xCompLabel = compRaw is Map
        ? iuiString(compRaw['xLabel']).ifEmpty(() => '${id}x')
        : '${id}x';
    final yCompLabel = compRaw is Map
        ? iuiString(compRaw['yLabel']).ifEmpty(() => '${id}y')
        : '${id}y';

    xs.addAll([origin.dx, origin.dx + dx]);
    ys.addAll([origin.dy, origin.dy + dy]);
    if (showComponents) {
      final rad = compAxisDeg * math.pi / 180.0;
      final e1x = math.cos(rad);
      final e1y = math.sin(rad);
      final e2x = -math.sin(rad);
      final e2y = math.cos(rad);
      final c1 = dx * e1x + dy * e1y;
      final c2 = dx * e2x + dy * e2y;
      xs.addAll([origin.dx + c1 * e1x, origin.dx + c2 * e2x]);
      ys.addAll([origin.dy + c1 * e1y, origin.dy + c2 * e2y]);
    }

    vectors.add(IuiVectorItem(
      id: id,
      label: label,
      origin: origin,
      dx: dx,
      dy: dy,
      magnitude: resolvedMag,
      angleDeg: angDeg,
      dashed: iuiString(item['style']).toLowerCase() == 'dashed' ||
          item['dashed'] == true ||
          iuiString(item['role']).toLowerCase() == 'component',
      role: iuiString(item['role']).toLowerCase().ifEmpty(() => 'primary'),
      showComponents: showComponents,
      componentAxisDeg: compAxisDeg,
      xCompLabel: xCompLabel,
      yCompLabel: yCompLabel,
      note: iuiString(item['note']),
    ));
  }

  if (vectors.isEmpty) {
    return IuiInvalidVisualPlan(
      visualType: 'vector',
      caption: caption,
      altText: alt,
      reasonEn: 'No valid vectors to display.',
      reasonZh: '没有可显示的向量。',
    );
  }

  final angles = <({Offset origin, double fromDeg, double toDeg, String label})>[];
  if (raw['angles'] is List) {
    for (final a in (raw['angles'] as List).take(_kMaxAngles)) {
      if (a is! Map) continue;
      final from = _finiteCoord(a['fromAngleDeg'] ?? a['fromDeg'] ?? 0);
      final to = _finiteCoord(a['toAngleDeg'] ?? a['toDeg']);
      if (from == null || to == null) continue;
      angles.add((
        origin: _parseOffset(a['origin']) ?? bodyAt,
        fromDeg: from,
        toDeg: to,
        label: iuiString(a['label']),
      ));
    }
  }

  var xMin = xs.reduce(math.min);
  var xMax = xs.reduce(math.max);
  var yMin = ys.reduce(math.min);
  var yMax = ys.reduce(math.max);
  final maxSpan = math.max(xMax - xMin, yMax - yMin);
  if (xMax - xMin < maxSpan * 0.45) {
    final mid = (xMin + xMax) / 2;
    xMin = math.min(xMin, mid - maxSpan * 0.35);
    xMax = math.max(xMax, mid + maxSpan * 0.35);
  }
  if (yMax - yMin < maxSpan * 0.45) {
    final mid = (yMin + yMax) / 2;
    yMin = math.min(yMin, mid - maxSpan * 0.35);
    yMax = math.max(yMax, mid + maxSpan * 0.35);
  }

  return IuiVectorVisualPlan(
    caption: caption,
    vectors: vectors,
    angles: angles,
    showAxes: showAxes,
    axesAngleDeg: axesAngleDeg,
    xLabel: xLabel,
    yLabel: yLabel,
    bodyType: bodyType,
    bodyLabel: bodyLabel,
    bodyAt: bodyAt,
    slopeDeg: slopeDeg,
    xMin: xMin,
    xMax: xMax,
    yMin: yMin,
    yMax: yMax,
  );
}

IuiVisualPlan _buildNumberLinePlan(
    Map<String, Object?> raw, String caption, String alt) {
  final rawIntervals = raw['intervals'];
  if (rawIntervals != null && rawIntervals is! List) {
    return IuiInvalidVisualPlan(
      visualType: 'number-line',
      caption: caption,
      altText: alt,
      reasonEn: 'Invalid intervals list.',
      reasonZh: '数轴区间列表无效。',
    );
  }
  if (rawIntervals is List && rawIntervals.length > _kMaxIntervals) {
    return IuiInvalidVisualPlan(
      visualType: 'number-line',
      caption: caption,
      altText: alt,
      reasonEn: 'Too many intervals.',
      reasonZh: '区间数量超出上限。',
    );
  }

  final rawRegions = raw['regions'] ?? raw['signs'];
  if (rawRegions is List && rawRegions.length > _kMaxRegions) {
    return IuiInvalidVisualPlan(
      visualType: 'number-line',
      caption: caption,
      altText: alt,
      reasonEn: 'Too many sign regions.',
      reasonZh: '正负区域数量超出上限。',
    );
  }

  final rawPoints = raw['points'] ?? raw['markers'];
  if (rawPoints is List && rawPoints.length > _kMaxPoints) {
    return IuiInvalidVisualPlan(
      visualType: 'number-line',
      caption: caption,
      altText: alt,
      reasonEn: 'Too many points on number line.',
      reasonZh: '数轴标点数量超出上限。',
    );
  }

  final intervals = <IuiIntervalItem>[];
  final critical = <double>[];

  if (rawIntervals is List) {
    for (final item in rawIntervals) {
      if (item is! Map) continue;
      final fromRaw = item['from'] ?? item['min'] ?? item['start'];
      final toRaw = item['to'] ?? item['max'] ?? item['end'];
      final from = fromRaw == null ? null : _finiteCoord(fromRaw);
      final to = toRaw == null ? null : _finiteCoord(toRaw);
      if ((fromRaw != null && from == null) || (toRaw != null && to == null)) {
        return IuiInvalidVisualPlan(
          visualType: 'number-line',
          caption: caption,
          altText: alt,
          reasonEn: 'Interval endpoint is not finite.',
          reasonZh: '区间端点数值无效。',
        );
      }
      final leftOpen = item['leftOpen'] == true ||
          iuiString(item['left']).toLowerCase() == 'open';
      final rightOpen = item['rightOpen'] == true ||
          iuiString(item['right']).toLowerCase() == 'open';
      if (from != null &&
          to != null &&
          (from > to || (from == to && (leftOpen || rightOpen)))) {
        return IuiInvalidVisualPlan(
          visualType: 'number-line',
          caption: caption,
          altText: alt,
          reasonEn: 'Invalid interval [$from, $to].',
          reasonZh: '区间端点顺序无效。',
        );
      }
      if (from != null) critical.add(from);
      if (to != null) critical.add(to);
      intervals.add(IuiIntervalItem(
        from: from,
        to: to,
        leftOpen: leftOpen,
        rightOpen: rightOpen,
        label: iuiString(item['label']),
        row: (iuiAsFiniteDouble(item['row']) ?? 0).round().clamp(0, 4),
        role: iuiString(item['role']).toLowerCase().ifEmpty(() => 'solution'),
        note: iuiString(item['note']),
      ));
    }
  }

  final regions = <IuiNumberRegion>[];
  if (rawRegions is List) {
    for (final item in rawRegions) {
      if (item is! Map) continue;
      final fromRaw = item['from'];
      final toRaw = item['to'];
      final from = fromRaw == null ? null : _finiteCoord(fromRaw);
      final to = toRaw == null ? null : _finiteCoord(toRaw);
      if (from != null && to != null && from >= to) continue;
      if (from != null) critical.add(from);
      if (to != null) critical.add(to);
      regions.add(IuiNumberRegion(
        from: from,
        to: to,
        sign: iuiString(item['sign'] ?? item['value']),
        label: iuiString(item['label']),
      ));
    }
  }

  final points = <IuiNumberPoint>[];
  if (rawPoints is List) {
    for (final item in rawPoints) {
      if (item is Map) {
        final x = _finiteCoord(item['x'] ?? item['value']);
        if (x == null) continue;
        critical.add(x);
        points.add(IuiNumberPoint(
          x: x,
          label: iuiString(item['label']).ifEmpty(() => _fmtNum(x)),
          open: item['open'] == true || item['hollow'] == true,
          note: iuiString(item['note']),
        ));
      } else {
        final x = _finiteCoord(item);
        if (x == null) continue;
        critical.add(x);
        points.add(
            IuiNumberPoint(x: x, label: _fmtNum(x), open: false, note: ''));
      }
    }
  }

  if (intervals.isEmpty && regions.isEmpty && points.isEmpty) {
    return IuiInvalidVisualPlan(
      visualType: 'number-line',
      caption: caption,
      altText: alt,
      reasonEn: 'No intervals or points provided for number line.',
      reasonZh: '数轴缺少区间或标记点。',
    );
  }

  double minX;
  double maxX;
  final hasRange = raw['range'] != null ||
      raw['domain'] != null ||
      raw['min'] != null ||
      raw['max'] != null;
  if (hasRange) {
    final pair = _parseRangePair(
        raw['range'] ?? raw['domain'], raw['min'], raw['max']);
    if (pair == null) {
      return IuiInvalidVisualPlan(
        visualType: 'number-line',
        caption: caption,
        altText: alt,
        reasonEn: 'Invalid number-line range.',
        reasonZh: '数轴显示范围无效。',
      );
    }
    minX = pair.$1;
    maxX = pair.$2;
  } else if (critical.isEmpty) {
    minX = -5;
    maxX = 5;
  } else {
    final lo = critical.reduce(math.min);
    final hi = critical.reduce(math.max);
    final pad = math.max(1.5, (hi - lo) * 0.4);
    minX = (lo - pad).floorToDouble();
    maxX = (hi + pad).ceilToDouble();
    if (maxX <= minX) {
      minX -= 2;
      maxX += 2;
    }
  }

  final ticks = <double>[];
  if (raw['ticks'] is List) {
    for (final t in (raw['ticks'] as List).take(16)) {
      final v = _finiteCoord(t);
      if (v != null && v >= minX && v <= maxX) ticks.add(v);
    }
  }
  if (ticks.isEmpty) {
    final span = maxX - minX;
    final step = _niceStep(span / 5);
    var cur = (minX / step).ceil() * step;
    while (cur <= maxX + 1e-6 && ticks.length < 16) {
      ticks.add(cur.abs() < 1e-6 ? 0.0 : cur);
      cur += step;
    }
    for (final c in critical) {
      if (c >= minX &&
          c <= maxX &&
          !ticks.any((t) => (t - c).abs() < 1e-4) &&
          ticks.length < 16) {
        ticks.add(c);
      }
    }
    ticks.sort();
  }

  return IuiNumberLineVisualPlan(
    caption: caption,
    minX: minX,
    maxX: maxX,
    ticks: ticks,
    intervals: intervals,
    regions: regions,
    points: points,
    axisLabel: iuiString(raw['xLabel']).ifEmpty(() => 'x'),
  );
}

double _niceStep(double rough) {
  if (rough <= 0 || !rough.isFinite) return 1;
  final exp = (math.log(rough) / math.ln10).floor();
  final base = math.pow(10, exp).toDouble();
  final f = rough / base;
  if (f <= 1.2) return base;
  if (f <= 2.5) return 2 * base;
  if (f <= 5.5) return 5 * base;
  return 10 * base;
}

class IuiStudyVisual extends StatefulWidget {
  const IuiStudyVisual({
    required this.spec,
    this.figureLabel,
    this.captionOverride,
    this.showCaption = true,
    this.previewOnly = false,
    this.pairedPhone = false,
    this.preferZh,
    this.inZoomDialog = false,
    super.key,
  });

  final Map<String, Object?> spec;
  final String? figureLabel;
  final String? captionOverride;
  final bool showCaption;
  final bool previewOnly;
  final bool pairedPhone;
  final bool? preferZh;
  final bool inZoomDialog;

  @override
  State<IuiStudyVisual> createState() => _IuiStudyVisualState();
}

bool _deepSpecEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_deepSpecEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepSpecEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

class _IuiStudyVisualState extends State<IuiStudyVisual> {
  double? _cursorX;
  int? _selectedIndex;

  bool _isZh(BuildContext context) {
    final lang = iuiString(widget.spec['lang'] ?? widget.spec['language'])
        .toLowerCase();
    if (lang.startsWith('en')) return false;
    if (lang.startsWith('zh')) return true;
    if (widget.preferZh != null) return widget.preferZh!;
    return Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
  }

  String _tr(BuildContext context, String en, String zh) =>
      _isZh(context) ? zh : en;

  @override
  void didUpdateWidget(IuiStudyVisual oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_deepSpecEquals(oldWidget.spec, widget.spec)) {
      _cursorX = null;
      _selectedIndex = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final plan = buildIuiVisualPlan(widget.spec);
    final captionText = (widget.captionOverride ?? '').trim().isNotEmpty
        ? widget.captionOverride!.trim()
        : plan.caption;

    if (plan is IuiInvalidVisualPlan) {
      return Container(
        key: const ValueKey('iui-visual-unavailable'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.42),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppIcon(Icons.info_outline,
                    size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _tr(context, plan.reasonEn, plan.reasonZh),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
            if (plan.altText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  plan.altText,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      );
    }

    final legendItems = _legendItems(context, plan);
    final semantics = _semanticsSummary(context, plan, captionText);
    final readout = _readoutText(context, plan, legendItems);

    return Semantics(
      container: true,
      label: semantics,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  readout,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: _selectedIndex != null || _cursorX != null
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                        fontWeight: _selectedIndex != null || _cursorX != null
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                ),
              ),
              if (!widget.inZoomDialog && !widget.previewOnly)
                IconButton(
                  key: const ValueKey('iui-visual-zoom'),
                  tooltip: _tr(context, 'Zoom figure', '查看大图'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: () => _openZoomDialog(context, captionText),
                  icon: const AppIcon(Icons.open_in_full, size: 16),
                ),
            ],
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, constraints) {
              final width =
                  constraints.maxWidth.isFinite && constraints.maxWidth > 0
                      ? constraints.maxWidth
                      : 320.0;
              final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final canvasHeight = widget.inZoomDialog
                  ? math.max(300.0, math.min(460.0, width * 0.72))
                  : (plan is IuiNumberLineVisualPlan
                      ? (textScale > 1.3 ? 175.0 : 155.0)
                      : (width < 300 ? 196.0 : 216.0));

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) => _handleTap(
                  details.localPosition,
                  Size(width, canvasHeight),
                  plan,
                ),
                onHorizontalDragStart: !widget.previewOnly && plan is IuiFunctionVisualPlan
                    ? (d) => _updateFunctionCursor(
                        d.localPosition, width, plan)
                    : null,
                onHorizontalDragUpdate: !widget.previewOnly && plan is IuiFunctionVisualPlan
                    ? (d) => _updateFunctionCursor(
                        d.localPosition, width, plan)
                    : null,
                child: SizedBox(
                  height: canvasHeight,
                  width: width,
                  child: CustomPaint(
                    painter: _VisualPainterAdapter(
                      plan: plan,
                      scheme: scheme,
                      surfaceColor: widget.inZoomDialog
                          ? SurfaceLevel.floatingOf(scheme).colorOf(scheme)
                          : (scheme.brightness == Brightness.light &&
                                  context.surfaceLevel == SurfaceLevel.card
                              ? scheme.surfaceContainerLowest
                              : context.surfaceLevel.colorOf(scheme)),
                      textStyle: Theme.of(context).textTheme.labelSmall ??
                          const TextStyle(fontSize: 11),
                      textScaler: MediaQuery.textScalerOf(context),
                      selectedIndex: _selectedIndex,
                      cursorX: _cursorX,
                    ),
                  ),
                ),
              );
            },
          ),
          if (legendItems.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              children: [
                for (var i = 0; i < legendItems.length; i++)
                  _LegendEntry(
                    item: legendItems[i],
                    selected: _selectedIndex == i,
                    onTap: widget.previewOnly
                        ? null
                        : () => setState(() {
                              _selectedIndex = _selectedIndex == i ? null : i;
                            }),
                  ),
              ],
            ),
          ],
          if (widget.showCaption &&
              (captionText.isNotEmpty || widget.figureLabel != null))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                [
                  if (widget.figureLabel != null &&
                      !captionText.startsWith(widget.figureLabel!))
                    widget.figureLabel!,
                  if (captionText.isNotEmpty) captionText,
                ].join(' · '),
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openZoomDialog(BuildContext context, String captionText) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog.fullscreen(
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        captionText.isNotEmpty
                            ? captionText
                            : _tr(dialogContext, 'Figure view', '图形放大查看'),
                        style: Theme.of(dialogContext).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('iui-visual-zoom-close'),
                      tooltip: _tr(dialogContext, 'Close', '关闭'),
                      onPressed: () => Navigator.pop(dialogContext),
                      icon: const AppIcon(Icons.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.0,
                  boundaryMargin: const EdgeInsets.all(24),
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: IuiStudyVisual(
                        spec: widget.spec,
                        figureLabel: widget.figureLabel,
                        captionOverride: widget.captionOverride,
                        previewOnly: widget.previewOnly,
                        pairedPhone: widget.pairedPhone,
                        preferZh: widget.preferZh,
                        inZoomDialog: true,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _updateFunctionCursor(
      Offset local, double width, IuiFunctionVisualPlan plan) {
    const padLeft = 42.0;
    const padRight = 14.0;
    final plotWidth = math.max(1.0, width - padLeft - padRight);
    final t = ((local.dx - padLeft) / plotWidth).clamp(0.0, 1.0);
    setState(() => _cursorX = plan.xMin + (plan.xMax - plan.xMin) * t);
  }

  void _handleTap(Offset local, Size size, IuiVisualPlan plan) {
    if (widget.previewOnly) return;
    if (plan is IuiFunctionVisualPlan) {
      _updateFunctionCursor(local, size.width, plan);
      return;
    }
    final items = _legendItems(context, plan);
    if (items.isEmpty) return;
    // Match nearest interactive anchor when available
    final hit = _hitTestPlan(local, size, plan);
    if (hit != null && hit < items.length) {
      setState(() => _selectedIndex = _selectedIndex == hit ? null : hit);
    }
  }

  int? _hitTestPlan(Offset local, Size size, IuiVisualPlan plan) {
    if (plan is IuiGeometryVisualPlan) {
      final map = _IsotropicTransform.fit(
        size: size,
        xMin: plan.xMin,
        xMax: plan.xMax,
        yMin: plan.yMin,
        yMax: plan.yMax,
      );
      var bestIdx = -1;
      var bestDist = 26.0;
      for (var i = 0; i < plan.points.length; i++) {
        final d = (map.toPx(plan.points[i].pos) - local).distance;
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      return bestIdx >= 0 ? bestIdx : null;
    }
    if (plan is IuiVectorVisualPlan) {
      final map = _IsotropicTransform.fit(
        size: size,
        xMin: plan.xMin,
        xMax: plan.xMax,
        yMin: plan.yMin,
        yMax: plan.yMax,
      );
      var bestIdx = -1;
      var bestDist = 28.0;
      for (var i = 0; i < plan.vectors.length; i++) {
        final v = plan.vectors[i];
        final tip = map.toPx(Offset(v.origin.dx + v.dx, v.origin.dy + v.dy));
        final mid = map.toPx(
            Offset(v.origin.dx + v.dx * 0.5, v.origin.dy + v.dy * 0.5));
        final d = math.min((tip - local).distance, (mid - local).distance);
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      return bestIdx >= 0 ? bestIdx : null;
    }
    if (plan is IuiNumberLineVisualPlan) {
      const padH = 26.0;
      final plotW = math.max(1.0, size.width - padH * 2);
      final span = math.max(1e-6, plan.maxX - plan.minX);
      final xVal = plan.minX + ((local.dx - padH) / plotW).clamp(0.0, 1.0) * span;
      for (var i = 0; i < plan.intervals.length; i++) {
        final iv = plan.intervals[i];
        final lo = iv.from ?? plan.minX;
        final hi = iv.to ?? plan.maxX;
        if (xVal >= lo - span * 0.04 && xVal <= hi + span * 0.04) return i;
      }
    }
    return null;
  }

  List<_LegendSpec> _legendItems(BuildContext context, IuiVisualPlan plan) {
    final scheme = Theme.of(context).colorScheme;
    final palette = _visualPalette(scheme);
    return switch (plan) {
      IuiFunctionVisualPlan p => [
          for (var i = 0; i < p.curves.length; i++)
            _LegendSpec(
              label: p.curves[i].label,
              detail: p.curves[i].label,
              color: palette[i % palette.length],
              dashed: p.curves[i].dashed,
              kind: 'line',
            ),
          for (final s in p.shades)
            _LegendSpec(
              label: s.label.isNotEmpty
                  ? s.label
                  : '${_tr(context, 'Area', '阴影区间')} [${_fmtNum(s.from)}, ${_fmtNum(s.to)}]',
              detail:
                  '${_tr(context, 'Shaded', '阴影区间')} [${_fmtNum(s.from)}, ${_fmtNum(s.to)}]',
              color: scheme.primary,
              dashed: false,
              kind: 'shade',
            ),
          for (final t in p.tangents)
            _LegendSpec(
              label: t.label.isNotEmpty
                  ? t.label
                  : '${_tr(context, 'Tangent', '切线')} x=${_fmtNum(t.atX)}',
              detail:
                  'x=${_fmtNum(t.atX)}, y=${_fmtNum(t.atY)}, k=${_fmtNum(t.slope)}',
              color: scheme.tertiary,
              dashed: true,
              kind: 'line',
            ),
          for (final pt in p.points)
            _LegendSpec(
              label: pt.label,
              detail:
                  '(${_fmtNum(pt.x)}, ${_fmtNum(pt.y)})${pt.note.isNotEmpty ? ' · ${pt.note}' : ''}',
              color: scheme.secondary,
              dashed: pt.hollow,
              kind: pt.hollow ? 'hollow' : 'dot',
            ),
        ],
      IuiGeometryVisualPlan p =>
        p.points.length <= 6 && p.segments.length <= 8
            ? const []
            : [
                for (final pt in p.points)
                  _LegendSpec(
                    label: pt.showCoord
                        ? '${pt.label}(${_fmtNum(pt.pos.dx)}, ${_fmtNum(pt.pos.dy)})'
                        : pt.label,
                    detail:
                        '${pt.label} (${_fmtNum(pt.pos.dx)}, ${_fmtNum(pt.pos.dy)})${pt.note.isNotEmpty ? ' · ${pt.note}' : ''}',
                    color: scheme.primary,
                    dashed: pt.hollow,
                    kind: pt.hollow ? 'hollow' : 'dot',
                  ),
                for (final seg in p.segments)
                  if (seg.label.isNotEmpty || seg.note.isNotEmpty)
                    _LegendSpec(
                      label: seg.label.ifEmpty(() => _tr(context, 'Segment', '线段')),
                      detail:
                          '${seg.label}${seg.note.isNotEmpty ? ' · ${seg.note}' : ''}',
                      color: scheme.onSurfaceVariant,
                      dashed: seg.style != 'solid',
                      kind: 'line',
                    ),
              ],
      IuiVectorVisualPlan p => [
          for (var i = 0; i < p.vectors.length; i++)
            _LegendSpec(
              label: p.vectors[i].label,
              detail:
                  '${p.vectors[i].label}: |v|=${_fmtNum(p.vectors[i].magnitude)}, θ=${_fmtNum(p.vectors[i].angleDeg)}°, (${_fmtNum(p.vectors[i].dx)}, ${_fmtNum(p.vectors[i].dy)})${p.vectors[i].note.isNotEmpty ? ' · ${p.vectors[i].note}' : ''}',
              color: palette[i % palette.length],
              dashed: p.vectors[i].dashed,
              kind: 'arrow',
            ),
        ],
      IuiNumberLineVisualPlan p => [
          for (var i = 0; i < p.intervals.length; i++)
            _LegendSpec(
              label: p.intervals[i].label.ifEmpty(
                  () => _formatIntervalNotation(p.intervals[i])),
              detail:
                  '${_formatIntervalNotation(p.intervals[i])}${p.intervals[i].note.isNotEmpty ? ' · ${p.intervals[i].note}' : ''}',
              color: palette[i % palette.length],
              dashed: p.intervals[i].leftOpen || p.intervals[i].rightOpen,
              kind: 'interval',
            ),
        ],
      IuiInvalidVisualPlan _ => const [],
    };
  }

  String _formatIntervalNotation(IuiIntervalItem iv) {
    final l = iv.from == null ? '(-∞' : '${iv.leftOpen ? '(' : '['}${_fmtNum(iv.from!)}';
    final r = iv.to == null ? '+∞)' : '${_fmtNum(iv.to!)}${iv.rightOpen ? ')' : ']'}';
    return '$l, $r';
  }

  String _readoutText(
      BuildContext context, IuiVisualPlan plan, List<_LegendSpec> items) {
    final sel = _selectedIndex;
    if (sel != null && sel >= 0 && sel < items.length) {
      return items[sel].detail;
    }
    if (plan is IuiFunctionVisualPlan && _cursorX != null) {
      final cx = _cursorX!;
      final vals = <String>[
        'x = ${_fmtNum(cx)}',
        for (var i = 0; i < plan.curves.length; i++)
          () {
            final y = evaluateMathExpression(plan.curves[i].expr, {'x': cx});
            return 'y${plan.curves.length > 1 ? '${i + 1}' : ''} = ${y == null ? '—' : _fmtNum(y)}';
          }(),
      ];
      return vals.join(' · ');
    }
    return switch (plan) {
      IuiFunctionVisualPlan _ =>
        _tr(context, 'Tap or drag curve to inspect values', '点按或横向滑动查看坐标'),
      IuiGeometryVisualPlan _ =>
        _tr(context, 'Proportional geometry · tap item to inspect',
            '等比例几何示意 · 点按标注查看详情'),
      IuiVectorVisualPlan _ =>
        _tr(context, 'Vector/force diagram · tap legend to inspect',
            '向量/受力示意 · 点按图例查看分量'),
      IuiNumberLineVisualPlan _ =>
        _tr(context, 'Number line · open ○ excludes, solid ● includes',
            '数轴区间 · 空心 ○ 不含端点，实心 ● 含端点'),
      IuiInvalidVisualPlan _ => '',
    };
  }

  String _semanticsSummary(
      BuildContext context, IuiVisualPlan plan, String caption) {
    final base = switch (plan) {
      IuiFunctionVisualPlan p =>
        '${_tr(context, 'Function graph', '函数曲线图')}: ${p.curves.map((c) => c.label).join(', ')}'
            '${p.shades.isNotEmpty ? '; ${_tr(context, 'shaded', '阴影')}: ${p.shades.map((s) => '[${_fmtNum(s.from)}, ${_fmtNum(s.to)}]').join(', ')}' : ''}',
      IuiGeometryVisualPlan p =>
        '${_tr(context, 'Geometry diagram', '几何图形')}: ${p.points.map((pt) => pt.label).join(', ')}',
      IuiVectorVisualPlan p =>
        '${_tr(context, 'Vector diagram', '向量受力图')}: ${p.vectors.map((v) => v.label).join(', ')}',
      IuiNumberLineVisualPlan p =>
        '${_tr(context, 'Number line', '数轴区间图')}: ${p.intervals.map(_formatIntervalNotation).join(' U ')}',
      IuiInvalidVisualPlan _ => _tr(context, 'Unavailable figure', '不可用示意图'),
    };
    return caption.isNotEmpty ? '$base. $caption' : base;
  }
}

class _LegendSpec {
  const _LegendSpec({
    required this.label,
    required this.detail,
    required this.color,
    required this.dashed,
    required this.kind,
  });
  final String label;
  final String detail;
  final Color color;
  final bool dashed;
  final String kind;
}

class _LegendEntry extends StatelessWidget {
  const _LegendEntry({
    required this.item,
    required this.selected,
    required this.onTap,
  });
  final _LegendSpec item;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: onTap != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: onTap == null ? 24 : 42),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Swatch(item: item),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    item.label,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.item});
  final _LegendSpec item;

  @override
  Widget build(BuildContext context) {
    if (item.kind == 'dot' || item.kind == 'hollow') {
      return Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: item.kind == 'hollow' ? Colors.transparent : item.color,
          shape: BoxShape.circle,
          border: Border.all(color: item.color, width: 1.8),
        ),
      );
    }
    if (item.kind == 'shade') {
      return Container(
        width: 12,
        height: 9,
        decoration: BoxDecoration(
          color: item.color.withValues(alpha: 0.25),
          border: Border.all(color: item.color, width: 1.1),
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }
    return Container(
      width: 12,
      height: 2.5,
      decoration: BoxDecoration(
        color: item.color,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

List<Color> _visualPalette(ColorScheme scheme) => IuiTokens.dataPalette(scheme);

class _IsotropicTransform {
  const _IsotropicTransform({
    required this.scale,
    required this.midX,
    required this.midY,
    required this.centerX,
    required this.centerY,
    required this.plotRect,
  });

  final double scale;
  final double midX;
  final double midY;
  final double centerX;
  final double centerY;
  final Rect plotRect;

  factory _IsotropicTransform.fit({
    required Size size,
    required double xMin,
    required double xMax,
    required double yMin,
    required double yMax,
  }) {
    const padH = 28.0;
    const padV = 30.0;
    final rect = Rect.fromLTRB(
      padH,
      padV,
      math.max(padH + 20, size.width - padH),
      math.max(padV + 20, size.height - padV),
    );
    final spanX = math.max(1e-4, xMax - xMin);
    final spanY = math.max(1e-4, yMax - yMin);
    final scale = math.min(rect.width / spanX, rect.height / spanY) * 0.82;
    return _IsotropicTransform(
      scale: scale,
      midX: (xMin + xMax) / 2,
      midY: (yMin + yMax) / 2,
      centerX: rect.center.dx,
      centerY: rect.center.dy,
      plotRect: rect,
    );
  }

  Offset toPx(Offset mathPos) => Offset(
        centerX + (mathPos.dx - midX) * scale,
        centerY - (mathPos.dy - midY) * scale,
      );
}

class _LabelPlacer {
  _LabelPlacer({
    required this.bounds,
    required this.baseStyle,
    required this.haloColor,
    required this.textScaler,
  });

  final Rect bounds;
  final TextStyle baseStyle;
  final Color haloColor;
  final TextScaler textScaler;
  final List<Rect> _occupied = <Rect>[];

  void reserve(Rect r) => _occupied.add(r);

  bool place(
    Canvas canvas,
    String rawText,
    Offset anchor, {
    List<Offset> offsets = const [
      Offset(10, -14),
      Offset(-10, -14),
      Offset(10, 14),
      Offset(-10, 14),
      Offset(0, -18),
      Offset(0, 18),
      Offset(18, 0),
      Offset(-18, 0),
    ],
    Color? color,
    bool centerOnOffset = false,
  }) {
    final text = _shortText(rawText, 24);
    if (text.isEmpty) return false;
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: baseStyle.copyWith(color: color ?? baseStyle.color),
      ),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: math.max(36, bounds.width * 0.45));

    Rect makeRect(Offset off) {
      if (centerOnOffset) {
        return Rect.fromCenter(
          center: anchor + off,
          width: tp.width + 6,
          height: tp.height + 2,
        );
      }
      final dx = off.dx > 0
          ? anchor.dx + off.dx
          : off.dx < 0
              ? anchor.dx + off.dx - tp.width
              : anchor.dx - tp.width / 2;
      final dy = off.dy > 0
          ? anchor.dy + off.dy - tp.height / 2
          : off.dy < 0
              ? anchor.dy + off.dy - tp.height / 2
              : anchor.dy - tp.height / 2;
      return Rect.fromLTWH(dx - 3, dy - 1, tp.width + 6, tp.height + 2);
    }

    Rect? chosen;
    for (final off in offsets) {
      final cand = makeRect(off);
      if (cand.left < bounds.left ||
          cand.right > bounds.right ||
          cand.top < bounds.top ||
          cand.bottom > bounds.bottom) {
        continue;
      }
      final overlaps = _occupied.any((o) => o.overlaps(cand));
      if (!overlaps) {
        chosen = cand;
        break;
      }
    }

    if (chosen == null) return false;
    _occupied.add(chosen);
    canvas.drawRRect(
      RRect.fromRectAndRadius(chosen, const Radius.circular(4)),
      Paint()..color = haloColor.withValues(alpha: 0.84),
    );
    tp.paint(canvas, Offset(chosen.left + 3, chosen.top + 1));
    return true;
  }

  void paintAxisTick(Canvas canvas, String text, Offset pos,
      {bool centerX = false, bool rightAlign = false}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: baseStyle),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout(maxWidth: 60);
    var dx = pos.dx;
    if (centerX) dx -= tp.width / 2;
    if (rightAlign) dx -= tp.width;
    final rect = Rect.fromLTWH(dx, pos.dy, tp.width, tp.height);
    if (rect.left < bounds.left - 2 ||
        rect.right > bounds.right + 2 ||
        rect.top < bounds.top - 2 ||
        rect.bottom > bounds.bottom + 2) {
      return;
    }
    final padded = Rect.fromLTRB(
      dx - 2.5,
      pos.dy - 1,
      dx + tp.width + 2.5,
      pos.dy + tp.height + 1,
    );
    if (_occupied.any((o) => o.overlaps(padded))) return;
    _occupied.add(rect);
    tp.paint(canvas, Offset(dx, pos.dy));
  }
}

class _VisualPainterAdapter extends CustomPainter {
  _VisualPainterAdapter({
    required this.plan,
    required this.scheme,
    required this.surfaceColor,
    required this.textStyle,
    required this.textScaler,
    required this.selectedIndex,
    required this.cursorX,
  });

  final IuiVisualPlan plan;
  final ColorScheme scheme;
  final Color surfaceColor;
  final TextStyle textStyle;
  final TextScaler textScaler;
  final int? selectedIndex;
  final double? cursorX;

  @override
  void paint(Canvas canvas, Size size) {
    final placer = _LabelPlacer(
      bounds: Offset.zero & size,
      baseStyle: textStyle.copyWith(color: scheme.onSurface),
      haloColor: surfaceColor,
      textScaler: textScaler,
    );
    switch (plan) {
      case IuiFunctionVisualPlan p:
        _paintFunction(canvas, size, p, placer);
      case IuiGeometryVisualPlan p:
        _paintGeometry(canvas, size, p, placer);
      case IuiVectorVisualPlan p:
        _paintVector(canvas, size, p, placer);
      case IuiNumberLineVisualPlan p:
        _paintNumberLine(canvas, size, p, placer);
      case IuiInvalidVisualPlan _:
        break;
    }
  }

  void _paintFunction(Canvas canvas, Size size, IuiFunctionVisualPlan p,
      _LabelPlacer placer) {
    final palette = _visualPalette(scheme);
    const padLeft = 42.0;
    const padRight = 14.0;
    const padTop = 14.0;
    const padBottom = 26.0;
    final plot = Rect.fromLTRB(
      padLeft,
      padTop,
      math.max(padLeft + 20, size.width - padRight),
      math.max(padTop + 20, size.height - padBottom),
    );
    final xSpan = math.max(1e-6, p.xMax - p.xMin);
    final ySpan = math.max(1e-6, p.yMax - p.yMin);
    double toPxX(double x) => plot.left + ((x - p.xMin) / xSpan) * plot.width;
    double toPxY(double y) => plot.bottom - ((y - p.yMin) / ySpan) * plot.height;

    final gridPaint = Paint()
      ..color = scheme.outlineVariant.withValues(alpha: 0.4)
      ..strokeWidth = 0.8;

    final xTicks = _niceAxisTicks(
      p.xMin,
      p.xMax,
      maxCount: (plot.width / 54).floor().clamp(2, 6),
    );
    for (final vx in xTicks) {
      final gx = toPxX(vx);
      if (gx < plot.left - 1 || gx > plot.right + 1) continue;
      canvas.drawLine(Offset(gx, plot.top), Offset(gx, plot.bottom), gridPaint);
      placer.paintAxisTick(canvas, _fmtNum(vx), Offset(gx, plot.bottom + 4),
          centerX: true);
    }
    final yTicks = _niceAxisTicks(p.yMin, p.yMax, maxCount: 5);
    for (final vy in yTicks) {
      final gy = toPxY(vy);
      if (gy < plot.top - 1 || gy > plot.bottom + 1) continue;
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), gridPaint);
      placer.paintAxisTick(canvas, _fmtNum(vy), Offset(plot.left - 5, gy - 6),
          rightAlign: true);
    }

    final axisPaint = Paint()
      ..color = scheme.onSurfaceVariant.withValues(alpha: 0.85)
      ..strokeWidth = 1.4;
    if (p.xMin <= 0 && p.xMax >= 0) {
      final ox = toPxX(0);
      canvas.drawLine(Offset(ox, plot.top), Offset(ox, plot.bottom), axisPaint);
      _drawArrowHead(canvas, Offset(ox, plot.top + 8), Offset(ox, plot.top),
          axisPaint.color, 6);
    }
    if (p.yMin <= 0 && p.yMax >= 0) {
      final oy = toPxY(0);
      canvas.drawLine(Offset(plot.left, oy), Offset(plot.right, oy), axisPaint);
      _drawArrowHead(canvas, Offset(plot.right - 8, oy), Offset(plot.right, oy),
          axisPaint.color, 6);
    }

    canvas.save();
    canvas.clipRect(plot);

    // 1) Shaded regions with non-color 45-deg hatching + translucent fill
    for (final s in p.shades) {
      if (s.upper.isEmpty) continue;
      final path = Path()
        ..moveTo(toPxX(s.upper.first.dx), toPxY(s.upper.first.dy));
      for (var i = 1; i < s.upper.length; i++) {
        path.lineTo(toPxX(s.upper[i].dx), toPxY(s.upper[i].dy));
      }
      for (var i = s.lower.length - 1; i >= 0; i--) {
        path.lineTo(toPxX(s.lower[i].dx), toPxY(s.lower[i].dy));
      }
      path.close();

      canvas.drawPath(
        path,
        Paint()..color = scheme.primary.withValues(alpha: 0.16),
      );
      canvas.save();
      canvas.clipPath(path);
      final hatchPaint = Paint()
        ..color = scheme.primary.withValues(alpha: 0.32)
        ..strokeWidth = 1.1;
      for (var d = -plot.height; d < plot.width + plot.height; d += 8.0) {
        canvas.drawLine(
          Offset(plot.left + d, plot.bottom),
          Offset(plot.left + d + plot.height, plot.top),
          hatchPaint,
        );
      }
      canvas.restore();

      // Dashed vertical boundary rails at from and to
      final boundPaint = Paint()
        ..color = scheme.primary.withValues(alpha: 0.75)
        ..strokeWidth = 1.3;
      _drawDashedLine(
        canvas,
        Offset(toPxX(s.from), toPxY(s.lower.first.dy)),
        Offset(toPxX(s.from), toPxY(s.upper.first.dy)),
        boundPaint,
      );
      _drawDashedLine(
        canvas,
        Offset(toPxX(s.to), toPxY(s.lower.last.dy)),
        Offset(toPxX(s.to), toPxY(s.upper.last.dy)),
        boundPaint,
      );
    }

    // 2) Reference vertical / horizontal lines
    final refPaint = Paint()
      ..color = scheme.onSurfaceVariant.withValues(alpha: 0.55)
      ..strokeWidth = 1.1;
    for (final vl in p.vlines) {
      final vx = toPxX(vl.x);
      _drawDashedLine(canvas, Offset(vx, plot.top), Offset(vx, plot.bottom), refPaint);
    }
    for (final hl in p.hlines) {
      final hy = toPxY(hl.y);
      _drawDashedLine(canvas, Offset(plot.left, hy), Offset(plot.right, hy), refPaint);
    }

    // 3) Curves
    for (var ci = 0; ci < p.curves.length; ci++) {
      final c = p.curves[ci];
      final color = palette[ci % palette.length];
      final paint = Paint()
        ..color = color
        ..strokeWidth = selectedIndex == ci ? 3.2 : 2.3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      Path? path;
      Offset? prevRaw;
      for (final raw in c.samples) {
        if (raw == null ||
            (prevRaw != null && (raw.dy - prevRaw.dy).abs() > ySpan * 1.4)) {
          if (path != null) {
            if (c.dashed) {
              _drawDashedPath(canvas, path, paint);
            } else {
              canvas.drawPath(path, paint);
            }
          }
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
      if (path != null) {
        if (c.dashed) {
          _drawDashedPath(canvas, path, paint);
        } else {
          canvas.drawPath(path, paint);
        }
      }
    }

    // 4) Tangents
    for (final t in p.tangents) {
      final tp1 = Offset(toPxX(t.p1.dx), toPxY(t.p1.dy));
      final tp2 = Offset(toPxX(t.p2.dx), toPxY(t.p2.dy));
      _drawDashedLine(
        canvas,
        tp1,
        tp2,
        Paint()
          ..color = scheme.tertiary
          ..strokeWidth = 2.0,
      );
      final atPx = Offset(toPxX(t.atX), toPxY(t.atY));
      canvas.drawCircle(atPx, 4.5, Paint()..color = scheme.tertiary);
    }

    // 5) Key points + dropLines
    for (final pt in p.points) {
      final px = Offset(toPxX(pt.x), toPxY(pt.y));
      if (pt.dropLines) {
        final dropPaint = Paint()
          ..color = scheme.outline.withValues(alpha: 0.65)
          ..strokeWidth = 1.0;
        if (p.yMin <= 0 && p.yMax >= 0) {
          _drawDashedLine(canvas, px, Offset(px.dx, toPxY(0)), dropPaint);
        }
        if (p.xMin <= 0 && p.xMax >= 0) {
          _drawDashedLine(canvas, px, Offset(toPxX(0), px.dy), dropPaint);
        }
      }
      if (pt.hollow) {
        canvas.drawCircle(
            px, 4.8, Paint()..color = scheme.surfaceContainerHigh);
        canvas.drawCircle(
            px,
            4.8,
            Paint()
              ..color = scheme.secondary
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.2);
      } else {
        canvas.drawCircle(px, 4.5, Paint()..color = scheme.secondary);
        canvas.drawCircle(px, 2.0, Paint()..color = scheme.surface);
      }
    }

    // 6) Interactive cursor
    final cx = cursorX;
    if (cx != null && cx >= p.xMin && cx <= p.xMax) {
      final cpx = toPxX(cx);
      canvas.drawLine(
        Offset(cpx, plot.top),
        Offset(cpx, plot.bottom),
        Paint()
          ..color = scheme.onSurfaceVariant.withValues(alpha: 0.55)
          ..strokeWidth = 1.1,
      );
      for (var ci = 0; ci < p.curves.length; ci++) {
        final cy = evaluateMathExpression(p.curves[ci].expr, {'x': cx});
        if (cy != null && cy.isFinite) {
          final py = toPxY(cy);
          if (py >= plot.top && py <= plot.bottom) {
            canvas.drawCircle(
                Offset(cpx, py), 4.5, Paint()..color = palette[ci % palette.length]);
            canvas.drawCircle(Offset(cpx, py), 2, Paint()..color = scheme.surface);
          }
        }
      }
    }
    canvas.restore();

    // Place labels safely outside clipping collisions
    for (final s in p.shades) {
      if (s.label.isNotEmpty && s.upper.isNotEmpty) {
        final mid = s.upper[s.upper.length ~/ 2];
        final midLow = s.lower[s.lower.length ~/ 2];
        final anchor = Offset(
          toPxX((s.from + s.to) / 2),
          toPxY((mid.dy + midLow.dy) * 0.45),
        );
        placer.place(canvas, s.label, anchor,
            offsets: const [Offset(0, 0), Offset(0, -18), Offset(18, -12)],
            color: scheme.primary,
            centerOnOffset: true);
      }
    }
    for (final pt in p.points) {
      final anchor = Offset(toPxX(pt.x), toPxY(pt.y));
      placer.place(canvas, pt.label, anchor, color: scheme.secondary);
    }
    for (final t in p.tangents) {
      if (t.label.isNotEmpty) {
        placer.place(canvas, t.label, Offset(toPxX(t.atX), toPxY(t.atY)),
            color: scheme.tertiary);
      }
    }
  }

  void _paintGeometry(Canvas canvas, Size size, IuiGeometryVisualPlan p,
      _LabelPlacer placer) {
    final map = _IsotropicTransform.fit(
      size: size,
      xMin: p.xMin,
      xMax: p.xMax,
      yMin: p.yMin,
      yMax: p.yMax,
    );

    if (p.showGrid) {
      final gp = Paint()
        ..color = scheme.outlineVariant.withValues(alpha: 0.35)
        ..strokeWidth = 0.8;
      final step = _niceStep(math.max(p.xMax - p.xMin, p.yMax - p.yMin) / 4);
      for (var gx = (p.xMin / step).floor() * step; gx <= p.xMax; gx += step) {
        final px = map.toPx(Offset(gx, 0)).dx;
        if (px >= map.plotRect.left && px <= map.plotRect.right) {
          canvas.drawLine(
              Offset(px, map.plotRect.top), Offset(px, map.plotRect.bottom), gp);
        }
      }
      for (var gy = (p.yMin / step).floor() * step; gy <= p.yMax; gy += step) {
        final py = map.toPx(Offset(0, gy)).dy;
        if (py >= map.plotRect.top && py <= map.plotRect.bottom) {
          canvas.drawLine(
              Offset(map.plotRect.left, py), Offset(map.plotRect.right, py), gp);
        }
      }
    }
    if (p.showAxes) {
      final ap = Paint()
        ..color = scheme.onSurfaceVariant.withValues(alpha: 0.6)
        ..strokeWidth = 1.1;
      final o = map.toPx(Offset.zero);
      if (o.dx >= map.plotRect.left && o.dx <= map.plotRect.right) {
        canvas.drawLine(
            Offset(o.dx, map.plotRect.top), Offset(o.dx, map.plotRect.bottom), ap);
      }
      if (o.dy >= map.plotRect.top && o.dy <= map.plotRect.bottom) {
        canvas.drawLine(
            Offset(map.plotRect.left, o.dy), Offset(map.plotRect.right, o.dy), ap);
      }
    }

    // Polygons
    for (final poly in p.polygons) {
      final pts = [for (final v in poly.vertices) map.toPx(v)];
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        path.lineTo(pts[i].dx, pts[i].dy);
      }
      path.close();
      if (poly.fill) {
        canvas.drawPath(
            path, Paint()..color = scheme.primary.withValues(alpha: 0.08));
      }
      final stroke = Paint()
        ..color = scheme.primary
        ..strokeWidth = 2.1
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round;
      if (poly.dashed) {
        _drawDashedPath(canvas, path, stroke);
      } else {
        canvas.drawPath(path, stroke);
      }
    }

    // Circles
    for (final c in p.circles) {
      final centerPx = map.toPx(c.center);
      final rPx = c.radius * map.scale;
      final paint = Paint()
        ..color = scheme.secondary
        ..strokeWidth = 1.8
        ..style = PaintingStyle.stroke;
      if (c.dashed) {
        final oval = Rect.fromCircle(center: centerPx, radius: rPx);
        _drawDashedPath(canvas, Path()..addOval(oval), paint);
      } else {
        canvas.drawCircle(centerPx, rPx, paint);
      }
    }

    // Segments
    final centroid = p.points.isEmpty
        ? Offset.zero
        : Offset(
            p.points.map((e) => e.pos.dx).reduce((a, b) => a + b) /
                p.points.length,
            p.points.map((e) => e.pos.dy).reduce((a, b) => a + b) /
                p.points.length,
          );
    final centroidPx = map.toPx(centroid);

    for (final seg in p.segments) {
      final a = map.toPx(seg.a);
      final b = map.toPx(seg.b);
      final paint = Paint()
        ..color = seg.style == 'dashed' ? scheme.onSurfaceVariant : scheme.primary
        ..strokeWidth = seg.style == 'dashed' ? 1.6 : 2.1
        ..strokeCap = StrokeCap.round;
      if (seg.style == 'dashed' || seg.style == 'dotted') {
        _drawDashedLine(canvas, a, b, paint,
            dash: seg.style == 'dotted' ? 2.5 : 5.5, gap: 4.0);
      } else {
        canvas.drawLine(a, b, paint);
      }
      if (seg.tickMarks > 0) {
        final dir = b - a;
        final len = dir.distance;
        if (len > 12) {
          final u = dir / len;
          final n = Offset(-u.dy, u.dx);
          final mid = (a + b) / 2;
          for (var t = 0; t < seg.tickMarks; t++) {
            final shift = (t - (seg.tickMarks - 1) / 2) * 4.5;
            final c = mid + u * shift;
            canvas.drawLine(c - n * 4.5, c + n * 4.5, paint..strokeWidth = 1.4);
          }
        }
      }
      if (seg.label.isNotEmpty) {
        final mid = (a + b) / 2;
        final d = b - a;
        final len = d.distance;
        if (len > 1) {
          var n = Offset(-d.dy / len, d.dx / len);
          if (p.points.length >= 3 &&
              ((mid + n * 12) - centroidPx).distance <
                  ((mid - n * 12) - centroidPx).distance) {
            n = -n;
          }
          placer.place(
            canvas,
            seg.label,
            mid,
            offsets: [n * 24, n * 32, -n * 24, n * 18],
            centerOnOffset: true,
          );
        }
      }
    }

    // Right angles
    for (final ra in p.rightAngles) {
      final v = map.toPx(ra.vertex);
      final u1 = map.toPx(ra.p1) - v;
      final u2 = map.toPx(ra.p2) - v;
      final l1 = u1.distance;
      final l2 = u2.distance;
      if (l1 > 4 && l2 > 4) {
        final s = math.min(13.0, math.min(l1, l2) * 0.28);
        final e1 = u1 / l1 * s;
        final e2 = u2 / l2 * s;
        final corner = v + e1 + e2;
        final rp = Paint()
          ..color = scheme.tertiary
          ..strokeWidth = 1.6
          ..style = PaintingStyle.stroke;
        canvas.drawPath(
          Path()
            ..moveTo(v.dx + e1.dx, v.dy + e1.dy)
            ..lineTo(corner.dx, corner.dy)
            ..lineTo(v.dx + e2.dx, v.dy + e2.dy),
          rp,
        );
      }
    }

    // Angles
    for (final ang in p.angles) {
      final v = map.toPx(ang.vertex);
      final u1 = map.toPx(ang.p1) - v;
      final u2 = map.toPx(ang.p2) - v;
      final l1 = u1.distance;
      final l2 = u2.distance;
      if (l1 < 8 || l2 < 8) continue;
      final a1 = math.atan2(u1.dy, u1.dx);
      final a2 = math.atan2(u2.dy, u2.dx);
      var sweep = a2 - a1;
      while (sweep <= -math.pi) {
        sweep += 2 * math.pi;
      }
      while (sweep > math.pi) {
        sweep -= 2 * math.pi;
      }
      if (ang.reflex && sweep.abs() < math.pi) {
        sweep = sweep > 0 ? sweep - 2 * math.pi : sweep + 2 * math.pi;
      }
      final r = math.min(22.0, math.min(l1, l2) * 0.36);
      final ap = Paint()
        ..color = scheme.tertiary
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke;
      canvas.drawArc(Rect.fromCircle(center: v, radius: r), a1, sweep, false, ap);
      if (ang.doubleArc && r > 8) {
        canvas.drawArc(
            Rect.fromCircle(center: v, radius: r - 3.5), a1, sweep, false, ap);
      }
      if (ang.label.isNotEmpty) {
        final bis = a1 + sweep / 2;
        final dir = Offset(math.cos(bis), math.sin(bis));
        placer.place(
          canvas,
          ang.label,
          v,
          offsets: [dir * (r + 14), dir * (r + 24), -dir * 16],
          color: scheme.tertiary,
          centerOnOffset: true,
        );
      }
    }

    // Vertices on top
    for (var i = 0; i < p.points.length; i++) {
      final pt = p.points[i];
      final px = map.toPx(pt.pos);
      final sel = selectedIndex == i;
      if (pt.hollow) {
        canvas.drawCircle(px, sel ? 6 : 4.5, Paint()..color = scheme.surfaceContainerHigh);
        canvas.drawCircle(
          px,
          sel ? 6 : 4.5,
          Paint()
            ..color = scheme.primary
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
      } else {
        canvas.drawCircle(px, sel ? 6 : 4.2, Paint()..color = scheme.primary);
      }
      final label = pt.showCoord
          ? '${pt.label}(${_fmtNum(pt.pos.dx)},${_fmtNum(pt.pos.dy)})'
          : pt.label;
      var out = px - centroidPx;
      if (out.distance < 1) out = const Offset(0, -1);
      out = out / out.distance;
      placer.place(
        canvas,
        label,
        px,
        offsets: [
          out * 14,
          Offset(out.dx * 14, -14),
          const Offset(10, -14),
          const Offset(-10, -14),
          const Offset(10, 14),
          const Offset(-10, 14),
        ],
        centerOnOffset: true,
      );
    }
  }

  void _paintVector(Canvas canvas, Size size, IuiVectorVisualPlan p,
      _LabelPlacer placer) {
    final palette = _visualPalette(scheme);
    final map = _IsotropicTransform.fit(
      size: size,
      xMin: p.xMin,
      xMax: p.xMax,
      yMin: p.yMin,
      yMax: p.yMax,
    );

    final oPx = map.toPx(p.bodyAt);

    // Optional inclined slope + block body
    if (p.slopeDeg != null && p.slopeDeg!.abs() > 0.1) {
      final rad = p.slopeDeg! * math.pi / 180.0;
      final dir = Offset(math.cos(rad), -math.sin(rad));
      final planePaint = Paint()
        ..color = scheme.outlineVariant
        ..strokeWidth = 2.0;
      canvas.drawLine(oPx - dir * 85, oPx + dir * 85, planePaint);
    }
    if (p.showAxes) {
      final rad = p.axesAngleDeg * math.pi / 180.0;
      final xDir = Offset(math.cos(rad), -math.sin(rad));
      final yDir = Offset(-math.sin(rad), -math.cos(rad));
      final axPaint = Paint()
        ..color = scheme.onSurfaceVariant.withValues(alpha: 0.45)
        ..strokeWidth = 1.1;
      _drawDashedLine(canvas, oPx - xDir * 70, oPx + xDir * 90, axPaint);
      _drawDashedLine(canvas, oPx - yDir * 70, oPx + yDir * 90, axPaint);
      placer.place(canvas, p.xLabel, oPx + xDir * 92,
          offsets: const [Offset(6, 0)], color: scheme.onSurfaceVariant);
      placer.place(canvas, p.yLabel, oPx + yDir * 92,
          offsets: const [Offset(0, -10)], color: scheme.onSurfaceVariant);
    }

    if (p.bodyType == 'block' || p.bodyType == 'incline') {
      canvas.save();
      canvas.translate(oPx.dx, oPx.dy);
      if (p.slopeDeg != null) {
        canvas.rotate(-p.slopeDeg! * math.pi / 180.0);
      }
      final box = Rect.fromCenter(center: Offset.zero, width: 28, height: 20);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(4)),
        Paint()..color = scheme.surfaceContainerHighest,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(4)),
        Paint()
          ..color = scheme.outline
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
      canvas.restore();
      if (p.bodyLabel.isNotEmpty) {
        placer.place(canvas, p.bodyLabel, oPx,
            offsets: const [Offset(-16, 16), Offset(16, 16)]);
      }
    } else {
      canvas.drawCircle(oPx, 4.0, Paint()..color = scheme.onSurface);
    }

    // Angle arcs
    for (final ang in p.angles) {
      final aOrigin = map.toPx(ang.origin);
      // Math angles (CCW from +x) -> canvas angles (CW from +x) negate!
      final a1 = -ang.fromDeg * math.pi / 180.0;
      final a2 = -ang.toDeg * math.pi / 180.0;
      var sweep = a2 - a1;
      while (sweep <= -math.pi) {
        sweep += 2 * math.pi;
      }
      while (sweep > math.pi) {
        sweep -= 2 * math.pi;
      }
      const r = 26.0;
      canvas.drawArc(
        Rect.fromCircle(center: aOrigin, radius: r),
        a1,
        sweep,
        false,
        Paint()
          ..color = scheme.tertiary
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
      if (ang.label.isNotEmpty) {
        final bis = a1 + sweep / 2;
        final dir = Offset(math.cos(bis), math.sin(bis));
        placer.place(canvas, ang.label, aOrigin + dir * (r + 14),
            offsets: const [Offset(0, 0)],
            color: scheme.tertiary,
            centerOnOffset: true);
      }
    }

    // Vectors and orthogonal components
    for (var i = 0; i < p.vectors.length; i++) {
      final v = p.vectors[i];
      final color = v.role == 'resultant'
          ? scheme.tertiary
          : palette[i % palette.length];
      final start = map.toPx(v.origin);
      final end = map.toPx(Offset(v.origin.dx + v.dx, v.origin.dy + v.dy));
      final sel = selectedIndex == i;

      if (v.showComponents) {
        final rad = v.componentAxisDeg * math.pi / 180.0;
        final e1 = Offset(math.cos(rad), math.sin(rad));
        final e2 = Offset(-math.sin(rad), math.cos(rad));
        final c1 = v.dx * e1.dx + v.dy * e1.dy;
        final c2 = v.dx * e2.dx + v.dy * e2.dy;
        final pX = map.toPx(v.origin + e1 * c1);
        final pY = map.toPx(v.origin + e2 * c2);
        final compPaint = Paint()
          ..color = color.withValues(alpha: 0.78)
          ..strokeWidth = 1.6;
        final guidePaint = Paint()
          ..color = scheme.outline.withValues(alpha: 0.55)
          ..strokeWidth = 1.1;

        if (c1.abs() > 1e-4) {
          _drawDashedLine(canvas, start, pX, compPaint);
          _drawArrowHead(canvas, start, pX, compPaint.color, 7);
          _drawDashedLine(canvas, pX, end, guidePaint);
          placer.place(canvas, v.xCompLabel, (start + pX) / 2,
              offsets: const [Offset(0, 14), Offset(0, -14)],
              color: color,
              centerOnOffset: true);
        }
        if (c2.abs() > 1e-4) {
          _drawDashedLine(canvas, start, pY, compPaint);
          _drawArrowHead(canvas, start, pY, compPaint.color, 7);
          _drawDashedLine(canvas, pY, end, guidePaint);
          placer.place(canvas, v.yCompLabel, (start + pY) / 2,
              offsets: const [Offset(-16, 0), Offset(16, 0)],
              color: color,
              centerOnOffset: true);
        }
      }

      final mainPaint = Paint()
        ..color = color
        ..strokeWidth = sel ? 3.2 : (v.role == 'resultant' ? 2.8 : 2.3)
        ..strokeCap = StrokeCap.round;
      if (v.dashed) {
        _drawDashedLine(canvas, start, end, mainPaint);
      } else {
        canvas.drawLine(start, end, mainPaint);
      }
      _drawArrowHead(canvas, start, end, color, 9);

      final vDir = end - start;
      final out = vDir.distance > 1 ? vDir / vDir.distance : const Offset(1, -1);
      placer.place(
        canvas,
        v.label,
        end,
        offsets: [
          out * 14,
          Offset(out.dx * 10, -14),
          const Offset(14, -12),
          const Offset(-14, -12),
          const Offset(16, -22),
          const Offset(-16, -22),
          const Offset(12, 14),
        ],
        color: color,
        centerOnOffset: true,
      );
    }
  }

  void _paintNumberLine(Canvas canvas, Size size, IuiNumberLineVisualPlan p,
      _LabelPlacer placer) {
    final palette = _visualPalette(scheme);
    const padH = 26.0;
    final plotLeft = padH;
    final plotRight = math.max(padH + 40, size.width - padH);
    final plotW = plotRight - plotLeft;
    final span = math.max(1e-6, p.maxX - p.minX);
    double toPxX(double x) => plotLeft + ((x - p.minX) / span) * plotW;

    final hasRegions = p.regions.isNotEmpty;
    final maxRow = p.intervals.isEmpty
        ? 0
        : p.intervals.map((e) => e.row).reduce(math.max);
    final axisY = hasRegions
        ? size.height * 0.60
        : (maxRow > 0 ? size.height * 0.68 : size.height * 0.62);

    // 1) Sign regions band (below axis)
    if (hasRegions) {
      final bandTop = axisY + 26;
      final bandH = 22.0;
      for (final reg in p.regions) {
        final x1 = reg.from == null ? plotLeft : toPxX(reg.from!.clamp(p.minX, p.maxX));
        final x2 = reg.to == null ? plotRight : toPxX(reg.to!.clamp(p.minX, p.maxX));
        if (x2 <= x1 + 4) continue;
        final isPos = reg.sign == '+';
        final isNeg = reg.sign == '-';
        final regColor = isPos
            ? scheme.primary
            : (isNeg ? scheme.error : scheme.onSurfaceVariant);
        final rect = Rect.fromLTWH(x1 + 2, bandTop, x2 - x1 - 4, bandH);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(6)),
          Paint()..color = regColor.withValues(alpha: 0.12),
        );
        final borderPaint = Paint()
          ..color = regColor.withValues(alpha: 0.6)
          ..strokeWidth = 1.0
          ..style = PaintingStyle.stroke;
        if (isNeg) {
          _drawDashedPath(
            canvas,
            Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(6))),
            borderPaint,
          );
        } else {
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(6)),
            borderPaint,
          );
        }
        final tag = [reg.sign, if (reg.label.isNotEmpty) reg.label]
            .where((e) => e.isNotEmpty)
            .join(' ');
        placer.place(canvas, tag, rect.center,
            offsets: const [Offset(0, 0)],
            color: regColor,
            centerOnOffset: true);
      }
    }

    // 2) Main horizontal number axis with arrowheads
    final axisPaint = Paint()
      ..color = scheme.onSurfaceVariant
      ..strokeWidth = 1.6;
    canvas.drawLine(Offset(plotLeft - 8, axisY), Offset(plotRight + 8, axisY), axisPaint);
    _drawArrowHead(canvas, Offset(plotLeft, axisY), Offset(plotLeft - 10, axisY),
        axisPaint.color, 6);
    _drawArrowHead(canvas, Offset(plotRight, axisY), Offset(plotRight + 10, axisY),
        axisPaint.color, 6);

    // Draw critical boundary ticks first so endpoint values never lose to filler ticks
    final criticalSet = <double>{
      for (final iv in p.intervals) ...[
        if (iv.from != null) iv.from!,
        if (iv.to != null) iv.to!,
      ],
      for (final pt in p.points) pt.x,
    };
    final orderedTicks = [
      for (final c in criticalSet)
        if (c >= p.minX && c <= p.maxX) c,
      for (final t in p.ticks)
        if (!criticalSet.any((c) => (c - t).abs() < 1e-4)) t,
    ];

    for (final tick in orderedTicks) {
      final tx = toPxX(tick);
      final isZero = tick.abs() < 1e-6;
      canvas.drawLine(
        Offset(tx, axisY - (isZero ? 6 : 4)),
        Offset(tx, axisY + (isZero ? 6 : 4)),
        axisPaint..strokeWidth = isZero ? 1.8 : 1.2,
      );
      placer.paintAxisTick(canvas, _fmtNum(tick), Offset(tx, axisY + 7),
          centerX: true);
    }

    // 3) Intervals & rays above the axis
    for (var i = 0; i < p.intervals.length; i++) {
      final iv = p.intervals[i];
      final color = palette[i % palette.length];
      final rowY = axisY - 26.0 - iv.row * 26.0;
      final x1 = iv.from == null ? plotLeft - 4 : toPxX(iv.from!.clamp(p.minX, p.maxX));
      final x2 = iv.to == null ? plotRight + 4 : toPxX(iv.to!.clamp(p.minX, p.maxX));
      final sel = selectedIndex == i;

      final barPaint = Paint()
        ..color = color
        ..strokeWidth = sel ? 4.2 : 3.2
        ..strokeCap = StrokeCap.round;

      final guidePaint = Paint()
        ..color = color.withValues(alpha: 0.55)
        ..strokeWidth = 1.1;

      if (iv.from != null) {
        _drawDashedLine(canvas, Offset(x1, rowY), Offset(x1, axisY), guidePaint);
      }
      if (iv.to != null) {
        _drawDashedLine(canvas, Offset(x2, rowY), Offset(x2, axisY), guidePaint);
      }

      canvas.drawLine(Offset(x1, rowY), Offset(x2, rowY), barPaint);
      if (iv.from == null) {
        _drawArrowHead(canvas, Offset(x1 + 10, rowY), Offset(x1 - 4, rowY), color, 7.5);
      } else {
        _drawEndpoint(canvas, Offset(x1, rowY), color, open: iv.leftOpen);
      }
      if (iv.to == null) {
        _drawArrowHead(canvas, Offset(x2 - 10, rowY), Offset(x2 + 4, rowY), color, 7.5);
      } else {
        _drawEndpoint(canvas, Offset(x2, rowY), color, open: iv.rightOpen);
      }

      final lbl = iv.label;
      if (lbl.isNotEmpty) {
        placer.place(
          canvas,
          lbl,
          Offset((x1 + x2) / 2, rowY),
          offsets: const [Offset(0, -14), Offset(18, -14), Offset(-18, -14)],
          color: color,
          centerOnOffset: true,
        );
      }
    }

    // 4) Discrete number-line points
    for (final pt in p.points) {
      final px = Offset(toPxX(pt.x.clamp(p.minX, p.maxX)), axisY);
      _drawEndpoint(canvas, px, scheme.secondary, open: pt.open);
      placer.place(canvas, pt.label, px,
          offsets: const [Offset(0, -16), Offset(12, -16), Offset(-12, -16)],
          color: scheme.secondary,
          centerOnOffset: true);
    }
  }

  List<double> _niceAxisTicks(
    double minVal,
    double maxVal, {
    int maxCount = 5,
  }) {
    final span = maxVal - minVal;
    if (span <= 0 || !span.isFinite) return const [];
    final rough = span / math.max(1, maxCount);
    final mag = math.pow(10, (math.log(rough) / math.ln10).floor()).toDouble();
    final norm = rough / mag;
    final niceNorm = norm <= 1.2
        ? 1.0
        : (norm <= 2.2 ? 2.0 : (norm <= 2.8 ? 2.5 : (norm <= 5.5 ? 5.0 : 10.0)));
    final step = niceNorm * mag;
    if (step <= 0 || !step.isFinite) return const [];
    final first = (minVal / step).ceil() * step;
    final out = <double>[];
    for (var v = first; v <= maxVal + step * 1e-6 && out.length < 16; v += step) {
      final clean = v.abs() < step * 1e-6 ? 0.0 : v;
      if (clean >= minVal - 1e-6 && clean <= maxVal + 1e-6) {
        out.add(clean);
      }
    }
    return out;
  }

  void _drawEndpoint(Canvas canvas, Offset center, Color color,
      {required bool open}) {
    if (open) {
      canvas.drawCircle(center, 5.0, Paint()..color = surfaceColor);
      canvas.drawCircle(
        center,
        5.0,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4,
      );
    } else {
      canvas.drawCircle(center, 5.0, Paint()..color = color);
    }
  }

  void _drawArrowHead(
      Canvas canvas, Offset from, Offset to, Color color, double size) {
    final d = to - from;
    final len = d.distance;
    if (len < 1e-3) return;
    final u = d / len;
    final n = Offset(-u.dy, u.dx);
    final back = to - u * size;
    final p1 = back + n * (size * 0.55);
    final p2 = back - n * (size * 0.55);
    final path = Path()
      ..moveTo(to.dx, to.dy)
      ..lineTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint,
      {double dash = 5.5, double gap = 4.0}) {
    final d = b - a;
    final len = d.distance;
    if (len < 1) return;
    final u = d / len;
    var dist = 0.0;
    while (dist < len) {
      final end = math.min(len, dist + dash);
      canvas.drawLine(a + u * dist, a + u * end, paint);
      dist += dash + gap;
    }
  }

  void _drawDashedPath(Canvas canvas, Path path, Paint paint,
      {double dash = 5.5, double gap = 4.0}) {
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final end = math.min(metric.length, dist + dash);
        canvas.drawPath(metric.extractPath(dist, end), paint);
        dist += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VisualPainterAdapter old) =>
      old.plan != plan ||
      old.scheme != scheme ||
      old.surfaceColor != surfaceColor ||
      old.selectedIndex != selectedIndex ||
      old.cursorX != cursorX ||
      old.textScaler != textScaler;
}

extension _VisualStringFallback on String {
  String ifEmpty(String Function() next) => isEmpty ? next() : this;
}
