import 'dart:math' as math;

import 'dart:ui' show lerpDouble;

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';

enum _SplitCommand { balance, swap, close }

/// A horizontal pair. Both panes stay mounted while their visible widths change.
class ChatVirtualSplit extends StatefulWidget {
  const ChatVirtualSplit({
    required this.chat,
    required this.tool,
    required this.open,
    required this.toolFocused,
    required this.toolLabel,
    required this.toolIcon,
    required this.onFocus,
    required this.onClose,
    this.backDrag = 0,
    super.key,
  });

  final Widget chat;
  final Widget tool;
  final bool open;
  final bool toolFocused;

  /// Predictive back drag, 0 (split at rest) to 1 (chat full width). The panes
  /// follow it while the user drags the system back gesture.
  final double backDrag;
  final String toolLabel;
  final IconData toolIcon;
  final ValueChanged<bool> onFocus;
  final VoidCallback onClose;

  @override
  State<ChatVirtualSplit> createState() => _ChatVirtualSplitState();
}

class _ChatVirtualSplitState extends State<ChatVirtualSplit>
    with SingleTickerProviderStateMixin {
  static const _peek = .15;
  static const _even = .5;
  static const _wide = 1 - _peek;
  static const _dividerWidth = 20.0;
  late final AnimationController _chatShare = AnimationController(
    vsync: this,
    value: widget.open ? _shareFor(widget.toolFocused) : 1,
    duration: const Duration(milliseconds: 220),
  );
  bool _chatOnLeft = true;
  bool _balanced = false;

  static double _shareFor(bool toolFocused) => toolFocused ? _peek : _wide;

  @override
  void didUpdateWidget(covariant ChatVirtualSplit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open != widget.open ||
        oldWidget.toolFocused != widget.toolFocused ||
        oldWidget.toolLabel != widget.toolLabel) {
      _balanced = false;
      _snap(widget.open ? _shareFor(widget.toolFocused) : 1);
    }
  }

  @override
  void dispose() {
    _chatShare.dispose();
    super.dispose();
  }

  void _snap(double share) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _chatShare.value = share;
    } else {
      _chatShare.animateTo(share, curve: Curves.easeOutCubic);
    }
  }

  void _focus(bool tool) {
    if (_balanced) setState(() => _balanced = false);
    _snap(_shareFor(tool));
    widget.onFocus(tool);
  }

  void _balance() {
    setState(() => _balanced = true);
    _snap(_even);
  }

  void _drag(double delta, double width) {
    final direction = _chatOnLeft ? 1 : -1;
    _chatShare.value =
        (_chatShare.value + direction * delta / width).clamp(_peek, _wide);
  }

  void _endDrag(double velocity, double width) {
    final direction = _chatOnLeft ? 1 : -1;
    final projected = _chatShare.value + direction * velocity * .12 / width;
    if (projected < (_peek + _even) / 2) {
      _focus(true);
    } else if (projected > (_even + _wide) / 2) {
      _focus(false);
    } else {
      _balance();
    }
  }

  String _label(BuildContext context, String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, constraints) {
      return AnimatedBuilder(
        animation: _chatShare,
        builder: (context, _) {
          final share = widget.backDrag > 0
              ? lerpDouble(_chatShare.value, 1, widget.backDrag)!
              : _chatShare.value;
          final reveal = ((1 - share) / _peek).clamp(0.0, 1.0);
          final gutter = _dividerWidth * reveal;
          final width = math.max(constraints.maxWidth - gutter, 1.0);
          // Focus changes move the viewport edge without changing its content
          // size. An explicitly balanced split lays out both panes at half width.
          final normalWidth = widget.open
              ? math.max(constraints.maxWidth - _dividerWidth, 1.0) *
                  (_balanced ? _even : _wide)
              : constraints.maxWidth;
          final chatWidth = width * share;
          final toolWidth = width - chatWidth;
          final leftWidth = _chatOnLeft ? chatWidth : toolWidth;
          final radius = AppRadius.all(AppCorner.md * reveal);
          final showTool = widget.open || reveal > 0;

          return ColoredBox(
            color: SurfaceLevel.page.colorOf(scheme),
            child: Stack(
              children: [
                Positioned(
                  key: const ValueKey('virtual-chat-window'),
                  left: _chatOnLeft ? 0 : leftWidth + gutter,
                  top: 0,
                  bottom: 0,
                  width: chatWidth,
                  child: _window(
                    child: widget.chat,
                    radius: radius,
                    layoutWidth: normalWidth,
                    visible: true,
                    preview: showTool && share < .24,
                    // Use a black page when this is the sole pane in AMOLED.
                    // Blend into the raised surface continuously when split.
                    canvasColor: (scheme.surface == const Color(0xFF000000) ||
                            Theme.of(context).platform == TargetPlatform.macOS)
                        ? Color.lerp(
                            scheme.surface,
                            SurfaceLevel.card.colorOf(scheme),
                            reveal,
                          )
                        : null,
                    alignment:
                        _chatOnLeft ? Alignment.topRight : Alignment.topLeft,
                    icon: Icons.chat_bubble_outline,
                    label: _label(context, 'Focus chat', '放大对话'),
                    onFocus: () => _focus(false),
                    onDrag: (delta) => _drag(delta, width),
                    onDragEnd: (velocity) => _endDrag(velocity, width),
                  ),
                ),
                Positioned(
                  key: const ValueKey('virtual-tool-window'),
                  left: _chatOnLeft ? leftWidth + gutter : 0,
                  top: 0,
                  bottom: 0,
                  width: toolWidth,
                  child: _window(
                    child: widget.tool,
                    radius: radius,
                    layoutWidth: normalWidth,
                    visible: showTool,
                    preview: share > .76,
                    alignment:
                        _chatOnLeft ? Alignment.topLeft : Alignment.topRight,
                    icon: widget.toolIcon,
                    label: _label(context, 'Focus ${widget.toolLabel}',
                        '放大${widget.toolLabel}'),
                    onFocus: () => _focus(true),
                    onDrag: (delta) => _drag(delta, width),
                    onDragEnd: (velocity) => _endDrag(velocity, width),
                  ),
                ),
                if (widget.open && gutter > 0)
                  Positioned(
                    left: leftWidth - 10 + gutter / 2,
                    top: 0,
                    bottom: 0,
                    width: 20,
                    child: GestureDetector(
                      key: const ValueKey('virtual-screen-divider'),
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) => _chatShare.stop(),
                      onHorizontalDragUpdate: (details) =>
                          _drag(details.primaryDelta ?? 0, width),
                      onHorizontalDragEnd: (details) =>
                          _endDrag(details.primaryVelocity ?? 0, width),
                      onHorizontalDragCancel: () => _endDrag(0, width),
                      child: Center(
                        child: PopupMenuButton<_SplitCommand>(
                          tooltip: _label(context, 'Arrange windows', '调整窗口'),
                          padding: EdgeInsets.zero,
                          shape: AppShape.xl,
                          color:
                              SurfaceLevel.floatingOf(scheme).colorOf(scheme),
                          onSelected: (command) {
                            switch (command) {
                              case _SplitCommand.balance:
                                _balance();
                              case _SplitCommand.swap:
                                setState(() => _chatOnLeft = !_chatOnLeft);
                              case _SplitCommand.close:
                                widget.onClose();
                            }
                          },
                          itemBuilder: (context) => [
                            PopupMenuItem(
                              value: _SplitCommand.balance,
                              child:
                                  Text(_label(context, 'Split evenly', '均分空间')),
                            ),
                            PopupMenuItem(
                              value: _SplitCommand.swap,
                              child:
                                  Text(_label(context, 'Swap sides', '交换位置')),
                            ),
                            PopupMenuItem(
                              value: _SplitCommand.close,
                              child: Text(
                                  _label(context, 'Close split view', '收起双窗')),
                            ),
                          ],
                          child: SizedBox(
                            width: 24,
                            height: 56,
                            child: Center(
                              child: Container(
                                width: 4,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: scheme.outline,
                                  borderRadius: AppRadius.full,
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
          );
        },
      );
    });
  }

  Widget _window({
    required Widget child,
    required BorderRadius radius,
    required double layoutWidth,
    required bool visible,
    required bool preview,
    Color? canvasColor,
    required Alignment alignment,
    required IconData icon,
    required String label,
    required VoidCallback onFocus,
    required ValueChanged<double> onDrag,
    required ValueChanged<double> onDragEnd,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final accessible = visible && !preview;
    return Offstage(
      offstage: !visible,
      // The inner ClipRect still fences the moving content. Change only
      // the outer render object's clip mode at zero radius so editors and
      // other mounted panes are never remounted across a reversal.
      child: ClipRSuperellipse(
        borderRadius: radius,
        clipBehavior: radius == BorderRadius.zero ? Clip.none : Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ExcludeSemantics(
              excluding: !accessible,
              child: ExcludeFocus(
                excluding: !accessible,
                child: IgnorePointer(
                  ignoring: !accessible,
                  child: TickerMode(
                    enabled: visible,
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: alignment,
                        minWidth: layoutWidth,
                        maxWidth: layoutWidth,
                        child: RepaintBoundary(
                          child: Material(
                              color: canvasColor ?? SurfaceLevel.card.colorOf(scheme),
                              child: child),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (visible && preview)
              Positioned.fill(
                child: Material(
                  color: SurfaceLevel.block.colorOf(scheme),
                  child: GestureDetector(
                    onHorizontalDragStart: (_) => _chatShare.stop(),
                    onHorizontalDragUpdate: (details) =>
                        onDrag(details.primaryDelta ?? 0),
                    onHorizontalDragEnd: (details) =>
                        onDragEnd(details.primaryVelocity ?? 0),
                    onHorizontalDragCancel: () => onDragEnd(0),
                    child: Semantics(
                      label: label,
                      button: true,
                      child: InkWell(
                        onTap: onFocus,
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: AppIcon(icon,
                                size: 19, color: scheme.onSurface),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
