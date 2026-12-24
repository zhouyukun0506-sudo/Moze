import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage, HomeShell;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final requests = <MethodCall>[];
  final bot = {
    'id': 'b',
    'name': 'Fixture',
    'projects': [
      {'id': 'p', 'name': 'Physics'}
    ]
  };
  final tasks = [
    {
      'threadId': 'run',
      'botId': 'b',
      'botName': 'Fixture',
      'title': 'Task A',
      'status': 'running',
      'model': 'local',
      'step': 'testing'
    },
    {
      'threadId': 'ok',
      'botId': 'b',
      'botName': 'Fixture',
      'title': 'Task B',
      'status': 'done',
      'projectId': 'p',
      'model': 'local'
    },
    {
      'threadId': 'wait',
      'botId': 'b',
      'botName': 'Fixture',
      'title': 'Task C',
      'status': 'waiting'
    },
  ];
  String? opened;
  Map? template;
  bool offline = false;
  bool interrupted = false;
  var active = true;
  var turn = 'turn-a';
  var leaf = 'leaf-a';
  var retry = false;
  String? origin = 'local';
  var completed = false;
  var pending = false;
  var unknown = false;
  var recovery = false;
  setUp(() {
    requests.clear();
    origin = 'local';
    completed = pending = unknown = recovery = false;
    turn = 'turn-a';
    leaf = 'leaf-a';
    retry = false;
    offline = false;
    interrupted = false;
    opened = null;
    template = null;
    active = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      requests.add(call);
      if (call.method == 'getHomeSnapshot')
        return {
          'running': true,
          'bots': [bot],
          'threads': tasks
        };
      if (call.method == 'getSurfaceSnapshot')
        return {
          'files': [
            {
              'name': 'paper.pdf',
              'threadId': 'ok',
              'path': '/fake/paper.pdf',
              'originKind': 'thread',
              'size': 100
            },
            {
              'name': 'other.pdf',
              'threadId': 'run',
              'path': '/fake/other.pdf',
              'originKind': 'thread',
              'size': 100
            }
          ]
        };
      if (call.method == 'mozeStopRun') return true;
      if (call.method == 'mozeContinueRun') {
        if (retry) throw PlatformException(code: 'lost', message: 'Offline');
        return true;
      }
      if (call.method != 'mozeWorkbench') return null;
      if (offline)
        throw PlatformException(code: 'unavailable', message: 'Offline');
      final args = call.arguments as Map;
      switch (args['action']) {
        case 'list':
          return {
            'bots': [bot],
            'tasks': tasks,
            'revision': 2
          };
        case 'notes':
          return {
            'notes': [
              {
                'id': 'n',
                'text': 'Energy',
                'kind': 'goal',
                'expires': 0,
                'locked': false
              }
            ],
            'revision': 2
          };
        case 'taskPulse': return {'pulse':'unchanged','now':DateTime.now().millisecondsSinceEpoch};
        case 'draftReconcile': unknown=false; return {'receipt':'fixed','outcome':'notWritten'};
        case 'draftPropose':
          pending = true;
          return {'receipt': args['receipt'], 'outcome': 'pending'};
        case 'draftDecision':
          return {'receipt': args['receipt'], 'outcome': 'saved'};
        case 'detail':
          return {
            ...tasks.firstWhere((row) => row['threadId'] == args['threadId']),
            'revision': 2,
            if (interrupted) ...{'busy': true, 'status': 'interrupted'},
            'canWatch': true,
            'lastEvent': leaf,
            if (args['threadId'] == 'ok')
              'status': completed ? 'done' : 'failed',
            if (recovery) 'pulse':'unchanged',
            if (origin != null)
              'handoffSource': {
                'origin': origin,
                'targetId': 'host',
                'workspaceId': 'workspace'
              },
            if (origin == 'companion' || origin == 'host')
              'draftHandoff': {
                'unknown': unknown,
                if (recovery) 'reconcile': {'receipt':'fixed','observed':'notWritten','proof':'fixture-proof','title':'My draft','version':3,'excerpt':'Original content'},
                'protocol': 1,
                'drafts': [
                  {
                    'title': 'My draft',
                    'receipt': 'fixed',
                    'binding': {'device': 'phone-a1', 'version': 3},
                    if (pending) ...{
                      'expires': DateTime.now().millisecondsSinceEpoch + 60000,
                      'proposal': 'proof',
                      'text': 'Next paragraph'
                    }
                  }
                ]
              },
            if (args['threadId'] == 'run' && turn.isNotEmpty) 'turnId': turn,
            if (args['threadId'] == 'ok')
              'resume': {
                'expectedActiveLeafId': leaf,
                'expectedApprovalMode': 'ask',
                'sendId': 'moze_${'a' * 64}',
              },
            'events': [
              {'id': 'm', 'role': 'bot', 'kind': 'text', 'text': 'A result'}
            ]
          };
        case 'newChat':
          return {'threadId': 'created'};
        default:
          return {'ok': true};
      }
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));
  Future<void> start(WidgetTester tester,
      {bool project = false, bool home = false}) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: home
            ? HomeShell(
                onThemeChanged: (_) {},
                appearanceMode: 'dark',
                language: 'en',
                onLanguageChanged: (_) {})
            : Scaffold(
                body: WorkbenchPage(
                    active: active,
                    initialProject: project,
                    onChat: (b, id) async {
                      opened = id;
                    },
                    onRoute: (_) async {},
                    onTemplate: (v) async {
                      template = v;
                    }))));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target.first);
    await tester.pumpAndSettle();
    await tester.tap(target.first);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'task center loads lazily from phone home, opens the correct waiting chat',
      (tester) async {
    await start(tester, home: true);
    expect(requests.where((r) => r.method == 'mozeWorkbench'), isEmpty);
    await tap(tester, find.byKey(const ValueKey('open-work-center')));
    expect(find.text('Task A'), findsOneWidget);
    await tap(tester, find.text('Needs you  1'));
    expect(find.text('Task A'), findsNothing);
    await tap(tester, find.text('Task C'));
    expect(find.text('Review in chat'), findsOneWidget);
    expect(find.text('A result'), findsOneWidget);
    expect(
        requests
            .where((r) => r.method == 'mozeWorkbench')
            .last
            .arguments['threadId'],
        'wait');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('project folder scopes files, new conversation and saved memory',
      (tester) async {
    await start(tester, project: true);
    await tap(tester, find.text('Physics'));
    expect(find.text('Task B'), findsOneWidget);
    expect(find.text('Task A'), findsNothing);
    await tap(tester, find.text('Files'));
    expect(find.text('paper.pdf'), findsOneWidget);
    expect(find.text('other.pdf'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Project notes'));
    expect(find.text('Energy'), findsOneWidget);
    await tap(tester, find.text('Energy'));
    await tester.enterText(find.byType(TextFormField).last, 'Gravity');
    await tap(tester, find.text('Save'));
    final change = requests
        .where((c) =>
            c.method == 'mozeWorkbench' && c.arguments['action'] == 'saveNote')
        .single;
    expect(change.arguments['projectId'], 'p');
    expect(change.arguments['text'], 'Gravity');
    expect(change.arguments['revision'], 2);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('New chat'));
    expect(opened, 'created');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'lost signal with a busy turn blocks duplicate continuation and suspends list polling',
      (tester) async {
    await start(tester);
    interrupted = true;
    await tap(tester, find.text('Task A'));
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);
    int count(String key) => requests
        .where(
            (r) => r.method == 'mozeWorkbench' && r.arguments['action'] == key)
        .length;
    final before = count('list');
    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    expect(count('list'), before);
    expect(count('detail'), greaterThan(1));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('stop pins the observed turn and never interrupts a replacement',
      (tester) async {
    await start(tester);
    await tap(tester, find.text('Task A'));
    await tap(tester, find.text('Stop'));
    turn = 'turn-b';
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await tap(tester, find.widgetWithText(FilledButton, 'Stop'));
    expect(requests.where((r) => r.method == 'mozeStopRun'), isEmpty);
    expect(requests.where((r) => r.method == 'stopChat'), isEmpty);
    await tap(tester, find.text('Stop'));
    await tap(tester, find.widgetWithText(FilledButton, 'Stop'));
    expect(requests.singleWhere((r) => r.method == 'mozeStopRun').arguments,
        {'botId': 'b', 'threadId': 'run', 'turnId': 'turn-b'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a dispatch without a live turn cannot issue a thread-wide stop',
      (tester) async {
    turn = '';
    await start(tester);
    await tap(tester, find.text('Task A'));
    // A dispatch without a pinned turn offers no stop action at all.
    expect(find.widgetWithText(TextButton, 'Stop'), findsNothing);
    expect(requests.where((call) => call.method == 'mozeStopRun'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'paired task proposes text only and keeps a completed result primary',
      (tester) async {
    origin = 'companion';
    completed = true;
    await start(tester);
    await tap(tester, find.text('Task B'));
    expect(find.text('Continue'), findsNothing);
    expect(find.text('View result'), findsOneWidget);
    await tap(tester, find.text('My draft'));
    await tester.enterText(find.byType(TextFormField), 'Next paragraph');
    await tap(tester, find.text('Send for review'));
    expect(find.textContaining('Awaiting Mac approval'), findsOneWidget);
    final sent = requests.singleWhere((r) =>
        r.method == 'mozeWorkbench' && r.arguments['action'] == 'draftPropose');
    expect(sent.arguments['receipt'], 'fixed');
    expect(sent.arguments['text'], 'Next paragraph');
    expect(
        requests.where((r) =>
            r.method == 'mozeContinueRun' || r.method == 'sendChatMessage'),
        isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Mac owner previews the exact text and explicitly confirms the receipt',
      (tester) async {
    origin = 'host';
    pending = true;
    await start(tester);
    await tap(tester, find.text('Task B'));
    await tap(tester, find.text('My draft'));
    expect(find.text('Next paragraph'), findsOneWidget);
    await tap(tester, find.text('Append once'));
    final sent = requests.singleWhere((r) =>
        r.method == 'mozeWorkbench' &&
        r.arguments['action'] == 'draftDecision');
    expect(sent.arguments['proposal'], 'proof');
    expect(sent.arguments['approve'], true);
    expect(sent.arguments.containsKey('text'), false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('old host cannot downgrade a continuation to a generic send',
      (tester) async {
    origin = null;
    await start(tester);
    await tap(tester, find.text('Task B'));
    expect(find.text('Continue'), findsNothing);
    expect(find.textContaining('original chat on its device'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('local recovery compares receipt without dispatching any write', (tester) async {
    origin='host'; recovery=true; unknown=true;
    await start(tester); await tap(tester,find.text('Task B'));
    await tap(tester,find.byKey(const ValueKey('draft-resolve')));
    expect(find.text('Original content'),findsOneWidget);
    await tap(tester,find.byKey(const ValueKey('draft-resolve-confirm')));
    final sent=requests.where((r)=>r.method=='mozeWorkbench').map((r)=>r.arguments['action']);
    expect(sent.where((v)=>v=='draftReconcile').length,1);
    expect(sent.where((v)=>v=='draftDecision'||v=='draftPropose'),isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('host polls only metadata while unchanged, timer uses actual expiration', (tester) async {
    origin='host'; recovery=pending=true;
    await start(tester); await tap(tester,find.text('Task B'));
    expect(
        find.textContaining(RegExp(r'Review phone addition · (1:00|0:5[89])')),
        findsOneWidget);
    for (var i=0;i<4;i++){ await tester.pump(const Duration(seconds:2));await tester.pump(); }
    final sent=requests.where((r)=>r.method=='mozeWorkbench').map((r)=>r.arguments['action']);
    expect(sent.where((v)=>v=='detail').length,1);
    expect(sent.where((v)=>v=='taskPulse').length,greaterThanOrEqualTo(2));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('unknown result blocks submission across refresh',
      (tester) async {
    origin = 'companion';
    unknown = true;
    await start(tester);
    await tap(tester, find.text('Task B'));
    expect(find.text('Continue'), findsNothing);
    expect(find.text('My draft'), findsNothing);
    expect(find.textContaining('Result unknown'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a changed branch rejects a stale continue without sending',
      (tester) async {
    await start(tester);
    await tap(tester, find.text('Task B'));
    await tap(tester, find.text('Continue'));
    leaf = 'leaf-b';
    await tap(tester, find.text('Send'));
    expect(
        requests.where((r) =>
            r.method == 'mozeContinueRun' || r.method == 'sendChatMessage'),
        isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'reconnect only reads; manually retrying a lost receipt reuses its key',
      (tester) async {
    await start(tester);
    await tap(tester, find.text('Task B'));
    retry = true;
    await tap(tester, find.text('Continue'));
    await tap(tester, find.text('Send'));
    Iterable<MethodCall> sends() =>
        requests.where((r) => r.method == 'mozeContinueRun');
    expect(sends(), hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(sends(), hasLength(1));
    retry = false;
    await tap(tester, find.text('Continue'));
    await tap(tester, find.text('Send'));
    expect(sends(), hasLength(2));
    expect(sends().last.arguments, sends().first.arguments);
    expect(sends().last.arguments['expectedActiveLeafId'], 'leaf-a');
    expect(sends().last.arguments['threadId'], 'ok');
    expect(sends().last.arguments['sendId'], 'moze_${'a' * 64}');
    expect(requests.where((r) => r.method == 'sendChatMessage'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'offline refresh preserves results, resume reloads, inactive screen stops polling',
      (tester) async {
    await start(tester);
    offline = true;
    await tester.pump(const Duration(seconds: 7));
    await tester.pump();
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Task B'), findsOneWidget);
    offline = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final before = requests.length;
    await tester.pump(const Duration(minutes: 2));
    expect(requests.length, before);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'template does not start a scheduled run and review changes stay on this thread',
      (tester) async {
    await start(tester);
    await tap(tester, find.byKey(const ValueKey('work-more')));
    await tap(tester, find.text('Briefs'));
    await tap(tester, find.text('Weekly review'));
    expect(template?['weekdays'], [5]);
    expect(requests.any((c) => c.method == 'saveRoutine'), isFalse);
    await tap(tester, find.text('Task B'));
    await tap(tester, find.text('Model review'));
    await tap(tester, find.text('Collaborate on each request'));
    await tap(tester, find.text('Apply to future requests'));
    final save = requests.firstWhere((r) =>
        r.method == 'mozeWorkbench' && r.arguments['action'] == 'policy');
    expect(save.arguments['threadId'], 'ok');
    expect(save.arguments['mode'], 'team');
    expect(save.arguments['calls'], 4);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Android rotation while reviewing retains Workbench filter',
      (tester) async {
    await start(tester, home: true);
    await tap(tester, find.byKey(const ValueKey('open-work-center')));
    await tap(tester, find.text('Needs you  1'));
    await tap(tester, find.text('Task C'));
    expect(find.text('Review in chat'), findsOneWidget);

    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(find.text('Review in chat'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(WorkbenchPage), findsOneWidget);
    expect(find.text('Needs you  1'), findsOneWidget);
    expect(find.text('Task C'), findsOneWidget);
    expect(find.text('Task A'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
