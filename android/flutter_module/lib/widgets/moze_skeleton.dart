import 'dart:math' as math;

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

/// Shapes share the 1600 ms cosine pulse of FlClash's ui/skeleton.dart.
/// One clock per loading group; tick only paint, not every widget and layout.
class _SkeletonPulse extends StatefulWidget {
  const _SkeletonPulse({required this.child});
  final Widget child;

  @override
  State<_SkeletonPulse> createState() => _SkeletonPulseState();
}

class _SkeletonPulseState extends State<_SkeletonPulse>
    with SingleTickerProviderStateMixin {
  static const _period = Duration(milliseconds: 1600);
  late final AnimationController _phase = AnimationController(
    vsync: this,
    duration: _period,
    value: DateTime.now().millisecondsSinceEpoch %
        _period.inMilliseconds /
        _period.inMilliseconds,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _phase.stop();
    } else if (!_phase.isAnimating) {
      _phase.repeat();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PulseScope(
        phase: _phase.isAnimating ? _phase : null,
        child: RepaintBoundary(child: ExcludeSemantics(child: widget.child)),
      );
}

class _PulseScope extends InheritedWidget {
  const _PulseScope({required this.phase, required super.child});
  final Animation<double>? phase;

  @override
  bool updateShouldNotify(_PulseScope oldWidget) => phase != oldWidget.phase;
}

class MozeSkeletonBox extends StatelessWidget {
  const MozeSkeletonBox({
    this.width = double.infinity,
    this.height = 14,
    this.radius = AppCorner.sm,
    super.key,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final pulse = context.dependOnInheritedWidgetOfExactType<_PulseScope>();
    if (pulse == null) {
      // A single placeholder outside a loading group owns its own clock.
      return _SkeletonPulse(
        child: Builder(
            builder: (context) => _box(context,
                context.dependOnInheritedWidgetOfExactType<_PulseScope>()!)),
      );
    }
    return _box(context, pulse);
  }

  Widget _box(BuildContext context, _PulseScope pulse) {
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _SkeletonPaint(
          Theme.of(context).colorScheme.surfaceContainerHighest,
          radius,
          pulse.phase,
        ),
      ),
    );
  }
}

class _SkeletonPaint extends CustomPainter {
  _SkeletonPaint(this.color, this.radius, this.phase) : super(repaint: phase);

  final Color color;
  final double radius;
  final Animation<double>? phase;

  @override
  void paint(Canvas canvas, Size size) {
    final t = phase?.value ?? 0;
    final opacity = .75 + .25 * math.cos(2 * math.pi * t);
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(
          Offset.zero & size, Radius.circular(radius)),
      Paint()..color = color.withValues(alpha: opacity),
    );
  }

  @override
  bool shouldRepaint(_SkeletonPaint oldDelegate) =>
      color != oldDelegate.color ||
      radius != oldDelegate.radius ||
      phase != oldDelegate.phase;
}

class MozeBotListSkeleton extends StatelessWidget {
  const MozeBotListSkeleton({this.count = 4, super.key});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scale = MediaQuery.textScalerOf(context);
    return _SkeletonPulse(
      child: Card(
        margin: const EdgeInsets.only(top: 2),
        color: context.raisedSurfaceLevel.colorOf(scheme),
        shape: AppShape.md,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < count; i++) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 16, 12),
                child: Row(
                  children: [
                    const MozeSkeletonBox(width: 38, height: 38, radius: 19),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          MozeSkeletonBox(
                              width: 140,
                              height: scale.scale(14),
                              radius: AppCorner.full),
                          const SizedBox(height: 7),
                          MozeSkeletonBox(
                              width: 210,
                              height: scale.scale(11),
                              radius: AppCorner.full),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (i < count - 1)
                const Divider(
                    height: 1, thickness: 0, indent: 64, endIndent: 16),
            ],
          ],
        ),
      ),
    );
  }
}

class MozeChatSkeleton extends StatelessWidget {
  const MozeChatSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return _SkeletonPulse(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
        children: const [
          Align(
            alignment: Alignment.centerRight,
            child:
                MozeSkeletonBox(width: 190, height: 42, radius: AppCorner.md),
          ),
          SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child:
                MozeSkeletonBox(width: 260, height: 76, radius: AppCorner.md),
          ),
          SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child:
                MozeSkeletonBox(width: 150, height: 38, radius: AppCorner.md),
          ),
          SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child:
                MozeSkeletonBox(width: 240, height: 92, radius: AppCorner.md),
          ),
        ],
      ),
    );
  }
}
