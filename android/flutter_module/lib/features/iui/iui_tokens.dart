import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';

/// Design tokens and quiet native UI primitives for Moze Intelligence UI 2.0.
///
/// Goals:
/// - Calm, editorial native hierarchy with minimal boxes, shadows, and loud pills.
/// - Perceptually balanced data palette that adapts to light, dark, AMOLED, and
///   high-contrast modes while harmonizing with the user's Moze seed accent.
/// - Unified tabular numerals, spacing rhythm, and platform-native touch targets.
abstract final class IuiTokens {
  static const double maxProseWidth = 760.0;
  static const double maxDesktopCanvasWidth = 960.0;
  static const double phoneBreakpoint = 600.0;
  static const double splitBreakpoint = 680.0;
  static const double wideDesktopBreakpoint = 1040.0;

  static const double sectionGap = 20.0;
  static const double blockGap = 12.0;
  static const double compactGap = 6.0;
  static const double hairlineRadius = 10.0;
  static const double surfaceRadius = 14.0;
  static const double canvasRadius = 16.0;

  static const Duration fastMotion = Duration(milliseconds: 160);
  static const Duration normalMotion = Duration(milliseconds: 240);
  static const Curve motionCurve = Curves.easeOutCubic;

  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  /// Minimum interactive hit target following Android (48dp) vs macOS (40dp+).
  static double minTarget(BuildContext context) {
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.macOS ? 38.0 : 44.0;
  }

  static bool isDesktop(BuildContext context) {
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.macOS ||
        platform == TargetPlatform.linux ||
        platform == TargetPlatform.windows;
  }

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static bool isAmoled(BuildContext context) {
    final s = Theme.of(context).colorScheme.surface;
    return isDark(context) &&
        s.r < 0.02 &&
        s.g < 0.02 &&
        s.b < 0.02;
  }

  static bool reduceMotion(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration motion(BuildContext context, [Duration base = normalMotion]) =>
      reduceMotion(context) ? Duration.zero : base;

  /// Soft hairline border/divider tuned for light, dark, and pure-black AMOLED.
  static Color hairline(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    return scheme.onSurface.withValues(alpha: dark ? 0.12 : 0.10);
  }

  /// Subtle recessed fill used sparingly for code, diff, canvas, or active tab.
  static Color softSurface(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    return scheme.onSurface.withValues(alpha: dark ? 0.065 : 0.038);
  }

  /// Selected quiet control fill (no harsh bright-blue pills).
  static Color selectedFill(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    return scheme.onSurface.withValues(alpha: dark ? 0.14 : 0.075);
  }

  /// Harmonized, restrained editorial data palette (up to 8 distinct series).
  /// Keeps chroma calm instead of harsh default Material vivid tones.
  static List<Color> dataPalette(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    final primary = _calmAccent(scheme.primary, dark: dark);
    if (dark) {
      return [
        primary,
        const Color(0xFF69BEB3), // muted seafoam sage
        const Color(0xFFE0B46C), // warm sand amber
        const Color(0xFFA5A1CF), // dusty slate lavender
        const Color(0xFFD98A7E), // soft terracotta
        const Color(0xFF8FB0C9), // cool mist steel
        const Color(0xFF9AC27D), // soft moss
        const Color(0xFFC998BA), // muted rose plum
      ];
    }
    return [
      primary,
      const Color(0xFF2D857A), // deep muted sage
      const Color(0xFFB97A24), // calm ochre amber
      const Color(0xFF625F8F), // slate plum
      const Color(0xFFA85447), // muted terracotta
      const Color(0xFF4B6D87), // cool slate steel
      const Color(0xFF5D8040), // olive moss
      const Color(0xFF8C5A7C), // dusty plum
    ];
  }

  /// Slightly dials back electric chroma on the seed primary for chart bars and
  /// large area fills while preserving its hue family.
  static Color _calmAccent(Color seed, {required bool dark}) {
    final hsl = HSLColor.fromColor(seed);
    final saturation = math.min(hsl.saturation, dark ? 0.58 : 0.62);
    final lightness = dark
        ? hsl.lightness.clamp(0.60, 0.72)
        : hsl.lightness.clamp(0.36, 0.48);
    return hsl.withSaturation(saturation).withLightness(lightness).toColor();
  }

  /// Quiet semantic ink color for statuses and deltas.
  static Color semanticInk(BuildContext context, String tone) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return switch (tone.toLowerCase()) {
      'ok' || 'done' || 'ready' || 'success' || 'up' || 'gain' || 'positive' =>
        dark ? const Color(0xFF72C590) : const Color(0xFF267347),
      'warn' || 'warning' || 'pending' || 'running' || 'suggested' || 'tentative' =>
        dark ? const Color(0xFFE3B66A) : const Color(0xFF996315),
      'error' || 'failed' || 'down' || 'loss' || 'conflict' || 'negative' =>
        dark ? const Color(0xFFE58A83) : const Color(0xFFB03A33),
      'info' || 'active' =>
        dark ? const Color(0xFF8CB4EA) : const Color(0xFF2F5E9E),
      _ => scheme.onSurfaceVariant,
    };
  }

  /// Subtle temperature ramp (cool steel-blue to muted warm amber/coral).
  static Color temperatureColor(double tempC, {required bool dark}) {
    final t = ((tempC - 0) / 35).clamp(0.0, 1.0);
    if (dark) {
      if (t < 0.5) {
        return Color.lerp(
          const Color(0xFF7BA9D9),
          const Color(0xFF8DC7B7),
          t * 2,
        )!;
      }
      return Color.lerp(
        const Color(0xFF8DC7B7),
        const Color(0xFFE3A168),
        (t - 0.5) * 2,
      )!;
    }
    if (t < 0.5) {
      return Color.lerp(
        const Color(0xFF4777AC),
        const Color(0xFF4A9989),
        t * 2,
      )!;
    }
    return Color.lerp(
      const Color(0xFF4A9989),
      const Color(0xFFD07A3D),
      (t - 0.5) * 2,
    )!;
  }

  /// Distinct title typography clearly above prose.
  static TextStyle titleStyle(BuildContext context) {
    final theme = Theme.of(context);
    return (theme.textTheme.titleLarge ?? const TextStyle()).copyWith(
      fontSize: 22,
      height: 1.28,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.35,
      color: theme.colorScheme.onSurface,
    );
  }

  static TextStyle subtitleStyle(BuildContext context) {
    final theme = Theme.of(context);
    return (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
      fontSize: 16.5,
      height: 1.38,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.15,
      color: theme.colorScheme.onSurface,
    );
  }

  static TextStyle bodyStyle(BuildContext context, {bool muted = false}) {
    final theme = Theme.of(context);
    return (theme.textTheme.bodyLarge ?? const TextStyle()).copyWith(
      fontSize: 15.5,
      height: 1.58,
      fontWeight: FontWeight.w400,
      color: muted ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.onSurface,
    );
  }

  static TextStyle heroNumberStyle(BuildContext context, {Color? color}) {
    final theme = Theme.of(context);
    return (theme.textTheme.headlineMedium ?? const TextStyle()).copyWith(
      fontSize: 28,
      height: 1.15,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.5,
      fontFeatures: tabular,
      color: color ?? theme.colorScheme.onSurface,
    );
  }

  static TextStyle metricStyle(BuildContext context, {Color? color}) {
    final theme = Theme.of(context);
    return (theme.textTheme.titleMedium ?? const TextStyle()).copyWith(
      fontSize: 16,
      height: 1.25,
      fontWeight: FontWeight.w600,
      fontFeatures: tabular,
      color: color ?? theme.colorScheme.onSurface,
    );
  }

  static TextStyle metaStyle(BuildContext context, {Color? color}) {
    final theme = Theme.of(context);
    return (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontSize: 12.5,
      height: 1.38,
      fontWeight: FontWeight.w400,
      fontFeatures: tabular,
      color: color ?? theme.colorScheme.onSurfaceVariant,
    );
  }

  static TextStyle monoStyle(BuildContext context, {Color? color}) {
    final theme = Theme.of(context);
    return (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontFamily: 'monospace',
      fontFamilyFallback: const [
        'SF Mono',
        'Menlo',
        'Roboto Mono',
        'GoogleSans',
        'NotoSansSC',
        'sans-serif',
      ],
      fontSize: 12.5,
      height: 1.50,
      color: color ?? theme.colorScheme.onSurface,
    );
  }

  /// Scoped quiet SliderTheme eliminating the harsh black Material outline ring.
  static SliderThemeData sliderTheme(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final accent = _calmAccent(scheme.primary, dark: dark);
    return SliderTheme.of(context).copyWith(
      trackHeight: 3.5,
      activeTrackColor: accent,
      inactiveTrackColor: scheme.onSurface.withValues(alpha: dark ? 0.14 : 0.11),
      activeTickMarkColor: Colors.transparent,
      inactiveTickMarkColor: scheme.onSurface.withValues(alpha: dark ? 0.22 : 0.16),
      thumbColor: dark ? const Color(0xFFF3F5F8) : Colors.white,
      overlayColor: accent.withValues(alpha: 0.12),
      thumbShape: _QuietThumbShape(
        radius: 9.0,
        ringColor: accent,
        shadowColor: Colors.black.withValues(alpha: dark ? 0.45 : 0.22),
        highContrast: MediaQuery.highContrastOf(context),
      ),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
      showValueIndicator: ShowValueIndicator.never,
    );
  }
}

class _QuietThumbShape extends SliderComponentShape {
  const _QuietThumbShape({
    required this.radius,
    required this.ringColor,
    required this.shadowColor,
    required this.highContrast,
  });

  final double radius;
  final Color ringColor;
  final Color shadowColor;
  final bool highContrast;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.fromRadius(radius + 2);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final r = radius + activationAnimation.value * 1.5;
    // Soft contact shadow for tactile native depth.
    canvas.drawCircle(
      center + const Offset(0, 1.2),
      r + 0.5,
      Paint()
        ..color = shadowColor
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(
      center,
      r,
      Paint()..color = sliderTheme.thumbColor ?? Colors.white,
    );
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = highContrast ? 2.0 : 1.1
        ..color = highContrast ? ringColor : ringColor.withValues(alpha: 0.45),
    );
  }
}

/// Clean formatting helpers fixing awkward units (`18° C` -> `18°C`, `45 deg` -> `45°`,
/// `¥2150` -> `¥2,150`).
abstract final class IuiFormat {
  static String number(double v, {int maxDecimals = 2, bool grouping = true}) {
    if (!v.isFinite) return '—';
    final clean = v.abs() < 1e-9 ? 0.0 : v;
    final negative = clean < 0;
    final abs = clean.abs();
    String raw;
    if ((abs - abs.roundToDouble()).abs() < 1e-6 && abs < 1e15) {
      raw = abs.round().toString();
    } else {
      raw = abs.toStringAsFixed(maxDecimals);
      if (raw.contains('.')) raw = raw.replaceFirst(RegExp(r'\.?0+$'), '');
    }
    if (grouping && abs >= 1000 && !raw.contains('e')) {
      final parts = raw.split('.');
      final intPart = parts[0];
      final buf = StringBuffer();
      for (var i = 0; i < intPart.length; i++) {
        if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
        buf.write(intPart[i]);
      }
      raw = parts.length > 1 ? '$buf.${parts[1]}' : '$buf';
    }
    return negative ? '−$raw' : raw;
  }

  static String compact(double v) {
    if (!v.isFinite) return '—';
    final abs = v.abs();
    final sign = v < 0 ? '−' : '';
    if (abs >= 1e9) return '$sign${number(abs / 1e9, maxDecimals: 1, grouping: false)}B';
    if (abs >= 1e6) return '$sign${number(abs / 1e6, maxDecimals: 1, grouping: false)}M';
    if (abs >= 1e4) return '$sign${number(abs / 1e3, maxDecimals: 1, grouping: false)}k';
    return number(v, maxDecimals: 1, grouping: false);
  }

  static String money(double v, String currency) {
    if (!v.isFinite) return '—';
    final sign = v < 0 ? '−' : '';
    final formatted = number(v.abs(), maxDecimals: 2, grouping: true);
    final cur = currency.trim();
    if (cur.isEmpty) return '$sign$formatted';
    if (cur.length == 1 && !RegExp(r'[A-Za-z]').hasMatch(cur)) {
      return '$sign$cur$formatted';
    }
    return '$sign$formatted $cur';
  }

  static String unit(double v, String rawUnit, {int maxDecimals = 2}) {
    final u = rawUnit.trim();
    final n = number(v, maxDecimals: maxDecimals);
    if (u.isEmpty) return n;
    final lower = u.toLowerCase();
    if (lower == 'deg' || lower == 'degree' || lower == 'degrees' || u == '°') {
      return '$n°';
    }
    if (u.startsWith('°') || u == '%') return '$n$u';
    if (rawUnit.startsWith(' ')) return '$n $u';
    return '$n $u';
  }

  static String clock(int minutesAfterMidnight) {
    final m = ((minutesAfterMidnight % 1440) + 1440) % 1440;
    final day = (minutesAfterMidnight - m) ~/ 1440;
    final hh = (m ~/ 60).toString().padLeft(2, '0');
    final mm = (m % 60).toString().padLeft(2, '0');
    return day == 0 ? '$hh:$mm' : '$hh:$mm (${day > 0 ? '+' : ''}${day}d)';
  }

  /// Generates clean, human-readable round tick marks covering [min, max].
  static List<double> niceTicks(double rawMin, double rawMax, {int target = 4}) {
    if (!rawMin.isFinite || !rawMax.isFinite) return const [0, 1];
    var lo = rawMin;
    var hi = rawMax;
    if (lo > hi) {
      final tmp = lo;
      lo = hi;
      hi = tmp;
    }
    if ((hi - lo).abs() < 1e-9) {
      final pad = lo == 0 ? 1.0 : lo.abs() * 0.2;
      lo -= pad;
      hi += pad;
    }
    final range = _niceNum(hi - lo, round: false);
    final step = _niceNum(range / math.max(1, target), round: true);
    final niceMin = (lo / step).floor() * step;
    final niceMax = (hi / step).ceil() * step;
    final ticks = <double>[];
    var current = niceMin;
    var safety = 0;
    while (current <= niceMax + step * 0.001 && safety++ < 16) {
      ticks.add(current.abs() < step * 1e-9 ? 0.0 : current);
      current += step;
    }
    return ticks.isEmpty ? [lo, hi] : ticks;
  }

  static double _niceNum(double range, {required bool round}) {
    if (range <= 0 || !range.isFinite) return 1.0;
    final exponent = (math.log(range) / math.ln10).floor();
    final fraction = range / math.pow(10, exponent);
    double niceFraction;
    if (round) {
      if (fraction < 1.5) {
        niceFraction = 1;
      } else if (fraction < 3) {
        niceFraction = 2;
      } else if (fraction < 7) {
        niceFraction = 5;
      } else {
        niceFraction = 10;
      }
    } else {
      if (fraction <= 1) {
        niceFraction = 1;
      } else if (fraction <= 2) {
        niceFraction = 2;
      } else if (fraction <= 5) {
        niceFraction = 5;
      } else {
        niceFraction = 10;
      }
    }
    return niceFraction * math.pow(10, exponent);
  }
}

/// Quiet clickable series legend chip replacing loud saturated Material FilterChips.
class IuiQuietChip extends StatelessWidget {
  const IuiQuietChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.dotColor,
    this.leading,
    this.dense = false,
    this.strikeWhenUnselected = true,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final Color? dotColor;
  final Widget? leading;
  final bool dense;
  final bool strikeWhenUnselected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.highContrastOf(context);
    final fg = selected ? scheme.onSurface : scheme.onSurfaceVariant;
    final bg = selected
        ? IuiTokens.selectedFill(scheme)
        : Colors.transparent;
    return Semantics(
      button: onTap != null,
      selected: selected,
      enabled: onTap != null,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: dense ? 34 : 38),
          child: AnimatedContainer(
            duration: IuiTokens.motion(context, IuiTokens.fastMotion),
            padding: EdgeInsets.symmetric(
              horizontal: dense ? 8 : 10,
              vertical: dense ? 4 : 6,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
              border: highContrast
                  ? Border.all(
                      color: selected ? scheme.primary : scheme.outlineVariant,
                    )
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (dotColor != null) ...[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: selected
                          ? dotColor
                          : dotColor!.withValues(alpha: 0.28),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                ] else if (leading != null) ...[
                  leading!,
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: selected
                              ? fg
                              : fg.withValues(alpha: onTap == null ? 0.55 : 0.78),
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          decoration: !selected &&
                                  dotColor != null &&
                                  strikeWhenUnselected
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Restrained inline status/provenance tag (used sparingly, never rainbow badges).
class IuiMetaTag extends StatelessWidget {
  const IuiMetaTag(
    this.text, {
    this.tone = 'neutral',
    this.icon,
    super.key,
  });

  final String text;
  final String tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = IuiTokens.semanticInk(context, tone);
    final scheme = Theme.of(context).colorScheme;
    final bg = tone == 'neutral'
        ? IuiTokens.softSurface(scheme)
        : color.withValues(alpha: IuiTokens.isDark(context) ? 0.16 : 0.10);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            AppIcon(icon!, size: 12, color: color),
            const SizedBox(width: 3),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: color,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: IuiTokens.tabular,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Quiet provenance caption indicating real vs estimated vs simulated data.
class IuiProvenanceCaption extends StatelessWidget {
  const IuiProvenanceCaption({
    this.source,
    this.asOf,
    this.mode,
    this.extra,
    super.key,
  });

  final String? source;
  final String? asOf;
  final String? mode; // real | estimated | simulated | preview
  final String? extra;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[];
    if (extra != null && extra!.trim().isNotEmpty) parts.add(extra!.trim());
    if (source != null && source!.trim().isNotEmpty) {
      parts.add(source!.trim());
    }
    if (mode != null && mode!.trim().isNotEmpty) {
      final m = mode!.trim().toLowerCase();
      final label = switch (m) {
        'real' || 'confirmed' || 'live' || 'applied' => null,
        'simulated' || 'sample' || 'demo' || 'mock' =>
          mozeT(context, 'Sample data', '示例数据'),
        'estimated' || 'suggested' || 'estimate' =>
          mozeT(context, 'Estimate · local preview', '估算预览'),
        'preview' || 'draft' =>
          mozeT(context, 'Local preview', '本地预览'),
        'inferred' => mozeT(context, 'Model estimate', '模型推测'),
        _ => mode!.trim(),
      };
      if (label != null) parts.add(label);
    }
    if (asOf != null && asOf!.trim().isNotEmpty) {
      parts.add(asOf!.trim());
    }
    if (parts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        parts.join(' · '),
        style: IuiTokens.metaStyle(context),
      ),
    );
  }
}

/// Shared empty / loading / error states for every IUI 2.0 component.
class IuiStateView extends StatelessWidget {
  const IuiStateView.empty(
    this.message, {
    this.icon = Icons.inbox_outlined,
    this.action,
    super.key,
  }) : kind = 'empty';

  const IuiStateView.loading(
    this.message, {
    super.key,
  })  : kind = 'loading',
        icon = Icons.hourglass_empty,
        action = null;

  const IuiStateView.error(
    this.message, {
    this.action,
    super.key,
  })  : kind = 'error',
        icon = Icons.error_outline;

  final String kind;
  final String message;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (kind == 'loading') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SkeletonBar(widthFactor: 0.52, color: IuiTokens.softSurface(scheme)),
            const SizedBox(height: 8),
            _SkeletonBar(widthFactor: 0.92, color: IuiTokens.softSurface(scheme)),
            const SizedBox(height: 6),
            _SkeletonBar(widthFactor: 0.74, color: IuiTokens.softSurface(scheme)),
            if (message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(message, style: IuiTokens.metaStyle(context)),
            ],
          ],
        ),
      );
    }
    final isError = kind == 'error';
    final color = isError
        ? IuiTokens.semanticInk(context, 'error')
        : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AppIcon(icon, size: 18, color: color.withValues(alpha: 0.85)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: IuiTokens.metaStyle(
                context,
                color: isError ? color : scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (action != null) action!,
        ],
      ),
    );
  }
}

class _SkeletonBar extends StatelessWidget {
  const _SkeletonBar({required this.widthFactor, required this.color});
  final double widthFactor;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: widthFactor,
      child: Container(
        height: 12,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(6),
        ),
      ),
    );
  }
}

/// Scoped quiet Slider wrapper preserving keyboard/screen-reader support.
class IuiQuietSlider extends StatelessWidget {
  const IuiQuietSlider({
    required this.label,
    required this.value,
    required this.valueText,
    required this.min,
    required this.max,
    required this.onChanged,
    this.onChangeEnd,
    this.divisions,
    super.key,
  });

  final String label;
  final double value;
  final String valueText;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final safeMax = max > min ? max : min + 1;
    final clamped = value.clamp(min, safeMax).toDouble();
    final slider = SliderTheme(
      data: IuiTokens.sliderTheme(context),
      child: Slider(
        value: clamped,
        min: min,
        max: safeMax,
        divisions: divisions,
        semanticFormatterCallback: (_) => '$label $valueText',
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
      ),
    );
    return LayoutBuilder(builder: (context, c) {
      final header = Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: IuiTokens.bodyStyle(context).copyWith(fontSize: 15),
            ),
          ),
          const SizedBox(width: 10),
          Text(valueText, style: IuiTokens.metricStyle(context)),
        ],
      );
      final wide = c.maxWidth >= 560 &&
          MediaQuery.textScalerOf(context).scale(15) <= 19;
      if (wide) {
        return Row(
          children: [
            Expanded(flex: 4, child: header),
            const SizedBox(width: 12),
            Expanded(flex: 5, child: slider),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          slider,
        ],
      );
    });
  }
}

/// Hairline horizontal divider consistent across all IUI 2.0 components.
class IuiDivider extends StatelessWidget {
  const IuiDivider({this.height = 16, super.key});
  final double height;

  @override
  Widget build(BuildContext context) => Divider(
        height: height,
        thickness: 0,
        color: IuiTokens.hairline(Theme.of(context).colorScheme),
      );
}
