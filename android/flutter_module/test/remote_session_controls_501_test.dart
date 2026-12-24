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

  test('input outcomes separate full, partial and unconfirmed responses', () {
    final full = classifyRemoteInputOutcome(
        {'ok': true, 'applied': 3, 'cursor': ' ibeam '}, 3);
    expect(full.status, RemoteInputOutcomeStatus.confirmed);
    expect(full.applied, 3);
    expect(full.cursor, 'ibeam');
    final partial =
        classifyRemoteInputOutcome({'ok': true, 'applied': 1}, 3);
    expect(partial.status, RemoteInputOutcomeStatus.partial);
    expect(partial.applied, 1);
    expect(partial.total, 3);
    expect(
        classifyRemoteInputOutcome({'ok': true, 'applied': 0}, 2).status,
        RemoteInputOutcomeStatus.unconfirmed);
    expect(classifyRemoteInputOutcome(null, 2).status,
        RemoteInputOutcomeStatus.unconfirmed);
    expect(classifyRemoteInputOutcome({'ok': false, 'applied': 2}, 2).status,
        RemoteInputOutcomeStatus.unconfirmed);
    expect(classifyRemoteInputOutcome({'ok': true, 'applied': 9}, 2).applied, 2);
    expect(classifyRemoteInputOutcome({'ok': true}, 2).status,
        RemoteInputOutcomeStatus.unconfirmed);
    expect(classifyRemoteInputOutcome({'ok': true, 'applied': 'x'}, 2).status,
        RemoteInputOutcomeStatus.unconfirmed);
  });

  test('coalescing keeps order and never merges taps, drags, keys or text', () {
    final input = <Map<String, Object?>>[
      {'type': 'mouse', 'action': 'move', 'x': 0.1, 'y': 0.1},
      {'type': 'mouse', 'action': 'move', 'x': 0.2, 'y': 0.2},
      {'type': 'mouse', 'action': 'move', 'x': 0.3, 'y': 0.3},
      {'type': 'mouse', 'action': 'click', 'x': 0.3, 'y': 0.3},
      {'type': 'mouse', 'action': 'move', 'x': 0.4, 'y': 0.4},
      {'type': 'mouse', 'action': 'move', 'x': 0.5, 'y': 0.5},
      {'type': 'scroll', 'dx': 1, 'dy': 2},
      {'type': 'key', 'key': 'c', 'modifiers': ['cmd']},
      {'type': 'text', 'text': '中文'},
    ];
    final out = coalesceDesktopInputEvents(input);
    expect(out.map((e) => e['type']).toList(), [
      'mouse', 'mouse', 'mouse', 'scroll', 'key', 'text',
    ]);
    expect(out[0]['x'], 0.3);
    expect(out[1]['action'], 'click');
    expect(out[2]['x'], 0.5);
    expect(identical(out.last, input.last), isTrue);
    expect(coalesceDesktopInputEvents(const []), isEmpty);
  });

  test('failure notice limiter throttles bursts but allows force and later notices', () {
    final limiter = RemoteNoticeLimiter(window: const Duration(seconds: 2));
    final t0 = DateTime(2026, 1, 1, 12);
    expect(limiter.allow(t0), isTrue);
    expect(limiter.allow(t0.add(const Duration(milliseconds: 300))), isFalse);
    expect(limiter.allow(t0.add(const Duration(milliseconds: 900)), force: true),
        isTrue);
    expect(limiter.allow(t0.add(const Duration(milliseconds: 1500))), isFalse);
    expect(limiter.allow(t0.add(const Duration(seconds: 3))), isTrue);
    limiter.reset();
    expect(limiter.allow(t0.add(const Duration(seconds: 4))), isTrue);
  });

  test('link status notifies only when a status actually changes', () {
    final status = RemoteLinkStatus();
    var notifications = 0;
    status.addListener(() => notifications++);
    status.setPicture(
        state: RemotePictureState.live,
        codec: 'H.264',
        fps: 30,
        width: 1280,
        height: 800,
        rttMs: null);
    expect(notifications, 1);
    status.setPicture(
        state: RemotePictureState.live,
        codec: 'H.264',
        fps: 30.2,
        width: 1280,
        height: 800,
        rttMs: null);
    expect(notifications, 1);
    status.setControl(RemoteControlState.available);
    expect(notifications, 2);
    status.setControl(RemoteControlState.available);
    expect(notifications, 2);
    status.noteConfirmed(
        at: DateTime(2026, 1, 1), rttMs: 42, applied: 2, total: 3);
    expect(notifications, 3);
    expect(status.lastPartial, isTrue);
    status.tick();
    expect(notifications, 4);
    status.resetSession();
    expect(status.lastConfirmedAt, isNull);
    expect(status.picture, RemotePictureState.connecting);
    status.dispose();
  });
}
