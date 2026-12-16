import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';

Widget _page(Widget child,
        {bool desktop = false,
        double width = 320,
        double scale = 1,
        bool reduced = false,
        Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: ThemeData(
          brightness: brightness,
          platform: desktop ? TargetPlatform.macOS : TargetPlatform.android),
      home: Scaffold(
          body: MediaQuery(
        data: MediaQueryData(
            textScaler: TextScaler.linear(scale), disableAnimations: reduced),
        child:
            SizedBox(width: width, child: SingleChildScrollView(child: child)),
      )),
    );

void main() {
  testWidgets(
      'IME composition survives rebuild and Escape, committed query clears once',
      (t) async {
    final controller = TextEditingController();
    final node = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(node.dispose);
    final changes = <String>[];
    Widget field(double width) => _page(
        MozeSearchField(
            controller: controller,
            hint: 'Search providers and accounts',
            focusNode: node,
            onChanged: changes.add),
        width: width,
        desktop: true,
        scale: 2);
    await t.pumpWidget(field(320));
    await t.tap(find.byType(TextField));
    await t.pump();
    const composing = TextEditingValue(
        text: 'zhong',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5));
    t.testTextInput.updateEditingValue(composing);
    await t.pumpWidget(field(228));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(controller.value, composing);
    expect(node.hasFocus, isTrue);
    t.testTextInput.updateEditingValue(const TextEditingValue(
        text: '中', selection: TextSelection.collapsed(offset: 1)));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(changes, ['zhong', '中', '']);
    expect(controller.text, isEmpty);
    await t.enterText(find.byType(TextField), 'second');
    await t.pump();
    await t.tap(find.byType(IconButton));
    await t.pump();
    expect(changes, ['zhong', '中', '', 'second', '']);
    expect(node.hasFocus, isTrue);
    expect(t.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
        'narrow ${brightness.name} at 200% keeps a switch and long names usable',
        (t) async {
      var n = 0;
      final control = Switch(value: false, onChanged: (_) => n++);
      Widget row(bool enabled) => _page(
          MozeSettingRow(
            title: '服务商 · WorkspaceModel-1234567890',
            subtitle: 'Mobile connection',
            icon: Icons.devices,
            onTap: () => n += 10,
            enabled: enabled,
            trailing: control,
          ),
          width: 260,
          scale: 2,
          brightness: brightness);
      await t.pumpWidget(row(true));
      await t.pumpAndSettle();
      expect(
          t.getTopLeft(find.byType(Switch)).dy,
          greaterThanOrEqualTo(
              t.getBottomLeft(find.text('Mobile connection')).dy));
      await t.ensureVisible(find.byType(Switch));
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      expect(n, 1);
      await t.pumpWidget(row(false));
      await t.tap(find.byType(Switch), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(n, 1);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('keyboard and touch activation do not double-submit', (t) async {
    var n = 0;
    final node = FocusNode();
    addTearDown(node.dispose);
    Widget row(bool desktop) => _page(
        MozeSettingRow(title: 'Models', focusNode: node, onTap: () => n++),
        desktop: desktop);
    await t.pumpWidget(row(true));
    node.requestFocus();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(n, 1);
    await t.pumpWidget(row(false));
    // MaterialApp interpolates its theme, including the platform, on change.
    await t.pumpAndSettle();
    expect(Theme.of(t.element(find.byType(MozeSettingRow))).platform,
        TargetPlatform.android);
    final area = t.getRect(find.byType(MozeSettingRow));
    expect(area.height, greaterThanOrEqualTo(48));
    await t.tapAt(Offset(area.left + 1, area.center.dy));
    await t.pumpAndSettle();
    expect(n, 2);
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'disclosure arrow stays synchronized on interrupt and reduce motion',
      (t) async {
    Widget frame(bool open, {bool reduced = false}) => _page(
        MozeDisclosureRow(
            title: 'Advanced',
            expanded: open,
            onChanged: (_) {},
            child: const SizedBox(height: 100)),
        reduced: reduced);
    double arrow() => t
        .widget<RotationTransition>(find.descendant(
            of: find.byType(MozeDisclosureRow),
            matching: find.byType(RotationTransition)))
        .turns
        .value;
    double height() => t.getSize(find.byType(MozeDisclosureRow)).height;
    await t.pumpWidget(frame(false));
    final closed = height();
    await t.pumpWidget(frame(true));
    await t.pump(const Duration(milliseconds: 60));
    final part = height() - closed;
    expect(part, inExclusiveRange(0, 100));
    expect(arrow(), closeTo(-.25 + .25 * part / 100, .0001));
    await t.pumpWidget(frame(false));
    expect(height() - closed, closeTo(part, .001));
    await t.pump(const Duration(milliseconds: 15));
    expect(height() - closed, lessThan(part));
    expect(arrow(), closeTo(-.25 + .25 * (height() - closed) / 100, .0001));
    await t.pumpWidget(frame(true, reduced: true));
    expect(height() - closed, closeTo(100, .001));
    expect(arrow(), 0);
    await t.pumpWidget(frame(false, reduced: true));
    expect(height(), closed);
    expect(arrow(), -.25);
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'legacy disclosure remains headerless and does not mount hidden content',
      (t) async {
    Widget frame(bool open) => _page(
        MozeDisclosure(expanded: open, child: const Text('Existing body')));
    await t.pumpWidget(frame(false));
    expect(find.text('Existing body'), findsNothing);
    await t.pumpWidget(frame(true));
    await t.pumpAndSettle();
    expect(find.text('Existing body'), findsOneWidget);
    expect(find.byType(MozeSettingRow), findsNothing);
    await t.pumpWidget(frame(false));
    await t.pumpAndSettle();
    expect(find.text('Existing body'), findsNothing);
  });
}
