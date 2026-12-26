import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';
import 'package:openmausbot_flutter/features/v070/intake_merge_080.dart';
import 'package:openmausbot_flutter/features/v070/personal_tools_080.dart';
import 'package:openmausbot_flutter/features/v070/personal_tools_page_080.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('study review schedule, selected-part focus and step progress survive JSON roundtrip', () {
    final steps = mozeParseStudySteps('1. 读题\n2. 列方程\n3. 求解');
    expect(steps, ['读题', '列方程', '求解']);
    final item = MozeStudyReviewItem(
      id: 's1', title: '一元二次方程', steps: steps, errorCause: '移项符号错',
      currentStepIndex: 2, nextReviewAtMs: 1000, createdAtMs: 0,
    );
    final slice = mozeSelectedPartSteps(item.steps, startInclusive: 1, endExclusive: 3);
    expect(slice, ['列方程', '求解']);
    final wrong = mozeRecordReviewResult(item, correct: false, nowMs: 1000000);
    expect(wrong.stage, 0);
    expect(wrong.currentStepIndex, 2, reason: 'keeps current derivation step');
    final right = mozeRecordReviewResult(wrong, correct: true, nowMs: 1000000);
    expect(right.nextReviewAtMs, greaterThan(wrong.nextReviewAtMs));
    final back = MozeStudyReviewItem.fromJson(item.toJson())!;
    expect(back.currentStepIndex, 2);
  });

  test('trip budget, stale info warning and alternative exact savings', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final input = MozeTripInput(
      people: 2, budgetUsd: 1200, transportUnitUsd: 500, hotelPerNightUsd: 200,
      nights: 4, foodPerDayPerPersonUsd: 80, activityTotalUsd: 200,
      priceUpdatedAtMs: now - 20 * 86400000,
    );
    final r = computeMozeTripPlan(input, nowMs: now);
    expect(r.totalUsd, 1000 + 800 + 640 + 200);
    expect(r.remainingUsd, lessThan(0));
    expect(r.isStaleInfo, isTrue);
    expect(r.alternatives, isNotEmpty);
    final best = r.alternatives.reduce((a, b) => a.totalUsd < b.totalUsd ? a : b);
    expect(best.savingUsd, closeTo(r.totalUsd - best.totalUsd, 0.001));
    final r2 = computeMozeTripPlan(best.adjustedInput, nowMs: now);
    expect(r2.totalUsd, closeTo(best.totalUsd, 0.001));
  });

  test('single-writer roles, lease conflict and stopRun blocks further dispatch', () {
    final roles = mozePlanSingleWriterRoles(
      executorRoleId: 'writer',
      participants: const [(id: 'researcher', title: '资料'), (id: 'writer', title: '撰稿')],
      dataSources: const ['资料夹'],
    );
    expect(roles.where((r) => r.canWrite).length, 1);
    final reg = MozeExecutorLeaseRegistry();
    expect(reg.acquireLease('doc-A', 'agent-1', 'run-1'), isNull);
    expect(reg.acquireLease('doc-A', 'agent-2', 'run-2'), isNotNull, reason: 'second writer rejected on same object');
    expect(reg.canDispatch('run-1'), isTrue);
    reg.stopRun('run-1');
    expect(reg.canDispatch('run-1'), isFalse);
    // After stop releases lock, new executor can take over explicitly.
    expect(reg.acquireLease('doc-A', 'agent-2', 'run-2'), isNull);
  });

  test('workflow template scrubs secrets and runs end-to-end export to real disk', () async {
    final cleaned = scrubMozeWorkflowParam('/Users/me/secret.txt token=abc123 sk-abcdefghijk');
    expect(cleaned.contains('token=abc123') || cleaned.contains('sk-abcdef'), isFalse);
    final t = MozeWorkflowTemplate(
      id: 'w1', title: '报价摘要', filterTerms: const ['报价'],
      formatLine: '- {index}. {title}（{source}）', fileName: 'quote-summary.md',
      createdAtMs: 1,
    );
    final selected = selectMozeWorkflowSources(t, [
      {'title': '报价 A', 'content': '120', 'source': 'chat'},
      {'title': '天气', 'content': '晴', 'source': 'note'},
    ]);
    expect(selected.length, 1);
    final md = renderMozeWorkflowMarkdown(t, selected, nowMs: 1000);
    expect(md.contains('报价 A') && !md.contains('天气'), isTrue);

    // Export through real channel host mock writing real file on temp disk.
    final tmp = Directory.systemTemp.createTempSync('moze-wf-export-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map ? Map<String, Object?>.from(call.arguments as Map) : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null, 'workspaceEpoch': 1, 'workspaceSwitching': false};
        case 'getSurfaceSnapshot':
          return {
            'workspaceRoot': tmp.path, 'fileActionProtocol': 1, 'fileOps': ['move', 'actionLedger'],
            'files': const [], 'error': null,
          };
        case 'createWorkspaceFileText':
          final f = File('${args['directory']}/${args['fileName']}');
          f.writeAsStringSync('${args['text']}');
          final st = f.statSync();
          return {
            'path': f.path, 'name': f.uri.pathSegments.last, 'size': st.size,
            'modified': st.modified.millisecondsSinceEpoch,
            'sha256': sha256HexOfString(f.readAsStringSync()),
          };
        case 'readFilePreview':
          return File('${args['path']}').readAsStringSync();
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null));
    final host = const ChannelIuiBatchHost();
    final env = await IuiBatchEnvironment.load(host);
    expect(env.supported, isTrue);
    final rec = await host.createWorkspaceFileText({
      'workspaceRoot': tmp.path, 'directory': tmp.path, 'fileName': t.safeFileName(), 'text': md, 'actionId': 'wfe1',
    });
    final back = await host.readFilePreview({'path': rec['path']});
    expect(back, md);
  });

  test('intake merge suggestion shows differences and merges only chosen fields', () {
    final base = DateTime.now().millisecondsSinceEpoch;
    final old = MozeActionDraft(
      id: 'old', workspace: 'local', rawText: 'a', receivedAtMs: base, tzOffsetMinutes: 480,
      title: '周五报价会', startAtMs: base + 3600000, location: '会议室 A',
    );
    final incoming = MozeActionDraft(
      id: 'new', workspace: 'local', rawText: 'b', receivedAtMs: base, tzOffsetMinutes: 480,
      title: '周五报价会', startAtMs: base + 5400000, location: '会议室 A',
    );
    final suggestions = findMozeIntakeMergeSuggestions(incoming: incoming, existing: [old]);
    expect(suggestions, hasLength(1));
    expect(suggestions.single.differences.any((d) => d.label == '开始时间'), isTrue);
    final mergedOnlyMaterials = applyMozeIntakeMerge(incoming, old, overwriteFields: const {});
    expect(mergedOnlyMaterials.startAtMs, incoming.startAtMs, reason: 'unchecked field not silently overwritten');
    final mergedTime = applyMozeIntakeMerge(incoming, old, overwriteFields: {'startAtMs'});
    expect(mergedTime.startAtMs, old.startAtMs);
    expect(mergedTime.confirmed, isFalse);
  });

  testWidgets('PersonalToolsPage renders 320 large-text dark and macOS wide without overflow across tabs', (t) async {
    addTearDown(t.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'getWidgetState') return <String, Object?>{};
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null));
    for (final variant in [
      (w: 320.0, scale: 1.35, brightness: Brightness.dark, platform: TargetPlatform.android),
      (w: 1100.0, scale: 1.0, brightness: Brightness.light, platform: TargetPlatform.macOS),
    ]) {
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(variant.w, 1800);
      await t.pumpWidget(MaterialApp(
        theme: buildMozeTheme(variant.brightness, amoled: false, platform: variant.platform),
        home: MediaQuery(
          data: MediaQueryData(size: Size(variant.w, 1800), textScaler: TextScaler.linear(variant.scale)),
          child: const MozePersonalToolsPage(workspaceScope: 'local', initialTab: 0),
        ),
      ));
      for (var i = 0; i < 12; i++) { await t.pump(const Duration(milliseconds: 50)); }
      expect(t.takeException(), isNull);
      for (final tab in ['出行决策', '协作分工', '流程模板', '复习错题']) {
        final tabFinder = find.text(tab);
        await t.ensureVisible(tabFinder);
        await t.pump();
        final center = t.getCenter(tabFinder);
        expect(center.dx, greaterThanOrEqualTo(0), reason: 'tab $tab must be on-screen at w=${variant.w}');
        expect(center.dx, lessThanOrEqualTo(variant.w), reason: 'tab $tab must fit viewport at w=${variant.w}');
        await t.tap(tabFinder);
        for (var i = 0; i < 10; i++) { await t.pump(const Duration(milliseconds: 40)); }
        expect(t.takeException(), isNull, reason: 'overflow-free at tab $tab w=${variant.w}');
      }
      expect(find.byType(MozePersonalToolsPage), findsOneWidget);
    }
  });
}
