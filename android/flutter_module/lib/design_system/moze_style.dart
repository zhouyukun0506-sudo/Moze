import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:fl_clash/ui/color.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

enum MozeTone { neutral, active, attention, error }

/// Inherit Moze's fonts, locale fallbacks and surface palette from the host.
abstract final class MozeStyle {
  static const desktopTarget=44.0,desktopRow=44.0,rowTextStart=44.0,inlineMarkMax=24.0;
  static const figures=[FontFeature.tabularFigures()];
  static double corner(SurfaceLevel level)=>switch(level){ SurfaceLevel.block=>AppCorner.md,SurfaceLevel.inset=>AppCorner.sm,_=>AppCorner.lg };
  static double controlTarget(TargetPlatform platform)=>platform==TargetPlatform.macOS?desktopTarget:touchTarget;
  static const gutter = 16.0;
  static const inset = 12.0;
  static const gap = 8.0;
  static const radius = AppCorner.sm;
  static const iconSize = 20.0;
  static const touchTarget = 48.0;

  static Color color(BuildContext context, MozeTone tone) {
    final scheme = Theme.of(context).colorScheme;
    return switch (tone) {
      MozeTone.neutral => scheme.onSurfaceVariant,
      MozeTone.active => Theme.of(context)
              .textButtonTheme
              .style
              ?.foregroundColor
              ?.resolve(const {}) ??
          scheme.primary,
      MozeTone.attention => scheme.warning,
      MozeTone.error => scheme.error,
    };
  }

  static TextStyle title(BuildContext context) => AppTextStyle.headline
      .of(context)
      .copyWith(color: Theme.of(context).colorScheme.onSurface);
  static TextStyle metadata(BuildContext context) => AppTextStyle.footnote
      .of(context)
      .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);

  static TextStyle time(BuildContext context) => metadata(context).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  static Divider divider(BuildContext context, {double indent = 0}) => Divider(
        height: 1,
        thickness: 0, // One physical pixel at any device scale.
        indent: indent,
        color: DividerTheme.of(context).color ??
            Theme.of(context).colorScheme.onSurface.withValues(alpha: .14),
      );
}

