import 'dart:ui' show PointerDeviceKind;

import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

void main() {
  const title = '新建工作区中长文件名称与测试数据的临时对话';
  const rail = ValueKey('desktop-compact-rail');
  const grip = ValueKey('desktop-sidebar-divider');
  const marker = ValueKey('desktop-active-marker');
  const conversation = ValueKey('sidebar-thread-synthetic');
  const pane = ValueKey('desktop-center-pane');
  Future<void> show(
    WidgetTester t, {
    bool reduced = false,
    bool expanded = true,
    String selected = 'home',
    VoidCallback? onThread,
    double scale = 1,
  }) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(940, 820);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
            size: const Size(940, 820),
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduced),
        child: Scaffold(
            body: MozeDesktopChatSplit(
          expanded: expanded,
          sidebar: MozeDesktopSidebar(
            compact: !expanded,
            navIds: const ['home', 'inbox', 'tasks', 'settings', 'more'],
            labelsById: const {
              'home': '首页',
              'inbox': '收件箱',
              'tasks': '任务',
              'settings': '设置'
            },
            iconsById: const {},
            selectedNavId: selected,
            activeChatBotId: null,
            activeChatThreadId: null,
            activeChatGroupId: null,
            bots: const [
              {'id': 'b', 'name': title, 'working': true}
            ],
            threads: const [
              {
                'threadId': 'synthetic',
                'title': title,
                'unread': true,
                'busy': true
              }
            ],
            running: true,
            engineCount: 1234,
            unreadCount: 123456789,
            busyNewBot: false,
            pairedComputers: const [],
            activeComputerId: null,
            showWorkspaceSwitcher: true,
            logoBuilder: (s) => SizedBox.square(dimension: s),
            botAvatarBuilder: (_, s) => SizedBox.square(dimension: s),
            onSelectNav: (_) {},
            onSelectBot: (_) {},
            onSelectThread: (_) => onThread?.call(),
            onNewBot: () {},
            onNewChat: () {},
            onOpenWorkspaceSwitcher: () {},
            onOpenCommandPalette: () {},
            onToggleSidebar: () {},
            onOpenRoute: (_) {},
            onEditLayout: () {},
          ),
          content: const TextField(),
        )),
      ),
    ));
  }

  testWidgets(
      'CJK 200%, mouse, focus ring, context shortcut and Enter activate only the intended chat',
      (t) async {
    int opens = 0;
    await show(t, scale: 2, onThread: () => opens++);
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    final start = t.getCenter(find.byKey(grip));
    await mouse.addPointer(location: start);
    await mouse.down(start);
    await mouse.moveBy(const Offset(-90, 0));
    await mouse.up();
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.byKey(pane)).dx, 224);
    final row = find.byKey(conversation);
    await t.ensureVisible(row);
    await t.pumpAndSettle();
    await mouse.moveTo(t.getCenter(row));
    await t.pump(const Duration(milliseconds: 250));
    final ink = t.widget<InkWell>(row);
    final scheme = Theme.of(t.element(row)).colorScheme;
    expect(ink.overlayColor!.resolve({WidgetState.hovered}),
        scheme.onSurface.withValues(alpha: .04));
    expect(ink.overlayColor!.resolve({WidgetState.focused}),
        scheme.onSurface.withValues(alpha: .10));
    expect(ink.overlayColor!.resolve({WidgetState.pressed}),
        scheme.onSurface.withValues(alpha: .06));
    expect(opens, 0);
    await t.pump(const Duration(seconds: 1));
    expect(
        find
            .byType(Tooltip)
            .evaluate()
            .any((e) => (e.widget as Tooltip).message == title),
        isTrue);
    expect(find.text(title).evaluate().length, greaterThanOrEqualTo(2));
    await mouse.removePointer();
    final focus = find.descendant(of: row, matching: find.byType(Focus));
    final node = Focus.of(
        t.element(find.descendant(of: row, matching: find.text(title)).first));
    expect(focus, findsWidgets);
    node.requestFocus();
    await t.pumpAndSettle();
    expect(node.hasFocus, isTrue);
    final ring = find.ancestor(of: row, matching: find.byType(FocusRing)).first;
    final shape = t
        .widget<DecoratedBox>(find
            .descendant(of: ring, matching: find.byType(DecoratedBox))
            .first)
        .decoration as ShapeDecoration;
    expect((shape.shape as OutlinedBorder).side, focusRingSide(scheme));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    expect(find.text('Open conversation'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(opens, 0);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(opens, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'navigation marker retargets without snapping, motion off is immediate',
      (t) async {
    await show(t);
    await t.pumpAndSettle();
    Rect indicator() => t.getRect(find.byKey(marker));
    final start = indicator();
    expect(start.size, const Size(3, 16));
    await show(t, selected: 'settings');
    await t.pump(const Duration(milliseconds: 110));
    final mid = indicator();
    expect(mid.height, greaterThan(start.height));
    await show(t, selected: 'inbox');
    expect(indicator(), mid);
    await t.pumpAndSettle();
    expect(indicator().top, closeTo(start.top + 44, .01));
    await show(t, selected: 'tasks', reduced: true);
    expect(indicator().top, closeTo(start.top + 88, .01));
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'expand halfway, reverse, resize with hover and focus; editor survives',
      (t) async {
    await show(t);
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    final handle = find.byKey(grip);
    expect(t.getSize(handle).width, 12);
    await mouse.addPointer(location: const Offset(800, 30));
    await mouse.moveTo(t.getCenter(handle));
    await t.pumpAndSettle();
    Color? handleColor() => (t
            .widget<AnimatedContainer>(find.descendant(
                of: handle, matching: find.byType(AnimatedContainer)))
            .decoration as BoxDecoration)
        .color;
    final scheme = Theme.of(t.element(handle)).colorScheme;
    expect(handleColor(), scheme.primary.withValues(alpha: .52));
    Focus.of(t.element(handle)).requestFocus();
    await t.pumpAndSettle();
    expect(handleColor(), scheme.primary);
    await mouse.removePointer();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    double x() => t.getTopLeft(find.byKey(pane)).dx;
    expect(x(), 284);
    await t.enterText(find.byType(TextField), '草稿保持');
    await t.pump();
    final editor = t.state(find.byType(EditableText));
    final focus = FocusManager.instance.primaryFocus;
    await show(t, expanded: false);
    await t.pump(const Duration(milliseconds: 120));
    final mid = x();
    expect(mid, greaterThan(60));
    expect(mid, lessThan(284));
    await show(t);
    expect(x(), closeTo(mid, .001));
    await t.pumpAndSettle();
    expect(x(), 284);
    await show(t, expanded: false, reduced: true);
    expect(x(), 60);
    expect(find.byKey(rail), findsOneWidget);
    expect(t.state(find.byType(EditableText)), same(editor));
    expect(FocusManager.instance.primaryFocus, same(focus));
    expect(find.text('草稿保持'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
