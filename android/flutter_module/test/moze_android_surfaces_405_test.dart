import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterDataPage;
import 'package:openmausbot_flutter/predictive_back.dart';

import 'predictive_back_test.dart' show sendBackGesture;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Map<String, Object?> files(String name) => {
        'files': [
          {
            'name': name,
            'origin': 'Demo',
            'originKind': 'workspace',
            'isText': true,
            'mime': 'text/plain',
            'path': '/synthetic/$name',
            'size': 4
          }
        ],
      };

  Future<void> open(WidgetTester t,
      {bool dark = false, double scale = 1}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 780);
    addTearDown(() {
      t.view.resetViewInsets();
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    final router = PredictiveBackRouter();
    await t.pumpWidget(MaterialApp(
      navigatorObservers: [router],
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: PredictiveBackPopups(router: router, child: child!)),
      theme: ThemeData(
          platform: TargetPlatform.android,
          brightness: dark ? Brightness.dark : Brightness.light,
          pageTransitionsTheme: const PageTransitionsTheme(builders: {
            TargetPlatform.android: MozePredictiveBackPageTransitionsBuilder(),
          })),
      home: Scaffold(
          body: Builder(
              builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                          builder: (_) => FlutterDataPage(
                              surface: 'files',
                              bots: const [],
                              onOpenChat: (_, __) async {}))),
                  child: const Text('Open workspace files')))),
    ));
    await t.tap(find.text('Open workspace files'));
    await t.pumpAndSettle();
  }

  for (final dark in [false, true]) {
    testWidgets(
        'files preserve Chinese IME under landscape resize and resume (dark=$dark)',
        (t) async {
      messenger.setMockMethodCallHandler(channel, (c) async => files('测试.txt'));
      await open(t, dark: dark, scale: 2);
      final editor = find.byType(EditableText);
      await t.showKeyboard(editor);
      const composing = TextEditingValue(
          text: '测试',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 1, end: 2));
      t.testTextInput.updateEditingValue(composing);
      await t.pump();
      t.view.physicalSize = const Size(780, 360);
      t.view.viewInsets = const FakeViewPadding(bottom: 202);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(t.widget<EditableText>(editor).controller.value, composing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      t.view.resetViewInsets();
      t.view.physicalSize = const Size(360, 780);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(t.widget<EditableText>(editor).controller.text, '测试');
      expect(find.text('测试.txt'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Open workspace files'), findsOneWidget);
    });
  }

  testWidgets('files suppress late refresh or error after later success',
      (t) async {
    final delayed = Completer<Object?>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method != 'getSurfaceSnapshot') return null;
      calls++;
      return switch (calls) {
        1 => files('first.txt'),
        2 => delayed.future,
        _ => files('last.txt'),
      };
    });
    await open(t);
    await t.tap(find.byTooltip('Refresh'));
    await t.pump();
    await t.tap(find.byTooltip('Refresh'));
    await t.pumpAndSettle();
    expect(find.text('last.txt'), findsOneWidget);
    delayed.complete(files('stale.txt'));
    await t.pumpAndSettle();
    expect(find.text('last.txt'), findsOneWidget);
    expect(find.text('stale.txt'), findsNothing);
  });

  testWidgets('files error recovers without disclosing native diagnostics',
      (t) async {
    var fails = true;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (fails) {
        throw PlatformException(
            code: 'offline', message: 'synthetic diagnostic must stay private');
      }
      return files('retry.txt');
    });
    await open(t);
    expect(find.textContaining('synthetic diagnostic'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
    fails = false;
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('retry.txt'), findsOneWidget);
  });

  testWidgets(
      'files filter sheet handles Android predictive back cancel then commit',
      (t) async {
    messenger.setMockMethodCallHandler(channel, (c) async => files('demo.txt'));
    await open(t);
    await t.tap(find.byTooltip('Filter and sort files'));
    await t.pumpAndSettle();
    expect(find.text('Apply filters'), findsOneWidget);
    await sendBackGesture(t, 'startBackGesture', progress: 0.3);
    await sendBackGesture(t, 'updateBackGestureProgress', progress: 0.6);
    await sendBackGesture(t, 'cancelBackGesture');
    await t.pumpAndSettle();
    expect(find.text('Apply filters'), findsOneWidget);
    await sendBackGesture(t, 'startBackGesture', progress: 0.3);
    await sendBackGesture(t, 'updateBackGestureProgress', progress: 0.6);
    await sendBackGesture(t, 'commitBackGesture');
    await t.pumpAndSettle();
    expect(find.text('Apply filters'), findsNothing);
    expect(find.text('demo.txt'), findsOneWidget);
  });
}
