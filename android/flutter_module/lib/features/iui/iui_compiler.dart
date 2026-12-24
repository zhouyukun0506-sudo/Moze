import 'dart:convert';
import 'dart:math' as math;

import 'iui_protocol.dart';
import 'iui_spec.dart';

/// Safe, sandboxed expression AST & evaluator with:
/// - Depth cap (`kIuiMaxAstDepth`), node cap (`kIuiMaxAstNodes`), eval step cap.
/// - Dependency tracking (`dependencies`) for selective reactive recomputation.
/// - Arithmetic, comparisons, logical operators, ternary (`? :`), and safe
///   math/time/aggregate functions. Zero `eval`, FS, network, or host access.
sealed class IuiExprNode {
  const IuiExprNode();
  void collectDeps(Set<String> out);
}

final class _NumLit extends IuiExprNode {
  const _NumLit(this.value);
  final double value;
  @override
  void collectDeps(Set<String> out) {}
}

final class _StrLit extends IuiExprNode {
  const _StrLit(this.value);
  final String value;
  @override
  void collectDeps(Set<String> out) {}
}

final class _BoolLit extends IuiExprNode {
  const _BoolLit(this.value);
  final bool value;
  @override
  void collectDeps(Set<String> out) {}
}

final class _VarRef extends IuiExprNode {
  const _VarRef(this.name);
  final String name;
  @override
  void collectDeps(Set<String> out) => out.add(name);
}

final class _UnaryOp extends IuiExprNode {
  const _UnaryOp(this.op, this.operand);
  final String op;
  final IuiExprNode operand;
  @override
  void collectDeps(Set<String> out) => operand.collectDeps(out);
}

final class _BinaryOp extends IuiExprNode {
  const _BinaryOp(this.op, this.left, this.right);
  final String op;
  final IuiExprNode left;
  final IuiExprNode right;
  @override
  void collectDeps(Set<String> out) {
    left.collectDeps(out);
    right.collectDeps(out);
  }
}

final class _Ternary extends IuiExprNode {
  const _Ternary(this.cond, this.thenExpr, this.elseExpr);
  final IuiExprNode cond;
  final IuiExprNode thenExpr;
  final IuiExprNode elseExpr;
  @override
  void collectDeps(Set<String> out) {
    cond.collectDeps(out);
    thenExpr.collectDeps(out);
    elseExpr.collectDeps(out);
  }
}

final class _Call extends IuiExprNode {
  const _Call(this.name, this.args);
  final String name;
  final List<IuiExprNode> args;
  @override
  void collectDeps(Set<String> out) {
    for (final a in args) {
      a.collectDeps(out);
    }
  }
}

class IuiCompiledExpr {
  IuiCompiledExpr._({
    required this.source,
    required this.ast,
    required this.dependencies,
    this.error,
  });

  final String source;
  final IuiExprNode? ast;
  final Set<String> dependencies;
  final String? error;

  bool get isValid => ast != null && error == null;

  Object? eval(Map<String, Object?> scope) {
    if (ast == null) return null;
    final budget = _EvalBudget(kIuiMaxEvalSteps);
    try {
      return _evalNode(ast!, scope, budget);
    } on _EvalAbort {
      return null;
    }
  }

  double? evalNumber(Map<String, Object?> scope) {
    final v = eval(scope);
    if (v is num && v.isFinite && v.abs() <= 1e12) return v.toDouble();
    if (v is bool) return v ? 1.0 : 0.0;
    return null;
  }

  bool evalBool(Map<String, Object?> scope) {
    final v = eval(scope);
    if (v is bool) return v;
    if (v is num) return v.isFinite && v > 0;
    if (v is String) return v.isNotEmpty && v != 'false' && v != '0';
    return false;
  }
}

class _EvalBudget {
  _EvalBudget(this.remaining);
  int remaining;
  void tick() {
    if (--remaining < 0) throw const _EvalAbort();
  }
}

class _EvalAbort implements Exception {
  const _EvalAbort();
}

const Set<String> _safeFunctions = {
  'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'sinh', 'cosh', 'tanh',
  'sqrt', 'abs', 'ln', 'log', 'log10', 'lg', 'exp', 'round', 'floor', 'ceil',
  'sign', 'min', 'max', 'pow', 'clamp', 'sum', 'avg', 'len', 'if',
};

double? _toNum(Object? v) {
  if (v is num && v.isFinite) return v.toDouble();
  if (v is bool) return v ? 1.0 : 0.0;
  if (v is String) {
    final d = double.tryParse(v.trim());
    return (d != null && d.isFinite) ? d : null;
  }
  return null;
}

bool _toBool(Object? v) {
  if (v is bool) return v;
  if (v is num) return v.isFinite && v != 0;
  if (v is String) return v.isNotEmpty && v != 'false' && v != '0';
  if (v is List) return v.isNotEmpty;
  return false;
}

Object? _evalNode(
    IuiExprNode node, Map<String, Object?> scope, _EvalBudget budget) {
  budget.tick();
  switch (node) {
    case _NumLit(:final value):
      return value;
    case _StrLit(:final value):
      return value;
    case _BoolLit(:final value):
      return value;
    case _VarRef(:final name):
      if (name == 'pi') return math.pi;
      if (name == 'tau') return math.pi * 2;
      if (name == 'e' && !scope.containsKey('e')) return math.e;
      if (scope.containsKey(name)) return scope[name];
      final lower = name.toLowerCase();
      for (final entry in scope.entries) {
        if (entry.key.toLowerCase() == lower) return entry.value;
      }
      return null;
    case _UnaryOp(:final op, :final operand):
      final v = _evalNode(operand, scope, budget);
      if (op == '!') return !_toBool(v);
      final n = _toNum(v);
      if (n == null) return null;
      return op == '-' ? -n : n;
    case _Ternary(:final cond, :final thenExpr, :final elseExpr):
      return _toBool(_evalNode(cond, scope, budget))
          ? _evalNode(thenExpr, scope, budget)
          : _evalNode(elseExpr, scope, budget);
    case _BinaryOp(:final op, :final left, :final right):
      if (op == '&&') {
        return _toBool(_evalNode(left, scope, budget)) &&
            _toBool(_evalNode(right, scope, budget));
      }
      if (op == '||') {
        return _toBool(_evalNode(left, scope, budget)) ||
            _toBool(_evalNode(right, scope, budget));
      }
      final lv = _evalNode(left, scope, budget);
      final rv = _evalNode(right, scope, budget);
      if (op == '==') return _valuesEqual(lv, rv);
      if (op == '!=') return !_valuesEqual(lv, rv);
      final ln = _toNum(lv);
      final rn = _toNum(rv);
      if (ln == null || rn == null) {
        if (op == '+' && (lv is String || rv is String)) {
          return '${lv ?? ''}${rv ?? ''}';
        }
        return null;
      }
      final result = switch (op) {
        '+' => ln + rn,
        '-' => ln - rn,
        '*' => ln * rn,
        '/' => rn == 0 ? double.nan : ln / rn,
        '%' => rn == 0 ? double.nan : ln % rn,
        '^' => math.pow(ln, rn).toDouble(),
        '<' => ln < rn ? true : false,
        '<=' => ln <= rn ? true : false,
        '>' => ln > rn ? true : false,
        '>=' => ln >= rn ? true : false,
        _ => null,
      };
      if (result is num && (!result.isFinite || result.abs() > 1e12)) return null;
      return result;
    case _Call(:final name, :final args):
      if (name == 'if' && args.length >= 3) {
        return _toBool(_evalNode(args[0], scope, budget))
            ? _evalNode(args[1], scope, budget)
            : _evalNode(args[2], scope, budget);
      }
      final values = <Object?>[
        for (final a in args) _evalNode(a, scope, budget),
      ];
      if (name == 'len' && values.isNotEmpty) {
        final first = values.first;
        if (first is List) return first.length.toDouble();
        if (first is String) return first.length.toDouble();
        if (first is Map) return first.length.toDouble();
        return 0.0;
      }
      if (name == 'sum' || name == 'avg') {
        final flat = <double>[];
        for (final v in values) {
          if (v is List) {
            for (final item in v) {
              final d = _toNum(item);
              if (d != null) flat.add(d);
            }
          } else {
            final d = _toNum(v);
            if (d != null) flat.add(d);
          }
        }
        if (flat.isEmpty) return 0.0;
        final total = flat.reduce((a, b) => a + b);
        return name == 'avg' ? total / flat.length : total;
      }
      final nums = values.map(_toNum).toList();
      if (nums.isEmpty || nums.first == null) return null;
      final a = nums[0]!;
      final b = nums.length > 1 ? nums[1] : null;
      final c = nums.length > 2 ? nums[2] : null;
      final out = switch (name) {
        'sin' => math.sin(a),
        'cos' => math.cos(a),
        'tan' => math.tan(a),
        'asin' => math.asin(a),
        'acos' => math.acos(a),
        'atan' => b != null ? math.atan2(a, b) : math.atan(a),
        'sinh' => (math.exp(a) - math.exp(-a)) / 2,
        'cosh' => (math.exp(a) + math.exp(-a)) / 2,
        'tanh' => (math.exp(a) - math.exp(-a)) / (math.exp(a) + math.exp(-a)),
        'sqrt' => a < 0 ? double.nan : math.sqrt(a),
        'abs' => a.abs(),
        'ln' => a <= 0 ? double.nan : math.log(a),
        'log' => a <= 0
            ? double.nan
            : (b != null ? (b <= 0 || b == 1 ? double.nan : math.log(a) / math.log(b)) : math.log(a)),
        'log10' || 'lg' => a <= 0 ? double.nan : math.log(a) / math.ln10,
        'exp' => math.exp(a),
        'round' => b != null
            ? ((a * math.pow(10, b.clamp(0, 6))).roundToDouble() / math.pow(10, b.clamp(0, 6)))
            : a.roundToDouble(),
        'floor' => a.floorToDouble(),
        'ceil' => a.ceilToDouble(),
        'sign' => a > 0 ? 1.0 : (a < 0 ? -1.0 : 0.0),
        'min' => nums.whereType<double>().reduce(math.min),
        'max' => nums.whereType<double>().reduce(math.max),
        'pow' => b == null ? double.nan : math.pow(a, b).toDouble(),
        'clamp' => (b != null && c != null && c >= b) ? a.clamp(b, c).toDouble() : a,
        _ => double.nan,
      };
      return out.isFinite && out.abs() <= 1e12 ? out : null;
  }
}

bool _valuesEqual(Object? a, Object? b) {
  final na = _toNum(a);
  final nb = _toNum(b);
  if (na != null && nb != null) return (na - nb).abs() < 1e-9;
  return a == b;
}

abstract final class IuiExprCompiler {
  static final Map<String, IuiCompiledExpr> _cache = {};

  static IuiCompiledExpr compile(String raw) {
    final normalized = raw
        .replaceAll('×', '*')
        .replaceAll('÷', '/')
        .replaceAll('−', '-')
        .replaceAll('²', '^2')
        .replaceAll('³', '^3')
        .replaceAll('π', 'pi')
        .replaceAll('**', '^')
        .trim();
    final cached = _cache.remove(normalized);
    if (cached != null) {
      _cache[normalized] = cached;
      return cached;
    }
    IuiCompiledExpr compiled;
    if (normalized.isEmpty) {
      compiled = IuiCompiledExpr._(
          source: raw, ast: null, dependencies: const {}, error: 'Empty expression');
    } else if (normalized.length > kIuiMaxExprLength) {
      compiled = IuiCompiledExpr._(
          source: raw,
          ast: null,
          dependencies: const {},
          error: 'Expression exceeds $kIuiMaxExprLength chars');
    } else {
      try {
        final parser = _ExprParser(normalized);
        final ast = parser.parse();
        final deps = <String>{};
        ast.collectDeps(deps);
        deps.removeAll(const {'pi', 'tau', 'e'});
        compiled = IuiCompiledExpr._(
            source: raw, ast: ast, dependencies: Set.unmodifiable(deps));
      } on FormatException catch (e) {
        compiled = IuiCompiledExpr._(
            source: raw,
            ast: null,
            dependencies: const {},
            error: e.message.isEmpty ? 'Invalid expression' : e.message);
      }
    }
    _cache[normalized] = compiled;
    if (_cache.length > 256) _cache.remove(_cache.keys.first);
    return compiled;
  }
}

class _ExprParser {
  _ExprParser(this.s);
  final String s;
  int pos = 0;
  int depth = 0;
  int nodes = 0;

  IuiExprNode _count(IuiExprNode n) {
    if (++nodes > kIuiMaxAstNodes) {
      throw const FormatException('Expression too complex');
    }
    return n;
  }

  IuiExprNode parse() {
    final result = _ternary();
    _ws();
    if (pos != s.length) {
      throw FormatException('Unexpected token at $pos');
    }
    return result;
  }

  void _ws() {
    while (pos < s.length && s.codeUnitAt(pos) <= 32) {
      pos++;
    }
  }

  bool _eat(String tok) {
    _ws();
    if (s.startsWith(tok, pos)) {
      pos += tok.length;
      return true;
    }
    return false;
  }

  bool _eatSingle(String ch) {
    _ws();
    if (pos < s.length && s[pos] == ch) {
      if (ch == '&' || ch == '|' || ch == '=') {
        if (pos + 1 < s.length && s[pos + 1] == ch) return false;
      }
      pos++;
      return true;
    }
    return false;
  }

  IuiExprNode _enter(IuiExprNode Function() fn) {
    if (++depth > kIuiMaxAstDepth) {
      throw const FormatException('Expression nesting exceeds limit');
    }
    try {
      return fn();
    } finally {
      depth--;
    }
  }

  IuiExprNode _ternary() => _enter(() {
        final cond = _or();
        if (_eatSingle('?')) {
          final thenExpr = _ternary();
          if (!_eatSingle(':')) {
            throw const FormatException('Expected ":" in conditional expression');
          }
          final elseExpr = _ternary();
          return _count(_Ternary(cond, thenExpr, elseExpr));
        }
        return cond;
      });

  IuiExprNode _or() {
    var left = _and();
    while (_eat('||')) {
      left = _count(_BinaryOp('||', left, _and()));
    }
    return left;
  }

  IuiExprNode _and() {
    var left = _eq();
    while (_eat('&&')) {
      left = _count(_BinaryOp('&&', left, _eq()));
    }
    return left;
  }

  IuiExprNode _eq() {
    var left = _cmp();
    while (true) {
      if (_eat('==')) {
        left = _count(_BinaryOp('==', left, _cmp()));
      } else if (_eat('!=')) {
        left = _count(_BinaryOp('!=', left, _cmp()));
      } else {
        break;
      }
    }
    return left;
  }

  IuiExprNode _cmp() {
    var left = _add();
    while (true) {
      if (_eat('<=')) {
        left = _count(_BinaryOp('<=', left, _add()));
      } else if (_eat('>=')) {
        left = _count(_BinaryOp('>=', left, _add()));
      } else if (_eatSingle('<')) {
        left = _count(_BinaryOp('<', left, _add()));
      } else if (_eatSingle('>')) {
        left = _count(_BinaryOp('>', left, _add()));
      } else {
        break;
      }
    }
    return left;
  }

  IuiExprNode _add() {
    var left = _mul();
    while (true) {
      if (_eatSingle('+')) {
        left = _count(_BinaryOp('+', left, _mul()));
      } else if (_eatSingle('-')) {
        left = _count(_BinaryOp('-', left, _mul()));
      } else {
        break;
      }
    }
    return left;
  }

  IuiExprNode _mul() {
    var left = _unary();
    while (true) {
      if (_eatSingle('*')) {
        left = _count(_BinaryOp('*', left, _unary()));
      } else if (_eatSingle('/')) {
        left = _count(_BinaryOp('/', left, _unary()));
      } else if (_eatSingle('%')) {
        left = _count(_BinaryOp('%', left, _unary()));
      } else {
        _ws();
        if (pos < s.length) {
          final c = s.codeUnitAt(pos);
          final isImplicit = c == 40 || // (
              (c >= 65 && c <= 90) ||
              (c >= 97 && c <= 122) ||
              c == 95;
          if (isImplicit &&
              !s.startsWith('and', pos) &&
              !s.startsWith('or', pos)) {
            left = _count(_BinaryOp('*', left, _unary()));
            continue;
          }
        }
        break;
      }
    }
    return left;
  }

  IuiExprNode _unary() => _enter(() {
        if (_eat('!')) return _count(_UnaryOp('!', _unary()));
        if (_eatSingle('-')) return _count(_UnaryOp('-', _unary()));
        if (_eatSingle('+')) return _count(_UnaryOp('+', _unary()));
        return _pow();
      });

  IuiExprNode _pow() {
    final base = _primary();
    if (_eatSingle('^')) {
      return _count(_BinaryOp('^', base, _unary()));
    }
    return base;
  }

  IuiExprNode _primary() {
    _ws();
    if (pos >= s.length) throw const FormatException('Unexpected end');
    if (_eatSingle('(')) {
      final inner = _ternary();
      if (!_eatSingle(')')) throw const FormatException('Missing ")"');
      return inner;
    }
    final ch = s[pos];
    if (ch == '"' || ch == "'") {
      pos++;
      final buf = StringBuffer();
      while (pos < s.length && s[pos] != ch) {
        if (s[pos] == '\\' && pos + 1 < s.length) pos++;
        buf.write(s[pos++]);
      }
      if (pos >= s.length) throw const FormatException('Unterminated string');
      pos++;
      return _count(_StrLit(buf.toString()));
    }
    final numMatch =
        RegExp(r'^(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?').firstMatch(s.substring(pos));
    if (numMatch != null) {
      pos += numMatch.group(0)!.length;
      return _count(_NumLit(double.parse(numMatch.group(0)!)));
    }
    final idMatch =
        RegExp(r'^\$?[A-Za-z_][A-Za-z0-9_]*').firstMatch(s.substring(pos));
    if (idMatch != null) {
      final ident = idMatch.group(0)!;
      final lower = ident.toLowerCase();
      pos += ident.length;
      if (lower == 'true') return _count(const _BoolLit(true));
      if (lower == 'false') return _count(const _BoolLit(false));
      _ws();
      if (_safeFunctions.contains(lower) && pos < s.length && s[pos] == '(') {
        pos++;
        final args = <IuiExprNode>[];
        _ws();
        if (pos < s.length && s[pos] != ')') {
          args.add(_ternary());
          while (_eatSingle(',')) {
            if (args.length >= 16) {
              throw const FormatException('Too many arguments');
            }
            args.add(_ternary());
          }
        }
        if (!_eatSingle(')')) throw const FormatException('Missing ")"');
        return _count(_Call(lower, args));
      }
      return _count(_VarRef(ident));
    }
    throw FormatException('Unexpected character "$ch" at $pos');
  }
}

/// Typed Intermediate Representation produced by [IuiCompiler].
class IuiDerivedVarIR {
  const IuiDerivedVarIR({
    required this.id,
    required this.expr,
    this.unit = '',
  });
  final String id;
  final IuiCompiledExpr expr;
  final String unit;
}

class IuiBlockIR {
  const IuiBlockIR({
    required this.key,
    required this.slot,
    required this.kind,
    required this.spec,
    this.id,
    this.whenExpr,
    this.fallback,
    this.dependencies = const {},
    this.diagnostics = const [],
  });

  final String key;
  final int slot;
  final String kind;
  final Map<String, Object?> spec;
  final String? id;
  final IuiCompiledExpr? whenExpr;
  final String? fallback;
  final Set<String> dependencies;
  final List<IuiDiagnostic> diagnostics;
}

class IuiDocumentIR {
  const IuiDocumentIR({
    required this.protocolVersion,
    required this.kind,
    required this.provenance,
    required this.spec,
    required this.initialVars,
    required this.derivedOrder,
    required this.blocks,
    required this.diagnostics,
    this.downgraded = false,
  });

  final int protocolVersion;
  final String kind;
  final IuiProvenance provenance;
  final Map<String, Object?> spec;
  final Map<String, Object?> initialVars;
  final List<IuiDerivedVarIR> derivedOrder;
  final List<IuiBlockIR> blocks;
  final List<IuiDiagnostic> diagnostics;
  final bool downgraded;

  bool get hasErrors =>
      diagnostics.any((d) => d.severity == IuiDiagnosticSeverity.error);
}

/// Full Intelligence UI 2.0 response compiler:
/// - Version detection & legacy v1 compatibility.
/// - Schema validation via [IuiRegistry].
/// - Derived variable dependency analysis + topological sort + cycle detection.
/// - Safe loop unrolling (`each` up to `kIuiMaxLoopItems`).
/// - Capability negotiation & automatic fallback recovery.
/// - Incremental prefix segment caching for smooth streaming.
abstract final class IuiCompiler {
  static final RegExp _validId = RegExp(r'^[a-z][a-z0-9_]{0,23}$');
  static final RegExp _interpToken = RegExp(r'\{\{([^{}]{1,160})\}\}');

  static IuiDocumentIR compile(
    Map<String, Object?> rawSpec, {
    IuiClientCapabilities capabilities = const IuiClientCapabilities(),
  }) {
    final normalized = normalizeIuiSpec(rawSpec);
    final diagnostics = <IuiDiagnostic>[];
    final versionRaw = normalized['schemaVersion'] ?? normalized['version'] ?? 1;
    final version = versionRaw is num
        ? versionRaw.round().clamp(1, kIuiMaxProtocolVersion)
        : 1;
    final rawKind = iuiString(normalized['kind']).toLowerCase();
    var kind = IuiRegistry.resolveKind(rawKind);
    final provenance = IuiProvenance.parse(
      normalized['provenance'] ?? normalized['mode'] ?? normalized['status'],
    );
    var downgraded = false;

    final desc = IuiRegistry.lookup(kind);
    if (desc != null) {
      for (final cap in desc.capabilities) {
        if (!capabilities.has(cap)) {
          diagnostics.add(IuiDiagnostic(
            severity: IuiDiagnosticSeverity.warning,
            code: 'capability_downgrade',
            path: 'kind',
            message: 'Client lacks "$cap" for "$kind"; falling back cleanly.',
          ));
          downgraded = true;
          if (desc.fallbackKind != null) {
            kind = desc.fallbackKind!;
            normalized['kind'] = kind;
          }
        }
      }
    } else if (kind.isNotEmpty && normalized['type'] == null) {
      diagnostics.add(IuiDiagnostic(
        severity: IuiDiagnosticSeverity.warning,
        code: 'unknown_kind',
        path: 'kind',
        message: 'Unrecognized kind "$kind".',
      ));
    }

    // Initial variable declarations (v2 `vars` + block defaults).
    final initialVars = <String, Object?>{};
    final rawVars = normalized['vars'];
    if (rawVars is Map) {
      for (final entry in rawVars.entries) {
        final id = '${entry.key}'.trim();
        if (!_validId.hasMatch(id)) {
          diagnostics.add(IuiDiagnostic(
            severity: IuiDiagnosticSeverity.warning,
            code: 'invalid_var_id',
            path: 'vars.$id',
            message: 'Skipped invalid variable name "$id".',
          ));
          continue;
        }
        initialVars[id] = _sanitizeVarValue(entry.value);
      }
    }

    // Derived variables with cycle detection & topological ordering.
    final derivedMap = <String, IuiDerivedVarIR>{};
    final rawDerived = normalized['derived'];
    if (rawDerived is Map) {
      for (final entry in rawDerived.entries) {
        final id = '${entry.key}'.trim();
        final exprStr = entry.value is Map
            ? '${(entry.value as Map)['expr'] ?? ''}'
            : '${entry.value ?? ''}';
        final unitStr = entry.value is Map
            ? '${(entry.value as Map)['unit'] ?? ''}'
            : '';
        if (!_validId.hasMatch(id)) continue;
        final compiled = IuiExprCompiler.compile(exprStr);
        if (!compiled.isValid) {
          diagnostics.add(IuiDiagnostic(
            severity: IuiDiagnosticSeverity.error,
            code: 'invalid_expr',
            path: 'derived.$id',
            message: compiled.error ?? 'Invalid derived expression.',
          ));
          continue;
        }
        derivedMap[id] = IuiDerivedVarIR(id: id, expr: compiled, unit: unitStr);
      }
    }
    final derivedOrder = _topoSort(derivedMap, diagnostics);

    // Compile flow blocks when `kind == 'answer'`.
    final compiledBlocks = <IuiBlockIR>[];
    if (kind == 'answer' && normalized['blocks'] is List) {
      final rawBlocks = normalized['blocks'] as List;
      final seenIds = <String>{};
      final limit = math.min(rawBlocks.length, capabilities.maxBlocks);
      if (rawBlocks.length > capabilities.maxBlocks) {
        diagnostics.add(IuiDiagnostic(
          severity: IuiDiagnosticSeverity.warning,
          code: 'block_limit',
          path: 'blocks',
          message: 'Truncated blocks to ${capabilities.maxBlocks}.',
        ));
      }
      for (var i = 0; i < limit; i++) {
        final item = rawBlocks[i];
        if (item is! Map) {
          diagnostics.add(IuiDiagnostic(
            severity: IuiDiagnosticSeverity.error,
            code: 'invalid_block',
            path: 'blocks[$i]',
            message: 'Block must be a JSON object.',
          ));
          continue;
        }
        final b = Map<String, Object?>.from(item);
        final bKind = IuiRegistry.resolveKind(iuiString(b['kind']));
        if (bKind == 'each') {
          _unrollLoop(b, i, compiledBlocks, seenIds, initialVars, diagnostics,
              capabilities);
          continue;
        }
        compiledBlocks.add(_compileBlock(
          b,
          slot: compiledBlocks.length,
          seenIds: seenIds,
          initialVars: initialVars,
          diagnostics: diagnostics,
          capabilities: capabilities,
        ));
      }
    }

    return IuiDocumentIR(
      protocolVersion: version,
      kind: kind,
      provenance: provenance,
      spec: normalized,
      initialVars: initialVars,
      derivedOrder: derivedOrder,
      blocks: compiledBlocks,
      diagnostics: diagnostics,
      downgraded: downgraded,
    );
  }

  static void _unrollLoop(
    Map<String, Object?> loopBlock,
    int rawIndex,
    List<IuiBlockIR> out,
    Set<String> seenIds,
    Map<String, Object?> initialVars,
    List<IuiDiagnostic> diagnostics,
    IuiClientCapabilities capabilities,
  ) {
    final items = loopBlock['items'];
    final template = loopBlock['template'];
    if (items is! List || template is! Map) {
      diagnostics.add(IuiDiagnostic(
        severity: IuiDiagnosticSeverity.error,
        code: 'invalid_loop',
        path: 'blocks[$rawIndex]',
        message: '"each" requires an "items" array and a "template" object.',
      ));
      return;
    }
    final count = math.min(items.length, kIuiMaxLoopItems);
    for (var idx = 0; idx < count && out.length < capabilities.maxBlocks; idx++) {
      final substituted = _substituteLoopValue(
        template,
        item: items[idx],
        index: idx,
        depth: 0,
      );
      if (substituted is Map) {
        final b = Map<String, Object?>.from(substituted);
        out.add(_compileBlock(
          b,
          slot: out.length,
          seenIds: seenIds,
          initialVars: initialVars,
          diagnostics: diagnostics,
          capabilities: capabilities,
        ));
      }
    }
  }

  static Object? _substituteLoopValue(
    Object? raw, {
    required Object? item,
    required int index,
    required int depth,
  }) {
    if (depth > kIuiMaxNestingDepth) return raw;
    if (raw is String) {
      return raw
          .replaceAll(r'$index', '$index')
          .replaceAll(r'$num', '${index + 1}')
          .replaceAllMapped(RegExp(r'\$item\.([A-Za-z0-9_]+)'), (m) {
        if (item is Map) return '${item[m.group(1)] ?? ''}';
        return '';
      }).replaceAll(r'$item', item is String || item is num ? '$item' : '');
    }
    if (raw is List) {
      return [
        for (final el in raw)
          _substituteLoopValue(el, item: item, index: index, depth: depth + 1),
      ];
    }
    if (raw is Map) {
      return {
        for (final entry in raw.entries)
          '${entry.key}': _substituteLoopValue(entry.value,
              item: item, index: index, depth: depth + 1),
      };
    }
    return raw;
  }

  static IuiBlockIR _compileBlock(
    Map<String, Object?> b, {
    required int slot,
    required Set<String> seenIds,
    required Map<String, Object?> initialVars,
    required List<IuiDiagnostic> diagnostics,
    required IuiClientCapabilities capabilities,
  }) {
    final blockDiags = <IuiDiagnostic>[];
    final bKind = IuiRegistry.resolveKind(iuiString(b['kind']));
    final id = iuiString(b['id']);
    String? validBlockId;
    if (id.isNotEmpty) {
      if (!_validId.hasMatch(id) || !seenIds.add(id)) {
        blockDiags.add(IuiDiagnostic(
          severity: IuiDiagnosticSeverity.error,
          code: 'duplicate_or_invalid_id',
          path: 'blocks[$slot].id',
          message: 'Invalid or duplicate block id "$id".',
        ));
      } else {
        validBlockId = id;
      }
    }

    // Collect dependencies from `when`, `expr`, and `{{...}}` tokens.
    final deps = <String>{};
    IuiCompiledExpr? whenExpr;
    if (b['when'] != null) {
      whenExpr = IuiExprCompiler.compile('${b['when']}');
      if (!whenExpr.isValid) {
        blockDiags.add(IuiDiagnostic(
          severity: IuiDiagnosticSeverity.error,
          code: 'invalid_when',
          path: 'blocks[$slot].when',
          message: whenExpr.error ?? 'Invalid condition.',
        ));
      } else {
        deps.addAll(whenExpr.dependencies);
      }
    }
    for (final key in ['expr', 'max']) {
      final v = b[key];
      if (v is String && v.trim().isNotEmpty) {
        final compiled = IuiExprCompiler.compile(v);
        if (compiled.isValid) deps.addAll(compiled.dependencies);
      }
    }
    for (final key in ['text', 'label']) {
      final v = b[key];
      if (v is String && v.contains('{{')) {
        for (final m in _interpToken.allMatches(v)) {
          var expr = m.group(1)!.trim();
          if (expr.startsWith('label:')) {
            deps.add(expr.substring(6).trim());
            continue;
          }
          if (expr.startsWith('time:')) expr = expr.substring(5).trim();
          if (expr.startsWith('money:')) expr = expr.substring(6).trim();
          final compiled = IuiExprCompiler.compile(expr);
          if (compiled.isValid) deps.addAll(compiled.dependencies);
        }
      }
    }

    // Seed initial var values for interactive controls.
    if (validBlockId != null) {
      if (bKind == 'range' || bKind == 'inline-var') {
        final lo = iuiAsFiniteDouble(b['min']) ?? 0;
        final hi = iuiAsFiniteDouble(b['max']) ?? 100;
        final val = (iuiAsFiniteDouble(b['value']) ?? lo).clamp(lo, hi).toDouble();
        initialVars.putIfAbsent(validBlockId, () => val);
      } else if (bKind == 'check') {
        initialVars.putIfAbsent(
            validBlockId, () => (b['value'] == true || b['checked'] == true) ? 1.0 : 0.0);
      } else if (bKind == 'choice' && b['options'] is List) {
        final opts = b['options'] as List;
        if (opts.isNotEmpty && opts.first is Map) {
          final v = iuiAsFiniteDouble((opts.first as Map)['value']);
          if (v != null) initialVars.putIfAbsent(validBlockId, () => v);
        }
      }
    }

    // Negotiate unsupported nested block kinds to fallback text.
    final fallback = iuiString(b['fallback']);
    if (!kIuiFlowBlockKinds.contains(bKind)) {
      blockDiags.add(IuiDiagnostic(
        severity: IuiDiagnosticSeverity.warning,
        code: 'unsupported_block',
        path: 'blocks[$slot].kind',
        message: 'Unsupported block kind "$bKind".',
      ));
    }
    diagnostics.addAll(blockDiags);

    return IuiBlockIR(
      key: validBlockId != null ? 'id.$validBlockId' : 'slot.$slot',
      slot: slot,
      kind: bKind,
      spec: b,
      id: validBlockId,
      whenExpr: whenExpr,
      fallback: fallback.isEmpty ? null : fallback,
      dependencies: Set.unmodifiable(deps),
      diagnostics: blockDiags,
    );
  }

  static List<IuiDerivedVarIR> _topoSort(
    Map<String, IuiDerivedVarIR> derived,
    List<IuiDiagnostic> diagnostics,
  ) {
    final result = <IuiDerivedVarIR>[];
    final state = <String, int>{}; // 0=unvisited, 1=visiting, 2=done

    void visit(String id) {
      final s = state[id] ?? 0;
      if (s == 2) return;
      if (s == 1) {
        diagnostics.add(IuiDiagnostic(
          severity: IuiDiagnosticSeverity.error,
          code: 'cyclic_derived',
          path: 'derived.$id',
          message: 'Cyclic dependency detected involving "$id".',
        ));
        return;
      }
      state[id] = 1;
      final item = derived[id]!;
      for (final dep in item.expr.dependencies) {
        if (derived.containsKey(dep)) visit(dep);
      }
      state[id] = 2;
      result.add(item);
    }

    for (final id in derived.keys) {
      visit(id);
    }
    return result;
  }

  static Object? _sanitizeVarValue(Object? raw, [int depth = 0]) {
    if (depth > 8) return null;
    if (raw == null || raw is bool) return raw;
    if (raw is num) return raw.isFinite && raw.abs() <= 1e12 ? raw.toDouble() : null;
    if (raw is String) return raw.length <= 2048 ? raw : raw.substring(0, 2048);
    if (raw is List) {
      return [
        for (final el in raw.take(128)) _sanitizeVarValue(el, depth + 1),
      ];
    }
    if (raw is Map) {
      return {
        for (final entry in raw.entries.take(64))
          '${entry.key}': _sanitizeVarValue(entry.value, depth + 1),
      };
    }
    return null;
  }

  /// Validates whether a decoded payload is safe to render on the paired phone
  /// or inside chat without exhausting memory/CPU.
  static bool isWithinStructuralBudget(
    Object? root, {
    int maxNodes = 2048,
    int maxDepth = 24,
  }) {
    var remaining = maxNodes;
    bool check(Object? node, int depth) {
      if (depth > maxDepth || --remaining < 0) return false;
      if (node is num) return node.isFinite && node.abs() <= 1e100;
      if (node is List) {
        if (node.length > 512) return false;
        for (final el in node) {
          if (!check(el, depth + 1)) return false;
        }
      } else if (node is Map) {
        if (node.length > 256) return false;
        for (final v in node.values) {
          if (!check(v, depth + 1)) return false;
        }
      }
      return true;
    }

    return check(root, 0);
  }
}

/// Incremental streaming parser cache avoiding re-parsing completed segments
/// on every token delta while keeping already rendered widgets mounted cleanly.
class IuiIncrementalMessageCache {
  String _lastText = '';
  bool _lastStreaming = false;
  List<IuiMessageSegment> _segments = const [];

  List<IuiMessageSegment> parse(
    String text, {
    required bool isStreaming,
    String defaultHtmlTitle = 'Interactive page',
  }) {
    if (text == _lastText && isStreaming == _lastStreaming) {
      return _segments;
    }
    final next = parseIuiMessageBlocks(
      text,
      isStreaming: isStreaming,
      defaultHtmlTitle: defaultHtmlTitle,
    );
    _lastText = text;
    _lastStreaming = isStreaming;
    _segments = next;
    return next;
  }

  void clear() {
    _lastText = '';
    _lastStreaming = false;
    _segments = const [];
  }
}

/// Helper to safely parse compact JSON strings emitted by models with detailed
/// error localization instead of swallowing exceptions blindly.
({Map<String, Object?>? spec, IuiDiagnostic? error}) tryParseIuiJsonWithDiagnostic(
    String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return (
      spec: null,
      error: const IuiDiagnostic(
        severity: IuiDiagnosticSeverity.error,
        code: 'empty_payload',
        path: r'$',
        message: 'Empty payload',
      ),
    );
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map) {
      return (spec: Map<String, Object?>.from(decoded), error: null);
    }
  } on FormatException catch (e) {
    final recovered = tryRecoverIuiSpec(trimmed);
    if (recovered != null) return (spec: recovered, error: null);
    return (
      spec: null,
      error: IuiDiagnostic(
        severity: IuiDiagnosticSeverity.error,
        code: 'json_syntax',
        path: '\$@${e.offset ?? 0}',
        message: e.message,
      ),
    );
  }
  final recovered = tryRecoverIuiSpec(trimmed);
  if (recovered != null) return (spec: recovered, error: null);
  return (
    spec: null,
    error: const IuiDiagnostic(
      severity: IuiDiagnosticSeverity.error,
      code: 'non_object_root',
      path: r'$',
      message: 'Root JSON value must be an object.',
    ),
  );
}
