import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/predictive_back.dart';

/// Sends the platform messages Android uses to drive a predictive back gesture
/// (the engine forwards `startBackGesture` / `updateBackGestureProgress` /
/// `commitBackGesture` / `cancelBackGesture` on `flutter/backgesture`).
Future<void> sendBackGesture(WidgetTester tester, String method,
    {double progress = 0.0, double touchX = 10}) async {
  final arguments = method == 'startBackGesture' ||
          method == 'updateBackGestureProgress'
      ? <String, Object?>{
          'progress': progress,
          'swipeEdge': 0,
          'touchOffset': <double>[touchX, 800],
        }
      : <String, Object?>{};
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec()
        .encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );
  await tester.pump();
}

Widget _app(PredictiveBackRouter router, Widget home) => MaterialApp(
      navigatorObservers: [router],
      builder: (context, child) =>
          PredictiveBackPopups(router: router, child: child!),
      // Mirrors the app theme in main.dart: page routes get the vendored
      // predictive transition instead of the framework's.
      theme: ThemeData(
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: MozePredictiveBackPageTransitionsBuilder(),
        }),
      ),
      home: home,
    );

void main() {
  testWidgets('bottom sheet follows the gesture and pops on commit',
      (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => const SizedBox(
                key: ValueKey('sheet'),
                height: 320,
                child: Center(child: Text('sheet body')),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('sheet body'), findsOneWidget);
    final restingTop = tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy;

    await sendBackGesture(tester, 'startBackGesture', progress: 0.4);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.4);
    await tester.pump();
    final movedTop = tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy;
    expect(movedTop, greaterThan(restingTop),
        reason: 'the sheet should have moved down with the gesture');

    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet body'), findsNothing);
  });

  testWidgets('cancelled gesture returns the sheet to rest', (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => const SizedBox(
                key: ValueKey('sheet'),
                height: 320,
                child: Center(child: Text('sheet body')),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final restingTop = tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy;

    await sendBackGesture(tester, 'startBackGesture', progress: 0.5);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.5);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy,
        greaterThan(restingTop));

    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet body'), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy, restingTop);
  });

  testWidgets('dialog follows the gesture and pops on commit', (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const AlertDialog(
                key: ValueKey('dialog'),
                content: Text('dialog body'),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('dialog body'), findsOneWidget);
    final restingOpacity = _dialogOpacity(tester);
    expect(restingOpacity, closeTo(1.0, 0.01));

    await sendBackGesture(tester, 'startBackGesture', progress: 0.6);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.6);
    await tester.pump();
    expect(find.text('dialog body'), findsOneWidget);
    expect(_dialogOpacity(tester), lessThan(restingOpacity),
        reason: 'the dialog should fade out with the gesture');

    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('dialog body'), findsNothing);
  });

  testWidgets('page routes shrink with the gesture and pop on commit',
      (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                    builder: (_) => const Scaffold(
                        body: Center(child: Text('page body'))))),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('page body'), findsOneWidget);
    final resting = tester.getRect(find.text('page body'));

    await sendBackGesture(tester, 'startBackGesture', progress: 0.05);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.2);
    await tester.pump();
    final shrunk = tester.getRect(find.text('page body'));
    expect(shrunk.width, lessThan(resting.width),
        reason: 'the page should scale down with the gesture');

    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('page body'), findsNothing);
  });

  testWidgets('page routes follow the touch drag when progress is zero',
      (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                    builder: (_) => const Scaffold(
                        body: Center(child: Text('page body'))))),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final resting = tester.getRect(find.text('page body'));

    // ColorOS: progress stays 0 while the touch keeps moving right.
    await sendBackGesture(tester, 'startBackGesture',
        progress: 0, touchX: 10);
    await sendBackGesture(tester, 'updateBackGestureProgress',
        progress: 0, touchX: 150);
    await tester.pump();
    expect(tester.getRect(find.text('page body')).width,
        lessThan(resting.width));

    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('page body'), findsOneWidget);
    expect(tester.getRect(find.text('page body')).width, resting.width);
  });


  testWidgets('devices that report zero progress follow the touch drag',
      (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => const SizedBox(
                key: ValueKey('sheet'),
                height: 320,
                child: Center(child: Text('sheet body')),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final restingTop = tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy;

    // ColorOS reports progress 0 for every event; the drag still moves.
    await sendBackGesture(tester, 'startBackGesture',
        progress: 0, touchX: 10);
    await sendBackGesture(tester, 'updateBackGestureProgress',
        progress: 0, touchX: 210);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey('sheet'))).dy,
        greaterThan(restingTop),
        reason: 'the derived progress should move the sheet');

    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet body'), findsNothing);
  });

  testWidgets('an inner step follows the gesture and commits its own back',
      (tester) async {
    final router = PredictiveBackRouter();
    var level = 1;
    late StateSetter setSheetState;
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => StatefulBuilder(
                builder: (context, setState) {
                  setSheetState = setState;
                  return PredictiveBackStep(
                    enabled: level > 0,
                    onBack: () => setState(() => level = 0),
                    builder: (context, drag) => SizedBox(
                      key: const ValueKey('step'),
                      height: 300,
                      child: Center(
                          child: Text(level == 0 ? 'level zero' : 'level one')),
                    ),
                  );
                },
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('level one'), findsOneWidget);

    await sendBackGesture(tester, 'startBackGesture', progress: 0.2);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.4);
    await tester.pump();
    expect(find.text('level one'), findsOneWidget,
        reason: 'the step owns the gesture; the sheet must not pop yet');

    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('level zero'), findsOneWidget);
    expect(find.text('level one'), findsNothing);

    // Once the inner level is gone the next gesture closes the sheet.
    await sendBackGesture(tester, 'startBackGesture', progress: 0.3);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.5);
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('step')), findsNothing);
  });

  testWidgets('a cancelled step gesture springs back to the inner level',
      (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => StatefulBuilder(
                builder: (context, setState) => PredictiveBackStep(
                  enabled: true,
                  onBack: () => setState(() {}),
                  builder: (context, drag) => SizedBox(
                    key: const ValueKey('step'),
                    height: 300,
                    child: Text('drag=${drag.toStringAsFixed(2)}'),
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await sendBackGesture(tester, 'startBackGesture', progress: 0.2);
    await sendBackGesture(tester, 'updateBackGestureProgress', progress: 0.6);
    await tester.pump();
    expect(find.textContaining('drag=0.6'), findsOneWidget);

    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.textContaining('drag=0.00'), findsOneWidget);
  });

  testWidgets('button back still pops the sheet without a preview',
      (tester) async {
    final router = PredictiveBackRouter();
    await tester.pumpWidget(_app(
      router,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => const SizedBox(
                key: ValueKey('sheet'),
                height: 240,
                child: Center(child: Text('sheet body')),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // A button event reports no touch position, so the router must leave it to
    // the framework; the sheet closes through the normal pop path.
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(
          const MethodCall('startBackGesture', <String, Object?>{
        'progress': 0.0,
        'swipeEdge': 0,
      })),
      (_) {},
    );
    await tester.pump();
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet body'), findsNothing);
  });
}

double _dialogOpacity(WidgetTester tester) {
  final opacity = tester
      .widgetList<FadeTransition>(find.byType(FadeTransition))
      .map((transition) => transition.opacity.value)
      .reduce((a, b) => a * b);
  return opacity;
}
