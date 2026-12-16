import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_turn_cache.dart';

class _Turn {
  _Turn({this.running = false});
  bool running;
}

void main() {
  test(
      'bounded idle history preserves active objects, both viewers and running turns',
      () {
    final turns = MozeTurnCache<_Turn>(retainIdle: 2, isBusy: (t) => t.running);
    turns
      ..retain('view')
      ..retain('view');
    final view = turns.putIfAbsent('view', _Turn.new);
    final running = turns.putIfAbsent('running', () => _Turn(running: true));
    turns.putIfAbsent('old', _Turn.new);
    turns.putIfAbsent('older', _Turn.new);
    turns.putIfAbsent('latest', _Turn.new);
    expect(turns.length, 4);
    expect(turns['old'], isNull);
    expect(turns['view'], same(view));
    expect(turns['running'], same(running));
    turns.release('view');
    expect(turns['view'], same(view));
    turns.release('view');
    expect(turns['view'], isNull);
    running.running = false;
    turns.trim(except: 'running');
    expect(turns['running'], same(running));
    expect(turns.length, 2);
  });
}
