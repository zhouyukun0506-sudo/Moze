import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_model_settings.dart';
import 'package:openmausbot_flutter/main.dart' show AiSettingsPage;
import 'package:openmausbot_flutter/engine_setup_page.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _engine = <String, Object?>{
  'instanceId': 'desk',
  'name': 'Studio',
  'ready': true,
  'driverKind': 'synthetic',
  'authenticated': true,
  'isCli': true,
  'effortLevels': ['provider-effort'],
  'options': [
    {
      'id': 'focus',
      'label': 'Focused',
      'contextWindow': 8192,
      'effortLevels': ['deep', 'fast']
    },
    {'id': 'short', 'label': 'Brief', 'effortLevels': []},
    {
      'id': 'variant',
      'label': 'Variant',
      'variants': [
        {'id': 'v1', 'label': 'Creative'}
      ]
    },
  ],
};
const _default = <String, Object?>{
  'defaultModel': 'short',
  'defaultInstanceId': 'desk'
};
Future<Object?> Function(MethodCall)? onEngineSetupMock;

void main() {
  test('catalog overrides, scope and portable configs are strict', () {
    final rows = MozeModelOffer.list([
      {
        ..._engine,
        'key': 'should-never-export',
        'url': 'https://bad.invalid',
        'secret': 'x'
      },
      {..._engine, 'instanceId': 'alternate', 'ready': false},
    ]);
    expect(rows.first.contextWindow, 8192);
    expect(rows.first.efforts.keys, ['deep', 'fast']);
    expect(rows[1].efforts, isEmpty);
    expect(rows[2].variants, {'v1': 'Creative'});
    expect(rows.first.ref.key, isNot(rows[3].ref.key));
    expect(rows.last.ready, isFalse);
    expect(rows.first.matches('Studio focus'), isTrue);
    const ref = MozeModelRef('desk', 'focus', effort: 'deep');
    final raw = MozeProviderPreset.export(rows.first, ref);
    expect(jsonDecode(raw), {
      'format': 'moze.provider.v1',
      'driver': 'synthetic',
      'instanceId': 'desk',
      'model': 'focus',
      'effort': 'deep'
    });
    expect(MozeProviderPreset.parse(raw, rows), ref);
    for (final fields in <Map<String, Object?>>[
      {'apiKey': 'fake'},
      {'url': 'https://bad.invalid'},
      {'model': 'new'},
      {'driver': 'different'},
      {'instanceId': 'alternate'},
      {'effort': 'other'},
      {'effort': 'deep', 'variant': 'v1'},
      {'model': 'short'},
      {'token': null},
    ]) {
      final tampered = jsonEncode({...jsonDecode(raw) as Map, ...fields});
      expect(() => MozeProviderPreset.parse(tampered, rows),
          throwsFormatException);
    }
    for (final input in ['{}', 'not json', ' ' * 5000]) {
      expect(
          () => MozeProviderPreset.parse(input, rows), throwsFormatException);
    }
    for (final id in [
      'sk-synthetic-credential',
      'org:sk-test-mo-ze',
      'org+hf_synthetic',
      'glpat-synthetic',
      'gho_synthetic',
      'npm_synthetic',
      'token-value',
      'https://test.invalid',
      'value?key=abc',
      'abc@domain.test'
    ]) {
      final model = MozeModelOffer(_engine, {'id': id});
      if (id == 'org:sk-test-mo-ze') expect(model.name, '•••');
      expect(() => MozeProviderPreset.export(model, model.ref),
          throwsFormatException);
    }
  });
  late Map<String, Object?> active, settings, shelf, bot;
  late List<MethodCall> writes;
  late List<String> calls;
  Completer<void>? writeGate;
  bool offline = false, reject = false, echo = true;
  setUp(() {
    onEngineSetupMock = null;
    active = {'mode': 'local'};
    settings = {
      ..._default,
      'engines': [_engine]
    };
    shelf = {};
    writes = [];
    calls = [];
    writeGate = null;
    offline = false;
    reject = false;
    echo = true;
    bot = {
      'id': 'agent1',
      'name': 'Jade',
      'mainThreadId': 'main-a',
      'modelSelection': {'instanceId': 'desk', 'model': 'short'}
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_native, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'engineSetup':
          final hook = onEngineSetupMock;
          if (hook != null) return hook(call);
          throw StateError('Unexpected engineSetup');
        case 'getActiveWorkspace':
          return active;
        case 'getAiSettings':
          if (offline)
            throw PlatformException(
                code: 'offline', message: 'secret-not-for-display');
          return settings;
        case 'getWidgetState':
          return shelf;
        case 'saveWidgetState':
          expect(call.arguments['key'], startsWith('moze_model_shelf_v1_'));
          shelf = Map<String, Object?>.from(call.arguments['state'] as Map);
          return shelf;
        case 'saveDefaultModel':
          writes.add(call);
          if (writeGate != null) await writeGate!.future;
          if (reject)
            throw PlatformException(
                code: 'rejected', message: 'secret-not-for-display');
          if (echo) {
            settings = {
              ...settings,
              'defaultInstanceId': call.arguments['instanceId'],
              'defaultModel': call.arguments['model'],
              'defaultEffort': call.arguments['effort'],
              'defaultVariant': call.arguments['variant']
            };
          }
          return null;
        case 'getHomeSnapshot':
          return {
            'bots': [bot]
          };
        case 'getBotEditData':
          return bot;
        case 'patchBotDetails':
          writes.add(call);
          bot = {
            ...bot,
            'modelSelection': call.arguments['fields']['modelSelection']
          };
          return true;
        case 'getProviderKeyPool':
          return {
            'provider': {
              'strategy': 'failover',
              'keys': [
                {
                  'id': 'opaque',
                  'label': 'secret-not-for-display',
                  'maskedKey': 'secret-not-for-display'
                }
              ]
            }
          };
        case 'saveIuiFrequency':
          return true;
        default:
          throw StateError('Unexpected channel: ${call.method}');
      }
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_native, null));
  Future<void> show(WidgetTester tester,
      {double scale = 1,
      Size size = const Size(390, 844),
      bool dark = false,
      bool mac = false,
      String? provider}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        theme: mac
            ? ThemeData(platform: TargetPlatform.macOS)
            : dark
                ? ThemeData.dark()
                : ThemeData.light(),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: AiSettingsPage(initialProviderId: provider)));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  final apply = find.byKey(const ValueKey('model-apply'));
  final focus = find.text('Focused');
  testWidgets(
      'search, model-level depth and readback, recent and favorites survive reload',
      (t) async {
    await show(t);
    await t.enterText(find.byType(TextField), 'focused');
    await t.pumpAndSettle();
    expect(find.text('Brief'), findsNothing);
    await tap(t, find.byTooltip('Favorite'));
    expect(shelf['favorites'], [
      jsonEncode(['desk', 'focus'])
    ]);
    await tap(t, focus);
    expect(find.text('provider-effort'), findsNothing);
    expect(find.text('Context: 8,192 tokens'), findsOneWidget);
    await tap(t, find.text('deep'));
    expect(writes, isEmpty);
    await tap(t, apply);
    expect(writes.single.arguments,
        {'instanceId': 'desk', 'model': 'focus', 'effort': 'deep'});
    expect(find.text('Focused · Studio · deep'), findsOneWidget);
    expect(shelf['recent'], [
      jsonEncode(['desk', 'focus'])
    ]);
    await t.pumpWidget(const SizedBox.shrink());
    await show(t);
    await tap(t, find.byKey(const ValueKey('models-saved')));
    expect(focus, findsOneWidget);
    expect(find.text('Brief'), findsNothing);
    await tap(t, find.byKey(const ValueKey('models-recent')));
    expect(focus, findsOneWidget);
    expect(find.text('Brief'), findsNothing);
  });
  testWidgets('unavailable or expired models are not silently replaced',
      (t) async {
    settings = {
      ...settings,
      'engines': [
        {..._engine, 'authenticated': false}
      ]
    };
    await show(t);
    expect(find.textContaining('Sign-in required'), findsOneWidget);
    expect(find.textContaining('Saved model or reasoning'), findsOneWidget);
    await tap(t, focus);
    expect(t.widget<FilledButton>(apply).onPressed, isNull);
    expect(writes, isEmpty);
  });
  testWidgets('catalog removal between open and confirm aborts stale apply',
      (t) async {
    await show(t);
    await tap(t, focus);
    settings = {
      ...settings,
      'engines': [
        {..._engine, 'options': []}
      ]
    };
    await tap(t, apply);
    expect(writes, isEmpty);
    expect(focus, findsNothing);
    expect(find.textContaining('Saved model or reasoning'), findsOneWidget);
  });
  testWidgets(
      'server rejection, non-echo and offline never impersonate success',
      (t) async {
    await show(t);
    reject = true;
    await tap(t, focus);
    await tap(t, apply);
    expect(writes, hasLength(1));
    expect(find.text('Brief · Studio'), findsOneWidget);
    expect(find.textContaining('secret-not-for-display'), findsNothing);
    expect(find.textContaining('Awaiting confirmation'), findsOneWidget);
    reject = false;
    echo = false;
    await tap(t, focus);
    await tap(t, apply);
    expect(writes, hasLength(2));
    expect(find.text('Brief · Studio'), findsOneWidget);
    expect(find.textContaining('Awaiting confirmation'), findsOneWidget);
    expect(shelf, isEmpty);
    offline = true;
    await tap(t, find.byTooltip('Refresh'));
    expect(find.textContaining('Catalog unavailable'), findsOneWidget);
    expect(find.textContaining('secret-not-for-display'), findsNothing);
  });
  testWidgets(
      'paired catalog never opens local provider, keys, import or default editor',
      (t) async {
    active = {'mode': 'mac', 'connected': true, 'id': 'synthetic-host'};
    settings = {
      ...settings,
      'engines': [
        {..._engine, 'keyLabel': 'API', 'keyConfigured': true}
      ]
    };
    await show(t, provider: 'desk', size: const Size(390, 844));
    expect(find.textContaining('Mac catalog'), findsOneWidget);
    expect(find.text('Brief · Studio'), findsNothing);
    expect(find.text('Replace API key'), findsNothing);
    await tap(t, find.byKey(const ValueKey('model-target')));
    await tap(t, find.byKey(const ValueKey('provider-desk')));
    expect(calls, isNot(contains('getProviderKeyPool')));
    expect(calls, isNot(contains('getHomeSnapshot')));
    await tap(t, focus);
    expect(t.widget<FilledButton>(apply).onPressed, isNull);
    await tap(t, find.text('Cancel'));
    await tap(t, find.byKey(const ValueKey('model-more')));
    for (final name in [
      'Local models',
      'Intelligence UI',
      'Preview clipboard preset',
      'Copy provider preset'
    ]) {
      final item = find.ancestor(
          of: find.text(name),
          matching: find.byWidgetPredicate((w) => w is PopupMenuItem));
      expect(t.widget<PopupMenuItem>(item).enabled, isFalse);
    }
    expect(writes, isEmpty);
    expect(shelf, isEmpty);
  });
  testWidgets('Cmd F from initial focus and Escape respect the active layer',
      (t) async {
    await show(t, size: const Size(560, 420), mac: true);
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    final search = find.byType(TextField);
    expect(t.widget<TextField>(search).focusNode?.hasFocus, isTrue);
    await t.enterText(search, 'focused');
    await t.pumpAndSettle();
    await tap(t, focus);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(apply, findsNothing);
    expect(t.widget<TextField>(search).controller?.text, 'focused');
    expect(writes, isEmpty);
  });
  testWidgets(
      'clipboard preview only mutates the local selection after confirmation',
      (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var data = '';
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': data};
      if (call.method == 'Clipboard.setData')
        data = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await show(t);
    await tap(t, focus);
    await tap(t, find.text('fast'));
    await tap(t, find.byTooltip('Copy model preset'));
    expect(jsonDecode(data), {
      'format': 'moze.provider.v1',
      'driver': 'synthetic',
      'instanceId': 'desk',
      'model': 'focus',
      'effort': 'fast'
    });
    await tap(t, find.text('Cancel'));
    expect(writes, isEmpty);
    await tap(t, find.byKey(const ValueKey('model-more')));
    await tap(t, find.text('Preview clipboard preset'));
    expect(writes, isEmpty);
    expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'fast')).selected,
        isTrue);
    await tap(t, apply);
    expect(writes.single.arguments,
        {'instanceId': 'desk', 'model': 'focus', 'effort': 'fast'});
  });
  testWidgets(
      'double apply submits once and a late reply cannot populate another workspace',
      (t) async {
    writeGate = Completer<void>();
    await show(t);
    await tap(t, focus);
    final press = t.widget<FilledButton>(apply).onPressed!;
    press();
    press();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(writes, hasLength(1));
    active = {'mode': 'mac', 'connected': true, 'id': 'other'};
    writeGate!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('Mac catalog'), findsOneWidget);
    expect(find.textContaining('Model saved and verified'), findsNothing);
    expect(find.textContaining('Awaiting confirmation'), findsNothing);
    expect(writes, hasLength(1));
    expect(shelf, isEmpty);
  });
  testWidgets('switch during provider removal refuses any key write',
      (t) async {
    settings = {
      ...settings,
      'engines': [
        {..._engine, 'keyLabel': 'API', 'keyConfigured': true}
      ]
    };
    await show(t, provider: 'desk');
    await tap(t, find.text('Remove API key'));
    active = {'mode': 'mac', 'connected': true, 'id': 'other'};
    await tap(t, find.text('Remove'));
    expect(calls, isNot(contains('clearAiProviderKey')));
    expect(find.textContaining('Workspace changed'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('scope change before submit blocks all mutations', (t) async {
    await show(t);
    await tap(t, focus);
    active = {'mode': 'mac', 'connected': true, 'id': 'synthetic-other'};
    await tap(t, apply);
    expect(writes, isEmpty);
    expect(find.text('Brief · Studio'), findsNothing);
  });
  testWidgets(
      'agent save explicitly preserves thread overrides and app default',
      (t) async {
    await show(t);
    await tap(t, find.byKey(const ValueKey('model-target')));
    await tap(t, find.text('Jade'));
    await tap(t, focus);
    await tap(t, find.text('fast'));
    await tap(t, apply);
    expect(writes.single.method, 'patchBotDetails');
    expect(writes.single.arguments, {
      'botId': 'agent1',
      'modelWorkspace': 'local',
      'fields': {
        'threadId': 'main-a',
        'keepThreadModels': true,
        'requireAvailableModel': true,
        'modelSelection': {
          'instanceId': 'desk',
          'model': 'focus',
          'effort': 'fast'
        }
      }
    });
    expect(settings['defaultModel'], 'short');
    expect(find.text('Focused · Studio · fast'), findsOneWidget);
  });
  testWidgets('200% small dark, landscape and desktop have no overflow',
      (t) async {
    await show(t, size: const Size(320, 680), scale: 2, dark: true);
    expect(t.takeException(), isNull);
    await t.scrollUntilVisible(focus, 150,
        scrollable: find.byType(Scrollable).first);
    await tap(t, focus);
    expect(t.takeException(), isNull);
    t.view.physicalSize = const Size(680, 320);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    t.view.physicalSize = const Size(1080, 720);
    await t.pumpAndSettle();
    await tap(t, find.text('Cancel'));
    expect(writes, isEmpty);
  });
  testWidgets('provider never renders key payload or key-pool labels',
      (t) async {
    settings = {
      ...settings,
      'engines': [
        {..._engine, 'keyLabel': 'API', 'keyConfigured': true}
      ]
    };
    await show(t, provider: 'desk', scale: 2, size: const Size(320, 760));
    expect(find.textContaining('secret-not-for-display'), findsNothing);
    expect(t.takeException(), isNull);
  });
  testWidgets('provider setup hides diagnostics and login tokens by default',
      (t) async {
    const marker = 'synthetic-not-public';
    onEngineSetupMock = (call) async {
      expect(call.method, 'engineSetup');
      final action = call.arguments['action'];
      if (action == 'probe')
        throw PlatformException(code: 'fake', message: marker);
      if (action == 'cancel') return {'ok': true};
      return {
        'phase': 'waiting',
        'code': 'mock-code',
        'url': 'https://accounts.example.invalid/auth?private=$marker',
        'flowId': 'fixture',
        'reason': marker,
      };
    };
    await t.pumpWidget(MaterialApp(
        home: EngineSetupPage(engine: {
      ..._engine,
      'reason': marker,
      'localSetup': false,
      'hasAuth': true,
      'authenticated': false,
      'cli': 'demo --token $marker',
    })));
    await t.pumpAndSettle();
    expect(find.textContaining(marker), findsNothing);
    await tap(t, find.text('Test and save'));
    expect(
        find.textContaining('Could not verify the provider.'), findsOneWidget);
    expect(find.textContaining(marker), findsNothing);
    await tap(t, find.text('Sign in'));
    expect(find.text('accounts.example.invalid'), findsOneWidget);
    expect(find.textContaining(marker), findsNothing);
    expect(find.text('mock-code'), findsNothing);
    await tap(t, find.text('Show sign-in code'));
    expect(find.text('mock-code'), findsOneWidget);
    await tap(t, find.text('Hide sign-in code'));
    expect(find.text('mock-code'), findsNothing);
    await tap(t, find.text('Cancel login'));
    expect(t.takeException(), isNull);
  });
}
