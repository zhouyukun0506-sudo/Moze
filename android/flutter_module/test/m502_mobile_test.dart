import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';
import 'package:openmausbot_flutter/chat_composer_layout.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/interactive_terminal.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterDataPage;
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/remote_desktop_page.dart';
import 'package:openmausbot_flutter/widgets/mobile_file_line.dart';
import 'package:openmausbot_flutter/widgets/mobile_workspace_pill.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';
import 'package:openmausbot_flutter/widgets/moze_primitives.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/phone_collaboration.dart';

Finder _key(String name) => find.byKey(ValueKey(name));
void _phone(WidgetTester t, {Size size = const Size(320, 640)}) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(() {
    t.view.resetViewInsets();
    t.view.resetPadding();
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Future<void> _event(WidgetTester t, String method,
    {double progress = 0}) async {
  final data =
      method == 'startBackGesture' || method == 'updateBackGestureProgress'
          ? <String, Object?>{
              'progress': progress,
              'swipeEdge': 0,
              'touchOffset': <double>[4 + progress * 174, 310]
            }
          : null;
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, data)),
      (_) {});
  await t.pump();
}

void main() {
  testWidgets(
      '502 Android device badge requires verified state and active peer, preserves authorization entry at 200%',
      (t) async {
    _phone(t);
    final messenger = t.binding.defaultBinaryMessenger;
    var live = false;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (c) async {
      switch (c.method) {
        case 'getComputerConnections':
          return [
            {
              'id': 'mac-O',
              'label': 'Studio Mac • Work profile 2026',
              'state': 'connected',
              'tls': true,
              'online': live,
              'assistantEnabled': false,
              'deviceId': 'test-phone',
              'pairedAt': 123
            }
          ];
        case 'getDiscoveredComputers':
          return const [];
        case 'getPairingOffers':
          return {'offers': const []};
        case 'getPhoneAccessState':
          return null;
      }
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    await t.pumpWidget(MaterialApp(
        theme: buildMozeTheme(Brightness.dark,
            amoled: true, platform: TargetPlatform.android),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!),
        home: const DeviceAddPage()));
    await t.pumpAndSettle();
    expect(find.text('Offline · tap for details'), findsOneWidget);
    expect(find.text('Connected · session verified'), findsNothing);
    live = true;
    await t.tap(find.byTooltip('Refresh').first);
    await t.pumpAndSettle();
    expect(find.text('Connected · session verified'), findsOneWidget);
    final grant = _key('phone-collaboration-mac-O');
    await t.ensureVisible(grant);
    await t.pumpAndSettle();
    expect(grant.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 OLED terminal only adapts the default canvas, keeping ANSI, explicit themes and PTY identity',
      (t) async {
    _phone(t, size: const Size(390, 844));
    final messenger = t.binding.defaultBinaryMessenger;
    const channel = MethodChannel('com.openmausbot.android/cli-tools');
    var starts = 0;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'ptyStart') return 's${++starts}';
      if (c.method == 'ptyRead') return Completer<Uint8List>().future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final theme = buildMozeTheme(Brightness.dark,
        amoled: true, platform: TargetPlatform.android);
    await t.pumpWidget(MaterialApp(
        theme: theme, home: const InteractiveTerminal(cwd: '/synthetic')));
    await t.pumpAndSettle();
    TerminalView terminal() =>
        t.widget<TerminalView>(find.byType(TerminalView));
    final session = terminal().terminal;
    final oled = terminal().theme;
    const defaultDark = TerminalThemes.defaultTheme;
    expect(oled.background.toARGB32(), 0xff000000);
    expect(oled.foreground, theme.colorScheme.onSurface);
    List<Color> ansi(TerminalTheme x) => [
          x.black,
          x.white,
          x.red,
          x.green,
          x.yellow,
          x.blue,
          x.magenta,
          x.cyan,
          x.brightBlack,
          x.brightRed,
          x.brightGreen,
          x.brightYellow,
          x.brightBlue,
          x.brightMagenta,
          x.brightCyan,
          x.brightWhite,
          x.cursor,
          x.selection,
          x.searchHitBackground,
          x.searchHitBackgroundCurrent,
          x.searchHitForeground
        ];
    expect(ansi(oled), ansi(defaultDark));
    for (final choice in ['Dark', 'Light', 'Follow app']) {
      await t.tap(_key('pty-options'));
      await t.pumpAndSettle();
      final option = find.ancestor(
          of: find.text(choice),
          matching: find.byType(CheckedPopupMenuItem<String>));
      await t.ensureVisible(option);
      await t.pumpAndSettle();
      await t.tap(option);
      await t.pumpAndSettle();
      if (choice == 'Dark') expect(terminal().theme, same(defaultDark));
      if (choice == 'Light') {
        expect(terminal().theme.background.computeLuminance(), greaterThan(.9));
      }
      if (choice == 'Follow app') expect(terminal().theme, same(oled));
      expect(terminal().terminal, same(session));
      expect(starts, 1);
    }
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  });

  testWidgets(
      '502 dock: one selection pulse for a committed touch, none on mouse or cancel',
      (t) async {
    _phone(t);
    final pulses = <String>[];
    final accepted = <int>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        pulses.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            bottomNavigationBar: FloatingDock(
                selectedIndex: 0,
                labels: const ['Chats', 'Bots', 'Files'],
                icons: const [
                  (Icons.chat_outlined, Icons.chat),
                  (Icons.smart_toy_outlined, Icons.smart_toy),
                  (Icons.folder_outlined, Icons.folder)
                ],
                onSelected: accepted.add))));
    await t.pumpAndSettle();
    final bots = t.getCenter(find.bySemanticsLabel('Bots'));
    final dragging = await t.startGesture(bots);
    await dragging.cancel();
    await t.pumpAndSettle();
    expect(pulses, isEmpty);
    expect(accepted, isEmpty);
    await t.tapAt(bots);
    await t.pumpAndSettle();
    expect(pulses, ['HapticFeedbackType.selectionClick']);
    expect(accepted, [1]);
    await t.tapAt(bots, kind: ui.PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(pulses, hasLength(1));
    expect(accepted, [1, 1]);
  });

  testWidgets(
      '502 compact workspace preserves target status, full name and search hit area at 200%',
      (t) async {
    _phone(t);
    var opened = 0;
    const name = 'Studio Mac • 上海工作室的超长设备名称';
    for (final online in [true, false]) {
      await t.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: child!),
          home: Scaffold(
              appBar: AppBar(
                  leading: const BackButton(),
                  title: MozeMobileWorkspacePill(
                      label: name,
                      hasTarget: true,
                      online: online,
                      onTap: () => opened++),
                  actions: [
                IconButton(
                    key: const ValueKey('search'),
                    onPressed: () {},
                    icon: const Icon(Icons.search))
              ]))));
      await t.pumpAndSettle();
      final pill = _key('workspace-switcher');
      expect(t.getSize(pill).shortestSide, greaterThanOrEqualTo(44));
      expect(t.getRect(pill).right,
          lessThanOrEqualTo(t.getRect(_key('search')).left));
      expect(t.widget<Icon>(_key('selected-computer-status')).icon,
          online ? Icons.check_circle_outline : Icons.wifi_off);
      expect(
          find.bySemanticsLabel('$name · ${online ? "Online" : "Unavailable"}'),
          findsOneWidget);
      await t.tap(pill);
      expect(t.takeException(), isNull);
    }
    expect(opened, 2);
  });

  for (final variant in ['light', 'dark', 'amoled']) {
    testWidgets(
        '502 $variant grant shows a raised layer, a real waiting state and a revocation action at 320dp/200%',
        (t) async {
      _phone(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (c) async {
        expect(c.method, 'getPhoneCollaboration');
        return {
          'peerId': 'fixture',
          'manualPaused': false,
          'enabled': true,
          'paused': false,
          'running': true,
          'online': false,
          'expiresAt': DateTime.now()
              .add(const Duration(hours: 2))
              .millisecondsSinceEpoch,
          'scopes': ['chat', 'files']
        };
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
      final theme = buildMozeTheme(
          variant == 'light' ? Brightness.light : Brightness.dark,
          amoled: variant == 'amoled',
          platform: TargetPlatform.android);
      await t.pumpWidget(MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: child!),
          home: const Scaffold(
              body: SingleChildScrollView(
                  padding: EdgeInsets.all(16),
                  child: PhoneCollaborationPanel(computer: {
                    'id': 'fixture',
                    'deviceId': 'synthetic',
                    'pairedAt': 8,
                    'label': 'Studio Mac'
                  }, canStart: true)))));
      await t.pumpAndSettle();
      final card = t.widget<Material>(_key('mobile-grant-card'));
      expect(card.color, isNot(theme.scaffoldBackgroundColor));
      expect(find.text('Waiting for Wi-Fi and Mac'), findsOneWidget);
      expect(find.text('Connected'), findsNothing);
      await t.ensureVisible(_key('grant-revoke'));
      await t.pumpAndSettle();
      expect(_key('grant-revoke').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      '502 remote HUD and macros keep the hit planes clear of system edges with the same texture',
      (t) async {
    _phone(t, size: const Size(700, 320));
    t.view.padding = const FakeViewPadding(left: 34, right: 22, bottom: 21);
    final messenger = t.binding.defaultBinaryMessenger;
    const events =
        EventChannel('com.openmausbot.android/frontend/desktop-video-events');
    late MockStreamHandlerEventSink sink;
    var starts = 0;
    messenger.setMockStreamHandler(events,
        MockStreamHandler.inline(onListen: (_, s) {
      sink = s;
    }));
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (c) async {
      if (c.method == 'getComputerDesktopInfo') {
        return {
          'running': true,
          'screenRecording': true,
          'accessibility': true
        };
      }
      if (c.method == 'startDesktopVideo') {
        starts++;
        return {'textureId': 812};
      }
      if (c.method == 'getComputerDesktopWindows') {
        return {'activeWindowId': 0, 'windows': []};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockStreamHandler(events, null);
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    });
    await t.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(
            computer: {'id': 'fixture', 'label': 'Studio Mac'})));
    await t.pump();
    sink.success({
      'textureId': 812,
      'rendered': 1,
      'seq': 1,
      'width': 1280,
      'height': 832
    });
    await t.pump();
    final before = t.getRect(_key('mac-desktop-surface'));
    await t.tap(_key('remote-shortcuts'));
    await t.pump();
    if (_key('remote-status-collapse').evaluate().isNotEmpty) {
      await t.tap(_key('remote-status-collapse'));
      await t.pump();
    }
    for (final id in [
      'shortcut-copy',
      'shortcut-paste',
      'remote-status-expand',
      'remote-keyboard-toggle'
    ]) {
      final rect = t.getRect(_key(id));
      expect(rect.left, greaterThanOrEqualTo(34));
      expect(rect.right, lessThanOrEqualTo(700 - 22));
      expect(rect.bottom, lessThanOrEqualTo(320 - 21));
      expect(rect.shortestSide,
          greaterThanOrEqualTo(id == 'remote-status-expand' ? 44 : 48));
      expect(_key(id).hitTestable(), findsOneWidget);
    }
    expect(t.getRect(_key('mac-desktop-surface')), before);
    expect(starts, 1);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  });

  testWidgets(
      '502 Android IME reverses through 300dp without remount, composition loss or a compact layout jump',
      (t) async {
    _phone(t);
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(() {
      controller.dispose();
      focus.dispose();
    });
    final commands = MozeComposerCommands(
        controller: controller,
        hasAttachments: false,
        hasThread: true,
        busy: false,
        sending: false,
        followUp: false,
        onSend: () => fail('unrequested send'),
        onStop: () {});
    await t.pumpWidget(
        MaterialApp(home: Scaffold(body: LayoutBuilder(builder: (context, box) {
      final height = box.maxHeight;
      return Column(children: [
        const Spacer(),
        ChatComposerLayout(
            availableHeight: height,
            focusNode: focus,
            tools: const Icon(Icons.add),
            field: MozeComposerField(
                commands: commands, focusNode: focus, availableHeight: height),
            action: MozeComposerActions(commands: commands))
      ]);
    }))));
    await t.showKeyboard(find.byType(TextField));
    const composing = TextEditingValue(
        text: '上海ni',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 2, end: 4));
    t.testTextInput.updateEditingValue(composing);
    await t.pump();
    final field = find.byType(EditableText);
    final state = t.state(field);
    double? prior;
    for (final inset in [
      337,
      338,
      339,
      340,
      341,
      342,
      341,
      340,
      339,
      338,
      337
    ]) {
      t.view.viewInsets = FakeViewPadding(bottom: inset.toDouble());
      await t.pump(const Duration(milliseconds: 16));
      final bottom = t.getRect(field).bottom;
      expect(bottom, lessThanOrEqualTo(640 - inset));
      if (prior != null) expect((bottom - prior).abs(), lessThan(2.1));
      prior = bottom;
      expect(t.state(field), same(state));
      expect(focus.hasFocus, isTrue);
      expect(controller.value, composing);
    }
  });

  testWidgets(
      '502 terminal shortcut targets are 48dp; tab switch preserves the sole active session',
      (t) async {
    _phone(t);
    final messenger = t.binding.defaultBinaryMessenger;
    const channel = MethodChannel('com.openmausbot.android/cli-tools');
    var serial = 0;
    final input = <String>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'ptyStart') return 's${++serial}';
      if (c.method == 'ptyRead') return Completer<Uint8List>().future;
      if (c.method == 'ptyInput' && c.arguments['data'] != null) {
        input.add(c.arguments['id']);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await t.pumpWidget(
        const MaterialApp(home: InteractiveTerminal(cwd: '/synthetic')));
    await t.pumpAndSettle();
    await t.tap(_key('pty-add'));
    await t.pumpAndSettle();
    await t.tap(_key('pty-tab-1'));
    await t.pumpAndSettle();
    for (final label in ['Esc', 'Tab', '↑', '→', 'Ctrl', 'Enter']) {
      final key = _key('pty-key-$label');
      await t.ensureVisible(key);
      await t.pumpAndSettle();
      expect(key.hitTestable(), findsOneWidget);
      expect(t.getSize(key).shortestSide, greaterThanOrEqualTo(48));
    }
    await t.tap(_key('pty-key-Enter'));
    await t.pump();
    expect(serial, 2);
    expect(input, ['s1']);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  });

  testWidgets(
      '502 grapheme-safe suffix, full accessible name and tabular right-aligned file details',
      (t) async {
    _phone(t);
    const filename = '课程记录-👩🏽‍💻-第六十次修订-研究笔记-20261214.pdf';
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
                    width: 180,
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const MozeFileNameLine(filename),
                          const MozeFileMetadata(
                              size: '53 KiB',
                              origin: 'Imports',
                              modified: 1797196600000),
                        ]))))));
    expect(find.bySemanticsLabel(filename), findsOneWidget);
    expect(find.textContaining('.pdf'), findsOneWidget);
    expect(find.textContaining('�'), findsNothing);
    final size = t.widget<Text>(find.text('53 KiB'));
    expect(size.style?.fontFeatures,
        contains(const ui.FontFeature.tabularFigures()));
    final box = t.getRect(find.byType(MozeFileMetadata));
    final text = t
        .widgetList<Text>(find.descendant(
            of: find.byType(MozeFileMetadata), matching: find.byType(Text)))
        .last;
    expect(t.getRect(find.text(text.data!)).right, closeTo(box.right, .5));
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '502 files: predictive back cancels inside the folder, then only commits one level',
      (t) async {
    _phone(t, size: const Size(390, 844));
    final messenger = t.binding.defaultBinaryMessenger;
    final router = PredictiveBackRouter();
    const root = '/fixture/workspace502';
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'getActiveWorkspace') {
        return {'mode': 'local', 'workspaceEpoch': 88};
      }
      if (call.method == 'getSurfaceSnapshot') {
        return {
          'workspaceRoot': root,
          'workspaceId': 'probe502',
          'workspaceName': 'Studio',
          'files': [
            for (final file in ['imports/one.txt', 'archive/two.txt'])
              {
                'name': file.split('/').last,
                'path': '$root/$file',
                'size': 122,
                'modified': 201,
                'origin': 'Demo',
                'originKind': 'workspace',
                'mime': 'text/plain',
                'isText': true
              }
          ]
        };
      }
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    await t.pumpWidget(MaterialApp(
        navigatorObservers: [router],
        builder: (context, child) =>
            PredictiveBackPopups(router: router, child: child!),
        home: FlutterDataPage(
            surface: 'files', bots: const [], onOpenChat: (_, __) async {})));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('File view'));
    await t.pumpAndSettle();
    await t.tap(find
        .ancestor(
            of: find.text('Folders'),
            matching: find.byType(CheckedPopupMenuItem<String>))
        .last);
    await t.pumpAndSettle();
    await t.tap(find.text('imports').last);
    await t.pumpAndSettle();
    final row = find.text('one.txt');
    expect(row, findsOneWidget);
    final before = t.getTopLeft(row);
    await _event(t, 'startBackGesture');
    await _event(t, 'updateBackGestureProgress', progress: .6);
    expect(t.getTopLeft(row).dx, greaterThan(before.dx));
    await _event(t, 'cancelBackGesture');
    await t.pumpAndSettle();
    expect(t.getTopLeft(row), before);
    await _event(t, 'startBackGesture');
    await _event(t, 'updateBackGestureProgress', progress: .7);
    await _event(t, 'commitBackGesture');
    await t.pumpAndSettle();
    expect(find.text('imports'), findsOneWidget);
    expect(find.text('archive'), findsOneWidget);
    expect(row, findsNothing);
  });
}
