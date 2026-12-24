import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/chat_open_trace.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/open_failure_diagnostics.dart'
    show MozeOpenSource;

const _native = MethodChannel('com.openmausbot.android/frontend');
const _events = MethodChannel('com.openmausbot.android/frontend/chat-events');

Map<String, Object?> _snapshot(String text) => <String, Object?>{
      'ownerName': 'MausBot',
      'botId': 'local',
      'groupId': '',
      'threadId': 'anchor',
      'threads': [
        {'threadId': 'anchor', 'title': 'Anchor test'}
      ],
      'messages': [
        {'id': 'm21', 'role': 'assistant', 'kind': 'text', 'text': text}
      ],
      'showToolCalls': false,
      'busy': false,
    };

class _Fixture {
  int snapshots = 0;
  final List<Map<String, Object?>> snapshotArgs = [];
  Future<Object?> Function(int call, MethodCall method)? snapshot;

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local'};
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return <Object?>[];
      case 'getChatSnapshot':
        snapshots++;
        snapshotArgs.add(Map<String, Object?>.from(call.arguments as Map));
        return snapshot!.call(snapshots, call);
      default:
        return null;
    }
  }

  Future<void> open(WidgetTester tester, {int settleMs = 80}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_native, handle);
    messenger.setMockMethodCallHandler(_events, (_) async => null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 896);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_native, null);
      messenger.setMockMethodCallHandler(_events, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      home: const FlutterChatPage(threadId: 'anchor', botId: 'local'),
    ));
    await tester.pump();
    await tester.pump(Duration(milliseconds: settleMs));
  }

  Future<void> connected(WidgetTester tester) async {
    final data = const StandardMethodCodec()
        .encodeSuccessEnvelope({'kind': 'connection', 'connected': true});
    await tester.binding.defaultBinaryMessenger
        .handlePlatformMessage(_events.name, data, (_) {});
    await tester.pump();
  }
}

void main() {
  test('509 open trace uses enum phases, random id and relative timings only', () {
    var tick = 0;
    final trace = MozeOpenProcessTrace(
      clock: () => DateTime.fromMillisecondsSinceEpoch(1800000000000 + tick++ * 7),
      idFactory: () => 'a1b2c3d4',
    );
    trace.begin(MozeOpenSource.notification);
    trace.mark(MozeOpenProcessPhase.intent);
    trace.mark(MozeOpenProcessPhase.route);
    trace.mark(MozeOpenProcessPhase.route);
    trace.mark(MozeOpenProcessPhase.snapshot);
    final map = trace.toRedactedMap();
    expect(map['id'], 'a1b2c3d4');
    expect(map['source'], 'notification');
    expect(map['startedAt'], 1800000000000);
    final phases = map['phases'] as Map;
    expect(phases.keys.toSet(), {
      for (final phase in MozeOpenProcessPhase.values) phase.name,
    });
    expect(phases['intent'], 7);
    expect(phases['route'], 14);
    expect(phases['snapshot'], 21,
        reason: 'duplicate marks keep the first arrival of a phase');
    expect(phases['interactive'], isNull);
  });

  testWidgets('509 a readiness signal wakes a pending first-read retry without overlap',
      (t) async {
    final h = _Fixture();
    final first = Completer<Object?>();
    h.snapshot = (call, _) async {
      if (call == 1) return first.future;
      return _snapshot('woken by readiness');
    };
    await h.open(t, settleMs: 0);
    expect(h.snapshots, 1);
    // The first read fails immediately; its retry timer is waiting. A ready
    // frame must wake it now instead of waiting for the backoff (or showing an
    // error card).
    first.completeError(PlatformException(
        code: 'chat_not_ready', message: 'first read raced service startup'));
    await t.pump();
    expect(h.snapshots, 1, reason: 'one single-flight initial read before wake');
    await h.connected(t);
    await t.pump(const Duration(milliseconds: 30));
    await t.pump(const Duration(milliseconds: 80));
    expect(h.snapshots, 2);
    expect(find.text('woken by readiness'), findsOneWidget);
    expect(find.textContaining('could not be loaded'), findsNothing);
    expect(t.takeException(), isNull);
  });
  testWidgets('509 first open retries a not-ready service without flashing an error',
      (t) async {
    final h = _Fixture();
    h.snapshot = (call, _) async {
      if (call == 1) {
        throw PlatformException(
            code: 'chat_not_ready', message: 'Local service is starting');
      }
      return _snapshot('recovered for 509');
    };
    await h.open(t, settleMs: 0);
    // The first attempt failed above; the automatic retry is a real timer, not
    // a fixed blocking wait in the widget tree.
    await t.pump(const Duration(milliseconds: 320));
    await t.pump(const Duration(milliseconds: 80));
    expect(find.textContaining('could not be loaded'), findsNothing);
    expect(find.text('recovered for 509'), findsOneWidget);
    expect(h.snapshots, greaterThanOrEqualTo(2));
    expect(h.snapshotArgs.first['waitForServiceMs'], isA<int>());
    expect(t.takeException(), isNull);
  });

  testWidgets('509 transient snapshot error is retried and does not replace the target',
      (t) async {
    final h = _Fixture();
    h.snapshot = (call, _) async {
      if (call == 1) {
        return <String, Object?>{
          'ownerName': 'MausBot',
          'botId': 'local',
          'groupId': '',
          'threadId': 'anchor',
          'threads': const [],
          'messages': const [],
          'error': 'workspace is temporarily unavailable',
          'errorCode': 'workspace_loading',
        };
      }
      return _snapshot('stable target after delay');
    };
    await h.open(t, settleMs: 0);
    await t.pump(const Duration(milliseconds: 330));
    await t.pump(const Duration(milliseconds: 80));
    expect(find.textContaining('could not be loaded'), findsNothing);
    expect(find.text('stable target after delay'), findsOneWidget);
    expect(h.snapshots, 2);
    expect(t.takeException(), isNull);
  });

  testWidgets('509 terminal authorization failure is not retried and manual retry recovers',
      (t) async {
    final h = _Fixture();
    var revoked = true;
    h.snapshot = (call, _) async {
      if (revoked) {
        throw PlatformException(
            code: 'forbidden', message: 'Access was revoked');
      }
      return _snapshot('visible after revalidation');
    };
    await h.open(t, settleMs: 100);
    expect(find.text('Try again'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    expect(h.snapshots, 1, reason: 'terminal failures never auto-retry');
    revoked = false;
    await t.tap(find.text('Try again'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('visible after revalidation'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    expect(h.snapshots, 2);
    expect(t.takeException(), isNull);
  });

}
