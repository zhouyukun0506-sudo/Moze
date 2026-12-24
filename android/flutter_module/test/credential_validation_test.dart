import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/engine_setup_page.dart';
import 'package:openmausbot_flutter/main.dart'
    show AiSettingsPage, VaultSettingsPage;
import 'package:openmausbot_flutter/widgets/moze_credential_rules.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  const cli = MethodChannel('com.openmausbot.android/cli-tools');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(cli, null);
  });

  group('MozeCredentialRules', () {
    test('accepts common key formats and rejects bad input without echoing it', () {
      for (final key in [
        'sk-proj-abc123XYZ_-',
        'gsk_abcdefghijklmnop',
        'xai-1234567890',
        'plainKeyWithoutPrefix123',
        '  sk-trim-me  ',
      ]) {
        expect(MozeCredentialRules.apiKey(key), isNull);
      }
      expect(MozeCredentialRules.apiKey(''), MozeFieldIssue.required);
      expect(MozeCredentialRules.apiKey('   '), MozeFieldIssue.required);
      expect(MozeCredentialRules.apiKey('sk-has space'),
          MozeFieldIssue.whitespace);
      expect(MozeCredentialRules.apiKey('sk-has\nnewline'),
          MozeFieldIssue.controlCharacters);
      expect(MozeCredentialRules.apiKey('a' * 513), MozeFieldIssue.tooLong);
      expect(MozeCredentialRules.apiKey('sk-valid-' + 'a' * 503), isNull);
      const secret = 'sk-SYNTHETIC-SECRET-do-not-echo';
      final text = MozeCredentialRules.issueText(
          MozeCredentialRules.apiKey('has space $secret')!,
          (en, zh) => en);
      expect(text, isNot(contains(secret)));
    });

    test('validates service URLs, model IDs, labels, vault names and CLI input consistently', () {
      for (final url in [
        'http://127.0.0.1:8892/v1',
        'http://localhost:8891/v1',
        'http://192.168.1.20:8891/v1',
        'https://models.example.test/v1',
        '  https://models.example.test/v1  ',
      ]) {
        expect(MozeCredentialRules.serviceUrl(url), isNull, reason: url);
      }
      expect(MozeCredentialRules.serviceUrl('', optional: true), isNull);
      expect(MozeCredentialRules.serviceUrl(''), MozeFieldIssue.required);
      expect(MozeCredentialRules.serviceUrl('http://models.example.test/v1'),
          MozeFieldIssue.urlScheme);
      expect(MozeCredentialRules.serviceUrl('https://user:pass@example.test/v1'),
          MozeFieldIssue.urlCredentials);
      expect(MozeCredentialRules.serviceUrl('https://example.test/v1?key=x'),
          MozeFieldIssue.urlQuery);
      expect(MozeCredentialRules.serviceUrl('ftp://example.test'),
          MozeFieldIssue.urlScheme);
      expect(MozeCredentialRules.serviceUrl('https://example.test/v1\nnext'),
          MozeFieldIssue.controlCharacters);
      expect(MozeCredentialRules.serviceUrl('https://example.test/a b'),
          MozeFieldIssue.whitespace);
      expect(MozeCredentialRules.serviceUrl('https://example.test/' + 'a' * 300),
          MozeFieldIssue.tooLong);
      expect(
          MozeCredentialRules.serviceUrl('https://example.test/' + 'a' * 600,
              maxLength: MozeCredentialRules.maxPoolBaseUrlLength),
          MozeFieldIssue.tooLong);

      expect(MozeCredentialRules.modelId('fixture-model-id'), isNull);
      expect(MozeCredentialRules.modelId('  model  '), isNull);
      expect(MozeCredentialRules.modelId(''), MozeFieldIssue.required);
      expect(MozeCredentialRules.modelId('m' * 161), MozeFieldIssue.tooLong);
      expect(MozeCredentialRules.modelId('a\u0000b'),
          MozeFieldIssue.controlCharacters);

      expect(MozeCredentialRules.keyLabel('Backup key'), isNull);
      expect(MozeCredentialRules.keyLabel('', optional: true), isNull);
      expect(MozeCredentialRules.keyLabel('', optional: false),
          MozeFieldIssue.required);
      expect(MozeCredentialRules.keyLabel('x' * 65), MozeFieldIssue.tooLong);

      expect(MozeCredentialRules.vaultName('OPENAI_API_KEY'), isNull);
      expect(MozeCredentialRules.vaultName('bad name'), MozeFieldIssue.whitespace);
      expect(MozeCredentialRules.secretValue('passphrase with spaces'), isNull);
      expect(MozeCredentialRules.secretValue('a\u0007b'),
          MozeFieldIssue.controlCharacters);
      expect(MozeCredentialRules.authCode('abc123'), isNull);
      expect(MozeCredentialRules.authCode('abc 123'), MozeFieldIssue.whitespace);
      expect(MozeCredentialRules.cliCommand('npx some-cli --flag'), isNull);
      expect(MozeCredentialRules.cliCommand('bad\u0000cmd'),
          MozeFieldIssue.controlCharacters);
    });
  });

  group('key dialogs', () {
    Map<String, Object?> baseSettings({bool configured = false}) => {
          'engines': [
            {
              'instanceId': 'desk',
              'name': 'Studio',
              'driverKind': 'synthetic',
              'ready': true,
              'authenticated': true,
              'keyLabel': 'API key',
              'keyConfigured': configured,
              'options': [
                {'id': 'fixture-model', 'label': 'Fixture Model'}
              ],
            }
          ],
          'enginesError': null,
        };

    testWidgets(
        'edit key disables suggestions, validates, keeps the value on failure and never echoes it',
        (tester) async {
      var settings = baseSettings(configured: false);
      final saveCalls = <String>[];
      var fail = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'getAiSettings':
            return settings;
          case 'getProviderKeyPool':
            return {
              'section': 'desk',
              'provider': {'strategy': 'failover', 'keys': <Object?>[]}
            };
          case 'getWidgetState':
            return null;
          case 'getHomeSnapshot':
            return {'bots': <Object?>[]};
          case 'saveAiProviderKey':
            final value = call.arguments['value'] as String;
            saveCalls.add(value);
            if (fail) {
              throw PlatformException(
                  code: 'provider_key_failed',
                  message: 'synthetic failure for $value');
            }
            settings = baseSettings(configured: true);
            return null;
          case 'clearAiProviderKey':
            settings = baseSettings(configured: false);
            return null;
        }
        return null;
      });
      await tester.pumpWidget(
          const MaterialApp(home: AiSettingsPage(initialProviderId: 'desk')));
      await tester.pumpAndSettle();
      final addKey = find.text('Add API key');
      await tester.scrollUntilVisible(addKey, 120,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(addKey);
      await tester.pumpAndSettle();
      final inputFinder = find.byKey(const ValueKey('provider-key-input'));
      final field = tester.widget<TextField>(inputFinder);
      expect(field.obscureText, isTrue);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.smartQuotesType, SmartQuotesType.disabled);
      expect(field.smartDashesType, SmartDashesType.disabled);
      expect(field.keyboardType, TextInputType.visiblePassword);
      expect(field.autofillHints, isEmpty);

      await tester.enterText(inputFinder, 'sk-bad key');
      await tester.tap(find.byKey(const ValueKey('provider-key-save')));
      await tester.pumpAndSettle();
      expect(saveCalls, isEmpty);
      expect(find.text('Spaces and line breaks are not allowed'), findsOneWidget);
      expect(tester.widget<TextField>(inputFinder).controller!.text,
          'sk-bad key');

      const syntheticKey = 'sk-synthetic-KEY-123456';
      await tester.enterText(inputFinder, '  $syntheticKey  ');
      fail = true;
      await tester.tap(find.byKey(const ValueKey('provider-key-save')));
      await tester.pumpAndSettle();
      expect(saveCalls, [syntheticKey]);
      expect(inputFinder, findsOneWidget);
      expect(tester.widget<TextField>(inputFinder).controller!.text,
          '  $syntheticKey  ');
      expect(find.textContaining('Key update failed'), findsOneWidget);
      expect(_visibleTextContaining(syntheticKey), findsNothing);
      expect(find.textContaining('synthetic failure'), findsNothing);

      fail = false;
      await tester.tap(find.byKey(const ValueKey('provider-key-save')));
      await tester.pumpAndSettle();
      expect(saveCalls, [syntheticKey, syntheticKey]);
      expect(inputFinder, findsNothing);
      expect(find.text('API key configured'), findsOneWidget);
    });

    testWidgets(
        'backup key pool validates label/key/base URL and keeps fields after failure',
        (tester) async {
      var settings = baseSettings(configured: true);
      final addCalls = <Map<String, Object?>>[];
      var fail = true;
      final pool = {
        'strategy': 'failover',
        'keys': <Object?>[],
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments is Map
            ? Map<String, Object?>.from(call.arguments as Map)
            : <String, Object?>{};
        switch (call.method) {
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'getAiSettings':
            return settings;
          case 'getProviderKeyPool':
            return {'section': 'desk', 'provider': pool};
          case 'getWidgetState':
            return null;
          case 'getHomeSnapshot':
            return {'bots': <Object?>[]};
          case 'addProviderKey':
            addCalls.add(args);
            if (fail) {
              throw PlatformException(
                  code: 'key_pool_add_failed',
                  message: 'failed for ${args['key']}');
            }
            pool['keys'] = [
              {'id': 'k1', 'label': args['label'], 'maskedKey': 'sk-••••1234'}
            ];
            return {'ok': true, 'provider': pool};
        }
        return null;
      });
      await tester.pumpWidget(
          const MaterialApp(home: AiSettingsPage(initialProviderId: 'desk')));
      await tester.pumpAndSettle();
      final addPool = find.byTooltip('Add backup key');
      await tester.scrollUntilVisible(addPool, 120,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(addPool);
      await tester.pumpAndSettle();
      final keyInput = find.byKey(const ValueKey('pool-key-value'));
      final urlInput = find.byKey(const ValueKey('pool-key-base-url'));
      final field = tester.widget<TextField>(keyInput);
      expect(field.obscureText, isTrue);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.smartQuotesType, SmartQuotesType.disabled);
      expect(field.smartDashesType, SmartDashesType.disabled);
      expect(field.keyboardType, TextInputType.visiblePassword);
      expect(field.autofillHints, isEmpty);

      await tester.enterText(keyInput, 'sk-has space');
      await tester.enterText(urlInput, 'http://models.example.test/v1');
      await tester.tap(find.byKey(const ValueKey('pool-key-submit')));
      await tester.pumpAndSettle();
      expect(addCalls, isEmpty);
      expect(find.textContaining('Spaces and line breaks'), findsOneWidget);
      expect(tester.widget<TextField>(keyInput).controller!.text,
          'sk-has space');

      const syntheticKey = 'sk-pool-SYNTHETIC-1234';
      await tester.enterText(keyInput, syntheticKey);
      await tester.enterText(urlInput, 'https://models.example.test/v1');
      await tester.tap(find.byKey(const ValueKey('pool-key-submit')));
      await tester.pumpAndSettle();
      expect(addCalls, hasLength(1));
      expect(addCalls.single['key'], syntheticKey);
      expect(addCalls.single['baseUrl'], 'https://models.example.test/v1');
      expect(keyInput, findsOneWidget);
      expect(tester.widget<TextField>(keyInput).controller!.text, syntheticKey);
      expect(find.textContaining('Could not add this key'), findsOneWidget);
      expect(_visibleTextContaining(syntheticKey), findsNothing);
      expect(find.textContaining('failed for'), findsNothing);

      fail = false;
      await tester.tap(find.byKey(const ValueKey('pool-key-submit')));
      await tester.pumpAndSettle();
      expect(addCalls, hasLength(2));
      expect(find.byKey(const ValueKey('pool-key-submit')), findsNothing);
    });

    testWidgets('vault credential dialog validates and preserves entry on failure',
        (tester) async {
      final saves = <Map<String, Object?>>[];
      var fail = true;
      var vaultLoaded = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments is Map
            ? Map<String, Object?>.from(call.arguments as Map)
            : <String, Object?>{};
        switch (call.method) {
          case 'getVaultSettings':
            vaultLoaded++;
            return {
              'secrets': <Object?>[],
              'linkedCount': 0,
              'error': null,
            };
          case 'saveVaultSecret':
            saves.add(args);
            if (fail) {
              throw PlatformException(
                  code: 'vault_save_failed',
                  message: 'synthetic failure for ${args['value']}');
            }
            return null;
        }
        return null;
      });
      await tester.pumpWidget(const MaterialApp(home: VaultSettingsPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add credential'));
      await tester.pumpAndSettle();
      final nameInput = find.byKey(const ValueKey('vault-name-input'));
      final valueInput = find.byKey(const ValueKey('vault-value-input'));
      final valueField = tester.widget<TextField>(valueInput);
      expect(valueField.obscureText, isTrue);
      expect(valueField.autocorrect, isFalse);
      expect(valueField.enableSuggestions, isFalse);
      expect(valueField.enableIMEPersonalizedLearning, isFalse);
      expect(valueField.smartQuotesType, SmartQuotesType.disabled);
      expect(valueField.smartDashesType, SmartDashesType.disabled);
      expect(valueField.keyboardType, TextInputType.visiblePassword);
      expect(valueField.autofillHints, isEmpty);

      await tester.enterText(nameInput, 'bad name');
      await tester.enterText(valueInput, 'sk-SYNTHETIC-VAULT');
      await tester.tap(find.byKey(const ValueKey('vault-save')));
      await tester.pumpAndSettle();
      expect(saves, isEmpty);
      expect(find.text('Spaces and line breaks are not allowed'), findsOneWidget);
      expect(tester.widget<TextField>(nameInput).controller!.text, 'bad name');

      const secret = 'sk-SYNTHETIC-VAULT-999';
      await tester.enterText(nameInput, 'OPENAI_API_KEY');
      await tester.enterText(valueInput, secret);
      await tester.tap(find.byKey(const ValueKey('vault-save')));
      await tester.pumpAndSettle();
      expect(saves, hasLength(1));
      expect(saves.single['value'], secret);
      expect(nameInput, findsOneWidget);
      expect(find.textContaining('The credential was not saved'), findsOneWidget);
      expect(tester.widget<TextField>(valueInput).controller!.text, secret);
      expect(_visibleTextContaining(secret), findsNothing);

      fail = false;
      final before = vaultLoaded;
      await tester.tap(find.byKey(const ValueKey('vault-save')));
      await tester.pumpAndSettle();
      expect(saves, hasLength(2));
      expect(nameInput, findsNothing);
      expect(vaultLoaded, greaterThan(before));
    });

    testWidgets('engine setup auth code disables suggestions and keeps text on error',
        (tester) async {
      final flowCalls = <Map<String, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getAiSettings') return {'engines': []};
        if (call.method != 'engineSetup') return null;
        final args = Map<String, Object?>.from(call.arguments as Map);
        flowCalls.add(args);
        if (args['action'] == 'start') {
          return {
            'phase': 'waiting',
            'flowId': 'f1',
            'url': 'https://accounts.example.test/auth',
          };
        }
        if (args['action'] == 'complete') {
          throw PlatformException(
              code: 'failed', message: 'synthetic failure ${args['code']}');
        }
        return {'ok': true, 'phase': 'succeeded'};
      });
      await tester.pumpWidget(MaterialApp(
        home: EngineSetupPage(
          engine: {
            'instanceId': 'desk',
            'name': 'Studio',
            'driverKind': 'synthetic',
            'localSetup': false,
            'ready': true,
            'hasAuth': true,
            'authenticated': false,
            'cliDefault': 'demo',
          },
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(flowCalls.where((c) => c['action'] == 'start'), hasLength(1));
      final codeFinder = find.byKey(const ValueKey('engine-setup-auth-code'));
      final codeField = tester.widget<TextField>(codeFinder);
      expect(codeField.obscureText, isTrue);
      expect(codeField.autocorrect, isFalse);
      expect(codeField.enableSuggestions, isFalse);
      expect(codeField.enableIMEPersonalizedLearning, isFalse);
      expect(codeField.smartQuotesType, SmartQuotesType.disabled);
      expect(codeField.smartDashesType, SmartDashesType.disabled);
      expect(codeField.keyboardType, TextInputType.visiblePassword);
      expect(codeField.autofillHints, isEmpty);

      await tester.enterText(codeFinder, 'bad code');
      final before = flowCalls.length;
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(flowCalls.where((c) => c['action'] == 'complete'), isEmpty);
      expect(flowCalls.length, before);
      expect(find.text('Spaces and line breaks are not allowed'), findsOneWidget);
      expect(tester.widget<TextField>(codeFinder).controller!.text, 'bad code');

      const syntheticCode = 'SYNTHETIC-CODE-123';
      await tester.enterText(codeFinder, syntheticCode);
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(flowCalls.where((c) => c['action'] == 'complete'), hasLength(1));
      expect(tester.widget<TextField>(codeFinder).controller!.text,
          syntheticCode);
      expect(find.textContaining('Could not check sign-in'), findsOneWidget);
      expect(_visibleTextContaining(syntheticCode), findsNothing);
      expect(find.textContaining('synthetic failure'), findsNothing);
    });
  });
}

Finder _visibleTextContaining(String value) => find.byWidgetPredicate((widget) {
      if (widget is Text) {
        final text = widget.data ?? widget.textSpan?.toPlainText() ?? '';
        return text.contains(value);
      }
      return false;
    });
