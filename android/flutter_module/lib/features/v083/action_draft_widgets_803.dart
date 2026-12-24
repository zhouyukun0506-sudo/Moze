import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../design_system/moze_style.dart';
import '../iui/iui_batch_action.dart';
import '../v070/assistant_store_700.dart';
import '../v070/v070_schedule_view.dart';
import 'action_draft_model_803.dart';
import 'action_draft_session_803.dart';
import 'action_draft_store_803.dart';
import '../../core/moze_diagnostics_log.dart';

bool actionDraftZh(BuildContext context) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');

String _fmtHm(BuildContext context, int? ms) {
  final zh = actionDraftZh(context);
  if (ms == null) return zh ? '待定' : 'TBD';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
}

int? parseActionDraftClockInput(String raw, int? baseMs, int nowMs) {
  final t = raw.trim();
  if (t.isEmpty || t == '待定' || t.toLowerCase() == 'tbd') return null;
  final m = RegExp(r'(\d{1,2})\s*[:：点时]\s*(\d{1,2})?').firstMatch(t);
  if (m == null) return baseMs;
  final h = int.tryParse(m.group(1)!) ?? -1;
  final mi = int.tryParse(m.group(2) ?? '0') ?? 0;
  if (h < 0 || h > 23 || mi < 0 || mi > 59) return baseMs;
  final b = DateTime.fromMillisecondsSinceEpoch(baseMs ?? nowMs);
  return DateTime(b.year, b.month, b.day, h, mi).millisecondsSinceEpoch;
}

class ActionDraftPreviewResult {
  const ActionDraftPreviewResult({
    required this.confirmed,
    required this.execution,
  });

  final bool confirmed;
  final ActionDraftExecutionResult? execution;
}

/// 打开统一预演并执行（可取消，取消零外写、不改原选择、清理未确认临时草案）。
Future<ActionDraftPreviewResult?> showAndRunActionDraftPreview(
  BuildContext context, {
  required ActionDraft draft,
  ActionDraftStore? store,
  Future<bool> Function()? onJumpToSource,
}) async {
  final s = store ?? ActionDraftStore.shared;
  await s.ensureLoaded();
  final ws = draft.workspaceId;
  await s._safeEnsureAssistant(ws);
  var prepared = await s.evaluateConflicts(ws, draft);
  if (prepared.confirmedItemIds.isNotEmpty) {
    prepared = s.applyReopenDefaults(prepared);
  }
  await s.savePreviewDraft(prepared);
  if (!context.mounted) return null;

  final selectedIds = await showDialog<Set<String>>(
    context: context,
    barrierDismissible: true,
    builder: (dctx) => ActionDraftPreviewDialog(
      draftId: prepared.draftId,
      store: s,
      onJumpToSource: onJumpToSource,
    ),
  );

  if (selectedIds == null) {
    await s.discardUnconfirmed(prepared.draftId);
    return const ActionDraftPreviewResult(confirmed: false, execution: null);
  }

  final result = await s.executeDraft(
    prepared.draftId,
    selectedItemIds: selectedIds,
    currentWorkspaceId: ws,
  );
  return ActionDraftPreviewResult(confirmed: true, execution: result);
}

extension on ActionDraftStore {
  Future<void> _safeEnsureAssistant(String ws) async {
    try {
      await MozeAssistant700Store.shared.ensureLoaded(ws);
    } catch (e, st) {
          mozeLog.warn('action_draft_widgets_803', 'caught exception in action_draft_widgets_803.ensureLoaded', e, st);
        }
  }
}

class ActionDraftPreviewDialog extends StatefulWidget {
  const ActionDraftPreviewDialog({
    super.key,
    required this.draftId,
    this.store,
    this.onJumpToSource,
  });

  final String draftId;
  final ActionDraftStore? store;
  final Future<bool> Function()? onJumpToSource;

  @override
  State<ActionDraftPreviewDialog> createState() =>
      _ActionDraftPreviewDialogState();
}

class _ActionDraftPreviewDialogState extends State<ActionDraftPreviewDialog> {
  ActionDraftStore get _store => widget.store ?? ActionDraftStore.shared;
  late final TextEditingController _titleCtrl;
  final Map<String, TextEditingController> _itemTitleCtrls = {};
  final Map<String, TextEditingController> _dueCtrls = {};
  bool _dirtyTitles = false;
  bool _busy = false;
  bool _exportBusy = false;
  bool _sourceGone = false;
  String? _fileRoot;
  String? _notice;

  @override
  void initState() {
    super.initState();
    final d = _store.get(widget.draftId)!;
    _titleCtrl = TextEditingController(text: d.title);
    _fileRoot = d.exportDirectory;
    for (final it in d.items) {
      _itemTitleCtrls[it.id] = TextEditingController(text: it.title);
      _dueCtrls[it.id] = TextEditingController();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final d = _store.get(widget.draftId);
    if (d == null) return;
    for (final it in d.items) {
      final dc = _dueCtrls[it.id];
      if (dc != null && dc.text.isEmpty && !_dirtyTitles) {
        dc.text = _fmtHm(context, it.dueAtMs);
      }
    }
  }

  void _syncControllers(ActionDraftItem it) {
    final c = _itemTitleCtrls.putIfAbsent(
        it.id, () => TextEditingController(text: it.title));
    if (!_dirtyTitles) c.text = it.title;
    _dueCtrls.putIfAbsent(
        it.id, () => TextEditingController(text: _fmtHm(context, it.dueAtMs)));
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    for (final c in _itemTitleCtrls.values) {
      c.dispose();
    }
    for (final c in _dueCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _commitTextEdits(ActionDraft draft) async {
    if (_titleCtrl.text.trim().isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      for (final it in draft.items)
        () {
          final t = _itemTitleCtrls[it.id]?.text.trim() ?? it.title;
          final due = parseActionDraftClockInput(
              _dueCtrls[it.id]?.text ?? '', it.dueAtMs, now);
          return it.copyWith(
            title: t.isEmpty ? it.title : t,
            dueAtMs: due,
            clearDueAtMs: due == null,
          );
        }(),
    ];
    await _store.persistDraftUpdate(draft.copyWith(
      title: _titleCtrl.text.trim(),
      items: items,
    ));
  }

  void _toggleItem(String itemId, bool value) {
    final d = _store.get(widget.draftId);
    if (d == null) return;
    final items = [
      for (final it in d.items)
        if (it.id == itemId)
          it.copyWith(
            selected: value,
            status: value && it.status == ActionDraftItemStatus.skipped
                ? ActionDraftItemStatus.pending
                : it.status,
            skippedByUser: value ? false : it.skippedByUser,
            message: value ? '' : it.message,
          )
        else
          it,
    ];
    _store.persistDraftUpdate(d.copyWith(items: items));
  }

  Future<void> _recomputeConflicts() async {
    final d = _store.get(widget.draftId);
    if (d == null || _busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    await _commitTextEdits(d);
    final latest = _store.get(widget.draftId) ?? d;
    final next = await _store.evaluateConflicts(latest.workspaceId, latest);
    await _store.persistDraftUpdate(next);
    if (!mounted) return;
    setState(() {
      _busy = false;
      for (final it in next.items) {
        _itemTitleCtrls[it.id]?.text = it.title;
        _dueCtrls[it.id]?.text = _fmtHm(context, it.dueAtMs);
      }
    });
  }

  Future<void> _jumpSource(ActionDraft d) async {
    final cb = widget.onJumpToSource;
    if (cb == null || d.sourceRevoked || d.sourceMessageId == null) {
      setState(() => _sourceGone = true);
      return;
    }
    final ok = await cb();
    if (!mounted) return;
    if (!ok) setState(() => _sourceGone = true);
  }

  Future<void> _addMarkdownExportItem() async {
    if (_exportBusy) return;
    setState(() {
      _exportBusy = true;
      _notice = null;
    });
    String? root = _fileRoot;
    if (root == null || root.isEmpty) {
      try {
        final env = await IuiBatchEnvironment.load(const ChannelIuiBatchHost());
        root = env.workspaceRoot;
      } catch (_) {
        root = null;
      }
    }
    final current = _store.get(widget.draftId);
    if (!mounted || current == null) return;
    if (root == null || root.isEmpty) {
      setState(() {
        _exportBusy = false;
        _notice = '当前环境未找到可写入的本机工作区目录，未添加文件项。';
      });
      return;
    }
    final rawName = _titleCtrl.text.trim().isNotEmpty ? _titleCtrl.text.trim() : current.title;
    var name = rawName.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    if (name.length > 24) name = name.substring(0, 24);
    if (name.isEmpty) name = 'moze-note';
    var candidateName = '$name.md';
    var suffix = 2;
    final usedPaths = current.items.map((e) => e.filePath).toSet();
    while (usedPaths.contains('$root/$candidateName')) {
      candidateName = '$name-$suffix.md';
      suffix++;
    }
    final targetPath = '$root/$candidateName';
    final lines = <String>[
      if (current.excerpt.isNotEmpty) current.excerpt,
      if (current.excerpt.isNotEmpty) '',
      for (final it in current.items)
        if (it.kind != ActionDraftItemKind.file)
          '- [ ] ${it.title.trim()}',
    ];
    final mdContent = lines.join('\n') + '\n';
    final nextItems = [
      ...current.items,
      ActionDraftItem(
        id: 'it_md_export_$suffix',
        kind: ActionDraftItemKind.file,
        title: candidateName,
        filePath: targetPath,
        fileContent: mdContent,
        selected: true,
      ),
    ];
    await _store.persistDraftUpdate(current.copyWith(
      items: nextItems,
      exportDirectory: root,
    ));
    if (!mounted) return;
    setState(() {
      _fileRoot = root;
      _exportBusy = false;
      _notice = '已添加导出文件项（确认后才会写入磁盘）。';
    });
  }

  void _cancel() {
    if (!mounted) return;
    Navigator.of(context).pop(null);
  }

  Future<void> _confirm() async {
    final d = _store.get(widget.draftId);
    if (d == null || _busy) return;
    setState(() => _busy = true);
    await _commitTextEdits(d);
    if (!mounted) return;
    final latest = _store.get(widget.draftId) ?? d;
    final ids = <String>{
      for (final it in latest.items)
        if (it.selected) it.id,
    };
    Navigator.of(context).pop(ids);
  }

  String _fmtFull(BuildContext context, int? ms) {
    if (ms == null) return '待定（不猜具体时间）';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.month}/${dt.day} ${_fmtHm(context, ms)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final zh = actionDraftZh(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _cancel,
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            final d = _store.get(widget.draftId);
            if (d == null) {
              return const SizedBox.shrink();
            }
            return LayoutBuilder(
              builder: (context, constraints) {
                final mediaWidth = MediaQuery.sizeOf(context).width;
                final isDesktop = Theme.of(context).platform == TargetPlatform.macOS ||
                    mediaWidth >= 720;
                final wideTwoCol = mediaWidth >= 1100;
                final content = _buildBody(context, d, wideTwoCol, zh, scheme);
                if (isDesktop) {
                  return AlertDialog(
                    key: const ValueKey('action-draft-preview-dialog'),
                    title: Text(zh ? '把选段安排为待办' : 'Schedule selected excerpt'),
                    content: SizedBox(
                      width: wideTwoCol ? 860 : 560,
                      child: content,
                    ),
                    actionsOverflowDirection: VerticalDirection.down,
                    actionsOverflowAlignment: OverflowBarAlignment.end,
                    actions: _actions(context, d, zh),
                  );
                }
                return Dialog(
                  key: const ValueKey('action-draft-preview-dialog'),
                  insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(zh ? '把选段安排为待办' : 'Schedule selected excerpt',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                )),
                        const SizedBox(height: 10),
                        Flexible(child: content),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.end,
                          children: _actions(context, d, zh),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  List<Widget> _actions(BuildContext context, ActionDraft d, bool zh) {
    final n = d.selectedRunnable.length;
    return [
      TextButton(
        key: const ValueKey('action-draft-preview-cancel'),
        onPressed: _busy ? null : _cancel,
        child: Text(zh ? '取消' : 'Cancel'),
      ),
      FilledButton(
        key: const ValueKey('action-draft-preview-confirm'),
        onPressed: _busy || n == 0 ? null : _confirm,
        child: Text(zh ? '确认执行 ($n)' : 'Confirm ($n)'),
      ),
    ];
  }

  Widget _buildBody(BuildContext context, ActionDraft d, bool twoCol, bool zh,
      ColorScheme scheme) {
    final sourceGone = d.sourceRevoked ||
        _sourceGone ||
        (d.sourceMessageId != null &&
            !d.privateSource &&
            d.sourceMessageId!.isEmpty);
    final leftSummary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey('action-draft-title-input'),
          controller: _titleCtrl,
          decoration: InputDecoration(
            labelText: zh ? '草案名称' : 'Draft title',
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) => _dirtyTitles = true,
        ),
        if (!d.privateSource && !d.sourceRevoked && d.excerpt.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('来源：「${d.excerpt}」',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 2),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('selection-todo-jump-source'),
                    onPressed: sourceGone || widget.onJumpToSource == null
                        ? null
                        : () => _jumpSource(d),
                    icon: const Icon(Icons.north_east, size: 14),
                    label: Text(sourceGone || d.sourceRevoked
                        ? '来源已不可访问'
                        : '回跳来源原句'),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (d.sourceRevoked || _sourceGone)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '原消息已删除或已被撤权/删除；已确认的结果与草案仍可正常处理，摘录已清除。',
              key: const ValueKey('selection-todo-source-gone'),
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
          ),
        if (!d.sourceRevoked)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
              key: const ValueKey('action-draft-add-md-export'),
              onPressed: _exportBusy ? null : _addMarkdownExportItem,
              icon: const Icon(Icons.note_add_outlined, size: 16),
              label: Text(_exportBusy ? '正在定位工作区…' : '加一项：导出为 Markdown 文件'),
            ),
          ),
        const SizedBox(height: 10),
        Text(
          '改什么：本次执行 ${d.groupExecute.length} 项；联动什么：${d.groupLinked.length} 项；保持不变：未勾选的 ${d.groupSkipped.length} 项与已有其它事项不改。',
          style: TextStyle(fontSize: 12, height: 1.5, color: scheme.onSurfaceVariant),
        ),
      ],
    );

    final itemsColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (d.conflicts.isNotEmpty) ...[
          Container(
            key: const ValueKey('action-draft-conflict-banner'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${d.conflicts.length} 项存在冲突，确认时不会执行它们',
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: scheme.onErrorContainer)),
                const SizedBox(height: 6),
                FilledButton.tonalIcon(
                  key: const ValueKey('action-draft-recompute-conflicts'),
                  onPressed: _busy ? null : _recomputeConflicts,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('按冲突重算'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        ..._groupWidgets(context, '本次执行', d.groupExecute, scheme,
            showCheckbox: true),
        ..._groupWidgets(context, '联动更新', d.groupLinked, scheme,
            showCheckbox: true, linkedHint: true),
        ..._groupWidgets(context, '本次跳过', d.groupSkipped, scheme,
            showCheckbox: true),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_notice!, style: TextStyle(color: _notice!.startsWith('已添加') ? scheme.primary : scheme.error, fontSize: 12)),
          ),
      ],
    );

    if (twoCol) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 280, child: leftSummary),
          const SizedBox(width: 18),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 520),
              child: SingleChildScrollView(child: itemsColumn),
            ),
          ),
        ],
      );
    }
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          leftSummary,
          const SizedBox(height: 12),
          itemsColumn,
        ],
      ),
    );
  }

  List<Widget> _groupWidgets(
    BuildContext context,
    String label,
    List<ActionDraftItem> items,
    ColorScheme scheme, {
    required bool showCheckbox,
    bool linkedHint = false,
  }) {
    if (items.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: Text('$label（${items.length}）',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: linkedHint ? scheme.primary : scheme.onSurface,
                )),
      ),
      for (final it in items) _itemRow(context, it, scheme),
    ];
  }

  Widget _itemRow(BuildContext context, ActionDraftItem it, ColorScheme scheme) {
    _syncControllers(it);
    final isSkippedGroup = actionDraftPreviewGroup(it) == ActionPreviewGroup.skipped;
    return Container(
      key: ValueKey('action-draft-item-${it.id}'),
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Checkbox(
                key: ValueKey('action-draft-check-${it.id}'),
                value: !isSkippedGroup && it.selected,
                onChanged: _busy
                    ? null
                    : (v) => _toggleItem(it.id, v ?? false),
              ),
              Flexible(
                child: TextField(
                  key: ValueKey('action-draft-item-title-${it.id}'),
                  controller: _itemTitleCtrls[it.id],
                  minLines: 1,
                  maxLines: 2,
                  style: TextStyle(
                    fontSize: 14,
                    color: isSkippedGroup ? scheme.onSurfaceVariant : scheme.onSurface,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 4),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(actionDraftItemKindLabel(it.kind),
                    style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
                if (isSkippedGroup)
                  Text('本次不执行 · 不参与重试/核对/撤销',
                      style: TextStyle(fontSize: 11.5, color: scheme.tertiary))
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 132),
                    child: TextField(
                      key: ValueKey('action-draft-due-input-${it.id}'),
                      controller: _dueCtrls[it.id],
                      style: const TextStyle(fontSize: 12.5),
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '时刻',
                        contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      ),
                      onChanged: (v) {
                        final parsed = parseActionDraftClockInput(
                            v, it.dueAtMs, DateTime.now().millisecondsSinceEpoch);
                        final d = _store.get(widget.draftId);
                        if (d == null) return;
                        final items = [
                          for (final x in d.items)
                            if (x.id == it.id)
                              x.copyWith(
                                  dueAtMs: parsed, clearDueAtMs: parsed == null)
                            else
                              x,
                        ];
                        _store.persistDraftUpdate(d.copyWith(items: items));
                      },
                    ),
                  ),
                if (!isSkippedGroup)
                  Text('参考：${_fmtFull(context, it.dueAtMs)}',
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
          if (it.kind == ActionDraftItemKind.file && it.filePath != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
              child: Text('目标：${it.filePath}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  key: ValueKey('action-draft-file-path-${it.id}'),
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
            ),
          if (it.message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: Text(it.message,
                  style: TextStyle(
                      fontSize: 12,
                      color: it.status == ActionDraftItemStatus.failed || it.status == ActionDraftItemStatus.conflict
                          ? scheme.error
                          : scheme.onSurfaceVariant)),
            ),
          if (it.conflictReason != null && !isSkippedGroup)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: Text('冲突：${it.conflictReason}',
                  key: ValueKey('action-draft-conflict-${it.id}'),
                  style: TextStyle(fontSize: 12, color: scheme.error)),
            ),
        ],
      ),
    );
  }
}

/// 挂在原助手消息正文下方的安静回执行：不弹 SnackBar、不遮输入岛、随消息滚动。
class ActionDraftReceiptStrip extends StatefulWidget {
  const ActionDraftReceiptStrip({
    super.key,
    required this.draftId,
    this.store,
    required this.currentWorkspaceId,
    this.sourceAvailable = true,
    this.onJumpToSource,
    this.onOpenDetail,
    this.onResume,
    this.nowMs,
  });

  final String draftId;
  final ActionDraftStore? store;
  final String currentWorkspaceId;
  final bool sourceAvailable;
  final Future<bool> Function()? onJumpToSource;
  final Future<void> Function(ActionDraft draft)? onOpenDetail;
  final Future<void> Function(ActionDraft draft)? onResume;
  final int Function()? nowMs;

  @override
  State<ActionDraftReceiptStrip> createState() =>
      _ActionDraftReceiptStripState();
}

class _ActionDraftReceiptStripState extends State<ActionDraftReceiptStrip> {
  ActionDraftStore get _store => widget.store ?? ActionDraftStore.shared;
  bool _busy = false;

  int get _now => widget.nowMs?.call() ?? DateTime.now().millisecondsSinceEpoch;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openScheduleView(ActionDraft d) {
    final firstDone = d.completedItems.isNotEmpty ? d.completedItems.first : null;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => MozeV070SchedulePage(
        workspaceScope: d.workspaceId,
        focusTodoId: firstDone?.targetId,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final d = _store.get(widget.draftId);
        if (d == null) return const SizedBox.shrink();
        final block = mozeActionDraftResumeBlock(
          d,
          currentWorkspaceId: widget.currentWorkspaceId,
          nowMs: _now,
          sourceAvailable: widget.sourceAvailable,
        );
        final canResume = block == null;
        final canJump = !d.sourceRevoked &&
            widget.sourceAvailable &&
            d.sourceMessageId != null &&
            d.sourceMessageId!.isNotEmpty &&
            !d.privateSource;

        String summary;
        IconData icon;
        Color accent = scheme.primary;
        final done = d.completedItems.length;
        final bad = d.failedOrConflictCount;
        final skipped = d.skippedCount;
        if (d.state == ActionDraftLifecycle.reconciling || d.unverifiedCount > 0) {
          summary = '结果待核对 · ${d.unverifiedCount} 项待核实';
          icon = Icons.sync_problem_rounded;
          accent = scheme.tertiary;
        } else if (d.state == ActionDraftLifecycle.undone) {
          summary = '已撤销本次更改（已回读核实）';
          icon = Icons.undo_rounded;
          accent = scheme.outline;
        } else if (d.state == ActionDraftLifecycle.executing) {
          summary = '正在执行并回读…';
          icon = Icons.hourglass_top_rounded;
        } else if (d.state == ActionDraftLifecycle.partial || bad > 0) {
          summary = '已更新 $done 项，$bad 项未执行';
          icon = Icons.warning_amber_rounded;
          accent = scheme.tertiary;
        } else if (d.state == ActionDraftLifecycle.succeeded) {
          summary = skipped > 0 ? '已更新 $done 项 · 跳过 $skipped 项' : '已更新 $done 项';
          icon = Icons.check_circle_outline_rounded;
        } else if (d.pausedAtMs != null) {
          summary = '已暂停 · ${d.currentStepIndex + 1}/${d.stepCount} 步（剩约 ${d.remainingMinutes} 分钟）';
          icon = Icons.pause_circle_outline_rounded;
        } else {
          summary = '草案待确认 · ${d.title}';
          icon = Icons.edit_note_rounded;
        }

        final buttons = <Widget>[];
        if (d.state == ActionDraftLifecycle.reconciling || d.unverifiedCount > 0) {
          buttons.add(_compactBtn(
            key: ValueKey('action-draft-receipt-reconcile-${d.draftId}'),
            label: '立即核对',
            onPressed: _busy ? null : () => _run(() async { await _store.reconcileDraft(d.draftId); }),
          ));
        }
        if (canResume) {
          buttons.add(_compactBtn(
            key: ValueKey('action-draft-receipt-resume-${d.draftId}'),
            label: '接着做',
            onPressed: _busy
                ? null
                : () => _run(() async {
                      if (widget.onResume != null) {
                        await widget.onResume!(d);
                      } else if (context.mounted) {
                        await Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => ActionDraftSessionPage(
                            draftId: d.draftId,
                            store: _store,
                            sourceAvailable: widget.sourceAvailable,
                          ),
                        ));
                      }
                    }),
          ));
        }
        if (d.state != ActionDraftLifecycle.executing && d.state != ActionDraftLifecycle.undone) {
          buttons.add(_compactBtn(
            key: ValueKey('action-draft-receipt-open-${d.draftId}'),
            label: d.state == ActionDraftLifecycle.partial
                ? '去处理'
                : (canJump ? '查看事项' : '查看'),
            onPressed: _busy
                ? null
                : () => _run(() async {
                      if (widget.onOpenDetail != null) {
                        await widget.onOpenDetail!(d);
                      } else if (d.items.any((e) => e.kind == ActionDraftItemKind.file)) {
                        if (context.mounted) {
                          await showDialog<void>(
                            context: context,
                            builder: (_) => ActionDraftPreviewDialog(
                              draftId: d.draftId,
                              store: _store,
                              onJumpToSource: widget.onJumpToSource,
                            ),
                          );
                        }
                      } else if (d.state == ActionDraftLifecycle.partial ||
                          d.state == ActionDraftLifecycle.reconciling) {
                        if (context.mounted) {
                          await showAndRunActionDraftPreview(
                            context,
                            draft: d,
                            store: _store,
                            onJumpToSource: widget.onJumpToSource,
                          );
                        }
                      } else if (context.mounted) {
                        _openScheduleView(d);
                      }
                    }),
          ));
        }
        if (d.hasReversibleCompleted) {
          buttons.add(_compactBtn(
            key: ValueKey('action-draft-receipt-undo-${d.draftId}'),
            label: '撤销',
            onPressed: _busy ? null : () => _run(() async { await _store.undoDraft(d.draftId); }),
          ));
        }

        return Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 2),
          child: Container(
            key: ValueKey('action-draft-receipt-${d.draftId}'),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(6),
              border: Border(left: BorderSide(color: accent, width: 2.5)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: LayoutBuilder(
                builder: (context, c) {
                  final scale = MediaQuery.textScalerOf(context).scale(13);
                  final narrow = c.maxWidth < 300 || scale > 22;
                  final titleRow = Row(
                    children: [
                      Icon(icon, size: 15, color: accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                            fontFeatures: MozeStyle.figures,
                          ),
                        ),
                      ),
                    ],
                  );
                  if (narrow) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        titleRow,
                        Wrap(spacing: 4, runSpacing: 0, children: buttons),
                        if (!canJump && d.sourceMessageId != null)
                          Text('来源已不可访问',
                              key: ValueKey('action-draft-receipt-source-gone-${d.draftId}'),
                              style: TextStyle(fontSize: 11.5, color: scheme.outline)),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: titleRow),
                      Wrap(spacing: 2, runSpacing: 0, children: buttons),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _compactBtn({
    required Key key,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return TextButton(
      key: key,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
      child: Text(label),
    );
  }
}
