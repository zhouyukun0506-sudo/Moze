// Moze 0.7.0 shared island surface primitives. Reuse existing material/glass
// switches, motion timings, brand colors and 48dp touch targets.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_liquid_surface.dart';
import '../../widgets/moze_product_motion.dart';

/// One active inline island across the current surface. Explicit user
/// expansion can take focus from another island; automatic background arrivals
/// only open when nothing else is already being handled.
class MozeV070IslandCoordinator extends ChangeNotifier {
  MozeV070IslandCoordinator._();
  static final MozeV070IslandCoordinator shared = MozeV070IslandCoordinator._();

  String? _activeId;
  final Map<String, int> _mounted = {};

  String? get activeId => _activeId;
  bool isActive(String id) => _activeId == id;

  void register(String id) {
    _mounted[id] = (_mounted[id] ?? 0) + 1;
  }

  void unregister(String id) {
    final count = _mounted[id] ?? 0;
    if (count <= 1) {
      _mounted.remove(id);
    } else {
      _mounted[id] = count - 1;
    }
    if (!_mounted.containsKey(id) && _activeId == id) {
      _activeId = null;
      // A widget can unregister while the tree is locked; notify on the next
      // microtask so sibling islands collapse safely.
      scheduleMicrotask(notifyListeners);
    }
  }

  bool request(String id, {bool takeFocus = true}) {
    if (id.isEmpty) return false;
    if (_activeId == id) return true;
    if (!takeFocus && _activeId != null) return false;
    _activeId = id;
    notifyListeners();
    return true;
  }

  void close(String id) {
    if (_activeId != id) return;
    _activeId = null;
    notifyListeners();
  }

  void toggle(String id) {
    if (_activeId == id) {
      close(id);
    } else {
      request(id);
    }
  }

  void closePrefix(String prefix) {
    final current = _activeId;
    if (current == null || !current.startsWith(prefix)) return;
    _activeId = null;
    notifyListeners();
  }

  void resetForTest() {
    _activeId = null;
    notifyListeners();
  }
}

String mozeV070T(BuildContext context, String en, String zh) =>
    mozeT(context, en, zh);

void mozeV070Snack(BuildContext context, String message, {bool error = false}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final scheme = Theme.of(context).colorScheme;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      backgroundColor: error ? scheme.errorContainer : scheme.inverseSurface,
      content: Text(
        message,
        style: TextStyle(
            color: error ? scheme.onErrorContainer : scheme.onInverseSurface),
      ),
      action: SnackBarAction(
        label: mozeT(context, 'Dismiss', '知道了'),
        textColor: error ? scheme.onErrorContainer : scheme.inverseSurface,
        onPressed: () => messenger.hideCurrentSnackBar(),
      ),
    ));
}

/// Three-layer approachable surface: solid card when glass is off, short
/// translucent material only on floating/emphasized overlays when the user
/// enabled LiquidGlass.
class MozeV070IslandSurface extends StatelessWidget {
  const MozeV070IslandSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.tone = MozeV070IslandTone.normal,
    this.emphasis = false,
    this.menu = false,
    this.embedded = false,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final MozeV070IslandTone tone;
  final bool emphasis;
  final bool menu;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.highContrastOf(context);
    final glass =
        LiquidGlassScope.of(context) && emphasis && !embedded && !highContrast;
    final dark = scheme.brightness == Brightness.dark;
    final level = tone == MozeV070IslandTone.subtle
        ? context.raisedSurfaceLevel
        : SurfaceLevel.card;
    final card = level.colorOf(scheme);
    final error = tone == MozeV070IslandTone.error;
    final bg = switch (tone) {
      MozeV070IslandTone.error => Color.alphaBlend(
          scheme.error.withValues(alpha: embedded ? .06 : .075), card),
      MozeV070IslandTone.attention => Color.alphaBlend(
          scheme.primary.withValues(alpha: dark ? .10 : .04), card),
      _ => card,
    };
    if (embedded) {
      final flatFill = switch (tone) {
        MozeV070IslandTone.error => scheme.error.withValues(alpha: .06),
        MozeV070IslandTone.attention =>
          scheme.primary.withValues(alpha: dark ? .08 : .035),
        _ => Colors.transparent,
      };
      return SurfaceScope(
        level: level,
        child: Material(
          color: flatFill,
          child: Padding(padding: padding, child: child),
        ),
      );
    }
    final corner = emphasis ? AppCorner.lg : AppCorner.md;
    final shape = AppShape.all(corner).copyWith(
      side: BorderSide(
        color: highContrast
            ? scheme.onSurface
            : error
                ? scheme.error.withValues(alpha: .36)
                : scheme.onSurface.withValues(alpha: dark ? .10 : .055),
        width: highContrast ? 1.5 : .75,
      ),
    );
    final shadows = <BoxShadow>[
      if (!highContrast && emphasis)
        BoxShadow(
          color: scheme.shadow.withValues(alpha: dark ? .18 : .06),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
    ];
    final content = SurfaceScope(
      level: level,
      child: Material(
        color: glass ? Colors.transparent : bg,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
    if (glass) {
      return LiquidGlass(
        style: mozeGlassStyle(scheme, menu: menu),
        clipper: ShapeBorderClipper(shape: AppShape.all(corner)),
        child: content,
      );
    }
    if (shadows.isEmpty) return content;
    return DecoratedBox(
      decoration: ShapeDecoration(shape: AppShape.all(corner), shadows: shadows),
      child: content,
    );
  }
}

enum MozeV070IslandTone { normal, subtle, attention, error }

/// Compact one-line island header: min 48dp target, optional expand chevron,
/// keeps the same key and focus when updating. Tap toggles expansion.
class MozeV070IslandHeader extends StatelessWidget {
  const MozeV070IslandHeader({
    super.key,
    required this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.expanded,
    this.onToggle,
    this.onTap,
    this.titleStyle,
    this.maxLines = 1,
  });
  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool? expanded;
  final VoidCallback? onToggle;
  final VoidCallback? onTap;
  final TextStyle? titleStyle;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final tap = onTap ?? onToggle;
    final row = Row(children: [
      leading,
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: (titleStyle ?? theme.textTheme.bodyMedium)?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                subtitle!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
      if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      if (expanded != null && onToggle != null) ...[
        const SizedBox(width: 4),
        Semantics(
          button: true,
          label: expanded!
              ? mozeT(context, 'Collapse', '收起')
              : mozeT(context, 'Expand', '展开'),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: AnimatedRotation(
              turns: expanded! ? 0.5 : 0,
              duration: reduced ? Duration.zero : MozeMotion.enter,
              curve: Curves.easeOutCubic,
              child: Icon(Icons.expand_more_rounded,
                  size: 20, color: scheme.onSurfaceVariant),
            ),
          ),
        ),
      ],
    ]);
    final label = subtitle == null ? title : '$title，$subtitle';
    return Semantics(
      button: tap != null,
      label: label,
      child: InkWell(
        onTap: tap,
        borderRadius: BorderRadius.circular(14),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ExcludeSemantics(child: row),
          ),
        ),
      ),
    );
  }
}

class MozeV070Button extends StatelessWidget {
  const MozeV070Button({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final child = Row(mainAxisSize: MainAxisSize.min, children: [
      if (busy)
        const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2))
      else if (icon != null)
        Icon(icon, size: 18),
      if (busy || icon != null) const SizedBox(width: 8),
      Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
    ]);
    final style = ButtonStyle(
      minimumSize: WidgetStateProperty.all(const Size(48, 44)),
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      padding: WidgetStateProperty.all(
          const EdgeInsets.symmetric(horizontal: 14, vertical: 8)),
    );
    if (primary) {
      return FilledButton(
          onPressed: busy ? null : onPressed, style: style, child: child);
    }
    return OutlinedButton(
      onPressed: busy ? null : onPressed,
      style: style.copyWith(
        foregroundColor:
            WidgetStateProperty.all(danger ? scheme.error : scheme.onSurface),
        side: WidgetStateProperty.all(BorderSide(
            color: danger
                ? scheme.error.withValues(alpha: 0.5)
                : scheme.outlineVariant)),
      ),
      child: child,
    );
  }
}

/// Inline expandable island body using MozeDisclosure for reversible motion,
/// reduced-motion support and focus/semantics cleanup when collapsed.
class MozeV070InlineBody extends StatelessWidget {
  const MozeV070InlineBody(
      {super.key, required this.expanded, required this.child, this.onEscape});
  final bool expanded;
  final Widget child;
  final VoidCallback? onEscape;

  @override
  Widget build(BuildContext context) {
    final body = MozeDisclosure(expanded: expanded, child: child);
    if (onEscape == null) return body;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onEscape!},
      child: Focus(
          descendantsAreFocusable: expanded,
          canRequestFocus: false,
          child: body),
    );
  }
}

class MozeV070SectionLabel extends StatelessWidget {
  const MozeV070SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 6),
      child: Row(children: [
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

class MozeV070InlineNotice extends StatelessWidget {
  const MozeV070InlineNotice(
      {super.key, required this.message, this.error = false, this.action});
  final String message;
  final bool error;
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('v070-inline-notice'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: (error ? scheme.errorContainer : scheme.secondaryContainer)
            .withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        Icon(error ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            size: 18,
            color:
                error ? scheme.onErrorContainer : scheme.onSecondaryContainer),
        const SizedBox(width: 8),
        Expanded(
            child: Text(message,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: error
                        ? scheme.onErrorContainer
                        : scheme.onSecondaryContainer))),
        if (action != null) ...[const SizedBox(width: 6), action!],
      ]),
    );
  }
}

String mozeV070SafeFileName(String name) =>
    name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
