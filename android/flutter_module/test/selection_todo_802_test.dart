import 'package:material_ui/material_ui.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v081/carry_ask_801.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v082/selection_todo_802.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

Widget _wrap(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: SizedBox(width: 600, child: child)),
    );

void main() {
  final nowMs = DateTime(2026, 12, 23, 10, 0).millisecondsSinceEpoch; // 周三
  final tz = DateTime.now().timeZoneOffset.inMinutes;

  group('802 第三批① 选段直接变待办', () {
    test('含糊时间「周五前」保留待定（不猜具体时刻）且强制禁自动发信', () {
      final d = mozeBuildSelectionTodoDraft(
        excerpt: '周五前把报价发给李老师',
        workspaceScope: 'ws1',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
        threadId: 't1',
        messageId: 'm1',
        rangeStart: 4,
      );
      expect(d.actionDraft.forbidAutoSend, isTrue);
      expect(d.actionDraft.confirmed, isFalse);
      expect(d.hasExplicitClock, isFalse, reason: '「周五前」无具体时刻，必须保留待定');
      expect(d.actionDraft.startAtMs, isNull, reason: '含糊表述不得猜出具体开始时刻');
    });

    test('明确时刻「明天 15:30」解析为明确时间；同源指纹稳定可识别', () {
      final d1 = mozeBuildSelectionTodoDraft(
        excerpt: '明天 15:30 和李老师核对报价单',
        workspaceScope: 'ws1',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
        threadId: 't1',
        messageId: 'm1',
        rangeStart: 0,
      );
      final d2 = mozeBuildSelectionTodoDraft(
        excerpt: '明天 15:30 和李老师核对报价单',
        workspaceScope: 'ws1',
        nowMs: nowMs + 1000,
        tzOffsetMinutes: tz,
        threadId: 't1',
        messageId: 'm1',
        rangeStart: 0,
      );
      expect(d1.hasExplicitClock, isTrue);
      expect(d1.sourceKey, d2.sourceKey, reason: '同来源多次操作应得到同一 sourceKey');

      final todo = MozeLocalTodo(
        id: 'td1',
        workspace: 'ws1',
        title: d1.actionDraft.title,
        createdAtMs: nowMs,
        notes: '来源摘录：「...」 ${mozeSelectionTodoSourceTag(d1.sourceKey)}',
      );
      expect(mozeFindTodoBySourceKey([todo], d1.sourceKey)?.id, 'td1');
      expect(mozeFindTodoBySourceKey([todo], 'other_key'), isNull);
    });

    testWidgets('对话框含糊时间默认待定、确认写入待处理、来源失效仍可处理', (tester) async {
      final draft = mozeBuildSelectionTodoDraft(
        excerpt: '周五前把报价发给李老师',
        workspaceScope: 'ws1',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
        threadId: 't1',
        messageId: 'm1',
        rangeStart: 0,
      );
      final confirmedTodos = <MozeLocalTodo>[];
      var openedExisting = 0;

      await tester.pumpWidget(_wrap(Builder(builder: (ctx) => FilledButton(
        onPressed: () => showDialog<bool>(context: ctx, builder: (_) => MozeSelectionTodoDialog(
          draft: draft,
          nowMs: nowMs,
          onConfirm: (t) async => confirmedTodos.add(t),
          onOpenExisting: (_) async => openedExisting++,
          onJumpToSource: () async => false, // 模拟来源已删除/撤权
        )),
        child: const Text('打开待办安排'),
      ))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开待办安排'));
      await tester.pumpAndSettle();

      final label = tester.widget<Text>(find.byKey(const ValueKey('selection-todo-time-label'))).data!;
      expect(label, contains('待定'));

      // 来源失效：回跳失败展示提示，但不影响待办继续处理与提交
      await tester.tap(find.byKey(const ValueKey('selection-todo-jump-source')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-todo-source-gone')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('selection-todo-confirm')));
      await tester.pumpAndSettle();
      expect(confirmedTodos.length, 1);
      expect(confirmedTodos.single.dueAtMs, isNull, reason: '未主动设置时间时保持待定，不瞎猜');
      expect(confirmedTodos.single.status, 'active');
      expect(confirmedTodos.single.notes, contains(mozeSelectionTodoSourceTag(draft.sourceKey)));
      expect(openedExisting, 0);
    });

    testWidgets('同来源已有事项明确提示：可打开已有，也可确认主动另建（不覆盖原事项）', (tester) async {
      final draft = mozeBuildSelectionTodoDraft(
        excerpt: '明天 15:30 发报价',
        workspaceScope: 'ws1',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
        threadId: 't1',
        messageId: 'm1',
      );
      final existing = MozeLocalTodo(
        id: 'old-todo',
        workspace: 'ws1',
        title: '旧的报价事项',
        createdAtMs: nowMs - 5000,
        notes: mozeSelectionTodoSourceTag(draft.sourceKey),
      );
      final created = <MozeLocalTodo>[];
      var openCalled = 0;

      await tester.pumpWidget(_wrap(Builder(builder: (ctx) => FilledButton(
        onPressed: () => showDialog<bool>(context: ctx, builder: (_) => MozeSelectionTodoDialog(
          draft: draft,
          nowMs: nowMs,
          existingTodo: existing,
          onConfirm: (t) async => created.add(t),
          onOpenExisting: (_) async => openCalled++,
        )),
        child: const Text('打开待办安排'),
      ))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开待办安排'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-todo-existing-banner')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('selection-todo-open-existing')));
      await tester.pumpAndSettle();
      expect(openCalled, 1);
      expect(created, isEmpty, reason: '打开已有事项不应新建');

      // 再打开一次并主动另建
      await tester.tap(find.text('打开待办安排'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('selection-todo-confirm')));
      await tester.pumpAndSettle();
      expect(created.length, 1);
      expect(created.single.id, isNot(existing.id), reason: '主动另建应生成新 id');
    });

    testWidgets('ChatMarkdown 选区菜单提供「安排」入口并传出精确选段（与带着问并存）', (tester) async {
      String? gotScheduleText;
      void onSchedule(String t, {int? rangeStart, int? rangeEnd, String? sourceText}) {
        gotScheduleText = t;
      }

      const text = '项目推进计划：周五前把报价发给李老师，其余事项按原计划。';
      await tester.pumpWidget(_wrap(ChatMarkdown(
        data: text,
        onCarryAsk: (t, {rangeStart, rangeEnd, sourceText}) {},
        onScheduleAsk: onSchedule,
      )));
      await tester.pumpAndSettle();

      final regionState = tester.state<SelectableRegionState>(find.byType(SelectableRegion));
      regionState.selectAll();
      await tester.pump(const Duration(milliseconds: 100));

      final ctx = tester.element(find.byType(SelectionArea));
      final selArea = tester.widget<SelectionArea>(find.byType(SelectionArea));
      final built = selArea.contextMenuBuilder!(ctx, regionState) as AdaptiveTextSelectionToolbar;
      final items = built.buttonItems ?? const <ContextMenuButtonItem>[];
      final schedBtn = items.firstWhere((b) => b.label == '安排' || b.label == 'Schedule');
      expect(schedBtn.onPressed, isNotNull);
      schedBtn.onPressed!();
      expect(gotScheduleText, isNotNull);
      expect(gotScheduleText, contains('周五前把报价发给李老师'));
      expect(items.any((b) => b.label == '带着问'), isTrue, reason: '原有「带着问」菜单保留不回归');
    });
  });
}
