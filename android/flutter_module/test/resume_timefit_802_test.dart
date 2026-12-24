import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/assistant_island_700.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';
import 'package:openmausbot_flutter/features/v081/delta_panels_801.dart';

const _ch = MethodChannel('com.openmausbot.android/frontend');

void main() {
  final store = <String, Map<String, Object?>>{};

  setUp(() {
    store.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, (call) async {
      if (call.method == 'getWidgetState') {
        final key = call.arguments['key'] as String;
        return store[key];
      }
      if (call.method == 'saveWidgetState') {
        final key = call.arguments['key'] as String;
        final state = (call.arguments['state'] as Map).cast<String, Object?>();
        store[key] = state;
        return null;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, null);
  });

  Widget wrap(Widget child) => MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(body: SingleChildScrollView(child: child)),
      );

  group('802 第三批② 空档任务中断续做', () {
    test('TimeFitPauseRecord 新字段 JSON 往返与旧数据兼容', () {
      const r = TimeFitPauseRecord(
        itemId: 't1',
        title: '写报价单',
        note: '做到报价表',
        pausedAtMs: 12345,
        currentStep: '填写报价表第 2 节',
        sourceAnchor: 't1',
        remainingMinutes: 12,
      );
      final restored = TimeFitPauseRecord.fromJson(r.toJson())!;
      expect(restored.currentStep, '填写报价表第 2 节');
      expect(restored.remainingMinutes, 12);
      expect(restored.sourceAnchor, 't1');

      final old = TimeFitPauseRecord.fromJson({
        'itemId': 'old',
        'title': '旧记录',
        'note': '旧进度',
        'pausedAtMs': 999,
      })!;
      expect(old.currentStep, '');
      expect(old.remainingMinutes, isNull);
    });

    testWidgets('暂停保存步骤与剩余估时 → 继续直达来源（不标完成）→ 完成后消失', (tester) async {
      final opened = <String>[];
      var completed = 0;
      final cands = [
        const TimeFitCandidate(
          id: 'todo-1',
          title: '写报价单',
          sourceKind: 'todo',
          rawKind: 'todo',
          estimateMinutes: 15,
        ),
      ];

      await tester.pumpWidget(wrap(SizedBox(
        width: 400,
        child: FifteenMinutesPanel(
          workspaceScope: 'ws-resume',
          nowMs: () => 1000,
          candidatesLoader: () => cands,
          busyLoader: () => const <TimeFitBusyWindow>[],
          onOpenCandidate: (c) async { opened.add(c.id); },
          onCompleteCandidate: (c) async {
            completed++;
            return true;
          },
          canComplete: (c) => true,
        ),
      )));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const ValueKey('timefit-pause-todo-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('timefit-pause-todo-1')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('timefit-pause-step-input')), '完成报价表第 2 节');
      await tester.enterText(
          find.byKey(const ValueKey('timefit-pause-remain-input')), '8');
      await tester.tap(find.byKey(const ValueKey('timefit-pause-save')));
      await tester.pumpAndSettle();

      expect(completed, 0, reason: '暂停绝不调用完成');
      expect(store['moze_timefit_v1_ws-resume'], isNotNull);
      final pausedList = await mozeReadTimeFitPaused('ws-resume');
      expect(pausedList.single.currentStep, '完成报价表第 2 节');
      expect(pausedList.single.remainingMinutes, 8);

      // 点「继续」直接调 onOpenCandidate 直达来源，不清除暂停记录（未完成）
      await tester.ensureVisible(find.byKey(const ValueKey('timefit-resume-todo-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('timefit-resume-todo-1')));
      await tester.pumpAndSettle();
      expect(opened, ['todo-1']);
      expect((await mozeReadTimeFitPaused('ws-resume')).length, 1);

      // 模拟重启：重新 pump 一个全新面板，暂停进度仍在
      await tester.pumpWidget(wrap(SizedBox(
        width: 400,
        child: FifteenMinutesPanel(
          workspaceScope: 'ws-resume',
          nowMs: () => 2000,
          candidatesLoader: () => cands,
          busyLoader: () => const <TimeFitBusyWindow>[],
          onOpenCandidate: (c) async { opened.add(c.id); },
          onCompleteCandidate: (c) async {
            completed++;
            return true;
          },
          canComplete: (c) => true,
        ),
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('timefit-resume-todo-1')), findsOneWidget,
          reason: '重新加载持久化后暂停进度仍在');

      // 确认完成 → clearPaused 持久化 → 继续入口消失
      await tester.ensureVisible(find.byKey(const ValueKey('timefit-complete-todo-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('timefit-complete-todo-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('timefit-complete-confirm')));
      await tester.pumpAndSettle();
      expect(completed, 1);
      expect((await mozeReadTimeFitPaused('ws-resume')), isEmpty);
    });

    testWidgets('来源已删或跨工作区时给准确选择（保留进度 / 结束暂停记录）', (tester) async {
      store['moze_timefit_v1_ws-lost'] = {
        'progress': {
          'paused': [
            {
              'itemId': 'gone-todo',
              'title': '已删除的来源事项',
              'note': '第 1 步',
              'pausedAtMs': 500,
            }
          ]
        },
      };
      var opened = 0;
      await tester.pumpWidget(wrap(SizedBox(
        width: 420,
        child: FifteenMinutesPanel(
          workspaceScope: 'ws-lost',
          nowMs: () => 1000,
          candidatesLoader: () => const [], // 来源已删除或不在本工作区
          busyLoader: () => const <TimeFitBusyWindow>[],
          onOpenCandidate: (c) async { opened++; },
          onCompleteCandidate: (c) async => true,
          canComplete: (c) => true,
        ),
      )));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const ValueKey('timefit-resume-gone-todo')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('timefit-resume-gone-todo')));
      await tester.pumpAndSettle();
      expect(find.text('暂时无法直接续做'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('timefit-resume-drop')));
      await tester.pumpAndSettle();
      expect(opened, 0);
      expect((await mozeReadTimeFitPaused('ws-lost')), isEmpty, reason: '显式结束后移除该暂停记录');
    });

    testWidgets('Now 岛出现「继续上次」且跨工作区隔离、显式结束后消失', (tester) async {
      store['moze_timefit_v1_ws-island-a'] = {
        'progress': {
          'paused': [
            {
              'itemId': 'todo-a',
              'title': '工作区A的核对任务',
              'note': '核对到一半',
              'pausedAtMs': 800,
            }
          ]
        },
      };

      await tester.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: Column(children: [
            MozeV070NowIsland(workspaceScope: 'ws-island-a', showWhenIdle: true),
            MozeV070NowIsland(workspaceScope: 'ws-island-b', showWhenIdle: true),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 50));

      final banners = find.byKey(const ValueKey('now-island-resume-last'));
      expect(banners, findsOneWidget, reason: '只有工作区 A 有暂停记录，工作区 B 不显示（跨工作区隔离）');
      expect(find.textContaining('继续上次 · 工作区A的核对任务'), findsOneWidget);

      await mozeRemoveTimeFitPaused('ws-island-a', 'todo-a');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 50));
      expect(banners, findsNothing, reason: '结束后 Now 岛「继续上次」立即消失');
    });
  });
}
