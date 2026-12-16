import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/widgets/moze_remote_theme_guard.dart';
import 'predictive_back_test.dart' show sendBackGesture;

void main() {
  for (final zero in [false, true]) {
    testWidgets(
        'QA 407: reverse in same predictive back sweep, touch-only=$zero',
        (t) async {
      final router = PredictiveBackRouter();
      await t.pumpWidget(MaterialApp(
          navigatorObservers: [router],
          builder: (context, child) =>
              PredictiveBackPopups(router: router, child: child!),
          home: Scaffold(
              body: Builder(
                  builder: (c) => TextButton(
                      onPressed: () => showModalBottomSheet<void>(
                          context: c,
                          builder: (_) => const SizedBox(
                              height: 300,
                              child: Center(child: Text('sheet')))),
                      child: const Text('open'))))));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      double y() => t.getCenter(find.text('sheet')).dy;
      final initial = y();
      await sendBackGesture(t, 'startBackGesture', touchX: 10);
      await sendBackGesture(t, 'updateBackGestureProgress',
          progress: zero ? 0 : .7, touchX: 290);
      await t.pump();
      final far = y();
      await sendBackGesture(t, 'updateBackGestureProgress',
          progress: zero ? 0 : .2, touchX: 90);
      await t.pump();
      final near = y();
      await sendBackGesture(t, 'cancelBackGesture');
      await t.pumpAndSettle();
      print(
          'QA sweep touch-only=$zero resting=$initial far=$far near=$near cancelled=${y()}');
      expect(y(), closeTo(initial, .5));
      expect(near, inExclusiveRange(initial, far));
    });
  }
  testWidgets('remote wrapper still pins 406 predictive preview until cancel',
      (t) async {
    final router = PredictiveBackRouter();
    await t.pumpWidget(MaterialApp(
      navigatorObservers: [router],
      builder: (_, child) =>
          PredictiveBackPopups(router: router, child: child!),
      home: MozeProtectedRemote(
          child: Scaffold(
              body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            builder: (_) => const SizedBox(
                height: 300, child: Center(child: Text('remote mock'))),
          ),
          child: const Text('open remote mock'),
        ),
      ))),
    ));
    await t.tap(find.text('open remote mock'));
    await t.pumpAndSettle();
    final original = t.getCenter(find.text('remote mock')).dy;
    await sendBackGesture(t, 'startBackGesture', touchX: 10);
    await sendBackGesture(t, 'updateBackGestureProgress',
        progress: .7, touchX: 290);
    await t.pump();
    final far = t.getCenter(find.text('remote mock')).dy;
    await sendBackGesture(t, 'updateBackGestureProgress',
        progress: .2, touchX: 90);
    await t.pump();
    expect(t.getCenter(find.text('remote mock')).dy, closeTo(far, .5));
    await sendBackGesture(t, 'cancelBackGesture');
    await t.pumpAndSettle();
    expect(t.getCenter(find.text('remote mock')).dy, closeTo(original, .5));
    await t.pumpWidget(const SizedBox.shrink());
  });
}
