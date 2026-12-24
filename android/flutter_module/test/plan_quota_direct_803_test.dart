import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/moze_boards_page.dart';
import 'package:openmausbot_flutter/widgets/plan_quota_panel.dart';

void main() {
  const frontCh = MethodChannel('com.openmausbot.android/frontend');
  const boardCh = MethodChannel('com.openmausbot.android/moze-board');

  final report = <String, Object?>{
    'fetchedAt': '2026-12-24T00:00:00.000Z',
    'providers': [
      {
        'id': 'codex',
        'name': 'ChatGPT',
        'driver': 'codex',
        'ok': true,
        'error': null,
        'plan': 'Plus',
        'fiveHour': {
          'available': true,
          'usedPercent': 42,
          'remainingPercent': 58,
          'resetsAt': '2026-12-24T04:00:00Z',
        },
        'weekly': {
          'available': true,
          'usedPercent': 68,
          'remainingPercent': 32,
          'resetsAt': '2026-12-28T00:00:00Z',
        },
        'extra': [],
        'models': [],
      },
      {
        'id': 'kimi-local',
        'name': 'Kimi Code',
        'driver': 'kimi',
        'ok': true,
        'error': null,
        'plan': 'Kimi Code',
        'fiveHour': {
          'available': true,
          'usedPercent': 6,
          'remainingPercent': 94,
          'resetsAt': '2026-12-24T04:00:00Z',
        },
        'weekly': {
          'available': false,
          'usedPercent': null,
          'remainingPercent': null,
          'resetsAt': null,
        },
        'extra': [
          {
            'label': 'Monthly total',
            'usedPercent': 13,
            'remainingPercent': 87,
            'resetsAt': '2027-01-22T00:00:00Z',
          }
        ],
        'models': [],
      },
    ],
  };

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(frontCh, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(boardCh, null);
  });

  testWidgets('额度面板刷新直接调 getPlanUsage(refresh:true) 接口，不走助手消息', (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(frontCh, (call) async {
      calls.add(call);
      if (call.method == 'getWidgetState') return null;
      if (call.method == 'getPlanUsage') return report;
      if (call.method == 'saveWidgetState') return null;
      return null;
    });
    final store = PlanQuotaStore();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PlanQuotaPanel(store: store))));
    await tester.pumpAndSettle();

    expect(find.textContaining('已用'), findsWidgets);
    final refreshBtn = find.byKey(const ValueKey('plan-quota-refresh'));
    expect(refreshBtn, findsOneWidget);
    await tester.tap(refreshBtn);
    await tester.pumpAndSettle();

    final gets = calls.where((c) => c.method == 'getPlanUsage').toList();
    expect(gets, isNotEmpty);
    expect(gets.last.arguments, {'refresh': true});
    expect(calls.any((c) => c.method.contains('sendChatMessage') || c.method.contains('sendPrompt')), isFalse);
    expect(calls.any((c) => c.method == 'saveWidgetState'), isTrue);
  });

  testWidgets('带 refreshPrompt 的旧 ChatGPT 看板卡刷新：直连接口 + putBlock 回写 + 不回传助手 + UI 更新', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1200);
    addTearDown(tester.view.reset);

    final frontCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(frontCh, (call) async {
      frontCalls.add(call);
      if (call.method == 'getWidgetState') return null;
      if (call.method == 'getPlanUsage') return report;
      if (call.method == 'saveWidgetState') return null;
      return null;
    });

    final legacyBlock = <String, Object?>{
      'id': 'c1',
      'type': 'usage',
      'title': 'ChatGPT',
      'version': 1,
      'updatedAt': 1700000000000,
      'content': {
        'service': 'ChatGPT',
        'badge': 'Plus',
        'meters': [
          {'label': '5h', 'percent': 1}
        ],
        'refreshPrompt': '刷新 ChatGPT 额度并更新此卡片',
      },
    };
    Map<String, Object?> currentBlock = Map<String, Object?>.from(legacyBlock);
    final boardCalls = <MethodCall>[];
    final promptCalls = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(boardCh, (call) async {
      boardCalls.add(call);
      final args = (call.arguments as Map?) ?? const {};
      Map<String, Object?> boardMap() => {
            'id': 'b1',
            'title': '额度看板',
            'revision': 2,
            'blocks': [currentBlock],
          };
      if (call.method == 'list') {
        return {
          'boards': [
            {'id': 'b1', 'title': '额度看板', 'revision': 2}
          ]
        };
      }
      if (call.method == 'get') return {'board': boardMap()};
      if (call.method == 'changes') {
        // Real server long-polls until revision advances; a never-completing
        // future models that without spinning setState loops in tests.
        return Completer<Object?>().future;
      }
      if (call.method == 'putBlock') {
        final payload = Map<String, Object?>.from(args['payload'] as Map);
        final nextContent = Map<String, Object?>.from(payload['content'] as Map);
        currentBlock = {
          ...currentBlock,
          'content': nextContent,
          'version': 2,
          'updatedAt': DateTime.parse(nextContent['updatedAt'] as String).millisecondsSinceEpoch,
        };
        return {'block': currentBlock, 'revision': 2};
      }
      return <String, Object?>{};
    });

    await tester.pumpWidget(MaterialApp(
      home: MozeBoardsPage(
        boardId: 'b1',
        renderMarkdown: (t) => Text(t),
        renderInteractive: (_) => const SizedBox.shrink(),
        onSendPrompt: (threadId, prompt) async {
          promptCalls.add(prompt);
        },
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('1% used'), findsOneWidget);
    final refreshFinder = find.byKey(const ValueKey('board-usage-refresh-c1'));
    expect(refreshFinder, findsOneWidget);
    await tester.ensureVisible(refreshFinder);
    await tester.tap(refreshFinder);
    await tester.pumpAndSettle();

    expect(promptCalls, isEmpty, reason: '刷新额度绝不能给助手发提示词');
    final gets = frontCalls.where((c) => c.method == 'getPlanUsage').toList();
    expect(gets, hasLength(1));
    expect(gets.single.arguments, {'refresh': true});

    final puts = boardCalls.where((c) => c.method == 'putBlock').toList();
    expect(puts, hasLength(1));
    final payload = Map<String, Object?>.from((puts.single.arguments as Map)['payload'] as Map);
    final content = Map<String, Object?>.from(payload['content'] as Map);
    expect(content.containsKey('refreshPrompt'), isFalse);
    expect(payload['expectedVersion'], 1);
    final meters = (content['meters'] as List).cast<Map>();
    expect(meters.any((m) => m['percent'] == 42), isTrue);
    expect(meters.any((m) => m['percent'] == 68), isTrue);

    // UI reflects the server's saved block response (read back from holder).
    expect(find.text('42% used'), findsOneWidget);
    expect(find.text('1% used'), findsNothing);
  });
}
