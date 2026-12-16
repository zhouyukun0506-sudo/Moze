import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/cli_terminal_page.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/local_llm_page.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/moze_boards_page.dart';
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';
import 'package:openmausbot_flutter/widgets/moze_remote_theme_guard.dart';
import 'package:openmausbot_flutter/widgets/phone_relay_page.dart';

import 'predictive_back_test.dart' show sendBackGesture;

const _frontend = MethodChannel('com.openmausbot.android/frontend');
const _board = MethodChannel('com.openmausbot.android/moze-board');
const _cli = MethodChannel('com.openmausbot.android/cli-tools');
const _key = ValueKey('502-selected-panel');
const _peer = <String, Object?>{
  'id': 'sample-mac',
  'deviceId': 'sample-mobile',
  'label': 'Test Mac',
  'state': 'connected',
  'online': true,
  'tls': true,
  'pairedAt': 1234
};
const _entry = <String, Object?>{
  'id': 'abc',
  'title': 'Test board',
  'revision': 1,
  'updatedAt': 1796724000000,
  'routineIds': <String>[],
  'blocks': <Object?>[]
};

class _Fixtures {
  final calls = <String>[];
  final system = <MethodCall>[];
  final change = Completer<Map<String, Object?>>();
  void bind(WidgetTester t) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_frontend, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'getAppearance':
          return {'mode': 'light'};
        case 'getLanguage':
          return 'en';
        case 'getActiveWorkspace':
          return {'mode': 'local', 'workspaceEpoch': 1, 'label': 'Phone'};
        case 'getComputerConnections':
          return [_peer];
        case 'getChatSnapshot':
          return {
            'botId': 'test',
            'threadId': 'thread',
            'ownerName': 'Test',
            'threads': [],
            'messages': [
              {
                'id': 'sample-message',
                'role': 'user',
                'kind': 'text',
                'text': 'local draft'
              }
            ]
          };
        case 'getSurfaceSnapshot':
          return {
            'workspaceId': 'demo',
            'workspaceName': 'Demo',
            'workspaceRoot': '/synthetic',
            'files': [
              for (final path in ['a/current.txt', 'b/other.txt'])
                {
                  'name': path.split('/').last,
                  'path': '/synthetic/$path',
                  'origin': 'Demo',
                  'originKind': 'workspace',
                  'size': 40,
                  'modified': 201,
                  'isText': true,
                  'mime': 'text/plain'
                }
            ],
          };
        case 'getPairingOffers':
          return {'offers': []};
        case 'localLlmStatus':
          return {'supported': true, 'state': 'idle', 'models': []};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_cli, (call) async {
      calls.add(call.method);
      return <String, Object?>{};
    });
    messenger.setMockMethodCallHandler(_board, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'get' => {'board': _entry},
        'list' => {
            'boards': [_entry]
          },
        'changes' => change.future,
        _ => <String, Object?>{}
      };
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      system.add(call);
      return null;
    });
    addTearDown(() {
      for (final ch in [_frontend, _board, _cli, SystemChannels.platform]) {
        messenger.setMockMethodCallHandler(ch, null);
      }
    });
  }
}

const _start = 'startBackGesture';
const _move = 'updateBackGestureProgress';
const _cancel = 'cancelBackGesture';
const _commit = 'commitBackGesture';
Future<void> _advance(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 340));
  await t.pump(const Duration(milliseconds: 340));
}

Future<NavigatorState> _mount(WidgetTester t, Widget child) async {
  final router = PredictiveBackRouter();
  final key = GlobalKey<NavigatorState>();
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(
        platform: TargetPlatform.android,
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: MozePredictiveBackPageTransitionsBuilder(),
        })),
    navigatorKey: key,
    navigatorObservers: [router],
    builder: (_, child) => PredictiveBackPopups(router: router, child: child!),
    home: const Scaffold(body: Text('origin')),
  ));
  final nav = key.currentState!;
  nav.push<void>(MaterialPageRoute(
      builder: (_) =>
          SizedBox.expand(key: _key, child: Material(child: child))));
  await _advance(t);
  return nav;
}

Future<void> _cancelThenCommit(WidgetTester t) async {
  final target = find.byKey(_key);
  final original = t.getRect(target);
  final element = t.element(target);
  await sendBackGesture(t, _start);
  await sendBackGesture(t, _move, progress: .65);
  expect(t.getRect(target).width, lessThan(original.width));
  expect(find.text('origin'), findsOneWidget);
  await sendBackGesture(t, _cancel);
  await _advance(t);
  expect(t.getRect(target), original);
  expect(t.element(target), same(element));
  await sendBackGesture(t, _start);
  await sendBackGesture(t, _move, progress: .47);
  await sendBackGesture(t, _commit);
  await _advance(t);
  expect(find.byKey(_key), findsNothing);
  expect(find.text('origin'), findsOneWidget);
}

void main() {
  for (final item in <String, Widget Function()>{
    'chat': () => const FlutterChatPage(botId: 'test'),
    'devices and pairing': () => const DeviceAddPage(),
    'phone relay': () => PhoneRelayPage(
        computer: _peer,
        onApprove: (_, __, ___, ____) async =>
            fail('Gesture authorized a request')),
    'terminal': () => const TerminalCliPage(),
    'local models': () => const LocalLlmPage(),
    'appearance': () => AppearancePage(
        mode: 'dark', onChanged: (_) => fail('Gesture changed a setting')),
    'workbench': () => WorkbenchPage(
        active: true,
        onChat: (_, __) async {},
        onRoute: (_) async {},
        onTemplate: (_) async {}),
    'protected remote wrapper': () =>
        const MozeProtectedRemote(child: Scaffold(body: Text('remote'))),
  }.entries) {
    testWidgets('502: production ${item.key} cancels then pops one route',
        (t) async {
      final fixture = _Fixtures()..bind(t);
      final nav = await _mount(t, item.value());
      await _cancelThenCommit(t);
      expect(nav.canPop(), isFalse);
      expect(nav.userGestureInProgress, isFalse);
      expect(fixture.system.where((c) => c.method == 'SystemNavigator.pop'),
          isEmpty);
      expect(
          fixture.calls.where((s) => {
                'ptyStart',
                'ptyStop',
                'sendChatMessage',
                'localLlmStart',
                'disconnectComputer',
                'deleteWorkspaceFile'
              }.contains(s)),
          isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      '502: FlutterPageActivity root leaves preview to platform; its popup alone consumes a swipe',
      (t) async {
    final f = _Fixtures()..bind(t);
    await t.pumpWidget(const OpenMausBotApp(window: {'route': 'appearance'}));
    await _advance(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    final router =
        nav.widget.observers.whereType<PredictiveBackRouter>().single;
    final event = PredictiveBackEvent.fromMap({
      'progress': 0.0,
      'swipeEdge': 0,
      'touchOffset': [0.0, 200.0]
    });
    expect(nav.canPop(), isFalse);
    expect(router.handleStartBackGesture(event), isFalse);
    expect(f.system.where((c) => c.method == 'SystemNavigator.pop'), isEmpty);
    showModalBottomSheet<void>(
        context: t.element(find.byType(AppearancePage)),
        builder: (_) => const SizedBox(height: 250, child: Text('options')));
    await _advance(t);
    await sendBackGesture(t, _start);
    await sendBackGesture(t, _move, progress: .4);
    await sendBackGesture(t, _commit);
    await _advance(t);
    expect(find.text('options'), findsNothing);
    expect(find.byType(AppearancePage), findsOneWidget);
    expect(f.system.where((c) => c.method == 'SystemNavigator.pop'), isEmpty);
    expect(router.handleStartBackGesture(event), isFalse);
    await nav.maybePop();
    expect(
        f.system.where((c) => c.method == 'SystemNavigator.pop'), hasLength(1));
  });

  for (final button in [true, false]) {
    for (final isBoard in [true, false]) {
      testWidgets(
          '502: real ${isBoard ? "board" : "folder"} before home tab; hardware=$button',
          (t) async {
        final f = _Fixtures()..bind(t);
        var selected = 1;
        final page = isBoard
            ? MozeBoardsPage(
                embedded: true,
                boardId: 'abc',
                renderMarkdown: Text.new,
                renderInteractive: (_) => const SizedBox.shrink(),
              )
            : FlutterDataPage(
                surface: 'files', bots: const [], onOpenChat: (_, __) async {});
        final nav = await _mount(
            t,
            Scaffold(
                body: StatefulBuilder(
                    builder: (_, update) => MozeTabStack(
                        index: selected,
                        backIdentity: (selected, 'test', isBoard),
                        onBackToFirst: () => update(() => selected = 0),
                        pages: [
                          const Text('home-tab'),
                          page,
                        ]))));
        if (isBoard) {
          expect(find.text('Test board'), findsWidgets);
        } else {
          await t.tap(find.byTooltip('File view'));
          await _advance(t);
          await t.tap(find
              .ancestor(
                  of: find.text('Folders'),
                  matching: find.byType(CheckedPopupMenuItem<String>))
              .last);
          await _advance(t);
          await t.tap(find.text('a').last);
          await _advance(t);
          expect(find.text('current.txt'), findsOneWidget);
          expect(find.text('other.txt'), findsNothing);
        }
        Future<void> back() async {
          if (button) {
            await t.binding.handlePopRoute();
          } else {
            await sendBackGesture(t, _start);
            await sendBackGesture(t, _move, progress: .68);
            await sendBackGesture(t, _commit);
          }
          await _advance(t);
        }

        await back();
        expect(selected, 1);
        expect(nav.canPop(), isTrue);
        expect(find.text('home-tab'), findsNothing);
        if (isBoard) {
          expect(find.text('Boards'), findsWidgets);
          expect(f.calls.where((s) => s == 'list'), hasLength(1));
        } else {
          expect(find.text('b'), findsWidgets);
          await back(); // folders -> all
          expect(selected, 1);
          expect(find.text('other.txt'), findsOneWidget);
        }
        await back();
        expect(selected, 0);
        expect(nav.canPop(), isTrue);
        expect(find.text('home-tab'), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
        f.change.complete({'revision': 1, 'changes': []});
        await t.pump();
        expect(t.takeException(), isNull);
      });
    }
  }
}
