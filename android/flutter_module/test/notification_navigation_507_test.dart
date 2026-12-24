import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage, HomeShell;
import 'package:openmausbot_flutter/widgets/task_run_summary.dart'
    show MozeTaskOpenIssue, mozeClassifyTaskOpenIssue, mozeTaskRunTarget;
import 'package:openmausbot_flutter/workspace_resume.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

Map<String, Object?> _run(String id,
        {bool latest = false,
        String status = 'failed',
        String? failedLabel = 'upload-file'}) =>
    {
      'id': id,
      'turnId': id,
      'status': status,
      'latest': latest,
      'failedStep': status == 'failed'
          ? {
              'index': 1,
              'id': 'step-$id',
              'label': failedLabel,
              'state': 'failed',
              'at': 2,
              'sideEffect': false,
            }
          : null,
      'lastSuccessfulStep': {
        'index': 1,
        'id': 'ok',
        'label': 'prepare',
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

class _TaskHost {
  Map<String, Object?> launch = const {'showWelcome': false};
  String? pendingEventId;
  String? activeId;
  List<Map<String, Object?>> peers = [
    {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
    {'id': 'mac-B', 'label': 'Studio', 'state': 'connected', 'online': true},
  ];
  Map<String, Object?>? preference;
  final calls = <String>[];
  final consumed = <String>[];
  final switches = <String?>[];
  final workbenchInputs = <Map<String, Object?>>[];
  final writeCalls = <String>[];
  int detailReads = 0;
  Completer<void>? detailGate;

  Map<String, Object?> get workspace => activeId == null
      ? {'mode': 'local', 'id': null}
      : {
          'mode': 'mac',
          'id': activeId,
          'label': activeId == 'mac-A' ? 'Office' : 'Studio',
        };

  Map<String, Object?> _home() => {
        'activeWorkspace': workspace,
        'running': true,
        'threads': activeId == null ? [] : [],
        'bots': activeId == null
            ? [
                {'id': 'bot-1', 'name': 'Local assistant', 'threadId': 't-1'}
              ]
            : [
                {
                  'id': '$activeId-bot',
                  'name': 'Assistant on $activeId',
                  'threadId': '$activeId-thread',
                  'tasks': [
                    {'threadId': '$activeId-thread', 'title': 'Trip plan'}
                  ],
                }
              ],
      };

  Map<String, Object?> _detail(Map<String, Object?> args) {
    final noticeId = args['noticeId'];
    final runRef = args['runId'];
    final runs = [
      _run('turn-B', latest: runRef != 'turn-B', status: 'done'),
      _run('turn-A', latest: runRef == 'turn-A', status: 'failed'),
    ];
    final noticeTurn = noticeId == 'notice-A'
        ? {
            'id': 'notice-A',
            'turnId': 'turn-A',
            'message': 'm-run-a',
            'success': false,
            'text': 'Upload failed',
            'at': 2,
          }
        : null;
    return {
      'botId': args['botId'],
      'threadId': args['threadId'],
      'title': 'Trip plan',
      'botName': 'Assistant',
      'status': 'failed',
      'runs': runs,
      'runsEarlier': false,
      'events': [
        {
          'id': 'r1',
          'at': 2,
          'role': 'bot',
          'kind': 'text',
          'text': 'Old result'
        },
        {'id': 'u1', 'at': 1, 'role': 'user', 'kind': 'text', 'text': 'Run it'},
      ],
      'earlier': false,
      'busy': false,
      'revision': 1,
      'model': 'Moze',
      'lastEvent': 'r1',
      if (noticeTurn != null) 'noticeTurn': noticeTurn,
    };
  }

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getLaunchTarget':
        return Map<String, Object?>.from(launch);
      case 'consumeLaunchTarget':
        final id = '${args['eventId'] ?? ''}';
        consumed.add(id);
        if (id.isNotEmpty && id == pendingEventId) {
          pendingEventId = null;
          launch = const {'showWelcome': false};
          return true;
        }
        return false;
      case 'completeWelcome':
        return true;
      case 'getActiveWorkspace':
        return workspace;
      case 'getComputerConnections':
        return peers;
      case 'getPrimaryCore':
        return preference;
      case 'getHomeSnapshot':
        return _home();
      case 'setActiveWorkspace':
        final requested = args['id'] as String?;
        switches.add(requested);
        activeId = requested;
        return workspace;
      case 'getSurfaceSnapshot':
        return {
          'activeWorkspace': workspace,
          'needsYou': [],
          'activity': [],
          'conversations': [],
          'unreadCount': 0,
        };
      case 'mozeWorkbench':
        workbenchInputs.add(args);
        final action = args['action'];
        if (action == 'detail') {
          detailReads++;
          if (detailGate != null) await detailGate!.future;
          return _detail(args);
        }
        if (action == 'detailEvents') {
          return {
            'botId': args['botId'],
            'threadId': args['threadId'],
            'events': [],
            'runs': [],
            'earlier': false,
          };
        }
        if (action == 'list') {
          return {
            'revision': 1,
            'bots': [
              {'id': 'bot-1', 'name': 'Assistant', 'projects': []},
              {'id': 'mac-A-bot', 'name': 'Assistant', 'projects': []},
            ],
            'tasks': [
              {
                'botId': args['botId'] ?? 'bot-1',
                'botName': 'Assistant',
                'threadId': 't-1',
                'title': 'Trip plan',
                'status': 'failed',
                'updated': 1700000000000,
                'model': 'Moze',
                'unread': false,
              }
            ],
            'notices': [],
            'reviews': [],
            'related': [],
            'cursor': null,
            'total': 1,
            'capabilities': {'listPages': 0, 'unresolved': 0, 'noticeTurn': 1},
          };
        }
        if (action == 'taskPulse') {
          return {'pulse': 'p', 'now': 1700000000000};
        }
        if (action == 'retryRun' ||
            action == 'readNotice' ||
            action == 'watch' ||
            action == 'policy') {
          writeCalls.add('mozeWorkbench:$action');
        }
        return {};
      case 'getChatSnapshot':
        return {
          'botId': args['botId'] ?? 'bot-1',
          'groupId': '',
          'threadId': args['threadId'] ?? 't-1',
          'threads': [],
          'messages': [
            {'id': 'm-1', 'role': 'user', 'text': 'Hello'}
          ],
          'busy': false,
        };
      case 'getWidgetState':
      case 'getChatDraft':
      case 'getChatAttachmentsDraft':
        return null;
      case 'mozeStopRun':
      case 'mozeContinueRun':
      case 'sendChatMessage':
      case 'saveWidgetState':
        writeCalls.add(call.method);
        return null;
      default:
        return null;
    }
  }
}

Future<void> _flush(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpHome(WidgetTester tester, _TaskHost host) async {
  MozeWorkspaceResumeStore.resetForTesting();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
    MozeAssistant700Store.shared.resetForTest();
  });
  await tester.binding.setSurfaceSize(const Size(390, 840));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'dark',
      language: 'en',
      onLanguageChanged: (_) {},
    ),
  ));
  await _flush(tester);
}

void _pushEvent(_TaskHost host, Map<String, Object?> target) {
  final id = target['eventId'] as String;
  host.launch = Map<String, Object?>.from(target);
  host.pendingEventId = id;
  handleMozeLaunchMethodCall(MethodCall('launchTargetChanged', target));
}

Future<void> _chooseWorkspace(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  if (find.text(label).evaluate().isEmpty) {
    // The sheet may include the resume card and scroll; bring later rows in.
    await tester.drag(find.byType(ListView).last, const Offset(0, -320));
    await tester.pump(const Duration(milliseconds: 300));
  }
  final choice = find
      .descendant(of: find.byType(ListTile), matching: find.text(label))
      .last;
  await tester.ensureVisible(choice);
  await tester.tap(choice);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Map<String, Object?> _taskTarget({
  String eventId = 'evt-task-a',
  String? workspace = 'local',
  String? deviceId,
  String botId = 'bot-1',
  String threadId = 't-1',
  String? runId = 'turn-A',
  String? turnId = 'turn-A',
  String? noticeId = 'notice-A',
  bool fromNotification = true,
}) =>
    {
      'eventId': eventId,
      if (workspace != null) 'workspace': workspace,
      if (deviceId != null) 'deviceId': deviceId,
      'botId': botId,
      'threadId': threadId,
      if (runId != null) 'runId': runId,
      if (turnId != null) 'turnId': turnId,
      if (noticeId != null) 'noticeId': noticeId,
      'fromNotification': fromNotification,
      'showWelcome': false,
    };

void main() {
  test('launch target parses exact run ids and rejects conflicts', () {
    final parsed = MozeLaunchTarget.parse({
      'eventId': 'evt-1',
      'workspace': 'local',
      'botId': 'bot-1',
      'threadId': 't-1',
      'runId': 'turn-A',
      'turnId': 'turn-A',
      'noticeId': 'notice-A',
      'messageId': 'msg-1',
      'fromNotification': true,
    })!;
    expect(parsed.opensTaskRun, isTrue);
    expect(parsed.effectiveRunId, 'turn-A');
    expect(parsed.noticeId, 'notice-A');
    expect(parsed.isLegacyNotification, isFalse);

    final legacy = MozeLaunchTarget.parse({
      'eventId': 'evt-old',
      'botId': 'bot-1',
      'threadId': 't-1',
      'fromNotification': true,
    })!;
    expect(legacy.opensTaskRun, isFalse);
    expect(legacy.isLegacyNotification, isTrue);

    for (final invalid in <Map<String, Object?>>[
      {'botId': 'b', 'threadId': 't', 'runId': 'turn-A', 'turnId': 'turn-B'},
      {'runId': 'turn-A'},
      {'noticeId': 'notice-A'},
      {'botId': 'b', 'threadId': 't', 'turnId': 'bad\nid'},
      {'botId': 'b', 'threadId': 't', 'noticeId': 'x' * 201},
    ]) {
      expect(MozeLaunchTarget.parse(invalid), isNull, reason: '$invalid');
    }
  });

  test('task target helper stays in parity with the parser', () {
    final map = mozeTaskRunTarget(
      botId: 'b',
      threadId: 't',
      runId: 'turn-A',
      turnId: 'turn-A',
      noticeId: 'notice-A',
      eventId: 'evt-1',
    );
    final parsed = MozeLaunchTarget.parse(map)!;
    expect(parsed.runId, 'turn-A');
    expect(parsed.noticeId, 'notice-A');
    expect(parsed.opensTaskRun, isTrue);
    final legacy = MozeLaunchTarget.parse(
        mozeTaskRunTarget(botId: 'b', threadId: 't', legacyNotice: true))!;
    expect(legacy.isLegacyNotification, isFalse,
        reason: 'legacyNotice map needs fromNotification from the host');
  });

  test(
      'task open failure classifier separates deleted/offline/revoked/conflict',
      () {
    expect(
        mozeClassifyTaskOpenIssue(PlatformException(
            code: 'workbench', message: 'No such conversation')),
        MozeTaskOpenIssue.deleted);
    expect(
        mozeClassifyTaskOpenIssue(
            PlatformException(code: 'x', message: '403 owner access revoked')),
        MozeTaskOpenIssue.revoked);
    expect(
        mozeClassifyTaskOpenIssue(
            PlatformException(code: 'x', message: '标识冲突 identifiers conflict')),
        MozeTaskOpenIssue.conflict);
    expect(
        mozeClassifyTaskOpenIssue(
            PlatformException(code: 'x', message: 'offline / timeout')),
        MozeTaskOpenIssue.offline);
  });

  testWidgets(
      'cold task notification opens the exact failed run, acknowledges once and ignores duplicate runtime delivery',
      (tester) async {
    final host = _TaskHost()..launch = _taskTarget();
    final launch = host.launch;
    host.pendingEventId = 'evt-task-a';
    await _pumpHome(tester, host);
    expect(find.text('Task details'), findsOneWidget);
    expect(find.byType(FlutterChatPage), findsNothing);
    final failed =
        tester.widget<Text>(find.byKey(const ValueKey('run-failed-step')));
    expect(failed.data, 'upload-file');
    expect(
        host.workbenchInputs.any((input) =>
            input['action'] == 'detail' &&
            input['runId'] == 'turn-A' &&
            input['noticeId'] == 'notice-A' &&
            input['botId'] == 'bot-1' &&
            input['threadId'] == 't-1'),
        isTrue);
    expect(host.consumed, ['evt-task-a']);
    final detailReads = host.detailReads;
    // The same event delivered on the runtime channel after the startup arg
    // must not open the task a second time.
    handleMozeLaunchMethodCall(MethodCall('launchTargetChanged', launch));
    await _flush(tester);
    expect(host.detailReads, detailReads);
    expect(host.consumed.where((id) => id == 'evt-task-a').length, 1);
    // Viewing the old run triggers no retry/approval/read/continue writes.
    expect(host.writeCalls, isEmpty);
    expect(
        host.workbenchInputs
            .where((input) => const {
                  'retryRun',
                  'readNotice',
                  'watch',
                  'policy'
                }.contains(input['action']))
            .isEmpty,
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'legacy notification opens the run picker, explains missing run and never auto-selects',
      (tester) async {
    final host = _TaskHost()
      ..launch = {
        'eventId': 'evt-legacy',
        'botId': 'bot-1',
        'threadId': 't-1',
        'fromNotification': true,
        'showWelcome': false,
      };
    host.pendingEventId = 'evt-legacy';
    await _pumpHome(tester, host);
    expect(find.text('Task details'), findsOneWidget);
    expect(find.byKey(const ValueKey('run-legacy-notice')), findsOneWidget);
    expect(
        find.text(
            'This old notification did not record which run. Pick the run below.'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('run-chip-turn-B')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-chip-turn-A')), findsOneWidget);
    // No run is selected: no failed-step summary is shown until the person picks.
    expect(find.byKey(const ValueKey('run-failed-step')), findsNothing);
    expect(host.consumed, ['evt-legacy']);
    expect(host.writeCalls, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'connecting target workspace stages the task notification until grant is read back',
      (tester) async {
    final host = _TaskHost()
      ..peers = [
        {
          'id': 'mac-A',
          'label': 'Office',
          'state': 'connecting',
          'online': false
        },
        {
          'id': 'mac-B',
          'label': 'Studio',
          'state': 'connected',
          'online': true
        },
      ];
    await _pumpHome(tester, host);
    _pushEvent(
        host,
        _taskTarget(
          eventId: 'evt-mac-task',
          workspace: 'mac:mac-A',
          deviceId: 'mac-A',
          botId: 'mac-A-bot',
          threadId: 'mac-A-thread',
          runId: 'turn-A',
          turnId: 'turn-A',
          noticeId: 'notice-A',
        ));
    await _flush(tester);
    // Device is connecting: no switch, no workbench detail, target kept.
    expect(host.switches, isEmpty);
    expect(host.activeId, isNull);
    expect(host.workbenchInputs.where((i) => i['action'] == 'detail'), isEmpty);
    expect(find.byKey(const ValueKey('launch-pending')), findsOneWidget);
    expect(host.consumed, isEmpty);
    // Grant is read back and device becomes connected: the staged target opens
    // its own run and is acknowledged only now.
    host.peers = [
      {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
      {'id': 'mac-B', 'label': 'Studio', 'state': 'connected', 'online': true},
    ];
    await tester.pump(const Duration(milliseconds: 800));
    await _flush(tester, frames: 16);
    expect(host.switches, ['mac-A']);
    expect(host.activeId, 'mac-A');
    expect(find.text('Task details'), findsOneWidget);
    expect(
        host.workbenchInputs.any((input) =>
            input['action'] == 'detail' &&
            input['runId'] == 'turn-A' &&
            input['botId'] == 'mac-A-bot' &&
            input['threadId'] == 'mac-A-thread'),
        isTrue);
    expect(host.consumed, ['evt-mac-task']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'cancel on a connecting target stops polling and never routes later',
      (tester) async {
    final host = _TaskHost()
      ..peers = [
        {
          'id': 'mac-A',
          'label': 'Office',
          'state': 'connecting',
          'online': false
        },
        {
          'id': 'mac-B',
          'label': 'Studio',
          'state': 'connected',
          'online': true
        },
      ];
    await _pumpHome(tester, host);
    _pushEvent(
        host,
        _taskTarget(
          eventId: 'evt-cancel',
          workspace: 'mac:mac-A',
          deviceId: 'mac-A',
          botId: 'mac-A-bot',
          threadId: 'mac-A-thread',
        ));
    await _flush(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('launch-cancel')));
    await tester.tap(find.byKey(const ValueKey('launch-cancel')));
    await _flush(tester);
    expect(find.byKey(const ValueKey('launch-pending')), findsNothing);
    expect(host.consumed, ['evt-cancel']);
    host.peers = [
      {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
    ];
    await tester.pump(const Duration(milliseconds: 1600));
    await _flush(tester);
    expect(host.switches, isEmpty);
    expect(host.activeId, isNull);
    expect(find.text('Task details'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a new notification invalidates an older staged workspace target',
      (tester) async {
    final host = _TaskHost()
      ..peers = [
        {
          'id': 'mac-A',
          'label': 'Office',
          'state': 'connecting',
          'online': false
        },
      ];
    await _pumpHome(tester, host);
    _pushEvent(
        host,
        _taskTarget(
          eventId: 'evt-old',
          workspace: 'mac:mac-A',
          deviceId: 'mac-A',
          botId: 'mac-A-bot',
          threadId: 'mac-A-thread',
        ));
    await _flush(tester);
    expect(host.switches, isEmpty);
    expect(find.byKey(const ValueKey('launch-pending')), findsOneWidget);
    _pushEvent(host, {
      'eventId': 'evt-new',
      'botId': 'bot-1',
      'threadId': 't-1',
      'messageId': 'm-1',
      'fromNotification': true,
    });
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(find.byKey(const ValueKey('launch-pending')), findsNothing);
    expect(host.consumed, contains('evt-new'));
    host.peers = [
      {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
    ];
    await tester.pump(const Duration(milliseconds: 1600));
    await _flush(tester);
    // Old target was discarded: no late switch and no old workbench detail.
    expect(host.switches, isEmpty);
    expect(host.activeId, isNull);
    expect(host.workbenchInputs.where((i) => i['action'] == 'detail'), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'manual workspace choice clears a staged target and its async poll',
      (tester) async {
    final host = _TaskHost()
      ..peers = [
        {
          'id': 'mac-A',
          'label': 'Office',
          'state': 'connecting',
          'online': false
        },
        {
          'id': 'mac-B',
          'label': 'Studio',
          'state': 'connected',
          'online': true
        },
      ];
    await _pumpHome(tester, host);
    _pushEvent(
        host,
        _taskTarget(
          eventId: 'evt-old',
          workspace: 'mac:mac-A',
          deviceId: 'mac-A',
          botId: 'mac-A-bot',
          threadId: 'mac-A-thread',
        ));
    await _flush(tester);
    await _chooseWorkspace(tester, 'Studio');
    expect(host.activeId, 'mac-B');
    expect(host.consumed, contains('evt-old'));
    expect(find.byKey(const ValueKey('launch-pending')), findsNothing);
    host.peers = [
      {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
      {'id': 'mac-B', 'label': 'Studio', 'state': 'connected', 'online': true},
    ];
    await tester.pump(const Duration(milliseconds: 1600));
    await _flush(tester);
    expect(host.activeId, 'mac-B');
    expect(host.switches.where((id) => id == 'mac-A'), isEmpty);
    expect(host.workbenchInputs.where((i) => i['action'] == 'detail'), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
