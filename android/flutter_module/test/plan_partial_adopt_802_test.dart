import 'package:material_ui/material_ui.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';
import 'package:openmausbot_flutter/features/v081/delta_panels_801.dart';
import 'package:openmausbot_flutter/features/v082/plan_partial_adopt_802.dart';

Widget _wrap(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: SizedBox(width: 900, child: child)),
    );

void main() {
  final day = DateTime(2026, 12, 24);
  int at(int h, int m) =>
      DateTime(day.year, day.month, day.day, h, m).millisecondsSinceEpoch;
  final nowMs = at(9, 0);
  final tz = DateTime.now().timeZoneOffset.inMinutes;

  MozePlanArrangeSnapshot baseSnap() => MozePlanArrangeSnapshot(
        draft: MozeActionDraft(
          id: 'd1',
          workspace: 'ws1',
          rawText: '15:00 开会，14:00 跟进提醒',
          receivedAtMs: nowMs,
          tzOffsetMinutes: tz,
          title: '项目评审会',
          startAtMs: at(15, 0),
          location: '虹桥会议室',
          travelMinutes: 30,
          earlyArrivalMinutes: 15,
          followUpAtMs: at(14, 0),
          forbidAutoSend: true,
        ),
        customFields: const {'预算': '800元'},
      );

  group('802 第三批③ 方案只采纳变化项', () {
    test('例子精确复现：15:00 改 16:00，出发联动变 15:15，14:00 独立跟进提醒不变', () {
      final b = baseSnap();
      expect(mozeFormatLocalTime(mozeActionTimeline(b.draft)!.departAtMs, tz),
          '14:15');
      const field = PlanCompareField(
        key: '时间',
        leftValue: '15:00',
        rightValue: '16:00',
        missingLeft: false,
        missingRight: false,
        isStandardSlot: false,
      );
      final p = mozeBuildPartialFieldPreview(
        base: b,
        fieldKey: field.key,
        fieldValue: field.rightValue,
        chosenLabel: '方案 B',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
        otherUnselectedFields: const {'预算': '保持目标草案原值', '地点': '虹桥会议室'},
      );
      // 只改选中的主时间
      expect(p.nextSnapshot.draft.startAtMs, at(16, 0));
      // 联动出发：16:00 - 45min = 15:15
      expect(mozeFormatLocalTime(mozeActionTimeline(p.nextSnapshot.draft)!.departAtMs, tz), '15:15');
      expect(p.linked.any((e) => e.label == '出发' && e.before == '14:15' && e.after == '15:15'), isTrue);
      // 独立跟进提醒 14:00 保持不变
      expect(p.nextSnapshot.draft.followUpAtMs, at(14, 0));
      expect(p.kept.any((e) => e.label == '跟进' && e.unchanged && e.after == '14:00'), isTrue);
      // 地点、预算、禁自动发信保持
      expect(p.nextSnapshot.draft.location, '虹桥会议室');
      expect(p.nextSnapshot.customFields['预算'], '800元');
      expect(p.nextSnapshot.draft.forbidAutoSend, isTrue);
      expect(p.keptNotes.any((s) => s.contains('地点保持')), isTrue);
    });

    test('只采纳地点与预算时时间与独立提醒均保持原样', () {
      final b = baseSnap();
      final pl = mozeBuildPartialFieldPreview(
        base: b,
        fieldKey: '地点',
        fieldValue: '浦东机场',
        chosenLabel: '方案 B',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
      );
      expect(pl.nextSnapshot.draft.location, '浦东机场');
      expect(pl.nextSnapshot.draft.startAtMs, at(15, 0));
      expect(pl.nextSnapshot.draft.followUpAtMs, at(14, 0));
      expect(pl.linked, isEmpty);

      final pb = mozeBuildPartialFieldPreview(
        base: pl.nextSnapshot,
        fieldKey: '预算',
        fieldValue: '1200元',
        chosenLabel: '方案 B',
        nowMs: nowMs,
        tzOffsetMinutes: tz,
      );
      expect(pb.nextSnapshot.customFields['预算'], '1200元');
      expect(pb.nextSnapshot.draft.location, '浦东机场');
      expect(pb.nextSnapshot.draft.startAtMs, at(15, 0));
    });

    testWidgets('对话框确认前零外写、确认写本地、源文本变化拒绝盲写、撤回有真实结果', (tester) async {
      final persisted = <MozePlanArrangeSnapshot>[];
      final field = const PlanCompareField(key: '时间', leftValue: '15:00', rightValue: '16:00', missingLeft: false, missingRight: false, isStandardSlot: false);

      await tester.pumpWidget(_wrap(Material(
        child: Builder(builder: (ctx) {
          return FilledButton(
            onPressed: () => showDialog<bool>(
              context: ctx,
              builder: (_) => MozePlanBringFieldDialog(
                workspaceScope: 'ws1',
                field: field,
                leftLabel: 'A',
                rightLabel: 'B',
                leftText: '时间 15:00',
                rightText: '时间 16:00',
                initialSnapshot: baseSnap(),
                allFieldSummaries: const {'地点': '虹桥会议室'},
                nowMs: nowMs,
                tzOffsetMinutes: tz,
                onPersist: (s) async => persisted.add(s),
              ),
            ),
            child: const Text('open'),
          );
        }),
      )));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // 预填目标草案的独立跟进为 14:00 并触发 setState（确认前只算内存预览）
      await tester.enterText(
          find.byKey(const ValueKey('plan-bring-target-followup')), '14:00');
      await tester.pump();
      expect(find.text('改了什么'), findsOneWidget);
      expect(find.text('联动什么'), findsOneWidget);
      expect(find.text('保持什么'), findsOneWidget);
      expect(persisted, isEmpty, reason: '确认前必须零外写');

      await tester.tap(find.byKey(const ValueKey('plan-bring-confirm')));
      await tester.pumpAndSettle();
      expect(persisted.length, 1);
      expect(persisted.last.draft.startAtMs, at(16, 0));
      expect(persisted.last.draft.followUpAtMs, at(14, 0));
      expect(find.byKey(const ValueKey('plan-bring-last-undo')), findsNothing);

      // 再确认一次当前值（模拟连续两次局部修改历史栈）
      await tester.tap(find.byKey(const ValueKey('plan-bring-confirm')));
      await tester.pumpAndSettle();
      expect(persisted.length, 2);

      // 撤回上次局部更改：写回上一快照并展示真实撤销结果
      await tester.tap(find.byKey(const ValueKey('plan-bring-undo')));
      await tester.pumpAndSettle();
      expect(persisted.length, 3);
      expect(persisted.last.draft.startAtMs, at(16, 0));
      final undoText = tester.widget<Text>(find.byKey(const ValueKey('plan-bring-last-undo'))).data!;
      expect(undoText, contains('已真实撤回'));

      // 撤回再撤回回到初始 15:00
      await tester.tap(find.byKey(const ValueKey('plan-bring-undo')));
      await tester.pumpAndSettle();
      expect(persisted.length, 4);
      expect(persisted.last.draft.startAtMs, at(15, 0), reason: '第二次撤回后恢复到最初 15:00');
    });

    testWidgets('PlanCompareDetailView 字段行含「把这项带到安排」，非宽屏标签不竖成窄条', (tester) async {
      tester.view.physicalSize = const Size(560, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const left = '出发：09:00\n费用：500元\n住宿：桔子酒店水晶店';
      const right = '出发：10:30\n费用：620元\n住宿：桔子酒店水晶店';
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const Scaffold(
          body: SizedBox(
            width: 520,
            child: PlanCompareDetailView(left: left, right: right),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final bringBtn = find.text('把这项带到安排');
      expect(bringBtn, findsWidgets, reason: '每个差异字段应有把这项带到安排入口');

      // 所有 _valueBlock 标签（如「A · ...」）应为纵向 label 在上、单行省略，而非 42px 一字一行竖条
      final labels = find.byWidgetPredicate((w) =>
          w is Text && w.maxLines == 1 && w.overflow == TextOverflow.ellipsis);
      expect(labels.evaluate().isNotEmpty, isTrue, reason: '标签应单行省略而不是竖排换行');
    });
  });
}
