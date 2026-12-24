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

/// Top-level ChatMarkdown bubbles containing our answer marker '观察'.
/// Child block Markdown widgets inside _StreamingBlocks have a ChatMarkdown
/// ancestor, so counting only top-most ChatMarkdown counts rendered answer
/// bubbles — not internal paragraphs. Length != 1 means duplicate or blank.
List<String> _answerBubbles(WidgetTester t) {
  final result = <String>[];
  for (final e in find.byType(ChatMarkdown).evaluate()) {
    var nested = false;
    e.visitAncestorElements((a) {
      if (a.widget is ChatMarkdown) {
        nested = true;
        return false;
      }
      return true;
    });
    if (nested) continue;
    final w = e.widget as ChatMarkdown;
    if (w.data.contains('观察')) result.add(w.data);
  }
  return result;
}

Future<void> _pumpChat(
  WidgetTester tester, {
  required String threadId,
  required List<Map<String, Object?>> initialMessages,
  required Future<Map<String, Object?>> Function(int callIndex, int baseCount)
      onSnapshot,
  Size size = const Size(420, 1400),
}) async {
  resetChatEventHubForTest();
  final messenger = tester.binding.defaultBinaryMessenger;
  var snapshotCalls = 0;
  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'getActiveWorkspace':
        return <String, Object?>{'mode': 'local'};
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return <Object?>[];
      case 'getChatSnapshot':
        final n = ++snapshotCalls;
        final snap = await onSnapshot(n, initialMessages.length);
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': 'local',
          'groupId': '',
          'threadId': threadId,
          'threads': [
            <String, Object?>{'threadId': threadId, 'title': 'Stream test'},
          ],
          'messages': initialMessages,
          'showToolCalls': false,
          'busy': false,
          ...snap,
        };
      default:
        return null;
    }
  }

  messenger.setMockMethodCallHandler(_native, handle);
  messenger.setMockMethodCallHandler(_chatEvents, (_) async => null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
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
  testWidgets(
      '20 chunks at 120ms with 800ms tail silence: >=15 visible text states before completion, first chunk readable before chunk 3, zero blank/duplicate/remount through handoff',
      (tester) async {
    const thread = 't-801-live-20';
    const turn = 'turn-20';
    var serverMessages = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '请写长中文材料', 'turnId': 'prev', 'itemId': null},
    ];
    await _pumpChat(
      tester,
      threadId: thread,
      initialMessages: serverMessages,
      onSnapshot: (n, base) async => <String, Object?>{'messages': serverMessages},
    );

    var seq = 1000;
    await _pushFrame(
        tester, _rtEvent(thread, turn, 'turn.started', const {}, globalSeq: ++seq));
    await tester.pump(const Duration(milliseconds: 50));

    final distinctVisible = <String>{};
    var firstChunkTimeInTest = -1;
    var chunk3ArrivalFrameMs = 0;
    var elapsedMs = 0;

    void sample() {
      final bubbles = _answerBubbles(tester);
      expect(bubbles.length, 1,
          reason: 'At ${elapsedMs}ms there must be exactly one answer bubble, got $bubbles');
      final text = bubbles.single;
      expect(text.trim(), isNotEmpty, reason: 'Bubble went blank at ${elapsedMs}ms');
      expect(find.textContaining('等待回复'), findsNothing,
          reason: 'Reverted to waiting placeholder after text started');
      distinctVisible.add(text);
    }

    String expected = '';
    for (var i = 0; i < 20; i++) {
      if (i == 2) chunk3ArrivalFrameMs = elapsedMs;
      final delta = '第${i + 1}节观察记录，内容逐段稳定增长。';
      expected += delta;
      seq++;
      await _pushFrame(
          tester,
          _rtEvent(thread, turn, 'content.delta', <String, Object?>{
            'itemId': 'item-main',
            'streamKind': 'assistant_text',
            'delta': delta,
          }, globalSeq: seq));
      // Simulate the real 120ms cadence; sample intermediate frames every 40ms.
      for (var step = 0; step < 3; step++) {
        await tester.pump(const Duration(milliseconds: 40));
        elapsedMs += 40;
        if (firstChunkTimeInTest < 0) firstChunkTimeInTest = elapsedMs;
        sample();
      }
    }

    expect(distinctVisible.length, greaterThanOrEqualTo(15),
        reason: 'Expected >=15 distinct visible text states before completion, got ${distinctVisible.length}');
    expect(firstChunkTimeInTest, lessThan(chunk3ArrivalFrameMs),
        reason: 'First chunk must be readable before the 3rd chunk arrives');

    // Element identity of top-level ChatMarkdown and tail ChatMarkdown before completion.
    final mdElementBefore = find
        .byWidgetPredicate((w) => w is ChatMarkdown && w.data.contains('观察'))
        .evaluate()
        .first;
    final tailFinder = find.byKey(const ValueKey('md-tail'));
    final tailElementBefore = tester.element(tailFinder);

    // 800ms tail silence before item.completed (still visible throughout).
    await tester.pump(const Duration(milliseconds: 800));
    elapsedMs += 800;
    sample();
    expect(_answerBubbles(tester).single, expected);

    // item.completed arrives; do NOT deliver persisted SSE row yet, and make
    // background snapshot slow (600ms) and stale. Bubble must not vanish.
    seq++;
    await _pushFrame(
        tester,
        _rtEvent(thread, turn, 'item.completed', <String, Object?>{
          'itemType': 'assistant_text',
          'itemId': 'item-main',
          'text': expected,
        }, globalSeq: seq));
    await tester.pump();
    sample();

    seq++;
    await _pushFrame(
        tester,
        _rtEvent(thread, turn, 'turn.completed', <String, Object?>{
          'ok': true,
          'reply': expected,
        }, globalSeq: seq));
    // Sample continuously through the 2.4s window of turn.completed, background
    // _load, and delayed history response.
    final textStatesAtTurnCompleted = <String>{};
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      final bubbles = _answerBubbles(tester);
      expect(bubbles.length, 1,
          reason: 'Blank/duplicate at turn.completed+${(i + 1) * 50}ms: $bubbles');
      expect(bubbles.single, expected);
      textStatesAtTurnCompleted.add(bubbles.single);
      // Never unmounted the top-level ChatMarkdown or tail subtree.
      final currentMd = find
          .byWidgetPredicate((w) => w is ChatMarkdown && w.data.contains('观察'))
          .evaluate()
          .first;
      expect(identical(mdElementBefore, currentMd), isTrue,
          reason: 'Top-level ChatMarkdown element remounted after turn.completed');
      final tailNow = tester.element(tailFinder);
      expect(identical(tailElementBefore, tailNow), isTrue,
          reason: 'Tail markdown subtree remounted after turn.completed');
    }

    // Now deliver the persisted SSE message row with exact itemId. Handoff must
    // keep exactly one bubble, keep text, and NOT unmount markdown elements.
    serverMessages = <Map<String, Object?>>[
      ...serverMessages,
      {
        'id': 'm-persisted-1',
        'role': 'bot',
        'kind': 'text',
        'turnId': turn,
        'itemId': 'item-main',
        'text': expected,
        'turnSucceeded': true,
      },
    ];
    await _pushMessage(tester, thread, serverMessages.last);
    await tester.pump(const Duration(milliseconds: 100));
    final afterHandoffBubbles = _answerBubbles(tester);
    expect(afterHandoffBubbles.length, 1);
    expect(afterHandoffBubbles.single, expected);

    final mdElementAfter = find
        .byWidgetPredicate((w) => w is ChatMarkdown && w.data.contains('观察'))
        .evaluate()
        .first;
    expect(identical(mdElementBefore, mdElementAfter), isTrue,
        reason: 'Live row -> persisted row handoff remounted ChatMarkdown!');

    // Pump past post-turn timer so background _load completes too.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(_answerBubbles(tester).length, 1);
    expect(_answerBubbles(tester).single, expected);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'injected 2s delayed and stale history snapshots never blank, duplicate or replay the answer',
      (tester) async {
    const thread = 't-801-live-2s';
    const turn = 'turn-2s';
    final baseUser = <String, Object?>{
      'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '先问一个问题', 'turnId': 'prev',
    };
    var fullText = '';
    await _pumpChat(
      tester,
      threadId: thread,
      initialMessages: <Map<String, Object?>>[baseUser],
      onSnapshot: (callIndex, base) async {
        if (callIndex == 1) {
          return <String, Object?>{
            'messages': [baseUser],
          };
        }
        // Injected 2s delay AND stale snapshot that lacks the SSE-committed row!
        await Future<void>.delayed(const Duration(seconds: 2));
        return <String, Object?>{
          'messages': [
            baseUser,
            {
              'id': 'digest-late',
              'role': 'bot',
              'kind': 'digest',
              'text': '[digest] 运行摘要',
            },
          ],
        };
      },
    );

    var seq = 10;
    await _pushFrame(
        tester, _rtEvent(thread, turn, 'turn.started', const {}, globalSeq: ++seq));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      fullText += '第${i + 1}段观察文字。';
      await _pushFrame(tester, _rtEvent(thread, turn, 'content.delta', {
        'streamKind': 'assistant_text',
        'itemId': 'im-2s',
        'delta': '第${i + 1}段观察文字。',
      }, globalSeq: ++seq));
      await tester.pump(const Duration(milliseconds: 60));
      expect(_answerBubbles(tester), [fullText]);
    }

    // Persisted row arrives via SSE immediately and is upserted in place.
    final persisted = <String, Object?>{
      'id': 'm-sse-persisted',
      'role': 'bot',
      'kind': 'text',
      'turnId': turn,
      'itemId': 'im-2s',
      'text': fullText,
      'turnSucceeded': true,
    };
    await _pushMessage(tester, thread, persisted);
    await tester.pump();
    expect(_answerBubbles(tester), [fullText]);

    await _pushFrame(tester, _rtEvent(thread, turn, 'turn.completed', {
      'ok': true,
      'reply': fullText,
    }, globalSeq: ++seq));

    // Pump 5 seconds of fake time (covers 180ms timer + multiple 2s delayed stale
    // snapshots). On EVERY frame the answer must appear exactly once.
    var checks = 0;
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      final b = _answerBubbles(tester);
      expect(b.length, 1, reason: 'Stale delayed snapshot broke visibility at ${i * 50}ms: $b');
      expect(b.single, fullText);
      checks++;
    }
    expect(checks, 100);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'cancelled / stopped turn with ok:false keeps partial text visible and never flashes blank',
      (tester) async {
    const thread = 't-801-live-stop';
    const turn = 'turn-stop';
    final user = <String, Object?>{
      'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '讲个长故事', 'turnId': 'prev',
    };
    await _pumpChat(
      tester,
      threadId: thread,
      initialMessages: [user],
      onSnapshot: (n, b) async => <String, Object?>{'messages': [user]},
    );
    var seq = 1;
    await _pushFrame(
        tester, _rtEvent(thread, turn, 'turn.started', const {}, globalSeq: ++seq));
    await tester.pump();
    await _pushFrame(tester, _rtEvent(thread, turn, 'content.delta', {
      'streamKind': 'assistant_text',
      'delta': '故事讲到一半观察到这里，',
    }, globalSeq: ++seq));
    await tester.pump(const Duration(milliseconds: 60));
    expect(_answerBubbles(tester), ['故事讲到一半观察到这里，']);

    await _pushFrame(tester, _rtEvent(thread, turn, 'turn.completed', {
      'ok': false,
      'stopReason': 'cancelled',
    }, globalSeq: ++seq));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      final b = _answerBubbles(tester);
      expect(b.length, 1, reason: 'Partial text vanished after stop: $b');
      expect(b.single, contains('故事讲到一半观察到这里'));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'up-scrolled reading position anchor drift stays <=2 logical pixels while answer streams',
      (tester) async {
    const thread = 't-801-live-scroll';
    const turn = 'turn-scroll';
    final history = <Map<String, Object?>>[
      for (var i = 0; i < 60; i++)
        {
          'id': 'h$i',
          'role': i.isEven ? 'user' : 'bot',
          'kind': 'text',
          'text': '第$i条历史锚点记录内容，用来确认阅读位置保持稳定。',
          'turnId': 'old-$i',
        },
    ];
    await _pumpChat(
      tester,
      threadId: thread,
      initialMessages: history,
      size: const Size(420, 700),
      onSnapshot: (n, b) async => <String, Object?>{'messages': history},
    );

    // Scroll up into history away from the bottom (offset 0 is bottom in reverse:true).
    final scrollableFinder = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    tester.state<ScrollableState>(scrollableFinder).position.jumpTo(900);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    // Find a historical text marker currently on screen and track its y position.
    String? trackedText;
    double? beforeTop;
    for (var i = 0; i < 60; i++) {
      final txt = '第$i条历史锚点记录内容，用来确认阅读位置保持稳定。';
      final f = find.textContaining(txt, findRichText: true);
      if (f.evaluate().isEmpty) continue;
      final top = tester.getTopLeft(f.first).dy;
      if (top > 140 && top < 500) {
        trackedText = txt;
        beforeTop = top;
        break;
      }
    }
    expect(trackedText, isNotNull, reason: 'Should find an on-screen historical row to anchor on');
    final anchorFinder = find.textContaining(trackedText!, findRichText: true).first;

    var seq = 1;
    await _pushFrame(
        tester, _rtEvent(thread, turn, 'turn.started', const {}, globalSeq: ++seq));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await _pushFrame(tester, _rtEvent(thread, turn, 'content.delta', {
        'streamKind': 'assistant_text',
        'delta': '第${i + 1}段新回复观察增量，长度大约二十个汉字左右。\n\n',
      }, globalSeq: ++seq));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump();
    }
    final afterTop = tester.getTopLeft(anchorFinder).dy;
    expect((afterTop - beforeTop!).abs(), lessThanOrEqualTo(2.0),
        reason: 'Anchor drifted by ${(afterTop - beforeTop).abs()}px (limit <=2px)');
    expect(tester.takeException(), isNull);
  });
}
