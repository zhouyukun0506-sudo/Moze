import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_island_700.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';
import 'package:openmausbot_flutter/features/v081/delta_panels_801.dart';
import 'package:openmausbot_flutter/features/v082/timefit_work_session_802.dart';

const _ch = MethodChannel('com.openmausbot.android/frontend');

void main() {
  final stateStore = <String, Map<String, Object?>>{};

  setUp(() {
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

  Widget wrap(Widget home) => MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: home,
      );

  String fieldText(WidgetTester tester, String key) =>
      tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;

  test('mozeSaveTimeFitPausedRecord 保留估算表与其它暂存项', () async {
    final rev0 = mozeTimeFitProgressRevision.value;
    stateStore['moze_timefit_v1_ws-p'] = {
      'estimates': {'other': 25},
      'progress': null,
    };
    await mozeSaveTimeFitPausedRecord(
      'ws-p',
      const TimeFitPauseRecord(
        itemId: 'p1',
        title: '第一项',
        note: '',
        pausedAtMs: 1000,
        currentStep: '第一步',
        sourceAnchor: 'doc#1',
        remainingMinutes: 10,
      ),
    );
    await mozeSaveTimeFitPausedRecord(
      'ws-p',
      const TimeFitPauseRecord(
        itemId: 'p2',
        title: '第二项',
        note: '',
        pausedAtMs: 2000,
        currentStep: '第二步',
        sourceAnchor: 'doc#2',
        remainingMinutes: 20,
      ),
    );
    expect(mozeTimeFitProgressRevision.value, greaterThan(rev0));
    expect(stateStore['moze_timefit_v1_ws-p']!['estimates'], {'other': 25});
    final list = await mozeReadTimeFitPaused('ws-p');
    expect(list, hasLength(2));
    expect(list.firstWhere((r) => r.itemId == 'p2').currentStep, '第二步');
    expect(list.firstWhere((r) => r.itemId == 'p2').remainingMinutes, 20);
  });

  testWidgets('步骤面：开始编辑 → 暂停并返回 → 再进预填步骤/剩余/锚点 → 完成后清除暂停', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);
    var completed = 0;
    var allowComplete = false;
    const cand = TimeFitCandidate(
      id: 'todo-work-1',
      title: '整理客户报价单要点（约15分钟）',
      sourceKind: 'todo',
      rawKind: 'todo',
      detail: '核对报价单含税总价',
      estimateMinutes: 15,
      sourceRef: 'todo-src-1',
    );

    await tester.pumpWidget(wrap(Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<String>(
              builder: (_) => TimeFitWorkSessionPage(
                candidate: cand,
                workspaceScope: 'ws-work',
                nowMs: () => 100000,
                onCompleteCandidate: (_) async {
                  if (!allowComplete) return false;
                  completed++;
                  return true;
                },
              ),
            )),
            child: const Text('进入执行'),
          ),
        ),
      ),
    )));
    await tester.tap(find.text('进入执行'));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.byKey(const ValueKey('timefit-work-step-input')), '核对含税总价第 2 列');
    await tester.enterText(
        find.byKey(const ValueKey('timefit-work-remain-input')), '12');
    await tester.enterText(
        find.byKey(const ValueKey('timefit-work-anchor-input')), '报价单.pdf#第2页');
    await tester.tap(find.byKey(const ValueKey('timefit-work-pause-return')));
    await tester.pumpAndSettle();

    expect(find.text('进入执行'), findsOneWidget);
    expect(completed, 0);
    final paused1 = await mozeReadTimeFitPaused('ws-work');
    expect(paused1, hasLength(1));
    expect(paused1.single.currentStep, '核对含税总价第 2 列');
    expect(paused1.single.remainingMinutes, 12);
    expect(paused1.single.sourceAnchor, '报价单.pdf#第2页');

    // 重新进入（模拟重启后重新 push 页面，从持久化 store 恢复）
    await tester.tap(find.text('进入执行'));
    await tester.pumpAndSettle();
    expect(fieldText(tester, 'timefit-work-step-input'), '核对含税总价第 2 列');
    expect(fieldText(tester, 'timefit-work-remain-input'), '12');
    expect(fieldText(tester, 'timefit-work-anchor-input'), '报价单.pdf#第2页');

    // 完成未确认时不消失、不误删暂停记录
    await tester.tap(find.byKey(const ValueKey('timefit-work-complete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timefit-work-error')), findsOneWidget);
    expect(await mozeReadTimeFitPaused('ws-work'), hasLength(1));

    // 真正完成成功后清除暂停并返回
    allowComplete = true;
    await tester.tap(find.byKey(const ValueKey('timefit-work-complete')));
    await tester.pumpAndSettle();
    expect(find.text('进入执行'), findsOneWidget);
    expect(completed, 1);
    expect(await mozeReadTimeFitPaused('ws-work'), isEmpty);
  });

  testWidgets('Now 岛空闲无焦点且 showWhenIdle=false 时仍显示继续上次；跨工作区/来源失效给准确选择',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);
    const nowMs = 2000000;
    await mozeSaveTimeFitPausedRecord(
      'ws-idle-pause',
      const TimeFitPauseRecord(
        itemId: 'deleted-or-other-ws',
        title: '跨工作区核对任务',
        note: '',
        pausedAtMs: nowMs,
        currentStep: '核对第 4 行',
        remainingMinutes: 9,
      ),
    );

    await tester.pumpWidget(wrap(const Scaffold(
      body: MozeV070NowIsland(
        workspaceScope: 'ws-idle-pause',
        showWhenIdle: false,
        nowMs: nowMs,
      ),
    )));
    await tester.pumpAndSettle();

    expect(
        find.byKey(const ValueKey('now-island-resume-last')), findsOneWidget);
    expect(find.textContaining('继续上次 · 跨工作区核对任务'), findsOneWidget);

    // 来源已删除或属于其它工作区：弹出准确说明，可保留进度
    await tester.tap(find.byKey(const ValueKey('now-island-resume-last')));
    await tester.pumpAndSettle();
    expect(find.textContaining('属于其他工作区'), findsOneWidget);
    expect(find.text('保留进度稍后继续'), findsOneWidget);
    await tester.tap(find.text('保留进度稍后继续'));
    await tester.pumpAndSettle();
    expect(await mozeReadTimeFitPaused('ws-idle-pause'), hasLength(1));

    // 模拟重启：卸载重建 Now 岛后暂停仍在，结束后按钮消失且整条收起
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(wrap(const Scaffold(
      body: MozeV070NowIsland(
        workspaceScope: 'ws-idle-pause',
        showWhenIdle: false,
        nowMs: nowMs,
      ),
    )));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('now-island-resume-last')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('now-island-resume-last')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('结束这条暂停记录'));
    await tester.pumpAndSettle();
    expect(await mozeReadTimeFitPaused('ws-idle-pause'), isEmpty);
    expect(find.byKey(const ValueKey('now-island-resume-last')), findsNothing);
    expect(find.byKey(const ValueKey('v070-now-idle-toggle')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('Now 岛继续上次横幅：暂停超 72h 先弹核对选择，未过期直接进步骤面', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);
    const ws = 'ws-island-stale-72h-802';
    const itemId = 'todo-island-stale-72h-802';
    const nowMs = 1000000000;
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded(ws);
    await store.upsertTodo(
      ws,
      const MozeLocalTodo(
        id: itemId,
        workspace: ws,
        title: '核对客户报价明细（约15分钟）',
        notes: '核对税率与交付周期',
        createdAtMs: nowMs - 3600000,
        status: 'active',
      ),
    );
    await mozeSaveTimeFitPausedRecord(
      ws,
      const TimeFitPauseRecord(
        itemId: itemId,
        title: '核对客户报价明细（约15分钟）',
        note: '核对税率与交付周期',
        pausedAtMs: nowMs - 73 * 3600000,
        currentStep: '核对到明细第 2 项',
        remainingMinutes: 8,
      ),
    );

    await tester.pumpWidget(wrap(const Scaffold(
      body: MozeV070NowIsland(
        workspaceScope: ws,
        showWhenIdle: false,
        nowMs: nowMs,
      ),
    )));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('now-island-resume-last')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('now-island-resume-last')));
    await tester.pumpAndSettle();
    expect(find.text('继续上次 · 暂停已超过 72 小时'), findsOneWidget);
    expect(find.byType(TimeFitWorkSessionPage), findsNothing);

    await tester.tap(find.byKey(const ValueKey('timefit-island-stale-keep')));
    await tester.pumpAndSettle();
    expect(await mozeReadTimeFitPaused(ws), hasLength(1));

    await tester.tap(find.byKey(const ValueKey('now-island-resume-last')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('timefit-island-stale-open')));
    await tester.pumpAndSettle();
    expect(find.byType(TimeFitWorkSessionPage), findsOneWidget);
    expect(fieldText(tester, 'timefit-work-step-input'), '核对到明细第 2 项');
    expect(fieldText(tester, 'timefit-work-remain-input'), '8');

    // 测试体内清理 store 与页面，避免异步 teardown 悬挂
    await store.removeTodo(ws, itemId);
    await mozeRemoveTimeFitPaused(ws, itemId);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  test('mozeTimeFitPauseIsStale 按 72 小时边界判定', () {
    const base = TimeFitPauseRecord(
      itemId: 'x',
      title: 'x',
      note: '',
      pausedAtMs: 100000000,
    );
    expect(mozeTimeFitPauseIsStale(base, 100000000 + 71 * 3600000), isFalse);
    expect(mozeTimeFitPauseIsStale(base, 100000000 + 73 * 3600000), isTrue);
  });
}
