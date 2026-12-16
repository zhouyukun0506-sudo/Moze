import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart'
    show ConnectedAppsPage, SettingsHubPage;
import 'package:openmausbot_flutter/moze_layout.dart';

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  for (final (platform, size, scale, name) in [
    (TargetPlatform.android, const Size(320, 660), 2.0, 'android-320d-200'),
    (TargetPlatform.android, const Size(390, 820), 1.0, 'android-390d'),
    (TargetPlatform.macOS, const Size(1070, 820), 1.0, 'mac-1070d'),
  ]) {
    testWidgets('Native catalog, accounts, keys and MCP $name', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      final logs = <String>[];
      final calls = <Map<String, dynamic>>[];
      bool connected = true, configured = true, tested = false;
      final messenger = t.binding.defaultBinaryMessenger;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        t.view.reset();
        messenger.setMockMethodCallHandler(channel, null);
        MozeLayoutStore.shared.config = MozeLayoutConfig.defaults();
      });
      final apps = [
        {
          'slug': 'gmail',
          'label': 'Gmail',
          'blurb': 'Mail',
          'categories': ['Productivity']
        },
        {
          'slug': 'unlisted-service',
          'label': 'Dynamic Partner',
          'blurb': 'Synthetic',
          'categories': ['Cloud']
        },
      ];
      Map<String, dynamic> service() => {
            'connected': connected,
            'accounts': connected
                ? [
                    {
                      'id': 'account_1',
                      'alias': 'Fixture account',
                      'status': 'ACTIVE'
                    }
                  ]
                : []
          };
      messenger.setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'getActiveWorkspace') {
          return {'mode': 'mac', 'label': 'Remote device not consulted'};
        }
        if (c.method == 'getFeatures') return {'features': []};
        if (c.method != 'connectedAppsAction') return null;
        final a = c.arguments as Map;
        final op = a['operation'] as String;
        final args = Map<String, dynamic>.from(
            jsonDecode(a['arguments'] as String) as Map);
        logs.add(op);
        calls.add(args);
        dynamic ans;
        switch (op) {
          case 'catalog':
            ans = {
              'configured': configured,
              'source': 'api',
              'mode': 'self-hosted',
              'cards': apps,
              'pagination': {'complete': true}
            };
          case 'inventory' || 'service':
            ans = {
              'services': {'gmail': service()},
              'inventoryComplete': true,
              'credentialStore': 'ok'
            };
          case 'mcpServers':
            ans = {
              'servers': [
                {
                  'name': 'fixture',
                  'type': 'http',
                  'url': 'https://fixture.invalid/mcp',
                  'enabled': true
                }
              ]
            };
          case 'keys':
            ans = {
              'composio': {'configured': configured}
            };
          case 'github':
            ans = {'state': 'signed-out'};
          case 'email':
            ans = {'state': 'not-connected', 'accounts': []};
          case 'x':
            ans = {'ownKey': false, 'using': null};
          case 'postiz':
            ans = {'state': 'not-connected'};
          case 'authorize':
            expect(args['service'], 'gmail');
            return jsonEncode({
              'ok': false,
              'code': 'conflict',
              'raw': 'never show credential'
            });
          case 'revoke':
            expect(args, {'service': 'gmail', 'account': 'account_1'});
            connected = false;
            ans = {};
          case 'composioKey':
            expect(args, {'composio.apiKey': 'fixture-key'});
            configured = true;
            ans = {
              'composio': {'configured': true}
            };
          case 'mcpTest':
            expect(args, {'server': 'fixture'});
            tested = true;
            ans = {
              'ok': true,
              'tools': [
                {'name': 'lookup'}
              ]
            };
          default:
            ans = {};
        }
        return jsonEncode({'ok': true, 'data': ans});
      });
      final snap = GlobalKey();
      Future<void> capture(String screen) async {
        final dir = Platform.environment['MOZE_NATIVE_SHOTS'];
        if (dir == null) return;
        final boundary =
            snap.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await t.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          File('$dir/$name-$screen.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
        });
      }

      Future<void> tapAt(Finder finder) async {
        if (finder.evaluate().isEmpty) {
          await t.dragUntilVisible(
              finder, find.byType(Scrollable).last, const Offset(0, -108));
        }
        await Scrollable.ensureVisible(t.element(finder), alignment: .48);
        await t.pumpAndSettle();
        await t.tap(finder);
        await t.pumpAndSettle();
      }

      Finder k(String name) => find.byKey(ValueKey(name));
      await t.pumpWidget(RepaintBoundary(
          key: snap,
          child: MaterialApp(
            theme: ThemeData(platform: platform, brightness: Brightness.light),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!),
            home: SettingsHubPage(
              running: true,
              language: 'en',
              onLanguageChanged: (_) {},
              showToolCalls: true,
              onShowToolCallsChanged: (_) {},
              onOpenNativeRoute: (_) => fail('Unexpected legacy route'),
              onOpenAppearance: () {},
            ),
          )));
      await t.pumpAndSettle();
      final search = find.descendant(
          of: k('settings-search'), matching: find.byType(TextField));
      await t.enterText(search, 'gmail');
      await t.pumpAndSettle();
      await tapAt(k('setting-connected-apps'));
      expect(find.byType(ConnectedAppsPage), findsOneWidget);
      expect(logs, containsAll(['catalog', 'inventory', 'mcpServers', 'keys']));
      expect(k('apps-search'), findsOneWidget);
      await capture('catalog');
      await t.enterText(k('apps-search'), 'Dynamic Partner');
      await t.pumpAndSettle();
      if (k('app-card-unlisted-service').evaluate().isEmpty) {
        await t.dragUntilVisible(k('app-card-unlisted-service'),
            find.byType(Scrollable).last, const Offset(0, -95));
        await t.pumpAndSettle();
      }
      expect(k('app-card-unlisted-service'), findsOneWidget);
      if (k('apps-search').evaluate().isEmpty) {
        await t.dragUntilVisible(k('apps-search'), find.byType(Scrollable).last,
            const Offset(0, 95));
        await t.pumpAndSettle();
      }
      await Scrollable.ensureVisible(t.element(k('apps-search')),
          alignment: .25);
      expect(k('app-card-gmail'), findsNothing);
      await t.enterText(k('apps-search'), 'gmail');
      await t.pumpAndSettle();
      await tapAt(k('app-card-gmail'));
      expect(find.text('Fixture account'), findsOneWidget);
      await capture('account');
      await tapAt(k('apps-authorize'));
      await t.enterText(find.byType(TextField).last, 'Spare');
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.textContaining('alias.'), findsOneWidget);
      expect(find.textContaining('never show credential'), findsNothing);
      await tapAt(k('apps-account-account_1'));
      await t.tap(find.text('Disconnect').last);
      await t.pumpAndSettle();
      await capture('revoke');
      await t.tap(find.text('Cancel').last);
      await t.pumpAndSettle();
      expect(logs, isNot(contains('revoke')));
      await tapAt(k('apps-account-account_1'));
      await t.tap(find.text('Disconnect').last);
      await t.pumpAndSettle();
      await t.tap(find.text('Confirm').last);
      await t.pumpAndSettle();
      expect(logs, contains('revoke'));
      expect(find.text('Fixture account'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      final scrolling = find
          .descendant(of: k('apps-list'), matching: find.byType(Scrollable))
          .first;
      t.state<ScrollableState>(scrolling).position.jumpTo(0);
      await t.pumpAndSettle();
      await tapAt(k('apps-section-2'));
      await tapAt(k('apps-key-composio'));
      await capture('key');
      await tapAt(k('apps-key-edit'));
      expect(t.widget<EditableText>(find.byType(EditableText).last).obscureText,
          isTrue);
      await t.enterText(find.byType(TextField).last, 'fixture-key');
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle(const Duration(milliseconds: 100));
      expect(logs, contains('composioKey'));
      expect(find.text('fixture-key'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      await tapAt(k('apps-section-1'));
      await tapAt(find.text('fixture'));
      await capture('mcp');
      await tapAt(find.text('Test server tools'));
      expect(tested, isTrue);
      t.state<ScrollableState>(find.byType(Scrollable).last).position.jumpTo(0);
      await t.pumpAndSettle();
      expect(find.text('1 tools available'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets(
      'Native MCP import, Claude switch, retained headers and bot account scope',
      (t) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final binding = t.binding.defaultBinaryMessenger;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 1250);
    addTearDown(() => t.view.reset());
    addTearDown(() => binding.setMockMethodCallHandler(channel, null));
    var imported = false, used = false, claude = false;
    final logs = <String>[];
    final fixtureMcp = {
      'name': 'fixture',
      'type': 'http',
      'url': 'https://fixture.invalid/mcp',
      'enabled': true,
      'headerKeys': ['Authorization'],
      'oauth': {'clientId': 'fixture-id', 'clientSecretConfigured': true}
    };
    final accounts = [
      {'id': 'account_1', 'alias': 'Personal mailbox', 'status': 'ACTIVE'},
      {'id': 'account_2', 'alias': 'Work mailbox', 'status': 'ACTIVE'}
    ];
    final bot = {
      'id': 'bot1',
      'name': 'Fixture assistant',
      'connectorScopes': {
        'apps': {'gmail': 'read', 'slack': 'write'},
        'accounts': {
          'slack': ['account_3']
        }
      }
    };
    binding.setMockMethodCallHandler(channel, (c) async {
      if (c.method != 'connectedAppsAction') return null;
      final envelope = c.arguments as Map;
      final op = envelope['operation'] as String;
      final a = jsonDecode(envelope['arguments'] as String) as Map;
      logs.add(op);
      dynamic data = {};
      switch (op) {
        case 'catalog':
          data = {
            'configured': true,
            'cards': [
              {'slug': 'gmail', 'label': 'Gmail', 'blurb': 'Mail'}
            ]
          };
        case 'inventory' || 'service':
          data = {
            'services': {
              'gmail': {'connected': true, 'accounts': accounts}
            }
          };
        case 'bots':
          data = {
            'bots': [bot]
          };
        case 'tools':
          data = {'services': {}};
        case 'botPatch':
          expect(
              a['connectorScopes.apps'], {'gmail': 'read', 'slack': 'write'});
          expect(a['connectorScopes.accounts'], {
            'slack': ['account_3'],
            'gmail': ['account_1']
          });
          used = true;
          data = {'bot': bot};
        case 'mcpServers':
          data = {
            'servers': [
              fixtureMcp,
              if (imported) {'name': 'pasted', 'enabled': false}
            ]
          };
        case 'keys':
          data = {
            'features': {'claudeUserMcp': claude}
          };
        case 'mcpImport':
          expect(a['json'], contains('pasted'));
          imported = true;
        case 'claudeMcp':
          expect(a, {'features.claudeUserMcp': true});
          claude = true;
          data = {
            'features': {'claudeUserMcp': claude}
          };
        case 'mcpEdit':
          expect(a['headers'], {'Authorization': true, 'X-Extra': 'synthetic'});
          expect(a['oauth.clientSecret'], true);
          expect(a['url'], fixtureMcp['url']);
      }
      return jsonEncode({'ok': true, 'data': data});
    });
    Finder k(String name) => find.byKey(ValueKey(name));
    Future<void> tap(Finder f) async {
      if (f.evaluate().isEmpty) {
        await t.dragUntilVisible(
            f, find.byType(Scrollable).first, const Offset(0, -115));
      }
      await Scrollable.ensureVisible(t.element(f));
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.pumpWidget(const MaterialApp(home: ConnectedAppsPage()));
    await t.pumpAndSettle();
    await tap(k('app-card-gmail'));
    await tap(k('apps-assistant-access'));
    await tap(find.text('Fixture assistant'));
    await tap(k('apps-limit-accounts'));
    await tap(k('apps-limit-account_2'));
    await tap(find.text('Save').last);
    expect(used, isTrue);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await t.pumpAndSettle();
    await tap(k('apps-section-1'));
    await tap(k('apps-mcp-import'));
    await t.enterText(find.byType(TextField).last,
        '{"mcpServers":{"pasted":{"command":"fixture","enabled":true}}}');
    await tap(find.text('Continue'));
    expect(find.textContaining('disabled servers?'), findsOneWidget);
    expect(imported, isFalse);
    await tap(find.text('Confirm'));
    expect(imported, isTrue);
    expect(find.text('pasted'), findsOneWidget);
    await tap(k('apps-claudeMcp'));
    expect(claude, isFalse);
    await tap(find.text('Confirm'));
    expect(claude, isTrue);
    await tap(find.text('fixture'));
    await tap(k('apps-mcp-secrets'));
    expect(find.text('Authorization'), findsOneWidget);
    expect(find.text('Keep saved value'), findsOneWidget);
    await tap(find.text('Add or replace value'));
    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), 'X-Extra');
    await t.enterText(fields.at(1), 'synthetic');
    await tap(find.text('Continue'));
    await tap(find.text('Save'));
    expect(logs.where((a) => a == 'mcpEdit'), hasLength(1));
    expect(find.text('synthetic'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
