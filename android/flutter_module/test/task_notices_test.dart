import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final calls = <Map>[];
  final id = 'c' * 64;
  const task = {
    'botId': 'a',
    'threadId': 'thread',
    'title': 'Draft',
    'botName': 'Fixture',
    'status': 'done'
  };
  var read = false;
  var offline = false;
  final notice = {
    'id': id,
    'botId': 'a',
    'threadId': 'thread',
    'at': 1234567,
    'success': false
  };
  Future<void> start(WidgetTester tester) async {
    calls.clear();
    read = false;
    offline = false;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method != 'mozeWorkbench') {
        throw StateError('Unexpected ${c.method}');
      }
      final args = c.arguments as Map;
      calls.add(args);
      switch (args['action']) {
        case 'list':
          return {
            'bots': [
              {'id': 'a', 'name': 'Fixture'}
            ],
            'tasks': [task],
            'capabilities': {'noticeTurn':1},
            'notices': [
              if (!read) ...[notice, notice],
              {...notice, 'id': 'a' * 64, 'botId': 'b'},
              {...notice, 'id': 'b' * 64, 'read': true},
              {...notice, 'id': 'e' * 64, 'threadId': 'other'},
              {...notice, 'at': 'invalid'},
            ],
          };
        case 'detail':
          return {...task, 'events': [],'noticeTurn':{'id':args['noticeId'],'success':false,'text':'Original failure'}};
        case 'readNotice':
          if (offline) throw PlatformException(code: 'offline');
          read = true;
          return {'id': args['id'], 'read': true};
        default:
          throw StateError('Unexpected action');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorkbenchPage(
      active: true,
      onChat: (_, __) async => fail('chat action'),
      onRoute: (_) async => fail('route'),
      onTemplate: (_) async => fail('template'),
    ))));
    await tester.pumpAndSettle();
  }

  Future<void> updates(WidgetTester tester) async {
    await tester.tap(find.text('Task updates · 1'));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'updates open the scoped detail without marking read or replaying a turn',
      (tester) async {
    await start(tester);
    await updates(tester);
    expect(find.byTooltip('Mark as read'), findsOneWidget);
    await tester.tap(find.textContaining('Turn failed'));
    await tester.pumpAndSettle();
    expect(find.text('Task details'), findsOneWidget);
    expect(calls.map((c) => c['action']), ['list', 'detail']);
    expect(calls.last['threadId'], 'thread');
    expect(calls.last['noticeId'],id);
    expect(find.text('Original failure'),findsOneWidget);
    expect(find.textContaining('Current task status:'),findsOneWidget);
    expect(read, isFalse);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'a failed explicit read can be retried with exactly the same scope',
      (tester) async {
    await start(tester);
    await updates(tester);
    offline = true;
    await tester.tap(find.byTooltip('Mark as read'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not mark'), findsOneWidget);
    offline = false;
    await tester.tap(find.byTooltip('Mark as read'));
    await tester.pumpAndSettle();
    expect(read, isTrue);
    expect(find.textContaining('Task updates'), findsNothing);
    expect(calls.map((c) => c['action']),
        ['list', 'readNotice', 'readNotice', 'list']);
    expect(calls[1],
        {'action': 'readNotice', 'id': id, 'botId': 'a', 'threadId': 'thread'});
    expect(calls[1], calls[2]);
    expect(tester.takeException(), isNull);
  });
}
