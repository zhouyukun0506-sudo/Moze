import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/moze_appearance.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';

const _shot = ValueKey('mobile-chrome-capture');
final _dock = find.byType(FloatingDock);
final _settings = find.byKey(const ValueKey('home-settings-button'));
final _workspace = find.byKey(const ValueKey('workspace-switcher'));

Future<void> _shotIfRequested(WidgetTester t, String name) async {
  final folder = Platform.environment['MOZE_MOBILE_CAPTURE'];
  if (folder == null) return;
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$folder/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _mount(WidgetTester t, double width, double scale,
    {MozeGlass glass = MozeGlass.standard, bool floating = true}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, width == 320 ? 660 : 844);
  t.view.viewPadding =
      t.view.padding = const FakeViewPadding(top: 32, bottom: 26);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  const events = MethodChannel('com.openmausbot.android/frontend/chat-events');
  t.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(events, (_) async => null);
  final profile = MozeAppearance(glass: glass, floating: floating);
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      mozeFrontendChannel,
      (c) async => switch (c.method) {
            'getLanguage' => 'zh',
            'getAppearance' => {'mode': 'light', 'custom': profile.encode()},
            'getHomeSnapshot' => {
                'running': true,
                'engines': 1,
                'bots': [
                  {'id': 'demo', 'name': '工作助手'}
                ],
                'threads': [
                  for (int i = 0; i < 12; i++)
                    {
                      'threadId': 't$i',
                      'botId': 'demo',
                      'title': '项目讨论 $i',
                      'botName': '工作助手'
                    }
                ],
              },
            'getActiveWorkspace' => {'mode': 'local'},
            'getComputerConnections' => <Object?>[],
            _ => null
          });
  addTearDown(() {
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(events, null);
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
    debugDefaultTargetPlatformOverride = null;
  });
  await t.runAsync(() async {
    for (final family in ['GoogleSans', 'NotoSansSC', 'MaterialIcons']) {
      final asset = family == 'MaterialIcons'
          ? 'fonts/MaterialIcons-Regular.otf'
          : 'assets/fonts/$family-Variable.ttf';
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    }
  });
  await t
      .pumpWidget(const RepaintBoundary(key: _shot, child: OpenMausBotApp()));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
  expect(LiquidGlassScope.of(t.element(_dock)), glass != MozeGlass.none);
}

Future<void> _toEnd(WidgetTester t, Finder list) async {
  final state = t.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)).first);
  for (int i = 0; i < 15; i++) {
    if (state.position.extentAfter < .5) break;
    await t.dragFrom(const Offset(130, 420), const Offset(0, -310));
    await t.pumpAndSettle();
  }
  expect(state.position.extentAfter, lessThan(.5));
}

void main() {
  for (final (width, scale, glass, floating) in [
    (390.0, 1.0, MozeGlass.standard, true),
    (320.0, 2.0, MozeGlass.ultra, true),
    (390.0, 1.0, MozeGlass.none, true),
    (320.0, 1.0, MozeGlass.none, false),
  ]) {
    final id =
        '${width.toInt()}-${scale.toInt()}-${glass.name}-${floating ? "float" : "fixed"}';
    testWidgets('$id device settings: last two rows clear the dock and open',
        (t) async {
      await _mount(t, width, scale, glass: glass, floating: floating);
      final dock = t.getRect(_dock);
      await t.tapAt(Offset(dock.width * .875, dock.center.dy));
      await t.pumpAndSettle();
      expect(t.widget<FloatingDock>(_dock).selectedIndex, 3);
      await _toEnd(t, find.byType(ListView).first);
      final help = find.widgetWithText(MozeSettingRow, '帮助');
      final about = find.widgetWithText(MozeSettingRow, '关于');
      final clearance = dock.top - t.getRect(about).bottom;
      debugPrint(
          '$id dock=$dock help=${t.getRect(help)} about=${t.getRect(about)} clearance=$clearance');
      await _shotIfRequested(t, 'devices-$id');
      expect(clearance, greaterThanOrEqualTo(10.0));
      for (final row in [help, about]) {
        expect(t.getRect(row).top, greaterThan(t.getRect(_workspace).bottom));
        expect(row.hitTestable(), findsOneWidget);
        await t.tap(row);
        await t.pumpAndSettle();
        expect(find.byType(HelpAboutPage), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        '$id home: separate targets, transparent scrollable gaps and clear tail',
        (t) async {
      await _mount(t, width, scale, glass: glass, floating: floating);
      final search = find.byTooltip('搜索');
      final add = find.byTooltip('新建助手');
      final quota = find.byKey(const ValueKey('home-plan-quota-button'));
      final header = [_workspace, search, quota, _settings, add];
      final bounds = header.map(t.getRect).toList();
      final searchField = find.byKey(const ValueKey('mobile-chats-search'));
      final top = t.getRect(searchField).top;
      await _shotIfRequested(t, 'home-$id');
      for (int i = 0; i < header.length; i++) {
        final rect = bounds[i];
        expect(rect.top, greaterThanOrEqualTo(32));
        expect(rect.bottom, lessThan(top));
        expect(rect.shortestSide, greaterThanOrEqualTo(44));
        expect(header[i].hitTestable(), findsOneWidget);
        if (i > 0) {
          expect(rect.left - bounds[i - 1].right, greaterThanOrEqualTo(4));
        }
      }
      final midpoint = (bounds[1].right + bounds[2].left) / 2;
      final gap = Offset(midpoint, bounds[2].center.dy);
      final list = find.byType(CustomScrollView).first;
      final state = t.state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first);
      final before = state.position.pixels;
      final gesture = await t.startGesture(gap);
      await gesture.moveBy(const Offset(0, -25));
      // The workspace summary above the search field grows at 200% text.
      // Pull far enough for the field to line up under the glass controls.
      await gesture.moveBy(Offset(
          0,
          gap.dy -
              t.getRect(searchField).center.dy +
              state.position.pixels -
              before));
      await t.pump(const Duration(milliseconds: 250));
      expect(state.position.pixels - before, greaterThan(30));
      expect(t.getRect(searchField).top, lessThan(bounds[3].bottom));
      expect(t.getRect(_settings), bounds[3]);
      await _shotIfRequested(t, 'behind-$id');
      await gesture.up();
      await t.pumpAndSettle();
      await _toEnd(t, list);
      expect(t.getRect(find.text('项目讨论 11')).bottom,
          lessThan(t.getRect(_dock).top));
      await t.tap(_settings);
      await t.pumpAndSettle();
      expect(find.byType(SettingsHubPage), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
