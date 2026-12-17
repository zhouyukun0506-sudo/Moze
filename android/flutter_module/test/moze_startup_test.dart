import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart'
    show AiSettingsPage, OpenMausBotApp;
import 'package:openmausbot_flutter/widgets/moze_startup.dart';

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
}
