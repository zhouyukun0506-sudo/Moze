import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;
import 'package:openmausbot_flutter/widgets/task_run_summary.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');
const _scope = {'origin': 'local', 'workspaceId': 'w1', 'targetId': 't1'};
const _ids = {'botId': 'b', 'threadId': 'th'};
const _oldNotice =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _newNotice =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

Map<String, Object?> _run({
  required String id,
  String status = 'failed',
  bool latest = false,
  String? cause = 'network_unreachable',
  Map<String, Object?>? failedStep,
  Map<String, Object?>? lastSuccess,
  List<Map<String, Object?>> steps = const [],
  List<Map<String, Object?>> artifacts = const [],
  int? elapsedMs = 1500,
  String surface = 'local',
  Map<String, Object?>? action = const {'id': 'reconnect', 'route': 'devices'},
  Map<String, Object?>? retry,
  bool? stepsKnown,
  Map<String, Object?>? diagnostics,
}) =>
    {
      'id': id,
      'turnId': id,
      'status': status,
      'latest': latest,
      if (cause != null) 'failureCategory': cause,
      'failureAction': action,
      'steps': steps,
      'stepsKnown': stepsKnown ?? steps.isNotEmpty,
      'failedStep': failedStep,
      'lastSuccessfulStep': lastSuccess,
      'artifacts': artifacts,
      'elapsedMs': elapsedMs,
      'executor': {'device': 'workspace', 'surface': surface},
      'resultVerifiable': true,
      'retryable': false,
      'retry': retry ??
          {
            'reread': {'enabled': false, 'reason': 'unverified'},
            'step': {'enabled': false, 'reason': 'no_step', 'stepId': null},
            'task': {'enabled': false, 'reason': 'no_step'},
            'verifyFirst': false,
            'reason': 'not_failed',
          },
      'diagnostics': diagnostics ??
          {
            'category': cause ?? 'none',
            'steps': [
              for (final (i, step) in steps.indexed)
                '${i + 1}. ${step['label']} · ${step['state']}'
            ],
            'serverVersion': '0.1.184',
          },
    };

const _searchStep = {
  'index': 1,
  'id': 's1',
  'label': 'web.search',
  'state': 'ok',
  'at': 1400,
  'sideEffect': false
};
const _fetchStep = {
  'index': 2,
  'id': 's2',
  'label': 'web.fetch',
  'state': 'failed',
  'at': 1600,
  'sideEffect': false
};

Map<String, Object?> _event(String id, String text,
        {List<Map<String, Object?>> files = const []}) =>
    {
      'id': id,
      'at': 1700000000000,
      'role': id.startsWith('u') ? 'user' : 'bot',
      'kind': 'text',
      'text': text,
      if (files.isNotEmpty) 'files': files,
    };

class _Fixture {
  _Fixture();
  final calls = <Map<String, Object?>>[];
  final continues = <Map<String, Object?>>[];
  final routes = <String>[];
  final clipboard = <String>[];
  final surfaceRequests = <Map<String, Object?>>[];
  Completer<bool>? continueGate;
  bool failHistoryOnce = false;
  bool failHistoryAlways = false;
  int historyCalls = 0;
  int snapshots = 0;
  String? staleNextLastEvent;
  List<Map<String, Object?>> tasks = [
    {
      'botId': 'b',
      'botName': 'Lab',
      'threadId': 'th',
      'title': 'Atlas failure',
      'status': 'failed',
      'model': 'Moze',
      'updated': 1700000000000,
    }
  ];
  List<Map<String, Object?>> notices = const [];
  List<Map<String, Object?>> runs = [];
  List<Map<String, Object?>> events = [
    _event('u1', 'Please finish the report'),
    _event('r1', 'Partial result'),
  ];
  List<Map<String, Object?>> olderRuns = const [];
  List<Map<String, Object?>> olderEvents = const [];
  Map<String, Object?>? noticeTurns;
  Map<String, Object?>? resume;
  String lastEvent = 'r1';
  bool earlier = false;
  bool runsEarlier = false;
  Map<String, Object?>? refreshedRun;

  Iterable<Map<String, Object?>> requests(String action) =>
      calls.where((call) => call['action'] == action);

  Map<String, Object?> detailFor(Map<String, Object?> args) {
    snapshots++;
    final noticeId = args['noticeId'];
    Map<String, Object?>? noticeTurn;
    if (noticeId != null &&
        noticeTurns != null &&
        noticeTurns!.containsKey(noticeId)) {
      noticeTurn = (noticeTurns![noticeId] as Map).cast<String, Object?>();
    }
    final useOlder = noticeTurn != null && noticeTurn['turnId'] == 'turn-old';
    final pageRuns = useOlder ? runs : runs;
    return {
      ..._ids,
      'botId': 'b',
      'threadId': 'th',
      'title': 'Atlas failure',
      'botName': 'Lab',
      'status': 'failed',
      'handoffSource': _scope,
      if (noticeTurn != null) 'noticeTurn': noticeTurn,
      'events': events,
      'runs': pageRuns,
      'runsEarlier': runsEarlier || (useOlder && olderRuns.isNotEmpty),
      if (useOlder || earlier) 'earlier': true,
      if (resume != null) 'resume': resume,
      'lastEvent': staleNextLastEvent != null && snapshots > 1
          ? staleNextLastEvent
          : lastEvent,
      'busy': false,
      'revision': 1,
      'model': 'Moze',
    };
  }

  Map<String, Object?> historyFor(Map<String, Object?> args) {
    historyCalls++;
    if (failHistoryAlways || (failHistoryOnce && historyCalls == 1)) {
      throw PlatformException(code: 'offline', message: 'Offline');
    }
    return {
      ..._ids,
      'status': 'failed',
      'events': olderEvents,
      'runs': olderRuns,
      'earlier': false,
      'revision': 1,
    };
  }

  Future<Object?> mock(MethodCall call) async {
    if (call.method == 'mozeWorkbench') {
      final args = Map<String, Object?>.from(call.arguments as Map);
      calls.add(args);
      switch (args['action']) {
        case 'list':
          return {
            'bots': [
              {'id': 'b', 'name': 'Lab'}
            ],
            'tasks': tasks,
            if (notices.isNotEmpty) 'notices': notices,
            'capabilities': {'noticeTurn': 1},
          };
        case 'detail':
          if (refreshedRun != null && snapshots > 0) {
            // first detail is regular; later reads can expose an updated run
          }
          return detailFor(args);
        case 'detailEvents':
          return historyFor(args);
        case 'retryRun':
          final mode = args['mode'];
          final runId = args['runId'];
          if (mode == 'reread') {
            final base = runs.firstWhere((run) => run['id'] == runId,
                orElse: () =>
                    olderRuns.firstWhere((run) => run['id'] == runId));
            return {
              'mode': 'reread',
              'runId': runId,
              'requestId': args['requestId'],
              'verified': true,
              'run': refreshedRun ?? base,
            };
          }
          if (resume == null) {
            throw PlatformException(
                code: 'retry', message: '当前对话无法安全开始新的执行，请打开原对话。');
          }
          return {
            'accepted': true,
            'duplicate': false,
            'mode': mode,
            'runId': runId,
            'requestId': args['requestId'],
            'continue': resume,
          };
        case 'readNotice':
          return {'read': true, 'id': args['id']};
        case 'taskPulse':
          return {
            'pulse': 'same',
            'now': DateTime.now().millisecondsSinceEpoch
          };
      }
      throw StateError('Unexpected workbench action ${args['action']}');
    }
    if (call.method == 'mozeContinueRun') {
      continues.add(Map<String, Object?>.from(call.arguments as Map));
      final gate = continueGate;
      if (gate != null) return gate.future;
      return true;
    }
    if (call.method == 'getAboutInfo') {
      return {'appVersion': '0.5.6', 'versionCode': 506};
    }
    if (call.method == 'getSurfaceSnapshot') {
      final args = Map<String, Object?>.from(call.arguments as Map);
      surfaceRequests.add(args);
      return {
        'files': [
          {
            'name': 'report.pdf',
            'threadId': 'th',
            'path': '/fake/report.pdf',
            'originKind': 'thread',
            'size': 100,
          }
        ]
      };
    }
    return null;
  }
}

Future<void> _start(
  WidgetTester tester,
  _Fixture f, {
  bool zh = false,
  double scale = 1,
  Size size = const Size(390, 844),
  Map<String, Object?>? initialTarget,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, f.mock);
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      f.clipboard.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: Locale(zh ? 'zh' : 'en'),
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      cupertino.GlobalCupertinoLocalizations.delegate,
    ],
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff4386d5)),
    ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        disableAnimations: true,
      ),
      child: child!,
    ),
    home: Scaffold(
      body: WorkbenchPage(
        active: true,
        initialTarget: initialTarget,
        onChat: (_, __) async {},
        onRoute: (route) async => f.routes.add(route),
        onTemplate: (_) async {},
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 240,
        scrollable: find.byType(Scrollable).last);
  } else {
    await tester.ensureVisible(target.first);
  }
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _reveal(tester, target);
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

void main() {
  test('diagnostics text contains only category, redacted steps and version',
      () {
    final run = _run(
      id: 'secret-run-id',
      failedStep: _fetchStep,
      steps: const [_searchStep, _fetchStep],
      diagnostics: const {
        'category': 'network_unreachable',
        'steps': ['1. web.search · ok', '2. web.fetch · failed'],
        'serverVersion': '0.1.184',
      },
    );
    final en = buildTaskRunDiagnostics(run,
        appVersion: '0.5.6', buildNumber: '506', serverVersion: '0.1.184');
    expect(en, contains('Error category: network_unreachable'));
    expect(en, contains('1. web.search · ok'));
    expect(en, contains('Version: Moze 0.5.6 (506) · Server 0.1.184'));
    expect(en, isNot(contains('secret-run-id')));
    final zh = buildTaskRunDiagnostics(run,
        appVersion: '0.5.6',
        buildNumber: '506',
        serverVersion: '0.1.184',
        zh: true);
    expect(zh, contains('错误类别：network_unreachable'));
    expect(zh, contains('版本：Moze 0.5.6 (506) · Server 0.1.184'));
    expect(mozeTaskRunTarget(botId: 'b', threadId: 't', runId: 'turn-2'), {
      'botId': 'b',
      'threadId': 't',
      'runId': 'turn-2',
    });
    expect(mozeTaskRunTarget(botId: 'b', threadId: 't', noticeId: 'notice-1'), {
      'botId': 'b',
      'threadId': 't',
      'noticeId': 'notice-1',
      'fromNotice': true,
    });
  });

  testWidgets(
      'failure summary shows real steps, elapsed, executor, artifacts and action',
      (tester) async {
    final f = _Fixture()
      ..runs = [
        _run(
          id: 'turn-1',
          latest: true,
          failedStep: _fetchStep,
          lastSuccess: _searchStep,
          steps: const [_searchStep, _fetchStep],
          artifacts: const [
            {
              'id': 'r1:0',
              'messageId': 'r1',
              'ordinal': 0,
              'name': 'report.pdf',
              'kind': 'file',
              'ref': 'ref-report',
              'status': 'moved',
              'at': 1700000000000,
            }
          ],
          elapsedMs: 1500,
        )
      ]
      ..events = [
        _event('u1', 'Please finish the report'),
        _event('r1', 'Partial result', files: const [
          {'name': 'report.pdf', 'kind': 'file', 'ref': 'ref-report'}
        ]),
      ];
    await _start(tester, f);
    await _tap(tester, find.text('Atlas failure'));
    expect(find.text('Run records'), findsOneWidget);
    expect(find.text('Failed'), findsWidgets);
    expect(find.text('Network could not be reached'), findsOneWidget);
    expect(find.text('web.fetch'), findsOneWidget);
    expect(find.text('web.search'), findsOneWidget);
    expect(find.textContaining('Elapsed: 1.5 s'), findsOneWidget);
    expect(find.textContaining('Executor device: This device'), findsOneWidget);
    await _reveal(tester, find.text('report.pdf'));
    expect(find.text('report.pdf'), findsWidgets);
    expect(
        find.textContaining('The file was moved or deleted'), findsOneWidget);
    expect(find.text('Retry this step'), findsNothing);
    expect(find.text('Run the whole task again'), findsNothing);
    await _tap(tester, find.text('Reconnect'));
    expect(f.routes, ['devices']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'missing step detail is explicit and copied diagnostics stay scoped',
      (tester) async {
    final f = _Fixture()
      ..tasks = [
        {
          'botId': 'b',
          'botName': 'Lab',
          'threadId': 'th',
          'title': 'Private title text',
          'status': 'failed',
          'model': 'Moze',
          'updated': 1700000000000,
          'runId': 'turn-missing',
        }
      ]
      ..runs = [
        _run(
          id: 'turn-missing',
          latest: true,
          failedStep: null,
          lastSuccess: null,
          steps: const [],
          stepsKnown: false,
          artifacts: const [],
          diagnostics: const {
            'category': 'network_unreachable',
            'steps': [],
            'serverVersion': '0.1.184',
          },
        )
      ]
      ..events = [
        _event('u1', 'Synthetic message body sk-live-secret'),
        _event('r1', 'I think every action succeeded /Users/alice/private'),
      ];
    await _start(tester, f);
    await _tap(tester, find.text('Private title text'));
    expect(find.text('Step details not received'), findsNWidgets(2));
    expect(find.text('web.fetch'), findsNothing);
    await _tap(tester, find.text('Copy diagnostics'));
    expect(f.clipboard, hasLength(1));
    final copied = f.clipboard.single;
    expect(copied, contains('Error category: network_unreachable'));
    expect(copied, contains('Step details not received'));
    expect(copied, contains('Version: Moze 0.5.6 (506) · Server 0.1.184'));
    for (final forbidden in [
      'Private title text',
      'Synthetic message body',
      'sk-live-secret',
      '/Users/alice',
      'I think every action succeeded',
      'turn-missing',
    ]) {
      expect(copied, isNot(contains(forbidden)));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'failure causes map to separate actions and Chinese copy stays local',
      (tester) async {
    final cases = <(String, String, bool, String, String?)>[
      (
        'permission_revoked',
        'Permission was revoked',
        false,
        'Open permission settings',
        'app-permissions'
      ),
      (
        'network_unreachable',
        'Network could not be reached',
        false,
        'Reconnect',
        'devices'
      ),
      (
        'model_not_configured',
        'Model is not configured',
        false,
        'Configure model',
        'ai'
      ),
      (
        'quota_exhausted',
        'Quota is exhausted',
        false,
        'View quota and plan',
        'plan'
      ),
      ('file_moved', 'A required file was moved', false, 'Open Files', 'files'),
      ('user_stopped', 'You stopped this run', true, '', null),
    ];
    for (final item in cases) {
      final f = _Fixture()
        ..runs = [
          _run(
            id: 'turn-${item.$1}',
            latest: true,
            status: item.$3 ? 'stopped' : 'failed',
            cause: item.$1,
            failedStep: item.$3 ? null : _fetchStep,
            lastSuccess: _searchStep,
            steps: const [_searchStep],
            action: item.$5 == null
                ? null
                : {
                    'id': switch (item.$1) {
                      'permission_revoked' => 'permissions',
                      'network_unreachable' => 'reconnect',
                      'model_not_configured' => 'model',
                      'quota_exhausted' => 'quota',
                      'file_moved' => 'files',
                      _ => 'reconnect',
                    },
                    'route': item.$5,
                  },
          )
        ];
      await _start(tester, f);
      await _tap(tester, find.text('Atlas failure'));
      expect(find.text(item.$2), findsOneWidget, reason: item.$1);
      if (item.$4.isNotEmpty) {
        await _reveal(tester, find.byKey(const ValueKey('run-failure-action')));
        expect(find.text(item.$4), findsOneWidget, reason: item.$1);
        await _tap(tester, find.text(item.$4));
        expect(f.routes, [item.$5], reason: item.$1);
      } else {
        expect(find.byKey(const ValueKey('run-failure-action')), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    }
    final zh = _Fixture()
      ..runs = [
        _run(
          id: 'zh-run',
          latest: true,
          failedStep: null,
          lastSuccess: null,
          steps: const [],
          stepsKnown: false,
          cause: 'permission_revoked',
          action: const {'id': 'permissions', 'route': 'app-permissions'},
        )
      ];
    await _start(tester, zh, zh: true);
    await _tap(tester, find.text('Atlas failure'));
    expect(find.text('权限已被撤销'), findsOneWidget);
    expect(find.text('未收到步骤详情'), findsNWidgets(2));
    await _reveal(tester, find.byKey(const ValueKey('run-failure-action')));
    await _tap(tester, find.text('打开权限设置'));
    expect(zh.routes, ['app-permissions']);
  });

  testWidgets(
      'old notification or run target opens its own old record and pages history',
      (tester) async {
    final f = _Fixture()
      ..notices = [
        {
          'id': _newNotice,
          'botId': 'b',
          'threadId': 'th',
          'at': 1700000002000,
          'success': false,
          'read': false,
        },
        {
          'id': _oldNotice,
          'botId': 'b',
          'threadId': 'th',
          'at': 1700000001000,
          'success': false,
          'read': false,
        },
      ]
      ..noticeTurns = {
        _newNotice: {
          'id': _newNotice,
          'turnId': 'turn-new',
          'message': 'new-result',
          'at': 1700000002000,
          'success': false,
          'text': 'New run failed.',
        },
        _oldNotice: {
          'id': _oldNotice,
          'turnId': 'turn-old',
          'message': null,
          'at': null,
          'success': false,
          'text': '',
        },
      }
      ..runs = [
        _run(
          id: 'turn-new',
          latest: true,
          cause: 'quota_exhausted',
          failedStep: {
            'index': 1,
            'id': 's9',
            'label': 'write_file',
            'state': 'failed',
            'at': 2,
            'sideEffect': true
          },
          lastSuccess: _searchStep,
          steps: const [_searchStep],
          artifacts: const [],
          action: const {'id': 'quota', 'route': 'plan'},
        )
      ]
      ..olderRuns = [
        _run(
          id: 'turn-old',
          cause: 'network_unreachable',
          failedStep: _fetchStep,
          lastSuccess: _searchStep,
          steps: const [_searchStep, _fetchStep],
          artifacts: const [],
        )
      ]
      ..events = [
        _event('new-result', 'New run failed.'),
      ]
      ..olderEvents = [
        _event('old-result', 'Old run failed earlier.'),
      ]
      ..runsEarlier = true
      ..earlier = true;
    await _start(tester, f);
    await _tap(tester, find.text('Task updates · 2'));
    await tester.tap(find.byKey(const ValueKey(_oldNotice)));
    await tester.pumpAndSettle();
    expect(f.requests('detail').last['noticeId'], _oldNotice);
    expect(f.requests('detailEvents'), isNotEmpty);
    expect(f.requests('detailEvents').last['before'], 'new-result');
    expect(find.text('web.fetch'), findsOneWidget);
    expect(find.text('write_file'), findsNothing);
    expect(find.text('Network could not be reached'), findsOneWidget);
    await _reveal(tester, find.text('Old run failed earlier.'));
    expect(find.text('Old run failed earlier.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Task updates · 2'));
    await tester.tap(find.byKey(const ValueKey(_newNotice)));
    await tester.pumpAndSettle();
    expect(f.requests('detail').last['noticeId'], _newNotice);
    expect(find.text('write_file'), findsOneWidget);
    expect(find.text('web.fetch'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'history load failure keeps target entry and retry loads the old run',
      (tester) async {
    final f = _Fixture()
      ..runs = [
        _run(
          id: 'turn-new',
          latest: true,
          failedStep: {
            'index': 1,
            'id': 's9',
            'label': 'new-step',
            'state': 'failed',
            'at': 2,
            'sideEffect': false
          },
          lastSuccess: null,
          steps: const [],
          action: const {'id': 'network', 'route': 'devices'},
        )
      ]
      ..olderRuns = [
        _run(
          id: 'turn-old',
          failedStep: _fetchStep,
          lastSuccess: _searchStep,
          steps: const [_searchStep, _fetchStep],
        )
      ]
      ..runsEarlier = true
      ..earlier = true
      ..failHistoryOnce = true;
    await _start(
      tester,
      f,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'title': 'Atlas failure',
        'runId': 'turn-old',
      },
    );
    expect(find.text('Run records'), findsOneWidget);
    expect(find.textContaining('Earlier records could not be loaded'),
        findsOneWidget);
    expect(find.textContaining('Target run: turn-old'), findsOneWidget);
    expect(find.text('new-step'), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('retry-locate-run')));
    expect(f.requests('detailEvents'), hasLength(2));
    expect(find.text('web.fetch'), findsOneWidget);
    expect(find.text('new-step'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'safe retry distinguishes actions and double tap keeps one request',
      (tester) async {
    final guard = {
      'sendId': 'moze_${'a' * 64}',
      'expectedActiveLeafId': 'r1',
      'expectedApprovalMode': 'ask',
    };
    final f = _Fixture()
      ..resume = guard
      ..runs = [
        _run(
          id: 'turn-retry',
          latest: true,
          failedStep: _fetchStep,
          lastSuccess: _searchStep,
          steps: const [_searchStep, _fetchStep],
          retry: {
            'reread': {'enabled': true, 'reason': ''},
            'step': {'enabled': true, 'reason': '', 'stepId': 's2'},
            'task': {'enabled': true, 'reason': ''},
            'verifyFirst': false,
            'reason': '',
          },
        )
      ];
    await _start(tester, f);
    await _tap(tester, find.text('Atlas failure'));
    expect(find.text('Reload result'), findsOneWidget);
    expect(find.text('Retry this step'), findsOneWidget);
    expect(find.text('Run the whole task again'), findsOneWidget);

    await _tap(tester, find.text('Reload result'));
    expect(f.requests('retryRun').single['mode'], 'reread');
    expect(f.continues, isEmpty);
    expect(find.text('Result reloaded and verified.'), findsOneWidget);

    f.continueGate = Completer<bool>();
    final stepButton = find.byKey(const ValueKey('run-retry-step'));
    await _reveal(tester, stepButton);
    await tester.tap(stepButton);
    await tester.tap(stepButton);
    await tester.pump();
    await tester.tap(stepButton);
    await tester.pump();
    expect(f.requests('retryRun').where((call) => call['mode'] == 'step'),
        hasLength(1));
    expect(f.continues, hasLength(1));
    expect(f.continues.single['sendId'], guard['sendId']);
    expect(f.continues.single['expectedActiveLeafId'], 'r1');
    expect(f.continues.single['expectedApprovalMode'], 'ask');
    expect('${f.continues.single['text']}', isNotEmpty);
    f.continueGate!.complete(true);
    await tester.pumpAndSettle();
    expect(f.continues, hasLength(1));
    expect(find.textContaining('New run started'), findsOneWidget);
  });

  testWidgets(
      'verify-first blocks replay when a side-effecting result is unknown',
      (tester) async {
    final f = _Fixture()
      ..resume = {
        'sendId': 'moze_${'b' * 64}',
        'expectedActiveLeafId': 'r1',
        'expectedApprovalMode': 'ask',
      }
      ..runs = [
        _run(
          id: 'turn-side',
          latest: true,
          failedStep: {
            'index': 1,
            'id': 's2',
            'label': 'Write',
            'state': 'failed',
            'at': 1700000000100,
            'sideEffect': true,
          },
          lastSuccess: null,
          steps: const [],
          retry: {
            'reread': {'enabled': true, 'reason': ''},
            'step': {
              'enabled': false,
              'reason': 'verify_side_effect',
              'stepId': null
            },
            'task': {'enabled': false, 'reason': 'verify_side_effect'},
            'verifyFirst': true,
            'reason': 'verify_side_effect',
          },
        )
      ];
    await _start(tester, f);
    await _tap(tester, find.text('Atlas failure'));
    expect(find.byKey(const ValueKey('run-verify-first')), findsOneWidget);
    expect(find.textContaining('will not be replayed automatically'),
        findsOneWidget);
    expect(find.text('Retry this step'), findsNothing);
    expect(find.text('Run the whole task again'), findsNothing);
    await _tap(tester, find.text('Reload result'));
    expect(f.requests('retryRun').single['mode'], 'reread');
    expect(f.continues, isEmpty);
  });

  testWidgets('stale conversation rejects retry before calling the host',
      (tester) async {
    final guard = {
      'sendId': 'moze_${'c' * 64}',
      'expectedActiveLeafId': 'r1',
      'expectedApprovalMode': 'ask',
    };
    final f = _Fixture()
      ..resume = guard
      ..staleNextLastEvent = 'r-newer'
      ..runs = [
        _run(
          id: 'turn-stale',
          latest: true,
          failedStep: _fetchStep,
          lastSuccess: _searchStep,
          steps: const [_searchStep, _fetchStep],
          retry: {
            'reread': {'enabled': true, 'reason': ''},
            'step': {'enabled': true, 'reason': '', 'stepId': 's2'},
            'task': {'enabled': false, 'reason': ''},
            'verifyFirst': false,
            'reason': '',
          },
        )
      ];
    await _start(tester, f);
    await _tap(tester, find.text('Atlas failure'));
    await _tap(tester, find.text('Retry this step'));
    expect(f.continues, isEmpty);
    expect(find.textContaining('The conversation changed'), findsOneWidget);
  });

  testWidgets(
      'interrupted artifacts keep source, Files jump and distinct statuses',
      (tester) async {
    final f = _Fixture()
      ..events = [
        _event('u1', 'Please process these files'),
        _event('r1', 'Saved the report and checks.', files: const [
          {'name': 'report.pdf', 'kind': 'file', 'ref': 'ref-moved'},
          {'name': 'remote.png', 'kind': 'image', 'ref': 'ref-offline'},
          {'name': 'locked.txt', 'kind': 'file', 'ref': 'ref-denied'},
        ]),
      ]
      ..runs = [
        _run(
          id: 'turn-artifacts',
          latest: true,
          status: 'interrupted',
          cause: 'network_unreachable',
          failedStep: null,
          lastSuccess: _searchStep,
          steps: const [_searchStep],
          artifacts: const [
            {
              'id': 'r1:0',
              'messageId': 'r1',
              'ordinal': 0,
              'name': 'report.pdf',
              'kind': 'file',
              'ref': 'ref-moved',
              'status': 'moved',
              'at': 1700000000000,
            },
            {
              'id': 'r1:1',
              'messageId': 'r1',
              'ordinal': 1,
              'name': 'remote.png',
              'kind': 'image',
              'ref': 'ref-offline',
              'status': 'offline',
              'at': 1700000000000,
            },
            {
              'id': 'r1:2',
              'messageId': 'r1',
              'ordinal': 2,
              'name': 'locked.txt',
              'kind': 'file',
              'ref': 'ref-denied',
              'status': 'no_permission',
              'at': 1700000000000,
            },
          ],
        )
      ];
    await _start(tester, f);
    await _tap(tester, find.text('Atlas failure'));
    expect(
        find.textContaining('The file was moved or deleted'), findsOneWidget);
    await _reveal(tester, find.text('remote.png'));
    expect(find.textContaining('device holding this file is offline'),
        findsOneWidget);
    await _reveal(tester, find.text('locked.txt'));
    expect(find.textContaining('no longer have permission'), findsOneWidget);

    await _tap(tester, find.byKey(const ValueKey('run-artifact-source-r1:0')));
    expect(find.text('Source message'), findsOneWidget);
    expect(find.textContaining('Saved the report and checks.'), findsOneWidget);
    expect(find.textContaining('Artifact #1'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    await _tap(tester, find.byKey(const ValueKey('run-artifact-files-r1:0')));
    expect(f.surfaceRequests, isNotEmpty);
    expect(f.surfaceRequests.last['surface'], 'files');
    expect(find.text('Files'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'older run artifacts stay selectable after a newer run adds files',
      (tester) async {
    final f = _Fixture()
      ..runs = [
        _run(
          id: 'turn-new',
          latest: true,
          status: 'done',
          cause: null,
          failedStep: null,
          lastSuccess: _fetchStep,
          steps: const [_fetchStep],
          action: null,
          artifacts: const [
            {
              'id': 'new:0',
              'messageId': 'new',
              'ordinal': 0,
              'name': 'new.pdf',
              'kind': 'file',
              'ref': 'ref-new',
              'status': 'available',
              'at': 2,
            }
          ],
        )
      ]
      ..olderRuns = [
        _run(
          id: 'turn-old',
          status: 'interrupted',
          cause: 'network_unreachable',
          failedStep: null,
          lastSuccess: _searchStep,
          steps: const [_searchStep],
          artifacts: const [
            {
              'id': 'old:0',
              'messageId': 'old',
              'ordinal': 0,
              'name': 'old.pdf',
              'kind': 'file',
              'ref': 'ref-old',
              'status': 'available',
              'at': 1,
            }
          ],
        )
      ]
      ..runsEarlier = true
      ..earlier = true;
    // The old run is also reachable through the detail's run chips after
    // loading history with an explicit target, while the new run stays listed.
    await _start(
      tester,
      f,
      initialTarget: const {
        'botId': 'b',
        'threadId': 'th',
        'title': 'Atlas failure',
        'runId': 'turn-old'
      },
    );
    expect(find.text('old.pdf'), findsOneWidget);
    expect(find.text('new.pdf'), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('run-chip-turn-new')));
    expect(find.text('new.pdf'), findsOneWidget);
    expect(find.text('old.pdf'), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('run-chip-turn-old')));
    expect(find.text('old.pdf'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('200 percent text keeps run summary and actions usable',
      (tester) async {
    final f = _Fixture()
      ..runs = [
        _run(
          id: 'turn-zoom',
          latest: true,
          failedStep: _fetchStep,
          lastSuccess: _searchStep,
          steps: const [_searchStep, _fetchStep],
          retry: {
            'reread': {'enabled': true, 'reason': ''},
            'step': {'enabled': true, 'reason': '', 'stepId': 's2'},
            'task': {'enabled': true, 'reason': ''},
            'verifyFirst': false,
            'reason': '',
          },
        )
      ];
    await _start(tester, f, scale: 2, size: const Size(320, 640));
    await _tap(tester, find.text('Atlas failure'));
    expect(find.text('web.fetch'), findsOneWidget);
    await _reveal(tester, find.text('Retry this step'));
    expect(find.text('Run the whole task again'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
