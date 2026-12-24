import 'package:material_ui/material_ui.dart';

import '../v070/action_schedule_700.dart';

/// 选段直接变待办（802 K3.2 第三批 ①）：
/// 选段菜单「安排」→ 用既有解析器生成可修改草案 → 时间含糊保留「待定」→
/// 记录来源并在本地待办 notes 持久化来源指纹（重启后仍能识别同来源）→
/// 确认后写入既有 MozeAssistant700Store.upsertTodo（绝不自动发信）。

String mozeSelectionSourceKey({
  required String workspace,
  String? threadId,
  String? messageId,
  int? rangeStart,
  required String excerpt,
}) {
  final raw =
      '$workspace|${threadId ?? ''}|${messageId ?? ''}|${rangeStart ?? -1}|$excerpt';
  return '${raw.length}_${raw.hashCode.abs().toRadixString(16)}';
}

String mozeSelectionTodoSourceTag(String sourceKey) => '[moze-src:$sourceKey]';

MozeLocalTodo? mozeFindTodoBySourceKey(
  Iterable<MozeLocalTodo> todos,
  String sourceKey,
) {
  final tag = mozeSelectionTodoSourceTag(sourceKey);
  for (final t in todos) {
    if (t.active && t.notes.contains(tag)) return t;
  }
  return null;
}

class MozeSelectionTodoDraft {
  MozeSelectionTodoDraft({
    required this.workspaceScope,
    required this.excerpt,
    required this.sourceKey,
    required this.actionDraft,
    this.threadId,
    this.messageId,
    this.rangeStart,
    this.rangeEnd,
  });

  final String workspaceScope;
  final String excerpt;
  final String sourceKey;
  final String? threadId;
  final String? messageId;
  final int? rangeStart;
  final int? rangeEnd;
  final MozeActionDraft actionDraft;

  /// 只有解析出了明确时钟时刻才视为明确时间；「周五前」「下周」等日期级或含糊表述保留待定。
  bool get hasExplicitClock =>
      actionDraft.startAtMs != null &&
      RegExp(r'(\d{1,2}\s*[:：]\s*\d{2}|\d{1,2}\s*点)').hasMatch(excerpt);

  int? get parsedReferenceMs =>
      actionDraft.startAtMs ?? actionDraft.deadlineAtMs;
}

MozeSelectionTodoDraft mozeBuildSelectionTodoDraft({
  required String excerpt,
  required String workspaceScope,
  required int nowMs,
  required int tzOffsetMinutes,
  String? threadId,
  String? messageId,
  int? rangeStart,
  int? rangeEnd,
}) {
  final clean = excerpt.trim();
  final parsed = mozeParseActionDraftSegment(
        clean,
        workspace: workspaceScope,
        receivedAtMs: nowMs,
        tzOffsetMinutes: tzOffsetMinutes,
        id: 'sel_${nowMs}_${clean.hashCode.abs()}',
      ) ??
      MozeActionDraft(
        id: 'sel_${nowMs}_${clean.hashCode.abs()}',
        workspace: workspaceScope,
        rawText: clean,
        receivedAtMs: nowMs,
        tzOffsetMinutes: tzOffsetMinutes,
        title: clean,
      );
  // 强制禁自动外发；kind 默认 schedule 不影响 todo 落地，仅取 title/start/deadline 字段。
  final safeDraft = parsed.copyWith(forbidAutoSend: true, confirmed: false);
  return MozeSelectionTodoDraft(
    workspaceScope: workspaceScope,
    excerpt: clean,
    sourceKey: mozeSelectionSourceKey(
      workspace: workspaceScope,
      threadId: threadId,
      messageId: messageId,
      rangeStart: rangeStart,
      excerpt: clean,
    ),
    actionDraft: safeDraft,
    threadId: threadId,
    messageId: messageId,
    rangeStart: rangeStart,
    rangeEnd: rangeEnd,
  );
}

class MozeSelectionTodoDialog extends StatefulWidget {
  const MozeSelectionTodoDialog({
    super.key,
    required this.draft,
    required this.nowMs,
    this.existingTodo,
    required this.onConfirm,
    this.onOpenExisting,
    this.onJumpToSource,
    this.onCreated,
  });

  final MozeSelectionTodoDraft draft;
  final int nowMs;
  final MozeLocalTodo? existingTodo;

  /// 宿主负责把返回的 [MozeLocalTodo] 通过 upsertTodo 持久化（支持外部包覆 setState）。
  final Future<void> Function(MozeLocalTodo todo) onConfirm;

  /// 写入成功后回传实际创建的待办（供宿主展示“查看事项”和“撤销”回执）。
  final void Function(MozeLocalTodo todo)? onCreated;
  final Future<void> Function(MozeLocalTodo existing)? onOpenExisting;

  /// 返回 true 表示成功跳转原消息；false 表示原消息已删除/撤权或跨工作区不可达。
  final Future<bool> Function()? onJumpToSource;

  @override
  State<MozeSelectionTodoDialog> createState() =>
      _MozeSelectionTodoDialogState();
}

class _MozeSelectionTodoDialogState extends State<MozeSelectionTodoDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _dueCtrl;
  int? _dueMs;
  bool _sourceUnavailable = false;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    final a = widget.draft.actionDraft;
    _titleCtrl = TextEditingController(
        text: a.title.trim().isEmpty ? widget.draft.excerpt : a.title.trim());
    _dueMs = widget.draft.hasExplicitClock ? a.startAtMs : null;
    _dueCtrl = TextEditingController(text: _fmtClock(_dueMs));
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _dueCtrl.dispose();
    super.dispose();
  }

  String _fmtClock(int? ms) {
    if (ms == null) return '待定';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  String _fmtFull(int? ms) {
    if (ms == null) return '待定（不猜具体时间）';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.month}/${dt.day} ${_fmtClock(ms)}';
  }

  int? _applyDueInput(String raw) {
    final t = raw.trim();
    if (t.isEmpty || t == '待定') return null;
    final m = RegExp(
            r'(?:(\d{1,2})[\/-](\d{1,2})\s*)?(\d{1,2})\s*[:：点时]\s*(\d{1,2})?')
        .firstMatch(t);
    if (m == null) return null;
    final h = int.tryParse(m.group(3)!) ?? -1;
    final mi = int.tryParse(m.group(4) ?? '0') ?? 0;
    if (h < 0 || h > 23 || mi < 0 || mi > 59) return null;
    final baseMs = _dueMs ?? widget.draft.actionDraft.startAtMs ?? widget.nowMs;
    final b = DateTime.fromMillisecondsSinceEpoch(baseMs);
    final month =
        m.group(1) != null ? int.tryParse(m.group(1)!) ?? b.month : b.month;
    final day = m.group(2) != null ? int.tryParse(m.group(2)!) ?? b.day : b.day;
    return DateTime(b.year, month, day, h, mi).millisecondsSinceEpoch;
  }

  Future<void> _jumpSource() async {
    final cb = widget.onJumpToSource;
    if (cb == null) {
      setState(() => _sourceUnavailable = true);
      return;
    }
    final ok = await cb();
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() => _sourceUnavailable = true);
    }
  }

  Future<void> _confirm() async {
    if (_busy) return;
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) return;
    setState(() => _busy = true);
    final now = widget.nowMs;
    final tag = mozeSelectionTodoSourceTag(widget.draft.sourceKey);
    final todo = MozeLocalTodo(
      id: 'todo_sel_${now}_${widget.draft.sourceKey.hashCode.abs()}',
      workspace: widget.draft.workspaceScope,
      title: title,
      createdAtMs: now,
      notes: '来源摘录：「${widget.draft.excerpt}」 $tag',
      dueAtMs: _dueMs,
      sourceEventId: widget.draft.messageId,
      status: 'active',
    );
    try {
      await widget.onConfirm(todo);
      widget.onCreated?.call(todo);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = '写入待处理失败：$e（未自动重试发送）';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final refMs = widget.draft.parsedReferenceMs;
    final existing = widget.existingTodo;
    return AlertDialog(
      title: const Text('把选段安排为待办'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 540),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (existing != null) ...[
                Container(
                  key: const ValueKey('selection-todo-existing-banner'),
                  padding: const EdgeInsets.all(10),
                  color: scheme.tertiaryContainer.withValues(alpha: 0.45),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('同来源已有待办：${existing.title}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      const Text('可以打开已有事项继续处理，或点击下方「确认另建一条」主动新建（不会覆盖原有事项）。',
                          style: TextStyle(fontSize: 12)),
                      const SizedBox(height: 6),
                      TextButton(
                        key: const ValueKey('selection-todo-open-existing'),
                        onPressed: () async {
                          final cb = widget.onOpenExisting;
                          Navigator.of(context).pop(true);
                          if (cb != null) await cb(existing);
                        },
                        child: const Text('打开已有事项'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                key: const ValueKey('selection-todo-title'),
                controller: _titleCtrl,
                decoration: const InputDecoration(
                    labelText: '待办事项', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: Text(
                    _dueMs == null
                        ? (refMs != null
                            ? '时间：待定（解析参考为 ${_fmtFull(refMs)}，不替你确定）'
                            : '时间：待定（未识别到明确时刻，不猜）')
                        : '时间：${_fmtFull(_dueMs)}',
                    key: const ValueKey('selection-todo-time-label'),
                    style: TextStyle(
                        fontSize: 12.5,
                        color:
                            _dueMs == null ? scheme.tertiary : scheme.primary),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 4, children: [
                if (refMs != null && _dueMs == null)
                  OutlinedButton(
                    key: const ValueKey('selection-todo-use-parsed-time'),
                    onPressed: () => setState(() {
                      _dueMs = refMs;
                      _dueCtrl.text = _fmtFull(refMs);
                    }),
                    child: Text('采用参考时间 ${_fmtFull(refMs)}'),
                  ),
                if (_dueMs != null)
                  TextButton(
                    key: const ValueKey('selection-todo-clear-time'),
                    onPressed: () => setState(() {
                      _dueMs = null;
                      _dueCtrl.text = '待定';
                    }),
                    child: const Text('改回待定'),
                  ),
              ]),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('selection-todo-due-input'),
                controller: _dueCtrl,
                decoration: const InputDecoration(
                    labelText: '自定义时间（如 18:00，或填「待定」）',
                    isDense: true,
                    border: OutlineInputBorder()),
                onSubmitted: (v) => setState(() => _dueMs = _applyDueInput(v)),
                onChanged: (v) => setState(() => _dueMs = _applyDueInput(v)),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  border: Border.all(color: scheme.outlineVariant),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('来源原句：「${widget.draft.excerpt}」',
                        style: const TextStyle(fontSize: 12.5)),
                    const SizedBox(height: 4),
                    Row(children: [
                      TextButton(
                        key: const ValueKey('selection-todo-jump-source'),
                        onPressed: widget.draft.messageId == null &&
                                widget.onJumpToSource == null
                            ? null
                            : _jumpSource,
                        child: const Text('回跳来源原句'),
                      ),
                    ]),
                    if (_sourceUnavailable)
                      Text('原消息已不在当前位置或已被撤权/删除；该待办本身仍可正常编辑与处理。',
                          key: const ValueKey('selection-todo-source-gone'),
                          style: TextStyle(fontSize: 12, color: scheme.error)),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text('确认后仅加入本工作区「待处理」，不会自动发信或通知任何人。',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              if (_notice != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_notice!, style: TextStyle(color: scheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('selection-todo-confirm'),
          onPressed: _busy ? null : _confirm,
          child: Text(existing == null ? '确认加入待处理' : '确认另建一条'),
        ),
      ],
    );
  }
}
