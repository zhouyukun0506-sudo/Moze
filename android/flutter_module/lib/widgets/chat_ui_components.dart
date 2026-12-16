import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'moze_primitives.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';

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

/// Floating scroll-to-bottom pill shown when the user scrolls up in chat.
class ChatScrollToBottomButton extends StatelessWidget {
  const ChatScrollToBottomButton({
    required this.visible,
    required this.onPressed,
    this.streaming = false,
    super.key,
  });

  final bool visible;
  final bool streaming;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final target = Theme.of(context).platform == TargetPlatform.macOS
        ? 36.0
        : MozeStyle.touchTarget;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        duration: reduced ? Duration.zero : MozeMotion.enter,
        opacity: visible ? 1 : 0,
        child: AnimatedScale(
          duration: reduced ? Duration.zero : MozeMotion.enter,
          curve: Curves.easeOutCubic,
          scale: visible ? 1 : 0.85,
          child: ElasticPress(
            child: Material(
              elevation: 1,
              color: SurfaceLevel.floatingOf(scheme).colorOf(scheme),
              shape: AppShape.full,
              child: InkWell(
                customBorder: AppShape.full,
                onTap: onPressed,
                child: ConstrainedBox(
                    constraints:
                        BoxConstraints(minWidth: target, minHeight: target),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: streaming ? 14 : 8,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppIcon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 20,
                            color: scheme.onSurface,
                          ),
                          if (streaming) ...[
                            const SizedBox(width: 4),
                            Flexible(
                                child: Text(
                              mozeT(context, 'New output', '回到底部'),
                              style: AppTextStyle.footnote
                                  .of(context, emphasized: true),
                            )),
                          ],
                        ],
                      ),
                    )),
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
                        child: Text(label,
                            style: MozeStyle.metadata(context)
                                .copyWith(color: color))),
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
      child: MozeActionRow(children: [
        action(
            _copied
                ? mozeT(context, 'Copied', '已复制')
                : mozeT(context, 'Copy', '复制'),
            _copied ? Icons.check : Icons.copy_outlined,
            _copy,
            active: _copied),
        action(mozeT(context, 'Reply', '回复'), Icons.reply_outlined,
            widget.onReply),
        if (widget.onRetry != null)
          action(mozeT(context, 'Retry', '重试'), Icons.refresh_rounded,
              widget.onRetry),
        if (widget.onHumanize != null)
          action(
            widget.humanizing
                ? mozeT(context, 'Rewriting…', '润色中…')
                : widget.isHumanized
                    ? mozeT(context, 'Re-humanize', '再说人话')
                    : mozeT(context, 'Humanize', '说人话'),
            Icons.auto_awesome_outlined,
            widget.humanizing ? null : widget.onHumanize,
            active: widget.humanizing || widget.isHumanized,
            pending: widget.humanizing,
          ),
        if (widget.isHumanized && widget.onToggleOriginal != null)
          action(
              widget.showingOriginal
                  ? mozeT(context, 'Show humanized', '看人话')
                  : mozeT(context, 'Show original', '看原文'),
              Icons.swap_horiz,
              widget.onToggleOriginal),
      ]),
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
