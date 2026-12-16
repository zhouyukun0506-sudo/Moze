import 'dart:collection';

/// Keeps a bounded history of settled, unobserved turns. A viewed or running
/// turn must keep the same object until its consumer releases it.
class MozeTurnCache<T extends Object> {
  MozeTurnCache({required this.retainIdle, required this.isBusy})
      : assert(retainIdle >= 0);

  final int retainIdle;
  final bool Function(T) isBusy;
  final _values = LinkedHashMap<String, T>();
  final _owners = <String, int>{};

  int get length => _values.length;

  T? operator [](String key) => _values[key];

  void retain(String id) {
    if (id.isEmpty) return;
    _owners.update(id, (n) => n + 1, ifAbsent: () => 1);
  }

  void release(String id) {
    final n = _owners[id];
    if (n == null) return;
    if (n <= 1) {
      _owners.remove(id);
      trim();
    } else {
      _owners[id] = n - 1;
    }
  }

  T putIfAbsent(String id, T Function() create) {
    final existing = _values.remove(id);
    final value = existing ?? create();
    _values[id] = value;
    if (existing == null) trim(except: id);
    return value;
  }

  /// Call on a live-to-settled transition. Do not remove the event target
  /// before the current broadcast is consumed.
  void trim({String? except}) {
    if (_values.length <= retainIdle) return;
    final idle = <String>[];
    for (final entry in _values.entries) {
      if (!_owners.containsKey(entry.key) && !isBusy(entry.value)) {
        idle.add(entry.key);
      }
    }
    var excess = idle.length - retainIdle;
    for (final id in idle) {
      if (excess <= 0) break;
      if (id == except) continue;
      _values.remove(id);
      excess--;
    }
  }
}
