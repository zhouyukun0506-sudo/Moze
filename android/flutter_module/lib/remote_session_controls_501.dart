/// Conservative session-local decisions based on successful input acknowledgments.
/// Frame rate on a still desktop does not imply a slow connection.
final class RemoteLinkQuality {
  static const widths = [1280, 1920, 2560];
  final List<int> _samples = [];
  Duration? _lastAt;
  Duration? _changedAt;

  void reset() {
    _lastAt = null;
    _changedAt = null;
    _samples.clear();
  }

  void observe(int milliseconds, Duration now) {
    if (milliseconds <= 0 || milliseconds > 8000) return;
    final last = _lastAt;
    if (last != null && now - last < const Duration(milliseconds: 650)) return;
    _lastAt = now;
    _samples.add(milliseconds);
    if (_samples.length > 5) _samples.removeAt(0);
  }

  int? suggest(int width, Duration now, {required bool idle}) {
    final i = widths.indexOf(width);
    final changed = _changedAt;
    final last = _lastAt;
    if (!idle || i < 0 || _samples.length != 5 || last == null ||
        now - last > const Duration(seconds: 3) ||
        (changed != null && now - changed < const Duration(seconds: 20))) {
      return null;
    }
    if (i > 0 && _samples.where((v) => v >= 180).length >= 4) {
      return widths[i - 1];
    }
    if (i < widths.length - 1 && _samples.every((v) => v < 65)) {
      return widths[i + 1];
    }
    return null;
  }

  void applied(Duration now) {
    _changedAt = now;
    _samples.clear();
  }
}
