// Production HomeShell and chooser, synthetic platform replies only.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage, HomeShell;
import 'package:openmausbot_flutter/widgets/moze_startup.dart' show MozeWelcome;
import 'package:openmausbot_flutter/workspace_scope.dart';

const _homeIntent = <String, Object?>{
  'surface': null,
  'page': null,
  'settingsPage': null,
  'newBot': false,
  'botId': null,
  'groupId': null,
  'threadId': null,
  'skin': null,
};
const _saved = {'version': 1, 'mode': 'computerFirst', 'peerId': 'mac-A'};
const _office = {
  'id': 'mac-A',
  'label': 'Office',
  'state': 'connected',
  'online': true
};
const _other = {
  'id': 'mac-B',
  'label': 'Studio',
  'state': 'connected',
  'online': true
};

class _Bridge {
  Object? preference;
  String? active;
  Map<String, Object?> launch = _homeIntent;
  List<Map<String, Object?>> peers = [_other, _office];
  Future<Object?> Function()? waitForPreference;
  Completer<bool>? saveGate;
  bool rejectProbe = false;
  bool rejectSave = false;
  final trace = <String>[];
  final switches = <Object?>[];
  final writes = <Object?>[];

  Map<String, Object?> get workspace => active == null
      ? {'mode': 'local', 'id': null}
      : {
          'mode': 'mac',
          'id': active,
          'label': active == 'mac-A' ? 'Office' : 'Studio'
        };

  Future<Object?> _handle(MethodCall call) async {
    trace.add(call.method);
    switch (call.method) {
      case 'getLaunchTarget':
        return launch;
      case 'getPrimaryCore':
        return waitForPreference == null
            ? preference
            : await waitForPreference!();
      case 'setPrimaryCore':
        writes.add(call.arguments);
        if (rejectSave || (saveGate != null && !await saveGate!.future)) {
          return false;
        }
        preference = call.arguments;
        return true;
      case 'getComputerConnections':
        if (rejectProbe) throw PlatformException(code: 'computer_list_failed');
        return peers;
      case 'getActiveWorkspace':
        return workspace;
      case 'setActiveWorkspace':
        final requested = (call.arguments as Map)['id'] as String?;
        switches.add(requested);
        active = requested;
        return workspace;
      case 'getHomeSnapshot':
        return {
          'activeWorkspace': workspace,
          'running': true,
          'threads': [],
          'bots': [
            {
              'id': 'bot',
              'name':
                  active == null ? 'Local assistant' : 'Assistant on $active'
            }
          ],
        };
      case 'getChatSnapshot':
        final args = call.arguments as Map;
        return {
          'botId': args['botId'],
          'groupId': '',
          'threadId': args['threadId'] ?? 'thread',
          'threads': [],
          'messages': [],
          'busy': false
        };
      default:
        return null;
    }
  }

  Future<void> pump(WidgetTester tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, _handle);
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  Future<void> chooseWorkspace(WidgetTester tester, String name) async {
    await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
    await tester.pumpAndSettle();
    final choice = find
        .descendant(of: find.byType(ListTile), matching: find.text(name))
        .first;
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    await tester.pumpAndSettle();
  }

  Future<void> stageComputer(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Primary device'));
    await tester.pumpAndSettle();
    final office = find.byKey(const ValueKey('primary-peer-mac-A'));
    await tester.ensureVisible(office);
    await tester.tap(office);
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(switches, isEmpty);
  }

  Future<void> done(WidgetTester tester) async {
    expect(trace, isNot(contains('startDesktopVideo')));
    expect(trace, isNot(contains('setAssistantMac')));
    expect(trace, isNot(contains('publishPhoneWorkspaceShare')));
    expect(trace, isNot(contains('sendChatMessage')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }
}

void main() {
  testWidgets(
      '409 upgrade leaves the existing workspace alone when there is no preference',
      (tester) async {
    final bridge = _Bridge()..active = 'mac-B';
    await bridge.pump(tester);
    expect(find.text('Assistant on mac-B'), findsOneWidget);
    expect(bridge.switches, isEmpty);
    expect(bridge.writes, isEmpty);
    await bridge.done(tester);
  });

  testWidgets(
      'ordinary Android launch restores only the pinned, freshly authenticated Mac',
      (tester) async {
    final bridge = _Bridge()..preference = _saved;
    await bridge.pump(tester);
    expect(bridge.switches, ['mac-A']);
    expect(
        bridge.trace.indexOf('getComputerConnections'),
        allOf(greaterThanOrEqualTo(0),
            lessThan(bridge.trace.indexOf('setActiveWorkspace'))));
    expect(find.text('Assistant on mac-A'), findsOneWidget);
    expect(find.text('Local assistant'), findsNothing);
    expect(bridge.writes, isEmpty);
    await bridge.done(tester);
  });

  testWidgets(
      'a conversation notification routes without preferred-core restore or guide',
      (tester) async {
    final bridge = _Bridge()
      ..preference = _saved
      ..launch = {
        ..._homeIntent,
        'showWelcome': true,
        'eventId': 'evt-notice',
        'botId': 'bot-1',
        'threadId': 't-1',
        'messageId': 'm-1',
      };
    await bridge.pump(tester);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(bridge.switches, isEmpty);
    expect(bridge.writes, isEmpty);
    expect(bridge.trace, isNot(contains('getPrimaryCore')));
    expect(find.byType(MozeWelcome), findsNothing);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 't-1');
    expect(page.initialMessageId, 'm-1');
    await bridge.done(tester);
  });

  testWidgets('offline pinned computer never routes to another online computer',
      (tester) async {
    final bridge = _Bridge()
      ..preference = _saved
      ..peers = [
        _other,
        {..._office, 'online': false, 'state': 'offline'}
      ];
    await bridge.pump(tester);
    expect(bridge.trace, contains('getPrimaryCore'));
    expect(bridge.switches, isEmpty);
    expect(bridge.writes, isEmpty);
    expect(bridge.preference, _saved);
    expect(find.text('Assistant on mac-B'), findsNothing);
    await bridge.done(tester);
  });

  testWidgets(
      'a task launch intent takes precedence over automatic restoration',
      (tester) async {
    final bridge = _Bridge()
      ..preference = _saved
      ..launch = {..._homeIntent, 'surface': 'tasks'};
    await bridge.pump(tester);
    expect(bridge.switches, isEmpty);
    expect(bridge.writes, isEmpty);
    await bridge.done(tester);
  });

  testWidgets(
      'a switch while the startup preference is loading invalidates the result',
      (tester) async {
    final pending = Completer<Object?>();
    final bridge = _Bridge()..waitForPreference = () => pending.future;
    await bridge.pump(tester);
    expect(bridge.trace, contains('getPrimaryCore'));
    WorkspaceScope.endSwitch(WorkspaceScope.beginSwitch());
    pending.complete(_saved);
    await tester.pumpAndSettle();
    expect(bridge.switches, isEmpty);
    expect(bridge.writes, isEmpty);
    await bridge.done(tester);
  });

  testWidgets(
      'choosing the current local workspace cancels an older startup restoration',
      (tester) async {
    final pending = Completer<Object?>();
    final bridge = _Bridge()..waitForPreference = () => pending.future;
    await bridge.pump(tester);
    expect(bridge.trace, contains('getPrimaryCore'));
    await bridge.chooseWorkspace(tester, 'This device');
    expect(bridge.switches, isEmpty);
    pending.complete(_saved);
    await tester.pumpAndSettle();
    expect(bridge.switches, isEmpty);
    expect(bridge.writes, isEmpty);
    expect(find.text('Local assistant'), findsOneWidget);
    await bridge.done(tester);
  });

  testWidgets(
      'a late preference save cannot move a user away from a manually selected Mac',
      (tester) async {
    final gate = Completer<bool>();
    final bridge = _Bridge()..saveGate = gate;
    await bridge.pump(tester);
    await bridge.stageComputer(tester);
    await tester.tap(find.byKey(const ValueKey('primary-apply')));
    await tester.pumpAndSettle();
    expect(bridge.writes, [_saved]);
    expect(bridge.switches, isEmpty);
    await bridge.chooseWorkspace(tester, 'Studio');
    expect(bridge.switches, ['mac-B']);
    gate.complete(true);
    await tester.pumpAndSettle();
    expect(bridge.switches, ['mac-B']);
    expect(find.text('Assistant on mac-B'), findsOneWidget);
    expect(find.text('Assistant on mac-A'), findsNothing);
    await bridge.done(tester);
  });

  testWidgets('primary device action persists then routes to the chosen Mac',
      (tester) async {
    final bridge = _Bridge();
    await bridge.pump(tester);
    await bridge.stageComputer(tester);
    await tester.tap(find.byKey(const ValueKey('primary-apply')));
    await tester.pumpAndSettle();
    expect(bridge.writes, [_saved]);
    expect(bridge.switches, ['mac-A']);
    final saveIndex = bridge.trace.indexOf('setPrimaryCore');
    final switchIndex = bridge.trace.indexOf('setActiveWorkspace');
    expect(saveIndex, greaterThanOrEqualTo(0));
    expect(switchIndex, greaterThan(saveIndex));
    expect(bridge.trace.sublist(saveIndex, switchIndex),
        contains('getComputerConnections'));
    expect(find.text('Assistant on mac-A'), findsOneWidget);
    await bridge.done(tester);
  });

  testWidgets(
      'a failed live check after staging cannot reuse the chooser’s cached online row',
      (tester) async {
    final bridge = _Bridge();
    await bridge.pump(tester);
    await bridge.stageComputer(tester);
    final before = bridge.trace.length;
    bridge.rejectProbe = true;
    await tester.tap(find.byKey(const ValueKey('primary-apply')));
    await tester.pumpAndSettle();
    expect(bridge.trace.skip(before), contains('getComputerConnections'));
    expect(bridge.switches, isEmpty);
    expect(find.text('Local assistant'), findsOneWidget);
    await bridge.done(tester);
  });

  testWidgets('rejected preference write cannot change the active workspace',
      (tester) async {
    final bridge = _Bridge()..rejectSave = true;
    await bridge.pump(tester);
    await bridge.stageComputer(tester);
    await tester.tap(find.byKey(const ValueKey('primary-apply')));
    await tester.pumpAndSettle();
    expect(bridge.writes, [_saved]);
    expect(bridge.switches, isEmpty);
    expect(find.text('Local assistant'), findsOneWidget);
    await bridge.done(tester);
  });
}
