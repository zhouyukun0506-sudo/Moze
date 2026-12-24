// SPDX-License-Identifier: GPL-3.0-only
// FlClash v0.9.6-pre.4 lib/views/{theme,theme_color,theme_text_scale,font_family}.dart.
// Moze 2026-12-14: Flutter host preferences, native fonts, legacy AMOLED mode,
// reversible edits and accessible grouped controls. See fl_style/NOTICE.md.
import 'dart:async';
import 'dart:math' as math;
import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/theme_palette.dart';
import 'package:fl_clash/ui/theme_preview.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'moze_anchored_menu.dart';
import 'moze_appearance.dart';
import 'moze_primitives.dart';
import 'moze_product_components.dart';
import 'moze_settings_layout.dart';
import 'moze_theme.dart';
import '../core/moze_diagnostics_log.dart';

String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

String _familyName(BuildContext context, String font) => switch (font) {
      'system' => _t(context, 'System font', '系统字体'),
      'GoogleSans' => 'Google Sans',
      'NotoSansSC' => 'Noto Sans SC',
      _ => font,
    };

ColorScheme _scheme(MozeAppearance appearance, Brightness brightness,
        {bool? black}) =>
    buildMozeTheme(brightness,
            amoled: black ?? appearance.black, appearance: appearance)
        .colorScheme;

class MozeAppearanceEditor extends StatefulWidget {
  const MozeAppearanceEditor(
      {super.key,
      required this.mode,
      required this.appearance,
      required this.onMode,
      required this.onSave});
  final String mode;
  final MozeAppearance appearance;
  final ValueChanged<String> onMode;
  final Future<void> Function(MozeAppearanceEdit) onSave;
  @override
  State<MozeAppearanceEditor> createState() => _MozeAppearanceEditorState();
}

class _MozeAppearanceEditorState extends State<MozeAppearanceEditor> {
  MozeAppearance get _profile => widget.appearance;
  void _mutate(MozeAppearanceEdit edit) => unawaited(widget.onSave(edit));

  void _change(String key, Object? value) =>
      _mutate((p) => p.withValue(key, value));
  String tr(String en, String zh) => _t(context, en, zh);

  Future<bool> _confirm(String title, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(title: Text(title), actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('Cancel', '取消'))),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error),
              child: Text(action)),
        ]),
      ) ??
      false;

  Future<void> _resetColors() async {
    if (await _confirm(tr('Reset the color palette and style?', '恢复默认色板和配色风格？'),
            tr('Reset', '重置')) &&
        mounted) {
      _mutate((p) => p.update({
            'seed': 0xff007aff,
            'systemAccent': false,
            'colors': MozeAppearance.palette,
            'style': 'vivid'
          }));
    }
  }

  Future<void> _chooseColor([int? old]) async {
    final next = await showModalBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 560),
        builder: (_) =>
            _ColorSheet(profile: _profile, original: old ?? _profile.accent));
    if (next == null || !mounted) return;
    _mutate((p) => old == null ? p.addColor(next) : p.editColor(old, next));
  }

  Future<void> _menu(BuildContext anchor, int old, [Offset? point]) async {
    final edit = await showMozeAnchoredMenu<bool>(
        context: anchor,
        globalPosition: point,
        items: [
          PopupMenuItem(value: true, child: Text(tr('Edit color', '编辑颜色'))),
          PopupMenuItem(
              value: false,
              child: Text(tr('Delete color', '删除颜色'),
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error))),
        ]);
    if (!mounted || edit == null) return;
    if (edit) {
      await _chooseColor(old);
      return;
    }
    if (await _confirm(tr('Remove ${Color(old).hex}?', '删除 ${Color(old).hex}？'),
            tr('Remove', '删除')) &&
        mounted) {
      _mutate((p) => p.editColor(old, null));
    }
  }

  Future<void> _chooseFont() async {
    final font = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 560),
        builder: (_) => _FontSheet(selected: _profile.font));
    if (font != null && mounted) _change('font', font);
  }

  Widget _section(IconData icon, String label, Widget child, {Widget? action}) {
    final colors = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 20, 4, 8),
          child: Row(children: [
            AppIcon(icon,
                size: 18, color: colors.onSurfaceVariant, listLeading: true),
            const SizedBox(width: 8),
            Expanded(
                child: Semantics(
                    header: true,
                    child: Text(label,
                        style: AppTextStyle.subheadline
                            .of(context, emphasized: true)
                            .copyWith(color: colors.onSurfaceVariant)))),
            if (action != null) action,
          ])),
      child
    ]);
  }

  Widget _choices<T>(String key, T selected, List<(T, String, Widget)> values,
      ValueChanged<T> onTap) {
    return SettingsGroup(
        child: Column(children: [
      for (final (i, row) in values.indexed) ...[
        if (i > 0) MozeStyle.divider(context, indent: 68),
        ElasticPress(
            child: ListTile(
          key: ValueKey('theme-$key-${row.$1}'),
          leading: ExcludeSemantics(child: MiniScreenThumb(screen: row.$3)),
          selected: selected == row.$1,
          title: Text(row.$2),
          trailing: selected == row.$1 ? const AppIcon(Icons.check) : null,
          onTap: () => onTap(row.$1),
        )),
      ],
    ]));
  }

  Widget _switch(String key, String label, bool enabled) {
    return SettingsGroup(
        child: MozeSettingRow(
      key: ValueKey('theme-$key'),
      title: label,
      onTap: () => _change(key, !enabled),
      trailing: Switch(value: enabled, onChanged: (v) => _change(key, v)),
    ));
  }

  Widget _colors() {
    final colors = Theme.of(context).colorScheme;
    final styles = {
      ColorStyle.vivid: tr('Vivid', '鲜艳'),
      ColorStyle.tinted: tr('Tinted', '着色'),
      ColorStyle.soft: tr('Soft', '柔和'),
      ColorStyle.monochrome: tr('Monochrome', '单色')
    };
    return _section(
        Icons.palette_outlined,
        tr('Theme color', '主题色'),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SettingsGroup(
              child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: LayoutBuilder(builder: (context, c) {
                    final columns =
                        math.max(1, ((c.maxWidth + 6) / 50).floor());
                    final gap = columns > 1
                        ? ((c.maxWidth - 44 * columns) / (columns - 1))
                            .floorToDouble()
                        : 0.0;
                    return Wrap(spacing: gap, runSpacing: gap, children: [
                      for (final color in <int?>[null, ..._profile.colors])
                        Builder(
                            builder: (anchor) => _Dot(
                                  color: Color(color ?? _profile.nativeAccent),
                                  isSystem: color == null,
                                  selected: color == null
                                      ? _profile.systemAccent
                                      : !_profile.systemAccent &&
                                          _profile.seed == color,
                                  choose: () => _mutate((p) => p.update({
                                        'systemAccent': color == null,
                                        if (color != null) 'seed': color
                                      })),
                                  menu: color == null
                                      ? null
                                      : (point) => _menu(anchor, color, point),
                                )),
                      if (_profile.colors.length < MozeAppearance.maxColors)
                        SizedBox.square(
                            dimension: 44,
                            child: IconButton(
                              key: const ValueKey('theme-color-add'),
                              tooltip: tr('Add color', '添加颜色'),
                              onPressed: () => _chooseColor(),
                              icon: DecoratedBox(
                                  decoration: ShapeDecoration(
                                      color: colors.surfaceContainerHighest,
                                      shape: AppShape.circle),
                                  child: const Center(
                                      child: AppIcon(Icons.add, size: 20))),
                            )),
                    ]);
                  }))),
          const SizedBox(height: 8),
          SettingsGroup(
              child: Builder(
                  builder: (anchor) => MozeSettingRow(
                      key: const ValueKey('theme-style'),
                      title: tr('Color style', '配色风格'),
                      trailing: Text(styles[_profile.style]!,
                          style: TextStyle(color: colors.onSurfaceVariant)),
                      onTap: () async {
                        final style = await showMozeAnchoredMenu<ColorStyle>(
                            context: anchor,
                            items: [
                              for (final entry in styles.entries)
                                CheckedPopupMenuItem(
                                    value: entry.key,
                                    checked: entry.key == _profile.style,
                                    child: Text(entry.value)),
                            ]);
                        if (mounted && style != null) {
                          _change('style', style.name);
                        }
                      }))),
        ]),
        action: _profile.defaultPalette
            ? null
            : IconButton(
                key: const ValueKey('theme-reset-colors'),
                tooltip: tr('Reset palette', '重置色板'),
                onPressed: _resetColors,
                icon: const AppIcon(Icons.refresh)));
  }

  @override
  Widget build(BuildContext context) {
    final p = _profile;
    final amoled = widget.mode == 'amoled';
    final dark = _scheme(p, Brightness.dark, black: amoled || p.black);
    final light = _scheme(p, Brightness.light);
    final scheme = switch (widget.mode) {
      'dark' || 'amoled' => dark,
      'light' => light,
      _ => MediaQuery.platformBrightnessOf(context) == Brightness.dark
          ? dark
          : light,
    };
    final glass = p.glass != MozeGlass.none;
    final motion = p.slide ? TabAnimation.slide : TabAnimation.fade;
    MiniScreen mini(
            {ColorScheme? palette,
            bool? floating,
            bool? frosted,
            TabAnimation? switching}) =>
        MiniScreen(
          colorScheme: palette ?? scheme,
          floatingBar: floating ?? p.floating,
          liquidGlass: frosted ?? glass,
          selected: switching == null && frosted == null ? 0 : 1,
          previous: switching == null ? null : 0,
          progress: switching == null ? 1 : .55,
          tabAnimation: switching ?? motion,
        );
    final modes = <(String, String, Widget)>[
      (
        'system',
        tr('Follow system', '跟随系统'),
        MiniSplitScreen(light: mini(palette: light), dark: mini(palette: dark))
      ),
      ('light', tr('Light', '浅色'), mini(palette: light)),
      (
        'dark',
        tr('Dark', '深色'),
        mini(palette: _scheme(p, Brightness.dark, black: false))
      ),
      (
        'amoled',
        'AMOLED',
        mini(palette: _scheme(p, Brightness.dark, black: true))
      ),
    ];
    return SettingsPaneList(children: [
      ThemeLivePreview(
          key: const ValueKey('theme-preview'),
          colorScheme: scheme,
          floatingBar: p.floating,
          liquidGlass: glass,
          tabAnimation: motion),
      _section(
          Icons.brightness_auto_outlined,
          tr('Theme mode', '主题模式'),
          SettingsGroup(
              child: RadioGroup<String>(
            groupValue: widget.mode,
            onChanged: (value) {
              if (value != null && value != widget.mode) widget.onMode(value);
            },
            child: Column(children: [
              for (final (i, option) in modes.indexed) ...[
                if (i > 0) MozeStyle.divider(context, indent: 68),
                RadioListTile<String>(
                  key: ValueKey('theme-mode-${option.$1}'),
                  value: option.$1,
                  selected: widget.mode == option.$1,
                  title: Text(option.$2),
                  secondary: ExcludeSemantics(
                      child: MiniScreenThumb(screen: option.$3)),
                  contentPadding:
                      const EdgeInsetsDirectional.only(start: 12, end: 4),
                  controlAffinity: ListTileControlAffinity.trailing,
                ),
              ]
            ]),
          ))),
      _section(
          Icons.contrast_outlined,
          tr('Dark appearance', '暗色外观'),
          _choices<bool>('black', amoled || p.black, [
            (
              false,
              tr('Standard', '标准'),
              mini(palette: _scheme(p, Brightness.dark, black: false))
            ),
            (
              true,
              tr('Pure black', '纯黑'),
              mini(palette: _scheme(p, Brightness.dark, black: true))
            ),
          ], (value) {
            if (amoled && !value) widget.onMode('dark');
            _change('black', value);
          })),
      _colors(),
      _section(
          Icons.layers_outlined,
          tr('Navigation bar', '导航栏样式'),
          _choices(
              'floating',
              p.floating,
              [
                (true, tr('Floating', '悬浮'), mini(floating: true)),
                (false, tr('Docked', '固定'), mini(floating: false)),
              ],
              (value) => _change('floating', value))),
      _section(
          Icons.animation_outlined,
          tr('Tab animation', '标签切换动画'),
          _choices(
              'slide',
              p.slide,
              [
                (true, tr('Slide', '滑动'), mini(switching: TabAnimation.slide)),
                (false, tr('Fade', '淡入淡出'), mini(switching: TabAnimation.fade)),
              ],
              (value) => _change('slide', value))),
      _section(
          Icons.blur_on,
          tr('Liquid glass', '液态玻璃'),
          _choices(
              'glass',
              p.glass,
              [
                (
                  MozeGlass.none,
                  tr('Off', '关闭'),
                  mini(floating: true, frosted: false)
                ),
                (
                  MozeGlass.standard,
                  tr('Standard', '标准'),
                  mini(floating: true, frosted: true)
                ),
                (
                  MozeGlass.ultra,
                  tr('Ultra', '超清'),
                  mini(floating: true, frosted: true)
                ),
              ],
              (value) => _change('glass', value.name))),
      if (Theme.of(context).platform == TargetPlatform.macOS)
        _section(
            Icons.view_sidebar_outlined,
            tr('Sidebar', '侧边栏'),
            _switch(
                'sidebarBlur', tr('Background blur', '背景模糊'), p.sidebarBlur)),
      _section(Icons.apps, tr('List icons', '列表图标'),
          _switch('filledIcons', tr('Filled icons', '填充图标'), p.filledIcons)),
      _section(
          Icons.font_download_outlined,
          tr('Font family', '字体'),
          SettingsGroup(
            child: ElasticPress(
                child: ListTile(
              key: const ValueKey('theme-font'),
              leading: Text('Aa',
                  style: AppTextStyle.headline.of(context).copyWith(
                      fontFamily: p.font == 'system' ? null : p.font)),
              title: Text(_familyName(context, p.font)),
              trailing: const AppIcon(Icons.chevron_right),
              onTap: _chooseFont,
            )),
          )),
      _section(
        Icons.text_fields,
        tr('Text size', '文字缩放'),
        _ScaleSetting(profile: p, change: (scale) => _change('scale', scale)),
        action: p.scale != null && p.scale != 1
            ? IconButton(
                key: const ValueKey('theme-scale-reset'),
                tooltip: tr('Reset text size', '重置字号'),
                onPressed: () => _change('scale', 1),
                icon: const AppIcon(Icons.refresh),
              )
            : null,
      ),
    ]);
  }
}

class _Dot extends StatelessWidget {
  const _Dot(
      {required this.color,
      required this.isSystem,
      required this.selected,
      required this.choose,
      required this.menu});
  final Color color;
  final bool isSystem, selected;
  final VoidCallback choose;
  final void Function(Offset?)? menu;
  @override
  Widget build(BuildContext context) {
    final label = isSystem ? _t(context, 'System accent', '系统强调色') : color.hex;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return Semantics(
        selected: selected,
        button: true,
        label: label,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          triggerMode: TooltipTriggerMode.manual,
          child: GestureDetector(
            onSecondaryTapDown:
                menu == null ? null : (e) => menu!(e.globalPosition),
            child: ElasticPress(
                child: InkWell(
              key: ValueKey('theme-swatch-${isSystem ? 'system' : color.hex}'),
              customBorder: AppShape.circle,
              onTap: choose,
              onLongPress: menu == null ? null : () => menu!(null),
              child: SizedBox.square(
                  dimension: 44,
                  child: Stack(alignment: Alignment.center, children: [
                    AnimatedOpacity(
                        duration: duration,
                        opacity: selected ? 1 : 0,
                        child: DecoratedBox(
                            decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: color, width: 2.5)),
                            child: const SizedBox.expand())),
                    SizedBox.square(
                        dimension: 32,
                        child: DecoratedBox(
                            decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: color,
                                border: Border.all(
                                    width: .5,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .outlineVariant)))),
                    if (isSystem)
                      Positioned(
                          bottom: 0,
                          right: 0,
                          child: Container(
                              alignment: Alignment.center,
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest),
                              child: const AppIcon(Icons.colorize, size: 12))),
                    AnimatedScale(
                        duration: duration,
                        scale: selected ? 1 : 0,
                        curve: Curves.easeOutBack,
                        child: AppIcon(Icons.check,
                            size: 18,
                            color:
                                ThemeData.estimateBrightnessForColor(color) ==
                                        Brightness.dark
                                    ? Colors.white
                                    : Colors.black)),
                  ])),
            )),
          ),
        ));
  }
}

class _ColorSheet extends StatefulWidget {
  const _ColorSheet({required this.profile, required this.original});
  final MozeAppearance profile;
  final int original;
  @override
  State<_ColorSheet> createState() => _ColorSheetState();
}

class _ColorSheetState extends State<_ColorSheet> {
  late final _color = ValueNotifier<Color>(Color(widget.original));
  late final _text = TextEditingController(text: _color.value.hex.substring(1));
  bool _valid = true;
  @override
  void initState() {
    super.initState();
    _color.addListener(_reflect);
  }

  void _reflect() {
    if (MozeAppearance.parseColor(_text.text) != _color.value.toARGB32()) {
      final hex = _color.value.hex.substring(1);
      _text.value = TextEditingValue(
          text: hex, selection: TextSelection.collapsed(offset: hex.length));
    }
    if (!_valid) setState(() => _valid = true);
  }

  @override
  void dispose() {
    _color.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gesture = MediaQuery.systemGestureInsetsOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final available = MediaQuery.sizeOf(context).height - keyboard;
    return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: keyboard),
          child: SizedBox(
              height: math.min(640, math.max(0, available * .9)),
              child: ListView(
                padding: EdgeInsets.fromLTRB(math.max(16, gesture.left), 12,
                    math.max(16, gesture.right), 24),
                children: [
                  Row(children: [
                    IconButton(
                        onPressed: () => Navigator.pop(context),
                        tooltip: _t(context, 'Cancel', '取消'),
                        icon: const AppIcon(Icons.close)),
                    Expanded(
                        child: Text(_t(context, 'Custom color', '自定义颜色'),
                            textAlign: TextAlign.center,
                            style: AppTextStyle.headline.of(context))),
                    IconButton(
                        key: const ValueKey('theme-color-confirm'),
                        tooltip: _t(context, 'Use color', '使用此颜色'),
                        onPressed: _valid
                            ? () =>
                                Navigator.pop(context, _color.value.toARGB32())
                            : null,
                        icon: const AppIcon(Icons.check)),
                  ]),
                  const SizedBox(height: 12),
                  SettingsGroup(
                      child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: SettingsActionLine(
                            threshold: 310,
                            content: ValueListenableBuilder(
                                valueListenable: _color,
                                builder: (context, color, _) {
                                  final p = widget.profile.update({
                                    'systemAccent': false,
                                    'seed': color.toARGB32()
                                  });
                                  return Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      spacing: 10,
                                      children: [
                                        for (final b
                                            in Brightness.values.reversed)
                                          SizedBox(
                                              width: 72,
                                              height: 96,
                                              child: ClipRSuperellipse(
                                                  borderRadius: AppRadius.md,
                                                  child: MiniScreen(
                                                      colorScheme:
                                                          _scheme(p, b),
                                                      floatingBar: p.floating,
                                                      liquidGlass: p.glass !=
                                                          MozeGlass.none))),
                                      ]);
                                }),
                            action: SizedBox(
                                width: 144,
                                child: TextField(
                                  key: const ValueKey('theme-color-hex'),
                                  controller: _text,
                                  autocorrect: false,
                                  textCapitalization:
                                      TextCapitalization.characters,
                                  decoration: InputDecoration(
                                      prefixText: '#',
                                      labelText: 'HEX',
                                      errorText: _valid
                                          ? null
                                          : _t(context, 'Six hex digits',
                                              '输入 6 位色值')),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                        RegExp('[0-9a-fA-F]')),
                                    LengthLimitingTextInputFormatter(6)
                                  ],
                                  onChanged: (text) {
                                    final parsed =
                                        MozeAppearance.parseColor(text);
                                    if (_valid != (parsed != null)) {
                                      setState(() => _valid = parsed != null);
                                    }
                                    if (parsed != null) {
                                      _color.value = Color(parsed);
                                    }
                                  },
                                )),
                          ))),
                  const SizedBox(height: 20),
                  Palette(controller: _color),
                ],
              )),
        ));
  }
}

class _FontSheet extends StatefulWidget {
  const _FontSheet({required this.selected});
  final String selected;
  @override
  State<_FontSheet> createState() => _FontSheetState();
}

class _FontSheetState extends State<_FontSheet> {
  List<String>? _fonts;
  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    List<String>? choices;
    try {
      choices = await mozeFrontendChannel
          .invokeListMethod<String>('getAppearanceFonts')
          .timeout(const Duration(seconds: 4));
    } catch (e, st) {
          /* A platform without a font catalog keeps the bundled families. */
          mozeLog.warn('moze_appearance_editor', 'caught exception in moze_appearance_editor.Duration', e, st);
        }
    if (mounted) {
      setState(() => _fonts = {
            ...MozeAppearance.fonts,
            ...?choices?.where(MozeAppearance.validFamily)
          }.toList());
    }
  }

  @override
  Widget build(BuildContext context) {
    final fonts = _fonts ?? MozeAppearance.fonts;
    return SafeArea(
        top: false,
        child: FractionallySizedBox(
            heightFactor: .84,
            child: Column(children: [
              Row(children: [
                IconButton(
                    tooltip: _t(context, 'Close', '关闭'),
                    icon: const AppIcon(Icons.close),
                    onPressed: () => Navigator.pop(context)),
                Expanded(
                    child: Text(_t(context, 'Font family', '字体'),
                        style: AppTextStyle.headline.of(context))),
              ]),
              if (_fonts == null) const LinearProgressIndicator(),
              Expanded(
                  child: ListView.builder(
                itemCount: fonts.length,
                scrollCacheExtent: const ScrollCacheExtent.pixels(48),
                itemBuilder: (context, i) {
                  final font = fonts[i];
                  return ListTile(
                      key: ValueKey('theme-font-$font'),
                      title: Text(_familyName(context, font),
                          style: TextStyle(
                              fontFamily: font == 'system' ? null : font)),
                      selected: font == widget.selected,
                      trailing: font == widget.selected
                          ? const AppIcon(Icons.check)
                          : null,
                      onTap: () => Navigator.pop(context, font));
                },
              )),
            ])));
  }
}

class _ScaleSetting extends StatefulWidget {
  const _ScaleSetting({required this.profile, required this.change});
  final MozeAppearance profile;
  final ValueChanged<double?> change;
  @override
  State<_ScaleSetting> createState() => _ScaleSettingState();
}

class _ScaleSettingState extends State<_ScaleSetting> {
  double? _draft;
  @override
  Widget build(BuildContext context) {
    final p = widget.profile;
    final system = MediaQuery.textScalerOf(context).scale(16) / 16;
    final size = _draft ?? p.scale ?? system;
    final percent = '${(size * 100).round()}%';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SegmentedControl<bool>(
          segments: [
            (false, _t(context, 'System', '跟随系统')),
            (true, _t(context, 'Custom', '自定义'))
          ],
          keyFor: (v) => ValueKey('theme-scale-$v'),
          value: p.scale != null,
          onChanged: (v) {
            setState(() => _draft = null);
            widget.change(v ? p.lastScale : null);
          }),
      const SizedBox(height: 6),
      SettingsGroup(
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                      child: AnimatedSize(
                    alignment: Alignment.topLeft,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: MediaQuery(
                        data: MediaQuery.of(context)
                            .copyWith(textScaler: TextScaler.linear(size)),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Aa',
                                  style: AppTextStyle.title3.of(context)),
                              Text(
                                  _t(context, 'Messages and tasks',
                                      '对话与任务的文字大小'),
                                  style: AppTextStyle.subheadline.of(context)),
                            ])),
                  )),
                  const SizedBox(width: 8),
                  DecoratedBox(
                      decoration: ShapeDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                          shape: AppShape.full),
                      child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          child: Text(percent,
                              style: AppTextStyle.footnote
                                  .of(context, emphasized: true))))
                ]),
                MediaQuery.withNoTextScaling(
                    child: Row(children: [
                  Text('A', style: AppTextStyle.footnote.of(context)),
                  Expanded(
                      child: Slider(
                    key: const ValueKey('theme-scale-slider'),
                    value: size
                        .clamp(MozeAppearance.minScale, MozeAppearance.maxScale)
                        .toDouble(),
                    min: MozeAppearance.minScale,
                    max: MozeAppearance.maxScale,
                    divisions: 12,
                    label: percent,
                    onChanged: p.scale == null
                        ? null
                        : (v) => setState(() => _draft = v),
                    onChangeEnd: (v) {
                      setState(() => _draft = null);
                      widget.change((v * 20).round() / 20);
                    },
                  )),
                  Text('A', style: AppTextStyle.title2.of(context)),
                ])),
              ]))),
    ]);
  }
}
