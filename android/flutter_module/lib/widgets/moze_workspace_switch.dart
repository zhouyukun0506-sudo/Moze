import 'moze_display_title.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../workspace_switch.dart';
import 'moze_product_motion.dart';
import '../core/moze_diagnostics_log.dart';

/// Shows the pre-switch impact summary. Resolves to true only when the person
/// explicitly confirms a valid, non-blocked destination; everything else
/// (Cancel, back, barrier dismissal) resolves to false/null and changes nothing.
Future<bool?> showMozeWorkspaceSwitchPreview(
  BuildContext context, {
  required MozeSwitchPreview preview,
  MozeResumeCardModel? resume,
  Future<bool> Function()? onClearReading,
  VoidCallback? onContinueReading,
}) async {
  final choice = await showMozeWorkspaceSwitchPreviewChoice(
    context,
    preview: preview,
    resume: resume,
    onClearReading: onClearReading,
    onContinueReading: onContinueReading,
  );
  return choice?.confirmed;
}

/// Same dialog, returning whether the person confirmed and whether unfinished
/// input should be saved before leaving. Existing callers keep using
/// [showMozeWorkspaceSwitchPreview].
Future<MozeSwitchDialogChoice?> showMozeWorkspaceSwitchPreviewChoice(
  BuildContext context, {
  required MozeSwitchPreview preview,
  MozeResumeCardModel? resume,
  Future<bool> Function()? onClearReading,
  VoidCallback? onContinueReading,
}) {
  return showDialog<MozeSwitchDialogChoice>(
    context: context,
    animationStyle: MozeMotion.style(context),
    builder: (_) => MozeWorkspaceSwitchPreviewDialog(
      preview: preview,
      resume: resume,
      onClearReading: onClearReading,
      onContinueReading: onContinueReading,
    ),
  );
}

IconData _kindIcon(MozeSwitchImpactKind kind) => switch (kind) {
      MozeSwitchImpactKind.drafts => Icons.edit_note_outlined,
      MozeSwitchImpactKind.queuedSends => Icons.schedule_send_outlined,
      MozeSwitchImpactKind.uploads => Icons.upload_file_outlined,
      MozeSwitchImpactKind.runningTasks => Icons.pending_actions_outlined,
      MozeSwitchImpactKind.remoteSessions => Icons.desktop_windows_outlined,
      MozeSwitchImpactKind.composing => Icons.keyboard_outlined,
    };

class MozeWorkspaceSwitchPreviewDialog extends StatefulWidget {
  const MozeWorkspaceSwitchPreviewDialog({
    super.key,
    required this.preview,
    this.resume,
    this.onClearReading,
    this.onContinueReading,
  });

  final MozeSwitchPreview preview;
  final MozeResumeCardModel? resume;
  final Future<bool> Function()? onClearReading;
  final VoidCallback? onContinueReading;

  @override
  State<MozeWorkspaceSwitchPreviewDialog> createState() =>
      _MozeWorkspaceSwitchPreviewDialogState();
}

class _MozeWorkspaceSwitchPreviewDialogState
    extends State<MozeWorkspaceSwitchPreviewDialog> {
  bool _saveInput = true;
  MozeResumeCardModel? _resume;

  @override
  void initState() {
    super.initState();
    _resume = widget.resume;
    _saveInput = widget.preview.input?.canSaveInput ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final zh = Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final toName = preview.to.displayName(zh);
    final fromName = preview.from.displayName(zh);
    final blocking = preview.impact.hasBlocking || preview.inputBlocked;
    final ready = preview.targetReady;
    final confirmable = preview.canConfirm;
    final input = preview.input;
    final resume = _resume;
    return AlertDialog(
      key: const ValueKey('workspace-switch-preview'),
      scrollable: true,
      title: Text(zh ? '切换到 $toName？' : 'Switch to $toName?'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                zh ? '当前：$fromName' : 'From: $fromName',
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 2),
              Text(
                zh
                    ? '去向：$toName（${preview.to.scope}）'
                    : 'To: $toName (${preview.to.scope})',
                style: text.titleSmall,
              ),
              if (!ready) ...[
                const SizedBox(height: 10),
                _NoticeBox(
                  key: const ValueKey('workspace-switch-target-state'),
                  color: scheme.errorContainer,
                  onColor: scheme.onErrorContainer,
                  icon: Icons.error_outline,
                  text: mozeSwitchTargetStateLabel(preview.to.state, zh),
                ),
              ],
              if (preview.sameTarget) ...[
                const SizedBox(height: 10),
                Text(zh ? '你已经在这个工作区。' : 'You are already in this workspace.'),
              ] else if (preview.impact.isEmpty && input?.hasAny != true) ...[
                const SizedBox(height: 10),
                Text(
                  zh
                      ? '没有未保存草稿、待发送消息、传输、运行任务或远控会话受影响。'
                      : 'No drafts, queued messages, transfers, running tasks or remote sessions are affected.',
                ),
              ] else ...[
                if (preview.impact.items.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    zh ? '切换会影响：' : 'What switching affects:',
                    style: text.labelLarge,
                  ),
                  const SizedBox(height: 4),
                  for (final item in preview.impact.items)
                    _ImpactRow(item: item, zh: zh),
                ],
                if (input != null && input.hasUnfinishedInput) ...[
                  const SizedBox(height: 8),
                  Text(
                    zh ? '未完成的输入' : 'Unfinished input',
                    style: text.labelLarge,
                  ),
                  const SizedBox(height: 4),
                  if (input.drafts > 0)
                    _InputLine(
                      key: const ValueKey('workspace-switch-input-drafts'),
                      icon: Icons.edit_note_outlined,
                      text: zh
                          ? '草稿 · ${input.drafts}'
                          : 'Drafts · ${input.drafts}',
                    ),
                  if (input.attachments > 0)
                    _InputLine(
                      key: const ValueKey('workspace-switch-input-attachments'),
                      icon: Icons.attach_file_outlined,
                      text: zh
                          ? '附件 · ${input.attachments}'
                          : 'Attachments · ${input.attachments}',
                    ),
                  if (input.composing)
                    _InputLine(
                      key: const ValueKey('workspace-switch-input-composing'),
                      icon: Icons.keyboard_outlined,
                      text: zh ? '输入法正在组合文字' : 'IME composition in progress',
                    ),
                  if (input.uploads > 0)
                    _InputLine(
                      key: const ValueKey('workspace-switch-input-uploads'),
                      icon: Icons.upload_file_outlined,
                      text: zh
                          ? '正在传输的文件 · ${input.uploads}'
                          : 'Active file transfers · ${input.uploads}',
                    ),
                  if (input.canSaveInput) ...[
                    const SizedBox(height: 6),
                    InkWell(
                      key: const ValueKey('workspace-switch-save-input'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(() => _saveInput = !_saveInput),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 32,
                              height: 32,
                              child: Checkbox(
                                value: _saveInput,
                                onChanged: (value) =>
                                    setState(() => _saveInput = value == true),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    zh
                                        ? '切换前保存这些输入'
                                        : 'Save this input before switching',
                                    style: text.titleSmall,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    zh
                                        ? '只保存在原工作区，不会自动发送、代为确认或控制设备。'
                                        : 'Saved to the original workspace only. Nothing is sent, approved or controlled automatically.',
                                    style: text.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (input.blocked) ...[
                    const SizedBox(height: 8),
                    _NoticeBox(
                      key: const ValueKey('workspace-switch-input-blocked'),
                      color: scheme.errorContainer,
                      onColor: scheme.onErrorContainer,
                      icon: Icons.pan_tool_outlined,
                      text: zh
                          ? '这部分输入暂时无法保存，请先在原工作区处理。'
                          : 'This input cannot be saved right now. Handle it in the current workspace first.',
                    ),
                  ],
                ],
              ],
              if (blocking) ...[
                const SizedBox(height: 10),
                _NoticeBox(
                  key: const ValueKey('workspace-switch-blocking'),
                  color: scheme.errorContainer,
                  onColor: scheme.onErrorContainer,
                  icon: Icons.pan_tool_outlined,
                  text: zh
                      ? '请先在原工作区处理好需要先处理的事项。确认前不会清空当前页面。'
                      : 'Handle items marked “Needs handling first” before switching. Your current page stays untouched until you confirm.',
                ),
              ],
              if (!preview.sameTarget && ready && !preview.impact.isEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  zh
                      ? '确认前不会清空当前页面，也不会自动发送或代为确认。'
                      : 'Nothing is closed, sent or approved until you confirm.',
                  style:
                      text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              if (resume != null && resume.hasValidScene) ...[
                const SizedBox(height: 12),
                MozeWorkspaceResumeCard(
                  model: resume,
                  onContinue: () {
                    Navigator.of(context).pop(MozeSwitchDialogChoice.cancel);
                    widget.onContinueReading?.call();
                  },
                  onClear: widget.onClearReading == null
                      ? null
                      : () async {
                          final cleared = await widget.onClearReading!();
                          if (cleared && mounted) {
                            setState(() => _resume = null);
                          }
                          return cleared;
                        },
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('workspace-switch-cancel'),
          onPressed: () =>
              Navigator.of(context).pop(MozeSwitchDialogChoice.cancel),
          child: Text(zh ? '取消' : 'Cancel'),
        ),
        FilledButton(
          key: const ValueKey('workspace-switch-confirm'),
          onPressed: confirmable
              ? () => Navigator.of(context).pop(MozeSwitchDialogChoice(
                    confirmed: true,
                    saveInput:
                        (preview.input?.canSaveInput ?? false) && _saveInput,
                  ))
              : null,
          child: Text(zh ? '切换' : 'Switch'),
        ),
      ],
    );
  }
}

/// "Continue last reading" card with a workspace-scoped clear action (item
/// 18). Renders nothing unless a valid scene exists; shared scenes whose grant
/// expired never reach this widget with peer names or thumbnails.
class MozeWorkspaceResumeCard extends StatefulWidget {
  const MozeWorkspaceResumeCard({
    super.key,
    required this.model,
    required this.onContinue,
    this.onClear,
    this.busy = false,
  });

  final MozeResumeCardModel? model;
  final VoidCallback onContinue;
  final Future<bool> Function()? onClear;
  final bool busy;

  @override
  State<MozeWorkspaceResumeCard> createState() =>
      _MozeWorkspaceResumeCardState();
}

class _MozeWorkspaceResumeCardState extends State<MozeWorkspaceResumeCard> {
  bool _clearing = false;

  Future<void> _clear() async {
    final clear = widget.onClear;
    if (_clearing || clear == null) return;
    setState(() => _clearing = true);
    try {
      await clear();
    } catch (e, st) {
          // The parent keeps the card visible if clearing failed.
          mozeLog.warn('moze_workspace_switch', 'caught exception in moze_workspace_switch.clear', e, st);
        } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    if (model == null || !model.hasValidScene) {
      return const SizedBox.shrink();
    }
    final zh = Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final title = mozeDisplayTitle(model.conversationTitle, chinese: zh);
    final thumbnail = model.thumbnailRef?.trim() ?? '';
    final disabled = widget.busy || _clearing;
    final clearLabel =
        zh ? '清除本工作区的阅读位置' : 'Clear reading position in this workspace';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        key: const ValueKey('workspace-resume-card'),
        color: scheme.onSurface.withValues(alpha: .04),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Row(children: [
          Expanded(
              child: InkWell(
            key: const ValueKey('workspace-resume-continue'),
            onTap: disabled ? null : widget.onContinue,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 4, 14),
                child: Row(children: [
                  SizedBox(
                    key: thumbnail.isNotEmpty
                        ? const ValueKey('workspace-resume-thumbnail')
                        : null,
                    width: 24,
                    height: 24,
                    child: AppIcon(
                        thumbnail.isEmpty
                            ? Icons.bookmark_outline
                            : Icons.chat_bubble_outline,
                        size: 20,
                        color: scheme.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(zh ? '继续上次阅读' : 'Continue last reading',
                            style: text.titleSmall),
                        if (title.isNotEmpty)
                          Text(title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodyMedium
                                  ?.copyWith(color: scheme.onSurfaceVariant)),
                      ])),
                  Icon(Icons.chevron_right_rounded,
                      size: 18, color: scheme.onSurfaceVariant),
                ])),
          )),
          if (widget.onClear != null)
            IconButton(
              key: const ValueKey('workspace-resume-clear'),
              tooltip: clearLabel,
              onPressed: disabled ? null : _clear,
              icon: const Icon(Icons.bookmark_remove_outlined, size: 20),
            ),
        ]),
      ),
    );
  }
}

class _InputLine extends StatelessWidget {
  const _InputLine({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          AppIcon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

class _ImpactRow extends StatelessWidget {
  const _ImpactRow({required this.item, required this.zh});

  final MozeSwitchImpactItem item;
  final bool zh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final kind = item.kind;
    final outcome = kind.outcome;
    final badgeColor = switch (outcome) {
      MozeSwitchOutcome.needsHandling => scheme.errorContainer,
      MozeSwitchOutcome.pauses => scheme.tertiaryContainer,
      MozeSwitchOutcome.continues => scheme.secondaryContainer,
    };
    final badgeOn = switch (outcome) {
      MozeSwitchOutcome.needsHandling => scheme.onErrorContainer,
      MozeSwitchOutcome.pauses => scheme.onTertiaryContainer,
      MozeSwitchOutcome.continues => scheme.onSecondaryContainer,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: AppIcon(_kindIcon(kind),
                size: 20, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${kind.title(zh)} · ${item.count}',
                      style: text.titleSmall,
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: badgeColor,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        child: Text(
                          mozeSwitchOutcomeLabel(outcome, zh),
                          style: text.labelSmall?.copyWith(color: badgeOn),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  kind.detail(zh),
                  style:
                      text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NoticeBox extends StatelessWidget {
  const _NoticeBox({
    super.key,
    required this.color,
    required this.onColor,
    required this.icon,
    required this.text,
  });

  final Color color;
  final Color onColor;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: AppIcon(icon, size: 18, color: onColor),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: onColor),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
