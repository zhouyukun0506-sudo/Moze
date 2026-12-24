import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

enum ThoughtCloudTone { normal, detour }

class ThoughtCloudItem {
  const ThoughtCloudItem({
    required this.id,
    required this.gist,
    this.detail = '',
    this.elapsed,
    this.tone = ThoughtCloudTone.normal,
  });

  final String id;
  final String gist;
  final String detail;
  final String? elapsed;
  final ThoughtCloudTone tone;

  ThoughtCloudItem copyWith({
    String? gist,
    String? detail,
    String? elapsed,
    ThoughtCloudTone? tone,
  }) =>
      ThoughtCloudItem(
        id: id,
        gist: gist ?? this.gist,
        detail: detail ?? this.detail,
        elapsed: elapsed ?? this.elapsed,
        tone: tone ?? this.tone,
      );
}

/// Calm, cool pastel palette per cloudlet index (blue, lavender, mint, periwinkle).
class _CloudTint {
  const _CloudTint(this.bgDark, this.bgLight, this.fgDark, this.fgLight, this.glow);
  final Color bgDark, bgLight, fgDark, fgLight, glow;
}

const _tints = <_CloudTint>[
  _CloudTint(Color(0x264F86FF), Color(0xFFE7EFFF), Color(0xFFC4D8FF), Color(0xFF2C5CD6), Color(0xFF5E93FF)),
  _CloudTint(Color(0x267B5CFF), Color(0xFFF0EAFF), Color(0xFFD6C9FF), Color(0xFF6B47D8), Color(0xFF8E6BFF)),
  _CloudTint(Color(0x243BC9B8), Color(0xFFE2F8F4), Color(0xFFB4EFE7), Color(0xFF178A7D), Color(0xFF3BC9B8)),
  _CloudTint(Color(0x24498BFF), Color(0xFFE6F1FF), Color(0xFFBBDCFF), Color(0xFF2570D8), Color(0xFF5BA8FF)),
];

class ThoughtCloudCluster extends StatefulWidget {
  const ThoughtCloudCluster({
    required this.settled,
    required this.active,
    required this.converged,
    required this.summaryLabel,
    this.accent,
    this.maxWidth = 360,
    super.key,
  });

  final List<ThoughtCloudItem> settled;
  final ThoughtCloudItem? active;
  final bool converged;
  final String summaryLabel;
  final Color? accent;
  final double maxWidth;

  @override
  State<ThoughtCloudCluster> createState() => _ThoughtCloudClusterState();
}

class _ThoughtCloudClusterState extends State<ThoughtCloudCluster>
    with SingleTickerProviderStateMixin {
  final Set<String> _expandedIds = <String>{};
  bool _openAfterConverged = false;
  late final AnimationController _ambient;

  @override
  void initState() {
    super.initState();
    _ambient = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600))..repeat();
  }

  @override
  void didUpdateWidget(covariant ThoughtCloudCluster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.converged != oldWidget.converged) _openAfterConverged = false;
  }

  @override
  void dispose() {
    _ambient.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = widget.accent ?? const Color(0xFF6E9BFF);
    final activeItem = widget.converged ? null : widget.active;

    return Align(
      widthFactor: 1,
      alignment: Alignment.centerLeft,
      child: AnimatedSize(
        duration: const Duration(milliseconds: 480),
        curve: const Cubic(0.16, 1.0, 0.3, 1.0),
        alignment: Alignment.topCenter,
        child: widget.converged && !_openAfterConverged
            ? Padding(
                key: const ValueKey('cluster-quiet-chip'),
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: _QuietSummaryChip(
                  label: widget.summaryLabel,
                  dark: dark,
                  onTap: () => setState(() => _openAfterConverged = true),
                ),
              )
            : ConstrainedBox(
                key: const ValueKey('cluster-live-body'),
                constraints: BoxConstraints(maxWidth: widget.maxWidth),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.settled.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: [
                            for (var i = 0; i < widget.settled.length; i++)
                              _CloudletPop(
                                key: ValueKey('cloudlet-${widget.settled[i].id}'),
                                child: _MiniCloudlet(
                                  item: widget.settled[i],
                                  tint: widget.settled[i].tone == ThoughtCloudTone.detour
                                      ? _tints[1]
                                      : _tints[i % _tints.length],
                                  dark: dark,
                                  expanded: _expandedIds.contains(widget.settled[i].id),
                                  onTap: () => setState(() {
                                    if (!_expandedIds.remove(widget.settled[i].id)) {
                                      _expandedIds.add(widget.settled[i].id);
                                    }
                                  }),
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (widget.converged)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: GestureDetector(
                          onTap: () => setState(() => _openAfterConverged = false),
                          child: Text('收起云团',
                              style: TextStyle(fontSize: 11.5, color: dark ? Colors.white38 : Colors.black38)),
                        ),
                      ),
                    if (activeItem != null)
                      KeyedSubtree(
                        key: ValueKey('active-cloud-${activeItem.id}'),
                        child: _HeroThinkingCloud(
                          key: ValueKey('hero-${activeItem.id}'),
                          item: activeItem,
                          dark: dark,
                          accent: accent,
                          maxWidth: widget.maxWidth,
                          ambient: _ambient,
                        ),
                      )

                  ],
                ),
              ),
      ),
    );
  }
}

class _CloudletPop extends StatefulWidget {
  const _CloudletPop({required this.child, super.key});
  final Widget child;

  @override
  State<_CloudletPop> createState() => _CloudletPopState();
}

class _CloudletPopState extends State<_CloudletPop> with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  late final Animation<double> _a;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this);
    final curve = CurvedAnimation(
      parent: _c,
      curve: const Cubic(0.2, 1.35, 0.32, 1.0), // spring-like overshoot to ~1.07
    );
    _a = curve;
    _c.duration = const Duration(milliseconds: 640);
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _a,
      child: widget.child,
      builder: (_, child) {
        final v = _a.value;
        final opacity = (v * 2.6).clamp(0.0, 1.0);
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, (1 - v) * 14),
            child: Transform.scale(scale: (0.35 + 0.65 * v).clamp(0.05, 1.2), child: child),
          ),
        );
      },
    );
  }
}

class _MiniCloudlet extends StatelessWidget {
  const _MiniCloudlet({
    required this.item,
    required this.tint,
    required this.dark,
    required this.expanded,
    required this.onTap,
  });

  final ThoughtCloudItem item;
  final _CloudTint tint;
  final bool dark;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = dark ? tint.bgDark : tint.bgLight;
    final fg = dark ? tint.fgDark : tint.fgLight;
    final isDetour = item.tone == ThoughtCloudTone.detour;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        constraints: BoxConstraints(maxWidth: expanded ? 300 : 220),
        padding: EdgeInsets.symmetric(horizontal: 11, vertical: expanded ? 9 : 7),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(expanded ? 18 : 18),
          border: Border.all(
            color: (dark ? tint.glow : tint.glow).withValues(alpha: dark ? 0.22 : 0.18),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: dark ? Colors.black.withValues(alpha: 0.22) : tint.glow.withValues(alpha: 0.10),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (isDetour) ...[
                Icon(Icons.arrow_forward_rounded, size: 11, color: fg.withValues(alpha: 0.85)),
                const SizedBox(width: 4),
              ] else ...[
                Container(
                  width: 4.5, height: 4.5,
                  margin: const EdgeInsets.only(right: 6, top: 1),
                  decoration: BoxDecoration(shape: BoxShape.circle, color: fg.withValues(alpha: 0.75)),
                ),
              ],
              Flexible(
                child: Text(
                  item.gist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg, letterSpacing: 0.1),
                ),
              ),
            ]),
            if (expanded) ...[
              const SizedBox(height: 5),
              Text(
                item.detail,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, height: 1.4, color: fg.withValues(alpha: 0.80)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HeroThinkingCloud extends StatelessWidget {
  const _HeroThinkingCloud({
    required this.item,
    required this.dark,
    required this.accent,
    required this.maxWidth,
    required this.ambient,
    super.key,
  });

  final ThoughtCloudItem item;
  final bool dark;
  final Color accent;
  final double maxWidth;
  final Animation<double> ambient;

  @override
  Widget build(BuildContext context) {
    final fg = dark ? const Color(0xFFF0F4FF) : const Color(0xFF1E2C4F);
    return AnimatedBuilder(
      animation: ambient,
      builder: (context, _) {
        final t = ambient.value;
        final pulse = 0.5 + 0.5 * math.sin(t * 2 * math.pi);
        final floatY = math.sin(t * 2 * math.pi) * 1.6;
        return Transform.translate(
          offset: Offset(0, floatY),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Soft aura behind hero cloud.
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(30),
                    boxShadow: [
                      BoxShadow(
                        color: (dark ? const Color(0xFF5D84FF) : const Color(0xFF6C9BFF))
                            .withValues(alpha: (dark ? 0.24 : 0.20) + 0.10 * pulse),
                        blurRadius: 24 + 8 * pulse,
                        spreadRadius: 1,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                constraints: BoxConstraints(maxWidth: maxWidth),
                padding: const EdgeInsets.fromLTRB(15, 13, 16, 13),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(30),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: dark
                        ? [
                            const Color(0xFF26324F),
                            const Color(0xFF282744).withValues(alpha: 1.0),
                            const Color(0xFF1D3244),
                          ]
                        : [
                            Colors.white,
                            const Color(0xFFF1F5FF),
                            const Color(0xFFF4EFFF),
                          ],
                  ),
                  border: Border.all(
                    color: dark ? Colors.white.withValues(alpha: 0.10 + 0.08 * pulse) : accent.withValues(alpha: 0.20),
                    width: 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(30),
                  child: Stack(
                    children: [
                      // Subtle traveling iridescent sheen band.
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _SheenPainter(progress: t),
                          ),
                        ),
                      ),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Container(
                          width: 26, height: 26,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: RadialGradient(
                              colors: [
                                accent.withValues(alpha: 0.32),
                                accent.withValues(alpha: 0.08),
                              ],
                            ),
                          ),
                          child: Icon(Icons.auto_awesome_rounded, size: 14, color: dark ? const Color(0xFFB8D0FF) : accent),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 320),
                            child: Text(
                              item.gist,
                              key: ValueKey(item.gist),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.3, color: fg),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        _BreathingDots(color: dark ? const Color(0xFFA8C4FF) : accent, phase: t),
                      ]),
                    ],
                  ),
                ),
              ),
              // Two tiny trailing thought dots under the cloud.
              Positioned(
                left: 22,
                bottom: -7,
                child: IgnorePointer(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        width: 5, height: 5,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: accent.withValues(alpha: 0.45)),
                      ),
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Container(
                          width: 3.5, height: 3.5,
                          decoration: BoxDecoration(shape: BoxShape.circle, color: accent.withValues(alpha: 0.30)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SheenPainter extends CustomPainter {
  _SheenPainter({required this.progress});
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width * (progress * 2.4 - 0.7);
    final rect = Rect.fromCenter(center: Offset(x, size.height / 2), width: size.width * 0.45, height: size.height * 2);
    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white.withValues(alpha: 0.06), Colors.transparent],
      ).createShader(rect);
    canvas.save();
    canvas.translate(x, size.height / 2);
    canvas.rotate(-0.35);
    canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: size.width * 0.28, height: size.height * 2.4), paint..shader = null..color = Colors.white.withValues(alpha: 0.035));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SheenPainter old) => old.progress != progress;
}

class _BreathingDots extends StatelessWidget {
  const _BreathingDots({required this.color, required this.phase});
  final Color color;
  final double phase;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(3, (i) {
        final p = (phase * 2 + i * 0.24) % 1.0;
        final lift = math.sin(p * math.pi) * 2.4;
        final alpha = 0.3 + 0.7 * math.sin(p * math.pi);
        return Transform.translate(
          offset: Offset(0, -lift),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1.6),
            child: Container(
              width: 4, height: 4,
              decoration: BoxDecoration(shape: BoxShape.circle, color: color.withValues(alpha: alpha)),
            ),
          ),
        );
      }),
    );
  }
}

class _QuietSummaryChip extends StatelessWidget {
  const _QuietSummaryChip({required this.label, required this.dark, required this.onTap});

  final String label;
  final bool dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final border = dark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.06);
    final fg = dark ? Colors.white.withValues(alpha: 0.62) : const Color(0xFF4C5875);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: dark ? Colors.white.withValues(alpha: 0.04) : Colors.black.withValues(alpha: 0.025),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.cloud_outlined, size: 14, color: fg),
          const SizedBox(width: 5),
          Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: fg))),
          const SizedBox(width: 3),
          Icon(Icons.expand_more_rounded, size: 14, color: fg.withValues(alpha: 0.6)),
        ]),
      ),
    );
  }
}
