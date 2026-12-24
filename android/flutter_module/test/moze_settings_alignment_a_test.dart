// Synthetic presentation fixtures. Only read-only channel results are accepted.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/cli_terminal_page.dart';
import 'package:openmausbot_flutter/computer_workspace_page.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/engine_setup_page.dart';
import 'package:openmausbot_flutter/workspace_settings.dart';
import 'package:openmausbot_flutter/local_llm_page.dart';
import 'package:openmausbot_flutter/main.dart'
    show
        DeviceSettingsPage,
        AiSettingsPage,
        AppearancePage,
        HiddenBotsPage,
        SearchPage,
        AdvancedSettingsPage,
        VaultSettingsPage,
        HelpAboutPage,
        FeaturesSettingsPage,
        SettingsHubPage;
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _boundary = ValueKey('settings-fixture');
const _address = 'https://[2001:db8:1:3:4:5:6:7]:19010';
const _model = 'Studio Chat · 4B';
const _engine = {
  'name': 'Studio',
  'instanceId': 'studio',
  'ready': true,
  'driverKind': 'synthetic',
  'authenticated': true,
  'options': [
    {'id': 'chat', 'label': _model, 'contextWindow': 8192},
    {
      'id': 'pro',
      'label': 'Studio Pro',
      'effortLevels': ['fast', 'deep']
    },
  ],
};

Future<Object?> _fixtures(MethodCall call) async {
  switch (call.method) {
    case 'account':
    case 'usage':
    case 'getVaultSettings':
      return <String, Object?>{};
    case 'getAdvancedSettings':
      return {'advanced': true, 'workspace': '/demo/workspace'};
    case 'getFeatures':
      return {
        'features': [
          {'name': 'Voice input', 'id': 'voice', 'enabled': true}
        ]
      };
    case 'getAboutInfo':
      return {'version': 'synthetic', 'package': 'app.moze.fixture'};
    case 'getComputerWorkspace':
      return {
        'id': 'studio',
        'serverName': 'Studio',
        'state': 'connected',
        'version': 'fixture',
        'botCount': 1,
        'threadCount': 189,
        'unreadCount': 20,
        'engineCount': 3,
        'readyEngines': 2,
        'address': _address,
        'readAt': 1000,
        'bots': [
          {'id': 'lab', 'name': 'Studio assistant', 'busy': true}
        ],
        'threads': [
          {'threadId': 'synthetic', 'title': 'Design review', 'unread': true}
        ],
      };
    case 'getDeviceSnapshot':
      return {
        'model': 'Studio 设备',
        'android': '16',
        'sdk': 36,
        'address': _address,
        'version': 'local-build-fixture-20261213',
        'engines': [_engine],
        'sessions': [
          {
            'id': 'test',
            'label': 'Workshop desktop',
            'scopes': ['device', 'chat']
          },
        ],
      };
    case 'getPairingOffers':
      return {'offers': []};
    case 'getComputerConnections':
      return [
        {
          'id': 'studio',
          'label': 'Studio MacBook Pro',
          'online': true,
          'state': 'connected',
          'tls': true
        }
      ];
    case 'getDiscoveredComputers':
      return [
        {'name': 'Studio Mac', 'address': _address, 'tls': true},
      ];
    case 'getPhoneAccessState':
      return {
        'supported': defaultTargetPlatform == TargetPlatform.macOS,
        'enabled': true,
        'tls': true,
        'ready': true,
        'address': _address
      };
    case 'getActiveWorkspace':
      return {'mode': 'local', 'label': 'Studio'};
    case 'getAiSettings':
      return {
        'engines': [
          _engine,
          {
            ..._engine,
            'instanceId': 'offline',
            'name': 'Offline',
            'ready': false,
            'options': []
          }
        ],
        'defaultModel': 'chat',
        'defaultInstanceId': 'studio'
      };
    case 'listHiddenBots':
      return [
        {
          'name': 'Studio assistant · 研发与测试',
          'id': 'bot',
          'description': 'Local assistant',
          'defaultBot': true
        }
      ];
    case 'localLlmStatus':
      return {
        'supported': true,
        'state': 'ready',
        'activeModelName': 'studio-4b.gguf',
        'ctxSize': 4096,
        'models': []
      };
    case 'localLlmConfig':
      return {
        'config': {'mode': 'both', 'ctxSize': 8192}
      };
    case 'getTerminalState':
      return {
        'app': {
          'versionName': 'fixture',
          'shortSigner': ['f' * 64]
        },
        'workDirs': [
          {'id': 'workspace', 'label': 'Studio', 'path': '/file/fixture'}
        ],
        'canInstallPackages': true
      };
    case 'getBundledClis':
      return {
        'items': [
          {'label': 'Node.js', 'available': true, 'version': 'v24.22.3'}
        ]
      };
    case 'listCliTools':
      return {
        'items': [
          {'name': 'testing-local-script', 'shortSha256': 'f' * 16}
        ]
      };
    case 'terminalHistory':
      return {
        'items': [
          {'command': 'node --version', 'exitCode': 0}
        ]
      };
    default:
      return null;
  }
}

Future<void> _frame(WidgetTester t, Widget page, Size size, TargetPlatform os,
    double scale, Brightness brightness, bool black) async {
  debugDefaultTargetPlatformOverride = os;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
  for (final name in [
    'frontend',
    'cli-tools',
    'moze-board',
    'workspace-settings'
  ]) {
    final channel = MethodChannel('com.openmausbot.android/$name');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, _fixtures);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  await t.runAsync(() async {
    for (final family in ['GoogleSans', 'NotoSansSC']) {
      final loader = FontLoader(family)
        ..addFont(rootBundle.load('assets/fonts/$family-Variable.ttf'));
      await loader.load();
    }
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    final mono = File('/System/Library/Fonts/Menlo.ttc');
    if (Platform.isMacOS && await mono.exists()) {
      await (FontLoader('monospace')
            ..addFont(mono.readAsBytes().then((b) => b.buffer.asByteData())))
          .load();
    }
  });
  await t.pumpWidget(RepaintBoundary(
    key: _boundary,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        cupertino.GlobalCupertinoLocalizations.delegate,
      ],
      theme: buildMozeTheme(brightness, amoled: black),
      home: page,
    ),
  ));
  await t.pumpAndSettle();
}

Future<void> _capture(WidgetTester t, String name) async {
  final directory = Platform.environment['MOZE_SETTINGS_CAPTURE'];
  if (directory == null) return;
  final surface = t.renderObject<RenderRepaintBoundary>(find.byKey(_boundary));
  await t.runAsync(() async {
    final image = await surface.toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$directory/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  final views = <String, Widget>{
    'models': const AiSettingsPage(),
    'device':
        DeviceSettingsPage(onOpenNativeRoute: (_) {}, onOpenProvider: (_) {}),
    'pair': const DeviceAddPage(),
    'local': const LocalLlmPage(),
    'hidden': const HiddenBotsPage(),
    'cli': const TerminalCliPage(),
    'engine': const EngineSetupPage(engine: _engine),
    'computer': const ComputerWorkspacePage(
        computer: {'id': 'studio', 'label': 'Studio'}),
    'account': WorkspaceAccountPage(showPlan: false, onOpenRoute: (_) {}),
    'plan': WorkspaceAccountPage(showPlan: true, onOpenRoute: (_) {}),
    'transfer': const WorkspaceTransferPage(),
    'migration': const WorkspaceMigrationPage(),
    'organisation': const OrganisationPage(),
    'advanced': const AdvancedSettingsPage(),
    'features': const FeaturesSettingsPage(),
    'help': const HelpAboutPage(),
    'vault': const VaultSettingsPage(),
    'settings': SettingsHubPage(
        running: true,
        language: 'en',
        onLanguageChanged: (_) {},
        showToolCalls: true,
        onShowToolCallsChanged: (_) {},
        onOpenNativeRoute: (_) {},
        onOpenAppearance: () {}),
    'search': SearchPage(
      bots: const [
        {'id': 'bot', 'name': 'Studio assistant', 'subtitle': 'Local assistant'}
      ],
      threads: const [
        {
          'botId': 'bot',
          'threadId': 'example',
          'title': 'Design review',
          'botName': 'Studio assistant'
        }
      ],
      onOpenChat: (_, __, {messageId, query}) async {},
    ),
  };
  for (final (label, size, os, scale, brightness, black) in [
    (
      'android',
      const Size(390, 844),
      TargetPlatform.android,
      1.0,
      Brightness.light,
      false
    ),
    (
      'large',
      const Size(320, 740),
      TargetPlatform.android,
      2.0,
      Brightness.dark,
      true
    ),
    (
      'mac',
      const Size(1180, 760),
      TargetPlatform.macOS,
      1.0,
      Brightness.dark,
      false
    ),
  ]) {
    views['appearance'] = AppearancePage(
      mode: black
          ? 'amoled'
          : brightness == Brightness.dark
              ? 'dark'
              : 'light',
      onChanged: (_) {},
    );
    for (final entry in views.entries) {
      if (label == 'mac' && entry.key == 'cli') continue;
      testWidgets('settings A $label ${entry.key}', (t) async {
        await _frame(t, entry.value, size, os, scale, brightness, black);
        await _capture(t, '$label-${entry.key}');
        expect(t.takeException(), isNull);
        if (entry.key == 'cli') {
          expect(
              find.byKey(const ValueKey('interactive-shell')), findsOneWidget);
        }
        if (entry.key == 'search' && label != 'large') {
          await t.tap(find.text('Chats'));
          await t.pump(const Duration(milliseconds: 45));
          await t.tap(find.text('Bots'));
          await t.pumpAndSettle();
          expect(find.text('Studio assistant'), findsOneWidget);
          await t.tap(find.text('Chats'));
          await t.pumpAndSettle();
          expect(find.text('Design review'), findsOneWidget);
        }
        final scroll = find
            .byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)
            .first;
        final position = t.state<ScrollableState>(scroll).position;
        if (label == 'large') {
          for (var i = 0; i < 45 && position.extentAfter > 0; ++i) {
            position.jumpTo(
                (position.pixels + 430).clamp(0, position.maxScrollExtent));
            await t.pumpAndSettle();
            expect(t.takeException(), isNull);
          }
          expect(position.extentAfter, 0);
          await _capture(t, '$label-${entry.key}-end');
        }
        if (entry.key == 'models') {
          expect(find.text(_model), findsOneWidget);
        }
        if (entry.key == 'cli' && label == 'large') {
          expect(find.byKey(const ValueKey('cli-remove-testing-local-script')),
              findsOneWidget);
        }
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
