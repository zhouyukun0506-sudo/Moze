import 'package:flutter/foundation.dart';

class _RemoteFrameSample {
  const _RemoteFrameSample({
    required this.dropped,
    required this.rendered,
    required this.stale,
  });

  final int dropped;
  final int rendered;
  final bool stale;
}

/// Conservative session-local quality decisions from successful input
/// acknowledgments and frame health. Frame rate on a still desktop does not
/// imply a slow connection, so it is never used directly: dropped frames come
/// from skipped host sequences and stutter from stale-picture watchdogs.
///
/// Downshift and upshift use separate thresholds and cooldowns. Downshift
/// reacts to repeated bad evidence (4 of 5 high-latency samples, repeated
/// dropped frames or three stalled observations). Upshift requires a fully
/// clean recent history (all low latency, five clean frame samples) and waits
/// longer, so a short jitter can never trigger an immediate up/down flap.
final class RemoteLinkQuality {
  static const widths = [1280, 1920, 2560];

  static const sampleGap = Duration(milliseconds: 650);
  static const sampleFreshness = Duration(seconds: 3);

  static const downshiftLatencyMs = 180;
  static const upshiftLatencyMs = 65;
  static const latencyWindow = 5;
  static const downshiftLatencySamples = 4;

  static const downshiftDroppedFrames = 4;
  static const downshiftDropRatio = 0.30;
  static const downshiftStutterSamples = 3;
  static const upshiftCleanFrames = 5;
  static const frameWindow = 5;

  static const downshiftCooldown = Duration(seconds: 8);
  static const upshiftCooldown = Duration(seconds: 20);

  final List<int> _samples = [];
  Duration? _lastAt;
  Duration? _changedAt;

  final List<_RemoteFrameSample> _frames = [];
  Duration? _lastFrameAt;
  bool _framesObserved = false;

  bool get hasFrameEvidence => _framesObserved;

  void reset() {
    _lastAt = null;
    _changedAt = null;
    _samples.clear();
    _lastFrameAt = null;
    _framesObserved = false;
    _frames.clear();
  }

  void observe(int milliseconds, Duration now) {
    if (milliseconds <= 0 || milliseconds > 8000) return;
    final last = _lastAt;
    if (last != null && now - last < sampleGap) return;
    _lastAt = now;
    _samples.add(milliseconds);
    if (_samples.length > latencyWindow) _samples.removeAt(0);
  }

  /// Records frame health for one rendered window. [dropped] counts host
  /// frames skipped between rendered pictures, [rendered] counts pictures that
  /// reached the screen and [stale] marks a window where the watchdog found no
  /// fresh frame. A completely empty healthy window is ignored.
  void observeFrame({
    required int dropped,
    int rendered = 1,
    bool stale = false,
    required Duration now,
  }) {
    if (dropped < 0 || rendered < 0) return;
    if (dropped == 0 && rendered == 0 && !stale) return;
    final last = _lastFrameAt;
    if (last != null && now - last < sampleGap) return;
    _lastFrameAt = now;
    _framesObserved = true;
    _frames.add(_RemoteFrameSample(
      dropped: dropped,
      rendered: rendered,
      stale: stale,
    ));
    if (_frames.length > frameWindow) _frames.removeAt(0);
  }

  bool _fresh(Duration? at, Duration now) =>
      at != null && now - at <= sampleFreshness;

  bool _droppedFramesDown() {
    if (_frames.length < 3) return false;
    var dropped = 0;
    var rendered = 0;
    var samplesWithDrops = 0;
    for (final sample in _frames) {
      dropped += sample.dropped;
      rendered += sample.rendered;
      if (sample.dropped > 0) samplesWithDrops++;
    }
    final total = dropped + rendered;
    final ratio = total <= 0 ? 0.0 : dropped / total;
    return dropped >= downshiftDroppedFrames &&
        ratio >= downshiftDropRatio &&
        samplesWithDrops >= 2;
  }

  bool _stutterDown() =>
      _frames.where((sample) => sample.stale).length >= downshiftStutterSamples;

  bool _framesAllowUp() {
    if (!_framesObserved) return true;
    if (_frames.length < upshiftCleanFrames) return false;
    return _frames.every((sample) => sample.dropped == 0 && !sample.stale);
  }

  int? suggest(int width, Duration now, {required bool idle}) {
    final i = widths.indexOf(width);
    if (!idle || i < 0) return null;
    final changed = _changedAt;
    final since = changed == null ? null : now - changed;
    final latencyFresh = _fresh(_lastAt, now);
    final framesFresh = _fresh(_lastFrameAt, now);

    final latencyDown = latencyFresh &&
        _samples.length == latencyWindow &&
        _samples.where((v) => v >= downshiftLatencyMs).length >=
            downshiftLatencySamples;
    final frameDown = framesFresh &&
        _framesObserved &&
        (_droppedFramesDown() || _stutterDown());

    if (i > 0 &&
        (since == null || since >= downshiftCooldown) &&
        (latencyDown || frameDown)) {
      return widths[i - 1];
    }
    if (i >= widths.length - 1) return null;
    if (since != null && since < upshiftCooldown) return null;

    final bool latencyAllowsUp;
    if (_framesObserved) {
      // With frame health available, recent input confirmations only veto an
      // upshift when one of them is still slow; no recent input is neutral.
      latencyAllowsUp =
          !latencyFresh || _samples.every((v) => v < upshiftLatencyMs);
    } else {
      latencyAllowsUp = latencyFresh &&
          _samples.length == latencyWindow &&
          _samples.every((v) => v < upshiftLatencyMs);
    }
    if (!latencyAllowsUp) return null;
    final frameAllowsUp = !_framesObserved || (framesFresh && _framesAllowUp());
    if (!frameAllowsUp) return null;
    return widths[i + 1];
  }

  void applied(Duration now) {
    _changedAt = now;
    _samples.clear();
    _frames.clear();
    _lastFrameAt = null;
  }
}

/// Link status shared by the remote toolbar. Kept separate from frame state so
/// lively picture updates notify only the small status widgets, not the page.
enum RemotePictureState { connecting, live, stale, paused, privacy, unavailable }

enum RemoteControlState {
  checking,
  available,
  accessibilityDenied,
  revoked,
  unavailable,
}

class RemoteLinkStatus extends ChangeNotifier {
  RemotePictureState picture = RemotePictureState.connecting;
  RemoteControlState control = RemoteControlState.checking;
  String codec = 'H.264';
  double fps = 0;
  int width = 0;
  int height = 0;
  int? rttMs;
  DateTime? lastConfirmedAt;
  int lastConfirmedApplied = 0;
  int lastConfirmedCount = 0;
  bool lastPartial = false;

  void setPicture({
    required RemotePictureState state,
    required String codec,
    required double fps,
    required int width,
    required int height,
    int? rttMs,
  }) {
    final rounded = fps.isFinite ? fps.clamp(0, 999).round() : 0;
    final changed = picture != state ||
        this.codec != codec ||
        this.fps.round() != rounded ||
        this.width != width ||
        this.height != height ||
        this.rttMs != rttMs;
    picture = state;
    this.codec = codec;
    this.fps = rounded.toDouble();
    this.width = width;
    this.height = height;
    this.rttMs = rttMs;
    if (changed) notifyListeners();
  }

  void setControl(RemoteControlState next) {
    if (control == next) return;
    control = next;
    notifyListeners();
  }

  void noteConfirmed({
    required DateTime at,
    required int rttMs,
    required int applied,
    required int total,
  }) {
    lastConfirmedAt = at;
    lastConfirmedApplied = applied;
    lastConfirmedCount = total;
    lastPartial = applied < total;
    this.rttMs = rttMs;
    notifyListeners();
  }

  void resetSession() {
    final hadConfirmed = lastConfirmedAt != null;
    picture = RemotePictureState.connecting;
    control = RemoteControlState.checking;
    codec = 'H.264';
    fps = 0;
    width = 0;
    height = 0;
    rttMs = null;
    lastConfirmedAt = null;
    lastConfirmedApplied = 0;
    lastConfirmedCount = 0;
    lastPartial = false;
    if (hadConfirmed) notifyListeners();
  }

  /// Refreshes the relative time shown for the last confirmed input without
  /// rebuilding the remote page.
  void tick() {
    if (lastConfirmedAt != null) notifyListeners();
  }
}

enum RemoteInputOutcomeStatus { confirmed, partial, unconfirmed }

class RemoteInputOutcome {
  const RemoteInputOutcome({
    required this.status,
    required this.applied,
    required this.total,
    this.editor,
    this.cursor,
  });

  final RemoteInputOutcomeStatus status;
  final int applied;
  final int total;
  final Map<String, Object?>? editor;
  final String? cursor;

  factory RemoteInputOutcome.unconfirmed(int total) =>
      RemoteInputOutcome(status: RemoteInputOutcomeStatus.unconfirmed, applied: 0, total: total);

  bool get full => status == RemoteInputOutcomeStatus.confirmed;
}

/// Interprets the host answer without assuming a full batch was applied.
/// Missing, malformed or partial answers are never treated as success and are
/// never replayed automatically.
RemoteInputOutcome classifyRemoteInputOutcome(
    Map<String, Object?>? response, int total) {
  if (response == null || response['ok'] != true) {
    return RemoteInputOutcome.unconfirmed(total);
  }
  final raw = response['applied'];
  if (raw is! num || raw.isNaN || raw.isInfinite) {
    return RemoteInputOutcome.unconfirmed(total);
  }
  final applied = raw.toInt().clamp(0, total).toInt();
  Map<String, Object?>? editor;
  final rawEditor = response['editor'];
  if (rawEditor is Map) {
    editor = rawEditor.map((key, value) => MapEntry(key.toString(), value));
  }
  final rawCursor = response['cursor'];
  final cursor = rawCursor is String ? rawCursor.trim() : '';
  final status = applied >= total
      ? RemoteInputOutcomeStatus.confirmed
      : applied > 0
          ? RemoteInputOutcomeStatus.partial
          : RemoteInputOutcomeStatus.unconfirmed;
  return RemoteInputOutcome(
    status: status,
    applied: applied,
    total: total,
    editor: editor,
    cursor: cursor.isEmpty ? null : cursor,
  );
}

/// Coalesces adjacent pointer-move samples; taps, drags, scrolls, keys and text
/// stay in order and are never merged or replayed.
List<Map<String, Object?>> coalesceDesktopInputEvents(
    List<Map<String, Object?>> events) {
  if (events.length < 2) return List<Map<String, Object?>>.of(events);
  bool isMove(Map<String, Object?> event) =>
      event['type'] == 'mouse' && event['action'] == 'move';
  final out = <Map<String, Object?>>[];
  for (final event in events) {
    if (isMove(event) && out.isNotEmpty && isMove(out.last)) {
      out[out.length - 1] = event;
    } else {
      out.add(event);
    }
  }
  return out;
}

/// Rate limit for failure notices so a slow link cannot flood the screen.
class RemoteNoticeLimiter {
  RemoteNoticeLimiter({this.window = const Duration(milliseconds: 1800)});
  final Duration window;
  DateTime? _last;

  bool allow(DateTime now, {bool force = false}) {
    final last = _last;
    if (!force && last != null) {
      final elapsed = now.difference(last);
      if (!elapsed.isNegative && elapsed < window) return false;
    }
    _last = now;
    return true;
  }

  void reset() => _last = null;
}
