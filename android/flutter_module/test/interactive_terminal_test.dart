import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show AiSettingsPage;
import 'package:openmausbot_flutter/engine_setup_page.dart';
import 'package:openmausbot_flutter/interactive_terminal.dart';
import 'package:openmausbot_flutter/cli_terminal_page.dart';
import 'package:xterm/xterm.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');
const cli = MethodChannel('com.openmausbot.android/cli-tools');
const pi = {
  'name': 'pi',
  'driverKind': 'piAgent',
  'cliDefault': 'pi',
  'instanceId': 'pi',
  'ready': false,
  'localSetup': true
};

void main() {
  final sent = <String>[];
  final methods = <String>[];
  final calls = <MethodCall>[];
  late Completer<Uint8List> read;
  setUp(() {
    sent.clear();
    methods.clear();
    calls.clear();
    read = Completer<Uint8List>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      methods.add(call.method);
      if (call.method == 'getAiSettings') {
        return {
          'engines': [pi]
        };
      }
      if (call.method == 'engineSetup') {
        calls.add(call);
        return {'ok': true, 'message': 'pi 1.10.0'};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(cli, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'ptyStart':
          return 'shell-id';
        case 'ptyRead':
          return await read.future;
        case 'ptyInput':
          final data = call.arguments['data'];
          if (data != null) sent.add(utf8.decode(data as Uint8List));
          return null;
        case 'getTerminalState':
          return {'workDirs': []};
        case 'getBundledClis':
        case 'listCliTools':
        case 'terminalHistory':
          return {'items': []};
      }
      return null;
    });
  });
  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, null);
    messenger.setMockMethodCallHandler(cli, null);
  });
  Future<void> show(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: child));
    await tester.pumpAndSettle();
  }

  testWidgets('pi setup remains in Flutter and validates the selected command',
      (tester) async {
    await show(tester, const AiSettingsPage(initialProviderId: 'pi'));
    await tester.tap(find.text('Account and CLI setup'));
    await tester.pumpAndSettle();
    expect(find.byType(EngineSetupPage), findsOneWidget);
    expect(methods, isNot(contains('openAiProviderSetup')));
    expect(find.text('npm install -g @earendil-works/pi-coding-agent'),
        findsOneWidget);
    expect(find.text('Windows'), findsNothing);
    await tester.tap(find.text('Test and save'));
    await tester.pumpAndSettle();
    final args =
        calls.singleWhere((c) => c.method == 'engineSetup').arguments as Map;
    expect(args['cli'], 'pi');
    expect(args['action'], 'probe');
    expect(find.textContaining('Verified and saved'), findsOneWidget);
  });
  testWidgets('a computer provider never suggests local npm installs',
      (tester) async {
    await show(
        tester, EngineSetupPage(engine: {...pi, 'localSetup': false}));
    expect(find.byKey(const ValueKey('provider-npm')), findsNothing);
    expect(find.text('Open terminal'), findsNothing);
  });
  testWidgets(
      'Pi command stays editable until Enter and sends Ctrl C to the live PTY',
      (tester) async {
    await show(tester, const EngineSetupPage(engine: pi));
    await tester.tap(find.byKey(const ValueKey('provider-npm')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.byType(InteractiveTerminal), findsOneWidget);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(sent, ['npm install -g @earendil-works/pi-coding-agent']);
    await tester.tap(find.text('Enter'));
    await tester.pump();
    expect(sent.last, '\r');
    await tester.tap(find.text('Ctrl+C'));
    await tester.pump();
    expect(sent.last, '\x03');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    read.complete(Uint8List(0));
    await tester.pump();
    expect(calls.any((c) => c.method == 'ptyStop'), isTrue);
  });
  testWidgets(
      'npm form rejects pasted shell commands without opening the shell',
      (tester) async {
    await show(tester, const TerminalCliPage());
    await tester.tap(find.byKey(const ValueKey('npm-manager')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'bad; echo 1');
    await tester.tap(find.text('Review command'));
    await tester.pumpAndSettle();
    expect(find.text('Check package name'), findsOneWidget);
    expect(calls.any((c) => c.method == 'ptyStart'), isFalse);
  });
}
