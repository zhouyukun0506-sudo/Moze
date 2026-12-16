// Local-only appearance preferences; no workspace or account identifiers.
import 'dart:convert';

import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:material_ui/material_ui.dart';

enum MozeGlass { none, standard, ultra }

@immutable
class MozeAppearance {
  const MozeAppearance({
    this.seed = 0xff007aff,
    this.systemAccent = false,
    this.nativeAccent = 0xff007aff,
    this.style = ColorStyle.vivid,
    this.black = false,
    this.floating = true,
    this.slide = true,
    this.glass = MozeGlass.none,
    this.sidebarBlur = false,
    this.filledIcons = false,
    this.font = 'GoogleSans',
    this.scale,
    this.lastScale = 1,
    this.colors = palette,
  });

  // The live OS accent is never written to the preference payload.
  final int seed, nativeAccent;
  final bool systemAccent;
  int get accent => systemAccent ? nativeAccent : seed;
  final ColorStyle style;
  final bool black, floating, slide, sidebarBlur, filledIcons;
  final MozeGlass glass;
  final String font;
  final double? scale;
  final double lastScale;
  final List<int> colors;

  static const fonts = ['GoogleSans', 'NotoSansSC', 'system'];
  // FlClash v0.9.6-pre.4 palette. Existing Moze users retain their blue accent.
  static const palette = [
    0xfff04d13,
    0xff007aff,
    0xffcb30e0,
    0xffff2d55,
    0xffff383c,
    0xffff8d28,
    0xffffcc00,
    0xff34c759,
    0xff8e8e93
  ];
  static const minScale = .8, maxScale = 1.4;
  static const maxColors = 128;
  static int? parseColor(String source) {
    final raw = source.trim();
    if (!RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(raw)) return null;
    return int.parse(raw.replaceFirst('#', ''), radix: 16) | 0xff000000;
  }

  static bool validFamily(String name) =>
      name.isNotEmpty &&
      name.length <= 128 &&
      !RegExp(r'[\x00-\x1f/\\]').hasMatch(name);
  static bool _opaque(Object? c) =>
      c is int && c >= 0xff000000 && c <= 0xffffffff;
  static double? _size(Object? v) =>
      v is num && v.isFinite ? v.clamp(minScale, maxScale).toDouble() : null;

  factory MozeAppearance.decode(Object? raw, {Object? nativeAccent}) {
    final fallback = nativeAccent is int && _opaque(nativeAccent)
        ? nativeAccent
        : 0xff007aff;
    try {
      if (raw is String && raw.length > 4096) {
        return MozeAppearance(nativeAccent: fallback);
      }
      final value = raw is String ? jsonDecode(raw) : raw;
      if (value is! Map) return MozeAppearance(nativeAccent: fallback);
      final seed = value['seed'];
      final style =
          ColorStyle.values.where((x) => x.name == value['style']).firstOrNull;
      final glass =
          MozeGlass.values.where((x) => x.name == value['glass']).firstOrNull;
      final scale = _size(value['scale']);
      final font = value['font'];
      final colors = value['colors'];
      final validColors = colors is List
          ? List<int>.unmodifiable(
              colors.whereType<int>().where(_opaque).toSet().take(maxColors))
          : palette;
      return MozeAppearance(
        seed: seed is int && _opaque(seed) ? seed : 0xff007aff,
        nativeAccent: fallback,
        systemAccent: value['systemAccent'] == true,
        style: style ?? ColorStyle.vivid,
        black: value['black'] == true,
        floating: value['floating'] != false,
        slide: value['slide'] != false,
        glass: glass ?? MozeGlass.none,
        sidebarBlur: value['sidebarBlur'] == true,
        filledIcons: value['filledIcons'] == true,
        font: font is String && validFamily(font) ? font : fonts.first,
        scale: scale,
        lastScale: scale ?? _size(value['lastScale']) ?? 1,
        colors: validColors,
      );
    } catch (_) {
      return MozeAppearance(nativeAccent: fallback);
    }
  }

  Map<String, Object?> toJson() => {
        'seed': seed,
        'systemAccent': systemAccent,
        'style': style.name,
        'black': black,
        'floating': floating,
        'slide': slide,
        'glass': glass.name,
        'sidebarBlur': sidebarBlur,
        'filledIcons': filledIcons,
        'font': font,
        'scale': scale,
        'lastScale': lastScale,
        'colors': colors,
      };

  MozeAppearance update(Map<String, Object?> changes) =>
      MozeAppearance.decode({...toJson(), ...changes},
          nativeAccent: nativeAccent);
  MozeAppearance withValue(String key, Object? value) => update({key: value});
  String encode() => jsonEncode(toJson());

  MozeAppearance addColor(int c) {
    if (!colors.contains(c) && colors.length >= maxColors) return this;
    return update({
      'seed': c,
      'systemAccent': false,
      'colors': {...colors, c}.toList()
    });
  }

  MozeAppearance editColor(int old, int? replacement) {
    if (!colors.contains(old) || replacement == old) return this;
    final next = List.of(colors);
    if (replacement == null || next.contains(replacement)) {
      next.remove(old);
    } else {
      next[next.indexOf(old)] = replacement;
    }
    final changed = old == seed && !systemAccent;
    return update({
      'colors': next,
      if (changed) ...{
        'seed': replacement ?? 0xff007aff,
        'systemAccent': replacement == null && !next.contains(0xff007aff),
      }
    });
  }

  bool get defaultPalette =>
      !systemAccent &&
      seed == 0xff007aff &&
      style == ColorStyle.vivid &&
      listEquals(colors, palette);
}

typedef MozeAppearanceEdit = MozeAppearance Function(MozeAppearance);

class MozeAppearanceScope extends InheritedWidget {
  const MozeAppearanceScope({
    required this.appearance,
    required this.save,
    required super.child,
    super.key,
  });

  final MozeAppearance appearance;
  final Future<void> Function(MozeAppearanceEdit) save;

  static MozeAppearanceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MozeAppearanceScope>();
  static MozeAppearance of(BuildContext context) =>
      maybeOf(context)?.appearance ?? const MozeAppearance();
  static bool blurSidebar(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.macOS &&
      of(context).sidebarBlur &&
      !MediaQuery.highContrastOf(context);
  @override
  bool updateShouldNotify(MozeAppearanceScope oldWidget) =>
      oldWidget.appearance.nativeAccent != appearance.nativeAccent ||
      oldWidget.appearance.encode() != appearance.encode();
}

Widget mozeApplyAppearance(
    BuildContext context, MozeAppearance appearance, Widget child) {
  final media = MediaQuery.of(context);
  // The only glass panes are in FloatingDock. macOS always uses a sidebar
  // (even in a compact window); its blur is native and the preview is painted
  // separately. Retain the selected quality without walking the desktop's
  // compositing tree every frame. Keep the same host so the Navigator survives.
  final enabled = defaultTargetPlatform != TargetPlatform.macOS &&
      appearance.glass != MozeGlass.none &&
      !media.highContrast;
  return MediaQuery(
    data: appearance.scale == null
        ? media
        : media.copyWith(textScaler: TextScaler.linear(appearance.scale!)),
    child: LiquidGlassScope(
      enabled: enabled,
      quality: appearance.glass == MozeGlass.ultra
          ? LiquidGlassQuality.ultra
          : LiquidGlassQuality.standard,
      child: LiquidGlassHost(enabled: enabled, child: child),
    ),
  );
}
