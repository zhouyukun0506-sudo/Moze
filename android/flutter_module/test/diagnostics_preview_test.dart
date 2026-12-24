import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show HelpAboutPage;
import 'package:openmausbot_flutter/widgets/moze_diagnostics_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const platform = SystemChannels.platform;
  final secrets = <String>[
    'sk-synthetic-SECRET-1234567890',
    'synthetic private message body',
    'EvilCorp',
    'PixelSecret',
    '/Users/alice/private/workspace',
    '/storage/emulated/0/Moze/secret',
  ];

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(platform, null);
  });

  test('preview allowlist drops synthetic credentials, bodies, device ids and paths', () {
    final about = <String, Object?>{
      'appVersion': '0.5.5',
      'versionCode': 505,
      'android': '16',
      'sdk': '36',
      'clientType': 'community',
      'serverVersion': '0.1.184',
      'harnessPhase': 'ERROR',
      'harnessPort': 3000,
      'manufacturer': 'EvilCorp',
      'model': 'PixelSecret',
      'workspace': '/Users/alice/private/workspace',
      'address': 'http://192.168.1.50:8801',
      'secret': 'sk-synthetic-SECRET-1234567890',
      'message': 'synthetic private message body',
    };
    final fallback = MozeDiagnosticsPreview.fromMaps(
      about,
      null,
      fallbackPlatform: 'android',
    );
    final text = fallback.previewText((en, zh) => en);
    expect(text, contains('Moze 0.5.5 (505)'));
    expect(text, contains('Android 16'));
    expect(text, contains('Client type: Community'));
    expect(text, contains('Service status: Connected'));
    expect(text, contains('Recent error: Runtime'));
    for (final secret in secrets) {
      expect(text, isNot(contains(secret)));
    }
    expect(text, isNot(contains('192.168.1.50')));

    // Malformed native values are rejected instead of copied into the preview.
    final native = <String, Object?>{
      'appVersion': 'sk-synthetic-SECRET-1234567890',
      'buildNumber': 'synthetic private message body',
      'platform': 'android',
      'osVersion': 'EvilCorp',
      'sdk': '36',
      'clientType': 'EvilCorp',
      'sourceCommit': 'sk-synthetic-SECRET-1234567890',
      'serviceStatus': 'EvilCorp',
      'serverVersion': 'sk-synthetic-SECRET-1234567890',
      'recentErrorCategory': 'synthetic private message body',
    };
    final guarded = MozeDiagnosticsPreview.fromMaps(
      about,
      native,
      fallbackPlatform: 'android',
    );
    final guardedText = guarded.previewText((en, zh) => en);
    expect(guardedText, contains('Moze 0.0.0 (0)'));
    expect(guardedText, contains('Source commit: unavailable'));
    for (final secret in secrets) {
      expect(guardedText, isNot(contains(secret)));
    }
  });

  testWidgets('Help about preview stays local until the user copies diagnostics',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final clipboard = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAboutInfo') {
        return <String, Object?>{
          'appVersion': '0.5.5',
          'versionCode': 505,
          'android': '16',
          'sdk': '36',
          'serverVersion': '0.1.184',
          'harnessPhase': 'ERROR',
          'manufacturer': 'EvilCorp',
          'model': 'PixelSecret',
          'workspace': '/Users/alice/private/workspace',
          'secret': 'sk-synthetic-SECRET-1234567890',
          'message': 'synthetic private message body',
        };
      }
      if (call.method == 'getDiagnosticsPreview') {
        // Simulate an older or compromised bridge returning raw fields too.
        return <String, Object?>{
          'appVersion': '0.5.5',
          'buildNumber': 505,
          'platform': 'android',
          'osVersion': '16',
          'sdk': '36',
          'clientType': 'daily',
          'sourceCommit': '48977be',
          'serviceStatus': 'not_answering',
          'serverVersion': '0.1.184',
          'recentErrorCategory': 'network',
          'message': 'synthetic private message body',
          'credential': 'sk-synthetic-SECRET-1234567890',
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: HelpAboutPage()));
    await tester.pumpAndSettle();
    expect(clipboard, isEmpty);
    final previewTitle = find.text('Redacted diagnostics preview');
    await tester.scrollUntilVisible(previewTitle, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(previewTitle, findsOneWidget);
    final preview = tester
        .widget<SelectableText>(find.byKey(const ValueKey('diagnostics-preview')))
        .data!;
    expect(preview, contains('Moze 0.5.5 (505)'));
    expect(preview, contains('48977be'));
    expect(preview, contains('Not answering'));
    expect(preview, contains('Network'));
    for (final secret in secrets) {
      expect(preview, isNot(contains(secret)));
    }
    expect(find.textContaining('synthetic private message'), findsNothing);
    expect(clipboard, isEmpty);

    final copy = find.byKey(const ValueKey('diagnostics-copy'));
    await tester.scrollUntilVisible(copy, 120,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(clipboard, hasLength(1));
    for (final secret in secrets) {
      expect(clipboard.single, isNot(contains(secret)));
    }
    expect(find.text('Copied'), findsOneWidget);
  });
}
