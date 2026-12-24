import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage, HomeShell;
import 'package:openmausbot_flutter/workspace_resume.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

class _Host {
  Map<String, Object?> launch = const {'showWelcome': false};
  String? activeId;
  bool failSwitch = false;
  List<Map<String, Object?>> peers = [
    {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true},
    {'id': 'mac-B', 'label': 'Studio', 'state': 'connected', 'online': true},
  ];
  Object? preference;
  Completer<Object?>? pauseGetLaunch;
  Completer<Object?>? pauseGetActive;
  Future<Object?> Function(String? requested)? onSwitch;
  Future<Object?> Function(String? active)? onHome;
  final List<String> calls = [];
  final List<Object?> switches = [];
  final List<String> consumed = [];
  final Map<String, int> chatReads = {};
  String? pendingEventId;

  Map<String, Object?> get workspace => activeId == null
      ? {'mode': 'local', 'id': null}
      : {
          'mode': 'mac',
          'id': activeId,
          'label': activeId == 'mac-A' ? 'Office' : 'Studio'
        };

  Map<String, Object?> _home() => {
        'activeWorkspace': workspace,
        'running': true,
        'threads': [],
        'bots': activeId == null
            ? [
                {'id': 'local-bot', 'name': 'Local assistant'}
              ]
            : [
                {
                  'id': '$activeId-bot',
                  'name': 'Assistant on $activeId',
                  'threadId': '$activeId-thread'
                }
              ],
      };

  Map<String, Object?> _stripped() => {'showWelcome': false};

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    switch (call.method) {
      case 'getLaunchTarget':
        if (pauseGetLaunch != null) {
          final gated = await pauseGetLaunch!.future;
          return gated;
        }
        final map = Map<String, Object?>.from(launch);
        final id = map['eventId'];
        if (id is String && id.isNotEmpty) {
          if (pendingEventId == null) pendingEventId = id;
          if (pendingEventId != id) return _stripped();
          return map;
        }
        return map;
      case 'consumeLaunchTarget':
        final id = '${(call.arguments as Map)['eventId'] ?? ''}';
        consumed.add(id);
        if (id.isNotEmpty && id == pendingEventId) {
          pendingEventId = null;
          launch = _stripped();
          return true;
        }
        return false;
      case 'completeWelcome':
        return true;
      case 'getActiveWorkspace':
        if (pauseGetActive != null) return pauseGetActive!.future;
        return workspace;
      case 'getComputerConnections':
        return peers;
      case 'getPrimaryCore':
        return preference;
      case 'getHomeSnapshot':
        if (onHome != null) {
          final gated = await onHome!(activeId);
          if (gated == false) return null;
          return gated;
        }
        return _home();
      case 'setActiveWorkspace':
        final requested = (call.arguments as Map)['id'] as String?;
        switches.add(requested);
        if (onSwitch != null) {
          final reply = await onSwitch!(requested);
          if (reply is Map) return reply;
          if (reply == false) return null;
        }
        // A remote Mac can be unreachable while returning to the local
        // workspace still succeeds.
        if (failSwitch && requested != null) return null;
        activeId = requested;
        return workspace;
      case 'getChatSnapshot':
        final args = call.arguments as Map;
        final bot = '${args['botId'] ?? ''}';
        chatReads[bot] = (chatReads[bot] ?? 0) + 1;
        final thread = args['threadId'];
        return {
          'botId': bot,
          'groupId': '${args['groupId'] ?? ''}',
          'threadId':
              thread is String && thread.isNotEmpty ? thread : '$bot-thread',
          'threads': [],
          'messages': [
            {'id': 'm-A', 'role': 'user', 'text': 'hello'}
          ],
          'busy': false,
        };
      case 'getWidgetState':
      case 'getChatDraft':
      case 'getChatAttachmentsDraft':
        return null;
      default:
        return null;
    }
  }
}

Future<void> _pumpHome(WidgetTester tester, _Host host) async {
  MozeWorkspaceResumeStore.resetForTesting();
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

Future<void> _flush(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _pushEvent(_Host host, Map<String, Object?> target) {
  final id = target['eventId'] as String;
  host.launch = Map<String, Object?>.from(target);
  host.pendingEventId = id;
  handleMozeLaunchMethodCall(MethodCall('launchTargetChanged', target));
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
  testWidgets(
      'cold-start notification lands on its conversation and is acknowledged',
      (tester) async {
    final host = _Host()
      ..launch = {
        'eventId': 'evt-cold',
        'botId': 'bot-1',
        'threadId': 't-1',
        'messageId': 'm-A',
        'showWelcome': false,
      };
    await _pumpHome(tester, host);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 't-1');
    expect(page.initialMessageId, 'm-A');
    expect(host.consumed, ['evt-cold']);
    expect(host.switches, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'foreground tap routes, duplicate delivery is ignored, latest tap wins',
      (tester) async {
    final host = _Host();
    await _pumpHome(tester, host);
    expect(find.text('Local assistant'), findsOneWidget);
    expect(find.byType(FlutterChatPage), findsNothing);

    _pushEvent(host, {
      'eventId': 'evt-1',
      'botId': 'bot-1',
      'threadId': 't-1',
    });
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).botId,
        'bot-1');
    expect(host.consumed, ['evt-1']);

    // Duplicate delivery of the same event must not navigate again.
    handleMozeLaunchMethodCall(const MethodCall('launchTargetChanged', {
      'eventId': 'evt-1',
      'botId': 'bot-1',
      'threadId': 't-1',
    }));
    await _flush(tester);
    expect(host.chatReads['bot-1'], 1);
    expect(host.consumed, ['evt-1']);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('two consecutive notification taps land on the last valid one',
      (tester) async {
    final host = _Host();
    await _pumpHome(tester, host);
    // Two taps arrive back-to-back before the first route finishes.
    _pushEvent(host, {
      'eventId': 'evt-2',
      'botId': 'bot-2',
      'threadId': 't-2',
    });
    _pushEvent(host, {
      'eventId': 'evt-3',
      'botId': 'bot-3',
      'threadId': 't-3',
      'messageId': 'm-A',
    });
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-3');
    expect(page.threadId, 't-3');
    expect(host.chatReads['bot-2'], isNull);
    expect(host.chatReads['bot-3'], 1);
    expect(host.consumed, contains('evt-3'));

    // A later separate tap on another notification replaces the visible chat.
    _pushEvent(host, {
      'eventId': 'evt-4',
      'botId': 'bot-4',
      'threadId': 't-4',
    });
    await _flush(tester);
    final pages = tester
        .widgetList<FlutterChatPage>(find.byType(FlutterChatPage))
        .toList();
    expect(pages.last.botId, 'bot-4');
    expect(host.consumed, contains('evt-4'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'background resume drains an event staged while Flutter was not listening',
      (tester) async {
    final host = _Host();
    await _pumpHome(tester, host);
    expect(host.consumed, isEmpty);

    // Staged natively while the app was in background; no channel push.
    host.launch = {
      'eventId': 'evt-staged',
      'botId': 'bot-9',
      'threadId': 't-9',
    };
    host.pendingEventId = 'evt-staged';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).botId,
        'bot-9');
    expect(host.consumed, ['evt-staged']);

    // Even if the host replays the same event on another resume, no second route.
    host.launch = {
      'eventId': 'evt-staged',
      'botId': 'bot-9',
      'threadId': 't-9'
    };
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _flush(tester);
    expect(host.chatReads['bot-9'], 1);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unreachable remote keeps the jump target and reconnect opens it',
      (tester) async {
    final host = _Host()..failSwitch = true;
    await _pumpHome(tester, host);
    expect(host.switches, isEmpty);
    _pushEvent(host, {
      'eventId': 'evt-remote',
      'workspaceId': 'mac-A',
      'workspaceMode': 'mac',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
      'threadId': 'mac-A-thread',
      'messageId': 'm-A',
    });
    await _flush(tester);
    // The remote workspace could not be verified: no chat opened in local.
    expect(host.switches, ['mac-A']);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.byKey(const ValueKey('launch-reconnect')), findsOneWidget);
    expect(find.byKey(const ValueKey('launch-cancel')), findsOneWidget);
    expect(host.consumed, isEmpty);

    host.failSwitch = false;
    await tester.ensureVisible(find.byKey(const ValueKey('launch-reconnect')));
    await tester.tap(find.byKey(const ValueKey('launch-reconnect')));
    await _flush(tester, frames: 12);
    expect(host.switches, ['mac-A', 'mac-A']);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'mac-A-bot');
    expect(page.threadId, 'mac-A-thread');
    expect(page.initialMessageId, 'm-A');
    expect(host.consumed, ['evt-remote']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'cancel on an unreachable remote returns to the previous workspace',
      (tester) async {
    final host = _Host()..failSwitch = true;
    await _pumpHome(tester, host);
    _pushEvent(host, {
      'eventId': 'evt-cancel',
      'workspaceId': 'mac-A',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
    });
    await _flush(tester);
    expect(find.byKey(const ValueKey('launch-cancel')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('launch-cancel')));
    await tester.tap(find.byKey(const ValueKey('launch-cancel')));
    await _flush(tester, frames: 10);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.text('Local assistant'), findsOneWidget);
    expect(host.consumed, ['evt-cancel']);
    // Returning local issued a verified setActiveWorkspace(null).
    expect(host.switches.last, isNull);
    expect(find.byKey(const ValueKey('launch-pending')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('misidentified workspace/device jump is rejected, never routed',
      (tester) async {
    final host = _Host();
    await _pumpHome(tester, host);
    _pushEvent(host, {
      'eventId': 'evt-mismatch',
      'workspaceId': 'mac-A',
      'deviceId': 'mac-B',
      'botId': 'bot-1',
    });
    await _flush(tester);
    expect(host.switches, isEmpty);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(host.consumed, ['evt-mismatch']);
    expect(find.text('Local assistant'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'cross-workspace jump verifies workspace and device before opening chat',
      (tester) async {
    final host = _Host();
    await _pumpHome(tester, host);
    _pushEvent(host, {
      'eventId': 'evt-x',
      'workspaceId': 'mac-A',
      'workspaceMode': 'mac',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
      'threadId': 'mac-A-thread',
      'messageId': 'm-A',
    });
    await _flush(tester, frames: 12);
    expect(host.switches, ['mac-A']);
    expect(host.activeId, 'mac-A');
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'mac-A-bot');
    expect(page.threadId, 'mac-A-thread');
    expect(page.initialMessageId, 'm-A');
    expect(host.consumed, ['evt-x']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'a late notification does not pull back after a manual workspace switch',
      (tester) async {
    final host = _Host();
    host.pauseGetLaunch = Completer<Object?>();
    await _pumpHome(tester, host);
    expect(find.text('Local assistant'), findsOneWidget);
    // Person switches manually to Studio before the slow startup lookup answers.
    await _chooseWorkspace(tester, 'Studio');
    expect(host.activeId, 'mac-B');
    expect(find.text('Assistant on mac-B'), findsOneWidget);
    // The old startup launch target for mac-A now arrives late.
    host.pauseGetLaunch!.complete({
      'eventId': 'evt-late',
      'workspaceId': 'mac-A',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
    });
    await _flush(tester, frames: 10);
    expect(host.activeId, 'mac-B');
    expect(host.switches, ['mac-B']);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.text('Assistant on mac-B'), findsOneWidget);
    expect(host.consumed, ['evt-late']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('late startup preference cannot undo a notification jump',
      (tester) async {
    final host = _Host();
    final preference = Completer<Object?>();
    host.preference = null;
    // getPrimaryCore returns a pending future until completed.
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    host.launch = const {'showWelcome': false};
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'getPrimaryCore') return preference.future;
      return host.handle(call);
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
    // Notification for mac-B arrives while the startup preference is loading.
    host.launch = {
      'eventId': 'evt-b',
      'workspaceId': 'mac-B',
      'deviceId': 'mac-B',
      'botId': 'mac-B-bot',
    };
    host.pendingEventId = 'evt-b';
    handleMozeLaunchMethodCall(MethodCall('launchTargetChanged', {
      'eventId': 'evt-b',
      'workspaceId': 'mac-B',
      'deviceId': 'mac-B',
      'botId': 'mac-B-bot',
    }));
    await _flush(tester, frames: 12);
    expect(host.activeId, 'mac-B');
    expect(host.switches, ['mac-B']);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    // The late preference (pointing at mac-A) must be ignored.
    preference
        .complete({'version': 1, 'mode': 'computerFirst', 'peerId': 'mac-A'});
    await _flush(tester, frames: 10);
    expect(host.activeId, 'mac-B');
    expect(host.switches, ['mac-B']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('manual switch during a launch workspace handoff is not undone',
      (tester) async {
    final host = _Host();
    final verify = Completer<Object?>();
    host.pauseGetActive = verify;
    await _pumpHome(tester, host);
    _pushEvent(host, {
      'eventId': 'evt-hand',
      'workspaceId': 'mac-A',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
    });
    await _flush(tester);
    // Launch moved to mac-A and is waiting for the ticket verification reply.
    expect(host.activeId, 'mac-A');
    expect(find.text('Assistant on mac-A'), findsOneWidget);
    expect(find.byType(FlutterChatPage), findsNothing);
    // The person manually switches to Studio while verification is in flight.
    host.pauseGetActive = null;
    await _chooseWorkspace(tester, 'Studio');
    expect(host.activeId, 'mac-B');
    expect(find.text('Assistant on mac-B'), findsOneWidget);
    // A late verification reply for the old mac-A workspace must not route.
    host.launch = {'showWelcome': false};
    verify.complete({'mode': 'mac', 'id': 'mac-A', 'label': 'Office'});
    await _flush(tester, frames: 12);
    expect(host.activeId, 'mac-B');
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.text('Assistant on mac-B'), findsOneWidget);
    expect(host.consumed, ['evt-hand']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'failed workspace verification keeps the target card on home and reconnects',
      (tester) async {
    final host = _Host();
    final verify = Completer<Object?>();
    host.pauseGetActive = verify;
    await _pumpHome(tester, host);
    _pushEvent(host, {
      'eventId': 'evt-v',
      'workspaceId': 'mac-A',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
      'threadId': 'mac-A-thread',
    });
    await _flush(tester);
    // The switch landed, but the verification answered with another identity.
    host.pauseGetActive = null;
    verify.complete({'mode': 'mac', 'id': 'mac-B', 'label': 'Studio'});
    await _flush(tester, frames: 10);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.byKey(const ValueKey('launch-pending')), findsOneWidget);
    expect(find.byKey(const ValueKey('launch-reconnect')), findsOneWidget);
    expect(find.byKey(const ValueKey('launch-cancel')), findsOneWidget);
    expect(host.consumed, isEmpty);
    // Reconnect verifies mac-A for real and opens the intended chat.
    await tester.ensureVisible(find.byKey(const ValueKey('launch-reconnect')));
    await tester.tap(find.byKey(const ValueKey('launch-reconnect')));
    await _flush(tester, frames: 12);
    expect(find.byKey(const ValueKey('launch-pending')), findsNothing);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'mac-A-bot');
    expect(page.threadId, 'mac-A-thread');
    expect(host.consumed, ['evt-v']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'thread-only notification resolves the conversation in the current workspace',
      (tester) async {
    final host = _Host();
    host.onHome = (active) async => {
          'activeWorkspace': host.workspace,
          'running': true,
          'threads': [
            {'threadId': 'th-find', 'botId': 'bot-found', 'title': 'Found'}
          ],
          'bots': [
            {
              'id': 'bot-found',
              'name': 'Found assistant',
              'threadId': 'th-find'
            }
          ],
        };
    await _pumpHome(tester, host);
    _pushEvent(host, {'eventId': 'evt-thread', 'threadId': 'th-find'});
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).botId,
        'bot-found');
    expect(
        tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).threadId,
        'th-find');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'disposing during a pending launch switch creates no late navigation',
      (tester) async {
    final host = _Host();
    final gate = Completer<Object?>();
    host.onSwitch = (_) => gate.future;
    await _pumpHome(tester, host);
    _pushEvent(host, {
      'eventId': 'evt-dispose',
      'workspaceId': 'mac-A',
      'deviceId': 'mac-A',
      'botId': 'mac-A-bot',
    });
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    gate.complete(null);
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(host.consumed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'expired callback is acknowledged without stealing focus and later fresh tap still routes',
      (tester) async {
    final host = _Host();
    await _pumpHome(tester, host);
    final now = DateTime.now().millisecondsSinceEpoch;
    _pushEvent(host, {
      'eventId': 'evt-stale',
      'botId': 'bot-stale',
      'threadId': 't-stale',
      'launchAtMs': now - mozeLaunchCallbackMaxAgeMs - 1000,
    });
    await _flush(tester);
    expect(find.text('Local assistant'), findsOneWidget);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(host.consumed, contains('evt-stale'));

    _pushEvent(host, {
      'eventId': 'evt-warm',
      'botId': 'bot-warm',
      'threadId': 't-warm',
      'launchAtMs': DateTime.now().millisecondsSinceEpoch,
    });
    await _flush(tester);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).botId,
        'bot-warm');
    expect(host.consumed, containsAll(['evt-stale', 'evt-warm']));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
