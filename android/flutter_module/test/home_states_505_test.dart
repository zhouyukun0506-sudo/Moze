import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart'
    show DeviceSettingsPage, HomeShell;

class _HomeHost {
  String? activeId;
  final List<Map<String, Object?>> peers = [
    {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
  ];
  Future<Object?> Function(MethodCall call)? override;
  Object? localSnapshot = {
    'running': true,
    'threads': [],
    'bots': [
      {'id': 'local-bot', 'name': 'Local assistant'}
    ],
  };
  Object? macSnapshot = {
    'running': true,
    'threads': [],
    'bots': [
      {'id': 'mac-bot', 'name': 'Mac assistant', 'threadId': 'mac-thread'}
    ],
  };
  final List<String> calls = [];
  final List<String> snapshotCalls = [];
  final List<Object?> switches = [];

  Map<String, Object?> get workspace => activeId == null
      ? {'mode': 'local', 'id': null}
      : {'mode': 'mac', 'id': activeId, 'label': activeId == 'mac-A' ? 'Office' : 'Studio'};

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    if (override != null) {
      final reply = await override!(call);
      if (reply != #pass) return reply;
    }
    switch (call.method) {
      case 'getLaunchTarget':
        return {'showWelcome': false};
      case 'getHomeSnapshot':
        snapshotCalls.add('${activeId ?? 'local'}');
        final snap = activeId == null ? localSnapshot : macSnapshot;
        if (snap is Future) return snap;
        if (snap is Map) {
          return {'activeWorkspace': workspace, ...snap};
        }
        return snap;
      case 'getActiveWorkspace':
        return workspace;
      case 'getComputerConnections':
        return peers;
      case 'getPrimaryCore':
        return null;
      case 'setActiveWorkspace':
        final requested = (call.arguments as Map)['id'] as String?;
        switches.add(requested);
        activeId = requested;
        return workspace;
      default:
        return null;
    }
  }
}

Future<void> _pumpHome(WidgetTester tester, _HomeHost host) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
  });
  await tester.binding.setSurfaceSize(const Size(390, 840));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'dark',
      language: 'en',
      onLanguageChanged: (_) {},
    ),
  ));
  await _flush(tester);
}

Future<void> _flush(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _chooseWorkspace(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  final choice = find
      .descendant(of: find.byType(ListTile), matching: find.text(label))
      .last;
  await tester.ensureVisible(choice);
  await tester.tap(choice);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('hung remote load times out with way out, late success updates same workspace',
      (tester) async {
    final host = _HomeHost();
    final hang = Completer<Object?>();
    host.override = (call) async {
      if (call.method == 'getHomeSnapshot' && host.activeId == 'mac-A') {
        return hang.future;
      }
      return #pass;
    };
    await _pumpHome(tester, host);
    expect(find.text('Local assistant'), findsOneWidget);
    await _chooseWorkspace(tester, 'Office');
    expect(host.activeId, 'mac-A');
    // Still loading: no timeout UI before 12 seconds.
    expect(find.byKey(const ValueKey('home-timeout')), findsNothing);
    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('home-timeout')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-check-connection')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-switch-local')), findsOneWidget);
    expect(find.text('Create bot'), findsNothing);
    // The slow request finally succeeds while mac-A is still the active view.
    hang.complete({
      'activeWorkspace': host.workspace,
      'running': true,
      'threads': [],
      'bots': [
        {'id': 'mac-bot', 'name': 'Mac assistant'}
      ],
    });
    await _flush(tester, frames: 10);
    expect(find.text('Mac assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-timeout')), findsNothing);
    expect(find.text('Local assistant'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('timeout late success for a workspace no longer viewed is ignored',
      (tester) async {
    final host = _HomeHost();
    final hang = Completer<Object?>();
    host.override = (call) async {
      if (call.method == 'getHomeSnapshot' && host.activeId == 'mac-A') {
        return hang.future;
      }
      return #pass;
    };
    await _pumpHome(tester, host);
    await _chooseWorkspace(tester, 'Office');
    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('home-timeout')), findsOneWidget);
    // Person leaves the slow workspace and returns to this device.
    await _chooseWorkspace(tester, 'This device');
    expect(find.text('Local assistant'), findsOneWidget);
    hang.complete({
      'activeWorkspace': {'mode': 'mac', 'id': 'mac-A', 'label': 'Office'},
      'running': true,
      'threads': [],
      'bots': [
        {'id': 'stale-bot', 'name': 'Stale Mac assistant'}
      ],
    });
    await _flush(tester, frames: 10);
    expect(find.text('Stale Mac assistant'), findsNothing);
    expect(find.text('Local assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-timeout')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('offline service never offers to create an assistant',
      (tester) async {
    final host = _HomeHost()
      ..localSnapshot = {
        'running': false,
        'loading': false,
        'threads': [],
        'bots': [],
      };
    await _pumpHome(tester, host);
    // Let the bounded cold retries finish.
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(host.snapshotCalls.length, greaterThan(1));
    expect(find.byKey(const ValueKey('home-service-issue')), findsOneWidget);
    expect(find.text('Create bot'), findsNothing);
    expect(find.text('Start with a bot'), findsNothing);
    expect(find.text('Create assistant'), findsNothing);
    final newButton =
        tester.widget<TextButton>(find.widgetWithText(TextButton, 'New'));
    expect(newButton.onPressed, isNull);
    // Retry after the service is back: an explicitly confirmed empty
    // workspace (running, no error) now offers creating the first assistant.
    host.localSnapshot = {
      'running': true,
      'loading': false,
      'threads': [],
      'bots': [],
    };
    await tester.ensureVisible(find.byKey(const ValueKey('home-retry')));
    await tester.tap(find.byKey(const ValueKey('home-retry')));
    await _flush(tester, frames: 8);
    expect(find.byKey(const ValueKey('home-service-issue')), findsNothing);
    expect(find.text('Start with a bot'), findsOneWidget);
    expect(find.text('Create bot'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('confirmed empty workspace vs service error snapshot are distinct',
      (tester) async {
    final host = _HomeHost()
      ..localSnapshot = {
        'running': false,
        'loading': false,
        'error': 'boom',
        'threads': [],
        'bots': [],
      };
    await _pumpHome(tester, host);
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.byKey(const ValueKey('home-service-issue')), findsOneWidget);
    expect(find.text('Create bot'), findsNothing);
    expect(find.byKey(const ValueKey('home-error-details')), findsOneWidget);
    host.localSnapshot = {
      'running': true,
      'loading': false,
      'threads': [],
      'bots': [
        {'id': 'back-bot', 'name': 'Recovered assistant'}
      ],
    };
    await tester.ensureVisible(find.byKey(const ValueKey('home-retry')));
    await tester.tap(find.byKey(const ValueKey('home-retry')));
    await _flush(tester, frames: 8);
    expect(find.text('Recovered assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-service-issue')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('remote offline keeps target out of create flow; check connection and switch local work',
      (tester) async {
    final host = _HomeHost()
      ..macSnapshot = {
        'running': false,
        'loading': false,
        'threads': [],
        'bots': [],
      };
    await _pumpHome(tester, host);
    await _chooseWorkspace(tester, 'Office');
    await _flush(tester);
    expect(find.byKey(const ValueKey('home-remote-offline')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-switch-local')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-check-connection')), findsOneWidget);
    expect(find.text('Create bot'), findsNothing);
    expect(find.text('Start with a bot'), findsNothing);
    // Check connection opens the real devices page.
    await tester.ensureVisible(find.byKey(const ValueKey('home-check-connection')));
    await tester.tap(find.byKey(const ValueKey('home-check-connection')));
    await _flush(tester, frames: 8);
    expect(find.byType(DeviceSettingsPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(DeviceSettingsPage))).pop();
    await _flush(tester, frames: 8);
    // Explicit switch back to this device restores the local workspace.
    expect(host.activeId, 'mac-A');
    await tester.ensureVisible(find.byKey(const ValueKey('home-switch-local')));
    await tester.tap(find.byKey(const ValueKey('home-switch-local')));
    await _flush(tester, frames: 10);
    expect(host.activeId, isNull);
    expect(find.text('Local assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-remote-offline')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('three consecutive home retries keep only the latest result',
      (tester) async {
    final host = _HomeHost();
    final attempts = <Completer<Object?>>[];
    host.override = (call) async {
      if (call.method == 'getHomeSnapshot') {
        final completer = Completer<Object?>();
        attempts.add(completer);
        return completer.future;
      }
      return #pass;
    };
    await _pumpHome(tester, host);
    expect(attempts.length, 1);
    Future<void> waitForTimeout() async {
      await tester.pump(const Duration(seconds: 12));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('home-timeout')), findsOneWidget);
    }

    await waitForTimeout();
    for (var retry = 1; retry <= 3; retry++) {
      await tester.ensureVisible(find.byKey(const ValueKey('home-retry')));
      await tester.tap(find.byKey(const ValueKey('home-retry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(attempts.length, retry + 1);
      await waitForTimeout();
    }
    expect(attempts.length, 4);
    // Late answers from the first three attempts must not close the overlay
    // or populate the workspace.
    for (var i = 0; i < 3; i++) {
      attempts[i].complete({
        'running': true,
        'threads': [],
        'bots': [
          {'id': 'stale-$i', 'name': 'Stale $i'}
        ],
      });
      await _flush(tester, frames: 4);
      expect(find.byKey(const ValueKey('home-timeout')), findsOneWidget);
      expect(find.text('Stale $i'), findsNothing);
    }
    // The latest attempt still owns the screen and resolves it once.
    attempts[3].complete({
      'running': true,
      'threads': [],
      'bots': [
        {'id': 'fresh', 'name': 'Fresh assistant'}
      ],
    });
    await _flush(tester, frames: 8);
    expect(find.text('Fresh assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-timeout')), findsNothing);
    expect(find.textContaining('Stale'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('disposing HomeShell during a pending load keeps no timers or updates',
      (tester) async {
    final host = _HomeHost();
    final pending = Completer<Object?>();
    host.override = (call) async {
      if (call.method == 'getHomeSnapshot') return pending.future;
      return #pass;
    };
    await _pumpHome(tester, host);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox());
    pending.complete({
      'running': true,
      'threads': [],
      'bots': [
        {'id': 'late', 'name': 'Late assistant'}
      ],
    });
    await tester.pump(const Duration(seconds: 15));
    expect(tester.takeException(), isNull);
  });
}
