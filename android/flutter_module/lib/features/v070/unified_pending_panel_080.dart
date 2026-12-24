import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'assistant_store_700.dart';
import 'unified_pending_080.dart';
import 'unified_snooze_080.dart';
import 'v070_ui_common.dart';

/// Visible unified pending list on the Assistant tab: four-bucket filter,
/// same-source deduplication badges, snooze presets with undo, and one-time ignore.
class MozeUnifiedPendingPanel extends StatefulWidget {
  const MozeUnifiedPendingPanel({
    required this.workspaceScope,
    this.onOpenFollowUps,
    this.onOpenSchedule,
    this.onOpenDelegation,
    super.key,
  });

  final String workspaceScope;
  final VoidCallback? onOpenFollowUps;
  final VoidCallback? onOpenSchedule;
  final VoidCallback? onOpenDelegation;

  @override
  State<MozeUnifiedPendingPanel> createState() =>
      _MozeUnifiedPendingPanelState();
}

class _MozeUnifiedPendingPanelState extends State<MozeUnifiedPendingPanel> {
  final _store = MozeAssistant700Store.shared;
  final _snooze = MozeUnifiedSnoozeStore.shared;
  MozePendingBucket? _bucket;
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _snooze.addListener(_changed);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
    unawaited(_snooze.ensureLoaded(refreshDevices: true).then((_) => _prune()));
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _snooze.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _prune() {
    if (!mounted) return;
    setState(() {});
  }

  void _open(MozeUnifiedPendingItem item) {
    if (item.sourceKinds.contains('plan')) {
      (widget.onOpenDelegation ?? () {})();
      return;
    }
    if (item.sourceKinds.contains('followup') ||
        item.sourceKinds.contains('draft')) {
      (widget.onOpenFollowUps ?? () {})();
      return;
    }
    (widget.onOpenSchedule ?? () {})();
  }

  Future<void> _snoozeWithDecision(
      MozeUnifiedPendingItem item, MozeSnoozeMode mode,
      {String? deviceId}) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final decision = mozeBuildSnoozeDecision(
      mode: mode,
      nowMs: nowMs,
      tzOffsetMinutes: tz,
      deviceId: deviceId,
    );
    if (!decision.allowed) {
      mozeV070Report(context, decision.reason, error: true);
      return;
    }
    final previous = await _snooze.snoozeItem(item, decision,
        nowMs: nowMs, workspace: widget.workspaceScope);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text('已延后：${item.title} · ${decision.reason}'),
      action: SnackBarAction(
        label: '撤销',
        onPressed: () {
          unawaited(_snooze.restorePrevious(item.key, previous));
        },
      ),
    ));
  }

  Future<void> _ignoreOnce(MozeUnifiedPendingItem item) async {
    final settings = _store.assistantSettingsFor(widget.workspaceScope);
    final current = [
      for (final e in (settings['proactiveIgnoredOnce'] as List? ?? const []))
        '$e'
    ];
    if (!current.contains(item.key)) current.add(item.key);
    await _store.updateAssistantSettings(widget.workspaceScope, {
      'proactiveIgnoredOnce': current,
    });
    if (mounted) {
      mozeV070Report(context, '已标记“这次忽略”，本次不再发出该条主动提醒（可在下方撤销）');
    }
  }

  Future<void> _clearIgnoredOnce() async {
    await _store.updateAssistantSettings(widget.workspaceScope, {
      'proactiveIgnoredOnce': <String>[],
    });
    if (mounted) mozeV070Report(context, '已撤销本次忽略标记');
  }

  Future<void> _showSnoozedSheet(int nowMs) async {
    await _snooze.ensureLoaded();
    if (!mounted) return;
    final records = _snooze.activeRecords(nowMs);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('已延后的待处理（${records.length} 项）',
                    style: Theme.of(sheetContext).textTheme.titleMedium),
                const SizedBox(height: 8),
                if (records.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('当前没有处于延后状态的事项。'),
                  )
                else
                  for (final e in records.entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${e.value['title'] ?? e.key}'),
                      subtitle: Text('${e.value['snoozeTag']}'),
                      trailing: TextButton(
                        onPressed: () async {
                          await _snooze.restorePrevious(e.key, null);
                          setSheet(() {});
                        },
                        child: const Text('撤销延后'),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final ws = widget.workspaceScope;
    final all = computeMozeUnifiedPending(
      drafts: _store.draftsFor(ws),
      cases: _store.casesFor(ws),
      plans: _store.plansFor(ws),
      events: _store.eventsFor(ws),
      nowMs: nowMs,
    );
    final active = [
      for (final item in all)
        if (!_snooze.isSnoozed(item, nowMs: nowMs)) item
    ];
    final filtered =
        _bucket == null ? active : filterMozePendingByBucket(active, _bucket!);
    final visible = _showAll ? filtered : filtered.take(5).toList();
    final snoozedCount = all.length - active.length;
    final settings = _store.assistantSettingsFor(ws);
    final ignoredOnce = [
      for (final e in (settings['proactiveIgnoredOnce'] as List? ?? const []))
        '$e'
    ];
    final scheme = Theme.of(context).colorScheme;

    return MozeV070Section(
      title: '统一待处理',
      subtitle: '同源事项合并 · 只计一次',
      trailing: snoozedCount > 0
          ? TextButton(
              onPressed: () => unawaited(_showSnoozedSheet(nowMs)),
              child: Text('已延后 $snoozedCount · 可撤销'),
            )
          : null,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: Text('全部 ${active.length}'),
                    selected: _bucket == null,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _bucket = null),
                  ),
                  for (final b in MozePendingBucket.values)
                    ChoiceChip(
                      label: Text(
                          '${mozePendingBucketLabel(b)} ${filterMozePendingByBucket(active, b).length}'),
                      selected: _bucket == b,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _bucket = b),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (visible.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    active.isEmpty ? '当前没有待处理事项' : '该分类下暂无事项',
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              for (final item in visible)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => _open(item),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      mozePendingBucketLabel(item.bucket),
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(color: scheme.primary),
                                    ),
                                    if (item.hasMultipleSources)
                                      Text(
                                        '合并 ${item.sourceKinds.length} 个来源',
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall
                                            ?.copyWith(
                                                color: scheme.onSurfaceVariant),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(item.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                            fontWeight: FontWeight.w600)),
                                Text(item.detail,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(
                                            color: scheme.onSurfaceVariant)),
                              ],
                            ),
                          ),
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: '稍后办',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                        icon: const Icon(Icons.schedule_outlined, size: 20),
                        onSelected: (v) {
                          if (v.startsWith('device:')) {
                            unawaited(_snoozeWithDecision(
                                item, MozeSnoozeMode.deviceOnline,
                                deviceId: v.substring(7)));
                          } else if (v == 'afternoon') {
                            unawaited(_snoozeWithDecision(
                                item, MozeSnoozeMode.afternoon));
                          } else if (v == 'next_open') {
                            unawaited(_snoozeWithDecision(
                                item, MozeSnoozeMode.nextOpen));
                          }
                        },
                        itemBuilder: (ctx) => [
                          const PopupMenuItem(
                              value: 'afternoon', child: Text('延后到下午')),
                          const PopupMenuItem(
                              value: 'next_open', child: Text('下次打开时恢复')),
                          for (final entry in _snooze.pairedDevices.entries)
                            PopupMenuItem(
                                value: 'device:${entry.key}',
                                child: Text('设备上线后恢复（${entry.value}）')),
                        ],
                      ),
                      IconButton(
                        tooltip: '这次忽略',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                        onPressed: ignoredOnce.contains(item.key)
                            ? null
                            : () => unawaited(_ignoreOnce(item)),
                        icon: Icon(
                          ignoredOnce.contains(item.key)
                              ? Icons.notifications_off_rounded
                              : Icons.notifications_none_rounded,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
              if (filtered.length > 5)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() => _showAll = !_showAll),
                    child: Text(
                        _showAll ? '收起列表' : '展开其余 ${filtered.length - 5} 项'),
                  ),
                ),
              if (ignoredOnce.isNotEmpty)
                Row(
                  children: [
                    Expanded(
                      child: Text('已标记“这次忽略” ${ignoredOnce.length} 项',
                          style: Theme.of(context).textTheme.labelSmall),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_clearIgnoredOnce()),
                      child: const Text('撤销本次忽略'),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// In-chat and Assistant-tab status question panel ("刚才那件事怎么样了").
class MozeStatusQueryPanel extends StatefulWidget {
  const MozeStatusQueryPanel({
    required this.workspaceScope,
    this.initialQuery,
    this.onSendToModel,
    super.key,
  });

  final String workspaceScope;
  final String? initialQuery;
  final VoidCallback? onSendToModel;

  @override
  State<MozeStatusQueryPanel> createState() => _MozeStatusQueryPanelState();
}

class _MozeStatusQueryPanelState extends State<MozeStatusQueryPanel> {
  late final TextEditingController _ctrl;
  MozeStatusQueryAnswer? _answer;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialQuery ?? '');
    if (widget.initialQuery != null && widget.initialQuery!.trim().isNotEmpty) {
      _run(widget.initialQuery!);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _run(String query) {
    final store = MozeAssistant700Store.shared;
    setState(() {
      _answer = answerMozeStatusQuery(
        query: query,
        cases: store.casesFor(widget.workspaceScope),
        plans: store.plansFor(widget.workspaceScope),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final answer = _answer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  decoration: const InputDecoration(
                    labelText: '问进展',
                    hintText: '例如：刚才那件事怎么样了？',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: _run,
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '查询最新可验证状态',
                onPressed: () => _run(_ctrl.text),
                icon: const Icon(Icons.search_rounded),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              label: const Text('刚才那件事怎么样了？'),
              onPressed: () {
                _ctrl.text = '刚才那件事怎么样了';
                _run(_ctrl.text);
              },
            ),
          ),
          if (answer != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(answer.message,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w600)),
                  if (answer.source != null && answer.source!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('来源：${answer.source}',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                  if (answer.blocker != null) ...[
                    const SizedBox(height: 4),
                    Text('阻塞原因：${answer.blocker}',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                  if (answer.ambiguous && answer.candidates.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final c in answer.candidates)
                          ActionChip(
                            label: Text(c, overflow: TextOverflow.ellipsis),
                            onPressed: () {
                              _ctrl.text = c;
                              _run(c);
                            },
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (widget.onSendToModel != null) ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: widget.onSendToModel,
                child: const Text('仍然发给模型回答'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
