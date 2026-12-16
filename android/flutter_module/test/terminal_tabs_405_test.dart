import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/cli_terminal_page.dart';
import 'package:openmausbot_flutter/interactive_terminal.dart';
import 'package:xterm/xterm.dart';

const _channel = MethodChannel('com.openmausbot.android/cli-tools');
Finder key(String id) => find.byKey(ValueKey(id));

void main() {
  final reads = <String, Completer<Uint8List>>{};
  final inputs = <(String, String)>[];
  final starts = <String>[];
  final stops = <String>[];
  Completer<String>? pending;
  bool fail = false;

  setUp(() {
    reads.clear();
    inputs.clear();
    starts.clear();
    stops.clear();
    pending = null;
    fail = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      final data = call.arguments;
      switch (call.method) {
        case 'ptyStart':
          if (fail) throw PlatformException(code: 'cli_failed');
          final id = 's${starts.length + 1}';
          starts.add(id);
          if (pending != null) return pending!.future;
          return id;
        case 'ptyRead':
          final result = Completer<Uint8List>();
          reads[data['id']] = result;
          return result.future;
        case 'ptyInput':
          if (data['data'] != null) {
            inputs.add(
                (data['id'] as String, utf8.decode(data['data'] as Uint8List)));
          }
          return null;
        case 'ptyStop':
          stops.add(data['id'] as String);
          return null;
        case 'getTerminalState':
          return {
            'workDirs': [
              {
                'id': 'workspace',
                'label': 'Work',
                'path': '/isolated/workspace'
              }
            ]
          };
        case 'getNpmInventory':
          return {
            'items': [
              {
                'scope': 'global',
                'name': 'moze-test',
                'version': '1.0.0',
                'kind': 'js'
              },
              {
                'scope': 'project',
                'name': 'demo-native',
                'version': '2.0.0',
                'kind': 'native'
              },
              {
                'scope': 'project',
                'name': 'demo-external',
                'version': '2.0.0',
                'kind': 'external'
              }
            ]
          };
        case 'getBundledClis':
          return {
            'items': [
              {
                'id': 'codex',
                'label': 'Codex',
                'version': '0.177.3',
                'available': true
              }
            ]
          };
        case 'terminalHistory':
          return {
            'items': [
              {'command': 'demo-a'},
              {'command': 'demo-b'},
              {
                'command': 'npm run test',
                'stdout': 'fixture-output',
                'stderr': 'fixture-error'
              },
              {'command': 'env NPM_TOKEN=fixture-credential'},
              {'command': 'tool --x=hf_fixture-credential'},
              {'command': 'env X=glpat-fixture-credential'},
              {'command': 'env X=npm_fixture-credential'},
              {'command': 'cli --api-key fixture-credential'},
              {'command': 'cli --password="fixture-credential"'},
              {'command': 'tool --au"th"=fixture-credential'},
              {
                'command':
                    'curl -u user:fixture-credential https://example.invalid'
              },
              {'command': 'tool --secret=fixture-credential'},
              {
                'command':
                    'tool https://user:fixture-credential@example.invalid'
              }
            ]
          };
        default:
          return {'items': []};
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  Future<void> show(WidgetTester tester,
      {double scale = 1.0,
      Size size = const Size(360, 780),
      bool direct = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: direct
            ? const InteractiveTerminal(cwd: '/isolated/workspace')
            : const TerminalCliPage()));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await settle(tester);
  }

  testWidgets('resume keeps the selected PTY visible after four tabs',
      (tester) async {
    await show(tester);
    await tap(tester, key('interactive-shell'));
    for (var i = 0; i < 3; i++) {
      await tap(tester, key('pty-add'));
    }
    await tap(tester, key('pty-tab-3'));
    await tester.binding.handlePopRoute();
    await settle(tester);
    reads['s3']!.complete(utf8.encode('finished in background\r\n'));
    await tester.pump();
    await tap(tester, key('interactive-shell'));
    expect(key('pty-tab-3').hitTestable(), findsOneWidget);
    expect(
        tester
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .getText(),
        contains('finished in background'));
    await tap(tester, find.text('Enter'));
    expect(inputs.last, ('s3', '\r'));
    expect(starts, ['s1', 's2', 's3', 's4']);
    expect(stops, isEmpty);
  });

  testWidgets(
      'two independent tabs; pop, resume, rename and close only the confirmed id',
      (tester) async {
    await show(tester);
    await tap(tester, key('interactive-shell'));
    await tap(tester, key('pty-add'));
    expect(starts, ['s1', 's2']);
    await tap(tester, find.text('Enter'));
    expect(inputs, [('s2', '\r')]);
    await tap(tester, key('pty-tab-1'));
    await tap(tester, find.text('Ctrl+C'));
    expect(inputs.last, ('s1', '\x03'));
    await tester.longPress(key('pty-tab-1'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Build');
    await tap(tester, find.text('Save'));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(InteractiveTerminal), findsNothing);
    expect(stops, isEmpty);
    reads['s2']!.complete(utf8.encode('background\r\n'));
    await tester.pump();
    await tap(tester, key('interactive-shell'));
    expect(starts, ['s1', 's2']);
    expect(find.text('Build'), findsOneWidget);
    await tap(tester, key('pty-close'));
    await tap(tester, find.text('Keep open'));
    expect(stops, isEmpty);
    await tap(tester, key('pty-close'));
    await tap(tester, find.text('End session'));
    expect(stops, ['s1']);
    expect(
        tester
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .getText(),
        contains('background'));
    reads['s1']!.complete(utf8.encode('late'));
    await tester.pump();
    expect(stops, ['s1']);
    await tap(tester, find.text('Enter'));
    expect(inputs.last, ('s2', '\r'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'IME preedit stays local; committed Chinese, deletion and modifiers go to this PTY only',
      (tester) async {
    await show(tester, direct: true);
    await tap(tester, find.byTooltip('Keyboard'));
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '  ni',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 2, end: 4)));
    await tester.pump();
    expect(inputs, isEmpty);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '  你', selection: TextSelection.collapsed(offset: 3)));
    await tester.pump();
    expect(inputs, [('s1', '你')]);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: ' ', selection: TextSelection.collapsed(offset: 1)));
    await tester.pump();
    expect(inputs.last.$2, anyOf('\x7f', '\b'));
    await tap(tester, find.text('Ctrl'));
    final terminal =
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    terminal.textInput('a');
    await tester.pump();
    expect(inputs.last, ('s1', '\x01'));
    await tap(tester, find.text('Alt'));
    terminal.textInput('b');
    await tester.pump();
    expect(inputs.last, ('s1', '\x1bb'));
  });

  testWidgets(
      'late start closed before completion stops once and sends nothing',
      (tester) async {
    pending = Completer<String>();
    await show(tester, direct: true);
    await tap(tester, key('pty-close'));
    await tap(tester, find.text('End session'));
    pending!.complete('late');
    await tester.pump();
    expect(stops, ['late']);
    expect(inputs, isEmpty);
  });

  testWidgets(
      'back during a terminal launch preserves handle; failure and retry are visible',
      (tester) async {
    fail = true;
    await show(tester);
    await tap(tester, key('interactive-shell'));
    expect(find.textContaining('Terminal unavailable'), findsOneWidget);
    pending = Completer<String>();
    fail = false;
    await tap(tester, find.text('Restart'));
    await tester.binding.handlePopRoute();
    await settle(tester);
    pending!.complete('s1');
    await tester.pump();
    await tap(tester, key('interactive-shell'));
    expect(starts, ['s1']);
    expect(stops, isEmpty);
    await tap(tester, find.text('Enter'));
    expect(inputs, [('s1', '\r')]);
  });

  testWidgets(
      'bounded to four tabs and supports 200 percent portrait/landscape',
      (tester) async {
    await show(tester, scale: 2.0, size: const Size(320, 700));
    await tap(tester, key('interactive-shell'));
    for (int i = 0; i < 3; i++) {
      await tap(tester, key('pty-add'));
    }
    expect(starts.length, 4);
    expect(tester.widget<IconButton>(key('pty-add')).onPressed, isNull);
    tester.view.physicalSize = const Size(740, 320);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(TerminalView), findsOneWidget);
    await tap(tester, key('pty-options'));
    expect(find.text('Rename tab'), findsOneWidget);
  });

  testWidgets(
      'short viewport shows and switches the actual terminal without entering a command',
      (tester) async {
    await show(tester, direct: true, size: const Size(740, 320));
    await tap(tester, key('pty-add'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    expect(key('pty-tab-1'), findsNothing);
    expect(tester.widget<Text>(key('pty-active-caption')).data,
        contains('Shell 2'));
    await tap(tester, key('pty-options'));
    await tap(tester, key('pty-switch-1'));
    expect(tester.widget<Text>(key('pty-active-caption')).data,
        contains('Shell 1'));
    expect(inputs, isEmpty);
    expect(starts, ['s1', 's2']);
    final terminal =
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    terminal.textInput('q');
    await tester.pump();
    expect(inputs, [('s1', 'q')]);
    expect(stops, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local-only inventory and history search do not run commands',
      (tester) async {
    await show(tester, size: const Size(900, 4200));
    await tap(tester, find.text('Installed npm packages'));
    expect(find.text('moze-test'), findsOneWidget);
    expect(find.textContaining('Requires native support'), findsOneWidget);
    expect(find.textContaining('External interpreter'), findsOneWidget);
    expect(find.text('demo-a'), findsOneWidget);
    expect(find.text('npm run test'), findsOneWidget);
    expect(find.textContaining('fixture-'), findsNothing);
    await tester.enterText(find.byType(TextField).last, 'fixture-');
    await tester.pump();
    expect(find.textContaining('fixture-credential'), findsNothing);
    expect(find.textContaining('fixture-output'), findsNothing);
    expect(find.textContaining('fixture-error'), findsNothing);
    await tester.enterText(find.byType(TextField).last, 'demo-B');
    await tester.pump();
    expect(find.text('demo-a'), findsNothing);
    expect(find.text('demo-b'), findsOneWidget);
    expect(starts, isEmpty);
    expect(inputs, isEmpty);
  });
}

Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 180));
  }
}
