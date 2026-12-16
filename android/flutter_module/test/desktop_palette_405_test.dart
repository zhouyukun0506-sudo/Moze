import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

const _input = ValueKey('command-palette-input');

Future<List<int>> _open(WidgetTester t, {double scale = 1}) async {
  final ran = <int>[];
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(560, 420);
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    t.view.resetDevicePixelRatio();
    t.view.resetPhysicalSize();
  });
  await t.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data:
          MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Builder(builder: (context) {
      return Scaffold(
          body: TextButton(
        child: const Text('Open'),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (_) => MozeCommandPaletteDialog(
            entries: List.generate(
                40,
                (i) => MozeCommandEntry(
                      title: 'Action $i',
                      subtitle: '操作 $i',
                      icon: Icons.search,
                      onSelect: () => ran.add(i),
                    )),
          ),
        ),
      ));
    }),
  ));
  await t.tap(find.text('Open'));
  await t.pumpAndSettle();
  return ran;
}

Future<void> _meta(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
  await t.sendKeyEvent(key, platform: 'macos');
  await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
  await t.pumpAndSettle();
}

void main() {
  testWidgets('IME candidate navigation and Escape stay in the search field',
      (t) async {
    final ran = await _open(t);
    const edit = TextEditingValue(
      text: '操',
      selection: TextSelection.collapsed(offset: 1),
      composing: TextRange(start: 0, end: 1),
    );
    await t.showKeyboard(find.byKey(_input));
    t.testTextInput.updateEditingValue(edit);
    await t.pump();
    for (final key in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.escape,
    ]) {
      await t.sendKeyEvent(key, platform: 'macos');
      await t.pumpAndSettle();
      expect(find.byKey(_input), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(_input)).controller!.value, edit);
      expect(ran, isEmpty);
    }
    t.testTextInput
        .updateEditingValue(edit.copyWith(composing: TextRange.empty));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(ran, isEmpty);
  });

  testWidgets(
      'Cmd+F and Cmd+K refocus/select the query without stacking dialogs',
      (t) async {
    final ran = await _open(t);
    for (final key in [LogicalKeyboardKey.keyF, LogicalKeyboardKey.keyK]) {
      await t.enterText(find.byKey(_input), 'Action 2');
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(
          t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
          isFalse);
      await _meta(t, key);
      final field = t.widget<EditableText>(find.byType(EditableText));
      expect(field.focusNode.hasFocus, isTrue);
      expect(field.controller.selection,
          const TextSelection(baseOffset: 0, extentOffset: 8));
      expect(find.byType(MozeCommandPaletteDialog), findsOneWidget);
    }
    await t.enterText(find.byKey(_input), '操作 13');
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(ran, [13]);
  });

  testWidgets(
      'PageDown, PageUp and filter replacement keep the active row visible',
      (t) async {
    final ran = await _open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await t.pumpAndSettle();
    final current = t
        .widgetList<ListTile>(find.byType(ListTile))
        .singleWhere((w) => w.selected);
    expect(current.key, isNot(const ValueKey('command-result-0')));
    expect(find.byKey(current.key!).hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await t.pumpAndSettle();
    expect(find.text('Action 0').hitTestable(), findsOneWidget);
    for (var i = 0; i < 18; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    }
    await t.pumpAndSettle();
    expect(find.text('Action 39').hitTestable(), findsOneWidget);
    await t.enterText(find.byKey(_input), 'Action 7');
    await t.pumpAndSettle();
    expect(
        find
            .descendant(
                of: find.byType(ListTile), matching: find.text('Action 7'))
            .hitTestable(),
        findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(ran, [7]);
  });

  testWidgets(
      '200% compact window: stale submit after barrier dismissal cannot run',
      (t) async {
    final ran = await _open(t, scale: 2);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(find.text('Action 39').hitTestable(), findsOneWidget);
    final submit = t.widget<TextField>(find.byKey(_input)).onSubmitted!;
    await t.tapAt(const Offset(4, 4));
    await t.pump();
    submit('late');
    await t.pumpAndSettle();
    expect(ran, isEmpty);
    expect(find.text('Open'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('resize retains the selected command and tabbed Escape cancels',
      (t) async {
    final ran = await _open(t, scale: 2);
    t.view.physicalSize = const Size(1100, 800);
    await t.pumpAndSettle();
    for (var i = 0; i < 10; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
    expect(find.text('Action 10').hitTestable(), findsOneWidget);
    t.view.physicalSize = const Size(480, 320);
    await t.pumpAndSettle();
    expect(find.text('Action 10').hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(ran, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'delayed row activation cannot execute a different filtered command',
      (t) async {
    final ran = await _open(t);
    final first = find.byKey(const ValueKey('command-result-0'));
    final stale = t.widget<ListTile>(first).onTap!;
    await t.enterText(find.byKey(_input), '操作 25');
    await t.pumpAndSettle();
    stale();
    await t.pump();
    expect(ran, isEmpty);
    final current = t.widget<ListTile>(first).onTap!;
    current();
    current();
    await t.pumpAndSettle();
    expect(ran, [25]);
  });

  testWidgets('a held pointer cannot activate a replacement result', (t) async {
    final ran = await _open(t);
    final first = find.byKey(const ValueKey('command-result-0'));
    final held =
        await t.startGesture(t.getCenter(first), kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(find.byKey(_input), 'Action 1');
    await t.pump();
    await held.up();
    await t.pumpAndSettle();
    expect(ran, isEmpty);
    await t.tap(first);
    await t.pumpAndSettle();
    expect(ran, [1]);
  });
}
