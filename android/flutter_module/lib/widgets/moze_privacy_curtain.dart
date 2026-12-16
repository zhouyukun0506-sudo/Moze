import 'dart:ui' show ImageFilter;

import 'package:fl_clash/ui/shape.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../design_system/moze_style.dart';
import 'moze_primitives.dart';
import 'moze_product_motion.dart';

/// The remote canvas is *replaced*, never cross-faded or blurred. The only
/// pixels that may pass through ImageFiltered are the lock glyph itself.
class MozePrivacyCurtain extends StatelessWidget {
  const MozePrivacyCurtain({required this.onResume, super.key});
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final scheme = Theme.of(context).colorScheme;
    final background = scheme.brightness == Brightness.dark
        ? scheme.surface.withAlpha(255)
        : const Color(0xff101317);
    return ColoredBox(
      key: const ValueKey('remote-privacy-opaque'),
      color: background,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 64, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: reduced ? 1 : 0, end: 1),
                  duration: reduced ? Duration.zero : MozeMotion.enter,
                  curve: Curves.easeOutCubic,
                  builder: (_, t, child) {
                    if (t >= 1 || reduced) return child!;
                    final sigma = (1 - t) * 3;
                    return ImageFiltered(
                      imageFilter:
                          ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                      child:
                          Transform.scale(scale: .94 + .06 * t, child: child),
                    );
                  },
                  child: const AppIcon(Icons.lock_outline_rounded,
                      size: 32, color: Colors.white),
                ),
                const SizedBox(height: MozeStyle.inset),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    mozeT(context, 'Remote view hidden', '远控画面已遮罩'),
                    style:
                        MozeStyle.title(context).copyWith(color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 20),
                ElasticPress(
                  child: FilledButton.icon(
                    key: const ValueKey('remote-privacy-resume'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      shape: AppShape.full,
                    ),
                    icon: const AppIcon(Icons.visibility_outlined, size: 19),
                    onPressed: onResume,
                    label: Text(mozeT(context, 'Resume remote view', '恢复远控画面'),
                        textAlign: TextAlign.center),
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
