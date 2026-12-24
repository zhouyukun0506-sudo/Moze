import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show HomeShell;
import 'package:openmausbot_flutter/workspace_settings.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');
const settings = MethodChannel('com.openmausbot.android/workspace-settings');
const local = {'mode': 'local'};
const office = {'mode': 'mac', 'id': 'office', 'label': 'Office'};

void main() {
  void mock(WidgetTester tester, Future<Object?> Function(MethodCall) reply) {
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in [frontend, settings]) {
      messenger.setMockMethodCallHandler(channel, reply);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
  }

  Future<void> home(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'dark',
      language: 'en',
      onLanguageChanged: (_) {},
    )));
    await tester.pump();
    await tester.pump();
  }

  Future<void> switchTo(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find
        .descendant(of: find.byType(ListTile), matching: find.text(label))
        .last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  testWidgets('late original local snapshot cannot replace a newer A→B→A visit',
      (tester) async {
    var active = local;
    final old = Completer<Object?>();
    var first = true;
    Map<String, Object?> snapshot(String name) => {
          'activeWorkspace': active,
          'running': true,
          'threads': [],
          'bots': [
            {'id': 'bot', 'name': name}
          ],
        };
    mock(tester, (call) async {
      switch (call.method) {
        case 'getHomeSnapshot':
          if (first) {
            first = false;
            return old.future;
          }
          return snapshot(active == office ? 'Mac bot' : 'New local bot');
        case 'getActiveWorkspace':
          return active;
        case 'getComputerConnections':
          return [
            {...office, 'online': true}
          ];
        case 'setActiveWorkspace':
          active = (call.arguments as Map)['id'] == null ? local : office;
          return active;
      }
      return null;
    });
    await home(tester);
    await switchTo(tester, 'Office');
    expect(find.text('Mac bot'), findsOneWidget);
    await switchTo(tester, 'This device');
    expect(find.text('New local bot'), findsOneWidget);
    old.complete(snapshot('Stale bot'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Stale bot'), findsNothing);
    expect(find.text('New local bot'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'replacing HomeShell twice does not discard the new first snapshot',
      (tester) async {
    const names = ['First bot', 'Second bot', 'Third bot'];
    for (var i = 0; i < names.length; i++) {
      final snapshot = Completer<Object?>();
      mock(tester, (call) async {
        if (call.method == 'getHomeSnapshot') return snapshot.future;
        if (call.method == 'getActiveWorkspace') return local;
        if (call.method == 'getComputerConnections') return [];
        return null;
      });
      await tester.pumpWidget(MaterialApp(
        home: HomeShell(
          key: ValueKey(i),
          onThemeChanged: (_) {},
          appearanceMode: 'dark',
          language: 'en',
          onLanguageChanged: (_) {},
        ),
      ));
      snapshot.complete({
        'activeWorkspace': local,
        'running': true,
        'threads': [],
        'bots': [
          {'id': 'bot', 'name': names[i]}
        ],
      });
      await tester.pump();
      await tester.pump();
      expect(find.text(names[i]), findsOneWidget, reason: 'mount #${i + 1}');
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Mac workspace never reads or imports the phone backup',
      (tester) async {
    final calls = <String>[];
    mock(tester, (call) async {
      calls.add(call.method);
      if (call.method == 'getActiveWorkspace') return office;
      if (call.method == 'backup') return {'workspace': 'PHONE-DATA'};
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: WorkspaceTransferPage()));
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('backup')));
    expect(find.textContaining('PHONE-DATA'), findsNothing);
    expect(find.textContaining('Office'), findsOneWidget);
    expect(find.text('Import files'), findsNothing);
    expect(calls, isNot(contains('importWorkspaceFiles')));
  });
  testWidgets('query restored per workspace, not carried to another device',
      (tester) async {
    var active = local;
    mock(tester, (call) async {
      switch (call.method) {
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': active,
            'running': true,
            'threads': [],
            'bots': [
              {'id': 'bot', 'name': active == local ? 'Local bot' : 'Mac bot'}
            ]
          };
        case 'getActiveWorkspace':
          return active;
        case 'getComputerConnections':
          return [
            {...office, 'online': true}
          ];
        case 'setActiveWorkspace':
          active = (call.arguments as Map)['id'] == null ? local : office;
          return active;
      }
      return null;
    });
    await home(tester);
    final search = find.byKey(const ValueKey('mobile-chats-search'));
    String input() => tester.widget<TextField>(search).controller!.text;
    await tester.enterText(search, 'Local query');
    await tester.pump();
    await switchTo(tester, 'Office');
    expect(input(), isEmpty);
    await tester.enterText(search, 'Mac query');
    await tester.pump();
    await switchTo(tester, 'This device');
    expect(input(), 'Local query');
    await switchTo(tester, 'Office');
    expect(input(), 'Mac query');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'revocation preserves selected label and requires explicit reselection',
      (tester) async {
    var active = office;
    final selections = <Object?>[];
    mock(tester, (call) async {
      switch (call.method) {
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': active,
            'running': true,
            'threads': [],
            'bots': [
              {'id': 'bot', 'name': active == office ? 'Mac bot' : 'Phone bot'}
            ]
          };
        case 'getComputerConnections':
          return active == office
              ? [
                  {...office, 'online': true}
                ]
              : [];
        case 'setActiveWorkspace':
          selections.add((call.arguments as Map)['id']);
          return local;
      }
      return null;
    });
    await home(tester);
    expect(find.text('Mac bot'), findsOneWidget);
    active = local;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(find.text('Phone bot'), findsNothing);
    expect(find.text('Office unavailable'), findsOneWidget);
    expect(selections, isEmpty);
    await tester.tap(find.byKey(const ValueKey('workspace-reselect')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('This device'));
    await tester.pumpAndSettle();
    expect(selections, [null]);
    expect(find.text('Phone bot'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('accurate import receipt without leaking failure details',
      (tester) async {
    mock(tester, (call) async {
      if (call.method == 'getActiveWorkspace') return local;
      if (call.method == 'backup') return {'workspace': 'Fixture'};
      if (call.method == 'importWorkspaceFiles') {
        return {
          'count': 2,
          'duplicateCount': 3,
          'failedCount': 1,
          'failures': [
            {'name': 'do-not-render', 'reason': 'private-path'}
          ]
        };
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: WorkspaceTransferPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import files'));
    await tester.pumpAndSettle();
    expect(find.text('Saved 2 · Skipped duplicates: 3 · Failed: 1'),
        findsOneWidget);
    expect(find.textContaining('private-path'), findsNothing);
  });

  testWidgets(
      'late successful picker receipt after another engine switches is hidden',
      (tester) async {
    var revision = 0;
    final late = Completer<Object?>();
    mock(tester, (call) async {
      if (call.method == 'getActiveWorkspace') {
        return {...local, 'workspaceEpoch': revision};
      }
      if (call.method == 'backup') return {'workspace': 'Fixture'};
      if (call.method == 'importWorkspaceFiles') return late.future;
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: WorkspaceTransferPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import files'));
    await tester.pump();
    revision = 4;
    late.complete({'count': 9});
    await tester.pumpAndSettle();
    expect(find.text('Workspace unavailable'), findsOneWidget);
    expect(find.textContaining('Saved 9'), findsNothing);
    expect(find.textContaining('Fixture'), findsNothing);
  });
  for (final reply in [
    null,
    {'mode': 'mac', 'id': 'other'}
  ]) {
    testWidgets('unverified switch $reply blocks data until an explicit choice',
        (tester) async {
      final attempts = <Object?>[];
      mock(tester, (call) async {
        switch (call.method) {
          case 'getHomeSnapshot':
            return {
              'activeWorkspace': local,
              'running': true,
              'bots': [
                {'id': 'fixture', 'name': 'Local assistant'}
              ]
            };
          case 'getComputerConnections':
            return [
              {...office, 'online': true}
            ];
          case 'setActiveWorkspace':
            attempts.add((call.arguments as Map)['id']);
            return reply;
        }
        return null;
      });
      await home(tester);
      expect(find.text('Local assistant'), findsOneWidget);
      await switchTo(tester, 'Office');
      expect(attempts, ['office']);
      expect(find.text('Local assistant'), findsNothing);
      expect(find.byKey(const ValueKey('workspace-reselect')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'workspace switcher expands as an anchored island near the pill and Escape restores home',
      (tester) async {
    final switches = <Object?>[];
    mock(tester, (call) async {
      switch (call.method) {
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': local,
            'running': true,
            'threads': [],
            'bots': [
              {'id': 'fixture', 'name': 'Local assistant'}
            ],
          };
        case 'getComputerConnections':
          return [
            {...office, 'online': true}
          ];
        case 'setActiveWorkspace':
          switches.add((call.arguments as Map)['id']);
          return local;
      }
      return null;
    });
    await home(tester);
    final pill = find.byKey(const ValueKey('workspace-switcher'));
    final pillRect = tester.getRect(pill);
    await tester.tap(pill);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    final island = find.byKey(const ValueKey('workspace-switcher-island'));
    expect(island, findsOneWidget);
    expect(find.byKey(const ValueKey('workspace-switch-impact-preview')),
        findsOneWidget);
    final panelRect = tester.getRect(island);
    final screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(panelRect.top, greaterThanOrEqualTo(pillRect.bottom));
    expect(panelRect.top - pillRect.bottom, lessThanOrEqualTo(24));
    expect(panelRect.left, lessThan(pillRect.left + 120));
    expect(panelRect.right, lessThanOrEqualTo(screenWidth - 12));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(island, findsNothing);
    expect(find.text('Local assistant'), findsOneWidget);
    expect(switches, isEmpty);
    // Cancel returns focus to the original shell/control instead of leaving the
    // focus inside the closed dialog.
    expect(FocusManager.instance.primaryFocus, isNot(isNull));
    await tester.pumpWidget(const SizedBox());
  });
}
