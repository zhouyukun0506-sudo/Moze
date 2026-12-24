import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'moze_liquid_surface.dart';
import 'moze_primitives.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';

export 'answer_recovery.dart';

/// Flagship empty state for a fresh conversation with quick-start prompts.
class ChatEmptyWelcome extends StatelessWidget {
  const ChatEmptyWelcome({
    required this.title,
    required this.onSelectPrompt,
    this.avatar,
    this.subtitle,
    this.prompts = const [],
    super.key,
  });

  final String title;
  final Widget? avatar;
  final String? subtitle;
  final List<({String label, String prompt})> prompts;
  final ValueChanged<String> onSelectPrompt;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final effectivePrompts = prompts.isNotEmpty
        ? prompts
        : [
            (
              label: mozeT(context, 'Summarize priorities', '梳理今日重点'),
              prompt: mozeT(
                context,
                'Help me organize my top priorities and next steps cleanly.',
                '帮我梳理一下今天最重要的待办和下一步行动。',
              ),
            ),
            (
              label: mozeT(context, 'Draft or code', '写方案或代码'),
              prompt: mozeT(
                context,
                'Help me design and implement a solution step by step.',
                '帮我拆解问题，设计一套清晰的方案或代码实现。',
              ),
            ),
            (
              label: mozeT(context, 'Analyze & compare', '分析对比'),
              prompt: mozeT(
                context,
                'Compare the trade-offs clearly and recommend the best path.',
                '帮我分析几个选项的利弊，并给出直接建议。',
              ),
            ),
          ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              avatar ?? const MozeMark(size: 56),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: AppTextStyle.title2.of(context, emphasized: true),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle ??
                    mozeT(
                      context,
                      'Start a conversation with $title.',
                      '开始与 $title 对话。',
                    ),
                textAlign: TextAlign.center,
                style: AppTextStyle.subheadline.of(context).copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: 20),
              MozeActionRow(
                alignment: WrapAlignment.center,
                children: [
                  for (final item in effectivePrompts)
                    ElasticPress(
                      child: ActionChip(
                        avatar: AppIcon(
                          Icons.auto_awesome_outlined,
                          size: 16,
                          color: scheme.primary,
                        ),
                        label: Text(item.label),
                        backgroundColor: SurfaceLevel.card.colorOf(scheme),
                        side: BorderSide.none,
                        shape: AppShape.full,
                        onPressed: () => onSelectPrompt(item.prompt),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Paints a diffused ambient shadow using [MaskFilter.blur] directly so
/// floating pills stay soft and free of hard bottom-edge rims in every pass.
class MozeSoftShadow extends StatelessWidget {
  const MozeSoftShadow({
    required this.borderRadius,
    required this.enabled,
    required this.child,
    this.elevated = false,
    super.key,
  });

  final BorderRadiusGeometry borderRadius;
  final bool enabled;
  final bool elevated;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return CustomPaint(
      painter: _MozeSoftShadowPainter(
        borderRadius: borderRadius.resolve(Directionality.of(context)),
        ambientColor: scheme.shadow.withValues(
          alpha: dark ? (elevated ? 0.30 : 0.24) : (elevated ? 0.082 : 0.058),
        ),
        contactColor: scheme.shadow.withValues(
          alpha: dark ? (elevated ? 0.14 : 0.10) : (elevated ? 0.036 : 0.024),
        ),
        ambientSigma: elevated ? 10.5 : 9.0,
        ambientOffset: Offset(0, elevated ? 2.5 : 2.0),
        contactSigma: 2.5,
        contactOffset: const Offset(0, 0.75),
      ),
      child: child,
    );
  }
}

class _MozeSoftShadowPainter extends CustomPainter {
  const _MozeSoftShadowPainter({
    required this.borderRadius,
    required this.ambientColor,
    required this.contactColor,
    required this.ambientSigma,
    required this.ambientOffset,
    required this.contactSigma,
    required this.contactOffset,
  });

  final BorderRadius borderRadius;
  final Color ambientColor;
  final Color contactColor;
  final double ambientSigma;
  final Offset ambientOffset;
  final double contactSigma;
  final Offset contactOffset;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final shape = borderRadius.toRSuperellipse(rect);
    // A translucent editor would otherwise sample its own dark shadow.
    canvas.save();
    canvas.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.inflate(ambientSigma * 4 + ambientOffset.distance))
        ..addRSuperellipse(shape),
    );
    canvas.drawRSuperellipse(
      shape.shift(ambientOffset),
      Paint()
        ..color = ambientColor
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, ambientSigma),
    );
    canvas.drawRSuperellipse(
      shape.shift(contactOffset),
      Paint()
        ..color = contactColor
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, contactSigma),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MozeSoftShadowPainter old) =>
      borderRadius != old.borderRadius ||
      ambientColor != old.ambientColor ||
      contactColor != old.contactColor ||
      ambientSigma != old.ambientSigma ||
      ambientOffset != old.ambientOffset ||
      contactSigma != old.contactSigma ||
      contactOffset != old.contactOffset;
}

/// Floating scroll-to-bottom pill shown when the user scrolls up in chat.
class ChatScrollToBottomButton extends StatelessWidget {
  const ChatScrollToBottomButton({
    required this.visible,
    required this.onPressed,
    this.streaming = false,
    this.compact = false,
    this.newReplyCount = 0,
    this.compactBadge = false,
    super.key,
  });

  final bool visible;
  final bool streaming;
  final bool compact;
  final int newReplyCount;
  final bool compactBadge;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final target = Theme.of(context).platform == TargetPlatform.macOS
        ? 36.0
        : MozeStyle.touchTarget;
    final surface = dark
        ? SurfaceLevel.floatingOf(scheme).colorOf(scheme)
        : scheme.surfaceContainerLowest;
    final hasNewReplies = newReplyCount > 0;
    final showStreamingLabel = (streaming && !compact) || (hasNewReplies && !compactBadge);
    final showBadge = compactBadge && hasNewReplies;
    final label = hasNewReplies
        ? mozeT(context, '$newReplyCount new replies', '$newReplyCount 条新回复')
        : mozeT(
            context,
            streaming ? 'New output' : 'Back to bottom',
            '回到底部',
          );
    return ExcludeSemantics(
      excluding: !visible,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          duration: reduced ? Duration.zero : MozeMotion.enter,
          opacity: visible ? 1 : 0,
          child: AnimatedScale(
            duration: reduced ? Duration.zero : MozeMotion.enter,
            curve: Curves.easeOutCubic,
            scale: visible ? 1 : 0.85,
            child: Semantics(
              container: true,
              button: true,
              enabled: visible,
              label: label,
              child: Tooltip(
                message: label,
                excludeFromSemantics: true,
                child: ElasticPress(
                  child: MozeSoftShadow(
                    borderRadius: AppRadius.full,
                    enabled: !highContrast,
                    child: MozeLiquidSurface(
                      shape: AppShape.full.copyWith(
                        side: highContrast
                            ? BorderSide(color: scheme.onSurface, width: 1.5)
                            : compact && streaming
                                ? BorderSide(
                                    color: scheme.primary
                                        .withValues(alpha: dark ? 0.45 : 0.35),
                                    width: 1.0,
                                  )
                                : dark
                                    ? BorderSide(
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.12),
                                        width: 0.75,
                                      )
                                    : BorderSide(
                                        color: scheme.onSurface
                                            .withValues(alpha: 0.06),
                                        width: 0.6,
                                      ),
                      ),
                      color: surface,
                      style: mozeGlassStyle(scheme),
                      child: InkWell(
                        customBorder: AppShape.full,
                        onTap: onPressed,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            ConstrainedBox(
                          constraints: BoxConstraints(
                              minWidth: target, minHeight: target),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: showStreamingLabel ? 14 : 8,
                              vertical: 8,
                            ),
                            child: ExcludeSemantics(
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AppIcon(
                                    Icons.arrow_downward,
                                    size: 20,
                                    color: compact && streaming
                                        ? scheme.primary
                                        : scheme.onSurface,
                                  ),
                                  if (showStreamingLabel) ...[
                                    const SizedBox(width: 4),
                                    Flexible(
                                      child: Text(
                                        label,
                                        key: const ValueKey('scroll-pill-label'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTextStyle.footnote
                                            .of(context, emphasized: true),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                            ),
                            if (showBadge)
                              Positioned(
                                top: -2,
                                right: -1,
                                child: IgnorePointer(
                                  child: Container(
                                    key: const ValueKey('scroll-pill-count-badge'),
                                    constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: scheme.primary,
                                      borderRadius: AppRadius.full,
                                    ),
                                    child: Text(
                                      newReplyCount > 99 ? '99+' : '$newReplyCount',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: scheme.onPrimary,
                                        fontSize: 10,
                                        height: 1.2,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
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
        ),
      ),
    );
  }
}

/// Centered calm pill shown when scrolling back through history without
/// active input state; tapping expands and focuses the persistent composer.
class ChatCollapsedComposerPill extends StatelessWidget {
  const ChatCollapsedComposerPill({
    required this.onTap,
    this.label,
    super.key,
  });

  final VoidCallback onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final text = label ?? mozeT(context, 'Message', '输入消息');
    final surface = dark
        ? SurfaceLevel.floatingOf(scheme).colorOf(scheme)
        : scheme.surfaceContainerLowest;
    return Semantics(
      container: true,
      button: true,
      enabled: true,
      label: text,
      child: ElasticPress(
        child: MozeSoftShadow(
          borderRadius: AppRadius.full,
          enabled: !highContrast,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: surface,
              shape: AppShape.full.copyWith(
                side: highContrast
                    ? BorderSide(color: scheme.onSurface, width: 1.5)
                    : dark
                        ? BorderSide(
                            color: scheme.onSurface.withValues(alpha: 0.12),
                            width: 0.75,
                          )
                        : BorderSide(
                            color: scheme.onSurface.withValues(alpha: 0.06),
                            width: 0.6,
                          ),
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              shape: AppShape.full,
              child: InkWell(
                customBorder: AppShape.full,
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 108,
                    minHeight: MozeStyle.touchTarget,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ExcludeSemantics(
                          child: AppIcon(
                            Icons.edit_outlined,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: ExcludeSemantics(
                            child: Text(
                              text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.subheadline.of(context).copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                            ),
                          ),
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
    );
  }
}

/// Subtle inline Copy, Reply & Humanizer bar placed beneath settled assistant messages.
class ChatMessageActionRow extends StatefulWidget {
  const ChatMessageActionRow({
    required this.text,
    required this.onReply,
    this.onHumanize,
    this.onRetry,
    this.humanizing = false,
    this.isHumanized = false,
    this.showingOriginal = false,
    this.onToggleOriginal,
    this.onRevert,
    this.reverting = false,
    this.onMore,
    this.calmCompact = false,
    this.desktopIcons = false,
    super.key,
  });

  final String text;
  final VoidCallback onReply;
  final VoidCallback? onHumanize;
  final VoidCallback? onRetry;
  final bool humanizing;
  final bool isHumanized;
  final bool showingOriginal;
  final VoidCallback? onToggleOriginal;
  final VoidCallback? onRevert;
  final bool reverting;
  final void Function(Offset position)? onMore;
  final bool calmCompact;
  final bool desktopIcons;

  @override
  State<ChatMessageActionRow> createState() => _ChatMessageActionRowState();
}

class _ChatMessageActionRowState extends State<ChatMessageActionRow> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.text)));
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final desktop = Theme.of(context).platform == TargetPlatform.macOS;
    final target = desktop ? 32.0 : MozeStyle.touchTarget;
    Widget action(String label, IconData icon, VoidCallback? invoke,
        {bool active = false, bool pending = false}) {
      final color = active ? scheme.primary : scheme.onSurfaceVariant;
      if (widget.desktopIcons && desktop) {
        return IconButton(
          tooltip: label,
          onPressed: invoke,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 32, height: 30),
          visualDensity: VisualDensity.standard,
          icon: pending
              ? SizedBox.square(dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: color))
              : AppIcon(icon, size: 16, color: color),
        );
      }
      return Semantics(
        button: true,
        enabled: invoke != null,
        child: ElasticPress(
          enabled: invoke != null,
          scale: .985,
          child: InkWell(
            customBorder: AppShape.md,
            onTap: invoke,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: target, minHeight: target),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (pending)
                      SizedBox.square(
                        dimension: 12,
                        child: CircularProgressIndicator(
                            strokeWidth: 1.6, color: color),
                      )
                    else
                      ExcludeSemantics(
                          child: AppIcon(icon, size: 14, color: color)),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: MozeStyle.metadata(context).copyWith(color: color),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: LayoutBuilder(builder: (context, constraints) {
        // Keep one calm action line at every real width when More is present.
        // Measure the actual localized labels with effective text style and
        // scaling: Copy/More stay direct, Reply and secondary actions appear
        // only when they fit on that line, and everything else stays
        // reachable in More. Without an external More menu, wrap instead of
        // hiding direct actions.
        // The pill adds 4dp of horizontal padding on each side. Measure
        // against the inner width so a fitted row never wraps or truncates.
        final width = math.max(0.0, constraints.maxWidth - 8);
        final labelStyle = MozeStyle.metadata(context);
        var effectiveStyle = DefaultTextStyle.of(context).style.merge(labelStyle);
        if (MediaQuery.boldTextOf(context)) {
          effectiveStyle = effectiveStyle
              .merge(const TextStyle(fontWeight: FontWeight.bold));
        }
        final textScaler = MediaQuery.textScalerOf(context);
        final textDirection = Directionality.of(context);
        final locale = Localizations.maybeLocaleOf(context);
        final iconExtent = IconTheme.of(context).applyTextScaling == true
            ? textScaler.scale(14.0)
            : 14.0;
        double actionWidth(String label, {bool pending = false}) {
          if (widget.desktopIcons && desktop) return 32;
          final painter = TextPainter(
            text: TextSpan(text: label, style: effectiveStyle),
            textDirection: textDirection,
            textScaler: textScaler,
            locale: locale,
            maxLines: 1,
          )..layout();
          final leadingWidth = pending ? 12.0 : iconExtent;
          return math.max(
              target, leadingWidth + 4 + painter.width.ceilToDouble() + 16);
        }

        final copyLabel = _copied
            ? mozeT(context, 'Copied', '已复制')
            : mozeT(context, 'Copy', '复制');
        final replyLabel = mozeT(context, 'Reply', '回复');
        final moreLabel = mozeT(context, 'More', '更多');
        final retryLabel = mozeT(context, 'Retry', '重试');
        final humanizeLabel = widget.humanizing
            ? mozeT(context, 'Rewriting…', '润色中…')
            : widget.isHumanized
                ? mozeT(context, 'Re-humanize', '再说人话')
                : mozeT(context, 'Humanize', '说人话');
        final toggleLabel = widget.showingOriginal
            ? mozeT(context, 'Show humanized', '看人话')
            : mozeT(context, 'Show original', '看原文');
        final revertLabel = widget.reverting
            ? mozeT(context, 'Restoring…', '恢复中…')
            : mozeT(context, 'Undo rewrite', '撤销改写');
        final hasMore = widget.onMore != null;
        var used = actionWidth(copyLabel);
        if (hasMore) used += 2 + actionWidth(moreLabel);
        bool fits(String label, {bool pending = false}) {
          if (!hasMore) return true;
          final next = used + 2 + actionWidth(label, pending: pending);
          if (next <= width) {
            used = next;
            return true;
          }
          return false;
        }

        final showReply = fits(replyLabel);
        final showRetry = showReply &&
            !widget.calmCompact &&
            widget.onRetry != null &&
            fits(retryLabel);
        final showHumanize = showReply &&
            !widget.calmCompact &&
            widget.onHumanize != null &&
            fits(humanizeLabel, pending: widget.humanizing);
        final showToggle = showReply &&
            widget.isHumanized &&
            widget.onToggleOriginal != null &&
            fits(toggleLabel);
        final showRevert = showReply &&
            widget.isHumanized &&
            widget.onRevert != null &&
            fits(revertLabel, pending: widget.reverting);
        final buttons = <Widget>[
          action(copyLabel, _copied ? Icons.check : Icons.copy_outlined, _copy,
              active: _copied),
          if (showReply)
            action(replyLabel, Icons.reply_outlined, widget.onReply),
          if (showRetry)
            action(retryLabel, Icons.refresh_rounded, widget.onRetry),
          if (showHumanize)
            action(
              humanizeLabel,
              Icons.auto_awesome_outlined,
              widget.humanizing ? null : widget.onHumanize,
              active: widget.humanizing || widget.isHumanized,
              pending: widget.humanizing,
            ),
          if (showToggle)
            action(toggleLabel, Icons.swap_horiz, widget.onToggleOriginal),
          if (showRevert)
            action(revertLabel, Icons.undo,
                widget.reverting ? null : widget.onRevert,
                pending: widget.reverting),
          if (hasMore)
            Builder(
              builder: (moreCtx) => action(
                moreLabel,
                Icons.more_horiz,
                () {
                  final box = moreCtx.findRenderObject();
                  if (box is RenderBox && box.attached) {
                    widget.onMore!(
                        box.localToGlobal(box.size.center(Offset.zero)));
                  }
                },
              ),
            ),
        ];
        if (widget.desktopIcons && desktop) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Wrap(spacing: 2, children: buttons),
          );
        }
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: MozeLiquidSurface(
            shape: AppShape.md,
            style: mozeGlassStyle(scheme),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Wrap(
                spacing: 2,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: buttons,
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// Interactive model/thinking pill and active mode chips rendered in the composer.
class ChatComposerContextStrip extends StatelessWidget {
  const ChatComposerContextStrip({
    required this.showModelPill,
    required this.modelLabel,
    required this.onChooseModel,
    required this.goalMode,
    required this.onClearGoalMode,
    required this.followUpMode,
    required this.onClearFollowUpMode,
    this.replyPreview,
    this.onCancelReply,
    super.key,
  });

  final bool showModelPill;
  final String? modelLabel;
  final VoidCallback onChooseModel;
  final bool goalMode;
  final VoidCallback onClearGoalMode;
  final String? followUpMode;
  final VoidCallback onClearFollowUpMode;
  final String? replyPreview;
  final VoidCallback? onCancelReply;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final inset = context.raisedSurfaceLevel.colorOf(scheme);
    final density = Theme.of(context).platform == TargetPlatform.macOS
        ? VisualDensity.compact
        : VisualDensity.standard;
    final hasModel = showModelPill && (modelLabel?.isNotEmpty ?? false);
    final hasReply = replyPreview != null && replyPreview!.trim().isNotEmpty;
    if (!hasModel && !hasReply && !goalMode && followUpMode == null) {
      return const SizedBox.shrink();
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasReply)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              color: inset,
              shape: AppShape.md,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 11),
                child: Row(
                  children: [
                    AppIcon(
                      Icons.reply_outlined,
                      size: 16,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        replyPreview!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    ElasticPress(
                      child: IconButton(
                        tooltip: mozeT(context, 'Cancel reply', '取消回复'),
                        onPressed: onCancelReply,
                        icon: const AppIcon(Icons.close, size: 17),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (hasModel || goalMode || followUpMode != null)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (hasModel)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ActionChip(
                      visualDensity: density,
                      avatar: AppIcon(
                        Icons.auto_awesome,
                        size: 15,
                        color: scheme.primary,
                      ),
                      label: Text(
                        modelLabel!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      backgroundColor: inset,
                      onPressed: onChooseModel,
                    ),
                  ),
                if (goalMode)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: InputChip(
                      backgroundColor: inset,
                      visualDensity: density,
                      avatar: const AppIcon(Icons.flag, size: 15),
                      label: Text(mozeT(context, 'Goal mode', '目标模式')),
                      onDeleted: onClearGoalMode,
                    ),
                  ),
                if (followUpMode != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: InputChip(
                      backgroundColor: inset,
                      visualDensity: density,
                      label: Text(
                        followUpMode == 'steer'
                            ? mozeT(context, 'Steer current run', '引导当前运行')
                            : mozeT(context, 'Queue after run', '本轮后排队'),
                      ),
                      onDeleted: onClearFollowUpMode,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
