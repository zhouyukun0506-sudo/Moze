part of '../main.dart';

/// The live row is the first child of a reversed sliver. Its leading offset
/// is always zero, so record its own height at layout time. Reading another
/// RenderBox.size during applyContentDimensions violates Flutter's contract.
class _MeasuredTail extends SingleChildRenderObjectWidget {
  const _MeasuredTail({required super.child, super.key});
  @override
  _TailBox createRenderObject(BuildContext context) => _TailBox();
}

class _TailBox extends RenderProxyBox {
  double extent = 0;
  @override
  void performLayout() {
    super.performLayout();
    extent = size.height;
  }
}

/// A reversed, variable-height sliver estimates its total extent. Using that
/// estimate to pin a reader causes jumps, especially with thousands of rows.
/// Compare the same mounted row across layouts. The live row measures its
/// own extent, and saved messages use their exact offset in sliver coordinates.
double? _rowAnchor(GlobalKey key) {
  final element = key.currentContext;
  if (element == null || !element.mounted) return null;
  return _anchorOffset(element.findRenderObject());
}

double? _anchorOffset(RenderObject? node) {
  if (node is _TailBox && node.attached) return node.extent;
  while (node is RenderBox && node.attached) {
    final data = node.parentData;
    if (data is SliverMultiBoxAdaptorParentData) {
      return data.layoutOffset;
    }
    node = node.parent;
  }
  return null;
}

class _TranscriptController extends ScrollController {
  _TranscriptController() : super(keepScrollOffset: false);
  ({RenderObject target, double end})? _anchor;

  void remember(GlobalKey key, {bool replaceLive = false}) {
    if (!hasClients ||
        (_anchor != null && !(replaceLive && _anchor?.target is _TailBox)))
      return;
    // Capture an active render object now, not a BuildContext that may have
    // been deactivated when the live row is replaced by a persisted message.
    final target = key.currentContext?.findRenderObject();
    final end = _anchorOffset(target);
    if (target != null && end != null) _anchor = (target: target, end: end);
  }

  void forgetAnchor() => _anchor = null;

  double _delta() {
    final anchor = _anchor;
    _anchor = null;
    if (anchor == null) return 0;
    final end = _anchorOffset(anchor.target);
    return end == null ? 0 : end - anchor.end;
  }

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics,
          ScrollContext context, ScrollPosition? oldPosition) =>
      _TranscriptPosition(
        physics: physics,
        context: context,
        oldPosition: oldPosition,
        keepScrollOffset: false,
        correction: _delta,
      );
}

class _TranscriptPosition extends ScrollPositionWithSingleContext {
  _TranscriptPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required super.keepScrollOffset,
    required this.correction,
  });

  final double Function() correction;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final delta = correction();
    if (delta.abs() > .25 && hasPixels && pixels > minScrollExtent) {
      final next = (pixels + delta).clamp(minScrollExtent, maxScrollExtent);
      if ((next - pixels).abs() > .25) {
        // Layout-only adjustment before painting. Unlike jumpTo this preserves
        // an in-progress drag, wheel movement or ballistic scroll.
        correctPixels(next);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

class _TranscriptTitle extends StatelessWidget {
  const _TranscriptTitle({
    required this.name,
    required this.profile,
    required this.model,
    required this.onChooseModel,
  });

  final String name;
  final Map<String, Object?>? profile;
  final String? model;
  final VoidCallback? onChooseModel;

  static double height(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return math.max(58, scale.scale(16) * 1.375 + scale.scale(12) * 1.5 + 14);
  }

  @override
  Widget build(BuildContext context) {
    final label = model;
    final canChoose = label != null && onChooseModel != null;
    final content = LayoutBuilder(builder: (context, constraints) {
      final largeText = MediaQuery.textScalerOf(context).scale(16) > 22;
      final avatar =
          profile != null && constraints.maxWidth >= (largeText ? 430 : 218);
      final modelText =
          (largeText && constraints.maxWidth < 330 && label != null)
              ? label.split(' · ').last
              : label;
      return Row(children: [
        if (avatar) ...[
          BotIdentity(bot: profile!, size: 32),
          const SizedBox(width: 10),
        ],
        Expanded(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MozeStyle.title(context)),
            if (label != null)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                    child: Text(modelText!,
                        semanticsLabel: label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MozeStyle.metadata(context))),
                if (canChoose && constraints.maxWidth > 42) ...[
                  const SizedBox(width: 2),
                  AppIcon(Icons.expand_more,
                      size: 15,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ]
              ]),
          ],
        )),
      ]);
    });
    if (!canChoose) return content;
    return Tooltip(
      message: _text(context, 'Switch model: $label', '切换模型：$label'),
      child: InkWell(
        key: const ValueKey('chat-transcript-model'),
        onTap: onChooseModel,
        customBorder: AppShape.md,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: MozeStyle.touchTarget),
          child: content,
        ),
      ),
    );
  }
}

class _MeasuredBoxHeight extends SingleChildRenderObjectWidget {
  const _MeasuredBoxHeight({
    required this.onChanged,
    required super.child,
  });

  final ValueChanged<double> onChanged;

  @override
  _MeasuredBoxHeightRender createRenderObject(BuildContext context) =>
      _MeasuredBoxHeightRender(onChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    _MeasuredBoxHeightRender renderObject,
  ) {
    renderObject.onChanged = onChanged;
  }
}

class _MeasuredBoxHeightRender extends RenderProxyBox {
  _MeasuredBoxHeightRender(this.onChanged);

  ValueChanged<double> onChanged;
  double? _lastReported;
  bool _scheduled = false;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (_lastReported == null || (height - _lastReported!).abs() > 0.5) {
      _lastReported = height;
      if (!_scheduled) {
        _scheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scheduled = false;
          if (attached && _lastReported != null) {
            onChanged(_lastReported!);
          }
        });
      }
    }
  }
}

/// Computes the normalized color stops for [_ChatEdgeMistFade] so floating
/// top/bottom controls have soft mist contrast behind buttons and titles while
/// transcript content continues gently to the screen edges.
({List<Color> colors, List<double> stops}) mozeChatEdgeMistStops({
  required double height,
  required double topInset,
  required double bottomInset,
  required double safeTop,
  required double safeBottom,
}) {
  if (height < 160) {
    return (
      colors: const <Color>[Colors.white, Colors.white],
      stops: const <double>[0.0, 1.0],
    );
  }
  final usable = math.max(0.0, height - topInset - bottomInset);
  final preMargin = (usable * 0.08).clamp(2.0, 9.0);
  final topClear =
      (topInset + preMargin).clamp(20.0, height * 0.42).toDouble();
  final topZero = math
      .min(safeTop * 0.25, 7.0)
      .clamp(0.0, topClear - 12.0)
      .toDouble();
  final botClear = (height - bottomInset - preMargin)
      .clamp(math.min(height * 0.58, topClear + 24.0), height - 20.0)
      .toDouble();
  final botZero = (height - math.min(safeBottom * 0.25, 4.0))
      .clamp(botClear + 12.0, height)
      .toDouble();

  double topY(double u) => topZero + (topClear - topZero) * u;
  double botY(double v) => botClear + (botZero - botClear) * v;

  Color alphaColor(double a) =>
      Color.fromRGBO(255, 255, 255, a.clamp(0.0, 1.0));

  return (
    colors: <Color>[
      Colors.transparent,
      alphaColor(0.00),
      alphaColor(0.02),
      alphaColor(0.07),
      alphaColor(0.15),
      alphaColor(0.32),
      alphaColor(0.66),
      Colors.white,
      Colors.white,
      alphaColor(0.78),
      alphaColor(0.48),
      alphaColor(0.28),
      alphaColor(0.13),
      alphaColor(0.04),
      alphaColor(0.00),
      Colors.transparent,
    ],
    stops: <double>[
      0.0,
      topY(0.00) / height,
      topY(0.20) / height,
      topY(0.42) / height,
      topY(0.62) / height,
      topY(0.79) / height,
      topY(0.91) / height,
      topClear / height,
      botClear / height,
      botY(0.16) / height,
      botY(0.34) / height,
      botY(0.52) / height,
      botY(0.72) / height,
      botY(0.88) / height,
      botZero / height,
      1.0,
    ],
  );
}

class _ChatEdgeMistFade extends StatelessWidget {
  const _ChatEdgeMistFade({
    required this.enabled,
    required this.topInset,
    required this.bottomInset,
    required this.child,
  });

  final bool enabled;
  final double topInset;
  final double bottomInset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled || MediaQuery.highContrastOf(context)) {
      return child;
    }
    final scheme = Theme.of(context).colorScheme;
    final pageColor = SurfaceLevel.page.colorOf(scheme);
    final mediaPadding = MediaQuery.paddingOf(context);
    final safeTop = mediaPadding.top;
    final safeBottom = mediaPadding.bottom;
    final topHeight = topInset + 34.0;
    final bottomHeight = bottomInset + 34.0;
    return Stack(
      key: const ValueKey('chat-edge-mist-fade'),
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned(
          key: const ValueKey('chat-edge-mist-top-scrim'),
          top: 0,
          left: 0,
          right: 0,
          height: topHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    pageColor,
                    pageColor.withValues(alpha: 0.94),
                    pageColor.withValues(alpha: 0.55),
                    pageColor.withValues(alpha: 0.0),
                  ],
                  stops: [
                    0.0,
                    ((safeTop + 4) / topHeight).clamp(0.05, 0.5),
                    ((safeTop + 18) / topHeight).clamp(0.2, 0.8),
                    1.0,
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          key: const ValueKey('chat-edge-mist-bottom-scrim'),
          bottom: 0,
          left: 0,
          right: 0,
          height: bottomHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    pageColor,
                    pageColor.withValues(alpha: 0.94),
                    pageColor.withValues(alpha: 0.5),
                    pageColor.withValues(alpha: 0.0),
                  ],
                  stops: [
                    0.0,
                    ((safeBottom + 4) / bottomHeight).clamp(0.05, 0.5),
                    ((safeBottom + 18) / bottomHeight).clamp(0.2, 0.8),
                    1.0,
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Blocks accidental taps on faded transcript items behind top/bottom floating
/// chrome while still forwarding vertical scroll drags cleanly.
class _ChromeScrollableTapShield extends StatelessWidget {
  const _ChromeScrollableTapShield({required this.controller});

  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () {},
        onVerticalDragUpdate: (details) {
          if (!controller.hasClients) return;
          final pos = controller.position;
          final next = (pos.pixels + details.delta.dy)
              .clamp(pos.minScrollExtent, pos.maxScrollExtent);
          if ((next - pos.pixels).abs() > 0.1) {
            controller.jumpTo(next);
          }
        },
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _ChatLiveStatusInfo {
  const _ChatLiveStatusInfo({
    required this.label,
    required this.icon,
    required this.tone,
    required this.onTap,
    this.spinning = false,
    this.onStop,
  });

  final String label;
  final IconData icon;
  final MozeTone tone;
  final VoidCallback onTap;
  final bool spinning;
  final VoidCallback? onStop;
}

/// Mac keeps the native tab strip above the transcript. Place chat actions
/// on the reading column, without a second full-width toolbar background.
/// Unified Mac reading column width shared by header, transcript and now island.
const double kMozeMacReadingMaxWidth = 720.0;

class _MacChatHeader extends StatelessWidget implements PreferredSizeWidget {
  const _MacChatHeader({
    required this.height,
    required this.name,
    required this.profile,
    required this.model,
    required this.choose,
    required this.leading,
    required this.actions,
    required this.status,
    required this.find,
  });
  final double height;
  final String name;
  final Map<String, Object?>? profile;
  final String? model;
  final VoidCallback? choose;
  final Widget? leading;
  final List<Widget> actions;
  final _ChatLiveStatusInfo? status;
  final VoidCallback find;
  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.highContrastOf(context);
    final dark = palette.brightness == Brightness.dark;
    final fill = dark
        ? SurfaceLevel.card.colorOf(palette)
        : palette.surfaceContainerLowest;
    final edge = highContrast
        ? BorderSide(color: palette.onSurface)
        : BorderSide(
            color: palette.onSurface.withValues(alpha: dark ? .12 : .065),
            width: .75,
          );
    Widget island(Widget child) => MozeLiquidSurface(
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(22),
        side: edge,
      ),
      color: fill,
      child: child,
    );
    final live = status;
    return SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kMozeMacReadingMaxWidth),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: LayoutBuilder(
              builder: (context, box) {
                final scale = MediaQuery.textScalerOf(context);
                final roomy = box.maxWidth >= 538 && scale.scale(15) < 21;
                final statusColor = live == null
                    ? null
                    : MozeStyle.color(context, live.tone);
                final controls = [
                  if (roomy && actions.isNotEmpty)
                    IconButton(
                      key: const ValueKey('mac-chat-find'),
                      tooltip: _text(
                        context,
                        'Find in conversation (⌘F)',
                        '在对话中查找 (⌘F)',
                      ),
                      onPressed: find,
                      icon: const AppIcon(Icons.search_rounded, size: 19),
                    ),
                  ...actions,
                ];
                return Row(
                  children: [
                    if (leading != null) ...[
                      leading!,
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, space) {
                          final inline =
                              space.maxWidth >= 275 && scale.scale(15) <= 20;
                          final showAvatar =
                              profile != null && space.maxWidth >= 168;
                          final label = Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              height: 1.25,
                              fontWeight: FontWeight.w600,
                              color: palette.onSurface,
                            ),
                          );
                          final modelName = model;
                          if (!inline) {
                            return _TranscriptTitle(
                              name: name,
                              profile: profile,
                              model: modelName,
                              onChooseModel: choose,
                            );
                          }
                          return Row(
                            children: [
                              if (showAvatar) ...[
                                BotIdentity(bot: profile!, size: 30),
                                const SizedBox(width: 9),
                              ],
                              Flexible(
                                child: Tooltip(message: name, child: label),
                              ),
                              if (modelName != null) ...[
                                const SizedBox(width: 10),
                                Flexible(
                                  child: island(
                                    Tooltip(
                                      message: choose == null
                                          ? modelName
                                          : _text(
                                              context,
                                              'Switch model: $modelName',
                                              '切换模型：$modelName',
                                            ),
                                      child: InkWell(
                                        key: const ValueKey(
                                          'chat-transcript-model',
                                        ),
                                        onTap: choose,
                                        customBorder: AppShape.full,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  modelName,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: palette
                                                        .onSurfaceVariant,
                                                    fontSize: 13,
                                                    height: 1.3,
                                                  ),
                                                ),
                                              ),
                                              if (choose != null) ...[
                                                const SizedBox(width: 4),
                                                AppIcon(
                                                  Icons
                                                      .keyboard_arrow_down_rounded,
                                                  size: 16,
                                                  color:
                                                      palette.onSurfaceVariant,
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ),
                    if (live != null && box.maxWidth > 290)
                      Tooltip(
                        message: live.label,
                        child: TextButton(
                          key: const ValueKey('mac-chat-activity'),
                          onPressed: live.onTap,
                          style: TextButton.styleFrom(
                            foregroundColor: statusColor,
                            minimumSize: const Size(32, 36),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AppIcon(live.icon, size: 16, color: statusColor),
                              if (roomy) ...[
                                const SizedBox(width: 5),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 110,
                                  ),
                                  child: Text(
                                    live.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    if (controls.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      island(
                        IconTheme.merge(
                          data: IconThemeData(
                            size: 18,
                            color: palette.onSurfaceVariant,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final action in controls)
                                SizedBox.square(dimension: 38, child: action),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileFloatingChatHeader extends StatelessWidget {
  const _MobileFloatingChatHeader({
    required this.name,
    required this.profile,
    required this.model,
    required this.onChooseModel,
    required this.onBack,
    required this.actionWidgets,
    required this.status,
    required this.showStopInHeader,
  });

  final String name;
  final Map<String, Object?>? profile;
  final String? model;
  final VoidCallback? onChooseModel;
  final VoidCallback onBack;
  final List<Widget> actionWidgets;
  final _ChatLiveStatusInfo? status;
  final bool showStopInHeader;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final largeText = scaler.scale(16) > 22;
    return LayoutBuilder(builder: (context, bounds) {
      final narrow = bounds.maxWidth < 360;
      final horizontalPad = narrow ? 10.0 : 12.0;
      final actionCount = actionWidgets.length;
      final rightSlotWidth = actionCount == 0
          ? 0.0
          : actionCount == 1
              ? 44.0
              : actionCount * 40.0 + 4.0;
      final leftWidth = 44.0;
      final balanceSpacer = (!narrow &&
              !largeText &&
              bounds.maxWidth >= 375 &&
              rightSlotWidth > leftWidth)
          ? math.min(rightSlotWidth - leftWidth, 44.0)
          : 0.0;

      final modelText = (largeText && bounds.maxWidth < 340 && model != null)
          ? model!.split(' · ').last
          : model;

      final identityInner = LayoutBuilder(builder: (context, innerBounds) {
        final showAvatar =
            profile != null && innerBounds.maxWidth >= 145 && !largeText;
        final canChoose = model != null && onChooseModel != null;
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: innerBounds.maxWidth < 160 ? 10 : 14,
            vertical: modelText != null ? 4 : 6,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (showAvatar) ...[
                BotIdentity(bot: profile!, size: 22),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppTextStyle.subheadline
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onSurface),
                    ),
                    if (modelText != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              modelText,
                              semanticsLabel: model,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: AppTextStyle.caption2.of(context).copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                          if (canChoose && innerBounds.maxWidth >= 60) ...[
                            const SizedBox(width: 2),
                            AppIcon(
                              Icons.expand_more,
                              size: 13,
                              color: scheme.onSurfaceVariant,
                            ),
                          ],
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      });

      final identityPill = MozeMobileControl(
        child: onChooseModel != null && model != null
            ? Semantics(
                container: true,
                button: true,
                enabled: true,
                child: Tooltip(
                  message: _text(context, 'Switch model: $model', '切换模型：$model'),
                  child: InkWell(
                    key: const ValueKey('chat-transcript-model'),
                    customBorder: AppShape.full,
                    onTap: onChooseModel,
                    child: ConstrainedBox(
                      constraints:
                          const BoxConstraints(minHeight: 44, minWidth: 44),
                      child: identityInner,
                    ),
                  ),
                ),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
                child: identityInner,
              ),
      );

      final liveStatus = status;
      Widget? statusRow;
      if (liveStatus != null) {
        final toneColor = MozeStyle.color(context, liveStatus.tone);
        statusRow = Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Semantics(
                  container: true,
                  button: true,
                  enabled: true,
                  child: ElasticPress(
                    child: MozeMobileControl(
                      child: InkWell(
                        key: const ValueKey('chat-live-status-pill'),
                        customBorder: AppShape.full,
                        onTap: liveStatus.onTap,
                      child: ConstrainedBox(
                        constraints:
                            const BoxConstraints(minHeight: 34, minWidth: 48),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (liveStatus.spinning)
                                SizedBox.square(
                                  dimension: 12,
                                  child: reduced
                                      ? AppIcon(liveStatus.icon,
                                          size: 13, color: toneColor)
                                      : CircularProgressIndicator(
                                          strokeWidth: 1.7,
                                          color: toneColor,
                                        ),
                                )
                              else
                                AppIcon(liveStatus.icon,
                                    size: 14, color: toneColor),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  liveStatus.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyle.caption1
                                      .of(context, emphasized: true)
                                      .copyWith(color: toneColor),
                                ),
                              ),
                              const SizedBox(width: 2),
                              AppIcon(
                                Icons.chevron_right,
                                size: 14,
                                color: toneColor,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              ),
              if (showStopInHeader && liveStatus.onStop != null) ...[
                const SizedBox(width: 6),
                Semantics(
                  container: true,
                  button: true,
                  enabled: true,
                  child: ElasticPress(
                    child: MozeMobileControl(
                      child: Tooltip(
                        message: _text(context, 'Stop', '停止'),
                        child: InkWell(
                          key: const ValueKey('chat-status-stop'),
                          customBorder: AppShape.full,
                          onTap: liveStatus.onStop,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                              minWidth: 44, minHeight: 34),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AppIcon(Icons.stop,
                                    size: 14, color: scheme.onSurface),
                                if (!narrow) ...[
                                  const SizedBox(width: 4),
                                  Text(
                                    _text(context, 'Stop', '停止'),
                                    style: AppTextStyle.caption1
                                        .of(context, emphasized: true)
                                        .copyWith(color: scheme.onSurface),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                ),
              ],
            ],
          ),
        );
      }

      final pageColor = SurfaceLevel.page.colorOf(scheme);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ColoredBox(
            color: pageColor,
            child: LiquidGlassScope(
              enabled: false,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(horizontalPad, 8, horizontalPad, 4),
                  child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  MozeMobileAction(
                    buttonKey: const ValueKey('chat-mobile-back'),
                    tooltip: _text(context, 'Back', '返回'),
                    onPressed: onBack,
                    icon: Icons.arrow_back,
                  ),
                  if (balanceSpacer > 0) SizedBox(width: balanceSpacer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Center(
                      child: identityPill,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (actionWidgets.isNotEmpty)
                    MozeMobileControl(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                            horizontal: actionCount == 1 ? 0 : 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final action in actionWidgets)
                              SizedBox(
                                width: actionCount == 1 ? 44 : 40,
                                height: 44,
                                child: action,
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              if (statusRow != null) statusRow,
                  ],
                  ),
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Container(
              height: 14,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    pageColor.withValues(alpha: 0.92),
                    pageColor.withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    });
  }
}

class _TranscriptAttachment extends StatelessWidget {
  const _TranscriptAttachment(
      {required this.attachment, required this.preview});
  final Map<String, Object?> attachment;
  final VoidCallback preview;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = '${attachment['name'] ?? _text(context, 'Attachment', '附件')}';
    final image = _isImageAttachment(attachment);
    return Semantics(
      button: true,
      label: _text(context, 'Preview $name', '预览 $name'),
      child: InkWell(
        onTap: preview,
        customBorder: AppShape.md,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, maxWidth: 320),
          child: image
              ? KeyedSubtree(
                  key: ValueKey(attachment['path'] ?? attachment['id']),
                  child: _ChatMessageImageThumb(attachment: attachment))
              : Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    AppIcon(Icons.description_outlined,
                        size: 20, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text(name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium)),
                    const SizedBox(width: 4),
                    AppIcon(Icons.chevron_right,
                        size: 16, color: scheme.onSurfaceVariant),
                  ])),
        ),
      ),
    );
  }
}

/// Preview only through existing, scoped native methods. A path in a model
/// response never becomes a file-system read, URL opener or shell command.
Future<Object?> _loadTranscriptPreview(Map<String, Object?> attachment,
    {required bool Function() stillCurrent}) async {
  final path = '${attachment['path'] ?? ''}'.trim();
  if (path.isEmpty || path.contains('\u0000')) return null;
  try {
    if (_isImageAttachment(attachment)) {
      return await _native
          .invokeMethod<Uint8List>('getChatDraftThumbnail', {'path': path});
    }
    if (!RegExp(
            r'\.(?:txt|md|csv|json|log|xml|yaml|yml|dart|js|ts|py|kt|swift|html|css)$',
            caseSensitive: false)
        .hasMatch(path)) {
      return null;
    }
    final snapshot =
        await _native.invokeMapMethod<String, Object?>('getSurfaceSnapshot', {
      'surface': 'files',
    });
    if (!stillCurrent() ||
        !_maps(snapshot?['files']).any((f) => f['path'] == path)) {
      return null;
    }
    return await _native
        .invokeMethod<String>('readFilePreview', {'path': path});
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

class _TranscriptPreview extends StatelessWidget {
  const _TranscriptPreview({required this.attachment, required this.data});
  final Map<String, Object?> attachment;
  final Future<Object?> data;

  @override
  Widget build(BuildContext context) {
    final name = '${attachment['name'] ?? _text(context, 'Attachment', '附件')}';
    final unavailable = Center(
        child: Padding(
      padding: const EdgeInsets.all(20),
      child: Text(_text(context, 'Preview unavailable', '此附件暂不支持预览'),
          textAlign: TextAlign.center, style: MozeStyle.metadata(context)),
    ));
    return Dialog(
      insetPadding: const EdgeInsets.all(18),
      shape: AppShape.xl,
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: 680,
            maxHeight: math.max(144, MediaQuery.sizeOf(context).height * .72)),
        child: Column(children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 4, 4),
            child: Row(children: [
              Expanded(
                  child: Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MozeStyle.title(context))),
              const CloseButton(),
            ]),
          ),
          MozeStyle.divider(context),
          Expanded(
              child: FutureBuilder<Object?>(
            future: data,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final value = snapshot.data;
              if (value is Uint8List && value.isNotEmpty) {
                return InteractiveViewer(
                  minScale: 1,
                  maxScale: 4,
                  child: Center(
                      child: Image.memory(value,
                          fit: BoxFit.contain,
                          semanticLabel: name,
                          errorBuilder: (_, error, stack) => unavailable)),
                );
              }
              if (value is String && value.isNotEmpty) {
                return SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: SelectionArea(
                        child: Text(value,
                            style: Theme.of(context).textTheme.bodyMedium)));
              }
              return unavailable;
            },
          )),
        ]),
      ),
    );
  }
}

/// Keep the same sliver extent as the pointer crosses a message. Tab focus,
/// accessible navigation and high contrast also reveal historical actions.
class _MacReplyHover extends StatefulWidget {
  const _MacReplyHover({required this.child});
  final Widget child;

  @override
  State<_MacReplyHover> createState() => _MacReplyHoverState();
}

class _MacReplyHoverState extends State<_MacReplyHover> {
  bool _inside = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => setState(() => _inside = true),
        onExit: (_) => setState(() => _inside = false),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (value) => setState(() => _focused = value),
          child: _MacActionScope(
            visible: _inside || _focused,
            child: widget.child,
          ),
        ),
      );
}

class _MacActionScope extends InheritedWidget {
  const _MacActionScope({required this.visible, required super.child});
  final bool visible;

  @override
  bool updateShouldNotify(_MacActionScope oldWidget) =>
      visible != oldWidget.visible;
}

class _MacActionVisibility extends StatelessWidget {
  const _MacActionVisibility({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled || MediaQuery.highContrastOf(context) ||
        MediaQuery.accessibleNavigationOf(context)) return child;
    final scope = context.dependOnInheritedWidgetOfExactType<_MacActionScope>();
    final visible = scope?.visible ?? true;
    return AnimatedOpacity(
      key: const ValueKey('mac-history-actions'),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero : const Duration(milliseconds: 125),
      opacity: visible ? 1 : 0,
      alwaysIncludeSemantics: true,
      child: IgnorePointer(ignoring: !visible, child: child),
    );
  }
}
