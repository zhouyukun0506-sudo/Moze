import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/navigation_dock.dart' as fl;
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/app_icon.dart';
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/widgets/moze_anchored_menu.dart';
import 'package:openmausbot_flutter/widgets/moze_primitives.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';

import 'predictive_back_test.dart' show sendBackGesture;

const _target = ValueKey('trigger');
const _tick = Duration(milliseconds: 16);

Widget _app(Widget child,
        {bool reduced = false, double scale = 1, bool rtl = false}) =>
    MaterialApp(
        home: MediaQuery(
      data: MediaQueryData(
          size: const Size(320, 680),
          padding: const EdgeInsets.only(top: 37, bottom: 26),
          disableAnimations: reduced,
          textScaler: TextScaler.linear(scale)),
      child: Directionality(
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          child: Material(
              child: Center(child: SizedBox(width: 320, child: child)))),
    ));

void main() {
  testWidgets('retarget at every frame inherits both position and velocity',
      (t) async {
    final spring = fl.DockSpring(t, 0);
    addTearDown(spring.dispose);
    final physics = SpringDescription.withDampingRatio(
        mass: 1, stiffness: 311, ratio: .593);
    spring.springTo(1, physics);
    await t.pump();
    await t.pump(_tick);
    expect(spring.value, greaterThan(0));
    for (final target in [0.0, 1.0, .6, .1, 1.0, 0.0]) {
      final oldValue = spring.value;
      final oldSpeed = spring.velocity;
      spring.springTo(target, physics);
      expect(spring.value, closeTo(oldValue, .00001));
      expect(spring.velocity, closeTo(oldSpeed, .00001));
      await t.pump(_tick);
      expect(spring.value, isNot(oldValue));
    }
    await t.pumpAndSettle();
    expect(spring.value, 0);
  });

  testWidgets('paint-only press preserves edge hit, focus and child on disable',
      (t) async {
    var hits = 0;
    Widget frame({bool reduced = false, bool enabled = true}) => _app(
        Center(
            child: ElasticPress(
                scale: .9,
                enabled: enabled,
                child: SizedBox(
                    key: _target,
                    width: 100,
                    height: 48,
                    child: InkWell(onTap: () => hits++)))),
        reduced: reduced);
    await t.pumpWidget(frame());
    final item = find.byKey(_target);
    final box = t.renderObject<RenderBox>(item);
    final bounds = t.getRect(item);
    final down = await t.startGesture(bounds.topLeft + const Offset(2, 24));
    await t.pumpAndSettle();
    expect(fl.ElasticPress.paintBoundsOf(box).width, closeTo(90, .001));
    expect(t.getRect(item), bounds);
    await down.up();
    await t.pump();
    expect(hits, 1);
    await t.pump(_tick);
    expect(fl.ElasticPress.paintBoundsOf(box).width, inExclusiveRange(90, 100));
    await t.pumpWidget(frame(enabled: false));
    expect(fl.ElasticPress.paintBoundsOf(box).width, 100);
    await t.pumpWidget(frame(reduced: true));
    expect(t.renderObject<RenderBox>(item), same(box));
    final again = await t.startGesture(bounds.center);
    await t.pumpAndSettle();
    expect(fl.ElasticPress.paintBoundsOf(box).width, 100);
    await again.cancel();
    expect(hits, 1);
  });

  testWidgets('disabled toggles and nested commands have no phantom press',
      (t) async {
    await t.pumpWidget(_app(Column(mainAxisSize: MainAxisSize.min, children: [
      const ElasticPress(child: SwitchListTile(value: false, onChanged: null)),
      const ElasticPress(
          child: CheckboxListTile(value: false, onChanged: null)),
      ElasticPress(child: ListTile(enabled: false, onTap: () {})),
      const ElasticPress(
          child: ExpansionTile(enabled: false, title: Text('Closed'))),
      ElasticPress(
          child: PopupMenuButton(enabled: false, itemBuilder: (_) => [])),
      const ElasticPress(
          child: ElasticPress(
              child: IconButton(icon: Icon(Icons.clear), onPressed: null))),
    ])));
    final presses =
        t.widgetList<fl.ElasticPress>(find.byType(fl.ElasticPress)).toList();
    expect(presses, hasLength(6));
    expect(presses.every((p) => !p.enabled), isTrue);
  });

  for (final reduced in [false, true]) {
    testWidgets(
        'six rapid selections, cancel, custom ordering and reselect: reduced=$reduced',
        (t) async {
      const labels = ['Devices', 'Custom', 'Chats', 'Workspace'];
      const icons = [
        (Icons.devices_outlined, Icons.devices),
        (Icons.star_outline, Icons.star),
        (Icons.chat_bubble_outline, Icons.chat_bubble),
        (Icons.workspaces_outlined, Icons.workspaces)
      ];
      final hits = <int>[];
      final value = ValueNotifier(0);
      addTearDown(value.dispose);
      Widget frame({bool reorder = false}) => _app(
          ValueListenableBuilder(
            valueListenable: value,
            builder: (_, index, child) =>
                Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                  height: 120,
                  child: MozeTabStack(index: index, pages: [
                    for (final label in labels)
                      Center(child: Text('Page $label'))
                  ])),
              FloatingDock(
                  selectedIndex: index,
                  labels: labels,
                  icons: reorder ? icons.reversed.toList() : icons,
                  onSelected: (i) {
                    hits.add(i);
                    value.value = i;
                  }),
            ]),
          ),
          reduced: reduced);
      await t.pumpWidget(frame());
      final dock = t.widget<fl.NavigationDock>(find.byType(fl.NavigationDock));
      expect(dock.destinations[0].glyph, AppGlyphs.devices);
      expect(dock.destinations[2].glyph, AppIcon.chatGlyph);
      expect(t.widget<AppIcon>(find.byType(AppIcon)).icon, Icons.star_outline);
      final bar = t.getRect(find.byType(fl.FloatingNavigationBar));
      final outside = t.getRect(find.byType(FloatingDock));
      expect(outside.bottom - bar.bottom, 26);
      expect(bar.top - outside.top, 8);
      Finder destination(int i) => find.bySemanticsLabel(labels[i]);
      for (final i in [1, 3, 2, 3, 0, 1]) {
        await t.tap(destination(i));
        await t.pump(_tick);
      }
      await t.pumpAndSettle();
      expect(hits, [1, 3, 2, 3, 0, 1]);
      expect(find.text('Page Custom'), findsOneWidget);
      expect(t.widget<AppIcon>(find.byType(AppIcon)).icon, Icons.star);
      final drag = await t.startGesture(t.getCenter(destination(1)));
      await drag.moveTo(t.getCenter(destination(3)));
      await t.pump(_tick);
      await drag.cancel();
      await t.pumpAndSettle();
      expect(hits, hasLength(6));
      await t.tap(destination(1));
      await t.pumpAndSettle();
      expect(hits.last, 1);
      expect(hits, hasLength(7));
      final held = await t.startGesture(t.getCenter(destination(3)));
      await t.pumpWidget(frame(reorder: true));
      await held.up();
      await t.pumpAndSettle();
      expect(hits, hasLength(7));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      'large segments scroll in RTL, remain legible and respect disabled values',
      (t) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final choices = <int>[];
    Widget frame(int value, {bool enabled = true}) => _app(
        SegmentedControl<int>(
          segments: const [(0, 'Gone'), (1, 'Bots (1)'), (2, 'Next')],
          value: value,
          onChanged: enabled ? choices.add : null,
          controller: controller,
          scrollbarKey: const ValueKey('persistent'),
          keyFor: (i) => ValueKey(i),
        ),
        rtl: true,
        scale: 2);
    await t.pumpWidget(frame(0));
    await t.pumpAndSettle();
    expect(controller.offset, 0);
    await t.pumpWidget(frame(2));
    await t.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    expect(find.byKey(const ValueKey(2)).hitTestable(), findsOneWidget);
    expect(
        t
            .renderObject<RenderParagraph>(find.text('Bots (1)'))
            .didExceedMaxLines,
        isFalse);
    await t.pumpWidget(frame(1, enabled: false));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey(1)));
    expect(choices, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    expect(controller.hasClients, isFalse);
    controller.addListener(() {});
  });

  for (final above in [true, false]) {
    testWidgets(
        'menu originates at actual bounds, follows back, cancels and commits above=$above',
        (t) async {
      final router = PredictiveBackRouter();
      await t.pumpWidget(MaterialApp(
        navigatorObservers: [router],
        builder: (_, child) =>
            PredictiveBackPopups(router: router, child: child!),
        home: Scaffold(
            body: Align(
                alignment:
                    above ? const Alignment(.8, .8) : const Alignment(-.8, -.8),
                child: const SizedBox(key: _target, width: 74, height: 44))),
      ));
      final trigger = find.byKey(_target);
      final source = t.getRect(trigger);
      final result =
          showMozeAnchoredMenu<int>(context: t.element(trigger), items: const [
        PopupMenuItem(value: 1, child: Text('One')),
        PopupMenuItem(value: 2, child: Text('Two')),
      ]);
      final menu = find.byType(SingleChildScrollView);
      Rect painted() {
        final box = t.renderObject<RenderBox>(menu);
        return Rect.fromPoints(box.localToGlobal(Offset.zero),
            box.localToGlobal(box.size.bottomRight(Offset.zero)));
      }

      await t.pump();
      expect(painted(), moreOrLessEqualsRect(source));
      await t.pumpAndSettle();
      final rest = painted();
      expect(rest.width, greaterThan(source.width));
      await sendBackGesture(t, 'startBackGesture', progress: .2);
      await sendBackGesture(t, 'updateBackGestureProgress', progress: .5);
      expect(painted(), moreOrLessEqualsRect(Rect.lerp(source, rest, .5)!));
      await sendBackGesture(t, 'cancelBackGesture');
      await t.pumpAndSettle();
      expect(painted(), moreOrLessEqualsRect(rest));
      await sendBackGesture(t, 'startBackGesture', progress: .6);
      await sendBackGesture(t, 'updateBackGestureProgress', progress: .6);
      final last = painted();
      await sendBackGesture(t, 'commitBackGesture');
      if (menu.evaluate().isNotEmpty) {
        expect(painted().width, lessThanOrEqualTo(last.width + .05));
      }
      await t.pumpAndSettle();
      expect(await result, isNull);
      expect(menu, findsNothing);
    });
  }
}

Matcher moreOrLessEqualsRect(Rect rect) => isA<Rect>()
    .having((r) => r.left, 'left', closeTo(rect.left, .05))
    .having((r) => r.top, 'top', closeTo(rect.top, .05))
    .having((r) => r.right, 'right', closeTo(rect.right, .05))
    .having((r) => r.bottom, 'bottom', closeTo(rect.bottom, .05));
