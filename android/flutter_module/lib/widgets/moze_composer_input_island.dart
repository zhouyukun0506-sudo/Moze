import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../features/v070/island_shell_700.dart';
import '../features/v070/v070_ui_common.dart';

/// One expandable summary inside the input card for everything that changes
/// what the next send means: destination/scope, quote, attachments, context
/// folder and goal/follow-up mode. The editor itself stays mounted.
class MozeComposerInputIsland extends StatelessWidget {
  const MozeComposerInputIsland({
    super.key,
    required this.destination,
    required this.workspaceLabel,
    required this.modelLabel,
    required this.expanded,
    required this.onToggleExpanded,
    this.embedded = false,
    this.replyPreview,
    this.onCancelReply,
    this.attachmentCount = 0,
    this.attachmentStrip,
    this.folderName,
    this.folderCount = 0,
    this.folderScope,
    this.onInspectFolder,
    this.onClearFolder,
    this.goalMode = false,
    this.onClearGoalMode,
    this.followUpMode,
    this.onClearFollowUpMode,
    this.inlineVoice,
  });

  final String destination;
  final String workspaceLabel;
  final String modelLabel;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final bool embedded;
  final String? replyPreview;
  final VoidCallback? onCancelReply;
  final int attachmentCount;
  final Widget? attachmentStrip;
  final String? folderName;
  final int folderCount;
  final String? folderScope;
  final VoidCallback? onInspectFolder;
  final VoidCallback? onClearFolder;
  final bool goalMode;
  final VoidCallback? onClearGoalMode;
  final String? followUpMode;
  final VoidCallback? onClearFollowUpMode;

  /// Continuous voice surface rendered inside this same input island instead
  /// of as a second floating panel.
  final Widget? inlineVoice;

  bool get hasContent =>
      (replyPreview?.trim().isNotEmpty ?? false) ||
      attachmentCount > 0 ||
      (folderName?.trim().isNotEmpty ?? false) ||
      goalMode ||
      (followUpMode?.trim().isNotEmpty ?? false);

  List<String> _summaryParts(BuildContext context) {
    final parts = <String>[];
    if (replyPreview?.trim().isNotEmpty ?? false) {
      parts.add(mozeV070Label(context, 'Quote 1', '引用 1'));
    }
    if (attachmentCount > 0) {
      parts.add(mozeV070Label(
          context, '$attachmentCount attachment(s)', '$attachmentCount 个附件'));
    }
    if (folderName?.trim().isNotEmpty ?? false) {
      parts.add(mozeV070Label(
        context,
        'Folder · ${folderName!.trim()}',
        '资料夹 · ${folderName!.trim()}',
      ));
    } else if (folderCount > 0) {
      parts.add(mozeV070Label(
          context, 'Folder · $folderCount item(s)', '资料夹 · $folderCount 项'));
    }
    if (goalMode) parts.add(mozeV070Label(context, 'Goal mode', '目标模式'));
    if (followUpMode != null && followUpMode!.trim().isNotEmpty) {
      parts.add(followUpMode == 'queue'
          ? mozeV070Label(context, 'Queue after this run', '本轮后排队')
          : mozeV070Label(context, 'Steer this run', '引导当前运行'));
    }
    if (inlineVoice != null) {
      parts.insert(
        0,
        parts.isEmpty
            ? mozeV070Label(context, 'Voice input', '语音输入')
            : mozeV070Label(context, 'Voice', '语音'),
      );
    }
    return parts;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parts = _summaryParts(context);
    final voiceExpanded = inlineVoice != null;
    final isExpanded = expanded || voiceExpanded;
    final summary = parts.join(' · ');
    final scopeNote = mozeV070Label(
      context,
      'Only this draft and its selected attachments will be sent here.',
      '只向此处发送当前草稿和已选附件。',
    );
    final reduced = MediaQuery.disableAnimationsOf(context);
    final dark = scheme.brightness == Brightness.dark;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: isExpanded,
          label:
              '$summary · ${mozeV070Label(context, 'to', '发往')} $destination',
          child: Material(
            color: embedded && isExpanded
                ? scheme.surfaceContainerHighest
                    .withValues(alpha: dark ? 0.22 : 0.28)
                : Colors.transparent,
            child: InkWell(
              key: const ValueKey('v070-composer-summary-toggle'),
              borderRadius:
                  embedded ? BorderRadius.zero : BorderRadius.circular(16),
              onTap: onToggleExpanded,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 46),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                      embedded ? 14 : 14, 6, embedded ? 10 : 10, 6),
                  child: Row(
                    children: [
                      Icon(
                        replyPreview?.trim().isNotEmpty == true
                            ? Icons.reply_rounded
                            : Icons.tune_rounded,
                        size: 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              summary,
                              key: const ValueKey(
                                  'v070-composer-summary-label'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                            ),
                            if (!isExpanded)
                              Text(
                                '${mozeV070Label(context, 'To', '发往')} · '
                                '$workspaceLabel · $destination'
                                '${modelLabel.trim().isEmpty ? '' : ' · $modelLabel'}',
                                key: const ValueKey(
                                    'v070-composer-destination'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                        color: scheme.onSurfaceVariant),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: isExpanded ? .5 : 0,
                        duration: reduced
                            ? Duration.zero
                            : const Duration(milliseconds: 180),
                        child: Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (isExpanded) ...[
          Divider(
            height: 1,
            color: scheme.onSurface.withValues(alpha: dark ? 0.10 : 0.07),
          ),
          if (voiceExpanded)
            Padding(
              key: const ValueKey('v070-composer-inline-voice'),
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: inlineVoice!,
            ),
          if (voiceExpanded)
            Divider(
              height: 1,
              indent: 12,
              endIndent: 12,
              color: scheme.onSurface.withValues(alpha: dark ? 0.08 : 0.06),
            ),
          Padding(
            key: const ValueKey('v070-composer-summary-body'),
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${mozeV070Label(context, 'Destination', '去向')}: '
                  '$workspaceLabel · $destination'
                  '${modelLabel.trim().isEmpty ? '' : ' · $modelLabel'}',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  scopeNote,
                  key: const ValueKey('v070-composer-scope-note'),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                if (replyPreview?.trim().isNotEmpty == true) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    key: const ValueKey('v070-composer-quote'),
                    borderRadius: BorderRadius.circular(10),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest
                            .withValues(alpha: 0.45),
                      ),
                      child: IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(width: 3, color: scheme.primary),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 8),
                                child: Text(
                                  replyPreview!,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            ),
                            IconButton(
                              key: const ValueKey(
                                  'v070-composer-cancel-reply'),
                              tooltip: mozeV070Label(
                                  context, 'Cancel reply', '取消回复'),
                              constraints: const BoxConstraints(
                                  minWidth: 48, minHeight: 48),
                              onPressed: onCancelReply,
                              icon: const Icon(Icons.close_rounded, size: 18),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                if (attachmentStrip != null) ...[
                  const SizedBox(height: 8),
                  attachmentStrip!,
                ],
                if (folderName?.trim().isNotEmpty == true ||
                    folderCount > 0) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const Icon(Icons.folder_open_rounded, size: 17),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          [
                            folderName?.trim().isNotEmpty == true
                                ? folderName!.trim()
                                : mozeV070Label(
                                    context, 'Context folder', '资料夹'),
                            if (folderCount > 0)
                              '$folderCount ${mozeV070Label(context, 'items', '项')}',
                            if (folderScope?.trim().isNotEmpty == true)
                              folderScope!.trim(),
                          ].join(' · '),
                          key: const ValueKey(
                              'v070-composer-folder-summary'),
                          softWrap: true,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                  if (onInspectFolder != null || onClearFolder != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          if (onInspectFolder != null)
                            TextButton(
                              onPressed: onInspectFolder,
                              child:
                                  Text(mozeV070Label(context, 'Inspect', '检查')),
                            ),
                          if (onClearFolder != null)
                            TextButton.icon(
                              onPressed: onClearFolder,
                              icon: const Icon(Icons.close_rounded, size: 17),
                              label: Text(mozeV070Label(
                                  context, 'Remove folder', '移除资料夹')),
                            ),
                        ],
                      ),
                    ),
                ],
                if (goalMode || followUpMode != null) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (goalMode)
                        InputChip(
                          label:
                              Text(mozeV070Label(context, 'Goal mode', '目标模式')),
                          onDeleted: onClearGoalMode,
                        ),
                      if (followUpMode != null)
                        InputChip(
                          label: Text(followUpMode == 'queue'
                              ? mozeV070Label(
                                  context, 'Queue after this run', '本轮后排队')
                              : mozeV070Label(
                                  context, 'Steer this run', '引导当前运行')),
                          onDeleted: onClearFollowUpMode,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
        if (embedded)
          Divider(
            height: 1,
            color: scheme.onSurface.withValues(alpha: dark ? 0.10 : 0.07),
          ),
      ],
    );
    return CallbackShortcuts(
      bindings: {
        if (isExpanded && !voiceExpanded)
          const SingleActivator(LogicalKeyboardKey.escape): onToggleExpanded,
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        child: embedded
            ? KeyedSubtree(
                key: const ValueKey('v070-composer-input-island'),
                child: content,
              )
            : MozeV070IslandSurface(
                key: const ValueKey('v070-composer-input-island'),
                tone: MozeV070IslandTone.subtle,
                padding: EdgeInsets.zero,
                child: content,
              ),
      ),
    );
  }
}
