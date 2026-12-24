import 'dart:math' as math;
import 'moze_appearance.dart';

import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Keep the very same content element across every width/rail transition.
/// The preferred width is per window; clamping during a resize is temporary.
class MozeDesktopChatSplit extends StatefulWidget {
  const MozeDesktopChatSplit({
    required this.expanded,
    required this.sidebar,
    required this.content,
    super.key,
  });

  final bool expanded;
  final Widget sidebar;
  final Widget content;

  @override
  State<MozeDesktopChatSplit> createState() => _MozeDesktopChatSplitState();
}

class _MozeDesktopChatSplitState extends State<MozeDesktopChatSplit>
    with SingleTickerProviderStateMixin {
  // FlClash sidebar timing. Only explicit collapse/expand animates. Resizing
  // the actual window and dragging the 12 px handle track the pointer directly.
  late final _expansion = AnimationController(
      vsync: this,
      value: widget.expanded ? 1 : 0,
      duration: const Duration(milliseconds: 250));
  double? _windowWidth;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _expansion.isAnimating) {
      _expansion.value = widget.expanded ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _expansion.dispose();
    super.dispose();
  }

  static const _defaultWidth = 268.0;
  static const _min = 224.0;
  double _preferred = _defaultWidth;
  bool _hot = false;
  bool _focused = false;
  bool _dragging = false;
  double? _start;

  @override
  void didUpdateWidget(MozeDesktopChatSplit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded != widget.expanded) {
      if (MediaQuery.disableAnimationsOf(context) ||
          _windowWidth != MediaQuery.sizeOf(context).width) {
        _expansion.value = widget.expanded ? 1 : 0;
      } else if (widget.expanded) {
        _expansion.forward();
      } else {
        _expansion.reverse();
      }
    }
    if (!widget.expanded) {
      _hot = _focused = _dragging = false;
      _start = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    _windowWidth = MediaQuery.sizeOf(context).width;
    final direction = Directionality.of(context);
    final sign = direction == TextDirection.ltr ? 1.0 : -1.0;
    final scheme = Theme.of(context).colorScheme;
    final blur = MozeAppearanceScope.blurSidebar(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return LayoutBuilder(builder: (context, limits) {
      final max = (limits.maxWidth - 400.0).clamp(_min, 424.0);
      final width = _preferred.clamp(_min, max);
      final rail = math.min(60.0, limits.maxWidth);
      final sidebarWidth = widget.expanded ? width : rail;

      void change(double value) {
        if (!mounted || !widget.expanded || !value.isFinite) return;
        final next = value.clamp(_min, max);
        if (next != _preferred) setState(() => _preferred = next);
      }

      void end({bool cancel = false}) {
        if (!mounted || !_dragging) return;
        setState(() {
          if (cancel) _preferred = _start ?? _preferred;
          _dragging = false;
          _start = null;
        });
      }

      void reset() => setState(() => _preferred = _defaultWidth);

      return AnimatedBuilder(
          animation: _expansion,
          // Keep this inside the moving clip: resizing the center or
          // reversing the rail can reuse the unchanged sidebar display list.
          // A changed viewport height, selection or theme still paints.
          child: RepaintBoundary(child: widget.sidebar),
          builder: (_, sidebar) {
            final progress = Easing.standard.transform(_expansion.value);
            // During a rapid shrink past 640dp a closing sidebar can
                final visible = math.min(limits.maxWidth, rail + (width - rail) * progress);
            return Stack(fit: StackFit.expand, children: [
              Row(children: [
                SizedBox(
                    width: visible,
                    child: ColoredBox(
                        color: blur
                            ? Colors.transparent
                            : SurfaceLevel.page.colorOf(scheme),
                        child: ClipRect(
                            child: OverflowBox(
                                alignment: AlignmentDirectional.centerStart,
                                minWidth: sidebarWidth,
                                maxWidth: sidebarWidth,
                                child: sidebar)))),
                Expanded(
                    key: const ValueKey('desktop-center-pane'),
                    child: Material(
                        color: SurfaceLevel.page.colorOf(scheme),
                        child: widget.content)),
              ]),
              if (widget.expanded)
                PositionedDirectional(
                  start: visible - 6,
                  top: 0,
                  bottom: 0,
                  width: 12,
                  child: TextFieldTapRegion(
                    child: Focus(
                      onFocusChange: (value) {
                        if (mounted && widget.expanded) {
                          setState(() => _focused = value);
                        }
                      },
                      onKeyEvent: (node, event) {
                        if (event is KeyUpEvent) return KeyEventResult.ignored;
                        switch (event.logicalKey) {
                          case LogicalKeyboardKey.arrowLeft:
                            change(width - sign * 16);
                          case LogicalKeyboardKey.arrowRight:
                            change(width + sign * 16);
                          case LogicalKeyboardKey.home:
                            reset();
                          case LogicalKeyboardKey.escape when _dragging:
                            end(cancel: true);
                          default:
                            return KeyEventResult.ignored;
                        }
                        return KeyEventResult.handled;
                      },
                      child: Semantics(
                        label: zh ? '调整侧栏宽度' : 'Resize sidebar',
                        value: '${width.round()}',
                        increasedValue: width < max
                            ? '${(width + 16).clamp(_min, max).round()}'
                            : null,
                        decreasedValue: width > _min
                            ? '${(width - 16).clamp(_min, max).round()}'
                            : null,
                        hint: zh
                            ? '拖动或按左右键，双击恢复默认宽度'
                            : 'Drag or use arrow keys. Double-click to reset.',
                        onIncrease:
                            width < max ? () => change(width + 16) : null,
                        onDecrease:
                            width > _min ? () => change(width - 16) : null,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          onEnter: (_) => setState(() => _hot = true),
                          onExit: (_) => setState(() => _hot = false),
                          child: GestureDetector(
                            key: const ValueKey('desktop-sidebar-divider'),
                            behavior: HitTestBehavior.opaque,
                            dragStartBehavior: DragStartBehavior.down,
                            onDoubleTap: reset,
                            onHorizontalDragStart: (_) => setState(() {
                              _dragging = true;
                              _start = _preferred;
                            }),
                            onHorizontalDragUpdate: (details) {
                              if (_dragging) {
                                change(_preferred.clamp(_min, max) +
                                    details.delta.dx * sign);
                              }
                            },
                            onHorizontalDragEnd: (_) => end(),
                            onHorizontalDragCancel: () => end(cancel: true),
                            child: Center(
                              child: AnimatedContainer(
                                duration:
                                    MediaQuery.disableAnimationsOf(context)
                                        ? Duration.zero
                                        : const Duration(milliseconds: 95),
                                curve: Easing.standard,
                                width: 2,
                                color: _dragging || _focused
                                    ? scheme.primary
                                    : _hot
                                        ? scheme.primary.withValues(alpha: .52)
                                        : Colors.transparent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ]);
          });
    });
  }
}
