import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show HomeShell;
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

const _input = ValueKey('command-palette-input');

Future<void> _pumpHome(WidgetTester tester) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1180, 780);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
    if (call.method == 'getHomeSnapshot') {
      return {
        'running': true,
        'activeWorkspace': {'mode': 'local'},
        'bots': [
          {'id': 'a', 'name': 'Iris', 'threadId': 'one'}
        ],
        'threads': [],
      };
    }
    if (call.method == 'getComputerConnections') return [];
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.pumpWidget(MaterialApp(
      home: HomeShell(
    onThemeChanged: (_) {},
    appearanceMode: 'light',
    language: 'en',
    onLanguageChanged: (_) {},
  )));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Mac: opening and barrier dismissal do not rebuild HomeShell',
      (tester) async {
    await _pumpHome(tester);
    final saved = debugOnRebuildDirtyWidget;
    var homeBuilds = 0;
    debugOnRebuildDirtyWidget = (element, built) {
      saved?.call(element, built);
      if (element.widget is HomeShell) homeBuilds++;
    };
    try {
      final open = find.byKey(const ValueKey('desktop-command-palette-btn'));
      final expected =
          tester.widget<MozeDesktopSidebar>(find.byType(MozeDesktopSidebar));
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byKey(_input), findsOneWidget);
      final onOpen = homeBuilds;
      await tester.tapAt(const Offset(30, 180));
      await tester.pumpAndSettle();
      expect(find.byKey(_input), findsNothing);
      expect([onOpen, homeBuilds - onOpen], [0, 0]);
      expect(tester.widget<MozeDesktopSidebar>(find.byType(MozeDesktopSidebar)),
          same(expected));
    } finally {
      debugOnRebuildDirtyWidget = saved;
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets(
      'Mac: stale sidebar activation is ignored while a different route is on top',
      (tester) async {
    await _pumpHome(tester);
    final open = tester
        .widget<MozeDesktopSidebar>(find.byType(MozeDesktopSidebar))
        .onOpenCommandPalette;
    final home = tester.element(find.byType(HomeShell));
    final top = showDialog<void>(
        context: home, builder: (_) => const Dialog(child: Text('Busy')));
    await tester.pumpAndSettle();
    open();
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    Navigator.of(home).pop();
    await tester.pumpAndSettle();
    await top;
    open();
    open();
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a local-only palette retains keyboard selection when the Mac loses focus',
      (tester) async {
    await _pumpHome(tester);
    await tester.tap(find.byKey(const ValueKey('desktop-command-palette-btn')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final selected = find.byKey(const ValueKey('command-result-1'));
    expect(tester.widget<ListTile>(selected).selected, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(selected).selected, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'revoked phone result cannot reroute Enter to a local command before repaint',
      (tester) async {
    final verify = Completer<bool>();
    final ran = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => MozeCommandPaletteDialog(
                              verifyTemporaryEntries: () => verify.future,
                              entries: [
                                MozeCommandEntry(
                                    title: 'Phone',
                                    subtitle: 'One',
                                    icon: Icons.phone_android,
                                    expiresAt: DateTime.now()
                                        .add(const Duration(minutes: 5)),
                                    onSelect: () => ran.add('phone')),
                                MozeCommandEntry(
                                    title: 'Local',
                                    subtitle: 'Two',
                                    icon: Icons.folder,
                                    onSelect: () => ran.add('local')),
                              ],
                            )),
                    child: const Text('Open'),
                  ),
                ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Phone'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    final stale = tester.widget<TextField>(find.byKey(_input)).onSubmitted!;
    verify.complete(false);
    await tester.idle();
    stale('');
    await tester.pumpAndSettle();
    expect(ran, isEmpty);
    expect(find.text('Phone'), findsNothing);
    expect(find.text('Local'), findsOneWidget);
    stale('');
    await tester.pump();
    expect(ran, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(ran, ['local']);
  });

  testWidgets(
      'phone file and task labels expire independently, leaving local commands usable',
      (tester) async {
    final now = DateTime.now();
    final ran = <String>[];
    final items = [
      for (final entry in [('File', 30), ('Task', 60), ('Local', 0)])
        MozeCommandEntry(
          title: entry.$1,
          subtitle: 'Action',
          icon: Icons.folder,
          expiresAt:
              entry.$2 == 0 ? null : now.add(Duration(seconds: entry.$2)),
          onSelect: () => ran.add(entry.$1),
        ),
    ];
    await tester.pumpWidget(MaterialApp(
        home: Builder(
      builder: (context) => Scaffold(
          body: TextButton(
        onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => MozeCommandPaletteDialog(entries: items)),
        child: const Text('Open'),
      )),
    )));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('File'), findsOneWidget);
    expect(find.text('Task'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('File'), findsNothing);
    expect(find.text('Task'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('Task'), findsNothing);
    expect(find.text('Local'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(ran, ['Local']);
  });
}
