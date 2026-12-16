import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart'
    show SettingsHubPage, FeaturesSettingsPage, AdvancedSettingsPage;
import 'package:openmausbot_flutter/moze_layout.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');
const _recent = ValueKey('settings-recent');
const _sidebar = ValueKey('settings-sidebar');
const _query = ValueKey('settings-search');

void main() {
  late List<MethodCall> calls;
  late List<String> routes;
  late Map<String, Object?> history;
  late List<Map<String, Object?>> switches;
  late bool unavailable;
  late bool allowSave;
  late Future<Object?> Function(MethodCall)? saveFeature;

  Future<void> render(WidgetTester t,
      {bool mac = false,
      Size size = const Size(390, 844),
      double scale = 1,
      bool dark = false,
      Widget? page,
      Future<bool> Function(bool)? persist}) async {
    final platform = mac ? TargetPlatform.macOS : TargetPlatform.android;
    debugDefaultTargetPlatformOverride = platform;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(() {
      t.view.resetDevicePixelRatio();
      t.view.resetPhysicalSize();
      debugDefaultTargetPlatformOverride = null;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
    });
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel,
        (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'label': 'Test'};
        case 'getWidgetState':
          return history;
        case 'saveWidgetState':
          history = Map<String, Object?>.from(call.arguments['state'] as Map);
          return history;
        case 'getAllFilesAccess':
          return false;
        case 'getFeatures':
          if (unavailable) throw PlatformException(code: 'offline');
          return {
            'features': switches,
            'superBrain': {'triggerMode': 'on_stuck'}
          };
        case 'saveFeature':
          return saveFeature == null ? {'ok': true} : saveFeature!(call);
        case 'getAdvancedSettings':
          if (unavailable) throw PlatformException(code: 'offline');
          return {
            'advanced': false,
            'port': 8080,
            'pid': 42,
            'version': 'fixture',
            'contextEngine': {
              'promptMode': 'balanced',
              'intentToolGating': true
            }
          };
        case 'setAdvancedMode':
          return {'ok': allowSave, 'advanced': call.arguments['enabled']};
      }
      return null;
    });
    await t.pumpWidget(MaterialApp(
        theme: ThemeData(
            platform: platform,
            brightness: dark ? Brightness.dark : Brightness.light),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: page ??
            SettingsHubPage(
                running: true,
                language: 'en',
                appearanceMode: 'dark',
                onLanguageChanged: (code) => routes.add('language:$code'),
                showToolCalls: true,
                onShowToolCallsChanged: (_) {},
                onPersistShowToolCalls: persist,
                onOpenNativeRoute: routes.add,
                onOpenAppearance: () => routes.add('appearance'))));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> search(WidgetTester t, String text) async {
    await t.enterText(
        find.descendant(
            of: find.byKey(_query), matching: find.byType(TextField)),
        text);
    await t.pumpAndSettle();
  }

  setUp(() {
    calls = [];
    routes = [];
    history = {};
    saveFeature = null;
    unavailable = false;
    allowSave = true;
    switches = [
      for (var i = 0; i < 22; i++)
        {'key': 'option$i', 'title': 'Option $i', 'enabled': false},
      {'key': 'browser', 'title': 'Browser', 'enabled': true},
      {'key': 'sharedComputers', 'title': 'Shared computers', 'enabled': false},
    ];
    MozeLayoutStore.shared.config = MozeLayoutConfig.defaults();
  });
  tearDown(() {
    MozeLayoutStore.shared.config = MozeLayoutConfig.defaults();
  });

  testWidgets(
      'search finds every Android destination and survives return without saving a query',
      (t) async {
    await render(t);
    for (final token in const {
      'npx': 'terminal-cli',
      '账单': 'plan',
      'gguf': 'local-llm',
      '服务商': 'ai',
      '备份': 'transfer',
      '凭据库': 'vault',
      '深色': 'appearance',
      'all files': 'all-files-access'
    }.entries) {
      await search(t, token.key);
      final match = find.byKey(ValueKey('setting-${token.value}'));
      expect(match, findsOneWidget);
      await t.ensureVisible(match);
      await t.tap(match);
      await t.pumpAndSettle();
      expect(routes.last, token.value);
    }
    expect(history['ids'],
        ['all-files-access', 'appearance', 'vault', 'transfer', 'ai']);
    expect(history.keys, ['ids']);
    expect(
        calls
            .where((c) => c.method == 'saveWidgetState')
            .every((c) => c.arguments['key'] == 'moze-settings-recent-v1'),
        isTrue);
    await t.tap(find.byKey(_recent));
    await t.pumpAndSettle();
    expect(find.text('Recently used'), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-ai')), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-plan')), findsNothing);
  });

  testWidgets(
      'feature result jumps to the matched switch without changing it, then restores the search',
      (t) async {
    await render(t);
    await search(t, 'browser');
    await t.tap(find.byKey(const ValueKey('setting-feature:browser')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('feature:browser')).hitTestable(),
        findsOneWidget);
    expect(calls.where((c) => c.method == 'saveFeature'), isEmpty);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'browser');
    await search(t, 'PID');
    await t.tap(find.byKey(const ValueKey('setting-advanced:server')));
    await t.pumpAndSettle();
    expect(find.text('8080').hitTestable(), findsOneWidget);
    expect(find.byType(AdvancedSettingsPage), findsOneWidget);
    expect(calls.where((c) => c.method == 'setAdvancedMode'), isEmpty);
  });

  testWidgets(
      'Mac sidebar and Cmd+F; Escape clears query without exposing mobile actions',
      (t) async {
    history = {
      'ids': ['plan', 'terminal-cli', 'ai', 'other', 'ai']
    };
    await render(t, mac: true, size: const Size(1120, 780), dark: true);
    expect(find.byKey(_sidebar), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('settings-section-models')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('setting-vault')), findsOneWidget);
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue);
    await search(t, 'npx');
    expect(find.text('No matching settings'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('setting-vault')), findsOneWidget);
    await t.tap(find.byKey(_recent));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('setting-ai')), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-plan')), findsNothing);
    expect(find.byKey(const ValueKey('setting-terminal-cli')), findsNothing);
  });

  testWidgets(
      'history and global results follow pre-upgrade hidden sections; failures permit local navigation',
      (t) async {
    history = {
      'ids': ['ai', 'devices', 'local-llm']
    };
    MozeLayoutStore.shared.config = MozeLayoutConfig.parse({
      'pages': {
        'settings': [
          {'id': 'workspace', 'visible': false},
          {'id': 'chat', 'visible': true}
        ]
      }
    });
    unavailable = true;
    await render(t);
    expect(find.byKey(_recent), findsNothing);
    await search(t, 'GGUF');
    expect(find.byKey(const ValueKey('setting-local-llm')), findsNothing);
    expect(find.text('Feature switches unavailable'), findsOneWidget);
    unavailable = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('No matching settings'), findsOneWidget);
    await search(t, 'appearance');
    expect(find.byKey(const ValueKey('setting-appearance')), findsOneWidget);
  });

  testWidgets(
      'chat setting remains single-flight and reverts on a rejected save',
      (t) async {
    final save = Completer<bool>();
    var attempts = 0;
    await render(t, persist: (value) async {
      attempts++;
      expect(value, isFalse);
      return save.future;
    });
    await search(t, 'Show tools');
    await t.tap(find.byType(Switch));
    await t.pump();
    expect(t.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    save.complete(false);
    await t.pumpAndSettle();
    expect(t.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(attempts, 1);
    expect(
        find.text('Could not save this setting. Try again.'), findsOneWidget);
    expect(history, isEmpty);
  });

  testWidgets(
      'changing two features concurrently rolls back only the rejected one',
      (t) async {
    switches = switches.take(2).toList();
    final pending = Completer<Object?>();
    saveFeature = (call) async =>
        call.arguments['key'] == 'option0' ? pending.future : {'ok': true};
    await render(t, page: const FeaturesSettingsPage());
    final first = find.byKey(const ValueKey('feature:option0'));
    final second = find.byKey(const ValueKey('feature:option1'));
    await t.tap(first);
    await t.pump();
    await t.tap(second);
    await t.pumpAndSettle();
    pending.complete({'ok': false});
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(first).value, isFalse);
    expect(t.widget<SwitchListTile>(second).value, isTrue);
  });

  testWidgets(
      'permission-bearing feature prompts for separate consent and cancellation is a no-op',
      (t) async {
    await render(t,
        page: const FeaturesSettingsPage(
            initialTarget: 'feature:sharedComputers'));
    await t.tap(find.byKey(const ValueKey('feature:sharedComputers')));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(calls.where((c) => c.method == 'saveFeature'), isEmpty);
  });

  testWidgets(
      'advanced load requires real data; a negative native ack rolls the switch back',
      (t) async {
    unavailable = true;
    allowSave = false;
    await render(t, page: const AdvancedSettingsPage());
    expect(find.text('Settings unavailable'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    unavailable = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    final control = find.widgetWithText(SwitchListTile, 'Advanced mode');
    await t.tap(control);
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(control).value, isFalse);
    expect(find.text('Could not save advanced mode.'), findsOneWidget);
  });

  testWidgets(
      'phone search, long labels, 200% type, IME composition and landscape resize',
      (t) async {
    await render(t, size: const Size(320, 640), scale: 2, dark: true);
    await search(t, 'Show tools');
    expect(t.takeException(), isNull);
    await search(t, '');
    await t.showKeyboard(find.byType(TextField));
    t.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'yuyan',
        composing: TextRange(start: 0, end: 5),
        selection: TextSelection.collapsed(offset: 5)));
    await t.pump();
    t.view.physicalSize = const Size(640, 320);
    t.view.viewInsets = const FakeViewPadding(bottom: 170);
    addTearDown(t.view.resetViewInsets);
    await t.pumpAndSettle();
    final field = t.widget<TextField>(find.byType(TextField));
    expect(
        field.controller!.value.composing, const TextRange(start: 0, end: 5));
    expect(field.controller!.text, 'yuyan');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'scrolling the full list, searching and clearing restores the previous viewport',
      (t) async {
    await render(t);
    final list = find.byKey(const PageStorageKey('moze-settings-phone'));
    await t.drag(list, const Offset(0, -570));
    await t.pumpAndSettle();
    double offset() => t
        .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first)
        .position
        .pixels;
    final old = offset();
    expect(old, greaterThan(80));
    await search(t, 'dark');
    await search(t, '');
    expect(offset(), closeTo(old, 1));
  });
}
