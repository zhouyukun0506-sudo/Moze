import 'package:fl_clash/ui/segmented_control.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

void main() {
  testWidgets(
      'Android phone keeps named mobile tabs and selection through rotation',
      (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    const ch = MethodChannel('com.openmausbot.android/frontend');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      return switch (c.method) {
        'getLanguage' => 'en',
        'getAppearance' => {'mode': 'light'},
        'getHomeSnapshot' => {
            'running': true,
            'bots': [
              {'id': 'demo', 'name': 'Synthetic bot'}
            ],
            'threads': [
              {
                'threadId': 't1',
                'botId': 'demo',
                'title': 'Sample conversation'
              }
            ],
            'engines': 1,
          },
        'getActiveWorkspace' => {'mode': 'local'},
        'getComputerConnections' => <Object?>[],
        _ => null,
      };
    });
    addTearDown(() {
      t.view.reset();
      debugDefaultTargetPlatformOverride = null;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, null);
    });
    await t.pumpWidget(const OpenMausBotApp());
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    final dock = find.byType(FloatingDock);
    expect(dock, findsOneWidget);
    await t.tap(find
        .descendant(of: dock, matching: find.text('Devices'))
        .hitTestable()
        .first);
    await settle();
    expect(t.widget<FloatingDock>(dock).selectedIndex, 3);
    t.view.physicalSize = const Size(844, 390);
    await settle();
    expect(t.widget<FloatingDock>(dock).selectedIndex, 3);
    expect(find.text('Search · Cmd+K'), findsNothing);
    t.view.physicalSize = const Size(390, 844);
    await settle();
    expect(t.widget<FloatingDock>(dock).selectedIndex, 3);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('narrow large text shows both home work shortcuts', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 844);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    const ch = MethodChannel('com.openmausbot.android/frontend');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ch,
        (c) async => switch (c.method) {
              'getAppearance' => {'mode': 'light'},
              'getLanguage' => 'zh',
              'getHomeSnapshot' => {
                  'running': true,
                  'bots': [
                    {'id': 'demo', 'name': '示例'}
                  ],
                  'engines': 1,
                },
              'getActiveWorkspace' => {'mode': 'local'},
              'getComputerConnections' => [
                  {'id': 'qa-mac', 'label': '示例 Mac', 'online': true}
                ],
              _ => null,
            });
    addTearDown(() {
      t.view.reset();
      t.platformDispatcher.clearTextScaleFactorTestValue();
      debugDefaultTargetPlatformOverride = null;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, null);
    });
    await t.pumpWidget(const OpenMausBotApp());
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final task = find.byKey(const ValueKey('open-work-center'));
    final project = find.byKey(const ValueKey('open-projects'));
    expect(task, findsOneWidget);
    expect(project, findsOneWidget);
    expect(t.getRect(task).bottom, lessThanOrEqualTo(t.getRect(project).top));
    final header = find.descendant(
        of: find.byKey(const ValueKey('workspace-switcher')),
        matching: find.text('本机工作区'));
    expect(t.renderObject<RenderParagraph>(header).didExceedMaxLines, isFalse);
    expect(t.takeException(), isNull);
    final dock = find.byType(FloatingDock);
    final dockBounds = t.getRect(dock);
    await t.tapAt(Offset(
        dockBounds.left + dockBounds.width * 0.375, dockBounds.center.dy));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final facets = find.byKey(const ValueKey('mobile-workspace-facets'));
    expect(facets, findsOneWidget);
    for (final (key, text) in [
      ('boards', '画板'),
      ('files', '文件'),
      ('tasks', '任务'),
      ('inbox', '收件箱'),
      ('vps', '网站')
    ]) {
      final option = find.byKey(ValueKey('workspace-facet-$key'));
      expect(option, findsOneWidget);
      final label = find.descendant(of: option, matching: find.text(text));
      expect(t.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse);
    }
    final site = find.byKey(const ValueKey('workspace-facet-vps'));
    await t.ensureVisible(site);
    await t.pump();
    await t.tap(site.hitTestable().first);
    await t.pump(const Duration(milliseconds: 300));
    expect(t.widget<SegmentedControl<String>>(facets).value, 'vps');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
