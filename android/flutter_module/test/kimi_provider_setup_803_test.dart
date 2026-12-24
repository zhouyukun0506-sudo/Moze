import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/engine_setup_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const app = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<Map<String, Object?>> setupCalls;
  late bool installed;
  late bool authenticated;
  const curlCommand = 'curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash';

  setUp(() {
    setupCalls = [];
    installed = false;
    authenticated = false;
    messenger.setMockMethodCallHandler(app, (call) async {
      if (call.method == 'engineSetup') {
        final args = Map<String, Object?>.from(call.arguments as Map);
        setupCalls.add(args);
        switch (args['action']) {
          case 'install':
            installed = true;
            return {'ok': true};
          case 'start':
            return {
              'phase': 'waiting',
              'flowId': 'kflow-1',
              'code': 'KIMI-CODE-9',
              'url': 'https://www.kimi.com/code/authorize',
            };
          case 'status':
            authenticated = true;
            installed = true;
            return {'phase': 'succeeded', 'flowId': 'kflow-1'};
          case 'signOut':
            authenticated = false;
            return {'ok': true};
        }
        return {'ok': true};
      }
      if (call.method == 'getAiSettings') {
        return {
          'engines': [
            {
              'instanceId': 'kimi',
              'name': 'Kimi Code',
              'driverKind': 'kimiAgent',
              'cliDefault': 'kimi',
              'ready': installed,
              'authenticated': authenticated,
              'localSetup': false,
              'hasAuth': true,
              'canSignOut': true,
              'install': curlCommand,
              'installMap': {'darwin': curlCommand, 'linux': curlCommand},
              'installServerAvailable': true,
              'npmPackage': '@moonshot-ai/kimi-code',
            }
          ]
        };
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(app, null);
  });

  Future<void> pump(WidgetTester tester, {required bool ready}) async {
    installed = ready;
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: EngineSetupPage(engine: {
      'instanceId': 'kimi',
      'name': 'Kimi Code',
      'driverKind': 'kimiAgent',
      'cliDefault': 'kimi',
      'ready': ready,
      'authenticated': false,
      'localSetup': false,
      'hasAuth': true,
      'canSignOut': true,
      'install': curlCommand,
      'installMap': {'darwin': curlCommand, 'linux': curlCommand},
      'installServerAvailable': true,
      'npmPackage': '@moonshot-ai/kimi-code',
    })));
    await tester.pumpAndSettle();
  }

  testWidgets('Kimi Code shows official curl and npm instructions plus one-click Moze install on a connected workspace',
      (tester) async {
    await pump(tester, ready: false);
    expect(find.text('Kimi Code setup'), findsOneWidget);
    expect(_findCommand(curlCommand), findsOneWidget);
    expect(_findCommand('npm install -g @moonshot-ai/kimi-code'), findsOneWidget);
    expect(find.byKey(const ValueKey('provider-install-in-app')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider-copy-install')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider-npm')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('provider-install-in-app')));
    await tester.pumpAndSettle();
    expect(setupCalls.where((c) => c['action'] == 'install'), hasLength(1));
    expect(find.textContaining('Installed. Sign in below'), findsOneWidget);

    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(setupCalls.where((c) => c['action'] == 'start'), hasLength(1));
    expect(find.text('www.kimi.com'), findsOneWidget);
    expect(find.text('KIMI-CODE-9'), findsNothing);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Sign out'), findsOneWidget);
    expect(find.textContaining('KIMI-CODE-9'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Finder _findCommand(String value) => find.byWidgetPredicate((widget) =>
    (widget is SelectableText && widget.data == value) ||
    (widget is Text && widget.data == value));
