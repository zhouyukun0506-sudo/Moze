import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_anchored_menu.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';

const _button = ValueKey('trigger');
const _body = ValueKey('body');

Widget _frame(
  Widget child, {
  double keyboard = 0,
  bool reduced = false,
  bool rtl = false,
  double scale = 1,
}) =>
    MaterialApp(
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduced,
          textScaler: TextScaler.linear(scale),
          viewInsets: EdgeInsets.only(bottom: keyboard),
          padding: const EdgeInsets.only(top: 20, left: 4, right: 4),
        ),
        child: Directionality(
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          child: navigator!,
        ),
      ),
      home: Scaffold(body: child),
    );

Future<int?> _show(WidgetTester t,
        {Offset? pointer, bool? focus, int count = 3}) =>
    showMozeAnchoredMenu<int>(
      context: t.element(find.byKey(_button)),
      globalPosition: pointer,
      requestFocus: focus,
      items: [
        for (int i = 0; i < count; i++)
          PopupMenuItem<int>(value: i, child: Text('Item $i')),
      ],
    );

void main() {
  for (final percent in [20, 50, 80]) {
    testWidgets('disclosure reverses from visible height at $percent%',
        (t) async {
      Widget page(bool open, {bool reduced = false}) => _frame(
            Align(
              alignment: Alignment.topLeft,
              child: MozeDisclosure(
                key: _body,
                expanded: open,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
            reduced: reduced,
          );
      await t.pumpWidget(page(false));
      await t.pumpWidget(page(true));
      await t.pump(Duration(milliseconds: 180 * percent ~/ 100));
      final h = t.getSize(find.byKey(_body)).height;
      expect(h, inExclusiveRange(0, 100));
      await t.pumpWidget(page(false));
      expect(t.getSize(find.byKey(_body)).height, closeTo(h, .001));
      await t.pump(const Duration(milliseconds: 12));
      final mid = t.getSize(find.byKey(_body)).height;
      expect(mid, inExclusiveRange(0, h));
      await t.pumpWidget(page(true));
      expect(t.getSize(find.byKey(_body)).height, closeTo(mid, .001));
      await t.pumpAndSettle();
      expect(t.getSize(find.byKey(_body)).height, 100);
      await t.pumpWidget(page(false, reduced: true));
      expect(t.getSize(find.byKey(_body)).height, 0);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      'new row arrives once; token changes and reduced motion do not replay',
      (t) async {
    Widget row(String text, {bool reduced = false}) => _frame(
        Align(
            alignment: Alignment.topCenter,
            child: MozeMessageArrival(
              key: const ValueKey('message-1'),
              animate: true,
              child: SizedBox(
                key: _body,
                width: 90,
                height: 45,
                child: Text(text),
              ),
            )),
        reduced: reduced);
    await t.pumpWidget(row('a'));
    final start = t.getTopLeft(find.byKey(_body)).dy;
    await t.pump(const Duration(milliseconds: 45));
    final mid = t.getTopLeft(find.byKey(_body)).dy;
    expect(mid, lessThan(start));
    await t.pumpWidget(row('ab'));
    expect(t.getTopLeft(find.byKey(_body)).dy, closeTo(mid, .001));
    await t.pumpWidget(row('abc', reduced: true));
    final end = t.getTopLeft(find.byKey(_body)).dy;
    expect(end, closeTo(start - kMozeMessageArrivalRise, .001));
    await t.pumpWidget(row('abcd'));
    expect(t.getTopLeft(find.byKey(_body)).dy, end);
  });

  testWidgets('menu follows keyboard and trims long content at 200% RTL',
      (t) async {
    Widget page(double bottom) => _frame(
          const Align(
            alignment: Alignment.bottomRight,
            child: SizedBox(key: _button, width: 48, height: 48),
          ),
          scale: 2,
          rtl: true,
          keyboard: bottom,
        );
    await t.pumpWidget(page(0));
    final result = _show(t, count: 18);
    await t.pumpAndSettle();
    final body = find.ancestor(
        of: find.text('Item 0'), matching: find.byType(SingleChildScrollView));
    expect(body, findsOneWidget);
    expect(t.getRect(body).bottom, lessThanOrEqualTo(548));
    await t.pumpWidget(page(280));
    await t.pumpAndSettle();
    final bounds = t.getRect(body);
    expect(bounds.top, greaterThanOrEqualTo(28));
    expect(bounds.right, lessThanOrEqualTo(788));
    expect(bounds.bottom, lessThanOrEqualTo(312));
    await t.drag(body, const Offset(0, -900));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Item 17'));
    await t.pumpAndSettle();
    await t.tap(find.text('Item 17'));
    await t.pumpAndSettle();
    expect(await result, 17);
    expect(t.takeException(), isNull);
  });

  testWidgets('pointer placement, one menu per navigator, Escape and reentry',
      (t) async {
    await t.pumpWidget(_frame(
        const Center(child: SizedBox(key: _button, width: 40, height: 40))));
    final handle = t.ensureSemantics();
    final first = _show(t, pointer: const Offset(110, 100));
    final duplicate = _show(t, pointer: const Offset(110, 100));
    expect(await duplicate, isNull);
    await t.pumpAndSettle();
    expect(find.text('Item 0'), findsOneWidget);
    final menu = find.ancestor(
      of: find.text('Item 0'),
      matching: find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.role == SemanticsRole.menu,
      ),
    );
    expect(menu, findsOneWidget);
    expect(t.getSemantics(menu).getSemanticsData().role, SemanticsRole.menu);
    handle.dispose();
    final rect = t.getRect(find.byType(SingleChildScrollView));
    expect(rect.left, closeTo(110, .01));
    expect(rect.top, closeTo(106, .01));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(await first, isNull);
    final reopened = _show(t);
    await t.pumpAndSettle();
    await t.tap(find.text('Item 2'));
    await t.pumpAndSettle();
    expect(await reopened, 2);
    expect(find.byKey(_button), findsOneWidget);
  });

  testWidgets('menu dismissal interrupts opening and cannot hit list below',
      (t) async {
    var underlying = 0;
    await t.pumpWidget(_frame(GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => underlying++,
        child: const Center(
            child: SizedBox(key: _button, width: 44, height: 44)))));
    final result = _show(t);
    await t.pump();
    await t.pump(const Duration(milliseconds: 72));
    final y = t.getTopLeft(find.text('Item 0')).dy;
    await t.tapAt(const Offset(35, 70));
    await t.pump();
    expect(t.getTopLeft(find.text('Item 0')).dy, closeTo(y, .03));
    await t.pumpAndSettle();
    expect(await result, isNull);
    expect(find.text('Item 0'), findsNothing);
    expect(underlying, 0);
  });

  testWidgets(
      'requestFocus false leaves continuing IME editing and selection intact',
      (t) async {
    final focus = FocusNode();
    final controller = TextEditingController();
    addTearDown(focus.dispose);
    addTearDown(controller.dispose);
    await t.pumpWidget(_frame(
        Column(children: [
          TextField(focusNode: focus, controller: controller),
          const SizedBox(key: _button, width: 44, height: 44),
        ]),
        keyboard: 250,
        reduced: true));
    await t.showKeyboard(find.byType(TextField));
    const value = TextEditingValue(
        text: 'abc',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3));
    t.testTextInput.updateEditingValue(value);
    await t.pump();
    final result = _show(t, focus: false);
    await t.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(controller.value, value);
    await t.tap(find.text('Item 1'));
    await t.pumpAndSettle();
    expect(await result, 1);
    expect(focus.hasFocus, isTrue);
    expect(controller.value, value);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reopen in the closing interval inherits the trigger pose',
      (t) async {
    await t.pumpWidget(_frame(
        const Center(child: SizedBox(key: _button, width: 40, height: 40))));
    final first = _show(t);
    await t.pumpAndSettle();
    await t.tapAt(const Offset(28, 48));
    await t.pump();
    await t.pump(const Duration(milliseconds: 65));
    final rect = t.getRect(find.text('Item 0'));
    expect(await first, isNull);
    final second = _show(t);
    await t.pump();
    final now = t.getRect(find.text('Item 0').last);
    expect(now.top, closeTo(rect.top, .05));
    await t.pumpAndSettle();
    expect(find.text('Item 0'), findsOneWidget);
    await t.tap(find.text('Item 2'));
    await t.pumpAndSettle();
    expect(await second, 2);
    expect(t.takeException(), isNull);
  });
}
