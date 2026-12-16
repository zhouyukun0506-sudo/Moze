import 'dart:ui' show PointerDeviceKind;
import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show OpenMausBotApp;
import 'package:openmausbot_flutter/widgets/moze_appearance.dart';
import 'package:openmausbot_flutter/widgets/moze_appearance_editor.dart';
import 'package:openmausbot_flutter/widgets/moze_primitives.dart';

void main() {
  testWidgets(
      'desktop settings stay clickable while changing glass and native sidebar blur',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(980, 748);
    const profile = MozeAppearance(
      seed: 0xffff2d55,
      glass: MozeGlass.ultra,
      sidebarBlur: true,
    );
    var saved = profile.encode();
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'getAppearance') {
        return {'mode': 'light', 'custom': saved};
      }
      if (call.method == 'getLanguage') return 'en';
      if (call.method == 'setAppearance') {
        saved = (call.arguments as Map)['custom'] as String;
        calls.add(saved);
        return true;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      tester.view.reset();
      debugDefaultTargetPlatformOverride = null;
    });
    await tester
        .pumpWidget(const OpenMausBotApp(window: {'route': 'appearance'}));
    await tester.pumpAndSettle();
    final editor = find.byType(MozeAppearanceEditor);
    final before = tester.state(editor);
    final blur = find.byKey(const ValueKey('theme-sidebarBlur'));
    await tester.scrollUntilVisible(blur, 240,
        scrollable: find.byType(Scrollable).first);
    await Scrollable.ensureVisible(tester.element(blur), alignment: .48);
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    for (var index = 0; index < 6; index++) {
      final p = tester.getCenter(blur);
      await mouse.moveTo(p);
      await mouse.down(p);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 12));
      await tester.pump(const Duration(milliseconds: 12));
      expect(calls.length, index + 1);
      expect(MozeAppearance.decode(saved).sidebarBlur, index.isOdd);
      expect(tester.state(editor), same(before));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(MozeAppearance.decode(saved).glass, MozeGlass.ultra);
    expect(tester.widget<MozeAppearanceEditor>(editor).appearance.seed,
        profile.seed);
    expect(find.byType(FloatingDock), findsNothing);
    expect(tester.widget<LiquidGlassHost>(find.byType(LiquidGlassHost)).enabled,
        isFalse,
        reason:
            'The macOS shell never mounts a glass dock. Do not capture its entire layer tree.');
    expect(MozeAppearanceScope.blurSidebar(tester.element(editor)), isTrue);
  });
  testWidgets(
      'Android dock keeps its ultra capture when the desktop host is idle',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const p = MozeAppearance(glass: MozeGlass.ultra, sidebarBlur: true);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => mozeApplyAppearance(context, p, child!),
      home: const Text('Android'),
    ));
    expect(tester.widget<LiquidGlassHost>(find.byType(LiquidGlassHost)).enabled,
        isTrue);
    expect(LiquidGlassScope.qualityOf(tester.element(find.text('Android'))),
        LiquidGlassQuality.ultra);
  });
}
