import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:openmausbot_flutter/local_llm_page.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');
const board = MethodChannel('com.openmausbot.android/moze-board');

List<Map<String, Object?>> _models() => [
      {
        'path': '/models/human-friend.gguf',
        'name': 'human-friend.gguf',
        'sizeGb': 2.51,
        'location': 'app_external',
        'deletable': true,
      },
    ];

Object? _clone(Object? value) {
  if (value is Map) {
    return {
      for (final entry in value.entries) '${entry.key}': _clone(entry.value),
    };
  }
  if (value is List) return [for (final item in value) _clone(item)];
  return value;
}

class _Host {
  _Host({
    Map<String, Object?>? config,
    Map<String, Object?>? status,
    Map<String, Object?>? health,
  })  : config = {..._baseConfig, ...?config},
        status = {..._baseStatus, 'models': _models(), ...?status},
        health = {..._baseHealth, ...?health};

  static const _baseConfig = <String, Object?>{
    'mode': 'both',
    'endpoint': 'http://127.0.0.1:8891/v1',
    'model': 'human-friend-q35-4b',
    'autoHumanize': true,
    'preserveCodeAndLinks': true,
    'streamHumanize': true,
    'ctxSize': 8192,
    'humanizerContextTurns': 6,
    'delegateTasks': false,
    'workerInstanceId': '',
    'workerModel': '',
  };
  static const _baseStatus = <String, Object?>{
    'supported': true,
    'state': 'stopped',
    'ctxSize': 8192,
    'lastError': null,
  };
  static const _baseHealth = <String, Object?>{
    'reachable': false,
    'status': 'offline',
    'models': <String>[],
  };

  Map<String, Object?> config;
  Map<String, Object?> status;
  Map<String, Object?> health;
  bool stopThrows = false;
  bool statusThrows = false;
  Map<String, Object?>? startResult;
  Map<String, Object?>? stopResult;
  final frontendCalls = <String>[];
  final boardCalls = <(String, Map<String, Object?>)>[];
  final events = <String>[];

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      frontendCalls.add(call.method);
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'label': 'Phone'};
        case 'localLlmStatus':
          if (statusThrows) {
            throw PlatformException(
                code: 'status_failed', message: 'status failed');
          }
          return _clone(status);
        case 'localLlmStart':
          events.add('start');
          final next = startResult ??
              {
                'supported': true,
                'state': 'ready',
                'pid': 4242,
                'ctxSize': args['ctxSize'] ?? 8192,
                'activeModelName': 'human-friend.gguf',
                'activeModelPath': '/models/human-friend.gguf',
                'lastError': null,
              };
          status = {...status, ...next, 'models': _models()};
          health = {...health, 'reachable': true, 'status': 'ok'};
          return _clone(status);
        case 'localLlmStop':
          events.add('stop');
          if (stopThrows) {
            throw PlatformException(
                code: 'stop_failed', message: 'stop failed');
          }
          final next = stopResult ??
              {
                'supported': true,
                'state': 'stopped',
                'pid': null,
                'lastError': null,
              };
          status = {...status, ...next, 'models': _models()};
          if (next['state'] == 'stopped') {
            health = {...health, 'reachable': false, 'status': 'offline'};
          }
          return _clone(status);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(board, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      boardCalls.add((call.method, args));
      switch (call.method) {
        case 'localLlmConfig':
          return {
            'config': _clone(config),
            'health': _clone(health),
            'autoWorker': null,
            'worker': null,
            'availableWorkers': <Object?>[],
          };
        case 'localLlmSaveConfig':
          final payload = Map<String, Object?>.from(
              (args['payload'] as Map?) ?? const <String, Object?>{});
          events.add('save:${payload.keys.join(',')}');
          config = {...config, ...payload};
          return {
            'config': _clone(config),
            'health': _clone(health),
            'autoWorker': null,
            'worker': null,
            'availableWorkers': <Object?>[],
          };
      }
      return null;
    });
  }

  void uninstall() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, null);
    messenger.setMockMethodCallHandler(board, null);
  }
}

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(const MaterialApp(home: LocalLlmPage()));
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

Future<void> _revealUp(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    -180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

Finder _promptField(String text) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.controller?.text == text);

void main() {
  testWidgets(
      'switching mode to Off saves config, stops a managed engine, and refreshes status',
      (tester) async {
    final host = _Host(
      status: {
        'state': 'ready',
        'pid': 4242,
        'ctxSize': 8192,
        'activeModelName': 'human-friend.gguf',
        'activeModelPath': '/models/human-friend.gguf',
        'lastError': null,
      },
      health: {
        'reachable': true,
        'status': 'ok',
        'models': ['human-friend-q35-4b'],
      },
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('Stop Engine'), findsOneWidget);
    final statusBefore =
        host.frontendCalls.where((method) => method == 'localLlmStatus').length;

    await _reveal(tester, find.text('Off'));
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();

    final saves = host.boardCalls
        .where((call) => call.$1 == 'localLlmSaveConfig')
        .map((call) => call.$2['payload'])
        .toList();
    expect(saves, [
      {'mode': 'off'},
    ]);
    expect(host.config['mode'], 'off');
    expect(host.events, ['save:mode', 'stop']);
    expect(
        host.frontendCalls.where((method) => method == 'localLlmStop').length,
        1);
    expect(
        host.frontendCalls.where((method) => method == 'localLlmStatus').length,
        statusBefore + 1);
    await _revealUp(tester, find.text('Import .gguf'));
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Start Engine'), findsOneWidget);
    expect(find.text('Running'), findsNothing);
  });

  testWidgets(
      'mode Off still saves config when stopping the managed engine fails',
      (tester) async {
    final host = _Host(
      status: {
        'state': 'ready',
        'pid': 4242,
        'ctxSize': 8192,
        'activeModelName': 'human-friend.gguf',
        'activeModelPath': '/models/human-friend.gguf',
      },
      health: {
        'reachable': true,
        'status': 'ok',
        'models': ['human-friend-q35-4b'],
      },
    );
    host.stopThrows = true;
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);

    await _reveal(tester, find.text('Off'));
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();

    expect(host.config['mode'], 'off');
    expect(host.events, ['save:mode', 'stop']);
    expect(find.textContaining('could not be stopped automatically'),
        findsOneWidget);
    await _revealUp(tester, find.text('Import .gguf'));
    expect(find.text('Running'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'external service on 8891 is shown as external/unknown and never stopped as managed',
      (tester) async {
    final host = _Host(
      status: {
        'state': 'ready',
        'pid': null,
        'ctxSize': 8192,
        'activeModelName': 'human-friend.gguf',
        'activeModelPath': '/models/human-friend.gguf',
      },
      health: {
        'reachable': true,
        'status': 'ok',
        'models': ['external-model'],
      },
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);

    expect(find.text('External / unknown'), findsOneWidget);
    expect(find.text('Running'), findsNothing);
    expect(find.text('Stopped'), findsNothing);
    expect(find.text('Stop Engine'), findsNothing);
    expect(find.text('Start Engine'), findsOneWidget);
    expect(find.byKey(const ValueKey('local-engine-external-hint')),
        findsOneWidget);
    expect(
        find.textContaining(
            'not running as a process managed by this app'),
        findsOneWidget);
    // A reachable foreign endpoint must not get the bundled-runner KV tags.
    expect(find.text('KV Q8'), findsNothing);

    await tester.tap(find.text('Start Engine'));
    await tester.pumpAndSettle();
    expect(host.frontendCalls, contains('localLlmStart'));
    expect(host.frontendCalls, isNot(contains('localLlmStop')));
    expect(host.events, ['start']);
  });

  testWidgets(
      'reachable health with a stopped local status is external/unknown and Off does not stop it',
      (tester) async {
    final host = _Host(
      status: {'state': 'stopped', 'pid': null},
      health: {
        'reachable': true,
        'status': 'ok',
        'models': ['external-model'],
      },
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);

    expect(find.text('External / unknown'), findsOneWidget);
    expect(find.text('Stopped'), findsNothing);
    expect(find.text('Start Engine'), findsOneWidget);
    expect(find.byKey(const ValueKey('local-engine-external-hint')),
        findsOneWidget);

    await _reveal(tester, find.text('Off'));
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    expect(host.config['mode'], 'off');
    expect(host.events, ['save:mode']);
    expect(host.frontendCalls, isNot(contains('localLlmStop')));
    await _revealUp(tester, find.text('Import .gguf'));
    expect(find.text('External / unknown'), findsOneWidget);
  });

  testWidgets('managed running engine stops through localLlmStop',
      (tester) async {
    final host = _Host(
      status: {
        'state': 'ready',
        'pid': 4242,
        'ctxSize': 8192,
        'activeModelName': 'human-friend.gguf',
        'activeModelPath': '/models/human-friend.gguf',
      },
      health: {
        'reachable': true,
        'status': 'ok',
        'models': ['human-friend-q35-4b'],
      },
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);
    expect(find.text('Running'), findsOneWidget);

    await tester.tap(find.text('Stop Engine'));
    await tester.pumpAndSettle();
    expect(host.events, ['stop']);
    expect(host.frontendCalls, contains('localLlmStop'));
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Start Engine'), findsOneWidget);
    expect(find.text('Local model stopped.'), findsOneWidget);
  });

  testWidgets(
      'unsaved humanizer prompt survives refresh and dirty clears after save and reset',
      (tester) async {
    final host = _Host(config: {'humanizerPrompt': 'server prompt v1'});
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);

    await _reveal(tester, find.text('Humanizer instruction'));
    await tester.tap(find.text('Humanizer instruction'));
    await tester.pumpAndSettle();
    expect(_promptField('server prompt v1'), findsOneWidget);

    await tester.enterText(_promptField('server prompt v1'), 'my unsaved prompt');
    await tester.pump();
    expect(_promptField('my unsaved prompt'), findsOneWidget);

    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(_promptField('my unsaved prompt'), findsOneWidget);
    expect(_promptField('server prompt v1'), findsNothing);
    expect(host.config['humanizerPrompt'], 'server prompt v1');

    final save = find.widgetWithText(FilledButton, 'Save');
    await _reveal(tester, save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(host.config['humanizerPrompt'], 'my unsaved prompt');
    expect(
      host.boardCalls
          .lastWhere((call) => call.$1 == 'localLlmSaveConfig')
          .$2['payload'],
      {'humanizerPrompt': 'my unsaved prompt'},
    );

    // Save cleared dirty, so a later server-side prompt refreshes the editor.
    host.config['humanizerPrompt'] = 'server prompt v2';
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(_promptField('server prompt v2'), findsOneWidget);

    // Unsaved edits survive refresh again; Reset saves the default and clears dirty.
    await tester.enterText(_promptField('server prompt v2'), 'another edit');
    await tester.pump();
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(_promptField('another edit'), findsOneWidget);

    final reset = find.text('Reset');
    await _reveal(tester, reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect('${host.config['humanizerPrompt']}'.startsWith('下面是一段AI写的话'),
        isTrue);
    host.config['humanizerPrompt'] = 'server prompt v3';
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(_promptField('server prompt v3'), findsOneWidget);
  });

  testWidgets(
      'public HTTPS endpoint toggle is off and disabled for older servers and saves when supported',
      (tester) async {
    final legacy = _Host();
    legacy.install();
    addTearDown(legacy.uninstall);
    await _pump(tester);
    final tileFinder =
        find.byKey(const ValueKey('local-llm-allow-remote-endpoint'));
    await _reveal(tester, tileFinder);
    expect(find.text('Allow public HTTPS endpoint'), findsOneWidget);
    expect(
        find.textContaining('prompts, chat history and notes may leave this device'),
        findsOneWidget);
    var tile = tester.widget<SwitchListTile>(tileFinder);
    expect(tile.value, isFalse);
    expect(tile.onChanged, isNull);
    await tester.tap(tileFinder);
    await tester.pumpAndSettle();
    expect(
      legacy.boardCalls.where((call) => call.$1 == 'localLlmSaveConfig'),
      isEmpty,
    );
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();

    final modern = _Host(config: {'allowRemoteEndpoint': false});
    modern.install();
    addTearDown(modern.uninstall);
    await _pump(tester);
    final modernTile =
        find.byKey(const ValueKey('local-llm-allow-remote-endpoint'));
    await _reveal(tester, modernTile);
    tile = tester.widget<SwitchListTile>(modernTile);
    expect(tile.value, isFalse);
    expect(tile.onChanged, isNotNull);
    expect(
        find.textContaining('prompts, chat history and notes may leave this device'),
        findsOneWidget);

    await tester.tap(modernTile);
    await tester.pumpAndSettle();
    expect(modern.config['allowRemoteEndpoint'], isTrue);
    expect(
      modern.boardCalls
          .lastWhere((call) => call.$1 == 'localLlmSaveConfig')
          .$2['payload'],
      {'allowRemoteEndpoint': true},
    );
    tile = tester.widget<SwitchListTile>(modernTile);
    expect(tile.value, isTrue);

    await tester.tap(modernTile);
    await tester.pumpAndSettle();
    expect(modern.config['allowRemoteEndpoint'], isFalse);
    expect(
      modern.boardCalls
          .lastWhere((call) => call.$1 == 'localLlmSaveConfig')
          .$2['payload'],
      {'allowRemoteEndpoint': false},
    );
    tile = tester.widget<SwitchListTile>(modernTile);
    expect(tile.value, isFalse);
  });

  testWidgets('public BYO profile only offers explicit service and model configuration',
      (tester) async {
    final host = _Host(
      config: {'mode': 'off', 'externalConfigured': false},
      status: {
        'supported': false, 'managed': false, 'byoOnly': true,
        'state': 'needs_configuration', 'models': _models(),
      },
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);
    expect(find.byKey(const ValueKey('local-model-byo')), findsOneWidget);
    expect(find.text('Configuration required'), findsOneWidget);
    expect(find.text('Import .gguf'), findsNothing);
    expect(find.text('Start Engine'), findsNothing);
    final url = find.byKey(const ValueKey('local-model-byo-endpoint'));
    final model = find.byKey(const ValueKey('local-model-byo-id'));
    final save = find.byKey(const ValueKey('local-model-byo-save'));
    await Scrollable.ensureVisible(tester.element(save), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(save.hitTestable());
    await tester.pumpAndSettle();
    expect(host.events, isEmpty);
    await tester.enterText(url, 'http://127.0.0.1:8892/v1');
    await tester.enterText(model, 'fixture-model-id');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(save), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(save.hitTestable());
    await tester.pumpAndSettle();
    // External services require explicit confirmation before anything is saved.
    expect(host.events, isEmpty);
    expect(find.byKey(const ValueKey('external-consent-confirm')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('http://127.0.0.1:8892/v1'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('recent conversation turns'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('external-consent-confirm')));
    await tester.pumpAndSettle();
    expect(host.config, containsPair('model', 'fixture-model-id'));
    expect(host.config['externalConsent'], {
      'endpoint': 'http://127.0.0.1:8892/v1',
      'contextTurns': 6,
      'autoHumanize': true,
    });
    expect(host.config, containsPair('endpoint', 'http://127.0.0.1:8892/v1'));
    expect(host.config, containsPair('externalConfigured', true));
    expect(host.config['mode'], 'off');
    expect(host.frontendCalls, isNot(contains('localLlmStart')));
    expect(host.frontendCalls, isNot(contains('localLlmImportModel')));
    expect(tester.takeException(), isNull);
  });

  for (final (reason, title, fieldKey, fixLabel) in [
    ('model_missing', 'Service online, model missing', 'local-model-byo-id', 'Fix model ID'),
    ('tls_untrusted', 'Certificate not trusted', 'local-model-byo-endpoint', 'Review HTTPS address'),
    ('auth_failed', 'Authorization rejected', 'local-model-byo-endpoint', 'Review authorization'),
    ('connect_failed', 'Cannot reach the service', 'local-model-byo-endpoint', 'Check service URL'),
  ]) {
    testWidgets('self-check reports $reason and points to the fix field', (tester) async {
      final host = _Host(
        config: {
          'mode': 'off',
          'endpoint': 'http://127.0.0.1:8892/v1',
          'model': 'fixture-model',
          'externalConfigured': true,
        },
        status: {
          'supported': false,
          'managed': false,
          'byoOnly': true,
          'state': 'needs_configuration',
        },
        health: {'reachable': false, 'status': 'offline', 'reason': reason, 'models': []},
      );
      host.install();
      addTearDown(host.uninstall);
      await _pump(tester);
      expect(find.text(title), findsOneWidget);
      expect(find.byKey(const ValueKey('local-model-self-check')), findsOneWidget);
      final fix = find.byKey(const ValueKey('local-model-self-check-fix'));
      await _reveal(tester, fix);
      expect(
        find.descendant(of: fix, matching: find.text(fixLabel)),
        findsOneWidget,
      );
      await tester.tap(fix);
      await tester.pumpAndSettle();
      final field = find.byKey(ValueKey(fieldKey));
      await _reveal(tester, field);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(host.boardCalls.where((call) => call.$1 == 'localLlmHumanize'), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('self-check passes for a reachable model and recheck only reads status and catalog', (tester) async {
    final host = _Host(
      config: {
        'mode': 'off',
        'endpoint': 'http://127.0.0.1:8892/v1',
        'model': 'fixture-model',
        'externalConfigured': true,
      },
      status: {'supported': false, 'managed': false, 'byoOnly': true, 'state': 'needs_configuration'},
      health: {'reachable': true, 'status': 'ok', 'reason': 'ok', 'models': ['fixture-model']},
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);
    expect(find.text('Self-check passed'), findsOneWidget);
    expect(find.byKey(const ValueKey('local-model-self-check-fix')), findsNothing);
    final recheck = find.byKey(const ValueKey('local-model-self-check-recheck'));
    await _reveal(tester, recheck);
    final before = host.boardCalls.where((call) => call.$1 == 'localLlmConfig').length;
    await tester.tap(recheck);
    await tester.pumpAndSettle();
    expect(host.boardCalls.where((call) => call.$1 == 'localLlmConfig').length, greaterThan(before));
    expect(host.boardCalls.where((call) => call.$1 == 'localLlmHumanize'), isEmpty);
  });

  testWidgets('daily self-check fix starts the local engine without sending content', (tester) async {
    final host = _Host(
      status: {'supported': true, 'state': 'stopped', 'ctxSize': 8192, 'lastError': null},
      health: {'reachable': false, 'status': 'offline', 'reason': 'connect_failed', 'models': []},
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);
    expect(find.text('Cannot reach the service'), findsOneWidget);
    final fix = find.byKey(const ValueKey('local-model-self-check-fix'));
    await _reveal(tester, fix);
    expect(find.descendant(of: fix, matching: find.text('Start engine now')), findsOneWidget);
    await tester.tap(fix);
    await tester.pumpAndSettle();
    expect(host.frontendCalls, contains('localLlmStart'));
    expect(host.boardCalls.where((call) => call.$1 == 'localLlmHumanize'), isEmpty);
    final recipient = find.byKey(const ValueKey('local-model-recipient'));
    await _revealUp(tester, recipient);
    expect(find.textContaining('Data recipient: this phone’s local engine'), findsOneWidget);
    expect(find.byKey(const ValueKey('local-model-external-consent')), findsNothing);
  });

  testWidgets('external humanizer shows recipient and asks before auto mode or widening context', (tester) async {
    final host = _Host(
      config: {
        'endpoint': 'https://models.example.test/v1',
        'model': 'remote-model',
        'mode': 'both',
        'autoHumanize': false,
        'humanizerContextTurns': 4,
        'allowRemoteEndpoint': true,
      },
      status: {'supported': true, 'state': 'stopped', 'ctxSize': 8192, 'lastError': null},
      health: {'reachable': true, 'status': 'ok', 'reason': 'ok', 'models': ['remote-model']},
    );
    host.install();
    addTearDown(host.uninstall);
    await _pump(tester);

    final recipient = find.byKey(const ValueKey('local-model-recipient'));
    await _reveal(tester, recipient);
    expect(find.textContaining('https://models.example.test/v1'), findsWidgets);
    expect(find.textContaining('bot reply being rewritten plus up to 4 recent conversation turns'),
        findsOneWidget);
    expect(find.text('Confirmation required'), findsOneWidget);

    final review = find.byKey(const ValueKey('local-model-external-consent'));
    await _reveal(tester, review);
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('external-consent-confirm')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('bot reply being rewritten'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('external-consent-cancel')));
    await tester.pumpAndSettle();
    expect(host.boardCalls.where((call) => call.$1 == 'localLlmSaveConfig'), isEmpty);

    await tester.tap(review);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('external-consent-confirm')));
    await tester.pumpAndSettle();
    expect(host.config['externalConsent'], {
      'endpoint': 'https://models.example.test/v1',
      'contextTurns': 4,
      'autoHumanize': false,
    });
    expect(find.text('Confirmed'), findsOneWidget);

    final autoSwitch = find.byKey(const ValueKey('local-llm-auto-humanize'));
    await _reveal(tester, autoSwitch);
    await tester.tap(autoSwitch);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('external-consent-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('external-consent-confirm')));
    await tester.pumpAndSettle();
    expect(host.config['autoHumanize'], isTrue);
    expect(host.config['externalConsent'], containsPair('autoHumanize', true));

    final tenTurns = find.byKey(const ValueKey('local-llm-context-10'));
    await _reveal(tester, tenTurns);
    await tester.tap(tenTurns);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('external-consent-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('external-consent-cancel')));
    await tester.pumpAndSettle();
    expect(host.config['humanizerContextTurns'], 4);
    await tester.tap(tenTurns);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('external-consent-confirm')));
    await tester.pumpAndSettle();
    expect(host.config['humanizerContextTurns'], 10);
    expect(host.config['externalConsent'], containsPair('contextTurns', 10));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 dp and 200% text keeps self-check and recipient cards readable', (tester) async {
    tester.view.physicalSize = const Size(320, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = _Host(
      config: {
        'mode': 'off',
        'endpoint': 'https://models.example.test/v1',
        'model': 'remote-model',
        'externalConfigured': true,
        'autoHumanize': true,
      },
      status: {
        'supported': false,
        'managed': false,
        'byoOnly': true,
        'state': 'needs_configuration',
      },
      health: {
        'reachable': false,
        'status': 'offline',
        'reason': 'tls_untrusted',
        'models': [],
      },
    );
    host.install();
    addTearDown(host.uninstall);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: const LocalLlmPage(),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _reveal(tester, find.byKey(const ValueKey('local-model-self-check')));
    expect(find.text('Certificate not trusted'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _reveal(tester, find.byKey(const ValueKey('local-model-recipient')));
    expect(find.text('External humanizer service'), findsOneWidget);
    await _revealUp(tester, find.byKey(const ValueKey('local-model-byo-save')));
    expect(tester.takeException(), isNull);
  });
}
