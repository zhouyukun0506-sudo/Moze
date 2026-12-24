import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _chatEvents = MethodChannel('com.openmausbot.android/frontend/chat-events');

Future<void> _pushFrame(WidgetTester t, Map<String, Object?> frame) async {
  final data = const StandardMethodCodec().encodeSuccessEnvelope(frame);
  await t.binding.defaultBinaryMessenger
      .handlePlatformMessage(_chatEvents.name, data, (_) {});
  await t.pump();
}

Future<void> _pushMessage(WidgetTester t, String threadId, Map<String, Object?> row) async {
  await _pushFrame(t, <String, Object?>{
    'kind': 'message',
    'threadId': threadId,
    'message': row,
  });
}

Map<String, Object?> _rtEvent(
  String threadId,
  String turnId,
  String type,
  Map<String, Object?> fields, {
  required int globalSeq,
}) =>
    <String, Object?>{
      'kind': 'runtime',
      'seq': globalSeq,
      'event': <String, Object?>{
        'threadId': threadId,
        'turnId': turnId,
        'type': type,
        'eventId': '$turnId-$type-$globalSeq',
        ...fields,
      },
    };

void main() {
  Future<void> pumpChat(
    WidgetTester tester, {
    required String threadId,
    required List<Map<String, Object?>> Function() messages,
    required bool Function() busy,
  }) async {
    resetChatEventHubForTest();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_native, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return <String, Object?>{'mode': 'local'};
        case 'getChatDraft':
          return '';
        case 'getChatAttachmentsDraft':
          return <Object?>[];
        case 'getChatSnapshot':
          return <String, Object?>{
            'ownerName': 'Maus',
            'botId': 'local',
            'groupId': '',
            'threadId': threadId,
            'threads': [
              <String, Object?>{'threadId': threadId, 'title': 'JP Trip'},
            ],
            'messages': messages(),
            'showToolCalls': false,
            'busy': busy(),
          };
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_chatEvents, (_) async => null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1400);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_native, null);
      messenger.setMockMethodCallHandler(_chatEvents, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      resetChatEventHubForTest();
    });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      home: FlutterChatPage(threadId: threadId, botId: 'local'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
  }

  testWidgets('action row (Copy/Reply/More) stays hidden on early segments until the whole turn completes',
      (tester) async {
    const thread = 't-action-row-mid';
    const turn = 'turn-mid-1';
    var isBusy = true;
    var rows = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '你帮我找找机场有什么好吃的', 'turnId': turn},
    ];
    await pumpChat(tester, threadId: thread, messages: () => rows, busy: () => isBusy);

    var seq = 10;
    await _pushFrame(tester, _rtEvent(thread, turn, 'turn.started', const {}, globalSeq: ++seq));
    await tester.pump(const Duration(milliseconds: 50));

    // First assistant segment finishes and is persisted while the turn is still running.
    await _pushFrame(tester, _rtEvent(thread, turn, 'item.completed', {
      'itemType': 'assistant_text',
      'itemId': 'seg-a',
      'text': '嘻，这个时间点吃饭有点讲究，我查一下熬夜能吃和早起能吃的店。',
    }, globalSeq: ++seq));
    rows = [
      ...rows,
      {
        'id': 'm-a',
        'role': 'bot',
        'kind': 'text',
        'text': '嘻，这个时间点吃饭有点讲究，我查一下熬夜能吃和早起能吃的店。',
        'turnId': turn,
        'itemId': 'seg-a',
      },
    ];
    await _pushMessage(tester, thread, rows.last);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ChatMessageActionRow), findsNothing,
        reason: 'Still in turn: segment A persisted but tool phase not producing B yet');

    // Second segment starts streaming below the persisted first segment.
    await _pushFrame(tester, _rtEvent(thread, turn, 'item.started', {
      'itemType': 'tool', 'itemId': 'tool-1', 'tool': {'name': 'search'},
    }, globalSeq: ++seq));
    await _pushFrame(tester, _rtEvent(thread, turn, 'content.delta', {
      'streamKind': 'assistant_text', 'itemId': 'seg-b',
      'delta': '查到了，关西机场半夜还有好几家 24 小时营业',
    }, globalSeq: ++seq));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('查到了'), findsWidgets);
    expect(find.byType(ChatMessageActionRow), findsNothing,
        reason: 'Copy/Reply/More must not appear on segment A while segment B is still generating');

    // Completing the turn reveals the action row normally.
    isBusy = false;
    rows = [
      ...rows,
      {
        'id': 'm-b',
        'role': 'bot',
        'kind': 'text',
        'text': '查到了，关西机场半夜还有好几家 24 小时营业',
        'turnId': turn,
        'itemId': 'seg-b',
      },
    ];
    await _pushMessage(tester, thread, rows.last);
    await _pushFrame(tester, _rtEvent(thread, turn, 'turn.completed', {
      'ok': true,
      'reply': '查到了，关西机场半夜还有好几家 24 小时营业',
    }, globalSeq: ++seq));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ChatMessageActionRow), findsWidgets,
        reason: 'Once the whole turn has finished, the action row appears normally');
  });

  testWidgets('historical completed turns are not treated as in-flight when a follow-up turn starts',
      (tester) async {
    const thread = 't-action-row-prev';
    var isBusy = false;
    var rows = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '第一问', 'turnId': 't1'},
      {'id': 'm1', 'role': 'bot', 'kind': 'text', 'text': '第一轮完整回答', 'turnId': 't1'},
    ];
    await pumpChat(tester, threadId: thread, messages: () => rows, busy: () => isBusy);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(ChatMessageActionRow), findsWidgets);
  });
}
