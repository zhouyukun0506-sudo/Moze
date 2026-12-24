// FlClash 981e07e3: lib/manager/theme_manager.dart and .agents/surfaces.md.
// Only presentation tokens are imported from the vendored, licensed UI layer.
import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../design_system/moze_style.dart';
import '../predictive_back.dart';

import 'moze_appearance.dart';

export 'moze_scroll_behavior.dart';

/// Status/navigation bars stay transparent and follow the actual page
/// brightness, so light pages never show pale status text on a pale surface.
SystemUiOverlayStyle mozeSystemOverlayStyle(Brightness brightness) {
  final base =
      brightness == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark;
  return base.copyWith(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness:
        brightness == Brightness.dark ? Brightness.light : Brightness.dark,
    statusBarIconBrightness:
        brightness == Brightness.dark ? Brightness.light : Brightness.dark,
    statusBarBrightness:
        brightness == Brightness.dark ? Brightness.dark : Brightness.light,
  );
}

// The seed, fonts and typography here are independent of the selected language.
// Theme.of(context) still performs the framework's normal locale resolution.
// Keep the identity stable on unrelated app-level rebuilds (including streams).
final _themes = <(TargetPlatform, Brightness, bool, int, ColorStyle, String), ThemeData>{};

ThemeData buildMozeTheme(
  Brightness brightness, {
  required bool amoled,
  TargetPlatform? platform,
  MozeAppearance appearance = const MozeAppearance(),
}) {
  final target = platform ?? defaultTargetPlatform;
  final black = amoled && brightness == Brightness.dark;
  final key = (target, brightness, black, appearance.accent, appearance.style, appearance.font);
  final cached = _themes.remove(key);
  final value = cached ?? _build(target, brightness, black, appearance);
  _themes[key] = value;
  if (_themes.length > 32) _themes.remove(_themes.keys.first);
  return value;
}

extension MozeLabelColor on ColorScheme {
  /// White on the raw vivid seed measures 4.02:1 (light) and 3.61:1 (dark).
  /// HCT tone 49.9 is the theoretical 4.5:1 boundary for white text. Walk
  /// down in tenths to accommodate RGB rounding while keeping hue and chroma.
  Color get mozeLabeledFill {
    if (onPrimary != Colors.white ||
        1.05 / (primary.computeLuminance() + .05) >= 4.5) {
      return primary;
    }
    final tone = primary.tone;
    for (var step = 499; step >= 480; step--) {
      final fill = primary.shiftTone(step / 10 - tone);
      if (1.05 / (fill.computeLuminance() + .05) >= 4.5) return fill;
    }
    return primary.shiftTone(47 - tone);
  }
}

ThemeData _build(TargetPlatform target, Brightness brightness, bool amoled, MozeAppearance appearance) {
  final desktop = target == TargetPlatform.macOS;
  final dark = brightness == Brightness.dark;
  final raw = seededColorScheme(
    seedColor: Color(appearance.accent),
    style: appearance.style,
    brightness: brightness,
  );
  // FilledButton and FilledButton.tonal share one button theme. Adjust the
  // paired primary/onPrimary role instead of forcing tonal actions to blue.
  final base = raw.copyWith(primary: raw.mozeLabeledFill);
  final scheme = base.toPureBlack(amoled);
  final page = SurfaceLevel.page.colorOf(scheme);
  final card = SurfaceLevel.card.colorOf(scheme);
  final inset = SurfaceLevel.inset.colorOf(scheme);
  final floating = SurfaceLevel.floatingOf(scheme).colorOf(scheme);
  final elevated = amoled ? base : scheme.elevated;
  final body = scheme.onSurface;
  final muted = scheme.onSurfaceVariant;
  final disabled = body.withValues(alpha: .38);
  final accent = raw.primary;

  // Preserve the original accent on icons, switches and graphical marks. Small
  // text on a page/card needs more contrast than these. Keep the original HCT
  // hue and chroma, and move only its tone (once per palette, never per row).
  final ink = accent.shiftTone((dark ? 74 : 40) - accent.tone);
  final theme = ThemeData(
    platform: target,
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: appearance.font == 'system' ? null : appearance.font,
    // Keep the bundled Latin and Chinese faces first on both platforms.
    // Fallbacks only resolve missing characters, never shell or code fonts.
    fontFamilyFallback: [
      'NotoSansSC',
      if (desktop) 'PingFang SC' else 'Noto Sans CJK SC',
      'sans-serif',
    ],
    extensions: [
      MozeGlyphAccent(accent),
      if (dark) ElevatedColorScheme(elevated)
    ],
    pageTransitionsTheme: PageTransitionsTheme(builders: {
      ...const PageTransitionsTheme().builders,
      TargetPlatform.android: const MozePredictiveBackPageTransitionsBuilder(),
    }),
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (_) => const AppIcon(Icons.arrow_back),
      closeButtonIconBuilder: (_) => const AppIcon(Icons.close),
      drawerButtonIconBuilder: (_) => const AppIcon(Icons.menu),
      endDrawerButtonIconBuilder: (_) => const AppIcon(Icons.menu),
    ),
    iconTheme: IconThemeData(color: muted, size: 22),
    disabledColor: disabled,
    hintColor: muted,
    focusColor: accent.withValues(alpha: .12),
    hoverColor: body.withValues(alpha: .06),
    splashColor: accent.withValues(alpha: .14),
    visualDensity: VisualDensity.standard,
  ).withAppShapes.withAppSurfaces.withAppTypography;
  final source = theme.textTheme;
  final text = source.copyWith(
    bodySmall: source.bodySmall?.copyWith(fontFeatures: MozeStyle.figures),
    labelSmall: source.labelSmall?.copyWith(fontFeatures: MozeStyle.figures),
    labelMedium: source.labelMedium?.copyWith(fontFeatures: MozeStyle.figures),
    labelLarge: source.labelLarge?.copyWith(fontFeatures: MozeStyle.figures),
  );
  final targetSize = MozeStyle.controlTarget(target);
  final minimum = WidgetStatePropertyAll(Size.square(targetSize));
  final tapTarget =
      desktop ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded;
  final overlay = WidgetStateProperty.resolveWith<Color?>((states) {
    if (states.contains(WidgetState.disabled)) return null;
    if (states.contains(WidgetState.pressed)) {
      return accent.withValues(alpha: .14);
    }
    if (states.contains(WidgetState.focused)) {
      return accent.withValues(alpha: .12);
    }
    if (states.contains(WidgetState.hovered)) {
      return body.withValues(alpha: .06);
    }
    return null;
  });
  // Keep native Material ink, focus rings and a compact visual contour. Only
  // the default interactive box grows; explicit toolbar constraints still win.
  ButtonStyle controls(ButtonStyle? style, {bool plain = false}) =>
      (style ?? const ButtonStyle()).copyWith(
        minimumSize: minimum,
        tapTargetSize: tapTarget,
        overlayColor: plain ? overlay : style?.overlayColor,
      );
  final selectedInk = WidgetStateColor.resolveWith((states) {
    if (states.contains(WidgetState.disabled)) return disabled;
    return states.contains(WidgetState.selected) ? scheme.onPrimary : muted;
  });
  // RawChip already applies a disabled opacity layer to the whole label.
  // Passing the faded segment ink here would make the label nearly invisible.
  final chipInk = WidgetStateColor.resolveWith((states) =>
      states.contains(WidgetState.disabled)
          ? body
          : selectedInk.resolve(states));
  final singleChoice = WidgetStateProperty.resolveWith<Color>((states) {
    if (states.contains(WidgetState.disabled)) {
      return states.contains(WidgetState.selected) ? inset : card;
    }
    return states.contains(WidgetState.selected) ? scheme.primary : card;
  });
  final link = WidgetStateProperty.resolveWith<Color>(
      (states) => states.contains(WidgetState.disabled) ? disabled : ink);

  // Use framework controls for focus traversal, pointer gestures, semantics,
  // IME and the platform's minimum tap targets. Never replace their callbacks.
  return theme.copyWith(
    textTheme: text,
    appBarTheme: AppBarThemeData(
      backgroundColor: page,
      foregroundColor: body,
      elevation: 0,
      scrolledUnderElevation: 0,
      systemOverlayStyle: mozeSystemOverlayStyle(brightness),
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(
        fontSize: AppTextStyle.pageTitle.size,
        height: AppTextStyle.pageTitle.leading / AppTextStyle.pageTitle.size,
        fontWeight: AppTextStyle.pageTitle.weight,
        color: body,
      ),
      iconTheme: theme.iconTheme,
    ),
    listTileTheme: ListTileThemeData(
      minTileHeight: targetSize,
      minLeadingWidth: MozeStyle.iconSize,
      minVerticalPadding: desktop ? 6 : 8,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      titleTextStyle: desktop ? text.bodyMedium : text.bodyLarge,
      subtitleTextStyle:
          (desktop ? text.bodySmall : text.bodyMedium)?.copyWith(color: muted),
      selectedColor: ink,
      iconColor: muted,
    ),
    dividerColor: body.withValues(alpha: .14),
    dividerTheme: theme.dividerTheme.copyWith(
      color: body.withValues(alpha: .14),
      thickness: 0, // physical hairline (0.5 dp at 2x)
    ),
    expansionTileTheme: ExpansionTileThemeData(
      shape: AppShape.md,
      collapsedShape: AppShape.md,
      textColor: body,
      iconColor: muted,
    ),
    inputDecorationTheme: theme.inputDecorationTheme.copyWith(
      // A field that explicitly opts out of an outline (composer, terminal)
      // must stay bare. Focused search pills supply their own borders.
      fillColor: card,
      hintStyle: TextStyle(color: muted),
      errorStyle: text.bodySmall?.copyWith(color: scheme.error),
      errorMaxLines: 3,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        side: const WidgetStatePropertyAll(BorderSide.none),
        shape: const WidgetStatePropertyAll(AppShape.full),
        backgroundColor: singleChoice,
        foregroundColor: selectedInk,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: controls(theme.filledButtonTheme.style),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: controls(theme.iconButtonTheme.style),
    ),
    textButtonTheme: TextButtonThemeData(
      style: controls(theme.textButtonTheme.style, plain: true)
          .copyWith(foregroundColor: link),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: controls(theme.outlinedButtonTheme.style, plain: true)
          .copyWith(foregroundColor: link),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: controls(theme.elevatedButtonTheme.style)
          .merge(focusRingStyle(scheme))
          .copyWith(foregroundColor: link),
    ),
    checkboxTheme: theme.checkboxTheme.copyWith(shape: const CircleBorder()),
    switchTheme: theme.switchTheme.copyWith(
      materialTapTargetSize: MaterialTapTargetSize.padded,
      overlayColor: overlay,
      trackColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return null;
        return states.contains(WidgetState.selected) ? accent : inset;
      }),
    ),
    sliderTheme: theme.sliderTheme.copyWith(
      inactiveTrackColor: inset,
      activeTrackColor: accent,
    ),
    progressIndicatorTheme: theme.progressIndicatorTheme.copyWith(
      color: accent,
      linearTrackColor: inset,
      refreshBackgroundColor: floating,
    ),
    chipTheme: theme.chipTheme.copyWith(
      // RawChip otherwise gives selectedColor priority over disabledColor,
      // e.g. a locked "Local only" selection would still be bright blue.
      color: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.disabled)) return inset;
        final selected = states.contains(WidgetState.selected);
        final fill = selected ? scheme.primary : card;
        if (!states.contains(WidgetState.hovered)) return fill;
        return Color.alphaBlend(
            (selected ? Colors.black : body).withValues(alpha: .06), fill);
      }),
      shape: AppShape.full,
      side: BorderSide.none,
      backgroundColor: card,
      selectedColor: scheme.primary,
      secondarySelectedColor: scheme.primary,
      labelStyle: text.bodySmall?.copyWith(color: chipInk),
      secondaryLabelStyle: text.bodySmall?.copyWith(color: chipInk),
      checkmarkColor: scheme.onPrimary,
      disabledColor: inset,
      elevation: 0,
      pressElevation: 0,
    ),
    badgeTheme: BadgeThemeData(
      textStyle: text.labelSmall?.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
    cardTheme: theme.cardTheme.copyWith(
      shape: AppShape.lg,
      clipBehavior: Clip.antiAlias,
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: page,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedSuperellipseBorder(
        borderRadius: BorderRadiusDirectional.horizontal(
          end: Radius.circular(AppCorner.xl),
        ),
      ),
    ),
    // Ordinary Material sheet routes do not insert ElevatedSurfaceTheme.
    // Lift their chrome in dark mode even when the page below is pure black.
    bottomSheetTheme: theme.bottomSheetTheme.copyWith(
      modalBackgroundColor: SurfaceLevel.page.colorOf(elevated),
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: theme.dialogTheme.copyWith(
      surfaceTintColor: Colors.transparent,
      titleTextStyle: text.titleMedium?.copyWith(color: body),
      contentTextStyle: text.bodyMedium?.copyWith(color: muted),
    ),
    popupMenuTheme: theme.popupMenuTheme.copyWith(
      surfaceTintColor: Colors.transparent,
      textStyle:
          (desktop ? text.bodyMedium : text.bodyLarge)?.copyWith(color: body),
    ),
    snackBarTheme: theme.snackBarTheme.copyWith(
      behavior: SnackBarBehavior.floating,
      shape: AppShape.xl,
      elevation: 3,
      insetPadding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      backgroundColor: floating,
      contentTextStyle: text.bodyMedium?.copyWith(color: body),
      actionTextColor: ink,
      closeIconColor: muted,
    ),
  );
}
