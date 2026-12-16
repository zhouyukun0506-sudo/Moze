import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:fl_clash/ui/navigation_dock.dart' show NavigationDock;
import 'package:fl_clash/ui/theme_palette.dart';
import 'package:fl_clash/ui/theme_preview.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show OpenMausBotApp;
import 'package:openmausbot_flutter/widgets/moze_appearance.dart';
import 'package:openmausbot_flutter/widgets/moze_appearance_editor.dart';
import 'package:openmausbot_flutter/widgets/moze_primitives.dart';
import 'package:openmausbot_flutter/widgets/moze_remote_theme_guard.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _shot = ValueKey('appearance-shots');
Finder key(String name) => find.byKey(ValueKey('theme-$name'));
Future<void> _capture(WidgetTester t, String filename) async {
  final folder = Platform.environment['MOZE_THEME_CAPTURE'];
  if (folder == null) return;
  final host = t.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  await t.runAsync(() async {
    final image = await host.toImage(pixelRatio: 1.5);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$folder/$filename.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _show(WidgetTester t, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await t.scrollUntilVisible(finder, 250,
        scrollable: find.byType(Scrollable).first, maxScrolls: 35);
  }
  await Scrollable.ensureVisible(t.element(finder.first), alignment: .48);
  await t.pumpAndSettle();
}

Future<void> _press(WidgetTester t, String name) async {
  await _show(t, key(name));
  await t.tap(key(name));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

class _Fixture {
  String mode = 'light';
  String language = 'en';
  String? saved;
  List<MethodCall> writes = [];
  Completer<bool>? slow;
  MozeAppearance get profile => MozeAppearance.decode(saved);
  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'getAppearance':
        return {'mode': mode, 'custom': saved, 'accent': 0xff5743a2};
      case 'getAppearanceFonts':
        return ['Fixture CJK', 'Fixture Sans', 'Fixture CJK', 'bad/font'];
      case 'getLanguage':
        return language;
      case 'setAppearance':
        writes.add(call);
        final gate = slow;
        slow = null;
        if (gate != null && !(await gate.future)) return false;
        final args = call.arguments as Map;
        if (args.length != 1) throw StateError('Ambiguous appearance update');
        if (args.containsKey('mode')) {
          mode = args['mode'] as String;
        } else {
          saved = args['custom'] as String;
        }
        return true;
    }
    return null;
  }

  Future<void> start(WidgetTester t,
      {bool mac = false,
      double scale = 1,
      double width = 390,
      double height = 844}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, height);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    debugDefaultTargetPlatformOverride =
        mac ? TargetPlatform.macOS : TargetPlatform.android;
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, handle);
    addTearDown(() {
      t.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(mozeFrontendChannel, null);
      t.view.reset();
      t.platformDispatcher.clearTextScaleFactorTestValue();
      debugDefaultTargetPlatformOverride = null;
      // Test expectations belong outside the platform handler: a guarded
      // framework callback can catch a test-zone failure as a bridge error.
      for (final call in writes) {
        expect((call.arguments as Map).keys, hasLength(1));
      }
    });
    await t.runAsync(() async {
      // Alias two bundled faces as a synthetic OS font catalogue. In a
      // widget test an unregistered native font would render Ahem blocks.
      for (final family in [
        'GoogleSans',
        'NotoSansSC',
        'MaterialIcons',
        'Fixture Sans',
        'Fixture CJK'
      ]) {
        final asset = switch (family) {
          'MaterialIcons' => 'fonts/MaterialIcons-Regular.otf',
          'Fixture Sans' => 'assets/fonts/GoogleSans-Variable.ttf',
          'Fixture CJK' => 'assets/fonts/NotoSansSC-Variable.ttf',
          _ => 'assets/fonts/$family-Variable.ttf',
        };
        await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
      }
    });
    await mount(t);
  }

  Future<void> mount(WidgetTester t) async {
    await t.pumpWidget(const RepaintBoundary(
        key: _shot, child: OpenMausBotApp(window: {'route': 'appearance'})));
    await t.pumpAndSettle();
    expect(find.byType(MozeAppearanceEditor), findsOneWidget);
    expect(t.takeException(), isNull);
  }
}

void main() {
  test(
      'appearance profile validates opaque colors, bounds, OS accent and remembered scale',
      () {
    expect(MozeAppearance.parseColor(' #34a2D9 '), 0xff34a2d9);
    for (final bad in ['#123', '12#1234', '#F0FFFFFF', 'GGGGGG']) {
      expect(MozeAppearance.parseColor(bad), isNull);
    }
    for (final bad in [
      null,
      '{',
      {'font': '../unsafe', 'seed': 0x00999888},
      'x' * 4097
    ]) {
      expect(
          MozeAppearance.decode(bad).encode(), const MozeAppearance().encode());
    }
    const p = MozeAppearance();
    final q = p.addColor(0xff34a2d9).addColor(0xff34a2d9).withValue('scale', 3);
    expect(q.colors.length, p.colors.length + 1);
    expect(q.scale, 1.4);
    final r = q.editColor(0xff34a2d9, p.colors.first).withValue('scale', null);
    expect(r.seed, p.colors.first);
    expect(r.colors, p.colors);
    expect(r.lastScale, 1.4);
    final system = r.withValue('systemAccent', true);
    expect(
        MozeAppearance.decode(system.encode(), nativeAccent: 0xff102030).accent,
        0xff102030);
    expect(system.toJson(), isNot(contains('nativeAccent')));
  });
  test(
      'all four styles use both actual brightness palettes; AMOLED stays black',
      () {
    final seen = <int>{};
    for (final s in ColorStyle.values) {
      final p = MozeAppearance(style: s, seed: 0xffab2070);
      final light =
          buildMozeTheme(Brightness.light, amoled: false, appearance: p);
      final dark = buildMozeTheme(Brightness.dark, amoled: true, appearance: p);
      expect(dark.colorScheme.surface, Colors.black);
      seen.add(light.colorScheme.surface.toARGB32());
      expect(buildMozeTheme(Brightness.light, amoled: false, appearance: p),
          same(light));
    }
    expect(seen.length, greaterThan(1));
  });
  testWidgets(
      'preview tabs and confirmed palette updates persist over restart and preserve mode',
      (t) async {
    final f = _Fixture()..language = 'zh';
    await f.start(t);
    await _capture(t, 'phone-light');
    await t.tap(key('preview-tab-1'));
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(key('preview-tab-0'));
    await t.pumpAndSettle();
    expect(
        t
            .widget<MiniScreen>(find.descendant(
                of: find.byType(ThemeLivePreview),
                matching: find.byType(MiniScreen)))
            .selected,
        0);
    await _press(t, 'mode-dark');
    await _press(t, 'black-true');
    await _press(t, 'swatch-#CB30E0');
    await _capture(t, 'phone-palette');
    expect(f.mode, 'dark');
    expect(f.profile.seed, 0xffcb30e0);
    await _press(t, 'style');
    await t.tapAt(t.getCenter(find.text('柔和').last));
    await t.pumpAndSettle();
    expect(f.profile.style, ColorStyle.soft);
    await _press(t, 'floating-false');
    await _press(t, 'slide-false');
    await _press(t, 'glass-MozeGlass.ultra');
    await _capture(t, 'phone-effects');
    expect(f.profile.slide, isFalse);
    expect(f.profile.floating, isFalse);
    expect(f.profile.glass, MozeGlass.ultra);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await f.mount(t);
    final editor =
        t.widget<MozeAppearanceEditor>(find.byType(MozeAppearanceEditor));
    expect(editor.mode, 'dark');
    expect(editor.appearance.encode(), f.saved);
    expect(
        Theme.of(t.element(find.byType(MozeAppearanceEditor)))
            .colorScheme
            .surface,
        Colors.black);
    await _capture(t, 'phone-amoled');
  });
  testWidgets(
      'grid, spectrum, HSV, hex validation, long-press editing and reset are transactional',
      (t) async {
    final f = _Fixture();
    await f.start(t);
    await _press(t, 'color-add');
    await _capture(t, 'color-grid');
    expect(find.byType(Palette), findsOneWidget);
    await t.tap(find.text('Spectrum').last);
    await t.pumpAndSettle();
    await t.tapAt(t.getCenter(find.byType(Palette)));
    await t.pumpAndSettle();
    await _capture(t, 'color-spectrum');
    await t.tap(find.text('Sliders').last);
    await t.pumpAndSettle();
    await _capture(t, 'color-sliders');
    await t.enterText(key('color-hex'), 'ac');
    await t.pump();
    expect(t.widget<IconButton>(key('color-confirm')).onPressed, isNull);
    await t.enterText(key('color-hex'), '#4F31Bb');
    await t.pumpAndSettle();
    await t.tap(key('color-confirm'));
    await t.pumpAndSettle();
    expect(f.profile.seed, 0xff4f31bb);
    await _show(t, key('swatch-#4F31BB'));
    await t.longPress(key('swatch-#4F31BB'));
    await t.pumpAndSettle();
    await t.tap(find.text('Edit color'));
    await t.pumpAndSettle();
    await t.enterText(key('color-hex'), 'BB4400');
    await t.pump();
    await t.tap(key('color-confirm'));
    await t.pumpAndSettle();
    expect(f.profile.seed, 0xffbb4400);
    expect(f.profile.colors, isNot(contains(0xff4f31bb)));
    await _press(t, 'reset-colors');
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(f.profile.seed, 0xffbb4400);
    await _press(t, 'reset-colors');
    await t.tap(find.text('Reset'));
    await t.pumpAndSettle();
    expect(f.profile.defaultPalette, isTrue);
  });
  testWidgets(
      'macOS blur, filled leading, installed font and draft scale commit',
      (t) async {
    final f = _Fixture();
    await f.start(t, mac: true, width: 980, height: 720);
    await _capture(t, 'mac-light');
    await _press(t, 'sidebarBlur');
    await _press(t, 'filledIcons');
    expect(f.profile.sidebarBlur, isTrue);
    expect(f.profile.filledIcons, isTrue);
    await _press(t, 'font');
    await _capture(t, 'mac-fonts');
    expect(key('font-Fixture Sans'), findsOneWidget);
    expect(key('font-bad/font'), findsNothing);
    await t.tap(key('font-Fixture Sans'));
    await t.pumpAndSettle();
    expect(f.profile.font, 'Fixture Sans');
    await _press(t, 'scale-true');
    await _show(t, key('scale-slider'));
    final slider = t.widget<Slider>(key('scale-slider'));
    slider.onChanged!(1.35);
    await t.pumpAndSettle();
    expect(f.profile.scale, 1.0);
    t.widget<Slider>(key('scale-slider')).onChangeEnd!(1.35);
    await t.pump();
    await t.pumpAndSettle();
    expect(f.profile.scale, 1.35, reason: f.saved);
    await _show(t, key('scale-slider'));
    await _capture(t, 'mac-scale');
    await _press(t, 'scale-false');
    expect(f.profile.scale, isNull);
    await _press(t, 'scale-true');
    expect(f.profile.scale, 1.35, reason: f.saved);
    // Verify the gesture path as well as the precise slider callback above.
    await _show(t, key('scale-slider'));
    final track = t.getRect(key('scale-slider'));
    final drag = await t.startGesture(track.center);
    await drag.moveTo(track.centerRight - const Offset(2, 0));
    await t.pump();
    expect(f.profile.scale, 1.35);
    await drag.up();
    await t.pumpAndSettle();
    expect(f.profile.scale, 1.4);
  });
  testWidgets(
      'rapid independent updates compose even while prior write waits or fails',
      (t) async {
    final f = _Fixture();
    await f.start(t);
    await _show(t, key('floating-false'));
    final pending = f.slow = Completer<bool>();
    await t.tap(key('floating-false'));
    await t.pump();
    await t.tap(key('slide-false'));
    await t.pump();
    expect(f.writes, hasLength(1));
    pending.complete(true);
    await t.pumpAndSettle();
    expect(f.profile.floating, isFalse);
    expect(f.profile.slide, isFalse);
    final next = f.slow = Completer<bool>();
    await t.tap(key('floating-true'));
    await t.pump();
    await t.tap(key('slide-true'));
    await t.pump();
    next.complete(false);
    await t.pumpAndSettle();
    expect(f.profile.floating, isFalse);
    expect(f.profile.slide, isTrue);
    expect(
        find.text('Could not save the preference. Try again.'), findsOneWidget);
  });
  testWidgets(
      '320dp 200% text, all groups, no desktop option, system-only accent',
      (t) async {
    final f = _Fixture();
    await f.start(t, width: 320, height: 725, scale: 2);
    await _press(t, 'swatch-system');
    expect(f.profile.systemAccent, isTrue);
    await _press(t, 'color-add');
    await _capture(t, 'phone-narrow-color');
    await t.tap(find.byTooltip('Cancel'));
    await t.pumpAndSettle();
    for (final name in [
      'style',
      'floating-false',
      'slide-true',
      'glass-MozeGlass.standard',
      'filledIcons',
      'font',
      'scale-true'
    ]) {
      await _show(t, key(name));
      expect(t.takeException(), isNull);
    }
    expect(key('sidebarBlur'), findsNothing);
    await _capture(t, 'phone-narrow-scale');
  });
  testWidgets(
      'remote keeps system scaling; high contrast suppresses glass; fixed and floating dock both select',
      (t) async {
    for (final floating in [true, false]) {
      final p = MozeAppearance(
          floating: floating, scale: 1.4, glass: MozeGlass.standard);
      var selected = 0;
      await t.pumpWidget(MaterialApp(
          builder: (context, child) => MozeAppearanceScope(
              appearance: p,
              save: (_) async {},
              child: mozeApplyAppearance(context, p, child!)),
          home: Scaffold(
              body: const MozeProtectedRemote(child: Text('remote')),
              bottomNavigationBar: FloatingDock(
                  selectedIndex: 0,
                  labels: const ['One', 'Two'],
                  icons: const [
                    (Icons.chat_bubble_outline, Icons.chat_bubble),
                    (Icons.devices_outlined, Icons.devices)
                  ],
                  onSelected: (i) => selected = i))));
      await t.pumpAndSettle();
      expect(find.byType(NavigationDock),
          floating ? findsOneWidget : findsNothing);
      expect(
          find.byType(NavigationBar), floating ? findsNothing : findsOneWidget);
      final remote = t.element(find.text('remote'));
      expect(LiquidGlassScope.of(remote), isFalse);
      expect(MediaQuery.textScalerOf(remote).scale(20), 20);
      final dock = t.element(find.byType(FloatingDock));
      expect(MediaQuery.textScalerOf(dock).scale(20), 28);
      await t.tap(find.text('Two').last);
      await t.pumpAndSettle();
      expect(selected, 1);
    }
    await t.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(highContrast: true),
            child: Builder(
                builder: (c) => mozeApplyAppearance(
                    c,
                    const MozeAppearance(glass: MozeGlass.ultra),
                    const Text('protected'))))));
    expect(LiquidGlassScope.of(t.element(find.text('protected'))), isFalse);
  });
}
