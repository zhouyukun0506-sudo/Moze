import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

/// Shared liquid-glass style for chat controls, menus and panels.
///
/// Refraction and bevel stay small so wide, resizing panes (the composer,
/// sheets and menus) keep a steady rim instead of stretching with the width.
LiquidGlassStyle mozeGlassStyle(ColorScheme scheme, {bool menu = false}) {
  final dark = scheme.brightness == Brightness.dark;
  return LiquidGlassStyle(
    tint: (dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest)
        .withValues(alpha: dark ? (menu ? .82 : .67) : (menu ? .80 : .62)),
    contrast: dark ? -0.35 : 0.25,
    blur: menu ? 16 : 6,
    haze: 0,
    refraction: menu ? 10 : 6,
    bevel: menu ? 8 : 4,
    saturation: 1.2,
    brightness: 1,
    rim: dark ? .26 : .18,
    rimWidth: .9,
    rimTail: .17,
    rimFocus: 1,
    rimAdded: .35,
    hairline: .09,
    hairlineSide: .14,
  );
}

/// One surface for solid (glass off, high contrast, desktop) and liquid glass.
///
/// The glass, its shadow cutout and the child clip share the same corners.
class MozeLiquidSurface extends StatelessWidget {
  const MozeLiquidSurface({
    super.key,
    required this.shape,
    required this.child,
    this.color,
    this.style,
    this.shadows = const [],
    this.clip = true,
  });

  final ShapeBorder shape;
  final Widget child;
  final Color? color;
  final LiquidGlassStyle? style;
  final List<BoxShadow> shadows;
  final bool clip;

  static BorderRadiusGeometry? _radiusOf(ShapeBorder shape) {
    if (shape is RoundedSuperellipseBorder) return shape.borderRadius;
    if (shape is RoundedRectangleBorder) return shape.borderRadius;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final glass =
        LiquidGlassScope.of(context) && !MediaQuery.highContrastOf(context);
    final fill = color ?? SurfaceLevel.card.colorOf(scheme);
    if (!glass) {
      final content = Material(
        type: MaterialType.canvas,
        color: fill,
        shape: shape,
        clipBehavior: clip ? Clip.antiAlias : Clip.none,
        child: child,
      );
      if (shadows.isEmpty) return content;
      final radius = _radiusOf(shape);
      if (radius == null) {
        return DecoratedBox(
          decoration: ShapeDecoration(shape: shape, shadows: shadows),
          child: content,
        );
      }
      return DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
        child: content,
      );
    }
    final clipper = ShapeBorderClipper(
      shape: shape,
      textDirection: Directionality.of(context),
    );
    Widget paneChild = clip ? ClipPath(clipper: clipper, child: child) : child;
    final outlined = shape is OutlinedBorder ? shape as OutlinedBorder : null;
    if (outlined != null && outlined.side != BorderSide.none) {
      paneChild = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(shape: shape),
        child: paneChild,
      );
    }
    final content = Material(
      type: MaterialType.transparency,
      shape: shape,
      clipBehavior: Clip.none,
      child: paneChild,
    );
    final exactCorners = shape is RoundedSuperellipseBorder;
    final pane = LiquidGlass(
      style: style ?? mozeGlassStyle(scheme),
      clipper: clipper,
      shadows: exactCorners ? shadows : const [],
      child: content,
    );
    if (!exactCorners && shadows.isNotEmpty) {
      final radius = _radiusOf(shape);
      if (radius != null) {
        return DecoratedBox(
          decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
          child: pane,
        );
      }
    }
    return pane;
  }
}
