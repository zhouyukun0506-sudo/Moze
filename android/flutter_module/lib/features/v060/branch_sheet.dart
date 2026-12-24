import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/moze_product_components.dart';
import '../../widgets/moze_product_motion.dart';
import 'branch_tree.dart';

Color _hairline(BuildContext context) =>
    DividerTheme.of(context).color ??
    Theme.of(context).colorScheme.onSurface.withValues(alpha: .14);

/// UI 1: Subtle hairline branch badge anchored to a message without breaking scroll.
class MozeBranchIndicatorChip extends StatelessWidget {
  const MozeBranchIndicatorChip({
    super.key,
    required this.branches,
    required this.onSelectBranch,
    required this.onCreateBranch,
  });

  final List<MozeBranchNode> branches;
  final ValueChanged<MozeBranchNode> onSelectBranch;
  final VoidCallback onCreateBranch;

  @override
  Widget build(BuildContext context) {
    if (branches.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final targetHeight = MozeStyle.controlTarget(defaultTargetPlatform);
    final count = branches.length;
    final label = mozeT(
      context,
      count == 1 ? '1 branch' : '$count branches',
      '$count 条支线',
    );
    final semanticsLabel = count == 1
        ? mozeT(
            context,
            '1 branch: ${branches.first.title}',
            '1 条支线：${branches.first.title}',
          )
        : mozeT(
            context,
            '$count branches from this message, first: ${branches.first.title}',
            '此消息有 $count 条支线，首条：${branches.first.title}',
          );
    return Semantics(
      button: true,
      label: semanticsLabel,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => _showBranchPreview(context),
        child: Container(
          constraints: BoxConstraints(minHeight: targetHeight),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: _hairline(context)),
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.alt_route_rounded,
                size: 14,
                color: MozeStyle.color(context, MozeTone.active),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: MozeStyle.metadata(context).copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBranchPreview(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetCtx) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            MozeStyle.gutter,
            0,
            MozeStyle.gutter,
            MozeStyle.gutter,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MozeSectionHeader(
                mozeT(sheetCtx, 'Message branches', '这条消息的支线'),
                trailing: TextButton.icon(
                  onPressed: () {
                    Navigator.of(sheetCtx).pop();
                    onCreateBranch();
                  },
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: Text(mozeT(sheetCtx, 'New branch', '新开一条')),
                ),
              ),
              const SizedBox(height: MozeStyle.gap),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: branches.length,
                  separatorBuilder: (_, __) => MozeStyle.divider(sheetCtx),
                  itemBuilder: (ctx, index) {
                    final node = branches[index];
                    return ListTile(
                      minTileHeight: MozeStyle.touchTarget,
                      leading: const Icon(Icons.subdirectory_arrow_right_rounded),
                      title: Text(
                        node.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          if (node.originPreview != null &&
                              node.originPreview!.trim().isNotEmpty)
                            node.originPreview!.trim(),
                          mozeT(
                            ctx,
                            'Updated ${_formatRelTime(ctx, node.updatedAt)}',
                            '更新于 ${_formatRelTime(ctx, node.updatedAt)}',
                          ),
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: MozeStyle.metadata(ctx),
                      ),
                      onTap: () {
                        Navigator.of(sheetCtx).pop();
                        onSelectBranch(node);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// F1: Fork confirmation sheet with kept-excerpt preview and branch rename.
class MozeForkConfirmSheet extends StatefulWidget {
  const MozeForkConfirmSheet({
    super.key,
    required this.keptExcerpt,
    required this.suggestedTitle,
    required this.onConfirm,
  });

  final String keptExcerpt;
  final String suggestedTitle;
  final Future<void> Function(String title) onConfirm;

  @override
  State<MozeForkConfirmSheet> createState() => _MozeForkConfirmSheetState();
}

class _MozeForkConfirmSheetState extends State<MozeForkConfirmSheet> {
  late final TextEditingController _titleController;
  bool _submitting = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.suggestedTitle);
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_titleController.value.composing.isValid &&
        !_titleController.value.composing.isCollapsed) {
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await widget.onConfirm(_titleController.text.trim());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final excerpt = mozeSummarizeKeptExcerpt(widget.keptExcerpt, maxChars: 160);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        MediaQuery.viewInsetsOf(context).bottom + MozeStyle.gutter,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeT(context, 'Branch from this message', '从这里分出一条支线'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: MozeStyle.gap),
          Container(
            padding: const EdgeInsets.all(MozeStyle.inset),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _hairline(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mozeT(context, 'Kept context up to here', '保留到此条的上下文'),
                  style: MozeStyle.metadata(context),
                ),
                const SizedBox(height: 4),
                MozeSelectableText(
                  excerpt.isEmpty
                      ? mozeT(context, '(Selected turn)', '（已选消息）')
                      : excerpt,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          const SizedBox(height: MozeStyle.inset),
          TextField(
            controller: _titleController,
            enabled: !_submitting,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: mozeT(context, 'Branch title', '支线名称'),
              hintText: mozeT(context, 'e.g. Alternative outline', '例如：换个思路'),
              border: const OutlineInputBorder(),
            ),
          ),
          if (_errorText != null) ...[
            const SizedBox(height: MozeStyle.gap),
            Text(
              _errorText!,
              style: MozeStyle.metadata(context).copyWith(
                color: MozeStyle.color(context, MozeTone.error),
              ),
            ),
          ],
          const SizedBox(height: MozeStyle.gutter),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed:
                    _submitting ? null : () => Navigator.of(context).pop(false),
                child: Text(mozeT(context, 'Cancel', '取消')),
              ),
              const SizedBox(width: MozeStyle.gap),
              FilledButton.icon(
                onPressed: _submitting ? null : _submit,
                icon: _submitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.alt_route_rounded, size: 18),
                label: Text(mozeT(context, 'Create branch', '创建支线')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// F1 + UI 1: Branch tree viewer with bounded indentation, search, origin jump & rename.
class MozeBranchTreeSheet extends StatefulWidget {
  const MozeBranchTreeSheet({
    super.key,
    required this.tree,
    required this.currentThreadId,
    required this.visibleMessageIds,
    required this.onSelectThread,
    this.onJumpToOrigin,
    this.onRenameThread,
    this.onDeleteThread,
    this.recentThreadIds = const [],
    this.embedded = false,
  });

  final MozeBranchTree tree;
  final String currentThreadId;
  final Set<String> visibleMessageIds;
  final ValueChanged<MozeBranchNode> onSelectThread;
  final ValueChanged<MozeBranchNode>? onJumpToOrigin;
  final Future<void> Function(MozeBranchNode node, String newTitle)?
      onRenameThread;
  final Future<void> Function(MozeBranchNode node)? onDeleteThread;
  final List<String> recentThreadIds;
  final bool embedded;

  @override
  State<MozeBranchTreeSheet> createState() => _MozeBranchTreeSheetState();
}

class _MozeBranchTreeSheetState extends State<MozeBranchTreeSheet> {
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _collapsedIds = <String>{};
  String _query = '';

  List<MozeBranchNode> _visibleNodes() {
    if (_query.trim().isNotEmpty) return widget.tree.search(_query);
    final out = <MozeBranchNode>[];
    void walk(MozeBranchNode node) {
      out.add(node);
      if (_collapsedIds.contains(node.threadId)) return;
      for (final child in node.children) {
        walk(child);
      }
    }
    for (final root in widget.tree.roots) {
      walk(root);
    }
    return out;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nodes = _visibleNodes();
    final recentNodes = widget.recentThreadIds
        .map((id) => widget.tree.byId[id])
        .whereType<MozeBranchNode>()
        .where((n) => n.threadId != widget.currentThreadId)
        .take(5)
        .toList(growable: false);
    final currentAncestors = widget.tree.ancestorsOf(widget.currentThreadId);
    final currentNode = widget.tree.byId[widget.currentThreadId];
    final originMissing = widget.tree.isOriginMissing(
      widget.currentThreadId,
      widget.visibleMessageIds,
      visibleMessagesThreadId: widget.currentThreadId,
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MozeStyle.gutter,
            MozeStyle.gap,
            MozeStyle.gutter,
            MozeStyle.gap,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  mozeT(context, 'Conversation branches', '对话支线树'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (currentNode?.originThreadId != null &&
                  widget.onJumpToOrigin != null)
                TextButton.icon(
                  onPressed: () => widget.onJumpToOrigin!(currentNode!),
                  icon: const Icon(Icons.north_west_rounded, size: 16),
                  label: Text(mozeT(context, 'Parent', '回到来源')),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
          child: MozeSearchField(
            controller: _searchController,
            hint: mozeT(context, 'Search branches', '搜索支线名称或摘要'),
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        if (recentNodes.isNotEmpty) ...[
          const SizedBox(height: MozeStyle.gap),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
              itemCount: recentNodes.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (ctx, i) {
                final rn = recentNodes[i];
                return ActionChip(
                  avatar: const Icon(Icons.history_rounded, size: 15),
                  label: Text(rn.title, maxLines: 1),
                  onPressed: () => widget.onSelectThread(rn),
                );
              },
            ),
          ),
        ],
        if (currentAncestors.length > 1) ...[
          const SizedBox(height: MozeStyle.gap),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
              itemCount: currentAncestors.length,
              separatorBuilder: (_, __) => const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(Icons.chevron_right_rounded, size: 16),
                ),
              ),
              itemBuilder: (ctx, i) {
                final a = currentAncestors[i];
                final selected = a.threadId == widget.currentThreadId;
                return ActionChip(
                  label: Text(a.title, maxLines: 1),
                  backgroundColor: selected
                      ? MozeStyle.color(ctx, MozeTone.active)
                          .withValues(alpha: 0.14)
                      : null,
                  onPressed: () => widget.onSelectThread(a),
                );
              },
            ),
          ),
        ],
        if (originMissing)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              MozeStyle.gutter,
              MozeStyle.gap,
              MozeStyle.gutter,
              0,
            ),
            child: MozeFeedback(
              kind: MozeFeedbackKind.partial,
              title: mozeT(
                context,
                'Origin message is not loaded in view',
                '来源消息未加载，已保留分支关系',
              ),
            ),
          ),
        const SizedBox(height: MozeStyle.gap),
        Expanded(
          child: nodes.isEmpty
              ? Center(
                  child: MozeFeedback(
                    kind: MozeFeedbackKind.empty,
                    title: mozeT(context, 'No matching branches', '没有匹配的支线'),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: MozeStyle.gutter),
                  itemCount: nodes.length,
                  itemBuilder: (ctx, index) {
                    final node = nodes[index];
                    final selected = node.threadId == widget.currentThreadId;
                    final indent = _query.trim().isEmpty
                        ? node.visualIndentPx(14)
                        : 0.0;
                    final hasChildren = node.children.isNotEmpty;
                    final isCollapsed = _collapsedIds.contains(node.threadId);
                    return AnimatedContainer(
                      duration: MediaQuery.disableAnimationsOf(ctx)
                          ? Duration.zero
                          : MozeMotion.press,
                      padding: EdgeInsets.only(left: indent),
                      child: ListTile(
                        minTileHeight: MozeStyle.touchTarget,
                        selected: selected,
                        leading: hasChildren && _query.trim().isEmpty
                            ? IconButton(
                                tooltip: isCollapsed
                                    ? mozeT(ctx, 'Expand branches', '展开子支线')
                                    : mozeT(ctx, 'Collapse branches', '折叠子支线'),
                                icon: Icon(
                                  isCollapsed
                                      ? Icons.chevron_right_rounded
                                      : Icons.expand_more_rounded,
                                  size: 20,
                                ),
                                onPressed: () => setState(() {
                                  if (isCollapsed) {
                                    _collapsedIds.remove(node.threadId);
                                  } else {
                                    _collapsedIds.add(node.threadId);
                                  }
                                }),
                              )
                            : Icon(
                                node.isBranch
                                    ? Icons.alt_route_rounded
                                    : Icons.chat_bubble_outline_rounded,
                                size: 18,
                                color: selected
                                    ? MozeStyle.color(ctx, MozeTone.active)
                                    : null,
                              ),
                        title: Text(
                          node.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            if (node.depth > 3)
                              mozeT(ctx, 'L${node.depth}', '${node.depth}级'),
                            if (hasChildren && isCollapsed)
                              mozeT(
                                ctx,
                                '${node.children.length} hidden',
                                '已折叠 ${node.children.length} 条',
                              ),
                            _formatRelTime(ctx, node.updatedAt),
                          ].join(' · '),
                          style: MozeStyle.metadata(ctx),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (node.originMessageId != null &&
                                widget.onJumpToOrigin != null)
                              IconButton(
                                tooltip: mozeT(ctx, 'Jump to origin', '跳到分叉点'),
                                icon: const Icon(
                                  Icons.my_location_rounded,
                                  size: 18,
                                ),
                                onPressed: () => widget.onJumpToOrigin!(node),
                              ),
                            if (widget.onRenameThread != null)
                              IconButton(
                                tooltip: mozeT(ctx, 'Rename branch', '重命名'),
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                onPressed: () => _promptRename(ctx, node),
                              ),
                            if (node.isBranch && widget.onDeleteThread != null)
                              IconButton(
                                tooltip: mozeT(ctx, 'Delete branch', '删除支线'),
                                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                onPressed: () => _confirmDelete(ctx, node),
                              ),
                          ],
                        ),
                        onTap: () => widget.onSelectThread(node),
                      ),
                    );
                  },
                ),
        ),
      ],
    );

    if (widget.embedded) return body;
    return SafeArea(child: body);
  }

  Future<void> _promptRename(BuildContext context, MozeBranchNode node) async {
    final ctrl = TextEditingController(text: node.title);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(mozeT(dialogCtx, 'Rename branch', '重命名支线')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: mozeT(dialogCtx, 'Branch title', '名称'),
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
            child: Text(mozeT(dialogCtx, 'Save', '保存')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result != null && result.isNotEmpty && widget.onRenameThread != null) {
      await widget.onRenameThread!(node, result);
    }
  }

  Future<void> _confirmDelete(BuildContext context, MozeBranchNode node) async {
    final childCount = node.children.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(mozeT(dialogCtx, 'Delete branch?', '删除这条支线？')),
        content: Text(
          childCount > 0
              ? mozeT(
                  dialogCtx,
                  'Only “${node.title}” will be removed. The main conversation and $childCount sibling/child branch(es) will NOT be deleted.',
                  '仅删除「${node.title}」，主线及其他 $childCount 条相关支线都会保留，不会级联删除。',
                )
              : mozeT(
                  dialogCtx,
                  'Only “${node.title}” will be removed. The main conversation and sibling branches remain intact.',
                  '仅删除「${node.title}」，主线和其他支线都会保留。',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(mozeT(dialogCtx, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(mozeT(dialogCtx, 'Delete only this branch', '仅删除此支线')),
          ),
        ],
      ),
    );
    if (confirmed == true && widget.onDeleteThread != null) {
      await widget.onDeleteThread!(node);
    }
  }
}

String _formatRelTime(BuildContext context, int ms) {
  if (ms <= 0) return mozeT(context, 'now', '刚刚');
  final diff = DateTime.now().millisecondsSinceEpoch - ms;
  if (diff < 60 * 1000) return mozeT(context, 'just now', '刚刚');
  if (diff < 3600 * 1000) {
    final m = (diff / 60000).floor();
    return mozeT(context, '${m}m ago', '$m 分钟前');
  }
  if (diff < 86400 * 1000) {
    final h = (diff / 3600000).floor();
    return mozeT(context, '${h}h ago', '$h 小时前');
  }
  final d = (diff / 86400000).floor();
  return mozeT(context, '${d}d ago', '$d 天前');
}
