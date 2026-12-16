// FlClash (GPL-3.0), see ../../LICENSE and ../../NOTICE.md.
// Moze 2026-12-13: keep the 44dp visual track over 48dp touch targets,
// allow wide translations, and spring from the previous painted position.
import 'dart:math' as math;

import 'package:fl_clash/ui/context.dart';
import 'package:fl_clash/ui/navigation_dock.dart' show DockSpring;
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';

class SegmentedControl<T> extends StatefulWidget {
  const SegmentedControl({
    super.key,
    required this.segments,
    required this.value,
    required this.onChanged,
    this.keyFor,
    this.controller,
    this.scrollbarKey,
  });

  final List<(T, String)> segments;
  final T value;
  final ValueChanged<T>? onChanged;
  final Key? Function(T option)? keyFor;
  final ScrollController? controller;
  final Key? scrollbarKey;

  @override
  State<SegmentedControl<T>> createState() => _SegmentedControlState<T>();
}

class _SegmentedControlState<T> extends State<SegmentedControl<T>> {
  static const _inset = 4.0;
  final _ownScroll = ScrollController(keepScrollOffset: false);
  ScrollController get _scroll => widget.controller ?? _ownScroll;

  @override
  void didUpdateWidget(covariant SegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) _last = null;
  }

  Widget _withScrollbar(Widget child) {
    final key = widget.scrollbarKey;
    if (key == null) return child;
    return Scrollbar(
      key: key,
      controller: _scroll,
      thumbVisibility: true,
      thickness: 2,
      radius: const Radius.circular(2),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: child,
      ),
    );
  }

  (int, double, double, double, bool)? _last;

  @override
  void dispose() {
    _ownScroll.dispose();
    super.dispose();
  }

  // Only scroll this control, never the containing chat or settings list.
  void _reveal(
    int index,
    double start,
    double end,
    double viewport,
    bool reduced,
  ) {
    final bounds = (index, start, end, viewport, reduced);
    if (bounds == _last) return;
    final initial = _last == null;
    _last = bounds;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || bounds != _last || !_scroll.hasClients || index < 0) {
        return;
      }
      final offset = _scroll.offset;
      final next =
          (start < offset || end - start >= viewport
                  ? start
                  : math.max(offset, end - viewport))
              .clamp(0.0, _scroll.position.maxScrollExtent)
              .toDouble();
      if (offset == next && !_scroll.position.isScrollingNotifier.value) return;
      if (initial || reduced) {
        _scroll.jumpTo(next);
      } else {
        _scroll.animateTo(
          next,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final segments = widget.segments;
    if (segments.isEmpty) return const SizedBox.shrink();
    final scheme = context.colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final index = segments.indexWhere((segment) => segment.$1 == widget.value);
    final theme = Theme.of(context);
    final dense = segments.length >= 5;
    final style = dense && theme.platform == TargetPlatform.macOS
        ? AppTextStyle.footnote
        : AppTextStyle.subheadline;
    final normal = style.of(context);
    final emphasis = style.of(context, emphasized: true);
    final selectedSurface =
        theme.segmentedButtonTheme.style?.backgroundColor?.resolve(const {
          WidgetState.selected,
        }) ??
        scheme.primary;
    final enabled = widget.onChanged != null;
    final widths = <double>[];
    var height = 48.0;
    // Measure both weights before selection so the row never reflows on a tap.
    for (final (_, label) in segments) {
      var width = 48.0;
      for (final style in [normal, emphasis]) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        width = math.max(
          width,
          painter.width.ceilToDouble() + (dense ? 9 : 20),
        );
        height = math.max(height, painter.height.ceilToDouble() + 16);
        painter.dispose();
      }
      widths.add(width);
    }
    final natural = widths.fold<double>(0, (a, b) => a + b);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : natural + _inset * 2;
        final available = math.max(0.0, viewport - _inset * 2);
        final equal = available / segments.length;
        final spare = math.max(0.0, available - natural) / segments.length;
        final uniform = widths.every((width) => width <= equal);
        final cells = [
          for (final width in widths) uniform ? equal : width + spare,
        ];
        final start = index < 0
            ? 0.0
            : cells.take(index).fold<double>(0, (a, b) => a + b);
        final extent = index < 0 ? 0.0 : cells[index];
        _reveal(index, start, start + extent + _inset * 2, viewport, reduced);
        return SizedBox(
          height: height,
          width: viewport,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: context.raisedSurfaceLevel.colorOf(scheme),
                    shape: AppShape.full,
                  ),
                ),
              ),
              _withScrollbar(
                SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: _inset),
                  child: Stack(
                    children: [
                      if (index >= 0)
                        Positioned.fill(
                          child: _SegmentIndicator(
                            start: start,
                            width: extent,
                            reduced: reduced,
                            color: enabled
                                ? selectedSurface
                                : scheme.onSurface.withValues(alpha: .12),
                          ),
                        ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, (option, label)) in segments.indexed)
                            SizedBox(
                              width: cells[i],
                              child: Semantics(
                                key: widget.keyFor?.call(option),
                                selected: option == widget.value,
                                enabled: enabled,
                                button: true,
                                child: FocusRing(
                                  shape: AppShape.full,
                                  standsOff: option == widget.value,
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      customBorder: AppShape.full,
                                      mouseCursor: !enabled
                                          ? SystemMouseCursors.forbidden
                                          : option == widget.value
                                          ? SystemMouseCursors.basic
                                          : null,
                                      splashFactory:
                                          option == widget.value || reduced
                                          ? NoSplash.splashFactory
                                          : null,
                                      // Keep keyboard focus on a selected, enabled segment.
                                      onTap: !enabled
                                          ? null
                                          : option == widget.value
                                          ? () {}
                                          : () =>
                                                widget.onChanged?.call(option),
                                      child: Center(
                                        child: AnimatedDefaultTextStyle(
                                          duration: reduced
                                              ? Duration.zero
                                              : const Duration(
                                                  milliseconds: 200,
                                                ),
                                          style:
                                              (option == widget.value
                                                      ? emphasis
                                                      : normal)
                                                  .copyWith(
                                                    color: !enabled
                                                        ? scheme.onSurface
                                                              .withValues(
                                                                alpha: .38,
                                                              )
                                                        : option == widget.value
                                                        ? scheme.onPrimary
                                                        : scheme
                                                              .onSurfaceVariant,
                                                  ),
                                          child: Text(
                                            label,
                                            maxLines: 1,
                                            softWrap: false,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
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

final _selectionSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 250),
);

class _SegmentIndicator extends StatefulWidget {
  const _SegmentIndicator({
    required this.start,
    required this.width,
    required this.reduced,
    required this.color,
  });
  final double start, width;
  final bool reduced;
  final Color color;
  @override
  State<_SegmentIndicator> createState() => _SegmentIndicatorState();
}

class _SegmentIndicatorState extends State<_SegmentIndicator>
    with TickerProviderStateMixin {
  late final _start = DockSpring(this, widget.start);
  late final _width = DockSpring(this, widget.width);
  late final _motion = Listenable.merge([_start, _width]);

  @override
  void didUpdateWidget(_SegmentIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final (spring, target) in [
      (_start, widget.start),
      (_width, widget.width),
    ]) {
      if (widget.reduced) {
        if (spring.target != target || spring.value != target) {
          spring.jumpTo(target);
        }
      } else if (spring.target != target) {
        spring.springTo(target, _selectionSpring);
      }
    }
  }

  @override
  void dispose() {
    _start.dispose();
    _width.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _motion,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: widget.color,
            shape: AppShape.full,
          ),
        ),
        builder: (_, child) => Stack(
          children: [
            PositionedDirectional(
              start: _start.value,
              top: 6,
              bottom: 6,
              width: math.max(0, _width.value),
              child: child!,
            ),
          ],
        ),
      ),
    );
  }
}
