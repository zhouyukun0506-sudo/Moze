import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart'
    show AiSettingsPage, FlutterChatPage, OpenMausBotApp, SettingsHubPage;
import 'package:openmausbot_flutter/widgets/moze_startup.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const native = MethodChannel('com.openmausbot.android/frontend');
  tearDown(() => messenger.setMockMethodCallHandler(native, null));

  testWidgets('the first frame needs no assets and the fade never delays input',
      (tester) async {
    final app = Completer<Widget>();
    var taps = 0;
    await tester.pumpWidget(MozeStartup(load: () => app.future));
    expect(find.bySemanticsLabel('Moze'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 590));
    app.complete(GestureDetector(
        onTap: () => taps++, child: const ColoredBox(color: Colors.blue)));
    await tester.pump();
    await tester.pump();
    await tester.tapAt(const Offset(200, 200));
    expect(taps, 1);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Moze'), findsNothing);
  });

  testWidgets('reduced motion removes the mark immediately when ready',
      (tester) async {
    final app = Completer<Widget>();
    await tester.pumpWidget(MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MozeStartup(load: () => app.future)));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    app.complete(const SizedBox());
    await tester.pump();
    await tester.pump();
    expect(find.bySemanticsLabel('Moze'), findsNothing);
  });

  testWidgets('failed startup can retry without relaunching', (tester) async {
    var calls = 0;
    await tester.pumpWidget(MozeStartup(load: () async {
      if (++calls == 1) throw StateError('temporary');
      return const Text('ready');
    }));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('ready'), findsOneWidget);
  });

  testWidgets('welcome remains reachable on a compact window at 200% text',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    WelcomeAction? selected;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () async {
                        selected = await showDialog<WelcomeAction>(
                            context: context,
                            builder: (_) => const MediaQuery(
                                data: MediaQueryData(
                                    textScaler: TextScaler.linear(2)),
                                child: MozeWelcome()));
                      },
                      child: const Text('open')),
                ))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final pair = find.text('Pair another device');
    await tester.ensureVisible(pair);
    await tester.pumpAndSettle();
    await tester.tap(pair);
    await tester.pumpAndSettle();
    expect(selected, WelcomeAction.devices);
  });

  testWidgets(
      'welcome can be skipped while the server is offline and stays dismissed',
      (tester) async {
    var pending = true;
    var writes = 0;
    final home = Completer<Object?>();
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getAppearance':
          return {'mode': 'dark'};
        case 'getLanguage':
          return 'zh';
        case 'getLaunchTarget':
          return {'showWelcome': pending};
        case 'completeWelcome':
          writes++;
          pending = false;
          return true;
        case 'getHomeSnapshot':
          return home.future;
        default:
          return null;
      }
    });
    Future<void> open() async {
      await tester.pumpWidget(OpenMausBotApp(key: UniqueKey()));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
    }

    await open();
    expect(find.text('欢迎使用 Moze'), findsOneWidget);
    await tester.tap(find.text('跳过'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(writes, 1);
    await open();
    expect(find.byType(MozeWelcome), findsNothing);
    await tester.pumpWidget(const SizedBox());
    home.complete(null);
    await tester.pump();
  });

  testWidgets(
      'model action opens the real settings route and records completion',
      (tester) async {
    var completed = false;
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': true};
        case 'completeWelcome':
          completed = true;
          return true;
        case 'getHomeSnapshot':
          return {'bots': [], 'running': true};
        default:
          return null;
      }
    });
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Set up a model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(completed, isTrue);
    expect(find.byType(MozeWelcome), findsNothing);
    expect(find.byType(AiSettingsPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an explicit launch takes priority over the guide',
      (tester) async {
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': true, 'page': 'appearance'};
        case 'getHomeSnapshot':
          return {'bots': [], 'running': true};
        default:
          return null;
      }
    });
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MozeWelcome), findsNothing);
    expect(find.text('Light'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  const cover = ValueKey('moze-startup-cover');
  Future<void> start(WidgetTester tester, Future<Object?> Function() home,
      {Map<String, Object?>? launch}) async {
    const events =
        MethodChannel('com.openmausbot.android/frontend/chat-events');
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(events, null));
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getLaunchTarget':
          return launch;
        case 'getHomeSnapshot':
          return home();
        case 'getLanguage':
          return 'en';
        case 'getAppearance':
          return {'mode': 'dark'};
        default:
          return null;
      }
    });
    final ready = Completer<void>();
    await tester.pumpWidget(MozeStartup(
      homeReady: ready.future,
      load: () async => OpenMausBotApp(onHomeReady: () => ready.complete()),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  testWidgets('home stays covered through cold retries until assistants paint',
      (tester) async {
    final bots = Completer<Object?>();
    var reads = 0;
    await start(tester, () async {
      if (++reads == 1) return {'running': true, 'loading': true, 'bots': []};
      return bots.future;
    });
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(seconds: 2));
    expect(reads, 2);
    expect(find.byKey(cover), findsOneWidget);
    bots.complete({
      'running': true,
      'bots': [
        {'id': 'a', 'name': 'Test Assistant'}
      ],
      'threads': []
    });
    await tester.pump();
    await tester.pump();
    expect(find.text('Test Assistant'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byKey(cover), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an empty loaded workspace can open after the short intro',
      (tester) async {
    await start(tester, () async => {'running': true, 'bots': []});
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(cover), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 210));
    await tester.pump();
    expect(find.byKey(cover), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a hung home cannot block access indefinitely', (tester) async {
    final pending = Completer<Object?>();
    await start(tester, () => pending.future);
    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byKey(cover), findsNothing);
    await tester.pumpWidget(const SizedBox());
    pending.complete(null);
  });

  testWidgets('first-use guide is available while the server warms up',
      (tester) async {
    final pending = Completer<Object?>();
    await start(tester, () => pending.future, launch: {'showWelcome': true});
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byType(MozeWelcome), findsOneWidget);
    expect(find.byKey(cover), findsNothing);
    await tester.pumpWidget(const SizedBox());
    pending.complete(null);
  });

  testWidgets('startup stage text waits 1.5s and reports the real phase',
      (tester) async {
    tester.platformDispatcher.localeTestValue = const Locale('en');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final app = Completer<Widget>();
    final stage = ValueNotifier(MozeStartupStage.preparing);
    await tester.pumpWidget(MozeStartup(load: () => app.future, stage: stage));
    await tester.pump(const Duration(milliseconds: 1400));
    expect(find.byKey(const ValueKey('moze-startup-stage')), findsNothing);
    expect(find.text('Preparing the workspace'), findsNothing);
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const ValueKey('moze-startup-stage')), findsOneWidget);
    expect(find.text('Preparing the workspace'), findsOneWidget);
    stage.value = MozeStartupStage.connectingMac;
    await tester.pump();
    expect(find.text('Connecting to Mac'), findsOneWidget);
    stage.value = MozeStartupStage.loadingAssistants;
    await tester.pump();
    expect(find.text('Loading assistants'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    app.complete(const SizedBox());
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('moze-startup-cover')), findsNothing);
  });

  testWidgets('startup stage text is bilingual in Chinese', (tester) async {
    tester.platformDispatcher.localeTestValue = const Locale('zh');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final app = Completer<Widget>();
    final stage = ValueNotifier(MozeStartupStage.connectingMac);
    await tester.pumpWidget(MozeStartup(load: () => app.future, stage: stage));
    await tester.pump(const Duration(milliseconds: 1520));
    expect(find.text('正在连接 Mac'), findsOneWidget);
    stage.value = MozeStartupStage.loadingAssistants;
    await tester.pump();
    expect(find.text('正在加载助手'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    app.complete(const SizedBox());
  });

  testWidgets('fast startup never shows a stage line or invented percentages',
      (tester) async {
    final app = Completer<Widget>();
    final home = Completer<void>();
    final stage = ValueNotifier(MozeStartupStage.preparing);
    await tester.pumpWidget(
        MozeStartup(load: () => app.future, homeReady: home.future, stage: stage));
    await tester.pump(const Duration(milliseconds: 300));
    app.complete(const ColoredBox(color: Colors.blue));
    home.complete();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('moze-startup-cover')), findsNothing);
    expect(find.byKey(const ValueKey('moze-startup-stage')), findsNothing);
    expect(find.textContaining('%'), findsNothing);
  });

  testWidgets('reduced motion keeps the stage line static without looping frames',
      (tester) async {
    tester.platformDispatcher.localeTestValue = const Locale('zh');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final app = Completer<Widget>();
    final stage = ValueNotifier(MozeStartupStage.connectingMac);
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: MozeStartup(load: () => app.future, stage: stage),
    ));
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    expect(find.text('正在连接 Mac'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    stage.value = MozeStartupStage.loadingAssistants;
    await tester.pump();
    expect(find.text('正在加载助手'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
    app.complete(const SizedBox());
  });

  testWidgets('three retries keep only the latest attempt and cancel old timers',
      (tester) async {
    final attempts = <Completer<Widget>>[];
    final home = Completer<void>();
    await tester.pumpWidget(MozeStartup(
      homeReady: home.future,
      stage: ValueNotifier(MozeStartupStage.loadingAssistants),
      load: () {
        final attempt = Completer<Widget>();
        attempts.add(attempt);
        return attempt.future;
      },
    ));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      attempts.last.completeError(StateError('fail $i'));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('moze-startup-retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('moze-startup-retry')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
    }
    expect(attempts.length, 4);
    expect(find.byKey(const ValueKey('moze-startup-cover')), findsOneWidget);
    attempts[3].complete(const Text('Ready app'));
    await tester.pump();
    expect(find.byKey(const ValueKey('moze-startup-cover')), findsOneWidget);
    // t≈12s: the first attempt's deadline would have fired if not cancelled.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('moze-startup-cover')), findsOneWidget);
    // The fourth attempt's own 12s deadline (started at t≈6s) reveals the app.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byKey(const ValueKey('moze-startup-cover')), findsNothing);
    expect(find.text('Ready app'), findsOneWidget);
  });

  testWidgets('disposing during a load cancels timers and ignores late responses',
      (tester) async {
    final pending = Completer<Widget>();
    var calls = 0;
    await tester.pumpWidget(MozeStartup(
      homeReady: Completer<void>().future,
      stage: ValueNotifier(MozeStartupStage.preparing),
      load: () {
        calls++;
        return pending.future;
      },
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.byKey(const ValueKey('moze-startup-stage')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    pending.complete(const Text('late'));
    await tester.pump(const Duration(seconds: 15));
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  test('model configuration status is read from real catalog fields', () {
    expect(mozeModelConfigured(null), isNull);
    expect(mozeModelConfigured({'engines': []}), isFalse);
    expect(mozeModelConfigured({'engines': [], 'enginesError': 'offline'}), isNull);
    expect(
        mozeModelConfigured(
            {'defaultInstanceId': 'openai', 'defaultModel': 'gpt', 'engines': []}),
        isTrue);
    expect(
        mozeModelConfigured({
          'engines': [
            {'instanceId': 'a', 'ready': false, 'authenticated': true}
          ]
        }),
        isFalse);
    expect(
        mozeModelConfigured({
          'engines': [
            {'instanceId': 'a', 'ready': true, 'authenticated': true, 'keyConfigured': false}
          ]
        }),
        isFalse);
    expect(
        mozeModelConfigured({
          'engines': [
            {'instanceId': 'a', 'ready': true, 'authenticated': true, 'keyConfigured': true}
          ]
        }),
        isTrue);
  });

  testWidgets('configured model without assistant offers creating one and reaches chat',
      (tester) async {
    var pendingWelcome = true;
    final calls = <String>[];
    var bots = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': pendingWelcome, 'eventId': 'evt-w'};
        case 'completeWelcome':
          pendingWelcome = false;
          return true;
        case 'consumeLaunchTarget':
          return true;
        case 'getAppearance':
          return {'mode': 'dark'};
        case 'getLanguage':
          return 'en';
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null};
        case 'getAiSettings':
          return {
            'engines': [
              {
                'instanceId': 'openai',
                'name': 'OpenAI',
                'ready': true,
                'authenticated': true,
                'keyConfigured': true
              }
            ],
            'enginesError': null,
            'defaultInstanceId': null,
            'defaultModel': null,
          };
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'running': true,
            'threads': [],
            'bots': bots
          };
        case 'createBot':
          final name = (call.arguments as Map)['name'] as String;
          bots = [
            {'id': 'bot-new', 'name': name, 'threadId': 't-new'}
          ];
          return 'bot-new';
        case 'getChatSnapshot':
          final args = call.arguments as Map;
          return {
            'botId': args['botId'],
            'groupId': '',
            'threadId': args['threadId'] ?? 't-new',
            'threads': [],
            'messages': [],
            'busy': false
          };
        case 'getWidgetState':
        case 'getChatDraft':
        case 'getChatAttachmentsDraft':
          return null;
        default:
          return null;
      }
    });
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Welcome to Moze'), findsOneWidget);
    await tester.tap(find.text('Set up a model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(AiSettingsPage), findsOneWidget);
    expect(pendingWelcome, isFalse);
    Navigator.of(tester.element(find.byType(AiSettingsPage))).pop();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MozeWelcomeNextStep), findsOneWidget);
    expect(find.text('Create your first assistant'), findsOneWidget);
    expect(find.text('Create assistant'), findsOneWidget);
    expect(calls.where((m) => m.toLowerCase().contains('test')), isEmpty);
    await tester.tap(find.byKey(const ValueKey('welcome-next-primary')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('New bot'), findsOneWidget);
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'Helper');
    await tester.pump();
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('Create')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(calls, contains('createBot'));
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(
        tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).botId,
        'bot-new');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('missing model explains what is missing and never starts a paid test',
      (tester) async {
    var pendingWelcome = true;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': pendingWelcome, 'eventId': 'evt-w2'};
        case 'completeWelcome':
          pendingWelcome = false;
          return true;
        case 'consumeLaunchTarget':
          return true;
        case 'getAppearance':
          return {'mode': 'dark'};
        case 'getLanguage':
          return 'en';
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null};
        case 'getAiSettings':
          return {'engines': [], 'enginesError': null};
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'running': true,
            'threads': [],
            'bots': [
              {'id': 'bot-1', 'name': 'Helper', 'threadId': 't-1'}
            ]
          };
        case 'getChatSnapshot':
          final args = call.arguments as Map;
          return {
            'botId': args['botId'],
            'groupId': '',
            'threadId': args['threadId'] ?? 't-1',
            'threads': [],
            'messages': [],
            'busy': false
          };
        case 'getWidgetState':
        case 'getChatDraft':
        case 'getChatAttachmentsDraft':
          return null;
        default:
          return null;
      }
    });
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('Set up a model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    Navigator.of(tester.element(find.byType(AiSettingsPage))).pop();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Still missing a model'), findsOneWidget);
    expect(find.textContaining('No usable default model yet'), findsOneWidget);
    expect(find.text('Start chat'), findsNothing);
    expect(find.text('Create assistant'), findsNothing);
    expect(
        calls.where((m) =>
            m == 'sendChatMessage' ||
            m.toLowerCase().contains('modeltest') ||
            m.toLowerCase().contains('testmodel')),
        isEmpty);
    await tester.tap(find.byKey(const ValueKey('welcome-next-close')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MozeWelcomeNextStep), findsNothing);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('existing assistant with a configured default offers Start chat',
      (tester) async {
    var pendingWelcome = true;
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': pendingWelcome, 'eventId': 'evt-w3'};
        case 'completeWelcome':
          pendingWelcome = false;
          return true;
        case 'consumeLaunchTarget':
          return true;
        case 'getAppearance':
          return {'mode': 'dark'};
        case 'getLanguage':
          return 'en';
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null};
        case 'getAiSettings':
          return {
            'defaultInstanceId': 'openai',
            'defaultModel': 'gpt-x',
            'engines': [],
            'enginesError': null
          };
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'running': true,
            'threads': [],
            'bots': [
              {'id': 'bot-1', 'name': 'Helper', 'threadId': 't-1'}
            ]
          };
        case 'getChatSnapshot':
          final args = call.arguments as Map;
          return {
            'botId': args['botId'],
            'groupId': '',
            'threadId': args['threadId'] ?? 't-1',
            'threads': [],
            'messages': [],
            'busy': false
          };
        case 'getWidgetState':
        case 'getChatDraft':
        case 'getChatAttachmentsDraft':
          return null;
        default:
          return null;
      }
    });
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('Set up a model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    Navigator.of(tester.element(find.byType(AiSettingsPage))).pop();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Ready to chat'), findsOneWidget);
    expect(find.text('Start chat'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('welcome-next-primary')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 't-1');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('settings exposes the welcome guide entry wired to its callback',
      (tester) async {
    final messenger2 =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger2.setMockMethodCallHandler(native, (call) async => null);
    await tester.binding.setSurfaceSize(const Size(390, 840));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var reopened = 0;
    Widget hub({Future<void> Function()? onReopenWelcome}) => MaterialApp(
        home: SettingsHubPage(
          running: true,
          language: 'en',
          onLanguageChanged: (_) {},
          showToolCalls: false,
          onShowToolCallsChanged: (_) {},
          onOpenNativeRoute: (_) {},
          onOpenAppearance: () {},
          onReopenWelcome: onReopenWelcome,
        ));
    await tester.pumpWidget(hub(onReopenWelcome: () async {
      reopened++;
    }));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final row = find.byKey(const ValueKey('setting-welcome-guide'));
    expect(find.text('Welcome guide'), findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    expect(reopened, 1);
    await tester.pumpWidget(hub());
    await tester.pump();
    expect(find.byKey(const ValueKey('setting-welcome-guide')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reopening the welcome guide from Settings works in the shell',
      (tester) async {
    var welcomeWrites = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': false};
        case 'completeWelcome':
          welcomeWrites++;
          return true;
        case 'getAppearance':
          return {'mode': 'dark'};
        case 'getLanguage':
          return 'en';
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null};
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'running': true,
            'threads': [],
            'bots': [
              {'id': 'bot-1', 'name': 'Helper'}
            ]
          };
        default:
          return null;
      }
    });
    await tester.binding.setSurfaceSize(const Size(390, 840));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(MozeWelcome), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home-settings-button')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final row = find.byKey(const ValueKey('setting-welcome-guide'));
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(MozeWelcome), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('welcome-skip')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(MozeWelcome), findsNothing);
    expect(welcomeWrites, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('notification takes precedence over the first-use guide and dedupes',
      (tester) async {
    var pendingWelcome = true;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': pendingWelcome, 'eventId': 'evt-w4'};
        case 'completeWelcome':
          pendingWelcome = false;
          return true;
        case 'consumeLaunchTarget':
          return true;
        case 'getAppearance':
          return {'mode': 'dark'};
        case 'getLanguage':
          return 'en';
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null};
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'running': true,
            'threads': [],
            'bots': []
          };
        case 'getChatSnapshot':
          final args = call.arguments as Map;
          return {
            'botId': args['botId'],
            'groupId': '',
            'threadId': args['threadId'] ?? 't-2',
            'threads': [],
            'messages': [],
            'busy': false
          };
        default:
          return null;
      }
    });
    await tester.pumpWidget(const OpenMausBotApp());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(MozeWelcome), findsOneWidget);
    const event = {
      'eventId': 'evt-notify',
      'botId': 'bot-2',
      'threadId': 't-2',
      'showWelcome': true,
    };
    handleMozeLaunchMethodCall(const MethodCall('launchTargetChanged', event));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MozeWelcome), findsNothing);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(
        tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).botId,
        'bot-2');
    expect(pendingWelcome, isFalse);
    final consumedBefore = calls.where((m) => m == 'consumeLaunchTarget').length;
    expect(consumedBefore, 1);
    // Duplicate delivery of the same event does not navigate twice.
    handleMozeLaunchMethodCall(const MethodCall('launchTargetChanged', event));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(calls.where((m) => m == 'consumeLaunchTarget').length, consumedBefore);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
