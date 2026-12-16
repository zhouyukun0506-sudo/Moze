import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/remote_session_controls_501.dart';

void main() {
  test('adapt only on repeated measured delay, at idle, with hysteresis', () {
    final link = RemoteLinkQuality();
    Duration t(int n) => Duration(seconds: n);
    expect(link.suggest(2560, t(0), idle: true), isNull);
    for (var i = 1; i <= 5; i++) {
      link.observe(i == 3 ? 40 : 230, t(i));
    }
    expect(link.suggest(2560, t(5), idle: false), isNull);
    expect(link.suggest(2560, t(5), idle: true), 1920);
    expect(link.suggest(2560, t(9), idle: true), isNull);
    link.applied(t(5));
    for (var i = 6; i <= 10; i++) { link.observe(29, t(i)); }
    expect(link.suggest(1920, t(10), idle: true), isNull);
    for (var i = 25; i <= 29; i++) { link.observe(29, t(i)); }
    expect(link.suggest(1920, t(29), idle: true), 2560);
    link.reset();
    expect(link.suggest(1920, t(29), idle: true), isNull);
  });
}
