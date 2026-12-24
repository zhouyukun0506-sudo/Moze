/// Short-lived, privacy-preserving timing for one foreground "open" flow.
///
/// The record contains only a random display id, enum names and epoch-relative
/// timings. Message text, conversation ids, addresses, device names, tokens
/// and raw intent extras have no field here and must never be added.
library;

import 'dart:math' as math;

import 'open_failure_diagnostics.dart' show MozeOpenSource;

enum MozeOpenProcessPhase {
  intent,
  route,
  workspace,
  serviceReady,
  assistantVisible,
  snapshot,
  anchor,
  interactive,
}

class MozeOpenProcessTrace {
  MozeOpenProcessTrace({
    DateTime Function()? clock,
    String Function()? idFactory,
  })  : _clock = clock ?? DateTime.now,
        _idFactory = idFactory ?? _randomId;

  static final MozeOpenProcessTrace instance = MozeOpenProcessTrace();

  final DateTime Function() _clock;
  final String Function() _idFactory;
  String? _id;
  MozeOpenSource? _source;
  int? _startedAtMs;
  final Map<MozeOpenProcessPhase, int> _phaseAtMs = {};
  bool _finished = false;
  int _manualRetryCount = 0;

  static String _randomId() {
    final rng = math.Random.secure();
    return List<String>.generate(
        4, (_) => rng.nextInt(0x10000).toRadixString(16).padLeft(4, '0')).join();
  }

  bool get active => _id != null && !_finished;
  int get manualRetryCount => _manualRetryCount;

  void recordManualRetry() {
    _manualRetryCount++;
  }

  /// Starts a fresh trace unless one is already open for this foreground flow.
  void startIfNeeded(MozeOpenSource source) {
    if (active) return;
    begin(source);
  }

  void begin(MozeOpenSource source) {
    _finished = false;
    _id = _idFactory();
    _source = source;
    _startedAtMs = _clock().toUtc().millisecondsSinceEpoch;
    _phaseAtMs.clear();
    _manualRetryCount = 0;
  }

  /// Keeps the first observation of each phase; a retry that reaches the same
  /// phase cannot hide the original arrival. A late callback is harmless.
  void mark(MozeOpenProcessPhase phase) {
    if (_id == null) return;
    _phaseAtMs.putIfAbsent(phase, () => _clock().toUtc().millisecondsSinceEpoch);
  }

  void finish() {
    _finished = true;
  }

  Map<String, Object?> toRedactedMap() {
    final id = _id;
    final source = _source;
    final start = _startedAtMs;
    if (id == null || source == null || start == null) return const {};
    return <String, Object?>{
      'id': id,
      'source': source.name,
      'startedAt': start,
      'manualRetryCount': _manualRetryCount,
      'phases': <String, Object?>{
        for (final phase in MozeOpenProcessPhase.values)
          phase.name: _phaseAtMs.containsKey(phase)
              ? _phaseAtMs[phase]! - start
              : null,
      },
    };
  }
}
