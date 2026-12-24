import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/v070_schedule_view.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';
import 'package:openmausbot_flutter/features/v081/delta_panels_801.dart';
import 'package:openmausbot_flutter/features/v082/plan_partial_adopt_802.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_store_803.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

const _ch = MethodChannel('com.openmausbot.android/frontend');

Widget wrapZh(Widget home) => MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

void main() {
  final stateStore = <String, Map<String, Object?>>{};

  setUp(() async {
    stateStore.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, (call) async {
      final args = call.arguments is Map ? call.arguments as Map : const {};
      if (call.method == 'getWidgetState') {
        return stateStore[args['key'] as String];
      }
      if (call.method == 'saveWidgetState') {
        stateStore[args['key'] as String] =
            Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, null);
  });

  const leftPlan =
      '北京出行方案 A\n出发：09:00\n到达：11:30\n费用：500元\n交通：高铁二等座\n住宿：虹桥酒店\n冲突：周末人多需早订';
  const rightPlan =
      '北京出行方案 B\n出发：10:30\n到达：12:45\n费用：620元\n交通：飞机经济舱\n住宿：国贸酒店\n冲突：周末人多需早订';

  test('mozeBuildPartialPlanAdopt 只采纳 2/5 项：不含未选改动，保留 A 原文与备注', () {
    final analysis = analyzePlanCompare(leftPlan, rightPlan, zh: true);
    expect(analysis.changedFields.length, 5);
    expect(analysis.equalFields.length, 1);

    final res = mozeBuildPartialPlanAdopt(
      left: leftPlan,
      right: rightPlan,
      selectedKeys: {'费用', '出发'},
      zh: true,
    );
    expect(res.selectedCount, 2);
    expect(res.totalChanged, 5);
    expect(res.unselectedCount, 3);
    expect(res.newPlanText, contains('出发：10:30'));
    expect(res.newPlanText, contains('费用：620元'));
    // 未勾选的三项必须保留 A 值，B 值绝不混入
    expect(res.newPlanText, contains('到达：11:30'));
    expect(res.newPlanText, contains('交通：高铁二等座'));
    expect(res.newPlanText, contains('住宿：虹桥酒店'));
    expect(res.newPlanText, isNot(contains('12:45')));
    expect(res.newPlanText, isNot(contains('飞机经济舱')));
    expect(res.newPlanText, isNot(contains('国贸酒店')));
    expect(res.newPlanText, contains('北京出行方案 A'));
    expect(res.diffSummary, contains('差异摘要（只采纳 2/5 项变化）'));
    expect(res.diffSummary, contains('未采纳 3 项变化'));
  });

  testWidgets('字段对照：未变化默认收起，勾选 2/5 确认后写 compare-adopt；取消零写入', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1000);
    addTearDown(tester.view.reset);

    final calls = <List<String>>[];
    var allowWrite = true;

    await tester.pumpWidget(wrapZh(Scaffold(
      body: SingleChildScrollView(
        child: PlanCompareDetailView(
          left: leftPlan,
          right: rightPlan,
          onAdoptToDraft: (_, __) {},
          onAdoptPartial: (text, diff) async {
            if (!allowWrite) return false;
            calls.add([text, diff]);
            return true;
          },
        ),
      ),
    )));
    await tester.pumpAndSettle();

    // 未变化项默认收起
    expect(find.textContaining('相同 1 项（点击展开）'), findsOneWidget);
    expect(find.byKey(const ValueKey('compare-field-equal-冲突')), findsNothing);

    // 默认全选 5 项 -> 取消勾选 3 项后 2/5
    for (final k in ['到达', '交通', '住宿']) {
      final cb = find.byKey(ValueKey('plan-partial-check-$k'));
      await tester.ensureVisible(cb);
      await tester.tap(cb);
      await tester.pump();
    }
    expect(find.text('已勾选 2/5 项变化'), findsOneWidget);

    // 第一次：打开确认后点「取消」——不写入、无成功回执
    await tester.tap(find.byKey(const ValueKey('plan-partial-adopt-open')));
    await tester.pumpAndSettle();
    expect(find.text('只采纳 2/5 项'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('plan-partial-adopt-cancel')));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(
        find.byKey(const ValueKey('plan-partial-adopt-receipt')), findsNothing);

    // 第二次：确认只采纳 2/5 项 -> 回调收到的新方案不含未选改动，显示确认回执
    await tester.tap(find.byKey(const ValueKey('plan-partial-adopt-open')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('plan-partial-adopt-confirm')));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(calls.single[0], contains('出发：10:30'));
    expect(calls.single[0], contains('费用：620元'));
    expect(calls.single[0], isNot(contains('飞机经济舱')));
    expect(calls.single[1], contains('只采纳 2/5 项变化'));
    expect(find.byKey(const ValueKey('plan-partial-adopt-receipt')),
        findsOneWidget);
    expect(find.textContaining('compare-adopt'), findsWidgets);

    // 若下游写入对话框被用户取消（回调 false），绝不显示成功回执
    allowWrite = false;
    await tester.tap(find.byKey(const ValueKey('plan-partial-adopt-open')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('plan-partial-adopt-confirm')));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(
        find.byKey(const ValueKey('plan-partial-adopt-receipt')), findsNothing);
    expect(find.byKey(const ValueKey('plan-partial-adopt-cancelled')),
        findsOneWidget);
  });

  testWidgets('确认后的安排卡：时间/地点/费用分列且未知留空，卡片上提供「把这项带到安排」', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(560, 1000);
    addTearDown(tester.view.reset);

    // 只写入了费用与开始时间，地点未知 -> 地点列必须留空
    final snap = MozePlanArrangeSnapshot(
      draft: MozeActionDraft(
        id: 'a1',
        workspace: 'local',
        rawText: '费用核对',
        receivedAtMs: 100000,
        tzOffsetMinutes: 480,
        title: '费用核对',
        startAtMs: DateTime(2026, 12, 25, 14, 30).millisecondsSinceEpoch,
        location: null,
        forbidAutoSend: true,
      ),
      customFields: const {'费用': '1200元'},
    );
    stateStore['moze_plan_arrange_v1_local'] = snap.toJson();

    await tester.pumpWidget(wrapZh(Scaffold(
      body: SingleChildScrollView(
        child: PlanCompareDetailView(left: leftPlan, right: rightPlan),
      ),
    )));
    await tester.pumpAndSettle();

    expect(
        find.byKey(const ValueKey('plan-arrange-saved-card')), findsOneWidget);
    expect(find.text('把这项带到安排'), findsWidgets);
    expect(
        find.byKey(const ValueKey('plan-arrange-card-bring')), findsOneWidget);
    final locWidget = tester.widget<Text>(
        find.byKey(const ValueKey('plan-arrange-location-value')));
    final timeWidget = tester
        .widget<Text>(find.byKey(const ValueKey('plan-arrange-time-value')));
    final costWidget = tester
        .widget<Text>(find.byKey(const ValueKey('plan-arrange-cost-value')));
    expect(locWidget.data, isEmpty, reason: '地点未知留空，不编“未知/待定”');
    expect(timeWidget.data, contains('14:30'));
    expect(costWidget.data, '1200元');
  });

  testWidgets('真实聊天页选段安排：预演取消零写入、确认后消息下持久回执（无 SnackBar）、撤销与查看真实生效', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);

    const ws = 'local';
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded(ws);
    final draftStore = ActionDraftStore.shared;
    await draftStore.ensureLoaded();
    for (final d in draftStore.forWorkspace(ws).toList()) {
      await draftStore.deleteDraft(d.draftId);
    }
    await store.upsertTodo(
        ws,
        MozeLocalTodo(
          id: 'preexisting-todo-keep',
          workspace: ws,
          title: '原有待办必须保留',
          createdAtMs: 1,
          notes: '',
          status: 'active',
        ));

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, (call) async {
      final args = call.arguments is Map ? call.arguments as Map : const {};
      if (call.method == 'getWidgetState')
        return stateStore[args['key'] as String];
      if (call.method == 'saveWidgetState') {
        stateStore[args['key'] as String] =
            Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
      if (call.method == 'getChatSnapshot') {
        return {
          'threadId': 'a',
          'botId': 'bot',
          'ownerName': '助手',
          'model': '合成',
          'threads': [
            {'threadId': 'a', 'title': '核对'}
          ],
          'messages': [
            {
              'id': 'm-b3-1',
              'role': 'assistant',
              'text': '结论：周五前把报价核对结论发给李经理，其余事项按原计划推进。',
              'createdAtMs': 1000,
            }
          ],
          'busy': false,
        };
      }
      if (call.method == 'getChatDraft') return '';
      if (call.method == 'getChatAttachmentsDraft') return const [];
      if (call.method == 'v070TakePendingShare') return {'events': <Object?>[]};
      return null;
    });

    await tester
        .pumpWidget(wrapZh(const FlutterChatPage(botId: 'bot', threadId: 'a')));
    await tester.pumpAndSettle();

    final mds = tester
        .widgetList<ChatMarkdown>(find.byType(ChatMarkdown))
        .where((w) => w.onScheduleAsk != null)
        .toList();
    expect(mds, isNotEmpty, reason: '消息正文挂载了真实 onScheduleAsk 选段安排回调');

    // 第一次：打开预演后取消 -> 零外部写入、零回执条、原事项不变
    mds.first.onScheduleAsk!('把报价核对结论发给李经理',
        rangeStart: 3, rangeEnd: 16, sourceText: mds.first.data);
    await tester.pumpAndSettle();
    expect(find.text('把选段安排为待办'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('action-draft-preview-cancel')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(store.todosFor(ws).any((t) => t.title.contains('报价核对结论')), isFalse);
    expect(find.textContaining('已更新 '), findsNothing);

    // 第二次：真实确认 -> 持久化到宿主键值存储，原消息下方出现内联回执，绝不弹 SnackBar
    mds.first.onScheduleAsk!('把报价核对结论发给李经理',
        rangeStart: 3, rangeEnd: 16, sourceText: mds.first.data);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('action-draft-preview-confirm')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsNothing, reason: '内联回执取代 10 秒 SnackBar');

    final drafts = draftStore.forSourceMessage(ws, 'm-b3-1');
    expect(drafts, isNotEmpty, reason: '回执绑定来源消息 m-b3-1');
    final d0 = drafts.first;
    expect(d0.sourceRangeStart, 3);
    expect(d0.sourceRangeEnd, 16);
    expect(d0.state.name, 'succeeded');

    // 独立回读宿主持久化 Map（不是内存列表）
    final persisted = stateStore[MozeAssistant700Store.storageKey(ws)];
    final pTodos = (persisted?['todos'] as List).cast<Map>();
    expect(pTodos.any((t) => t['id'] == 'preexisting-todo-keep'), isTrue);
    expect(pTodos.any((t) => (t['notes'] as String).contains('[moze-draft:${d0.draftId}]')), isTrue);

    expect(find.byKey(ValueKey('action-draft-strip-host-${d0.draftId}')), findsOneWidget);
    expect(find.byKey(ValueKey('action-draft-receipt-view')), findsNothing);
    expect(find.byKey(ValueKey('action-draft-receipt-undo-${d0.draftId}')), findsOneWidget);
    expect(find.byKey(ValueKey('action-draft-receipt-open-${d0.draftId}')), findsOneWidget);

    // 撤销：只删本次新建项，原事项不动，落盘 Map 回读一致，撤销后不再提供撤销按钮
    await tester.tap(find.byKey(ValueKey('action-draft-receipt-undo-${d0.draftId}')));
    await tester.pumpAndSettle();
    final pTodosAfter = ((stateStore[MozeAssistant700Store.storageKey(ws)]?['todos']) as List).cast<Map>();
    expect(pTodosAfter.any((t) => t['id'] == 'preexisting-todo-keep'), isTrue);
    expect(pTodosAfter.any((t) => (t['notes'] as String).contains('[moze-draft:${d0.draftId}]')), isFalse);
    expect(find.byKey(ValueKey('action-draft-receipt-undo-${d0.draftId}')), findsNothing);

    // 再建一条并点「查看事项」打开对应安排页
    mds.first.onScheduleAsk!('把报价核对结论发给李经理', rangeStart: 3, rangeEnd: 16);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('action-draft-preview-confirm')));
    await tester.pumpAndSettle();
    final d1 = draftStore.forSourceMessage(ws, 'm-b3-1').firstWhere((d) => d.draftId != d0.draftId);
    expect(find.byKey(ValueKey('action-draft-receipt-open-${d1.draftId}')), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('action-draft-receipt-open-${d1.draftId}')));
    await tester.pumpAndSettle();
    expect(find.byType(MozeV070SchedulePage), findsOneWidget);
    Navigator.of(tester.element(find.byType(MozeV070SchedulePage))).pop();
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
    for (final item in store.todosFor(ws)) {
      if (item.title.contains('报价核对结论') || item.id == 'preexisting-todo-keep') {
        await store.removeTodo(ws, item.id);
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    for (final d in draftStore.forWorkspace(ws).toList()) {
      await draftStore.deleteDraft(d.draftId);
    }
    expect(store.todosFor(ws).any((x) => x.id == 'preexisting-todo-keep'), isFalse);
  });
}
