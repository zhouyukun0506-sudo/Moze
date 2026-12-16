import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');

  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  test('a running turn recovers its anchor, or says progress without a clock',
      () {
    final buffer = ChatStreamBuffer()..reset('t1');
    buffer.rehydrateFromSnapshot(
        busy: true,
        busySince: DateTime.now().millisecondsSinceEpoch - 5000,
        activity: 'working');
    expect(buffer.busy, isTrue);
    expect(buffer.phase, 'thinking');
    expect(buffer.reasoningStartedAt, isNotNull);
    expect(buffer.thinkingElapsedMs, greaterThanOrEqualTo(5000));

    final unknown = ChatStreamBuffer()..reset('t2');
    unknown.rehydrateFromSnapshot(busy: true, activity: 'working');
    expect(unknown.busy, isTrue);
    expect(unknown.reasoningStartedAt, isNull);
    expect(unknown.thinkingElapsedMs, 0);

    unknown.rehydrateFromSnapshot(busy: false);
    expect(unknown.busy, isFalse);
    expect(unknown.phase, 'idle');

    final live = ChatStreamBuffer()..reset('t3');
    live.busy = true;
    live.phase = 'executing';
    live.runStateKnown = true;
    live.rehydrateFromSnapshot(busy: true, busySince: 1);
    expect(live.phase, 'executing',
        reason: 'a fresh page load never overwrites a live turn');
  });

  testWidgets('room members save the whole roster and a room can be deleted',
      (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      if (call.method == 'updateRoom') {
        return {
          'id': 'room-1',
          'name': 'Room One',
          'description': '',
          'memberIds': (call.arguments as Map)['fields']['memberIds'],
          'memberNames': ['Alpha', 'Beta'],
        };
      }
      if (call.method == 'deleteRoom') return true;
      return null;
    });
    final bots = [
      {'id': 'a', 'name': 'Alpha', 'color': 'green', 'mascotBody': 'circle'},
      {'id': 'b', 'name': 'Beta', 'color': 'blue', 'mascotBody': 'circle'},
    ];
    final room = {
      'id': 'room-1',
      'name': 'Room One',
      'description': '',
      'memberIds': ['a'],
      'memberNames': ['Alpha'],
      'threads': [],
    };
    var changed = 0;
    await tester.pumpWidget(MaterialApp(
      home: FlutterRoomPage(
        room: room,
        bots: bots,
        onOpenChat: (_) async {},
        onChanged: () async => changed++,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Room One'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('room-members-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('room-member-b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('room-members-save')));
    await tester.pumpAndSettle();
    final update = calls.firstWhere((call) => call.method == 'updateRoom');
    expect((update.arguments as Map)['fields']['memberIds'], containsAll(['a', 'b']));
    expect(changed, 1);

    await tester.tap(find.byKey(const ValueKey('room-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete room').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('room-delete-confirm')));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'deleteRoom'), hasLength(1));
    expect(changed, 2);
  });

  testWidgets('workspace files rename and delete through the row menu',
      (tester) async {
    final calls = <MethodCall>[];
    var files = [
      {
        'name': 'notes.txt',
        'path': '/data/workspaces/default/imports/notes.txt',
        'origin': 'This device',
        'originKind': 'workspace',
        'size': 12,
        'modified': DateTime.now().millisecondsSinceEpoch,
        'mime': 'text/plain',
        'isText': true,
        'isImage': false,
      }
    ];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      if (call.method == 'getSurfaceSnapshot') {
        return {'files': files, 'loading': false, 'workspaceRoot': '/data/workspaces/default'};
      }
      if (call.method == 'getActiveWorkspace') {
        return {'mode': 'local'};
      }
      if (call.method == 'renameWorkspaceFile') {
        files = [
          {
            ...files.first,
            'name': 'renamed.txt',
            'path': '/data/workspaces/default/imports/renamed.txt',
          }
        ];
        return {'path': files.first['path'], 'name': 'renamed.txt'};
      }
      if (call.method == 'deleteWorkspaceFile') {
        files = [];
        return true;
      }
      return null;
    });
    await tester.pumpWidget(MaterialApp(
      home: FlutterDataPage(
          surface: 'files',
          bots: const [],
          onOpenChat: (botId, threadId) async {}),
    ));
    await tester.pumpAndSettle();
    expect(find.text('notes.txt'), findsOneWidget);
    await tester.tap(find.byKey(
        const ValueKey('file-menu-/data/workspaces/default/imports/notes.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'renamed.txt');
    await tester.tap(find.text('Rename').last);
    await tester.pumpAndSettle();
    expect(
        calls.where((call) => call.method == 'renameWorkspaceFile'), hasLength(1));
    expect(find.text('renamed.txt'), findsOneWidget);

    await tester.tap(find.byKey(
        const ValueKey('file-menu-/data/workspaces/default/imports/renamed.txt')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(
        calls.where((call) => call.method == 'deleteWorkspaceFile'), hasLength(1));
  });


  testWidgets('a conversation archives from its menu and restores from the list',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getChatSnapshot':
          return {
            'ownerName': 'Scout',
            'botId': 'b1',
            'threadId': 't1',
            'botProfile': {
              'id': 'b1',
              'name': 'Scout',
              'color': 'green',
              'mascotBody': 'circle',
              'mascotMaterial': 'metallic',
            },
            'threads': [
              {'threadId': 't1', 'title': 'Main', 'archived': false},
              {'threadId': 't2', 'title': 'Old thread', 'archived': true},
            ],
            'messages': <Object?>[],
            'busy': false,
            'showToolCalls': false,
          };
        case 'getChatDraft':
          return null;
        case 'getChatAttachmentsDraft':
          return <Object?>[];
        case 'chatThreadAction':
          return {'threadId': null, 'deleted': false};
        case 'getChatModels':
          return <Object?>[];
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
      home: FlutterChatPage(botId: 'b1'),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
        find.byKey(const ValueKey('chat-toolbar-thread-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-toolbar-thread-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Conversation actions').last);
    await tester.pumpAndSettle();
    expect(find.text('Archive conversation'), findsOneWidget);
    await tester.tap(find.text('Archive conversation'));
    await tester.pumpAndSettle();
    final archive =
        calls.firstWhere((call) => call.method == 'chatThreadAction');
    expect((archive.arguments as Map)['action'], 'archive');
    expect((archive.arguments as Map)['threadId'], 't1');

    await tester.ensureVisible(
        find.byKey(const ValueKey('chat-toolbar-threads')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-toolbar-threads')),
        warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Archived conversations (1)'), findsOneWidget);
    await tester.tap(find.text('Archived conversations (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Old thread'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('unarchive-t2')));
    await tester.pumpAndSettle();
    final restored = calls
        .where((call) => call.method == 'chatThreadAction')
        .last;
    expect((restored.arguments as Map)['action'], 'unarchive');
    expect((restored.arguments as Map)['threadId'], 't2');
  });

  testWidgets('answered skill card renders compact by default and expands on tap',
      (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getChatSnapshot':
          return {
            'bot': {
              'id': 'b1',
              'name': 'eMoze',
              'title': 'Assistant',
              'threadId': 't1',
              'color': 'blue',
            },
            'threads': [
              {'threadId': 't1', 'title': 'Main', 'archived': false},
            ],
            'messages': [
              {
                'id': 'm-skill-1',
                'role': 'bot',
                'kind': 'request',
                'text': '',
                'at': 1700000000000,
                'card': {
                  'requestId': 'req-skill-1',
                  'tool': 'stage_skill',
                  'title': 'Skill "chat-reply-style" updated',
                  'subtitle':
                      'Sharpened visual status.\n\nAdds one line to the prompt index; the body is read only when used.',
                  'answered': 'allow',
                },
              },
            ],
            'busy': false,
            'showToolCalls': false,
          };
        case 'getChatDraft':
          return null;
        case 'getChatAttachmentsDraft':
          return <Object?>[];
        case 'getChatModels':
          return <Object?>[];
      }
      return null;
    });

    await tester.pumpWidget(const MaterialApp(
      home: FlutterChatPage(botId: 'b1'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Skill "chat-reply-style" updated'), findsOneWidget);
    // Collapsed by default: detail is hidden and legacy index boilerplate is stripped.
    expect(find.textContaining('Sharpened visual status.'), findsNothing);
    expect(find.textContaining('Adds one line to the prompt index'),
        findsNothing);

    await tester.tap(find.text('Skill "chat-reply-style" updated'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Sharpened visual status.'), findsOneWidget);
    expect(find.textContaining('Adds one line to the prompt index'),
        findsNothing);
  });
}
