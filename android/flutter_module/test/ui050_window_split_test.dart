import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show HomeShell;
import 'package:openmausbot_flutter/widgets/moze_desktop_chat_split.dart';

class _TracePaint extends CustomPainter {
  _TracePaint(this.onPaint);
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xff6f72c4));
  }

  @override
  bool shouldRepaint(_TracePaint oldDelegate) => false;
}

void main() {
  testWidgets(
      'continuous window resize reuses the sidebar layer and keeps the same editor',
      (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1180, 780);
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
    });

    var paints = 0;
    final trace = _TracePaint(() => paints++);
    const center = ValueKey('desktop-center-pane');
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LayoutBuilder(
            builder: (context, box) => MozeDesktopChatSplit(
                  expanded: box.maxWidth >= 840,
                  sidebar: CustomPaint(
                      painter: trace, child: const SizedBox.expand()),
                  content: const TextField(),
                )),
      ),
    ));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '保留草稿');
    await t.pump();
    final editor = t.state<EditableTextState>(find.byType(EditableText));
    final focus = FocusManager.instance.primaryFocus;
    final baseline = paints;
    for (final width in [
      1120,
      1040,
      960,
      880,
      840,
      880,
      960,
      1040,
      1120,
      1180
    ]) {
      t.view.physicalSize = Size(width.toDouble(), 780);
      await t.pump(const Duration(milliseconds: 16));
      expect(t.getTopLeft(find.byKey(center)).dx, 268);
      expect(t.getSize(find.byKey(center)).width, width - 268);
    }
    expect(paints - baseline, 0,
        reason: 'same width sidebar should retain its layer');
    for (final width in [839, 760, 560, 480, 460, 480, 560, 839, 840, 1180]) {
      t.view.physicalSize = Size(width.toDouble(), 560);
      await t.pump(const Duration(milliseconds: 16));
      expect(t.getSize(find.byKey(center)).width, greaterThanOrEqualTo(400));
      expect(
          t.state<EditableTextState>(find.byType(EditableText)), same(editor));
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(editor.widget.controller.text, '保留草稿');
    }
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.byKey(center)).dx, 268);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Mac mini frame at 200% keeps Cmd+K and routes a single compact toggle',
      (t) async {
    const frontend = MethodChannel('com.openmausbot.android/frontend');
    const window = MethodChannel('app.moze.macos/window');
    const palette = ValueKey('command-palette-input');
    final messenger = t.binding.defaultBinaryMessenger;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1180, 780);
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      messenger.setMockMethodCallHandler(window, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
    });
    int toggles = 0;
    messenger.setMockMethodCallHandler(window, (call) async {
      if (call.method == 'toggleCompact') toggles++;
      return {'compact': toggles.isOdd, 'available': true, 'reason': ''};
    });
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return {
          'running': true,
          'bots': [
            {'id': 'synthetic', 'name': 'Fixture', 'threadId': 'one'}
          ]
        };
      }
      if (call.method == 'getSurfaceSnapshot') return <String, Object?>{};
      return null;
    });
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: HomeShell(
          onThemeChanged: (_) {},
          appearanceMode: 'light',
          language: 'en',
          onLanguageChanged: (_) {}),
    ));
    await t.pumpAndSettle();
    final shell = t.state(find.byType(HomeShell));
    for (final size in [const Size(480, 560), const Size(460, 420)]) {
      t.view.physicalSize = size;
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
          find
              .byKey(const ValueKey('desktop-workspace-switcher'))
              .hitTestable(),
          findsOneWidget);
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect(find.byKey(palette).hitTestable(), findsOneWidget);
    await t.enterText(find.byKey(palette), 'compact');
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(toggles, 1);
    expect(find.byKey(palette), findsNothing);
    t.view.physicalSize = const Size(1180, 780);
    await t.pumpAndSettle();
    expect(t.state(find.byType(HomeShell)), same(shell));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
