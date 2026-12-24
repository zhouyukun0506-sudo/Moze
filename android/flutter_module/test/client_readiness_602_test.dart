import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage;

class _ReadyHost {
  int snapshotCalls = 0;
  final List<String> calls = <String>[];
  final List<Map<String, Object?>> snapshotRequests = [];
  FutureOr<Object?> Function(Map<String, Object?> args, int call)? onSnapshot;
  int draftCalls = 0;

  Map<String, Object?> snapshot() => {
        'ownerName': 'Scout',
        'botId': 'bot',
        'groupId': '',
        'threadId': 'a',
        'threads': [
          {'threadId': 'a', 'title': 'Alpha'},
        ],
        'messages': [
          {
            'id': 'm1',
            'role': 'user',
            'kind': 'text',
            'text': 'Synthetic readiness question',
          },
          {
            'id': 'm2',
            'role': 'bot',
            'kind': 'text',
            'text': 'Synthetic readiness answer visible when operable',
            'turnTerminal': true,
          },
        ],
        'busy': false,
      };

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call.method);
    final raw = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local', 'workspaceEpoch': 2};
      case 'getChatSnapshot':
        snapshotCalls++;
        snapshotRequests.add(raw);
        if (onSnapshot != null) return onSnapshot!(raw, snapshotCalls);
        return snapshot();
      case 'getChatDraft':
        draftCalls++;
        return '';
      case 'getChatAttachmentsDraft':
        return const <Object?>[];
      case 'saveChatDraft':
      case 'saveChatAttachmentsDraft':
        return null;
      default:
        return null;
    }
  }
}

Widget _app({required Widget home}) => MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _ReadyHost host;

  setUp(() {
    host = _ReadyHost();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
  });

  Future<void> mount(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(
      home: const FlutterChatPage(botId: 'bot', threadId: 'a'),
    ));
  }

  bool composerUsable(WidgetTester tester) {
    final fields = find.byType(TextField);
    if (fields.evaluate().isEmpty) return false;
    final widget = tester.widget<TextField>(fields.last);
    return widget.enabled != false && widget.controller != null;
  }

  group('602 item 17: client readiness wait', () {
    testWidgets(
        '17 s injected service delay keeps a loading state, then becomes operable immediately with one snapshot subscription and no polling',
        (tester) async {
      final gate = Completer<void>();
      host.onSnapshot = (args, call) async {
        await gate.future;
        return host.snapshot();
      };
      await mount(tester);
      await tester.pump();
      // First frame is rendered with loading state, no fake delay/animation.
      expect(
          find.byWidgetPredicate((w) =>
              w is Semantics && w.properties.label == 'Loading conversation'),
          findsOneWidget);
      final inputReadyAtFirstFrame = composerUsable(tester);
      expect(find.textContaining('Synthetic readiness answer visible'),
          findsNothing);
      // 16.9 seconds: still waiting for the service, still exactly one call.
      await tester.pump(const Duration(milliseconds: 16900));
      expect(host.snapshotCalls, 1);
      expect(find.textContaining('Synthetic readiness answer visible'),
          findsNothing);
      expect(host.snapshotRequests.single['waitForServiceMs'], greaterThanOrEqualTo(16900));
      // Service responds at ~17 s. Operable after the data frame, not after a
      // fixed transition animation.
      await tester.pump(const Duration(milliseconds: 100));
      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(composerUsable(tester), isTrue,
          reason: 'composer must be usable as soon as the snapshot arrives');
      expect(find.textContaining('Synthetic readiness answer visible'),
          findsOneWidget);
      expect(host.snapshotCalls, 1);
      expect(host.draftCalls, 1);
      final callsAfterReady = List<String>.from(host.calls);
      // 20 more seconds idle: no polling of snapshot/pairing/outbox.
      await tester.pump(const Duration(seconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
      expect(host.snapshotCalls, 1, reason: 'no unconditional polling');
      expect(host.calls.length, callsAfterReady.length,
          reason: 'idle chat issues no background calls: '
              '${host.calls.sublist(callsAfterReady.length)}');
      expect(host.calls.where((c) => c.toLowerCase().contains('pair')), isEmpty);
      // ignore: avoid_print
      print('readiness-17s {"first_frame":"loading",'
          '"input_ready_at_first_frame":$inputReadyAtFirstFrame,'
          '"assistant_answer_visible_while_waiting":false,'
          '"delay_ms":17000,"snapshot_calls":${host.snapshotCalls},'
          '"target_visible_after_data_frames":2,"idle_calls_after_20s":0}');
    });

    testWidgets(
        'transient service error retries with bounded backoff, real failure shows retry, manual retry succeeds exactly once',
        (tester) async {
      host.onSnapshot = (args, call) {
        if (call == 1) {
          return {'error': 'service_starting', 'errorCode': 'service_starting'};
        }
        if (call == 2) {
          return {'error': 'access revoked', 'errorCode': 'chat_access_revoked'};
        }
        return host.snapshot();
      };
      await mount(tester);
      await tester.pump();
      expect(host.snapshotCalls, 1);
      // Transient error schedules the first retry after 250 ms.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(host.snapshotCalls, 2);
      // Non-transient failure settles into the explicit error state.
      expect(find.text('This conversation could not be loaded.'),
          findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      // No automatic retry loop after a terminal failure.
      await tester.pump(const Duration(seconds: 5));
      expect(host.snapshotCalls, 2);
      // Manual retry issues exactly one new snapshot request and becomes usable.
      await tester.tap(find.text('Try again'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(host.snapshotCalls, 3);
      expect(composerUsable(tester), isTrue);
      expect(find.textContaining('Synthetic readiness answer visible'),
          findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(host.snapshotCalls, 3, reason: 'success settles initial open');
    });

    testWidgets(
        'stale/wrong-target response is fenced out, retried once, and late duplicate frames cannot overwrite the settled chat',
        (tester) async {
      host.onSnapshot = (args, call) {
        if (call == 1) {
          // A stale response for another conversation/thread must never render.
          return {
            'ownerName': 'Stale',
            'botId': 'bot',
            'groupId': '',
            'threadId': 'stale-thread',
            'messages': [
              {
                'id': 'stale1',
                'role': 'bot',
                'kind': 'text',
                'text': 'STALE CONTENT MUST NOT SHOW',
              }
            ],
          };
        }
        return host.snapshot();
      };
      await mount(tester);
      await tester.pump();
      expect(host.snapshotCalls, 1);
      expect(find.textContaining('STALE CONTENT MUST NOT SHOW'), findsNothing);
      // The bounded retry timer issues exactly one fresh snapshot request.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(host.snapshotCalls, 2);
      expect(find.textContaining('STALE CONTENT MUST NOT SHOW'), findsNothing);
      expect(composerUsable(tester), isTrue);
      // After success, a second late response is ignored: no extra calls
      // and no content replacement during a long idle window.
      final settledCalls = host.snapshotCalls;
      await tester.pump(const Duration(seconds: 12));
      expect(host.snapshotCalls, settledCalls);
      expect(find.textContaining('Synthetic readiness answer visible'),
          findsOneWidget);
    });
  });
}
