import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'iui_compiler.dart';
import '../../core/moze_diagnostics_log.dart';

/// Strict multi-tenant isolation scope covering user, device, workspace,
/// session, message, and card ordinal so interactive state never bleeds across
/// conversations, devices, or previews.
class IuiScopeKey {
  const IuiScopeKey({
    required this.messageId,
    this.cardIndex = 0,
    this.userId = 'local',
    this.deviceId = 'local',
    this.workspaceId = 'default',
    this.sessionId = 'default',
  });

  final String userId;
  final String deviceId;
  final String workspaceId;
  final String sessionId;
  final String messageId;
  final int cardIndex;

  String get composite =>
      '$userId|$deviceId|$workspaceId|$sessionId|$messageId|$cardIndex';

  String get wireHash {
    final units = utf8.encode(composite);
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (var i = 0; i < units.length; i++) {
      h1 ^= units[i];
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= units[units.length - 1 - i];
      h2 = (h2 * 0x85ebca6b) & 0xFFFFFFFF;
    }
    return 'iui2-${h1.toRadixString(36)}${h2.toRadixString(36)}';
  }

  @override
  bool operator ==(Object other) =>
      other is IuiScopeKey && other.composite == composite;

  @override
  int get hashCode => composite.hashCode;
}

/// Abstract persistence adapter so tests, previews, paired-phone sessions, and
/// live app `WidgetStore` share the exact same runtime semantics.
abstract interface class IuiStateStorage {
  Future<Map<String, Object?>?> load(String key);
  Future<void> save(String key, Map<String, Object?> state);
}

class IuiMemoryStateStorage implements IuiStateStorage {
  final Map<String, Map<String, Object?>> _store = {};

  @override
  Future<Map<String, Object?>?> load(String key) async {
    final raw = _store[key];
    return raw == null ? null : Map<String, Object?>.from(raw);
  }

  @override
  Future<void> save(String key, Map<String, Object?> state) async {
    _store[key] = Map<String, Object?>.from(state);
  }
}

/// Reactive Intelligence UI 2.0 Runtime.
///
/// Key guarantees:
/// - Typed variables (`num`, `String`, `bool`, `List`, `Map`).
/// - Derived variables evaluated in topological order with selective fan-out.
/// - Per-variable `ValueNotifier` subscriptions so moving one slider never
///   rebuilds unrelated blocks in a long message.
/// - Undo / Redo / Reset stack (bounded at 50 committed snapshots).
/// - Dirty-key protection so late async disk hydration never overwrites live
///   user edits made during streaming.
/// - Idempotency tracker for confirmed mutating actions (prevents double-send).
class IuiRuntime extends ChangeNotifier {
  IuiRuntime({
    required this.scope,
    this.storage,
    this.readOnly = false,
  });

  final IuiScopeKey scope;
  final IuiStateStorage? storage;
  final bool readOnly;

  static const int _maxHistory = 50;

  final Map<String, Object?> _defaults = {};
  final Map<String, Object?> _vars = {};
  final Map<String, String> _labels = {};
  final Map<String, Object?> _derived = {};
  final Set<String> _dirtyKeys = {};
  final Set<String> _executedIdempotencyTokens = {};
  final Map<String, ValueNotifier<int>> _varVersions = {};
  final List<Map<String, Object?>> _undoStack = [];
  final List<Map<String, Object?>> _redoStack = [];

  List<IuiDerivedVarIR> _derivedPlan = const [];
  final Map<String, Set<String>> _dependents = {};
  int _generation = 0;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;
  bool get isDirty => _dirtyKeys.isNotEmpty;

  Map<String, Object?> get snapshot => Map.unmodifiable({..._vars, ..._derived});
  Map<String, Object?> get rawVars => Map.unmodifiable(_vars);
  Map<String, String> get labels => Map.unmodifiable(_labels);

  /// Binds compiled initial defaults & derived variables without clobbering
  /// live user edits (critical for streaming updates!).
  void bindDocument(IuiDocumentIR doc) {
    _derivedPlan = doc.derivedOrder;
    _dependents.clear();
    for (final entry in doc.initialVars.entries) {
      _defaults[entry.key] = entry.value;
      if (!_dirtyKeys.contains(entry.key) && !_vars.containsKey(entry.key)) {
        _vars[entry.key] = entry.value;
      }
    }
    for (final d in _derivedPlan) {
      for (final dep in d.expr.dependencies) {
        _dependents.putIfAbsent(dep, () => <String>{}).add(d.id);
      }
    }
    _recomputeAllDerived();
  }

  /// Fine-grained listenable bumped only when [id] (or its upstream derived dep) changes.
  ValueListenable<int> listenTo(String id) =>
      _varVersions.putIfAbsent(id, () => ValueNotifier<int>(0));

  Object? get(String id) => _derived.containsKey(id) ? _derived[id] : _vars[id];

  double? getNumber(String id, [double? fallback]) {
    final v = get(id);
    if (v is num && v.isFinite) return v.toDouble();
    if (v is bool) return v ? 1.0 : 0.0;
    return fallback;
  }

  String getString(String id, [String fallback = '']) {
    final v = get(id);
    return v == null ? fallback : '$v';
  }

  bool getBool(String id, [bool fallback = false]) {
    final v = get(id);
    if (v is bool) return v;
    if (v is num) return v != 0;
    return fallback;
  }

  String? labelOf(String id) => _labels[id];

  void setLabel(String id, String label) {
    _labels[id] = label;
  }

  /// Updates one variable; [commit] pushes undo state & persists asynchronously.
  void set(String id, Object? value, {bool commit = true, String? label}) {
    if (readOnly) return;
    if (commit) {
      _pushUndoSnapshot();
      _redoStack.clear();
    }
    final changed = _vars[id] != value || (label != null && _labels[id] != label);
    _dirtyKeys.add(id);
    _vars[id] = value;
    if (label != null) _labels[id] = label;
    if (!changed) {
      if (commit) unawaited(persist());
      return;
    }
    final touched = _recomputeDependentsOf({id});
    for (final k in {id, ...touched}) {
      _bump(k);
    }
    notifyListeners();
    if (commit) unawaited(persist());
  }

  void toggle(String id) {
    final current = getBool(id);
    set(id, !current, commit: true);
  }

  void increment(String id, [double delta = 1.0, double? min, double? max]) {
    var next = (getNumber(id, 0) ?? 0) + delta;
    if (min != null && next < min) next = min;
    if (max != null && next > max) next = max;
    set(id, next, commit: true);
  }

  void undo() {
    if (readOnly || _undoStack.isEmpty) return;
    _redoStack.add(Map<String, Object?>.from(_vars));
    final prev = _undoStack.removeLast();
    _applySnapshot(prev);
    unawaited(persist());
  }

  void redo() {
    if (readOnly || _redoStack.isEmpty) return;
    _undoStack.add(Map<String, Object?>.from(_vars));
    final next = _redoStack.removeLast();
    _applySnapshot(next);
    unawaited(persist());
  }

  void resetAll() {
    if (readOnly) return;
    _pushUndoSnapshot();
    _redoStack.clear();
    _vars
      ..clear()
      ..addAll(_defaults);
    _dirtyKeys.clear();
    _recomputeAllDerived();
    for (final notifier in _varVersions.values) {
      notifier.value++;
    }
    notifyListeners();
    unawaited(persist());
  }

  /// Idempotency gate ensuring a mutating action (send, delete, apply, pay)
  /// cannot execute twice after a dropped receipt or double-tap.
  bool claimActionToken(String token) {
    final clean = token.trim();
    if (clean.isEmpty) return false;
    return _executedIdempotencyTokens.add(clean);
  }

  bool wasActionExecuted(String token) =>
      _executedIdempotencyTokens.contains(token.trim());

  Future<void> hydrate() async {
    final store = storage;
    if (store == null) return;
    final gen = ++_generation;
    try {
      final loaded = await store.load(scope.wireHash);
      if (gen != _generation || loaded == null || loaded.isEmpty) return;
      var applied = false;
      for (final entry in loaded.entries) {
        if (_dirtyKeys.contains(entry.key)) continue;
        if (entry.value is num ||
            entry.value is bool ||
            entry.value is String ||
            entry.value is List ||
            entry.value is Map) {
          _vars[entry.key] = entry.value;
          _bump(entry.key);
          applied = true;
        }
      }
      if (applied) {
        _recomputeAllDerived();
        notifyListeners();
      }
    } catch (e, st) {
          mozeLog.warn('iui_runtime', 'caught exception in iui_runtime.notifyListeners', e, st);
        }
  }

  Future<void> persist() async {
    final store = storage;
    if (store == null || readOnly) return;
    try {
      await store.save(scope.wireHash, Map<String, Object?>.from(_vars));
    } catch (e, st) {
          mozeLog.warn('iui_runtime', 'caught exception in iui_runtime.from', e, st);
        }
  }

  void _pushUndoSnapshot() {
    _undoStack.add(Map<String, Object?>.from(_vars));
    if (_undoStack.length > _maxHistory) _undoStack.removeAt(0);
  }

  void _applySnapshot(Map<String, Object?> snap) {
    _vars
      ..clear()
      ..addAll(snap);
    _recomputeAllDerived();
    for (final n in _varVersions.values) {
      n.value++;
    }
    notifyListeners();
  }

  void _recomputeAllDerived() {
    _derived.clear();
    final scope = <String, Object?>{..._vars};
    for (final d in _derivedPlan) {
      final v = d.expr.eval(scope);
      if (v != null) {
        _derived[d.id] = v;
        scope[d.id] = v;
      }
    }
  }

  Set<String> _recomputeDependentsOf(Set<String> seeds) {
    final affected = <String>{};
    final queue = List<String>.from(seeds);
    while (queue.isNotEmpty) {
      final cur = queue.removeLast();
      final next = _dependents[cur];
      if (next == null) continue;
      for (final target in next) {
        if (affected.add(target)) queue.add(target);
      }
    }
    if (affected.isEmpty) return affected;
    final scope = <String, Object?>{..._vars, ..._derived};
    for (final d in _derivedPlan) {
      if (!affected.contains(d.id)) continue;
      final v = d.expr.eval(scope);
      if (v != null) {
        _derived[d.id] = v;
        scope[d.id] = v;
      } else {
        _derived.remove(d.id);
        scope.remove(d.id);
      }
    }
    return affected;
  }

  void _bump(String id) {
    final n = _varVersions[id];
    if (n != null) n.value++;
  }

  @override
  void dispose() {
    _generation++;
    for (final n in _varVersions.values) {
      n.dispose();
    }
    _varVersions.clear();
    super.dispose();
  }
}
