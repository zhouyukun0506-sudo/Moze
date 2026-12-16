import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/primary_core.dart';
import 'package:openmausbot_flutter/widgets/core_mode_controls.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

Finder _key(String name) => find.byKey(ValueKey('primary-$name'));

Future<List<PrimaryCore?>> _open(
    WidgetTester t, Future<PrimaryHealth> Function(String) probe,
    {bool desktop = false}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = desktop ? const Size(1024, 780) : const Size(320, 740);
  if (!desktop) t.platformDispatcher.textScaleFactorTestValue = 2;
  addTearDown(() {
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
  final saved = <PrimaryCore?>[];
  await t.pumpWidget(MaterialApp(
    theme: buildMozeTheme(Brightness.light,
        amoled: false,
        platform: desktop ? TargetPlatform.macOS : TargetPlatform.android),
    home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () async => saved.add(await showCoreModeChooser(
                      context,
                      value: PrimaryCore(
                          mode: desktop
                              ? PrimaryMode.phoneFirst
                              : PrimaryMode.computerFirst,
                          peerId: 'a'),
                      isMac: desktop,
                      peers: const {'a': 'Same', 'b': 'Same'},
                      peerHealth: const {
                        'a': PrimaryHealth.offline,
                        'b': PrimaryHealth.offline
                      },
                      onReconnect: probe)),
                  child: const Text('Open'),
                ))),
  ));
  await t.tap(find.text('Open'));
  await t.pumpAndSettle();
  return saved;
}

Future<void> _tap(WidgetTester t, String key) async {
  await t.ensureVisible(_key(key));
  await t.pumpAndSettle();
  await t.tap(_key(key));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  testWidgets(
      'Mac: retry only the pinned peer; late reply cannot change the new selection',
      (t) async {
    final gate = Completer<PrimaryHealth>();
    final calls = <String>[];
    final saved = await _open(t, (id) {
      calls.add(id);
      return gate.future;
    }, desktop: true);
    expect(_key('reconnect'), findsOneWidget);
    expect(find.byTooltip('Reconnect'), findsOneWidget);
    final retry = t.widget<InkWell>(_key('reconnect')).onTap!;
    retry();
    retry();
    await t.pumpAndSettle();
    expect(calls, ['a']);
    expect(find.text('Reconnecting'), findsOneWidget);
    await _tap(t, 'peer-b');
    retry();
    expect(calls, ['a']);
    expect(saved, isEmpty);
    gate.complete(PrimaryHealth.connected);
    await t.pumpAndSettle();
    expect(
        find.descendant(of: _key('peer-a'), matching: find.text('Online')),
        findsOneWidget);
    expect(find.descendant(of: _key('peer-b'), matching: _key('reconnect')),
        findsOneWidget);
    await _tap(t, 'apply');
    expect(saved.single?.peerId, 'b');
  });
  testWidgets('Mac status refresh independently probes each paired phone',
      (t) async {
    final calls = <String>[];
    var expired = false;
    final saved = await _open(t, (id) async {
      calls.add(id);
      if (id == 'a') return PrimaryHealth.offline;
      return expired ? PrimaryHealth.unpaired : PrimaryHealth.connected;
    }, desktop: true);
    await t.pump(const Duration(seconds: 4));
    await t.pump();
    expect(calls, ['a', 'b']);
    expect(find.descendant(of: _key('peer-b'), matching: find.text('Online')),
        findsOneWidget);
    expect(find.descendant(of: _key('peer-a'),
        matching: find.text('Paired · offline')), findsOneWidget);
    expired = true;
    await t.pump(const Duration(seconds: 4));
    await t.pump();
    expect(calls, ['a', 'b', 'a', 'b']);
    expect(find.descendant(of: _key('peer-b'), matching: find.text('Unpaired')),
        findsOneWidget);
    expect(saved, isEmpty);
    await _tap(t, 'cancel');
    expect(saved.single, isNull);
  });

  testWidgets(
      'Android 320dp/200%: timeout, retry and revocation stay scoped to the chosen peer',
      (t) async {
    final timeout = Completer<PrimaryHealth>();
    final calls = <String>[];
    final saved = await _open(t, (id) {
      calls.add(id);
      return calls.length == 1
          ? timeout.future
          : Future.value(PrimaryHealth.unpaired);
    });
    await _tap(t, 'peer-b');
    expect(t.getSize(_key('reconnect')).height, greaterThanOrEqualTo(48));
    await _tap(t, 'reconnect');
    expect(t.widget<FilledButton>(_key('apply')).enabled, isFalse);
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    await _tap(t, 'reconnect');
    timeout.complete(PrimaryHealth.connected);
    await t.pumpAndSettle();
    expect(calls, ['b', 'b']);
    expect(find.text('Unpaired'), findsOneWidget);
    expect(find.text('Connected'), findsNothing);
    expect(_key('reconnect'), findsNothing);
    expect(t.widget<FilledButton>(_key('apply')).enabled, isFalse);
    expect(saved, isEmpty);
    await _tap(t, 'cancel');
    expect(saved.single, isNull);
  });
  testWidgets(
      'dismissing the chooser during a retry cannot write a preference or revive it',
      (t) async {
    final gate = Completer<PrimaryHealth>();
    final saved = await _open(t, (_) => gate.future, desktop: true);
    await _tap(t, 'reconnect');
    await _tap(t, 'cancel');
    gate.complete(PrimaryHealth.connected);
    await t.pumpAndSettle();
    expect(saved.single, isNull);
    expect(find.byType(Dialog), findsNothing);
    expect(t.takeException(), isNull);
  });
}
