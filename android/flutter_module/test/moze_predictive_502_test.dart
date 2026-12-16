import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';
import 'package:openmausbot_flutter/widgets/moze_remote_visual_scope.dart';

/// Real WidgetsBinding dispatch path used by the Android embedding. Android's
/// BackEvent touch positions are physical pixels, independent of devicePixelRatio.
Future<void> _event(WidgetTester t, String method,
    {double p = 0, double x = 8, bool right = false}) async {
  final data =
      method == 'startBackGesture' || method == 'updateBackGestureProgress'
          ? <String, Object?>{
              'progress': p,
              'swipeEdge': right ? 1 : 0,
              'touchOffset': <double>[x, 400]
            }
          : null;
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, data)),
    (_) {},
  );
  await t.pump();
}

const _start = 'startBackGesture';
const _move = 'updateBackGestureProgress';
const _commit = 'commitBackGesture';
const _cancel = 'cancelBackGesture';
const _leaf = ValueKey('live-page');
const _sheet = ValueKey('live-sheet');

class _StackCounter extends NavigatorObserver {
  int pops = 0, starts = 0, ends = 0;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pops++;
  }

  @override
  void didStartUserGesture(
      Route<dynamic> route, Route<dynamic>? previousRoute) {
    starts++;
  }

  @override
  void didStopUserGesture() {
    ends++;
  }
}

class _Host {
  final key = GlobalKey<NavigatorState>();
  final router = PredictiveBackRouter();
  final counter = _StackCounter();
  NavigatorState get nav => key.currentState!;

  Future<void> open(WidgetTester t,
      {Widget? child, bool reduced = false}) async {
    t.view.devicePixelRatio = 3;
    t.view.physicalSize = const Size(1080, 2340);
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(
        platform: TargetPlatform.android,
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: MozePredictiveBackPageTransitionsBuilder(),
        }),
      ),
      navigatorKey: key,
      navigatorObservers: [router, counter],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: PredictiveBackPopups(router: router, child: child!),
      ),
      home: const Scaffold(body: Center(child: Text('origin'))),
    ));
    await t.pumpAndSettle();
    nav.push<void>(MaterialPageRoute(
      builder: (context) =>
          Scaffold(key: _leaf, body: child ?? const Text('detail')),
    ));
    await t.pumpAndSettle();
  }

  Future<void> sheet(WidgetTester t) async {
    showModalBottomSheet<void>(
        context: t.element(find.byKey(_leaf)),
        builder: (_) =>
            const SizedBox(key: _sheet, width: double.infinity, height: 360));
    await t.pumpAndSettle();
  }

  void balanced(WidgetTester t, {required int pops}) {
    expect(counter.pops, pops);
    expect(counter.ends, counter.starts);
    expect(nav.userGestureInProgress, isFalse);
    expect(t.takeException(), isNull);
  }
}

void main() {
  for (final right in [false, true]) {
    testWidgets(
        '502: both edges follow finger, reveal without vanishing, reverse (right=$right)',
        (t) async {
      final h = _Host();
      await h.open(t);
      final rect = t.getRect(find.byKey(_leaf));
      double x(double d) => right ? 1072 - d : 8 + d;
      await _event(t, _start, x: x(0), right: right);
      await _event(t, _move, x: x(130), right: right);
      final near = t.getRect(find.byKey(_leaf));
      expect(near.width, lessThan(rect.width));
      expect(
          (near.center.dx - rect.center.dx) * (right ? -1 : 1), greaterThan(0));
      await _event(t, _move, x: x(480), right: right);
      await t.pump(const Duration(milliseconds: 130));
      final far = t.getRect(find.byKey(_leaf));
      expect(far.width, lessThan(near.width));
      expect(far.width, greaterThan(.83 * rect.width));
      expect(find.text('origin'), findsOneWidget);
      await _event(t, _move, x: x(40), right: right);
      expect(t.getRect(find.byKey(_leaf)).width, greaterThan(far.width));
      await _event(t, _cancel);
      await t.pumpAndSettle();
      expect(t.getRect(find.byKey(_leaf)), rect);
      h.balanced(t, pops: 0);
    });
  }

  testWidgets(
      '502: OPPO fallback uses physical units, genuine normalized zero stays zero',
      (t) async {
    t.view.devicePixelRatio = 3;
    t.view.physicalSize = const Size(1080, 2340);
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    PredictiveBackEvent e(double x, double p) => PredictiveBackEvent.fromMap({
          'progress': p,
          'swipeEdge': 0,
          'touchOffset': [x, 400.0]
        });
    final progress = BackGestureProgress()..start(e(0, 0));
    expect(progress.read(e(135, 0)), closeTo(.25, .001));
    expect(progress.read(e(180, .55)), closeTo(.55, .001));
    expect(progress.read(e(150, 0)), 0);
  });

  testWidgets('502: an enabled inner step on a page does not also pop its host',
      (t) async {
    final h = _Host();
    var leaves = 0;
    await h.open(t,
        child: MozePredictiveBackLevel(
            enabled: true,
            onBack: () => leaves++,
            child: const Text('subfolder')));
    await _event(t, _start);
    await _event(t, _move, p: .76);
    await _event(t, _commit);
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(leaves, 1);
    expect(find.text('subfolder'), findsOneWidget);
    h.balanced(t, pops: 0);
  });

  testWidgets(
      '502: popup owns back above an inner step, does not jump to start on commit',
      (t) async {
    final h = _Host();
    var parentPops = 0;
    await h.open(t,
        child: MozePredictiveBackLevel(
            enabled: true,
            onBack: () => parentPops++,
            child: const Text('level')));
    await h.sheet(t);
    await _event(t, _start);
    await _event(t, _move, p: .65);
    final before = t.getTopLeft(find.byKey(_sheet)).dy;
    await _event(t, _commit);
    expect(
        t.getTopLeft(find.byKey(_sheet)).dy, greaterThanOrEqualTo(before - .5));
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(parentPops, 0);
    expect(find.text('level'), findsOneWidget);
    h.balanced(t, pops: 1);
  });

  testWidgets(
      '502: late commit after a new overlay never dismisses either page',
      (t) async {
    final h = _Host();
    await h.open(t);
    final before = t.getRect(find.byKey(_leaf));
    await _event(t, _start);
    await _event(t, _move, p: .48);
    await h.sheet(t);
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(find.byKey(_sheet), findsOneWidget);
    h.nav.pop();
    await t.pumpAndSettle();
    expect(t.getRect(find.byKey(_leaf)), before);
    h.balanced(t, pops: 1);
    await _event(t, _start);
    await _event(t, _move, p: .6);
    await _event(t, _commit);
    await t.pumpAndSettle();
    h.balanced(t, pops: 2);
    expect(find.text('origin'), findsOneWidget);
  });

  testWidgets('502: a busy PopScope cannot be bypassed by a late commit',
      (t) async {
    final h = _Host();
    final locked = ValueNotifier(false);
    addTearDown(locked.dispose);
    await h.open(t,
        child: ValueListenableBuilder<bool>(
            valueListenable: locked,
            builder: (_, busy, child) =>
                PopScope<void>(canPop: !busy, child: child!),
            child: const Text('saving')));
    await _event(t, _start);
    await _event(t, _move, p: .7);
    locked.value = true;
    await t.pump();
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(find.text('saving'), findsOneWidget);
    h.balanced(t, pops: 0);
    await _event(t, _start);
    await _event(t, _move, p: .9);
    await _event(t, _commit);
    await t.pumpAndSettle();
    h.balanced(t, pops: 0);
  });

  testWidgets('502: rapid cancel, re-grab, commit stays on one route',
      (t) async {
    final h = _Host();
    await h.open(t);
    await _event(t, _start);
    await _event(t, _move, p: .63);
    await _event(t, _cancel);
    await t.pump(const Duration(milliseconds: 25));
    final before = t.getRect(find.byKey(_leaf));
    await _event(t, _start);
    expect(t.getRect(find.byKey(_leaf)).width, closeTo(before.width, .5));
    await _event(t, _move, p: .7);
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(find.text('origin'), findsOneWidget);
    h.balanced(t, pops: 1);
  });

  testWidgets(
      '502: cancelled swipe preserves composing text, focus and selection',
      (t) async {
    final h = _Host();
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await h.open(t, child: TextField(focusNode: focus, controller: controller));
    await t.showKeyboard(find.byType(EditableText));
    const composing = TextEditingValue(
        text: '语音',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 1, end: 2));
    t.testTextInput.updateEditingValue(composing);
    await t.pump();
    final state = t.state<EditableTextState>(find.byType(EditableText));
    await _event(t, _start);
    await _event(t, _move, p: .8);
    await _event(t, _cancel);
    await t.pumpAndSettle();
    expect(controller.value, composing);
    expect(focus.hasFocus, isTrue);
    expect(t.state<EditableTextState>(find.byType(EditableText)), same(state));
    h.balanced(t, pops: 0);
  });

  testWidgets('502: reduced motion avoids zoom and still commits a single pop',
      (t) async {
    final h = _Host();
    await h.open(t, reduced: true);
    final before = t.getRect(find.byKey(_leaf));
    await _event(t, _start);
    await _event(t, _move, p: .52);
    expect(t.getRect(find.byKey(_leaf)), before);
    await _event(t, _commit);
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(find.text('origin'), findsOneWidget);
    h.balanced(t, pops: 1);
  });

  for (final index in [1, 2]) {
    testWidgets(
        '502: tab $index previews only live home; cancel, regrab and commit',
        (t) async {
      final h = _Host();
      var selected = index;
      var calls = 0;
      final home = GlobalKey();
      await h.open(t,
          child: StatefulBuilder(
              builder: (_, update) => MozeTabStack(
                    index: selected,
                    pages: [
                      SizedBox.expand(
                          key: home, child: const Text('home state')),
                      const SizedBox.expand(key: ValueKey(1)),
                      const SizedBox.expand(key: ValueKey(2)),
                    ],
                    backIdentity: (selected, 'workspace-a'),
                    onBackToFirst: () => update(() {
                      calls++;
                      selected = 0;
                    }),
                  )));
      final original = home.currentContext;
      final target = find.byKey(ValueKey(index));
      final before = t.getRect(target);
      expect(find.text('home state'), findsNothing);
      await _event(t, _start);
      await _event(t, _move, p: .6);
      expect(find.text('home state'), findsOneWidget);
      expect(home.currentContext, same(original));
      expect(TickerMode.valuesOf(home.currentContext!).enabled, isFalse);
      expect(t.getRect(target).width, lessThan(before.width));
      await _event(t, _cancel);
      await t.pump(const Duration(milliseconds: 24));
      final reverting = t.getRect(target);
      await _event(t, _start);
      expect(t.getRect(target), reverting);
      await _event(t, _move, p: .5);
      await _event(t, _cancel);
      await t.pumpAndSettle();
      expect(t.getRect(target), before);
      expect(find.text('home state'), findsNothing);
      expect(calls, 0);
      await _event(t, _start);
      await _event(t, _move, p: .65);
      await _event(t, _commit);
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(home.currentContext, same(original));
      expect(TickerMode.valuesOf(home.currentContext!).enabled, isTrue);
      expect(target, findsNothing);
      h.balanced(t, pops: 0);
    });

    testWidgets(
        '502: button back tab $index first leaves visible inner step; inactive tab inert',
        (t) async {
      final h = _Host();
      var selected = index;
      final inner = [false, true, true];
      final actions = <int>[];
      await h.open(t,
          child: StatefulBuilder(
              builder: (_, update) => MozeTabStack(
                    index: selected,
                    pages: [
                      const Text('home state'),
                      for (final n in [1, 2])
                        Builder(builder: (context) {
                          final active =
                              TickerMode.valuesOf(context).enabled && inner[n];
                          void leave() => update(() {
                                actions.add(n);
                                inner[n] = false;
                              });
                          return PopScope(
                            canPop: !active,
                            onPopInvokedWithResult: (pop, _) {
                              if (!pop && active) leave();
                            },
                            child: MozePredictiveBackLevel(
                                enabled: active,
                                onBack: leave,
                                child: Text('folder $n')),
                          );
                        }),
                    ],
                    backIdentity: (selected, 'workspace-a'),
                    onBackToFirst: () => update(() {
                      actions.add(0);
                      selected = 0;
                    }),
                  )));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(actions, [index]);
      expect(selected, index);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(actions, [index, 0]);
      expect(selected, 0);
      expect(inner[index == 1 ? 2 : 1], isTrue);
      h.balanced(t, pops: 0);
    });
  }

  testWidgets(
      '502: change of workspace during a sweep invalidates its late commit',
      (t) async {
    final h = _Host();
    final source = ValueNotifier('old');
    addTearDown(source.dispose);
    var calls = 0;
    await h.open(t,
        child: ValueListenableBuilder<String>(
            valueListenable: source,
            builder: (_, key, child) => MozeTabStack(
                index: 1,
                pages: [const Text('home'), Text(key)],
                backIdentity: (1, key),
                onBackToFirst: () => calls++)));
    await _event(t, _start);
    await _event(t, _move, p: .6);
    source.value = 'new';
    await t.pump();
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(find.text('new'), findsOneWidget);
    expect(calls, 0);
    h.balanced(t, pops: 0);
  });

  testWidgets(
      '502: remote protection retains its monotonic drag and modal isolates commit',
      (t) async {
    final h = _Host();
    MozeRemoteVisualActivity.enter();
    addTearDown(MozeRemoteVisualActivity.leave);
    await h.open(t,
        child: const MozeRemoteVisualScope(child: Text('remote placeholder')));
    await _event(t, _start);
    await _event(t, _move, p: .7);
    final held = t.getRect(find.byKey(_leaf));
    await _event(t, _move, p: .2);
    expect(t.getRect(find.byKey(_leaf)), held);
    await _event(t, _cancel);
    await t.pumpAndSettle();
    await h.sheet(t);
    await _event(t, _start);
    await _event(t, _move, p: .9);
    await _event(t, _commit);
    await _event(t, _commit);
    await t.pumpAndSettle();
    expect(find.text('remote placeholder'), findsOneWidget);
    h.balanced(t, pops: 1);
  });
}
