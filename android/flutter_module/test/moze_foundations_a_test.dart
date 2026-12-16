import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/app_icon.dart';
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';
import 'package:openmausbot_flutter/widgets/moze_skeleton.dart';
import 'package:openmausbot_flutter/widgets/moze_remote_visual_scope.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

double _contrast(Color fg, Color bg) {
  final front = Color.alphaBlend(fg, bg).computeLuminance() + .05;
  final back = bg.computeLuminance() + .05;
  return math.max(front, back) / math.min(front, back);
}

const _capture = String.fromEnvironment('MOZE_THEME_GOLDENS');
const _frame = ValueKey('synthetic-control-surface');

Widget _window(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool black = false,
  bool reduce = false,
  double scale = 1,
  double width = 320,
  TargetPlatform platform = TargetPlatform.android,
}) =>
    MaterialApp(
      theme: buildMozeTheme(brightness, amoled: black, platform: platform),
      home: MediaQuery(
        data: MediaQueryData(
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduce,
        ),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: RepaintBoundary(
              key: _frame,
              child: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  for (final (mode, black) in [
    (Brightness.light, false),
    (Brightness.dark, false),
    (Brightness.dark, true),
  ]) {
    testWidgets('real theme ${mode.name}, black=$black: contrast and states',
        (t) async {
      final theme = buildMozeTheme(mode, amoled: black);
      expect(identical(theme, buildMozeTheme(mode, amoled: black)), isTrue);
      expect(theme.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<MozePredictiveBackPageTransitionsBuilder>());
      final scheme = theme.colorScheme;
      final page = SurfaceLevel.page.colorOf(scheme);
      final card = SurfaceLevel.card.colorOf(scheme);
      final floating = SurfaceLevel.floatingOf(scheme).colorOf(scheme);
      expect(page, theme.scaffoldBackgroundColor);
      expect(card, theme.cardTheme.color);
      expect(floating, theme.dialogTheme.backgroundColor);
      expect(floating, theme.popupMenuTheme.color);
      expect(page, isNot(card));
      if (black) {
        expect(page, Colors.black);
        expect(
            theme.bottomSheetTheme.modalBackgroundColor,
            buildMozeTheme(Brightness.dark, amoled: false)
                .scaffoldBackgroundColor);
      }
      expect(theme.textTheme.bodyLarge?.fontFamily, 'GoogleSans');
      expect(theme.textTheme.bodyLarge?.fontFamilyFallback,
          contains('NotoSansSC'));
      await t.pumpWidget(_window(const MozeStatusLabel('Running'),
          brightness: mode, black: black));
      final context = t.element(find.byType(MozeStatusLabel));
      final tones =
          MozeTone.values.map((tone) => MozeStyle.color(context, tone));
      final ratios = [
        for (final bg in [page, card, floating])
          for (final fg in [
            scheme.onSurface,
            scheme.onSurfaceVariant,
            ...tones
          ])
            _contrast(fg, bg),
      ];
      debugPrint(
          'theme ${mode.name} black=$black minText=${ratios.reduce(math.min)} '
          'focus=${_contrast(scheme.primary, page)} '
          'selected=${_contrast(scheme.onPrimary, scheme.primary)}');
      expect(ratios, everyElement(greaterThanOrEqualTo(4.5)));
      expect(_contrast(scheme.primary, page), greaterThanOrEqualTo(3));
      final raw = seededColorScheme(
          seedColor: const Color(0xFF007AFF), brightness: mode);
      debugPrint('glyph=${raw.primary.hex} fill=${scheme.primary.hex} '
          'original=${_contrast(raw.onPrimary, raw.primary)}');
      expect(_contrast(scheme.onPrimary, scheme.primary),
          greaterThanOrEqualTo(4.5));
      expect(theme.chipTheme.selectedColor, scheme.primary);
      expect(theme.progressIndicatorTheme.color, raw.primary);
      expect(theme.switchTheme.trackColor!.resolve({WidgetState.selected}),
          raw.primary);
      expect(theme.extension<MozeGlyphAccent>()!.color, raw.primary);
      await t.pumpWidget(_window(AppIcon(Icons.refresh, color: scheme.primary),
          brightness: mode, black: black));
      expect(t.widget<GlyphIcon>(find.byType(GlyphIcon)).color, raw.primary);
      final button = theme.segmentedButtonTheme.style!;
      const selected = {WidgetState.selected};
      const disabled = {WidgetState.selected, WidgetState.disabled};
      expect(button.foregroundColor!.resolve(selected), scheme.onPrimary);
      expect(button.foregroundColor!.resolve(disabled), theme.disabledColor);
      expect(button.backgroundColor!.resolve(selected), scheme.primary);
      expect(button.backgroundColor!.resolve(disabled), isNot(scheme.primary));
      expect(
          theme.textButtonTheme.style!.side!
              .resolve({WidgetState.focused})!.width,
          2);
      expect(theme.checkboxTheme.shape, isA<CircleBorder>());
      // RawChip itself applies the disabled opacity, exactly once.
      final chipInk = theme.chipTheme.labelStyle!.color! as WidgetStateColor;
      expect(chipInk.resolve(disabled), scheme.onSurface);
      expect(chipInk.resolve(selected), scheme.onPrimary);
      expect(theme.chipTheme.color!.resolve(disabled),
          SurfaceLevel.inset.colorOf(scheme));
      expect(theme.chipTheme.color!.resolve(selected), scheme.primary);
    });
  }

  testWidgets('search: a 48dp clear target, raised fill, and no IME mutation',
      (t) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    final calls = <String>[];
    Widget search(double width) => _window(
        SurfaceScope(
          level: SurfaceLevel.card,
          child: MozeSearchField(
            controller: controller,
            hint: '搜索工作区',
            focusNode: focus,
            onChanged: calls.add,
          ),
        ),
        scale: 2,
        width: width,
        brightness: Brightness.dark,
        black: true);
    await t.pumpWidget(search(412));
    final entry = find.byType(TextField);
    final theme = Theme.of(t.element(entry));
    final decoration = t.widget<TextField>(entry).decoration!;
    expect(decoration.fillColor, SurfaceLevel.block.colorOf(theme.colorScheme));
    expect((decoration.border! as AppInputBorder).borderRadius, AppRadius.full);
    await t.tap(entry);
    const editing = TextEditingValue(
      text: 'wenjian',
      selection: TextSelection.collapsed(offset: 7),
      composing: TextRange(start: 0, end: 7),
    );
    t.testTextInput.updateEditingValue(editing);
    await t.pumpWidget(search(320));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(controller.value, editing);
    expect(focus.hasFocus, isTrue);
    final clear = find.byType(IconButton);
    final rect = t.getRect(clear);
    expect(rect.size, const Size.square(48));
    await t.tapAt(rect.center.translate(0, 21));
    await t.pump();
    expect(controller.text, isEmpty);
    expect(calls, ['wenjian', '']);
    expect(focus.hasFocus, isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('selected setting, focus and disabled state are independent',
      (t) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    var calls = 0;
    Widget row(bool enabled) => _window(
        MozeSettingRow(
          title: '当前工作区 · Workspace 01',
          subtitle: 'Local',
          icon: Icons.devices_outlined,
          selected: true,
          enabled: enabled,
          onTap: () => calls++,
          focusNode: node,
        ),
        scale: 2,
        platform: TargetPlatform.macOS);
    await t.pumpWidget(row(true));
    expect(
        find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AppGlyphs.check),
        findsOneWidget);
    node.requestFocus();
    await t.pumpAndSettle();
    expect(node.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(calls, 1);
    await t.pumpWidget(row(false));
    await t.pumpAndSettle();
    expect(node.canRequestFocus, isFalse);
    await t.tap(find.byType(MozeSettingRow), warnIfMissed: false);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(calls, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('glyphs keep platform directions, label, fill and reduce motion',
      (t) async {
    Widget icons(bool selected, bool reduced, TargetPlatform platform) =>
        _window(
          Row(children: [
            const AppIcon(Icons.arrow_back, semanticLabel: 'Go back'),
            const AppIcon(Icons.schedule_outlined),
            const AppIcon(Icons.terminal),
            AppIcon(selected ? Icons.star : Icons.star_border,
                semanticLabel: 'Favourite'),
          ]),
          platform: platform,
          reduce: reduced,
        );
    await t.pumpWidget(icons(false, false, TargetPlatform.macOS));
    await t.pumpWidget(icons(true, false, TargetPlatform.macOS));
    await t.pump(const Duration(milliseconds: 110));
    double fraction() =>
        t
            .widget<GlyphIcon>(find.byWidgetPredicate(
                (w) => w is GlyphIcon && w.glyph == AppGlyphs.star))
            .fill ??
        0;
    final peak = fraction();
    expect(peak, inExclusiveRange(0, 1));
    await t.pumpWidget(icons(false, false, TargetPlatform.macOS));
    expect(fraction(), closeTo(peak, .001));
    await t.pump(const Duration(milliseconds: 50));
    expect(fraction(), lessThan(peak));
    expect(find.bySemanticsLabel('Favourite'), findsOneWidget);
    final glyphs =
        t.widgetList<GlyphIcon>(find.byType(GlyphIcon)).map((it) => it.glyph);
    expect(glyphs,
        containsAll([AppGlyphs.chevronBack, AppGlyphs.clock, AppGlyphs.logs]));
    await t.pumpWidget(icons(true, true, TargetPlatform.android));
    await t.pumpAndSettle();
    expect(find.byType(AnimatedGlyph), findsNothing);
    expect(fraction(), 1);
    expect(t.widget<GlyphIcon>(find.byType(GlyphIcon).first).glyph,
        AppGlyphs.arrowBack);
    expect(t.takeException(), isNull);
  });

  testWidgets('remote 406 uses original SVG and Material fallbacks only',
      (t) async {
    const controls = Row(children: [
      AppIcon(Icons.refresh, size: 26, semanticLabel: 'Retry'),
      AppIcon(Icons.terminal, size: 23, semanticLabel: 'Shell'),
    ]);
    await t.pumpWidget(_window(const MozeRemoteVisualScope(child: controls)));
    await t.pumpAndSettle();
    expect(find.byType(GlyphIcon), findsNothing);
    final asset = t.widget<SvgPicture>(find.byType(SvgPicture));
    expect((asset.bytesLoader as SvgAssetLoader).assetName,
        endsWith('assets/icons/refresh.svg'));
    expect(asset.width, 26);
    expect(asset.semanticsLabel, 'Retry');
    final fallback = t.widget<Icon>(find.byIcon(Icons.terminal));
    expect(fallback.size, 23);
    expect(fallback.semanticLabel, 'Shell');
    await t.pumpWidget(_window(controls));
    await t.pumpAndSettle();
    expect(find.byType(GlyphIcon), findsNWidgets(2));
    expect(t.takeException(), isNull);
  });

  testWidgets('remote icon rendering survives dialog and sheet routes',
      (t) async {
    const mark = AppIcon(Icons.refresh, semanticLabel: 'Retry');
    await t.pumpWidget(_window(MozeRemoteVisualScope(
      child: Builder(
          builder: (context) => Column(children: [
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const AlertDialog(content: mark),
                  ),
                  child: const Text('Dialog'),
                ),
                TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => const SizedBox(height: 72, child: mark),
                  ),
                  child: const Text('Sheet'),
                ),
              ])),
    )));
    for (final label in ['Dialog', 'Sheet']) {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
      expect(find.byType(GlyphIcon), findsNothing, reason: label);
      expect(find.byType(SvgPicture), findsOneWidget, reason: label);
      Navigator.of(t.element(find.byType(SvgPicture))).pop();
      await t.pumpAndSettle();
      expect(find.byType(SvgPicture), findsNothing, reason: label);
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('12 skeleton marks share one ticker that stops on reduce motion',
      (t) async {
    await t.pumpWidget(_window(const MozeBotListSkeleton(), scale: 2));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byType(MozeSkeletonBox), findsNWidgets(12));
    expect(t.binding.transientCallbackCount, 1);
    await t.pumpWidget(
        _window(const MozeBotListSkeleton(), scale: 2, reduce: true));
    await t.pumpAndSettle();
    expect(t.binding.transientCallbackCount, 0);
    await t.pumpWidget(_window(const MozeSkeletonBox(width: 60)));
    await t.pump(const Duration(milliseconds: 16));
    expect(t.binding.transientCallbackCount, 1);
    await t.pumpWidget(const SizedBox.shrink());
    expect(t.binding.transientCallbackCount, 0);
    expect(t.takeException(), isNull);
  });

  for (final (width, scale, mode, black, platform) in [
    (320.0, 2.0, Brightness.dark, true, TargetPlatform.android),
    (390.0, 1.0, Brightness.light, false, TargetPlatform.android),
    (490.0, 1.0, Brightness.dark, false, TargetPlatform.macOS),
  ]) {
    testWidgets('selection controls ${width}dp ${scale}x', (t) async {
      if (_capture.isNotEmpty) {
        await t.runAsync(() async {
          for (final entry in {
            'GoogleSans': 'assets/fonts/GoogleSans-Variable.ttf',
            'NotoSansSC': 'assets/fonts/NotoSansSC-Variable.ttf',
          }.entries) {
            await (FontLoader(entry.key)..addFont(rootBundle.load(entry.value)))
                .load();
          }
        });
      }
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await t.binding.setSurfaceSize(Size(width, 860));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_window(
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          MozeSearchField(
              controller: controller, hint: '搜索设置', onChanged: (_) {}),
          const MozeSectionHeader('工作区'),
          Card(
              margin: EdgeInsets.zero,
              child: Column(children: [
                MozeSettingRow(
                    title: '本机',
                    subtitle: '运行中 · 设备连接',
                    icon: Icons.devices,
                    selected: true,
                    onTap: () {}),
                Builder(
                    builder: (context) =>
                        MozeStyle.divider(context, indent: 44)),
                MozeSettingRow(
                    title: '已隐藏的机器人',
                    subtitle: '恢复到首页',
                    icon: Icons.visibility_off_outlined,
                    onTap: () {}),
                const Divider(indent: 44, height: 1),
                MozeSettingRow(
                    title: '后台任务',
                    icon: Icons.terminal,
                    trailing: Switch(value: true, onChanged: (_) {})),
                const Divider(indent: 44, height: 1),
                const MozeSettingRow(
                    title: '远端设备',
                    icon: Icons.lock,
                    enabled: false,
                    subtitle: '离线'),
              ])),
          const MozeSectionHeader('任务'),
          Wrap(spacing: 8, children: [
            ChoiceChip(
                label: const Text('全部'), selected: true, onSelected: (_) {}),
            ChoiceChip(
                label: const Text('待处理'), selected: false, onSelected: (_) {}),
            const ChoiceChip(
                label: Text('已完成'), selected: false, onSelected: null),
            const ChoiceChip(
                label: Text('仅本机'), selected: true, onSelected: null),
          ]),
          const SizedBox(height: 12),
          const MozeStatusLabel('正在上传',
              detail: '2 / 3',
              icon: Icons.file_upload_outlined,
              tone: MozeTone.active),
          const SizedBox(height: 8),
          const LinearProgressIndicator(value: .67),
          MozeFeedback(
              title: '上传失败',
              message: '设备已离线',
              error: true,
              actionLabel: '重试',
              onAction: () {}),
        ]),
        scale: scale,
        width: width,
        brightness: mode,
        black: black,
        platform: platform,
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('远端设备'), findsOneWidget);
      final locked = find.widgetWithText(ChoiceChip, '仅本机');
      final ink = t
          .widget<Ink>(find.descendant(of: locked, matching: find.byType(Ink)));
      final scheme = Theme.of(t.element(locked)).colorScheme;
      expect((ink.decoration! as ShapeDecoration).color,
          SurfaceLevel.inset.colorOf(scheme));
      if (_capture.isNotEmpty) {
        final boundary =
            t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
        await t.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$_capture/controls-${width.toInt()}.png')
              .writeAsBytes(png!.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }
}
