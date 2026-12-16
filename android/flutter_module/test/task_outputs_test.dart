import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/task_outputs.dart';

void main() {
  var reads = 0;
  const origin = {'origin': 'companion', 'workspaceId': 'w1', 'targetId': 't1'};
  Future<void> show(WidgetTester tester, List<Map<String, Object?>> events,
      {Map<String, Object?> fresh = const {},
      bool offline = false,
      bool bound = true}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    reads = 0;
    final data = <String, Object?>{
      'threadId': 'thread1',
      'botId': 'bot1',
      'events': events,
      if (bound) 'handoffSource': origin,
    };
    await tester.binding.setSurfaceSize(const Size(360, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [
      TaskOutputs(
          detail: data,
          assistant: 'Fixture',
          time: (ms) => ms == null ? '' : 't$ms',
          reload: () async {
            reads++;
            if (offline) throw StateError('/private/error');
            return {...data, ...fresh};
          }),
    ]))));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final f = find.text(label).first;
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Map<String, Object?> event(String id, String name, int at,
          {String role = 'bot'}) =>
      {
        'id': id,
        'role': role,
        'at': at,
        'files': [
          {'kind': 'file', 'name': name, 'path': '/private/path'}
        ]
      };
  testWidgets('same visible name and message cannot hide a changed attachment fingerprint', (tester)async{
    Map<String,Object?> row(String ref)=>{...event('m','same.pdf',1),'files':[{'kind':'file','name':'same.pdf','ref':ref}]};
    await show(tester,[row('old')],fresh:{'events':[row('new')]});
    await tap(tester,'same.pdf');await tap(tester,'View source message');
    expect(find.textContaining('Attachment changed'),findsOneWidget);
  });
  testWidgets('duplicate names stay separate and recent references come first',
      (tester) async {
    await show(tester, [
      event('m1', 'same.pdf', 1),
      event('m2', 'input.doc', 2, role: 'user'),
      event('m3', 'same.pdf', 3),
      event('m3', 'same.pdf', 3)
    ]);
    expect(find.text('Outputs · 2'), findsOneWidget);
    expect(find.text('same.pdf'), findsNWidgets(2));
    expect(find.text('Connected workspace'), findsOneWidget);
    expect(find.text('input.doc'), findsNothing);
    expect(find.textContaining('/private'), findsNothing);
    await tap(tester, 'same.pdf');
    expect(find.text('Source message · m3 #1'), findsOneWidget);
    expect(reads, 0);
    await tap(tester, 'View source message');
    expect(reads, 1);
    expect(find.textContaining('Duplicate message ID'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tap(tester, 'Inputs · 1');
    expect(find.text('input.doc'), findsOneWidget);
    expect(find.textContaining('m3'), findsNothing);
    expect(find.text('same.pdf'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('only explicit user and bot attachments are displayed',
      (tester) async {
    await show(tester, [
      {
        'id': 'x',
        'text': '/private/key.txt',
        'role': 'bot',
        'files': [
          null,
          {},
          {'fromTool': true, 'name': 'capture', 'kind': 'image'},
          {'kind': 'url', 'name': 'link'}
        ]
      },
      event('s', 'other', 1, role: 'system'),
      event('', 'missing', 1),
    ]);
    expect(find.byType(Card), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(reads, 0);
  });
  testWidgets(
      'long attachment lists can be expanded without losing old results',
      (tester) async {
    await show(
        tester, [for (int i = 1; i <= 14; i++) event('m$i', 'file$i.txt', i)]);
    expect(find.text('file1.txt'), findsNothing);
    await tap(tester, 'More · 10');
    await tap(tester, 'More · 2');
    expect(find.text('file1.txt'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('a user-only upload is not mislabelled as an output',
      (tester) async {
    await show(
        tester, [event('in', 'folder/\u202Ereport.doc', 1, role: 'user')]);
    expect(find.text('report.doc'), findsOneWidget);
    expect(find.textContaining('Outputs'), findsNothing);
  });

  testWidgets(
      'selects exact message and visible attachment ordinal, no file route',
      (tester) async {
    await show(tester, [
      {...event('m1', 'same.pdf', 1), 'text': 'Older message'},
      {
        ...event('m2', 'same.pdf', 2),
        'text': 'Exact message',
        'files': [
          {'kind': 'image', 'name': 'pic.jpg'},
          {'kind': 'file', 'name': 'same.pdf', 'path': '/private/secret'},
        ]
      },
    ]);
    await tap(tester, 'same.pdf');
    expect(reads, 0);
    expect(find.text('Source message · m2 #2'), findsOneWidget);
    await tap(tester, 'View source message');
    expect(reads, 1);
    expect(find.text('Exact message'), findsOneWidget);
    expect(find.text('Attachment #2'), findsOneWidget);
    expect(find.text('Older message'), findsNothing);
    expect(find.textContaining('/private'), findsNothing);
    expect(find.textContaining('no file ID'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final (change, reason) in <(Map<String, Object?>, String)>[
    (
      {
        'handoffSource': {...origin, 'origin': 'local'}
      },
      'Workspace changed'
    ),
    (
      {
        'handoffSource': {...origin, 'workspaceId': 'w2'}
      },
      'Workspace changed'
    ),
    (
      {
        'handoffSource': {...origin, 'targetId': 't2'}
      },
      'Workspace changed'
    ),
    ({'botId': 'bot2'}, 'Task changed'),
    ({'threadId': 'thread2'}, 'Task changed'),
    (
      {
        'events': [event('m2', 'same.pdf', 1)]
      },
      'outside recent activity'
    ),
    (
      {
        'events': [event('m1', 'renamed.pdf', 1)]
      },
      'Attachment changed'
    ),
    (
      {
        'events': [event('m1', 'same.pdf', 1, role: 'user')]
      },
      'Attachment changed'
    ),
    (
      {
        'events': [
          {...event('m1', 'same.pdf', 1), 'tool': 'injected'}
        ]
      },
      'Attachment changed'
    ),
    (
      {
        'events': [event('m1', 'same.pdf', 1), event('m1', 'same.pdf', 2)]
      },
      'Duplicate message ID'
    ),
    (
      {
        'handoffSource': {'origin': 'companion'}
      },
      'identity unavailable'
    ),
  ]) {
    testWidgets('rejects stale or foreign source: $change', (tester) async {
      await show(tester, [event('m1', 'same.pdf', 1)], fresh: change);
      await tap(tester, 'same.pdf');
      await tap(tester, 'View source message');
      expect(reads, 1);
      expect(find.textContaining(reason), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('legacy identity-free detail stays read-only', (tester) async {
    await show(tester, [event('m1', 'same.pdf', 1)], bound: false);
    await tap(tester, 'same.pdf');
    expect(find.textContaining('identity unavailable'), findsOneWidget);
    expect(find.text('View source message'), findsNothing);
    expect(reads, 0);
  });
  testWidgets('native failure does not leak transport or file details',
      (tester) async {
    await show(tester, [event('m1', 'same.pdf', 1)], offline: true);
    await tap(tester, 'same.pdf');
    await tap(tester, 'View source message');
    expect(reads, 1);
    expect(find.textContaining('Could not verify'), findsOneWidget);
    expect(find.textContaining('/private'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
  });
}
