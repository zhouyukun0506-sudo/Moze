import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';
import 'package:openmausbot_flutter/features/iui/iui_science.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/followup_watch_700.dart';
import 'package:openmausbot_flutter/features/v070/unified_pending_080.dart';
import 'package:openmausbot_flutter/features/v070/unified_pending_panel_080.dart';
import 'package:openmausbot_flutter/features/v070/unified_snooze_080.dart';
import 'package:openmausbot_flutter/features/v070/v070_assistant_center.dart';
import 'package:openmausbot_flutter/main.dart' show MozeQualityControlsPage;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, Map<String, Object?>> widgetState;
  late List<Map<String, Object?>> capturedReminders;

  MozeFollowUpCase makeCase(String id, String title, MozeFollowUpCategory cat, {int? dueMs}) =>
      MozeFollowUpCase(
        id: id,
        workspace: 'local',
        category: cat,
        title: title,
        deliverable: '交付确认',
        dueAtMs: dueMs ?? DateTime.now().millisecondsSinceEpoch + 3600000,
        createdAtMs: DateTime.now().millisecondsSinceEpoch - 60000,
        status: MozeFollowUpStatus.active,
      );

  setUp(() async {
    widgetState = {};
    capturedReminders = [];
    MozeAssistant700Store.shared.resetForTest();
    MozeUnifiedSnoozeStore.shared.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getWidgetState':
          final v = widgetState['${args['key']}'];
          return v == null ? <String, Object?>{} : jsonDecode(jsonEncode(v));
        case 'saveWidgetState':
          widgetState['${args['key']}'] =
              Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
          return null;
        case 'getComputerConnections':
          return [
            {'id': 'mac-offline-1', 'label': '书房 Mac', 'online': false},
          ];
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
        case 'v070SyncReminders':
          capturedReminders = [
            for (final e in (args['items'] as List? ?? const []))
              Map<String, Object?>.from(e as Map),
          ];
          return {'ok': true, 'granted': true};
        case 'v070ReminderPermission':
          return {'ok': true, 'granted': true};
        case 'connectedAppsAction':
          return jsonEncode({'ok': false, 'code': 'not_connected', 'error': '未连接邮箱'});
        case 'mozeStorageOverview':
          return {
            'cacheBytes': 4096, 'downloadsBytes': 2048,
            'projectMaterialsBytes': 8192, 'backupBytes': 1024,
            'versionName': '0.8.0', 'versionCode': 800,
            'packageName': 'app.moze.android', 'channel': 'daily',
            'apkCertSha256': 'e9156122753529d09f64eb069802bdbfba75ff181e59bec85cdc6e36bc208f6a',
          };
        case 'mozeClearCache':
          return {'freedBytes': 4096, 'cacheBytes': 0};
      }
      return null;
    });
    await MozeAssistant700Store.shared.ensureLoaded('local', force: true);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeAssistant700Store.shared.resetForTest();
    MozeUnifiedSnoozeStore.shared.resetForTest();
  });

  test('real syncReminders applies daily cap, ignore-once and unified snooze to OS payload', () async {
    final store = MozeAssistant700Store.shared;
    await store.updateAssistantSettings('local', {'proactiveDailyCap': 1});
    for (var i = 0; i < 3; i++) {
      await store.upsertCase('local', makeCase('c$i', '事项 $i', MozeFollowUpCategory.oweThem,
          dueMs: DateTime.now().millisecondsSinceEpoch + 3600000 + i * 1000));
    }
    await MozeV070AssistantCenter.shared.syncReminders('local');
    final caseReminders = capturedReminders.where((r) => r['targetKind'] == 'case').toList();
    expect(caseReminders.length, 1, reason: 'daily cap=1 must limit proactive follow-up reminders to 1');
    expect(capturedReminders.every((r) => !r.keys.any((k) => '$k'.startsWith('_'))), isTrue);

    // Ignore-once for c1 event key + snooze for c2 excludes them from scheduling.
    final c1Key = 'case:c1';
    await store.updateAssistantSettings('local', {'proactiveDailyCap': 5, 'proactiveIgnoredOnce': [c1Key]});
    final all = computeMozeUnifiedPending(
        drafts: const [], cases: store.casesFor('local'), plans: const [], events: const [],
        nowMs: DateTime.now().millisecondsSinceEpoch);
    final c2Item = all.firstWhere((e) => e.sourceRefs.contains('c2'));
    final snooze = mozeBuildSnoozeDecision(
        mode: MozeSnoozeMode.afternoon,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        tzOffsetMinutes: 480);
    await MozeUnifiedSnoozeStore.shared.snoozeItem(c2Item, snooze, nowMs: DateTime.now().millisecondsSinceEpoch, workspace: 'local');
    await MozeV070AssistantCenter.shared.syncReminders('local');
    final after = capturedReminders.where((r) => r['targetKind'] == 'case').toList();
    expect(after.length, 1, reason: 'one ignored once + one snoozed leaves only c0');
    expect('${after.single['targetRef']}', 'c0');
  });

  testWidgets('UnifiedPendingPanel filters buckets, snoozes with undo, status query disambiguates', (t) async {
    t.view.devicePixelRatio = 1.0;
    t.view.physicalSize = const Size(800, 2200);
    addTearDown(t.view.reset);
    final store = MozeAssistant700Store.shared;
    await store.upsertCase('local', makeCase('cA', '合同报价确认', MozeFollowUpCategory.oweThem));
    await store.upsertCase('local', makeCase('cB', '物流报价跟进', MozeFollowUpCategory.waitingThem));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: const [
          MozeUnifiedPendingPanel(workspaceScope: 'local'),
          MozeStatusQueryPanel(workspaceScope: 'local'),
        ]),
      ),
    ));
    for (var i = 0; i < 20; i++) { await t.pump(const Duration(milliseconds: 50)); }
    expect(find.text('统一待处理'), findsOneWidget);
    expect(find.text('合同报价确认'), findsOneWidget);
    expect(find.text('物流报价跟进'), findsOneWidget);

    // Filter to 等别人 bucket.
    final waitingChip = find.textContaining('等别人 1');
    await t.ensureVisible(waitingChip);
    await t.pump();
    await t.tap(waitingChip);
    await t.pump();
    expect(find.text('合同报价确认'), findsNothing);
    expect(find.text('物流报价跟进'), findsOneWidget);

    // Snooze 物流 to afternoon via popup then undo from snackbar.
    await t.ensureVisible(find.byIcon(Icons.schedule_outlined).first);
    await t.tap(find.byIcon(Icons.schedule_outlined).first);
    await t.pumpAndSettle();
    final itemAfternoon = find.text('延后到下午');
    expect(itemAfternoon, findsWidgets);
    await t.tap(itemAfternoon.last);
    for (var i = 0; i < 10; i++) { await t.pump(const Duration(milliseconds: 50)); }
    expect(find.text('物流报价跟进'), findsNothing);
    expect(find.text('撤销'), findsOneWidget);
    await t.tap(find.text('撤销'));
    for (var i = 0; i < 10; i++) { await t.pump(const Duration(milliseconds: 50)); }
    expect(find.text('物流报价跟进'), findsOneWidget);

    // Status query ambiguous -> candidate chip selects exact one.
    await t.ensureVisible(find.byType(TextField).last);
    await t.enterText(find.byType(TextField).last, '报价');
    await t.pump();
    await t.tap(find.byTooltip('查询最新可验证状态'));
    for (var i = 0; i < 5; i++) { await t.pump(const Duration(milliseconds: 30)); }
    expect(find.textContaining('2 个候选事项'), findsOneWidget);
    await t.tap(find.text('合同报价确认').last);
    for (var i = 0; i < 5; i++) { await t.pump(const Duration(milliseconds: 30)); }
    expect(find.textContaining('合同报价确认：'), findsOneWidget);
    expect(find.textContaining('来源：'), findsOneWidget);
  });

  testWidgets('QualityControlsPage saves budget, previews cache clean and checks upgrade gate', (t) async {
    t.view.devicePixelRatio = 1.0;
    t.view.physicalSize = const Size(800, 3000);
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: MozeQualityControlsPage(workspaceScope: 'local')));
    for (var i = 0; i < 20; i++) { await t.pump(const Duration(milliseconds: 50)); }
    await t.enterText(find.byType(TextField).first, '1.5');
    await t.enterText(find.byType(TextField).at(1), '8');
    await t.ensureVisible(find.text('保存预算'));
    await t.tap(find.text('保存预算'));
    for (var i = 0; i < 10; i++) { await t.pump(const Duration(milliseconds: 50)); }
    final s = MozeAssistant700Store.shared.assistantSettingsFor('local');
    expect((s['perTaskBudgetUsd'] as num).toDouble(), 1.5);
    expect((s['dailyBudgetUsd'] as num).toDouble(), 8.0);

    await t.ensureVisible(find.text('预览并确认清理缓存'));
    await t.tap(find.text('预览并确认清理缓存'));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('只清理缓存'));
    for (var i = 0; i < 10; i++) { await t.pump(const Duration(milliseconds: 50)); }
    expect(find.textContaining('实际释放 4.0 KB'), findsOneWidget);

    final buildFields = find.byType(TextField);
    await t.ensureVisible(buildFields.last);
    await t.enterText(buildFields.last, '801');
    await t.pump();
    await t.tap(find.byType(CheckboxListTile).last);
    await t.pump();
    expect(find.text('门禁条件通过（仍不会自动安装）'), findsOneWidget);
  });

  testWidgets('Parametric scenario confirm-save persists version and keeps original values restorable', (t) async {
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: IuiParametricPlot(
            spec: const {
              'title': '演示曲线',
              'xExpr': 'a*t',
              'yExpr': 't',
              'sliders': [
                {'id': 'a', 'label': '系数 a', 'min': 0, 'max': 10, 'value': 2}
              ],
            },
            allowScenarioSave: true,
            scenarioStorageKey: 'sc-flow-test',
            scenarioHost: const ChannelIuiBatchHost(),
            sourceMessageId: 'msg-1',
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('保存为方案'));
    await t.tap(find.text('保存为方案'));
    await t.pump(const Duration(milliseconds: 350));
    expect(find.textContaining('a=2.00'), findsWidgets);
    await t.tap(find.text('确认生成方案'));
    await t.pump(const Duration(milliseconds: 350));
    for (var i = 0; i < 20; i++) { await t.pump(const Duration(milliseconds: 50)); }
    expect(widgetState['sc-flow-test']?['scenarios'], hasLength(1));
    expect(find.textContaining('方案已生成并回读核实'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, '方案'), findsNothing); // label has prefix text; find textContaining below
    expect(find.textContaining('方案 '), findsWidgets);
  });
}
