import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/primary_core.dart';
import 'package:openmausbot_flutter/widgets/core_mode_controls.dart';
import 'package:openmausbot_flutter/widgets/moze_settings_layout.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _captureKey = ValueKey('core-500-window');
const _phone = Size(390, 844);
const _mac = Size(1080, 740);
Finder _key(String suffix) => find.byKey(ValueKey('primary-$suffix'));

Future<void> _capture(WidgetTester t, String name) async {
  final directory = Platform.environment['MOZE_CORE_CAPTURE'];
  if (directory == null) return;
  final layer = t.renderObject<RenderRepaintBoundary>(find.byKey(_captureKey));
  await t.runAsync(() async {
    final image = await layer.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$directory/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _host(WidgetTester t, Widget child,
    {bool desktop = false,
    bool zh = false,
    bool dark = false,
    bool reduced = false,
    Size size = _phone,
    double scale = 1}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
  if (Platform.environment['MOZE_CORE_CAPTURE'] != null) {
    await t.runAsync(() async {
      for (final family in ['GoogleSans', 'NotoSansSC']) {
        await (FontLoader(family)
              ..addFont(rootBundle.load('assets/fonts/$family-Variable.ttf')))
            .load();
      }
    });
  }
  await t.pumpWidget(RepaintBoundary(
    key: _captureKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
          amoled: dark,
          platform: desktop ? TargetPlatform.macOS : TargetPlatform.android),
      locale: Locale(zh ? 'zh' : 'en'),
      supportedLocales: const [Locale('zh'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        cupertino.GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: Scaffold(
          body: SettingsPaneList(children: [SettingsGroup(child: child)])),
    ),
  ));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

class _Session {
  final results = <PrimaryCore?>[];
  int attempts = 0;
  int pairing = 0;
  Widget tile({
    bool isMac = false,
    bool withPair = false,
    PrimaryCore value = const PrimaryCore(),
    PrimaryHealth health = PrimaryHealth.unpaired,
    Map<String, String> peers = const {'studio': 'Studio'},
    Map<String, PrimaryHealth> peerHealth = const {},
  }) =>
      Builder(
          builder: (context) => CoreModeTile(
                value: value,
                health: health,
                isMac: isMac,
                peerLabel: peers[value.peerId],
                onReconnect: () => attempts++,
                onTap: () async {
                  results.add(await showCoreModeChooser(context,
                      value: value,
                      isMac: isMac,
                      peers: peers,
                      peerHealth: peerHealth,
                      onPair: withPair ? () => pairing++ : null));
                },
              ));
}

Future<void> _open(WidgetTester t) async {
  await t.tap(find.byType(CoreModeTile));
  await t.pumpAndSettle();
  expect(find.byType(Dialog), findsOneWidget);
}

Future<void> _tap(WidgetTester t, String key) async {
  await t.ensureVisible(_key(key));
  await t.pumpAndSettle();
  await t.tap(_key(key));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

bool _canApply(WidgetTester t) => t.widget<FilledButton>(_key('apply')).enabled;

void main() {
  testWidgets(
      'a local mode never claims a live peer; a single remote still requires an explicit pin and Apply',
      (t) async {
    final session = _Session();
    await _host(t, session.tile(health: PrimaryHealth.connected));
    expect(find.text('Phone first · This device'), findsOneWidget);
    expect(find.byType(CoreHealthCapsule), findsNothing);
    await _open(t);
    expect(find.textContaining('grant access'), findsOneWidget);
    expect(_canApply(t), isFalse);
    await _tap(t, 'computerFirst');
    expect(_canApply(t), isFalse);
    await _tap(t, 'peer-studio');
    expect(_canApply(t), isTrue);
    expect(session.results, isEmpty);
    await _tap(t, 'apply');
    final chosen = session.results.single!;
    expect(chosen.mode, PrimaryMode.computerFirst);
    expect(chosen.peerId, 'studio');
    expect(session.attempts, 0);
  });

  testWidgets('immediate reversal and Escape discard the draft preference',
      (t) async {
    final session = _Session();
    await _host(t,
        session.tile(isMac: true, value: const PrimaryCore(peerId: 'studio')),
        desktop: true, size: _mac);
    await _open(t);
    final origin = t.getCenter(_key('computerFirst'));
    for (final key in ['computerFirst', 'phoneFirst', 'computerFirst']) {
      await t.tap(_key(key));
      await t.pump(const Duration(milliseconds: 25));
    }
    await t.pumpAndSettle();
    expect(t.getCenter(_key('computerFirst')), origin);
    expect(_canApply(t), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(session.results.single, isNull);
    await _open(t);
    expect(_canApply(t), isFalse);
    await _tap(t, 'computerFirst');
    await _tap(t, 'apply');
    expect(session.results.last?.peerId, isNull);
    expect(session.results.last?.mode, PrimaryMode.computerFirst);
  });

  testWidgets('unconfigured upgrade can explicitly confirm phone without a pin',
      (t) async {
    final session = _Session();
    await _host(t, session.tile(value: PrimaryCore.fromMap(null)));
    await _open(t);
    expect(_canApply(t), isTrue);
    await _tap(t, 'apply');
    expect(session.results.single?.hasPreference, isTrue);
    expect(session.results.single?.mode, PrimaryMode.phoneFirst);
    expect(session.results.single?.peerId, isNull);
  });

  testWidgets(
      'invalid IDs and revoked pin cannot reselect by label; pairing exits without a selection',
      (t) async {
    final session = _Session();
    await _host(
        t,
        session.tile(
            isMac: true,
            withPair: true,
            value: const PrimaryCore(peerId: 'old'),
            peers: const {
              '../old': 'Studio',
              'new\n': 'Fake',
              '': 'Incoming',
            }),
        desktop: true,
        size: _mac);
    await _open(t);
    expect(find.text('No paired phone'), findsOneWidget);
    expect(find.text('Studio'), findsNothing);
    expect(find.text('Fake'), findsNothing);
    expect(_canApply(t), isFalse);
    await _tap(t, 'pair');
    expect(session.results.single, isNull);
    expect(session.pairing, 1);
  });

  testWidgets(
      'duplicate display names can be told apart; labels cannot inject status rows',
      (t) async {
    final session = _Session();
    await _host(
        t,
        session.tile(isMac: true, peers: const {
          'a': 'Phone\nA',
          'b': 'Phone\u202eA',
          'c': '',
        }),
        desktop: true,
        size: _mac);
    await _open(t);
    expect(find.text('Phone A'), findsNWidgets(2));
    expect(find.text('a'), findsOneWidget);
    expect(find.text('b'), findsOneWidget);
    expect(find.text('Unnamed device'), findsOneWidget);
    await _tap(t, 'peer-b');
    await _tap(t, 'apply');
    expect(session.results.single?.peerId, 'b');
  });

  testWidgets(
      'one-tap reconnect is independent of the chooser and limited to an offline pin',
      (t) async {
    final session = _Session();
    for (final (state, text) in [
      (PrimaryHealth.connected, 'Connected'),
      (PrimaryHealth.unpaired, 'Unpaired'),
      (PrimaryHealth.incompatible, 'Version mismatch'),
      (PrimaryHealth.reconnecting, 'Reconnecting'),
      (PrimaryHealth.offline, 'Offline'),
    ]) {
      await _host(
          t,
          session.tile(
              value: const PrimaryCore(
                  mode: PrimaryMode.computerFirst, peerId: 'studio'),
              health: state));
      expect(find.text(text), findsOneWidget);
      if (state != PrimaryHealth.offline) {
        expect(_key('reconnect'), findsNothing);
      }
    }
    expect(t.getSize(_key('reconnect')).height, greaterThanOrEqualTo(48));
    await _tap(t, 'reconnect');
    expect(session.attempts, 1);
    expect(find.byType(Dialog), findsNothing);
    await _host(
        t,
        session.tile(
            value: const PrimaryCore(mode: PrimaryMode.computerFirst),
            health: PrimaryHealth.offline));
    expect(_key('reconnect'), findsNothing);
  });

  for (final (name, size, scale, zh, dark, desktop) in [
    ('android', _phone, 1.0, true, false, false),
    ('mac', _mac, 1.0, true, true, true),
    ('narrow', const Size(320, 740), 2.0, true, true, false),
    ('narrow-en', const Size(320, 600), 2.0, false, false, false),
    ('landscape', const Size(720, 320), 2.0, false, true, false),
  ]) {
    testWidgets(
        'core chooser $name preserves selected identity under reflow and cancellation',
        (t) async {
      final session = _Session();
      final peers = desktop
          ? {'studio': 'Android', 'portable': 'Pixel'}
          : {'studio': 'Mac Studio', 'portable': 'MacBook Air'};
      await _host(
          t,
          session.tile(
              isMac: desktop,
              withPair: true,
              peers: peers,
              peerHealth: const {
                'studio': PrimaryHealth.connected,
                'portable': PrimaryHealth.offline
              },
              value: PrimaryCore(
                  mode: desktop
                      ? PrimaryMode.phoneFirst
                      : PrimaryMode.computerFirst,
                  peerId: 'studio'),
              health: PrimaryHealth.connected),
          zh: zh,
          desktop: desktop,
          size: size,
          dark: dark,
          scale: scale,
          reduced: scale > 1);
      await _open(t);
      await _capture(t, '$name-core');
      expect(_canApply(t), isFalse);
      await _tap(t, 'peer-portable');
      expect(_canApply(t), isTrue);
      await _tap(t, 'cancel');
      expect(session.results.single, isNull);
      expect(session.attempts, 0);
    });
  }
}
