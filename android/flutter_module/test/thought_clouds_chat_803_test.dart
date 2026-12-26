import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/thought_clouds.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _chatEvents = MethodChannel('com.openmausbot.android/frontend/chat-events');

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

Future<void> _pushFrame(WidgetTester t, Map<String, Object?> frame) async {
  final data = const StandardMethodCodec().encodeSuccessEnvelope(frame);
  await t.binding.defaultBinaryMessenger
      .handlePlatformMessage(_chatEvents.name, data, (_) {});
  await t.pump();
}

void main() {
  Future<void> mountChat(
    WidgetTester tester, {
    required String threadId,
    required List<Map<String, Object?>> Function() messages,
    required bool Function() busy,
    bool initialHasMore = false,
    List<Map<String, Object?>> Function(String before)? onLoadBefore,
    List<MethodCall>? nativeCalls,
  }) async {
    resetChatEventHubForTest();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_native, (call) async {
      nativeCalls?.add(call);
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
            'hasMore': initialHasMore,
            'showToolCalls': false,
            'busy': busy(),
          };
        case 'loadChatMessages':
          final args = (call.arguments as Map?) ?? const {};
          final before = '${args['before'] ?? ''}';
          if (before.isNotEmpty && onLoadBefore != null) {
            final older = onLoadBefore(before);
            return <String, Object?>{
              'messages': older,
              'hasMore': false,
            };
          }
          return <String, Object?>{
            'messages': messages(),
            'hasMore': initialHasMore,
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
      locale: const Locale('zh'),
      supportedLocales: const <Locale>[Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(platform: TargetPlatform.android),
      home: FlutterChatPage(threadId: threadId, botId: 'local'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
  }

  testWidgets(
      'same-turn intermediate segments fold into thought clouds, converge on completion and expand on tap',
      (tester) async {
    const thread = 't-cloud-fold';
    const turn = 'turn-cloud-1';
    const segA = '我先对比一下关西机场 T1 和 T2 的深夜餐厅营业时间表。';
    const segB = '查到了，关西机场半夜还有好几家 24 小时营业的店，全在你酒店旁边。';
    var isBusy = true;
    var rows = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '机场有什么吃的', 'turnId': turn},
      {'id': 'a1', 'role': 'bot', 'kind': 'text', 'text': segA, 'turnId': turn, 'itemId': 'item-a'},
    ];

    await mountChat(tester,
        threadId: thread, messages: () => rows, busy: () => isBusy);
    var seq = 20;
    await _pushFrame(
        tester, _rtEvent(thread, turn, 'turn.started', const {}, globalSeq: ++seq));
    rows = [
      ...rows,
      {
        'id': 'a2',
        'role': 'bot',
        'kind': 'text',
        'text': segB,
        'turnId': turn,
        'itemId': 'item-b',
      },
    ];
    await _pushFrame(tester, _rtEvent(thread, turn, 'item.completed', {
      'itemType': 'assistant_text',
      'itemId': 'item-b',
      'text': segB,
    }, globalSeq: ++seq));
    await _pushFrame(tester, <String, Object?>{'kind': 'thread', 'threadId': thread});
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(ThoughtCloudCluster), findsOneWidget,
        reason: 'multi-segment same-turn output must render a ThoughtCloudCluster');
    expect(find.text(segB), findsOneWidget,
        reason: 'latest segment stays visible as normal text');
    expect(find.text(segA), findsNothing,
        reason: 'earlier process segment is folded into a cloudlet gist');

    // Completing the turn converges into a quiet summary chip.
    isBusy = false;
    await _pushFrame(tester, _rtEvent(thread, turn, 'turn.completed', {
      'ok': true,
      'reply': segB,
    }, globalSeq: ++seq));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byKey(const ValueKey('cluster-quiet-chip')), findsOneWidget,
        reason: 'completed turn must collapse to a quiet summary chip');
    expect(find.textContaining('想了一会儿'), findsWidgets);
    expect(find.text(segB), findsOneWidget);
    expect(find.byType(ChatMessageActionRow), findsWidgets);

    // Expanding the quiet chip and tapping a cloudlet reveals its original detail.
    await tester.tap(find.byKey(const ValueKey('cluster-quiet-chip')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    final cloudletFinder = find.byWidgetPredicate(
      (w) => w.key.toString().contains('cloudlet-tc-'),
    );
    expect(cloudletFinder, findsWidgets);
    await tester.tap(cloudletFinder.first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(segA), findsOneWidget,
        reason: 'tapping the cloudlet must reveal the full original segment');
  });

  testWidgets(
      'persisted message reasoning renders as a quiet cloud chip instead of the old Thought process card',
      (tester) async {
    const thread = 't-cloud-reasoning';
    const reasoning =
        '用户想了解行程安排。\n先核对抵达航站楼和时间窗，确认是否赶得上末班交通。\n再检查酒店周边 24 小时营业的餐饮，避开海鲜。\n最后给出简洁可执行的两三条建议。';
    await mountChat(tester, threadId: thread, messages: () => [
          {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '你能干啥'},
          {
            'id': 'a1',
            'role': 'bot',
            'kind': 'text',
            'text': '在。',
            'reasoning': reasoning,
            'reasoningMs': 3800,
          },
        ], busy: () => false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(ThinkingBrainCapsule), findsNothing,
        reason: 'old Thought process card must be replaced by the cloud chip');
    expect(find.textContaining('已思考'), findsNothing);
    expect(find.textContaining('想了一会儿 · 4 个小念头'), findsOneWidget);
    expect(find.text('在。'), findsOneWidget);
    expect(find.textContaining('先核对抵达航站楼和时间窗'), findsNothing,
        reason: 'cloudlets show short gists only until expanded');

    // Expanding the quiet chip reveals cloudlets; tapping one shows its detail.
    await tester.tap(find.byKey(const ValueKey('cluster-quiet-chip')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    final cloudlets = find.byWidgetPredicate(
        (w) => w.key.toString().contains('cloudlet-reason-a1-thought-'));
    expect(cloudlets, findsNWidgets(4));
    expect(find.textContaining('核对抵达航站楼和时间窗'), findsOneWidget,
        reason: 'cloudlet shows the cleaned short gist');
    expect(find.textContaining('确认是否赶得上末班交通'), findsNothing,
        reason: 'collapsed cloudlets show the short gist only');
    await tester.tap(find.textContaining('核对抵达航站楼').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('确认是否赶得上末班交通'), findsOneWidget,
        reason: 'tapping a cloudlet reveals its full detail excerpt');
  });

  testWidgets('english reasoning gists drop meta lead-ins and never cut mid-word',
      (tester) async {
    const thread = 't-cloud-en-reasoning';
    const reasoning = 'The user says hello.\n'
        'Let me read the system prompt and persona.\n'
        'I think a concise greeting works.\n'
        'Also note the UI has quick action cards.';
    await mountChat(tester, threadId: thread, messages: () => [
          {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '你好'},
          {
            'id': 'a1',
            'role': 'bot',
            'kind': 'text',
            'text': '你好，我在。',
            'reasoning': reasoning,
            'reasoningMs': 2100,
          },
        ], busy: () => false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('想了一会儿 · 4 个小念头'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cluster-quiet-chip')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('Hello'), findsOneWidget);
    expect(find.textContaining('Read system prompt'), findsOneWidget);
    expect(find.textContaining('Concise greeting'), findsOneWidget);
    expect(find.textContaining('UI quick action'), findsOneWidget);
    expect(find.textContaining('The user say'), findsNothing);
    expect(find.textContaining('Let me read'), findsNothing);
    expect(find.textContaining('Also note th'), findsNothing);
    expect(find.textContaining('I think a co'), findsNothing);
  });

  testWidgets('untagged independent assistant messages are never folded together',
      (tester) async {
    const thread = 't-cloud-untagged';
    const first = '第一条独立回复，没有回合编号。';
    const second = '第二条独立回复，也不应该被折叠。';
    await mountChat(tester, threadId: thread, messages: () => [
          {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '连续两句'},
          {'id': 'm1', 'role': 'bot', 'kind': 'text', 'text': first},
          {'id': 'm2', 'role': 'bot', 'kind': 'text', 'text': second},
        ], busy: () => false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(ThoughtCloudCluster), findsNothing);
    expect(find.text(first), findsOneWidget);
    expect(find.text(second), findsOneWidget);
  });

  testWidgets('hidden tool noise stays out of transcript while turn error stays visible',
      (tester) async {
    const thread = 't-cloud-noise';
    await mountChat(tester, threadId: thread, messages: () => [
          {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '查文档'},
          {
            'id': 'tn1',
            'role': 'bot',
            'kind': 'tool',
            'tool': {'name': 'Bash', 'ok': true},
            'text': 'Same call repeated 5x — tool: Bash — it may be stuck',
          },
          {
            'id': 'tn2',
            'role': 'bot',
            'kind': 'tool',
            'tool': {'name': 'mcp__android-device__browser_find', 'ok': false},
            'text': 'mcp__android-device__browser_find failed',
          },
          {'id': 'err1', 'role': 'bot', 'kind': 'text', 'text': 'error: 模型服务暂时不可用'},
          {'id': 'ans1', 'role': 'bot', 'kind': 'text', 'text': '我改用公开接口查到了结果。'},
        ], busy: () => false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('Same call repeated'), findsNothing);
    expect(find.textContaining('mcp__android-device__browser_find'), findsNothing);
    expect(find.textContaining('error: 模型服务暂时不可用'), findsWidgets);
  });

  testWidgets(
      'scrolling near visual top loads older page via cursor and snapshot refresh preserves it',
      (tester) async {
    const thread = 't-history-page';
    List<Map<String, Object?>> makeRange(int start, int end) => [
          for (var i = start; i < end; i++)
            {
              'id': 'm$i',
              'role': i.isEven ? 'user' : 'bot',
              'kind': 'text',
              'text': '历史消息第 $i 号内容足够长用来撑开列表高度以便滚动加载更早页',
              'createdAt': 1760000000000 + i * 1000,
            }
        ];
    final nativeCalls = <MethodCall>[];
    final tailWindow = makeRange(40, 120);
    await mountChat(
      tester,
      threadId: thread,
      messages: () => tailWindow,
      busy: () => false,
      initialHasMore: true,
      onLoadBefore: (before) => makeRange(0, 40),
      nativeCalls: nativeCalls,
    );
    await tester.pump(const Duration(milliseconds: 200));

    final listFinder = find.byKey(const ValueKey('transcript:t-history-page'));
    expect(listFinder, findsOneWidget);
    final scroll = tester.widget<ListView>(listFinder).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
      final beforeCalls = nativeCalls
          .where((c) =>
              c.method == 'loadChatMessages' &&
              '${(c.arguments as Map?)?['before'] ?? ''}' == 'm40')
          .length;
      if (beforeCalls > 0) break;
      await tester.drag(listFinder, const Offset(0, 300));
    }
    await tester.pump(const Duration(milliseconds: 300));

    final cursorCalls = nativeCalls
        .where((c) =>
            c.method == 'loadChatMessages' &&
            '${(c.arguments as Map?)?['before'] ?? ''}' == 'm40')
        .toList();
    expect(cursorCalls, isNotEmpty,
        reason: 'reaching near the top with hasMore=true must request loadChatMessages(before: m40)');

    scroll.jumpTo(math.max(0, scroll.position.maxScrollExtent - 200));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('历史消息第 5 号'), findsWidgets,
        reason: 'older page rows from m0..m39 must be prepended and rendered');

    // Refresh the snapshot with the same tail window; older prefix m0..m39 must survive.
    await _pushFrame(tester, <String, Object?>{
      'kind': 'thread',
      'threadId': thread,
    });
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    scroll.jumpTo(math.max(0, scroll.position.maxScrollExtent - 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('历史消息第 5 号'), findsWidgets,
        reason: 'snapshot refresh must not wipe the already loaded older prefix');
  });

  testWidgets('hasMore=false never triggers older-history load', (tester) async {
    const thread = 't-history-nomore';
    final nativeCalls = <MethodCall>[];
    await mountChat(
      tester,
      threadId: thread,
      messages: () => [
        for (var i = 0; i < 40; i++)
          {
            'id': 'n$i',
            'role': i.isEven ? 'user' : 'bot',
            'kind': 'text',
            'text': '短消息 $i，列表高度有限也需要检查不会误触发分页请求',
          }
      ],
      busy: () => false,
      initialHasMore: false,
      nativeCalls: nativeCalls,
    );
    await tester.pump(const Duration(milliseconds: 200));
    final listFinder = find.byKey(const ValueKey('transcript:t-history-nomore'));
    final scroll = tester.widget<ListView>(listFinder).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.drag(listFinder, const Offset(0, 300));
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      nativeCalls.where((c) => c.method == 'loadChatMessages').toList(),
      isEmpty,
      reason: 'hasMore=false must not call loadChatMessages for older pages',
    );
  });

  testWidgets(
      'scaffold leaks and tiny numeric fragments are filtered and cloud converges once reply text starts',
      (tester) async {
    const thread = 't-cloud-filter';
    await mountChat(
      tester,
      threadId: thread,
      messages: () => [
        {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '展示所有 iui'},
        {
          'id': 'a1',
          'role': 'bot',
          'kind': 'text',
          'turnId': 'turn-f1',
          'streaming': true,
          'reasoning': '1.\nUse\nAGENTS system says something internal\nToken budget check\nBig v2 answer\n整理一组交互式组件示例并按用途分组',
          'text': '给你一套 Intelligence UI 全类型展示，按用途分组。',
        },
      ],
      busy: () => true,
    );
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('AGENTS system say…'), findsNothing);
    expect(find.text('Token budget…'), findsNothing);
    expect(find.text('Use…'), findsNothing);
    expect(find.text('Big v2 answer…'), findsNothing);
    // Reply text is already streaming, so the cloud must be converged to a single quiet chip.
    expect(find.byKey(const ValueKey('cluster-quiet-chip')), findsOneWidget);
    expect(find.byKey(const ValueKey('live-tail-thinking-cloud')), findsNothing);
    expect(find.textContaining('给你一套 Intelligence UI 全类型展示'), findsOneWidget);
  });
}
