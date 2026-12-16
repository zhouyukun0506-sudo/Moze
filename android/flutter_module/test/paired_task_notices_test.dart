import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final calls = <Map>[];
  const ids = {'botId': 'bot', 'threadId': 'task'};
  const row = {
    ...ids,
    'botName': 'Fixture',
    'title': 'Report',
    'status': 'done'
  };
  final binding = 'b' * 64;
  bool subscribed = false;
  bool settled = false;
  Future<void> start(WidgetTester tester,
      {bool legacy = false, bool fail = false}) async {
    subscribed = false;
    settled = false;
    calls.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method != 'mozeWorkbench') throw StateError(c.method);
      final args = c.arguments as Map;
      calls.add(args);
      switch (args['action']) {
        case 'list':
          final receipt = {
            ...ids,
            'at': 123456,
            'success': true,
            'id': 'd' * 64
          };
          return {
            'bots': [
              {'id': 'bot', 'name': 'Fixture'}
            ],
            'tasks': [row],
            'notices': [
              if (subscribed && settled) ...[receipt, receipt]
            ]
          };
        case 'detail':
          return {
            ...row,
            'events': [],
            'canWatch': true,
            'watched': subscribed,
            'handoffSource': {'origin': 'companion'},
            if (!legacy) 'pairedWatchBinding': binding
          };
        case 'pairedWatch':
          if (fail) {
            throw PlatformException(
                code: 'changed', message: 'Workspace changed');
          }
          subscribed = args['enabled'] as bool;
          return {'watched': subscribed};
        default:
          throw StateError('Unexpected action ${args["action"]}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.binding.setSurfaceSize(const Size(360, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorkbenchPage(
                active: true,
                onChat: (_, __) async => throw StateError('chat'),
                onTemplate: (_) async => throw StateError('dispatch'),
                onRoute: (_) async => throw StateError('route')))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
  }

  Future<void> toggle(WidgetTester tester) async {
    final target = find.text('Follow on this device');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'paired follow is explicit and resume only reads stable receipt IDs',
      (tester) async {
    await start(tester);
    expect(calls.map((a) => a['action']), ['list', 'detail']);
    expect(find.text('Notify when turns finish'), findsNothing);
    await toggle(tester);
    expect(calls[2],
        {...ids, 'action': 'pairedWatch', 'binding': binding, 'enabled': true});
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('Task updates'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    settled = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Task updates · 1'), findsOneWidget);
    expect(calls.skip(3).every((c) => ['list', 'detail'].contains(c['action'])),
        isTrue);
    expect(tester.takeException(), isNull);
  });
  testWidgets('a rejected binding does not flip follow on or replay the write',
      (tester) async {
    await start(tester, fail: true);
    await toggle(tester);
    expect(find.text('Workspace changed'), findsOneWidget);
    expect(subscribed, isFalse);
    expect(calls.map((a) => a['action']),
        ['list', 'detail', 'pairedWatch', 'detail']);
  });
  testWidgets('an older companion cannot enable local Android watches',
      (tester) async {
    await start(tester, legacy: true);
    expect(find.text('Follow on this device'), findsNothing);
    expect(find.text('Notify when turns finish'), findsNothing);
    expect(calls.map((a) => a['action']), ['list', 'detail']);
  });
}
