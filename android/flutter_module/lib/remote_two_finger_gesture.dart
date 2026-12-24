import 'dart:math' as math;
import 'dart:ui';

enum TwoFingerGestureMode { undecided, scroll, pinch }

class TwoFingerGestureStep {
  const TwoFingerGestureStep(this.mode, this.panDelta, this.scaleFactor);

  final TwoFingerGestureMode mode;
  final Offset panDelta;
  final double scaleFactor;
}

class TwoFingerGestureTracker {
  TwoFingerGestureTracker(List<Offset> initialFingers)
      : _startCentroid = _centroid(initialFingers),
        _prevCentroid = _centroid(initialFingers),
        _startSpan = _span(initialFingers),
        _prevSpan = _span(initialFingers);

  final Offset _startCentroid;
  Offset _prevCentroid;
  final double _startSpan;
  double _prevSpan;
  double _travel = 0;
  TwoFingerGestureMode _mode = TwoFingerGestureMode.undecided;

  TwoFingerGestureMode get mode => _mode;

  static Offset _centroid(List<Offset> fingers) {
    var sum = Offset.zero;
    for (final p in fingers) {
      sum += p;
    }
    return sum / fingers.length.toDouble();
  }

  static double _span(List<Offset> fingers) =>
      (fingers[0] - fingers[1]).distance;

  TwoFingerGestureStep update(List<Offset> fingers) {
    if (fingers.length < 2) {
      return TwoFingerGestureStep(_mode, Offset.zero, 1.0);
    }
    final c = _centroid(fingers);
    final d = _span(fingers);
    final dc = c - _prevCentroid;
    final oldPrevSpan = _prevSpan < 1.0 ? 1.0 : _prevSpan;
    _travel += dc.distance;
    final d0 = _startSpan < 1.0 ? 1.0 : _startSpan;
    final spanDelta = (d - d0).abs();

    if (_mode == TwoFingerGestureMode.undecided) {
      _prevCentroid = c;
      _prevSpan = d;
      final looksScroll =
          (_travel >= 14 && spanDelta <= math.max(24.0, d0 * 0.18)) ||
              (_travel >= 36 && spanDelta < _travel * 0.5);
      if (looksScroll) {
        _mode = TwoFingerGestureMode.scroll;
        return TwoFingerGestureStep(_mode, c - _startCentroid, 1.0);
      }
      final looksPinch =
          spanDelta >= math.max(32.0, d0 * 0.20) && spanDelta >= _travel * 0.85;
      if (looksPinch) {
        _mode = TwoFingerGestureMode.pinch;
        return TwoFingerGestureStep(_mode, c - _startCentroid, d / d0);
      }
      return TwoFingerGestureStep(_mode, Offset.zero, 1.0);
    }

    _prevCentroid = c;
    _prevSpan = d;
    if (_mode == TwoFingerGestureMode.scroll) {
      return TwoFingerGestureStep(_mode, dc, 1.0);
    }
    return TwoFingerGestureStep(_mode, dc, d / oldPrevSpan);
  }
}
