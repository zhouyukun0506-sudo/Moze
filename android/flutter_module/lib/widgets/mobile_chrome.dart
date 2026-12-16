import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_primitives.dart';

/// Keep the system status icons clear. The rest of Scaffold's measured
/// app-bar inset belongs *inside* the scrollables, not above their viewports.
/// The bottom inset already includes the dock and system gesture area.
class MozeMobileViewport extends StatelessWidget {
  const MozeMobileViewport(
      {super.key, required this.statusInset, required this.child});
  final double statusInset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final status = statusInset.clamp(0.0, media.padding.top);
    return Padding(
      padding: EdgeInsets.only(top: status),
      child: MediaQuery(
        data: media.copyWith(
            padding: media.padding.copyWith(top: media.padding.top - status)),
        child: SafeArea(top: false, bottom: false, child: child),
      ),
    );
  }
}

/// Each control owns its surface. No toolbar-wide fill, clipping layer or
/// pointer listener between controls. Use the existing theme's glass switch.
class MozeMobileControl extends StatelessWidget {
  const MozeMobileControl(
      {super.key, required this.child, this.primary = false});
  final Widget child;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final glass = LiquidGlassScope.of(context) &&
        !primary &&
        !MediaQuery.highContrastOf(context);
    final button = Material(
      type: glass ? MaterialType.transparency : MaterialType.button,
      color: glass
          ? null
          : primary
              ? scheme.primaryContainer
              : SurfaceLevel.card.colorOf(scheme),
      shape: AppShape.full,
      child: child,
    );
    final shadow = BoxShadow(
        color: scheme.shadow.withValues(alpha: .09),
        offset: const Offset(0, 1),
        blurRadius: 5);
    if (glass) {
      return LiquidGlass(
          style: LiquidGlassStyle.regular(scheme),
          shadows: [shadow],
          child: button);
    }
    return DecoratedBox(
      decoration: ShapeDecoration(shape: AppShape.full, shadows: [shadow]),
      child: button,
    );
  }
}

class MozeMobileAction extends StatelessWidget {
  const MozeMobileAction(
      {super.key,
      required this.tooltip,
      required this.onPressed,
      required this.icon,
      this.buttonKey,
      this.primary = false});
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final Key? buttonKey;
  final bool primary;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ElasticPress(
      enabled: onPressed != null,
      child: MozeMobileControl(
        primary: primary,
        child: SizedBox.square(
          dimension: 44,
          child: IconButton(
            key: buttonKey,
            tooltip: tooltip,
            onPressed: onPressed,
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              foregroundColor:
                  primary ? scheme.onPrimaryContainer : scheme.onSurface,
              backgroundColor: Colors.transparent,
              shape: AppShape.full,
            ),
            icon: AppIcon(icon),
          ),
        ),
      ),
    );
  }
}
