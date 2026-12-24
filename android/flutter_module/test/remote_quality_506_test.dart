import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_desktop_page.dart';
import 'package:openmausbot_flutter/remote_session_controls_501.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');
const _videoEvents =
    EventChannel('com.openmausbot.android/frontend/desktop-video-events');
const _streamEvents =
    EventChannel('com.openmausbot.android/frontend/desktop-stream');

/// One replayable second of link evidence for a session-local quality run.
class _Tick {
  const _Tick({
    this.latencyMs,
    this.dropped = 0,
    this.rendered = 30,
    this.stale = false,
  });

  final int? latencyMs;
  final int dropped;
  final int rendered;
  final bool stale;
}

class _LinkRun {
  _LinkRun({this.auto = true, int width = 2560}) : width = width;

  bool auto;
  int width;
  final RemoteLinkQuality quality = RemoteLinkQuality();
  final switches = <String>[];

  /// Mirrors the remote page: only automatic mode feeds samples and applies a
  /// suggested tier. A manual lock never observes and never changes tier.
  void step(int second, _Tick tick) {
    final now = Duration(seconds: second);
    if (!auto) return;
    if (tick.latencyMs != null) quality.observe(tick.latencyMs!, now);
    quality.observeFrame(
      dropped: tick.dropped,
      rendered: tick.rendered,
      stale: tick.stale,
      now: now,
    );
    if (tick.stale) return;
    final next = quality.suggest(width, now, idle: true);
    if (next == null || next == width) return;
    quality.applied(now);
    switches.add('$second:$width->$next');
    width = next;
  }
}

_LinkRun _runCurve(
  int seconds,
  _Tick Function(int second) curve, {
  bool auto = true,
  int width = 2560,
}) {
  final run = _LinkRun(auto: auto, width: width);
  for (var second = 1; second <= seconds; second++) {
    run.step(second, curve(second));
  }
  return run;
}

/// Four fixed, replayable network curves shared by unit and widget tests.
_Tick _stable(int s) => const _Tick(latencyMs: 35);

_Tick _shortJitter(int s) {
  if (s == 6 || s == 7) {
    return _Tick(
      latencyMs: 320,
      dropped: 8,
      rendered: 8,
      stale: s == 7,
    );
  }
  return const _Tick(latencyMs: 40);
}

_Tick _sustainedCongestion(int s) {
  if (s <= 5) return const _Tick(latencyMs: 40);
  if (s <= 22) {
    return _Tick(
      latencyMs: 260,
      dropped: 10,
      rendered: 10,
      stale: s >= 9 && s <= 12,
    );
  }
  return const _Tick(latencyMs: 40);
}

_Tick _gradualRecovery(int s) {
  if (s <= 5) return const _Tick(latencyMs: 40);
  if (s <= 22) {
    return _Tick(
      latencyMs: 260,
      dropped: 10,
      rendered: 10,
      stale: s >= 9 && s <= 12,
    );
  }
  if (s <= 24) {
    return const _Tick(latencyMs: 150, dropped: 3, rendered: 10);
  }
  if (s <= 37) return const _Tick(latencyMs: 90);
  return const _Tick(latencyMs: 40);
}

class _QualityHost {
  final starts = <int>[];
  final inputBatches = <List<Map<String, Object?>>>[];
  late MockStreamHandlerEventSink video;
  int started = 0;
  int seq = 0;
  Future<Map<String, Object?>> Function(List<Map<String, Object?>> batch)?
      actionHandler;

  void install(TestWidgetsFlutterBinding binding) {
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
        _streamEvents,
        MockStreamHandler.inline(
            onListen: (_, sink) => sink.error(code: 'stream_unsupported')));
    messenger.setMockStreamHandler(
        _videoEvents,
        MockStreamHandler.inline(onListen: (_, sink) {
          video = sink;
        }));
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return {
            'running': true,
            'screenRecording': true,
            'accessibility': true,
            'controlAvailable': true,
          };
        case 'startDesktopVideo':
          final width = (call.arguments as Map)['maxWidth'] as int? ?? 2560;
          starts.add(width);
          started++;
          return {'textureId': started};
        case 'stopDesktopVideo':
          return null;
        case 'getComputerDesktopWindows':
          return {'activeWindowId': 0, 'windows': const []};
        case 'sendComputerDesktopInput':
          final events = ((call.arguments as Map)['events'] as List)
              .map((event) => Map<String, Object?>.from(event as Map))
              .toList();
          if (events.every((event) =>
              event['type'] == 'control' || event['type'] == 'release')) {
            return {'ok': true, 'applied': 0};
          }
          inputBatches.add(events);
          if (actionHandler != null) return actionHandler!(events);
          return {'ok': true, 'applied': events.length};
      }
      return null;
    });
  }

  void emit({required int rendered, required int delta}) {
    seq += delta;
    video.success({
      'textureId': started,
      'rendered': rendered,
      'seq': seq,
      'width': 1280,
      'height': 832,
      'fps': 30,
    });
  }
}

String _qualityLabelOf(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('remote-quality-label')))
    .data!;

String _statusOf(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('remote-device-status')))
    .data!;

Future<void> _enableAuto(WidgetTester tester) async {
  await tester.longPress(find.byKey(const ValueKey('remote-quality-501')));
  await tester.pump();
  await tester.pump();
}

void main() {
  tearDown(() {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockStreamHandler(_videoEvents, null);
    messenger.setMockStreamHandler(_streamEvents, null);
  });

  group('RemoteLinkQuality thresholds', () {
    test('legacy latency-only switching still needs 4/5 high samples and idle', () {
      final link = RemoteLinkQuality();
      Duration t(int seconds) => Duration(seconds: seconds);
      expect(link.suggest(2560, t(0), idle: true), isNull);
      for (var i = 1; i <= 5; i++) {
        link.observe(i == 3 ? 40 : 230, t(i));
      }
      expect(link.suggest(2560, t(5), idle: false), isNull);
      expect(link.suggest(2560, t(5), idle: true), 1920);
      expect(link.suggest(2560, t(9), idle: true), isNull);
      link.applied(t(5));
      for (var i = 6; i <= 10; i++) {
        link.observe(29, t(i));
      }
      expect(link.suggest(1920, t(10), idle: true), isNull);
      expect(link.suggest(1920, t(24), idle: true), isNull);
      for (var i = 25; i <= 29; i++) {
        link.observe(29, t(i));
      }
      expect(link.suggest(1920, t(29), idle: true), 2560);
      link.reset();
      expect(link.suggest(1920, t(29), idle: true), isNull);
    });

    test('frames alone: dropped host frames downshift after repeated evidence', () {
      final link = RemoteLinkQuality();
      Duration t(int seconds) => Duration(seconds: seconds);
      // Low input latency does not veto weak frame delivery.
      for (var i = 1; i <= 3; i++) {
        link.observe(25, t(i));
        link.observeFrame(dropped: 8, rendered: 4, now: t(i));
      }
      expect(link.suggest(2560, t(3), idle: true), 1920);
    });

    test('frames alone: sustained stutter downshifts, two stalled windows do not', () {
      final link = RemoteLinkQuality();
      Duration t(int seconds) => Duration(seconds: seconds);
      link.observeFrame(dropped: 0, rendered: 0, stale: true, now: t(1));
      link.observeFrame(dropped: 0, rendered: 0, stale: true, now: t(2));
      expect(link.suggest(2560, t(2), idle: true), isNull,
          reason: 'two stalled windows are short jitter');
      link.observeFrame(dropped: 0, rendered: 0, stale: true, now: t(3));
      expect(link.suggest(2560, t(3), idle: true), 1920);
    });

    test('moderate latency neither downshifts nor permits upshift', () {
      final link = RemoteLinkQuality();
      Duration t(int seconds) => Duration(seconds: seconds);
      link.applied(t(0));
      for (var i = 25; i <= 29; i++) {
        link.observe(120, t(i));
        link.observeFrame(dropped: 0, rendered: 30, now: t(i));
      }
      expect(link.suggest(1920, t(29), idle: true), isNull);
      for (var i = 30; i <= 34; i++) {
        link.observe(40, t(i));
        link.observeFrame(dropped: 0, rendered: 30, now: t(i));
      }
      expect(link.suggest(1920, t(34), idle: true), 2560);
    });

    test('upshift waits for 20s and five clean frame samples; downshift cooldown is 8s', () {
      final link = RemoteLinkQuality();
      Duration t(int seconds) => Duration(seconds: seconds);
      for (var i = 1; i <= 3; i++) {
        link.observeFrame(dropped: 8, rendered: 4, now: t(i));
      }
      expect(link.suggest(2560, t(3), idle: true), 1920);
      link.applied(t(3));
      // Congestion continues, but the 8s downshift cooldown blocks a second step.
      for (var i = 4; i <= 10; i++) {
        link.observeFrame(dropped: 8, rendered: 4, now: t(i));
      }
      expect(link.suggest(1920, t(10), idle: true), isNull,
          reason: '7s since last change is inside the downshift cooldown');
      link.observeFrame(dropped: 8, rendered: 4, now: t(11));
      expect(link.suggest(1920, t(11), idle: true), 1280);

      final recover = RemoteLinkQuality();
      for (var i = 1; i <= 3; i++) {
        recover.observeFrame(dropped: 8, rendered: 4, now: t(i));
      }
      expect(recover.suggest(2560, t(3), idle: true), 1920);
      recover.applied(t(3));
      // Four clean frames after the cooldown are still not enough.
      for (var i = 23; i <= 26; i++) {
        recover.observeFrame(dropped: 0, rendered: 30, now: t(i));
      }
      expect(recover.suggest(1920, t(26), idle: true), isNull);
      recover.observeFrame(dropped: 0, rendered: 30, now: t(27));
      expect(recover.suggest(1920, t(27), idle: true), 2560);
    });

    test('still-desktop low frame counts never downshift by themselves', () {
      final link = RemoteLinkQuality();
      Duration t(int seconds) => Duration(seconds: seconds);
      for (var i = 1; i <= 12; i++) {
        link.observe(30, t(i));
        // Forced stationary capture on an idle Mac: one picture every ~1s.
        link.observeFrame(dropped: 0, rendered: 1, now: t(i));
      }
      expect(link.suggest(2560, t(12), idle: true), isNull);
      for (var i = 13; i <= 15; i++) {
        link.observeFrame(dropped: 8, rendered: 1, now: t(i));
      }
      expect(link.suggest(2560, t(15), idle: true), 1920);
    });
  });

  group('replayable network curves', () {
    test('stable network keeps the highest tier for 30s', () {
      final run = _runCurve(30, _stable);
      expect(run.switches, isEmpty);
      expect(run.width, 2560);
    });

    test('short jitter does not downshift or flap', () {
      final run = _runCurve(20, _shortJitter);
      expect(run.switches, isEmpty);
      expect(run.width, 2560);
    });

    test('sustained congestion steps down with cooldown and recovers in two steps', () {
      final run = _runCurve(70, _sustainedCongestion);
      // Stale windows block switching until a fresh picture returns; the
      // second step down waits for the 8s cooldown, and each step up waits 20s.
      expect(run.switches, [
        '13:2560->1920',
        '21:1920->1280',
        '41:1280->1920',
        '61:1920->2560',
      ]);
      expect(run.width, 2560);
    });

    test('gradual recovery waits for clean latency and clean frames', () {
      final run = _runCurve(70, _gradualRecovery);
      expect(run.switches, [
        '13:2560->1920',
        '21:1920->1280',
        '42:1280->1920',
        '62:1920->2560',
      ]);
      expect(run.width, 2560);
    });

    test('manual lock never observes or changes tier under sustained congestion', () {
      final run = _runCurve(70, _sustainedCongestion, auto: false, width: 1920);
      expect(run.switches, isEmpty);
      expect(run.width, 1920);
      expect(run.quality.hasFrameEvidence, isFalse);
    });
  });

  group('remote page automatic quality', () {
    testWidgets('dropped frames downshift, show real tier/state, and recover after 20s',
        (tester) async {
      var fakeNow = Duration.zero;
      final host = _QualityHost();
      host.install(tester.binding);
      await tester.pumpWidget(MaterialApp(
        home: RemoteDesktopPage(
          computer: const {'id': 'fixture', 'label': 'Mac'},
          clock: () => fakeNow,
        ),
      ));
      await tester.pump();
      expect(host.starts, [2560]);
      host.emit(rendered: 1, delta: 1);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
      expect(_qualityLabelOf(tester), 'Ultra 2.5K · target 60fps');
      expect(_statusOf(tester), contains('Live'));
      expect(_statusOf(tester), contains('2.5K'));

      await _enableAuto(tester);
      expect(_qualityLabelOf(tester), 'Auto · 2.5K');
      expect(_statusOf(tester), contains('Auto 2.5K'));

      Future<void> congestedTick() async {
        fakeNow += const Duration(seconds: 1);
        host.emit(rendered: 10, delta: 20);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 750));
        await tester.pump();
      }

      Future<void> cleanTick() async {
        fakeNow += const Duration(seconds: 1);
        host.emit(rendered: 30, delta: 30);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 750));
        await tester.pump();
      }

      // Two congested windows with dropped host frames are not enough.
      await congestedTick();
      await congestedTick();
      expect(host.starts, [2560]);

      // The third broken window crosses the repeated-drop threshold.
      await congestedTick();
      expect(host.starts, [2560, 1920]);
      expect(_qualityLabelOf(tester), 'Auto · 1080p');
      // New frame is not ready yet: never present the old picture as live.
      expect(_statusOf(tester), contains('Connecting'));
      expect(_statusOf(tester), isNot(contains('Live')));
      expect(find.byKey(const ValueKey('mac-desktop-stale')), findsOneWidget);
      final live = tester
          .widget<Text>(find.byKey(const ValueKey('remote-picture-status')))
          .data!;
      expect(live, contains('Connecting'));
      expect(live, isNot(contains('Live')));
      final beforeInput = host.inputBatches.length;
      await tester.tap(find.byKey(const ValueKey('right-click')));
      await tester.pump();
      expect(host.inputBatches.length, beforeInput,
          reason: 'old coordinates cannot click before a fresh frame');

      host.emit(rendered: 30, delta: 30);
      await tester.pump(const Duration(milliseconds: 250));
      expect(_statusOf(tester), contains('Live'));
      expect(find.byKey(const ValueKey('mac-desktop-stale')), findsNothing);

      // Recovery: clean frames for 19 seconds are still inside the upshift
      // cooldown; the 20th second steps back up.
      for (var k = 1; k <= 19; k++) {
        await cleanTick();
      }
      expect(host.starts, [2560, 1920]);
      expect(_qualityLabelOf(tester), 'Auto · 1080p');
      await cleanTick();
      expect(host.starts, [2560, 1920, 2560]);
      expect(_qualityLabelOf(tester), 'Auto · 2.5K');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('input confirmation latency: short jitter holds, sustained high latency downshifts',
        (tester) async {
      var fakeNow = Duration.zero;
      final host = _QualityHost();
      host.install(tester.binding);
      Completer<Map<String, Object?>>? pending;
      host.actionHandler = (batch) {
        if (!batch.any(
            (event) => event['type'] == 'mouse' && event['action'] == 'click')) {
          return Future.value({'ok': true, 'applied': batch.length});
        }
        pending = Completer<Map<String, Object?>>();
        return pending!.future;
      };
      await tester.pumpWidget(MaterialApp(
        home: RemoteDesktopPage(
          computer: const {'id': 'fixture', 'label': 'Mac'},
          clock: () => fakeNow,
        ),
      ));
      await tester.pump();
      host.emit(rendered: 1, delta: 1);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
      await _enableAuto(tester);

      Future<void> confirmWithLatency(int ms) async {
        fakeNow += const Duration(seconds: 1);
        host.emit(rendered: 30, delta: 30);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const ValueKey('right-click')));
        await tester.pump();
        await tester.pump();
        expect(pending, isNotNull);
        fakeNow += Duration(milliseconds: ms);
        pending!.complete({'ok': true, 'applied': 1});
        pending = null;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 750));
        await tester.pump();
      }

      // Two slow confirmations are short jitter.
      await confirmWithLatency(260);
      await confirmWithLatency(260);
      expect(host.starts, [2560]);
      expect(_qualityLabelOf(tester), 'Auto · 2.5K');

      // Five samples with four high ones cross the sustained threshold.
      await confirmWithLatency(260);
      await confirmWithLatency(260);
      expect(host.starts, [2560]);
      await confirmWithLatency(260);
      expect(host.starts, [2560, 1920]);
      expect(_qualityLabelOf(tester), 'Auto · 1080p');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('manual lock after automatic downshift never changes tier again',
        (tester) async {
      var fakeNow = Duration.zero;
      final host = _QualityHost();
      host.install(tester.binding);
      await tester.pumpWidget(MaterialApp(
        home: RemoteDesktopPage(
          computer: const {'id': 'fixture', 'label': 'Mac'},
          clock: () => fakeNow,
        ),
      ));
      await tester.pump();
      host.emit(rendered: 1, delta: 1);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
      await _enableAuto(tester);
      for (var i = 0; i < 3; i++) {
        fakeNow += const Duration(seconds: 1);
        host.emit(rendered: 10, delta: 20);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 750));
        await tester.pump();
      }
      expect(host.starts, [2560, 1920]);
      expect(_qualityLabelOf(tester), 'Auto · 1080p');

      // Tapping the pill is a manual lock: it cycles 1080p -> 720p and turns
      // automatic mode off.
      await tester.tap(find.byKey(const ValueKey('remote-quality-501')));
      await tester.pump();
      await tester.pump();
      expect(host.starts, [2560, 1920, 1280]);
      expect(_qualityLabelOf(tester), 'Smooth 720p · target 60fps');
      host.emit(rendered: 1, delta: 1);
      await tester.pump();
      expect(_statusOf(tester), contains('720p'));

      // Heavy congestion afterwards: no auto downshift, no auto upshift and
      // no restart of the stream.
      for (var i = 0; i < 28; i++) {
        fakeNow += const Duration(seconds: 1);
        host.emit(rendered: 10, delta: 20);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 750));
        await tester.pump();
      }
      expect(host.starts, [2560, 1920, 1280]);
      expect(_qualityLabelOf(tester), 'Smooth 720p · target 60fps');
      expect(find.textContaining('Auto'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
