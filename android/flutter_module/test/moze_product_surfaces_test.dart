import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/main.dart'
    show HomeShell, SettingsHubPage, FlutterChatPage;
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';

const _frame = ValueKey('surface-fixture-frame');
const _native = MethodChannel('com.openmausbot.android/frontend');
const _events = MethodChannel('com.openmausbot.android/frontend/chat-events');
const _bot = {
  'id': 'fixture-bot',
  'name': 'Studio assistant',
  'threadId': 'fixture-thread',
  'working': false,
};
const _thread = {
  'botId': 'fixture-bot',
  'threadId': 'fixture-thread',
  'title': 'Product style review',
  'botName': 'Studio assistant',
  'busy': false,
  'updated': 1765574400000,
};

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['MOZE_SURFACE_SHOTS'];
  if (dir == null) return;
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$dir/surface-$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Widget _frameApp(Widget page, TargetPlatform platform) {
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xff4386d5));
  return RepaintBoundary(
    key: _frame,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        platform: platform,
        fontFamily: 'GoogleSans',
        fontFamilyFallback: const ['NotoSansSC', 'sans-serif'],
        colorScheme: scheme,
        cardTheme: CardThemeData(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          margin: EdgeInsets.zero,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .65)),
          ),
        ),
      ),
      home: page,
    ),
  );
}

Future<void> _start(WidgetTester t, Widget page,
    {bool mac = false, bool hasMessages = false, List<MethodCall>? calls}) async {
  final platform = mac ? TargetPlatform.macOS : TargetPlatform.android;
  debugDefaultTargetPlatformOverride = platform;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = mac ? const Size(1220, 800) : const Size(390, 844);
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_events, (_) async => null);
  messenger.setMockMethodCallHandler(_native, (call) async {
    calls?.add(call);
    return switch (call.method) {
      'getHomeSnapshot' => {'running': true, 'bots': [_bot], 'threads': [_thread]},
      'getSurfaceSnapshot' => {'conversations': [_thread], 'threads': [_thread]},
      'getPhoneAccessState' => {
        'supported': mac, 'enabled': false, 'ready': true,
      },
      'getComputerConnections' || 'getDiscoveredComputers' => <Object?>[],
      'getChatSnapshot' => {
        'ownerName': 'Studio assistant',
        'botProfile': _bot,
        'threadId': _thread['threadId'],
        'messages': <Map<String, Object?>>[
          if (hasMessages) ...[
            {'id':'fixture-msg-1','role':'user','kind':'text',
             'text':'Check the task center layout for readability.'},
            {'id':'fixture-msg-2','role':'assistant','kind':'text',
             'text':'The task title and status are visible. Next save the review.'},
          ],
        ],
      },
      _ => null,
    };
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(_native, null);
    messenger.setMockMethodCallHandler(_events, null);
    debugDefaultTargetPlatformOverride = null;
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  if (Platform.environment.containsKey('MOZE_SURFACE_SHOTS')) {
    await t.runAsync(() async {
      for (final entry in {
        'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
        'GoogleSans': 'assets/fonts/GoogleSans-Variable.ttf',
        'NotoSansSC': 'assets/fonts/NotoSansSC-Variable.ttf',
      }.entries) {
        final loader = FontLoader(entry.key)..addFont(rootBundle.load(entry.value));
        await loader.load();
      }
    });
  }
  await t.pumpWidget(_frameApp(page, platform));
  await t.pump();
  await t.pump(const Duration(milliseconds: 250));
  await t.pump();
  expect(t.takeException(), isNull);
}

void main() {
  final baseline = Platform.environment['MOZE_BASELINE_CAPTURE'] == '1';
  for (final mac in [false, true]) {
    final label = mac ? 'mac' : 'android';
    testWidgets('product surfaces: $label home and conversation list', (t) async {
      await _start(t, HomeShell(
        onThemeChanged: (_) {}, appearanceMode: 'system',
        language: 'en', onLanguageChanged: (_) {},
      ), mac: mac);
      expect(find.byType(HomeShell), findsOneWidget);
      final recent = find.text('Product style review');
      expect(recent, findsWidgets);
      if (!baseline) expect(find.byType(MozeSectionHeader), findsWidgets);
      await _shot(t, '$label-home-chat-list');
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('product surfaces: $label settings and devices preserve navigation', (t) async {
      final routes = <String>[];
      final calls = <MethodCall>[];
      await _start(t, SettingsHubPage(
        running: true, language: 'en', onLanguageChanged: (_) {},
        showToolCalls: true, onShowToolCallsChanged: (_) {},
        onOpenNativeRoute: routes.add, onOpenAppearance: () {},
      ), mac: mac, calls: calls);
      expect(find.text('This device'), findsOneWidget);
      if (!baseline) expect(find.byType(MozeSectionHeader), findsWidgets);
      await _shot(t, '$label-settings');
      await t.tap(find.text('This device'));
      expect(routes, ['devices']);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_frameApp(
        DeviceAddPage(onOpenRoute: routes.add),
        mac ? TargetPlatform.macOS : TargetPlatform.android,
      ));
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byType(AppBar),
          matching: find.text('Connect a computer')), findsOneWidget);
      expect(find.byTooltip('Refresh'), findsOneWidget);
      expect(calls.where((call) => call.method.toLowerCase().contains('accept')), isEmpty);
      await _shot(t, '$label-devices');
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('product surfaces: $label chat detail does not send', (t) async {
      final calls = <MethodCall>[];
      await _start(t, const FlutterChatPage(
        botId: 'fixture-bot', groupId: 'fixture-bot', threadId: 'fixture-thread',
      ), mac: mac, calls: calls);
      expect(find.byType(FlutterChatPage), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-toolbar-tools')), findsOneWidget);
      expect(calls.where((call) => call.method.toLowerCase().contains('send')), isEmpty);
      await _shot(t, '$label-chat-detail');
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('product surfaces: $label chat transcript', (t) async {
      final calls = <MethodCall>[];
      await _start(t, const FlutterChatPage(
        botId: 'fixture-bot', groupId: 'fixture-bot', threadId: 'fixture-thread',
      ), mac: mac, hasMessages: true, calls: calls);
      expect(find.text('Check the task center layout for readability.'), findsOneWidget);
      expect(find.text('The task title and status are visible. Next save the review.'), findsOneWidget);
      expect(calls.where((call) => call.method.toLowerCase().contains('send')), isEmpty);
      await _shot(t, '$label-chat-transcript');
      await t.pumpWidget(const SizedBox());
    });
  }
}
