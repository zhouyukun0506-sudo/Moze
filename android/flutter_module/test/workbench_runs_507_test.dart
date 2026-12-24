import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;
import 'package:openmausbot_flutter/widgets/task_run_summary.dart'
    show mozeTaskRunTarget;

Map<String, Object?> _run(
  String id, {
  bool latest = false,
  String status = 'failed',
  String? failedLabel,
  String? lastOkLabel,
}) =>
    {
      'id': id,
      'turnId': id,
      'status': status,
      'latest': latest,
      'failedStep': status == 'failed'
          ? {
              'index': 1,
              'id': 'step-$id',
              'label': failedLabel ?? 'step-$id',
              'state': 'failed',
              'at': 2,
              'sideEffect': false,
            }
          : null,
      'lastSuccessfulStep': lastOkLabel == null
          ? null
          : {
              'index': 0,
              'id': 'ok-$id',
              'label': lastOkLabel,
              'state': 'ok',
              'at': 1,
              'sideEffect': false,
            },
      'steps': const [],
      'artifacts': const [],
      'executor': {'device': 'workspace', 'surface': 'local'},
      'retry': {
        'reread': {'enabled': false, 'reason': ''},
        'step': {'enabled': false, 'reason': ''},
        'stepId': null,
        'task': {'enabled': false, 'reason': ''},
        'verifyFirst': false,
        'reason': '',
      },
      'diagnostics': {
        'category': 'unknown',
        'steps': [],
        'serverVersion': '0.5.7'
      },
      'failureAction': null,
    };

Map<String, Object?> _event(String id, String text, {int at = 1}) => {
      'id': id,
      'at': at,
      'role': 'bot',
      'kind': 'text',
      'text': text,
    };

class _WorkHost {
  _WorkHost() {
    tasks = [
      {
        'botId': 'b',
        'botName': 'Lab',
        'threadId': 'th',
        'title': 'Atlas task',
        'status': 'failed',
        'model': 'Moze',
        'updated': 1700000000000,
      }
    ];
    runs = [
      _run('run-new', latest: true, failedLabel: 'new-failed-step'),
    ];
    events = [_event('e-new', 'Newest event', at: 3)];
  }

  List<Map<String, Object?>> tasks = [];
  List<Map<String, Object?>> runs = [];
  List<Map<String, Object?>> events = [];
  List<Map<String, Object?>> olderEvents = [];
  List<Map<String, Object?>> olderRuns = [];
  bool runsEarlier = false;
  bool olderEarlier = false;
  Object? detailError;
  Object? olderError;
  int olderErrorsRemaining = 0;
  Completer<void>? olderGate;
  Map<String, Object?>? noticeTurn;
  bool nextOlderEmpty = false;
  final calls = <Map<String, Object?>>[];
  int detailErrorCount = 0;

  Iterable<Map<String, Object?>> requested(String action) =>
      calls.where((call) => call['action'] == action);

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    if (call.method != 'mozeWorkbench') return null;
    calls.add(args);
    switch (args['action']) {
      case 'list':
        return {
          'revision': 1,
          'bots': [
            {'id': 'b', 'name': 'Lab', 'projects': []}
          ],
          'tasks': tasks,
          'notices': [],
          'reviews': [],
          'related': [],
          'cursor': null,
          'total': tasks.length,
          'capabilities': {'listPages': 0, 'unresolved': 0, 'noticeTurn': 1},
        };
      case 'detail':
        if (detailErrorCount > 0) {
          detailErrorCount--;
          throw PlatformException(code: 'workbench', message: '$detailError');
        }
        if (detailError != null) {
          throw PlatformException(code: 'workbench', message: '$detailError');
        }
        final task = tasks.firstWhere(
            (row) =>
                row['botId'] == args['botId'] &&
                row['threadId'] == args['threadId'],
            orElse: () => tasks.isEmpty ? <String, Object?>{} : tasks.first);
        return {
          'botId': args['botId'],
          'threadId': args['threadId'],
          'title': task['title'] ?? 'Atlas task',
          'botName': task['botName'] ?? 'Lab',
          'status': task['status'] ?? 'failed',
          'runs': runs,
          'runsEarlier': runsEarlier,
          'events': events,
          'earlier': olderEvents.isNotEmpty || olderEarlier || runsEarlier,
          'busy': false,
          'revision': 1,
          'model': 'Moze',
          'lastEvent': events.isNotEmpty ? events.first['id'] : 'none',
          if (noticeTurn != null) 'noticeTurn': noticeTurn,
        };
      case 'detailEvents':
        if (olderGate != null) await olderGate!.future;
        if (olderErrorsRemaining > 0) {
          olderErrorsRemaining--;
          throw PlatformException(
              code: 'workbench', message: '${olderError ?? 'offline'}');
        }
        if (nextOlderEmpty) {
          nextOlderEmpty = false;
          return {
            'botId': args['botId'],
            'threadId': args['threadId'],
            'events': const [],
            'runs': const [],
            'earlier': false,
          };
        }
        final page = {
          'botId': args['botId'],
          'threadId': args['threadId'],
          'events': olderEvents,
          'runs': olderRuns,
          'earlier': olderEarlier,
        };
        olderRuns = const [];
        olderEvents = const [];
        olderEarlier = false;
        return page;
      case 'taskPulse':
        return {'pulse': 'p', 'now': 1700000000000};
      default:
        return {};
    }
  }
}

Future<void> _flush(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpWorkbench(
  WidgetTester tester,
  _WorkHost host, {
  Map<String, Object?>? initialTarget,
  Future<void> Function(String, String?)? onChat,
  Future<void> Function(String, String?, String?)? onChatAt,
  Size size = const Size(420, 900),
}) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
  });
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: WorkbenchPage(
        active: true,
        initialTarget: initialTarget,
        onChat: onChat ?? (_, __) async {},
        onChatAt: onChatAt,
        onRoute: (_) async {},
        onTemplate: (_) async {},
      ),
    ),
  ));
  await _flush(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _flush(tester, frames: 12);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'same conversation with >=3 runs finds the exact cross-page run and expands its failed step',
      (tester) async {
    final host = _WorkHost()
      ..runs = [
        _run('run-new', latest: true, failedLabel: 'new-failed-step'),
        _run('run-mid', failedLabel: 'mid-failed-step'),
      ]
      ..events = [_event('e-new', 'Newest event', at: 4)]
      ..olderRuns = [
        _run('run-old',
            failedLabel: 'old-failed-step', lastOkLabel: 'old-prepare'),
      ]
      ..olderEvents = [_event('e-old', 'Old event', at: 1)]
      ..olderEarlier = false
      ..runsEarlier = true;
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'title': 'Atlas task',
        'runId': 'run-old',
      },
    );
    expect(host.requested('detail').single['runId'], 'run-old');
    expect(host.requested('detailEvents'), hasLength(1));
    expect(host.requested('detailEvents').single['before'], 'e-new');
    expect(host.requested('detailEvents').single['runId'], 'run-old');
    final step =
        tester.widget<Text>(find.byKey(const ValueKey('run-failed-step')));
    expect(step.data, 'old-failed-step');
    expect(find.text('new-failed-step'), findsNothing);
    expect(find.text('mid-failed-step'), findsNothing);
    expect(find.byKey(const ValueKey('run-target-status')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'stop halts a long run scan; retry then selects the old failed run',
      (tester) async {
    final host = _WorkHost()
      ..runs = [
        _run('run-new', latest: true, failedLabel: 'new-failed-step'),
        _run('run-mid', failedLabel: 'mid-failed-step'),
      ]
      ..events = [_event('e-new', 'Newest event', at: 4)]
      ..olderRuns = [_run('run-old', failedLabel: 'old-failed-step')]
      ..olderEvents = [_event('e-old', 'Old event', at: 1)]
      ..runsEarlier = true
      ..olderGate = Completer<void>();
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'runId': 'run-old',
      },
    );
    // While loading, the target card is shown and no wrong run is selected.
    expect(find.byKey(const ValueKey('run-target-status')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    expect(find.text('new-failed-step'), findsNothing);
    expect(find.byKey(const ValueKey('stop-locate-run')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('stop-locate-run')));
    await _flush(tester);
    host.olderGate!.complete();
    await _flush(tester);
    // Stopped: the page that arrived late was not applied to the selection.
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    expect(find.text('old-failed-step'), findsNothing);
    expect(find.byKey(const ValueKey('run-target-status')), findsOneWidget);
    // Retry locates the target from the loaded pages.
    await _tap(tester, find.byKey(const ValueKey('retry-locate-run')));
    expect(
        tester.widget<Text>(find.byKey(const ValueKey('run-failed-step'))).data,
        'old-failed-step');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'history load failure keeps the target and retry loads the old run',
      (tester) async {
    final host = _WorkHost()
      ..runs = [_run('run-new', latest: true, failedLabel: 'new-failed-step')]
      ..events = [_event('e-new', 'Newest event', at: 4)]
      ..olderRuns = [_run('run-old', failedLabel: 'old-failed-step')]
      ..olderEvents = [_event('e-old', 'Old event', at: 1)]
      ..runsEarlier = true
      ..olderErrorsRemaining = 1
      ..olderError = 'offline';
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'runId': 'run-old',
      },
    );
    expect(find.byKey(const ValueKey('run-target-status')), findsOneWidget);
    expect(find.textContaining('Earlier records could not be loaded'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('run-locate-reason')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('retry-locate-run')));
    expect(host.requested('detailEvents'), hasLength(2));
    expect(
        tester.widget<Text>(find.byKey(const ValueKey('run-failed-step'))).data,
        'old-failed-step');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('load earlier activity pages events without leaving the detail',
      (tester) async {
    final host = _WorkHost()
      ..events = [_event('e-new', 'Newest event', at: 4)]
      ..olderEvents = [_event('e-old', 'Old event', at: 1)]
      ..olderEarlier = true;
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'runId': 'run-new',
      },
    );
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('load-older-activity')), 160,
        scrollable: find.byType(Scrollable).last);
    await tester.pump();
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('load-older-activity')), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('load-older-activity')), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('load-older-activity')));
    expect(host.requested('detailEvents'), hasLength(1));
    expect(host.requested('detailEvents').single['before'], 'e-new');
    expect(find.text('Old event'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'missing run never falls back to the latest successful run and keeps the target',
      (tester) async {
    final host = _WorkHost()
      ..runs = [
        _run('run-latest',
            latest: true, status: 'done', lastOkLabel: 'latest-success-marker'),
      ]
      ..events = [_event('e-new', 'Newest event', at: 4)]
      ..runsEarlier = true
      ..nextOlderEmpty = true;
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'runId': 'run-deleted',
      },
    );
    expect(find.byKey(const ValueKey('run-target-missing')), findsOneWidget);
    expect(
        find.text(
            'This run was not found in saved history. The task and target are kept.'),
        findsOneWidget);
    expect(find.textContaining('Target run: run-deleted'), findsOneWidget);
    // No summary is shown for the latest successful run.
    expect(find.byKey(const ValueKey('run-last-success')), findsNothing);
    expect(find.text('latest-success-marker'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'deleted, offline and revoked task errors are explained separately',
      (tester) async {
    final host = _WorkHost();
    const cases = <String, String>{
      'No such conversation': 'deleted or archived',
      'offline: connection failed': 'could not be reached',
      '403 permission revoked': 'was revoked',
    };
    for (final entry in cases.entries) {
      host
        ..detailError = entry.key
        ..calls.clear();
      await _pumpWorkbench(
        tester,
        host,
        initialTarget: const {
          'botId': 'b',
          'threadId': 'th',
          'runId': 'run-old',
        },
      );
      expect(find.textContaining(entry.value), findsOneWidget,
          reason: entry.key);
      expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('conflicting run/turn ids open nothing and explain the conflict',
      (tester) async {
    final host = _WorkHost();
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'runId': 'run-A',
        'turnId': 'run-B',
      },
    );
    expect(find.textContaining('identifiers conflict'), findsOneWidget);
    expect(host.requested('detail'), isEmpty);
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('notice turn conflicting with the run id opens no run',
      (tester) async {
    final host = _WorkHost()
      ..runs = [
        _run('run-new', latest: true, failedLabel: 'new-failed-step'),
        _run('run-a', failedLabel: 'a-failed-step'),
      ]
      ..noticeTurn = {
        'id': 'notice-A',
        'turnId': 'turn-other',
        'message': 'm-x',
        'success': false,
      };
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'runId': 'run-a',
        'noticeId': 'notice-A',
      },
    );
    expect(find.byKey(const ValueKey('run-target-missing')), findsOneWidget);
    expect(find.textContaining('conflict'), findsOneWidget);
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'task notice run detail still opens the exact chat message via Open chat',
      (tester) async {
    final host = _WorkHost()
      ..runs = [_run('run-a', latest: true, failedLabel: 'a-failed-step')]
      ..noticeTurn = {
        'id': 'notice-A',
        'turnId': 'run-a',
        'message': 'm-notice',
        'success': false,
        'text': 'Original failure',
      };
    final chats = <String?>[];
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: mozeTaskRunTarget(
        botId: 'b',
        threadId: 'th',
        noticeId: 'notice-A',
      ),
      onChatAt: (bot, thread, message) async => chats.add(message),
    );
    expect(find.byKey(const ValueKey('notice-exact-turn')), findsOneWidget);
    await _tap(tester, find.text('Open chat'));
    expect(chats, ['m-notice']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'unresolved notice id opens no run instead of the latest successful run',
      (tester) async {
    final host = _WorkHost()
      ..runs = [
        _run('run-latest',
            latest: true, status: 'done', lastOkLabel: 'latest-success-marker'),
      ]
      ..events = [_event('e-new', 'Newest event', at: 4)];
    await _pumpWorkbench(
      tester,
      host,
      initialTarget: mozeTaskRunTarget(
        botId: 'b',
        threadId: 'th',
        noticeId: 'notice-missing',
      ),
    );
    expect(find.byKey(const ValueKey('run-target-missing')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-last-success')), findsNothing);
    expect(find.text('latest-success-marker'), findsNothing);
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
