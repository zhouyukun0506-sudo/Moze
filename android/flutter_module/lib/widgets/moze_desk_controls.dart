part of 'moze_desktop_tools.dart';

/// A popup can outlive the sidebar. Re-evaluate the phone projection while the
/// popup is on screen instead of capturing the label at the time of opening.
class _DeskMenuLabel extends StatelessWidget {
  const _DeskMenuLabel(
      {required this.tab, required this.controller, super.key});
  final MozeDeskTarget tab;
  final MozeInlinePhoneController? controller;

  @override
  Widget build(BuildContext context) {
    final owner = controller;
    if (!tab.isPhone || owner == null) {
      return Text(tab.title, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return ListenableBuilder(
        listenable: owner,
        builder: (context, child) {
          final row = owner.desktopThread(
              tab.deviceId, tab.grantId, tab.botId, tab.threadId);
          return Text(
              row?.title ?? mozeT(context, 'Phone unavailable', '手机暂不可用'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis);
        });
  }
}

class _DeckButton extends StatelessWidget {
  const _DeckButton({
    required this.tooltip,
    required this.icon,
    required this.action,
    this.selected = false,
  });
  final IconData icon;
  final String tooltip;
  final bool selected;
  final VoidCallback? action;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;
    return SizedBox.square(
        dimension: 44,
        child: IconButton(
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          iconSize: 18,
          icon: AppIcon(icon, size: 18),
          color: selected ? color.primary : color.onSurfaceVariant,
          isSelected: selected,
          onPressed: action,
        ));
  }
}

/// FlClash sidebar geometry: inset 12, continuous 10-point shape, one
/// semantic target per action. Selection never changes a tab's text bounds.
class _DeskTab extends StatelessWidget {
  const _DeskTab(
      {required this.tab,
      required this.local,
      required this.phone,
      required this.active,
      required this.compact,
      required this.onTap,
      required this.onClose,
      super.key});
  final MozeDeskTarget tab;
  final Map<String, Object?>? local;
  final PairedPhoneRow? phone;
  final bool active, compact;
  final VoidCallback onTap, onClose;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final n = local?['unreadCount'] ?? local?['unread'];
    final unread =
        tab.isPhone ? phone?.unread == true : n == true || (n is num && n > 0);
    final localLabel = local?['title']?.toString().trim() ?? '';
    final title = phone?.title ?? (localLabel.isEmpty ? tab.title : localLabel);
    final shape = AppShape.all(17);
    final foreground = active ? colors.onSurface : colors.onSurfaceVariant;
    final tag = mozeT(context, 'Unread', '未读');
    return Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Material(
            color: active
                ? colors.brightness == Brightness.dark
                    ? colors.surfaceContainerHigh
                    : colors.surfaceContainerLowest
                : Colors.transparent,
            shape: shape,
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            clipBehavior: Clip.antiAlias,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Semantics(
                  selected: active,
                  button: true,
                  child: Tooltip(
                      message: title,
                      excludeFromSemantics: true,
                      child: InkWell(
                          customBorder: shape,
                          onTap: onTap,
                          hoverColor: colors.onSurface.withValues(alpha: .055),
                          highlightColor:
                              colors.onSurface.withValues(alpha: .085),
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                  minWidth: 44, minHeight: 44),
                              child: Padding(
                                  padding: EdgeInsetsDirectional.only(
                                      start: compact ? 8 : 12, end: 2),
                                  child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (tab.isPhone) ...[
                                          AppIcon(Icons.phone_android,
                                              size: 15, color: foreground),
                                          const SizedBox(width: 6),
                                        ],
                                        ConstrainedBox(
                                            constraints: BoxConstraints(
                                                maxWidth: compact ? 120 : 242),
                                            child: Text(title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .labelLarge
                                                    ?.copyWith(
                                                        color: foreground,
                                                        fontWeight: active
                                                            ? FontWeight.w600
                                                            : FontWeight
                                                                .w500))),
                                        if (unread) ...[
                                          const SizedBox(width: 7),
                                          Semantics(
                                              label: tag,
                                              child: DecoratedBox(
                                                  key: ValueKey((
                                                    'desk-unread',
                                                    tab.identity
                                                  )),
                                                  decoration: ShapeDecoration(
                                                      shape:
                                                          const CircleBorder(),
                                                      color: colors
                                                                  .brightness ==
                                                              Brightness.dark
                                                          ? const Color(
                                                              0xff84b7ff)
                                                          : const Color(
                                                              0xff2369d4)),
                                                  child: const SizedBox.square(
                                                      dimension: 6))),
                                        ]
                                      ])))))),
              SizedBox.square(
                  dimension: 44,
                  child: IconButton(
                      key: ValueKey(('desk-close', tab.identity)),
                      tooltip: mozeT(context, 'Close tab', '关闭标签'),
                      icon: AppIcon(Icons.close,
                          size: 15,
                          color: foreground.withValues(
                              alpha: active ? 0.85 : 0.70)),
                      onPressed: onClose)),
            ])));
  }
}

typedef _Resize = void Function(double? width, {bool persist});

/// The pointer's starting screen position is stable while the splitter moves.
/// Only commit on release. A pointer cancellation or Escape restores the
/// previous preference, including the initial automatic-width state.
class _DeskGrip extends StatefulWidget {
  const _DeskGrip(
      {required this.width,
      required this.max,
      required this.preference,
      required this.onResize});
  final double width, max;
  final double? preference;
  final _Resize onResize;

  @override
  State<_DeskGrip> createState() => _DeskGripState();
}

class _DeskGripState extends State<_DeskGrip> {
  bool _hover = false, _focused = false;
  double? _origin, _previous;
  double _start = 0, _last = 0;
  double _bound(double v) => v.clamp(350.0, widget.max).toDouble();
  void _step(int direction) =>
      widget.onResize(_bound(widget.width + direction * 16), persist: true);
  void _reset() => widget.onResize(null, persist: true);
  void _cancel() {
    if (_origin == null) return;
    setState(() => _origin = null);
    widget.onResize(_previous);
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;
    final lit = _hover || _focused || _origin != null;
    final hint = mozeT(context, 'Resize comparison · double-click to reset',
        '拖动调节对照区宽度 · 双击复位');
    return Semantics(
        label: hint,
        value: '${widget.width.round()}',
        increasedValue: '${_bound(widget.width + 16).round()}',
        decreasedValue: '${_bound(widget.width - 16).round()}',
        onIncrease: () => _step(1),
        onDecrease: () => _step(-1),
        child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _step(1),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _step(-1),
              const SingleActivator(LogicalKeyboardKey.home): _reset,
              if (_origin != null)
                const SingleActivator(LogicalKeyboardKey.escape): _cancel,
            },
            child: Focus(
              onFocusChange: (value) {
                if (mounted) setState(() => _focused = value);
              },
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                onEnter: (_) => setState(() => _hover = true),
                onExit: (_) => setState(() => _hover = false),
                child: Builder(
                    builder: (inner) => GestureDetector(
                        key: const ValueKey('desk-compare-divider'),
                        behavior: HitTestBehavior.opaque,
                        onDoubleTap: _reset,
                        onHorizontalDragStart: (d) {
                          Focus.of(inner).requestFocus();
                          _previous = widget.preference;
                          _start = _last = widget.width;
                          setState(() => _origin = d.globalPosition.dx);
                        },
                        onHorizontalDragUpdate: (d) {
                          if (_origin == null) return;
                          _last =
                              _bound(_start + _origin! - d.globalPosition.dx);
                          widget.onResize(_last);
                        },
                        onHorizontalDragCancel: _cancel,
                        onHorizontalDragEnd: (_) {
                          if (_origin == null) return;
                          setState(() => _origin = null);
                          widget.onResize(_bound(_last), persist: true);
                        },
                        child: Stack(alignment: Alignment.center, children: [
                          Positioned.fill(
                              child: Center(
                                  child: SizedBox(
                                      width: 1,
                                      height: double.infinity,
                                      child: ColoredBox(
                                          color: color.onSurface
                                              .withValues(alpha: .12))))),
                          AnimatedContainer(
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 135),
                              curve: Easing.standard,
                              width: lit ? 4 : 3,
                              height: lit ? 44 : 28,
                              decoration: ShapeDecoration(
                                  shape: AppShape.full,
                                  color: lit
                                      ? color.primary
                                      : color.onSurfaceVariant
                                          .withValues(alpha: .34))),
                        ]))),
              ),
            )));
  }
}
