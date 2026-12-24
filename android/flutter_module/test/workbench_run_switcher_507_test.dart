import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/task_run_summary.dart';

Map<String, Object?> _step(String label, String state) =>
    <String, Object?>{'label': label, 'state': state};

Map<String, Object?> _artifact(String id, String name, String kind) =>
    <String, Object?>{
      'id': id,
      'messageId': 'm-' + id,
      'ordinal': 0,
      'name': name,
      'kind': kind,
    };

Map<String, Object?> _run({
  required String id,
  required String status,
  bool latest = false,
  int? startedAt,
  int? endedAt,
  List<Map<String, Object?>> steps = const [],
  List<Map<String, Object?>> artifacts = const [],
  Map<String, Object?> executor = const {
    'device': 'workspace',
    'surface': 'local'
  },
}) =>
    <String, Object?>{
      'id': id,
      'turnId': id,
      'status': status,
      'latest': latest,
      'startedAt': startedAt,
      'endedAt': endedAt,
      'failedStep': steps.where((s) => s['state'] == 'failed').lastOrNull,
      'lastSuccessfulStep': steps.where((s) => s['state'] == 'ok').lastOrNull,
      'steps': steps,
      'stepsKnown': steps.isNotEmpty,
      'artifacts': artifacts,
      'executor': executor,
      'retry': {
        'reread': {'enabled': false, 'reason': ''},
        'step': {'enabled': false, 'reason': ''},
        'stepId': null,
        'task': {'enabled': false, 'reason': ''},
        'verifyFirst': false,
        'reason': '',
      },
      'diagnostics': {
        'category': 'none',
        'steps': const <String>[],
        'serverVersion': '0.5.7',
      },
      'failureAction': null,
    };

class _PanelState {
  _PanelState(String? initial, {String? anchor})
      : selected = initial,
        anchorId = anchor ?? initial;
  String? selected;
  String? anchorId;
  MozeRunHistoryScope scope = MozeRunHistoryScope.all;
}

Future<void> _pumpPanel(
  WidgetTester tester,
  List<Map<String, Object?>> runs,
  _PanelState panel, {
  String? targetId,
  bool legacyNotice = false,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: StatefulBuilder(
        builder: (context, setState) => SingleChildScrollView(
          child: TaskRunPanel(
            runs: runs,
            selectedRunId: panel.selected,
            anchorRunId: panel.anchorId,
            runScope: panel.scope,
            targetId: targetId,
            legacyNotice: legacyNotice,
            onSelectScope: (scope, run) {
              setState(() {
                panel.scope = scope;
                final id = run?['id'] as String?;
                if (id != null) panel.selected = id;
              });
            },
            onSelectRun: (run) {
              setState(() {
                final id = run['id'] as String?;
                panel.selected = id;
                panel.anchorId = id;
              });
            },
            onAction: (_) async {},
            onOpenFiles: () async {},
            onViewSource: (_, __) async {},
            onReloadResult: (_) async {},
            onRetryStep: (_) async {},
            onRetryTask: (_) async {},
            onCopyDiagnostics: (_) async {},
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'run switcher offers current, previous and all runs with metadata',
      (tester) async {
    final failed = _run(
      id: 'run-a',
      status: 'failed',
      startedAt: 1000,
      endedAt: 1900,
      steps: [_step('Read code', 'ok'), _step('Run checks', 'failed')],
      artifacts: [_artifact('a1', 'report.md', 'file')],
    );
    final done = _run(
      id: 'run-b',
      status: 'done',
      latest: true,
      startedAt: 2000,
      endedAt: 2900,
      steps: [_step('Read code', 'ok'), _step('Run checks', 'ok')],
      artifacts: [_artifact('b1', 'patch.diff', 'file')],
      executor: const {'device': 'workspace', 'surface': 'host'},
    );
    final panel = _PanelState('run-b');
    await _pumpPanel(tester, [done, failed], panel);

    expect(find.byKey(const ValueKey('run-scope-current')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-scope-previous')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-scope-all')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-chip-run-b')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-chip-run-a')), findsOneWidget);

    final timeB =
        tester.widget<Text>(find.byKey(const ValueKey('run-chip-time-run-b')));
    expect(timeB.data, isNotEmpty);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-chip-device-run-b')))
          .data,
      contains('Paired Mac'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-chip-result-run-b')))
          .data,
      'Completed',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-chip-artifacts-run-b')))
          .data,
      contains('1'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-chip-device-run-a')))
          .data,
      contains('This device'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-chip-result-run-a')))
          .data,
      'Failed',
    );

    await tester.tap(find.byKey(const ValueKey('run-scope-previous')));
    await tester.pumpAndSettle();
    expect(panel.selected, 'run-a');
    expect(find.byKey(const ValueKey('run-chip-run-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-chip-run-b')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('run-scope-current')));
    await tester.pumpAndSettle();
    expect(panel.selected, 'run-b');
    expect(find.byKey(const ValueKey('run-chip-run-b')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('run-scope-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('run-chip-run-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-chip-run-b')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('run-chip-run-a')));
    await tester.pumpAndSettle();
    expect(panel.selected, 'run-a');
    final previousChip = tester
        .widget<ChoiceChip>(find.byKey(const ValueKey('run-scope-previous')));
    expect(previousChip.onSelected, isNull);
  });

  testWidgets(
      'delta shows newly succeeded steps and new artifacts when relation is verifiable',
      (tester) async {
    final failed = _run(
      id: 'run-a',
      status: 'failed',
      startedAt: 1000,
      endedAt: 1900,
      steps: [
        _step('Read code', 'ok'),
        _step('Run checks', 'failed'),
        _step('Write report', 'failed'),
      ],
      artifacts: [_artifact('a1', 'report.md', 'file')],
    );
    final done = _run(
      id: 'run-b',
      status: 'done',
      latest: true,
      startedAt: 2000,
      endedAt: 2900,
      steps: [
        _step('Read code', 'ok'),
        _step('Run checks', 'ok'),
        _step('Write report', 'failed'),
        _step('Render page', 'ok'),
      ],
      artifacts: [
        _artifact('b1', 'report.md', 'file'),
        _artifact('b2', 'new.png', 'image'),
      ],
    );
    await _pumpPanel(tester, [done, failed], _PanelState('run-b'));
    expect(find.byKey(const ValueKey('run-delta-card')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-delta-new-success')))
          .data,
      contains('Run checks'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-delta-new-success')))
          .data,
      contains('Render page'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-delta-still-failed')))
          .data,
      contains('Write report'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-delta-new-artifacts')))
          .data,
      contains('new.png'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('run-delta-rewritten')))
          .data,
      contains('report.md'),
    );
  });

  testWidgets(
      'delta falls back to each run facts when relation cannot be verified',
      (tester) async {
    final failed = _run(
      id: 'run-a',
      status: 'failed',
      steps: [_step('Run checks', 'failed')],
      artifacts: [_artifact('a1', 'report.md', 'file')],
    );
    final done = _run(
      id: 'run-b',
      status: 'done',
      latest: true,
      steps: [_step('Run checks', 'ok')],
      artifacts: [_artifact('b1', 'patch.diff', 'file')],
    );
    await _pumpPanel(tester, [done, failed], _PanelState('run-b'));
    expect(find.byKey(const ValueKey('run-delta-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-delta-unverified')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-delta-new-success')), findsNothing);
    final facts = tester
        .widget<Text>(find.byKey(const ValueKey('run-delta-facts')))
        .data!;
    expect(facts, contains('Failed'));
    expect(facts, contains('Completed'));
    expect(facts, contains('1'));
  });

  testWidgets('oldest run has no previous comparison and no fabricated delta',
      (tester) async {
    final only = _run(
      id: 'run-only',
      status: 'failed',
      latest: true,
      startedAt: 1000,
      endedAt: 1900,
      steps: [_step('Run checks', 'failed')],
    );
    await _pumpPanel(tester, [only], _PanelState('run-only'));
    expect(find.byKey(const ValueKey('run-delta-card')), findsNothing);
    final previousChip = tester
        .widget<ChoiceChip>(find.byKey(const ValueKey('run-scope-previous')));
    expect(previousChip.onSelected, isNull);
  });
}
