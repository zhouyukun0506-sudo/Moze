import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show ConnectedAppsPage;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  const destination =
      'https://dashboard.composio.dev/~/project/settings/api-keys';
  for (final (platform, size, scale) in [
    (TargetPlatform.android, const Size(390, 820), 1.0),
    (TargetPlatform.android, const Size(320, 660), 2.0),
    (TargetPlatform.macOS, const Size(1100, 840), 1.0),
  ]) {
    testWidgets(
        'Composio setup hands off only the project key URL: $platform $size',
        (t) async {
      debugDefaultTargetPlatformOverride = platform;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      final links = <Map<Object?, Object?>>[];
      final changes = <Map<String, dynamic>>[];
      var configured = false;
      final messenger = t.binding.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        t.view.reset();
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'openExternalUrl') {
          links.add(call.arguments as Map<Object?, Object?>);
          if (links.length == 1) {
            throw PlatformException(
                code: 'fixture_no_browser', message: 'raw-untrusted-message');
          }
          return null;
        }
        expect(call.method, 'connectedAppsAction');
        final input = call.arguments as Map;
        final operation = input['operation'] as String;
        final args = Map<String, dynamic>.from(
            jsonDecode(input['arguments'] as String) as Map);
        final Map<String, dynamic> response;
        switch (operation) {
          case 'catalog':
            response = {
              'configured': configured,
              'mode': 'self-hosted',
              'cards': [
                {'slug': 'gmail', 'label': 'Gmail', 'blurb': 'Mail'},
              ]
            };
          case 'inventory' || 'service':
            response = {
              'configured': configured,
              'credentialStore': 'ok',
              'inventoryComplete': true,
              'services': {}
            };
          case 'mcpServers':
            response = {'servers': []};
          case 'keys':
            response = {
              'composio': {'configured': configured}
            };
          case 'composioKey':
            changes.add(args);
            configured = true;
            response = {
              'composio': {'configured': true}
            };
          case 'github' || 'email' || 'x' || 'postiz':
            response = {'state': 'not-connected'};
          default:
            fail('Unexpected operation $operation');
        }
        return jsonEncode({'ok': true, 'data': response});
      });
      await t.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: const ConnectedAppsPage(),
      ));
      await t.pumpAndSettle();
      Finder key(String value) => find.byKey(ValueKey(value));
      Future<void> tap(Finder finder) async {
        if (finder.evaluate().isEmpty) {
          await t.dragUntilVisible(
              finder, find.byType(ListView).last, const Offset(0, -110));
        }
        await Scrollable.ensureVisible(t.element(finder), alignment: .45);
        await t.pumpAndSettle();
        await t.tap(finder);
        await t.pumpAndSettle();
      }

      await tap(key('composio-key-link-catalog'));
      expect(
          find.text('Could not open the browser. Try again.'), findsOneWidget);
      expect(find.text('raw-untrusted-message'), findsNothing);
      await tap(key('composio-key-link-catalog'));
      expect(find.text('Could not open the browser. Try again.'), findsNothing);
      await tap(key('app-card-gmail'));
      await tap(key('composio-key-link-app-setup'));
      await tap(key('apps-composio-setup'));
      await tap(key('composio-key-link-key-page'));
      await tap(key('apps-key-edit'));
      await t.enterText(find.byType(TextField).last, 'ak_synthetic_fixture');
      await tap(key('composio-key-link-form'));
      final field = t.widget<EditableText>(find.byType(EditableText).last);
      expect(field.obscureText, isTrue);
      expect(field.controller.text, 'ak_synthetic_fixture');
      expect(changes, isEmpty);
      expect(links, List.filled(5, {'url': destination}));
      await tap(find.text('Continue').last);
      expect(changes, [
        {'composio.apiKey': 'ak_synthetic_fixture'}
      ]);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(key('apps-authorize'), findsOneWidget);
      expect(key('composio-key-link-app-setup'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(key('composio-key-link-catalog'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
