import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

void main() {
  const divider = ValueKey('desktop-sidebar-divider');
  const side = ValueKey('side');
  const channel = MethodChannel('app.moze.macos/chat-attachment-drop');

  void useMac() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  testWidgets(
      'divider clamps, restores width, preserves draft and exposes valid semantics',
      (tester) async {
    useMac();
    final handle = tester.ensureSemantics();

    tester.view.physicalSize = const Size(1250, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<void> show(double width, {bool expanded = true}) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
        body: SizedBox(
            width: width,
            child: MozeDesktopChatSplit(
              expanded: expanded,
              sidebar: const ColoredBox(key: side, color: Colors.black),
              content: const TextField(),
            )),
      )));
      await tester.pumpAndSettle();
    }

    double width() => tester.getSize(find.byKey(side)).width;
    await show(1140);
    final node = tester.getSemantics(find.bySemanticsLabel('Resize sidebar'));
    expect(node.getSemanticsData().increasedValue, '284');
    expect(node.getSemanticsData().decreasedValue, '252');
    await tester.enterText(find.byType(TextField), '草稿 abc');
    await tester.pump();
    final focus = FocusManager.instance.primaryFocus;
    final editor = tester.state(find.byType(EditableText));
    await tester.drag(find.byKey(divider), const Offset(120, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(width(), 388);
    await show(640);
    expect(width(), 240);
    await show(615, expanded: false);
    expect(width(), 60);
    await show(1140);
    expect(width(), 388);
    expect(tester.state(find.byType(EditableText)), same(editor));
    expect(FocusManager.instance.primaryFocus, same(focus));
    expect(find.text('草稿 abc'), findsOneWidget);
    await tester.drag(find.byKey(divider), const Offset(600, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(width(), 424);
    final grip = find.byKey(divider);
    await tester.tap(grip);
    await tester.pump(const Duration(milliseconds: 75));
    await tester.tap(grip);
    await tester.pumpAndSettle();
    expect(width(), 268);
    Focus.of(tester.element(grip)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(width(), 252);
    handle.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'sidebar context menu opens only the requested chat and copies only its title at 200%',
      (tester) async {
    useMac();
    final calls = <String>[];
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> show(String id) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(
              size: Size(800, 600), textScaler: TextScaler.linear(2)),
          child: SizedBox(
              width: 224,
              child: MozeDesktopSidebar(
                navIds: const ['home'],
                labelsById: const {'home': 'Home'},
                iconsById: const {},
                selectedNavId: 'home',
                activeChatBotId: 'bot',
                activeChatThreadId: id,
                activeChatGroupId: null,
                bots: const [],
                threads: [
                  {
                    'threadId': id,
                    'botId': 'bot',
                    'title': '文稿 $id',
                    'busy': true,
                    'unread': true
                  }
                ],
                running: true,
                engineCount: 1,
                unreadCount: 1,
                busyNewBot: false,
                pairedComputers: const [],
                activeComputerId: null,
                showWorkspaceSwitcher: false,
                logoBuilder: (_) => const SizedBox.shrink(),
                botAvatarBuilder: (_, __) => const SizedBox.shrink(),
                onSelectNav: (_) {},
                onSelectBot: (_) {},
                onSelectThread: (thread) =>
                    calls.add(thread['threadId']! as String),
                onNewBot: () {},
                onNewChat: () {},
                onOpenWorkspaceSwitcher: () {},
                onOpenCommandPalette: () {},
                onToggleSidebar: () {},
                onOpenRoute: (_) {},
                onEditLayout: () {},
              )),
        ),
      )));
      await tester.pumpAndSettle();
    }

    await show('A');
    final first = find.byKey(const ValueKey('sidebar-thread-A'));
    Future<void> rightClick() async {
      await tester.tap(first,
          buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
    }

    await rightClick();
    expect(calls, isEmpty);
    await tester.tap(find.text('Copy title'));
    await tester.pumpAndSettle();
    expect(clipboard, '文稿 A');
    expect(calls, isEmpty);
    await rightClick();
    await tester.tap(find.text('Open conversation'));
    await tester.pumpAndSettle();
    expect(calls, ['A']);
    await rightClick();
    await show('B');
    if (find.text('Open conversation').evaluate().isNotEmpty) {
      await tester.tap(find.text('Open conversation'));
      await tester.pumpAndSettle();
    }
    expect(calls, ['A']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'native drop is scoped to one visible draft; no cross-thread delivery, replay or path input',
      (tester) async {
    useMac();
    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = StandardMethodCodec();
    final calls = <MethodCall>[];
    final accepted = <String>[];
    var failed = 0;
    var valid = true;
    Completer<bool>? pause;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> show(String scope, {bool enabled = true}) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
        body: Center(
            child: MozeComposerDropTarget(
          scope: scope,
          enabled: enabled,
          isCurrent: () async => pause == null ? valid : await pause.future,
          onFiles: (files) => accepted.add('$scope:${files.single['name']}'),
          onFailure: () => failed++,
          child: const SizedBox(width: 200, height: 100),
        )),
      )));
      await tester.pumpAndSettle();
    }

    Map<dynamic, dynamic> arm() =>
        calls.lastWhere((c) => c.method == 'arm').arguments as Map;
    Future<bool> event(String method, int token,
        {double x = 400, String id = 'r'}) async {
      final done = Completer<bool>();
      await messenger.handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall(method, {
            'token': token,
            'request': id,
            'x': x,
            'y': 300.0,
            'active': true,
            if (method == 'deliver')
              'files': [
                {'kind': 'file', 'path': '/asset/id42', 'name': 'drop.txt'}
              ],
          })),
          (reply) => done
              .complete(reply != null && codec.decodeEnvelope(reply) == true));
      return done.future;
    }

    await show('A');
    expect(arm().keys, unorderedEquals(['token', 'x', 'y', 'width', 'height']));
    final first = arm()['token'] as int;
    expect(await event('authorize', first, x: 50), isFalse);
    expect(await event('deliver', first), isFalse);
    expect(await event('authorize', first), isTrue);
    expect(await event('authorize', first, id: 'other'), isFalse);
    expect(await event('recheck', first), isTrue);
    await show('B');
    final second = arm()['token'] as int;
    expect(second, greaterThan(first));
    expect(await event('deliver', first), isFalse);
    expect(await event('authorize', second), isTrue);
    valid = false;
    expect(await event('recheck', second), isFalse);
    expect(await event('deliver', second), isFalse);
    expect(accepted, isEmpty);
    valid = true;
    expect(await event('authorize', second, id: 'next'), isTrue);
    expect(await event('deliver', second, id: 'next'), isTrue);
    expect(await event('deliver', second, id: 'next'), isFalse);
    expect(accepted, ['B:drop.txt']);
    pause = Completer<bool>();
    final delayed = event('authorize', second, id: 'delayed');
    await tester.pump();
    await show('C');
    pause.complete(true);
    expect(await delayed, isFalse);
    pause = null;
    final third = arm()['token'] as int;
    expect(await event('authorize', third), isTrue);
    expect(await event('cancel', third), isTrue);
    expect(await event('deliver', third), isFalse);
    await show('C', enabled: false);
    expect(calls.last.method, 'disarm');
    expect(failed, 0);
    expect(accepted, ['B:drop.txt']);
    expect(tester.takeException(), isNull);
  });
}
