import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../v070/assistant_store_700.dart';
import '../v070/privacy_exclusions_080.dart';
import '../v070/project_context_080.dart';

import '../../core/moze_bridge.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/moze_product_components.dart';
import '../../widgets/moze_product_motion.dart';
import 'context_folder.dart';
import 'source_ref.dart';

Color _folderHairline(BuildContext context) =>
    DividerTheme.of(context).color ??
    Theme.of(context).colorScheme.onSurface.withValues(alpha: .14);

/// UI 4: In-place "Add to folder" button with checkmark + undo feedback.
class MozeAddToFolderButton extends StatefulWidget {
  const MozeAddToFolderButton({
    super.key,
    required this.onAdd,
    required this.onUndo,
    this.compact = false,
  });

  final Future<MozeContextAddResult?> Function() onAdd;
  final ValueChanged<MozeContextAddResult> onUndo;
  final bool compact;

  @override
  State<MozeAddToFolderButton> createState() => _MozeAddToFolderButtonState();
}

class _MozeAddToFolderButtonState extends State<MozeAddToFolderButton> {
  MozeContextAddResult? _added;
  bool _busy = false;

  Future<void> _handleTap() async {
    if (_busy) return;
    if (_added != null) {
      final prev = _added!;
      setState(() => _added = null);
      widget.onUndo(prev);
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await widget.onAdd();
      if (!mounted) return;
      setState(() {
        _added = res;
        _busy = false;
      });
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final added = _added != null;
    final label = added
        ? (_added!.duplicate
            ? mozeT(context, 'Already in folder · Undo', '已在资料夹 · 撤销')
            : mozeT(context, 'Saved · Undo', '已收进 · 撤销'))
        : mozeT(context, 'Save to folder', '收进资料夹');
    final minH = MozeStyle.controlTarget(defaultTargetPlatform);
    return AnimatedSwitcher(
      duration: MozeMotion.press,
      child: OutlinedButton.icon(
        key: ValueKey(added),
        style: OutlinedButton.styleFrom(
          minimumSize: Size(minH, widget.compact ? minH * 0.82 : minH),
        ),
        onPressed: _busy ? null : _handleTap,
        icon: Icon(
          added ? Icons.check_circle_outline_rounded : Icons.folder_copy_outlined,
          size: 16,
          color: added ? MozeStyle.color(context, MozeTone.active) : null,
        ),
        label: Text(label),
      ),
    );
  }
}

/// UI 5: Slim composer-top summary bar showing what selected folder context will be sent.
class MozeComposerContextSummaryBar extends StatelessWidget {
  const MozeComposerContextSummaryBar({
    super.key,
    required this.assistantName,
    required this.preview,
    required this.onInspect,
    required this.onClearFolder,
  });

  final String assistantName;
  final MozeContextSendPreview preview;
  final VoidCallback onInspect;
  final VoidCallback onClearFolder;

  @override
  Widget build(BuildContext context) {
    if (preview.selectedItems.isEmpty && preview.blockedItems.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final excerpts = preview.textCount;
    final files = preview.fileCount;
    final modelText = (preview.recipientModelOrUnknown ?? '').trim();
    final modelLabel = modelText.isEmpty
        ? mozeT(context, 'Model unknown', '模型未知')
        : modelText;
    final summary = mozeT(
      context,
      'To $assistantName ($modelLabel) · $excerpts excerpts · $files files',
      '发给 $assistantName（$modelLabel）· $excerpts 段文字 · $files 个文件',
    );
    final hasBlocked = preview.blockedItems.isNotEmpty || preview.overLimit;

    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
      child: Container(
        constraints: BoxConstraints(
          minHeight: MozeStyle.controlTarget(defaultTargetPlatform) * 0.88,
        ),
        padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: _folderHairline(context))),
        ),
        child: Row(
          children: [
            Icon(
              hasBlocked ? Icons.warning_amber_rounded : Icons.folder_open_rounded,
              size: 17,
              color: hasBlocked
                  ? MozeStyle.color(context, MozeTone.attention)
                  : MozeStyle.color(context, MozeTone.active),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                onTap: onInspect,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    hasBlocked
                        ? mozeT(
                            context,
                            '$summary · Needs check',
                            '$summary · 有内容待确认或超出上限',
                          )
                        : summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
            TextButton(
              onPressed: onInspect,
              child: Text(mozeT(context, 'Check', '检查')),
            ),
            IconButton(
              tooltip: mozeT(context, 'Detach folder', '取消附带'),
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: onClearFolder,
            ),
          ],
        ),
      ),
    );
  }
}

/// F3 + UI 4 + UI 5: Context folder drawer/sheet with reorder, diff confirm & send preview.
class MozeContextFolderSheet extends StatefulWidget {
  const MozeContextFolderSheet({
    super.key,
    required this.store,
    required this.workspaceScope,
    this.assistantName = 'Assistant',
    this.modelName,
    this.onConfirmSend,
  });

  final MozeContextFolderStore store;
  final String workspaceScope;
  final String assistantName;
  final String? modelName;
  final Future<void> Function(MozeContextSendPreview preview)? onConfirmSend;

  @override
  State<MozeContextFolderSheet> createState() => _MozeContextFolderSheetState();
}

class _MozeContextFolderSheetState extends State<MozeContextFolderSheet> {
  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.store.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final folders = widget.store.foldersFor(widget.workspaceScope);
    final active = widget.store.activeFolderFor(widget.workspaceScope);
    final preview = active == null
        ? null
        : widget.store.buildSendPreview(
            workspace: widget.workspaceScope,
            folderId: active.id,
            recipientAssistant: widget.assistantName,
            recipientModelOrUnknown: widget.modelName,
          );

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              MozeStyle.gutter,
              8,
              MozeStyle.gutter,
              8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    mozeT(context, 'Context folders', '资料夹'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _createFolder(context),
                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                  label: Text(mozeT(context, 'New', '新建')),
                ),
              ],
            ),
          ),
          if (folders.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
                itemCount: folders.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  final f = folders[i];
                  return ChoiceChip(
                    label: Text('${f.name} (${f.items.length})'),
                    selected: f.id == active?.id,
                    onSelected: (_) => widget.store.setActiveFolder(
                      widget.workspaceScope,
                      f.id,
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: MozeStyle.gap),
          if (active == null || active.items.isEmpty)
            Expanded(
              child: Center(
                child: MozeFeedback(
                  kind: MozeFeedbackKind.empty,
                  title: mozeT(context, 'Folder is empty', '资料夹里还没有内容'),
                  message: mozeT(
                    context,
                    'Save excerpts, files, or artifacts from chats to reuse them together.',
                    '可以在消息、文件或输出面板点击“收进资料夹”。',
                  ),
                ),
              ),
            )
          else
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
                itemCount: active.items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (ctx, index) =>
                    _buildItemCard(ctx, active, active.items[index], index, active.items.length),
              ),
            ),
          if (active != null) _buildStorageAndContinuityBar(context, active),
          if (active != null && active.items.isNotEmpty && preview != null)
            _buildPreviewFooter(context, preview),
        ],
      ),
    );
  }

  Widget _buildStorageAndContinuityBar(BuildContext context, MozeContextFolder active) {
    final bytes = active.items.fold<int>(0, (sum, i) => sum + i.effectiveBytes);
    final conflicts = active.items.where((i) => i.needsReconfirm).length;
    final revoked = active.items.where((i) => i.accessState.name == 'revoked').length;
    final kb = (bytes / 1024).toStringAsFixed(1);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter, vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('离线缓存 ${kb} KB · 版本待确认 $conflicts · 已撤权 $revoked',
              style: Theme.of(context).textTheme.labelSmall),
          TextButton(
            onPressed: () => _showContinuityPreview(active),
            child: const Text('新会话可选带入摘要'),
          ),
        ],
      ),
    );
  }

  Future<void> _showContinuityPreview(MozeContextFolder active) async {
    final ws = widget.workspaceScope;
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded(ws);
    final privacy = MozePrivacyExclusions.shared;
    final cont = buildMozeProjectContinuity(
      drafts: store.draftsFor(ws),
      events: store.eventsFor(ws),
      cases: store.casesFor(ws),
      isExcludedThread: (tid) => privacy.isRevokedThread(tid) || privacy.isPrivateThread(tid),
    );
    final prompt = mozeBuildOptInContinuityPrompt(cont, userOptedIn: true);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('新会话可选择带入的连续性摘要'),
        content: SingleChildScrollView(
          child: Text(prompt.isEmpty ? '当前没有已确认决定或进行中跟进可带入（未确认提案与私密/撤权会话已排除）。' : prompt),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('关闭')),
          if (prompt.isNotEmpty)
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: prompt));
                if (d.mounted) Navigator.pop(d);
              },
              child: const Text('复制并带入新会话'),
            ),
        ],
      ),
    );
  }

  Widget _buildItemCard(
    BuildContext context,
    MozeContextFolder folder,
    MozeContextItem item,
    int index,
    int totalCount,
  ) {
    final isRevoked = item.accessState == MozeSourceAccessState.revoked;
    final needsConfirm = item.needsReconfirm;
    final tone = isRevoked
        ? MozeTone.error
        : needsConfirm
            ? MozeTone.attention
            : MozeTone.neutral;

    return Container(
      padding: const EdgeInsets.all(MozeStyle.inset),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isRevoked || needsConfirm
              ? MozeStyle.color(context, tone)
              : _folderHairline(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                value: item.selected && !isRevoked,
                onChanged: isRevoked
                    ? null
                    : (_) => widget.store.toggleItemSelected(
                          widget.workspaceScope,
                          folder.id,
                          item.id,
                        ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    Text(
                      '${item.source.redactedLabel(includeSource: true)} · ${_formatBytes(item.effectiveBytes)}',
                      style: MozeStyle.metadata(context),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: mozeT(context, 'Move up', '上移'),
                icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                onPressed: index == 0
                    ? null
                    : () => widget.store.reorderItem(
                          widget.workspaceScope,
                          folder.id,
                          index,
                          index - 1,
                        ),
              ),
              IconButton(
                tooltip: mozeT(context, 'Move down', '下移'),
                icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                onPressed: index >= totalCount - 1
                    ? null
                    : () => widget.store.reorderItem(
                          widget.workspaceScope,
                          folder.id,
                          index,
                          index + 1,
                        ),
              ),
              IconButton(
                tooltip: mozeT(context, 'Remove', '移出资料夹'),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                onPressed: () => widget.store.removeItem(
                  widget.workspaceScope,
                  folder.id,
                  item.id,
                ),
              ),
            ],
          ),
          if (item.content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 12, right: 8, bottom: 4),
              child: MozeSelectableText(
                item.content.length > 220
                    ? '${item.content.substring(0, 220)}…'
                    : item.content,
                style: MozeStyle.metadata(context),
              ),
            ),
          if (isRevoked)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 4),
              child: MozeStatusLabel(
                mozeT(
                  context,
                  'Source permission revoked — excluded from send',
                  '来源权限已失效，发送前必须移出或重新授权',
                ),
                tone: MozeTone.error,
              ),
            )
          else if (needsConfirm)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 4),
              child: Row(
                children: [
                  Expanded(
                    child: MozeStatusLabel(
                      mozeT(
                        context,
                        'Source file changed since added',
                        '源文件自加入后已变更',
                      ),
                      tone: MozeTone.attention,
                    ),
                  ),
                  TextButton(
                    onPressed: () => widget.store.confirmItemUpdate(
                      widget.workspaceScope,
                      folder.id,
                      item.id,
                    ),
                    child: Text(mozeT(context, 'Accept update', '确认新版')),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPreviewFooter(
    BuildContext context,
    MozeContextSendPreview preview,
  ) {
    final modelText = (preview.recipientModelOrUnknown ?? '').trim();
    final modelLabel = modelText.isEmpty
        ? mozeT(context, 'Model unknown', '模型未知')
        : modelText;
    final exceedingNames = preview.selectedItems
        .where((i) => preview.exceedingItemIds.contains(i.id))
        .map((i) => '${i.fileName ?? i.title} (${_formatBytes(i.effectiveBytes)})')
        .toList(growable: false);
    final limitText = mozeT(
      context,
      'To ${preview.recipientAssistant} ($modelLabel) · ${preview.workspace} · Selected ${preview.selectedItems.length} · ${_formatBytes(preview.totalBytes)} / ${_formatBytes(preview.maxBytes)}',
      '发给 ${preview.recipientAssistant}（$modelLabel）· ${preview.workspace} · 已勾选 ${preview.selectedItems.length} 项 · ${_formatBytes(preview.totalBytes)} / ${_formatBytes(preview.maxBytes)}',
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        MozeStyle.inset,
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: _folderHairline(context))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(limitText, style: MozeStyle.metadata(context)),
          if (preview.exceedingItemIds.isNotEmpty || preview.overLimit)
            Text(
              exceedingNames.isNotEmpty
                  ? mozeT(
                      context,
                      'Exceeds limit (not truncated): ${exceedingNames.join(', ')}',
                      '超出上限（不会静默截断）：${exceedingNames.join('、')}',
                    )
                  : mozeT(
                      context,
                      '${preview.exceedingItemIds.length} item(s) exceed size limit — uncheck or shorten before sending',
                      '有 ${preview.exceedingItemIds.length} 项超出上限，不会静默截断，请取消勾选或缩短后再发送',
                    ),
              style: MozeStyle.metadata(context).copyWith(
                color: MozeStyle.color(context, MozeTone.attention),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: Text(mozeT(context, 'Close', '取消')),
              ),
              if (widget.onConfirmSend != null) ...[
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: preview.hasSendable
                      ? () async {
                          await widget.onConfirmSend!(preview);
                          if (context.mounted) Navigator.of(context).maybePop();
                        }
                      : null,
                  child: Text(
                    mozeT(
                      context,
                      'Attach to ${widget.assistantName}',
                      '确认附带给 ${widget.assistantName}',
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _createFolder(BuildContext context) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(mozeT(dialogCtx, 'New context folder', '新建资料夹')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: mozeT(dialogCtx, 'Folder name', '资料夹名称'),
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(mozeT(dialogCtx, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(ctrl.text.trim()),
            child: Text(mozeT(dialogCtx, 'Create', '创建')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name != null && name.isNotEmpty) {
      widget.store.createFolder(widget.workspaceScope, name);
    }
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '${bytes}B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
}
