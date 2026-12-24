import 'dart:async';

import 'package:flutter/foundation.dart';

/// Result of one read-only connection attempt. Terminal outcomes stop all
/// automatic retries; only [transient] may be rescheduled.
enum MozeConnectionResult {
  confirmed,
  transient,
  revoked,
  identityMismatch,
  permissionDenied,
  unsupported,
}

enum MozeRetryHaltReason {
  none,
  revoked,
  identityMismatch,
  permissionDenied,
  manualDisconnect,
  unsupported,
  exhausted,
}

class MozeConnectionRetryPolicy {
  const MozeConnectionRetryPolicy({
    this.maxAttempts = 4,
    this.baseDelay = const Duration(milliseconds: 800),
    this.maxDelay = const Duration(seconds: 8),
  });

  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxDelay;

  Duration delayFor(int failedAttempts) {
    final shift = (failedAttempts - 1).clamp(0, 8);
    final ms = baseDelay.inMilliseconds * (1 << shift);
    return Duration(
        milliseconds: ms.clamp(0, maxDelay.inMilliseconds).toInt());
  }
}

class MozeConnectionRetryState {
  const MozeConnectionRetryState({
    this.inFlight = false,
    this.attempts = 0,
    this.waiting = false,
    this.halted = MozeRetryHaltReason.none,
    this.nextRetryAt,
  });

  final bool inFlight;
  final int attempts;
  final bool waiting;
  final MozeRetryHaltReason halted;
  final DateTime? nextRetryAt;

  bool get haltedForUser => halted != MozeRetryHaltReason.none;
}

typedef MozeRetryScheduler = Object Function(
    Duration delay, void Function() callback);
typedef MozeRetryCanceller = void Function(Object token);

Object _defaultSchedule(Duration delay, void Function() callback) =>
    Timer(delay, callback);

void _defaultCancel(Object token) {
  if (token is Timer) token.cancel();
}

class _Entry {
  _Entry(this.key);
  final String key;
  bool inFlight = false;
  int attempts = 0;
  bool waiting = false;
  MozeRetryHaltReason halted = MozeRetryHaltReason.none;
  int generation = 0;
  DateTime? nextRetryAt;
  Object? timer;
  Future<MozeConnectionResult>? running;
  Future<MozeConnectionResult> Function()? lastAttempt;
  bool autoRetry = false;
}

/// Coalesces concurrent reconnects per device, applies bounded backoff,
/// waits in the background, and never retries after revoke, identity mismatch
/// or an explicit disconnect.
class MozeConnectionRetryCoordinator extends ChangeNotifier {
  MozeConnectionRetryCoordinator({
    this.policy = const MozeConnectionRetryPolicy(),
    DateTime Function()? clock,
    MozeRetryScheduler? schedule,
    MozeRetryCanceller? cancel,
  })  : _clock = clock ?? DateTime.now,
        _schedule = schedule ?? _defaultSchedule,
        _cancel = cancel ?? _defaultCancel;

  final MozeConnectionRetryPolicy policy;
  final DateTime Function() _clock;
  final MozeRetryScheduler _schedule;
  final MozeRetryCanceller _cancel;
  final Map<String, _Entry> _entries = {};
  bool _foreground = true;
  bool _disposed = false;

  _Entry _entry(String key) => _entries.putIfAbsent(key, () => _Entry(key));

  MozeConnectionRetryState stateFor(String key) {
    final e = _entries[key];
    if (e == null) return const MozeConnectionRetryState();
    return MozeConnectionRetryState(
      inFlight: e.inFlight,
      attempts: e.attempts,
      waiting: e.waiting,
      halted: e.halted,
      nextRetryAt: e.nextRetryAt,
    );
  }

  bool isHalted(String key) =>
      (_entries[key]?.halted ?? MozeRetryHaltReason.none) !=
      MozeRetryHaltReason.none;

  bool _terminal(MozeConnectionResult result) =>
      result == MozeConnectionResult.revoked ||
      result == MozeConnectionResult.identityMismatch ||
      result == MozeConnectionResult.permissionDenied ||
      result == MozeConnectionResult.unsupported;

  MozeRetryHaltReason _haltFor(MozeConnectionResult result) =>
      switch (result) {
        MozeConnectionResult.revoked => MozeRetryHaltReason.revoked,
        MozeConnectionResult.identityMismatch =>
          MozeRetryHaltReason.identityMismatch,
        MozeConnectionResult.permissionDenied =>
          MozeRetryHaltReason.permissionDenied,
        MozeConnectionResult.unsupported => MozeRetryHaltReason.unsupported,
        _ => MozeRetryHaltReason.none,
      };

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _cancelTimer(_Entry e) {
    final timer = e.timer;
    if (timer != null) {
      _cancel(timer);
      e.timer = null;
    }
    e.waiting = false;
    e.nextRetryAt = null;
  }

  void _halt(_Entry e, MozeRetryHaltReason reason) {
    _cancelTimer(e);
    e.halted = reason;
    e.generation++;
    e.attempts = 0;
  }

  /// Starts or joins the one in-flight attempt for [key]. A terminal result
  /// stops future automatic attempts. A transient failure is rescheduled
  /// only when [autoRetry] is true and the key is not halted.
  Future<MozeConnectionResult> request(
    String key,
    Future<MozeConnectionResult> Function() attempt, {
    bool autoRetry = true,
  }) {
    final e = _entry(key);
    if (_disposed || e.halted != MozeRetryHaltReason.none) {
      return Future.value(e.halted == MozeRetryHaltReason.identityMismatch
          ? MozeConnectionResult.identityMismatch
          : e.halted == MozeRetryHaltReason.revoked
              ? MozeConnectionResult.revoked
              : e.halted == MozeRetryHaltReason.permissionDenied
                  ? MozeConnectionResult.permissionDenied
                  : MozeConnectionResult.unsupported);
    }
    final running = e.running;
    if (running != null) return running;
    e.lastAttempt = attempt;
    e.autoRetry = autoRetry;
    _cancelTimer(e);
    e.generation++;
    final generation = e.generation;
    e.inFlight = true;
    e.attempts++;
    _notify();
    final future = _run(e, generation, attempt);
    e.running = future;
    return future;
  }

  Future<MozeConnectionResult> _run(
    _Entry e,
    int generation,
    Future<MozeConnectionResult> Function() attempt,
  ) async {
    MozeConnectionResult result;
    try {
      result = await attempt();
    } catch (_) {
      result = MozeConnectionResult.transient;
    }
    if (e.running != null && e.generation == generation) e.running = null;
    e.inFlight = false;
    if (_disposed || e.generation != generation) {
      return result;
    }
    if (_terminal(result)) {
      _halt(e, _haltFor(result));
      _notify();
      return result;
    }
    if (result == MozeConnectionResult.confirmed) {
      _cancelTimer(e);
      e.attempts = 0;
      e.halted = MozeRetryHaltReason.none;
      _notify();
      return result;
    }
    // Transient failure.
    if (!e.autoRetry) {
      _cancelTimer(e);
      _notify();
      return result;
    }
    if (e.attempts >= policy.maxAttempts) {
      _halt(e, MozeRetryHaltReason.exhausted);
      _notify();
      return result;
    }
    _scheduleRetry(e, policy.delayFor(e.attempts));
    _notify();
    return result;
  }

  void _scheduleRetry(_Entry e, Duration delay) {
    _cancelTimer(e);
    if (!_foreground || _disposed || e.halted != MozeRetryHaltReason.none) {
      e.waiting = true;
      e.nextRetryAt = _clock().add(delay);
      return;
    }
    e.waiting = true;
    e.nextRetryAt = _clock().add(delay);
    final generation = e.generation;
    e.timer = _schedule(delay, () {
      e.timer = null;
      if (_disposed ||
          e.generation != generation ||
          !_foreground ||
          e.halted != MozeRetryHaltReason.none ||
          e.inFlight) {
        return;
      }
      final next = e.lastAttempt;
      if (next != null) {
        unawaited(request(e.key, next, autoRetry: true));
      }
    });
  }

  /// Network switch / Wi-Fi restore / wake: one coalesced immediate retry.
  void onNetworkAvailable() {
    for (final e in _entries.values) {
      if (!e.waiting ||
          e.inFlight ||
          e.halted != MozeRetryHaltReason.none ||
          !_foreground) {
        continue;
      }
      _scheduleRetry(e, Duration.zero);
    }
    _notify();
  }

  void onBackground() {
    if (!_foreground) return;
    _foreground = false;
    for (final e in _entries.values) {
      if (!e.waiting) continue;
      final timer = e.timer;
      if (timer != null) {
        _cancel(timer);
        e.timer = null;
      }
      // Keep waiting=true so foreground/network recovery can resume it.
    }
    _notify();
  }

  void onForeground() {
    if (_foreground) return;
    _foreground = true;
    for (final e in _entries.values) {
      if (e.waiting && e.halted == MozeRetryHaltReason.none) {
        _scheduleRetry(e, Duration.zero);
      }
    }
    _notify();
  }

  void stop(String key, MozeRetryHaltReason reason) {
    final e = _entry(key);
    _halt(e, reason);
    _notify();
  }

  /// Schedules the first retry without immediately issuing a duplicate
  /// read. The caller has already observed one transient failure. Repeated
  /// calls replace the pending timer, so network/lifecycle events coalesce.
  void defer(String key, Future<MozeConnectionResult> Function() attempt) {
    final e = _entry(key);
    if (_disposed ||
        e.inFlight ||
        e.halted != MozeRetryHaltReason.none) {
      return;
    }
    e.lastAttempt = attempt;
    e.autoRetry = true;
    if (e.attempts < 1) e.attempts = 1;
    if (e.attempts >= policy.maxAttempts) {
      _halt(e, MozeRetryHaltReason.exhausted);
    } else {
      _scheduleRetry(e, policy.delayFor(e.attempts));
    }
    _notify();
  }

  void noteResult(String key, MozeConnectionResult result) {
    final e = _entry(key);
    if (result == MozeConnectionResult.confirmed) {
      _cancelTimer(e);
      e.attempts = 0;
      e.halted = MozeRetryHaltReason.none;
      _notify();
      return;
    }
    if (_terminal(result)) {
      _halt(e, _haltFor(result));
      _notify();
    }
  }

  void stopAll(MozeRetryHaltReason reason) {
    for (final key in _entries.keys.toList()) {
      stop(key, reason);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final e in _entries.values) {
      _cancelTimer(e);
      e.generation++;
    }
    super.dispose();
  }
}
