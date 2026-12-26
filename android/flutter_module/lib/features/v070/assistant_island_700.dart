// Moze 0.7.0 (700) compact "now" island.
//
// The island lives in the existing work-summary / composer-hint position. It
// expands in place (never into a central assistant mega-sheet), stays one
// compact line when idle or collapsed, and returns focus to the original
// surface with Escape.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../widgets/moze_product_components.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import '../v081/delta_models_801.dart';
import '../v081/delta_panels_801.dart';
import '../v082/timefit_work_session_802.dart';
import 'island_shell_700.dart';
import 'v070_assistant_center.dart';
import 'v070_schedule_view.dart';
import 'v070_ui_common.dart';
import '../v083/action_draft_model_803.dart';
import '../v083/action_draft_session_803.dart';
import '../v083/action_draft_store_803.dart';
import '../../app/moze_error_boundary.dart';

/// In-place list used by Inbox and the attention center. It shows only real
/// local/shared source items for one workspace, opens the originating screen,
/// and can batch-mute a selected set after an explicit impact preview. A
/// cross-workspace or cross-account selection is impossible because every row
/// is scoped to [workspaceScope] before it reaches the UI.
class MozeV070TodayList extends StatefulWidget {
  const MozeV070TodayList({
    super.key,
    required this.workspaceScope,
    this.maxItems = 5,
    this.compact = true,
    this.allowBatchMute = true,
    this.onOpenAll,
    this.title,
  });

  final String workspaceScope;
  final int maxItems;
  final bool compact;
  final bool allowBatchMute;
  final VoidCallback? onOpenAll;
  final String? title;

  @override
  State<MozeV070TodayList> createState() => _MozeV070TodayListState();
}

class _MozeV070TodayListState extends State<MozeV070TodayList> {
  final _store = MozeAssistant700Store.shared;
  final _center = MozeV070AssistantCenter.shared;
  final Set<String> _selectedIds = {};
  bool _selecting = false;
  bool _muting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _center.addListener(_changed);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
  }

  @override
  void didUpdateWidget(covariant MozeV070TodayList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspaceScope != widget.workspaceScope) {
      _selectedIds.clear();
      _selecting = false;
      _error = null;
      unawaited(_store.ensureLoaded(widget.workspaceScope));
    }
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _center.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final current = _items().map((i) => i.id).toSet();
    _selectedIds.removeWhere((id) => !current.contains(id));
    if (_selectedIds.isEmpty) _selecting = false;
    setState(() {});
  }

  List<MozeTodayItem> _items() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return _center
        .todayItemsFor(
          widget.workspaceScope,
          nowMs: now,
          tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
        )
        .where((i) => i.kind != 'source' && !i.muted)
        .toList(growable: false);
  }

  Future<void> _open(MozeTodayItem item) async {
    final opener = _center.openAttentionItem;
    if (opener == null) {
      setState(() => _error = mozeV070Label(
            context,
            'This source is not wired to its original screen yet.',
            '这个来源还没有绑定到原始页面。',
          ));
      return;
    }
    try {
      await opener(item);
      if (mounted) setState(() => _error = null);
    } catch (e) {
      if (mounted) {
        setState(() => _error = mozeV070FailureText(
              context,
              e,
              mozeV070Label(context, 'Could not open this item', '无法打开这个事项'),
            ));
      }
    }
  }

  Future<void> _previewAndMute(List<MozeTodayItem> items) async {
    final chosen =
        items.where((i) => _selectedIds.contains(i.id)).toList(growable: false);
    if (chosen.isEmpty || _muting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(
          dialogContext,
          'Mute ${chosen.length} item(s) for today?',
          '今天静音这 ${chosen.length} 项？',
        )),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(mozeV070Label(
                dialogContext,
                'Only the current workspace is included. This stops today’s reminders for the selected items; task progress, permissions and confirmed schedules are unchanged.',
                '只会处理当前工作区。此操作只停止所选事项今天的提醒，不改变任务进度、授权或已确认安排。',
              )),
              const SizedBox(height: 10),
              for (final item in chosen)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• ${item.title}'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-today-batch-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(dialogContext, 'Mute today', '今天静音')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _muting = true;
      _error = null;
    });
    final now = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    var done = 0;
    String? failure;
    for (final item in chosen) {
      try {
        await _store.muteToday(
          widget.workspaceScope,
          item.id,
          true,
          nowMs: now,
          tzOffsetMinutes: tz,
        );
        done++;
      } catch (e) {
        if (!mounted) return;
        failure = mozeV070FailureText(
          context,
          e,
          mozeV070Label(context, 'Could not mute item', '无法静音事项'),
        );
        break;
      }
    }
    if (!mounted) return;
    setState(() {
      _muting = false;
      _selectedIds.clear();
      _selecting = false;
      _error = failure ??
          (done == chosen.length
              ? null
              : mozeV070Label(
                  context,
                  '$done muted; some items could not be saved',
                  '已静音 $done 项；部分事项未能保存',
                ));
    });
    if (failure == null) {
      mozeV070Report(
        context,
        mozeV070Label(
          context,
          '$done item(s) muted for today only',
          '已仅对今天静音 $done 项',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _items();
    if (all.isEmpty) return const SizedBox.shrink();
    final items = all.take(widget.maxItems).toList(growable: false);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final title = widget.title ??
        mozeV070Label(context, 'Proactive & follow-ups', '主动提醒与跟进');
    return MozeV070IslandSurface(
      key: const ValueKey('v070-today-list'),
      tone: MozeV070IslandTone.subtle,
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: Text(
                '$title · ${all.length}',
                style: theme.textTheme.labelLarge
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (widget.allowBatchMute && items.length > 1)
              TextButton(
                key: const ValueKey('v070-today-batch-toggle'),
                onPressed: _muting
                    ? null
                    : () => setState(() {
                          _selecting = !_selecting;
                          if (!_selecting) _selectedIds.clear();
                        }),
                child: Text(_selecting
                    ? mozeV070Label(context, 'Done', '完成')
                    : mozeV070Label(context, 'Select', '批量')),
              ),
            if (widget.onOpenAll != null)
              TextButton(
                key: const ValueKey('v070-today-open-all'),
                onPressed: widget.onOpenAll,
                child: Text(mozeV070Label(context, 'All', '全部')),
              ),
          ]),
          for (final item in items)
            InkWell(
              key: ValueKey('v070-today-${item.id}'),
              borderRadius: BorderRadius.circular(10),
              onTap: _selecting
                  ? () => setState(() {
                        if (!_selectedIds.remove(item.id)) {
                          _selectedIds.add(item.id);
                        }
                      })
                  : () => unawaited(_open(item)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_selecting)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Checkbox(
                            value: _selectedIds.contains(item.id),
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                _selectedIds.add(item.id);
                              } else {
                                _selectedIds.remove(item.id);
                              }
                            }),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(top: 2, right: 8),
                          child: Icon(
                            item.requiresDecision
                                ? Icons.help_outline_rounded
                                : item.irreversible
                                    ? Icons.lock_clock_outlined
                                    : item.kind == 'followup'
                                        ? Icons.fact_check_outlined
                                        : item.kind == 'delegation'
                                            ? Icons.devices_other_outlined
                                            : Icons.schedule_outlined,
                            size: 18,
                            color: item.requiresDecision
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title,
                              maxLines: widget.compact ? 1 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            if (item.kind != 'source' &&
                                item.detail.trim().isNotEmpty)
                              Text(
                                item.detail,
                                maxLines: widget.compact ? 2 : 3,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            if (item.dueAtMs != null)
                              Text(
                                mozeV070DateTimeText(item.dueAtMs!, tz),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.primary,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (!_selecting)
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Icon(Icons.chevron_right_rounded, size: 18),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _error!,
                key: const ValueKey('v070-today-error'),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          if (_selecting)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.tonal(
                  key: const ValueKey('v070-today-batch-mute'),
                  onPressed: _muting || _selectedIds.isEmpty
                      ? null
                      : () => unawaited(_previewAndMute(items)),
                  child: Text(_muting
                      ? mozeV070Label(context, 'Saving…', '正在保存…')
                      : mozeV070Label(
                          context,
                          'Mute selected (${_selectedIds.length})',
                          '静音所选（${_selectedIds.length}）',
                        )),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class MozeV070NowIsland extends StatefulWidget {
  const MozeV070NowIsland({
    super.key,
    required this.workspaceScope,
    this.nowMs,
    this.onOpenFocus,
    this.margin = EdgeInsets.zero,
    this.showWhenIdle = false,
    this.embedded = false,
  });

  final String workspaceScope;
  final int? nowMs;
  final Future<void> Function(MozeTodayItem focus)? onOpenFocus;
  final EdgeInsetsGeometry margin;
  final bool showWhenIdle;
  final bool embedded;

  @override
  State<MozeV070NowIsland> createState() => _MozeV070NowIslandState();
}

class _MozeV070NowIslandState extends State<MozeV070NowIsland> {
  final _store = MozeAssistant700Store.shared;
  final _center = MozeV070AssistantCenter.shared;
  final _islands = MozeV070IslandCoordinator.shared;
  bool _muting = false;
  bool _showFocusDetails = false;
  String? _error;
  TimeFitPauseRecord? _lastPaused;
  ActionDraft? _actionResumeDraft;
  String _islandIdFor(String scope) =>
      'now:$scope:${widget.embedded ? 'home' : 'chat'}';
  String get _islandId => _islandIdFor(widget.workspaceScope);
  bool get _expanded => _islands.isActive(_islandId);

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _center.addListener(_changed);
    _islands.addListener(_changed);
    _islands.register(_islandId);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
    mozeTimeFitProgressRevision.addListener(_onTimeFitProgressRev);
    ActionDraftStore.shared.addListener(_onActionDraftChanged);
    unawaited(_loadLastPaused());
  }

  void _onActionDraftChanged() {
    unawaited(_loadLastPaused());
  }

  void _onTimeFitProgressRev() {
    unawaited(_loadLastPaused());
  }

  Future<void> _loadLastPaused() async {
    final list = await mozeReadTimeFitPaused(widget.workspaceScope);
    await ActionDraftStore.shared.ensureLoaded();
    final ws = widget.workspaceScope;
    final nowMs = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
    ActionDraft? bestDraft;
    for (final d in ActionDraftStore.shared.forWorkspace(ws)) {
      final hasActive = d.pausedAtMs != null ||
          d.state == ActionDraftLifecycle.partial ||
          d.state == ActionDraftLifecycle.reconciling;
      if (!hasActive) continue;
      if (mozeActionDraftResumeBlock(
                d,
                currentWorkspaceId: ws,
                nowMs: nowMs,
                sourceAvailable: true,
              ) ==
              ActionResumeBlock.finished) {
        continue;
      }
      bestDraft ??= d;
    }
    if (!mounted) return;
    setState(() {
      _lastPaused = list.isEmpty ? null : list.first;
      _actionResumeDraft = bestDraft;
    });
  }

  bool get _preferActionDraftRow {
    final ad = _actionResumeDraft;
    if (ad == null) return false;
    final tp = _lastPaused;
    if (tp == null) return true;
    final adTs = ad.pausedAtMs ?? ad.updatedAtMs;
    return adTs >= tp.pausedAtMs;
  }

  Future<void> _resumeLastFromIsland() async {
    final p = _lastPaused;
    if (p == null) return;
    final candidates = _timeFitCandidates();
    TimeFitCandidate? match;
    for (final c in candidates) {
      if (c.id == p.itemId) {
        match = c;
        break;
      }
    }
    if (match != null && match.available) {
      final nowMs = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
      if (mozeTimeFitPauseIsStale(p, nowMs)) {
        if (!mounted) return;
        final staleChoice = await showDialog<String>(
          context: context,
          builder: (dctx) => AlertDialog(
            title: const Text('继续上次 · 暂停已超过 72 小时'),
            content: Text(
                '${p.title}\n当前步骤：${p.currentStep.isEmpty ? '未记录' : p.currentStep}\n剩余估时：约 ${p.remainingMinutes} 分钟\n\n暂停已超过 72 小时，请核对来源内容未变化后继续。'),
            actions: [
              TextButton(
                key: const ValueKey('timefit-island-stale-keep'),
                onPressed: () => Navigator.of(dctx).pop('keep'),
                child: const Text('保留进度稍后继续'),
              ),
              TextButton(
                key: const ValueKey('timefit-island-stale-drop'),
                onPressed: () => Navigator.of(dctx).pop('drop'),
                child: const Text('结束这条暂停记录'),
              ),
              FilledButton(
                key: const ValueKey('timefit-island-stale-open'),
                onPressed: () => Navigator.of(dctx).pop('open'),
                child: const Text('核对后接着做'),
              ),
            ],
          ),
        );
        if (!mounted || staleChoice == null) return;
        if (staleChoice == 'open') {
          await _openTimeFitCandidate(match);
        } else if (staleChoice == 'drop') {
          await mozeRemoveTimeFitPaused(widget.workspaceScope, p.itemId);
          await _loadLastPaused();
        }
        return;
      }
      await _openTimeFitCandidate(match);
      return;
    }
    if (!mounted) return;
    final reason = match == null
        ? '来源事项已删除或属于其他工作区，当前不展示其内容。'
        : '来源当前暂不可用：${match.unavailableReason ?? '离线或权限变化'}';
    final choice = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('继续上次 · 暂不可直接开始'),
        content: Text('${p.title}\n\n$reason'),
        actions: [
          if (match != null)
            TextButton(
              onPressed: () => Navigator.of(dctx).pop('open'),
              child: const Text('仍尝试打开来源'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dctx).pop('keep'),
            child: const Text('保留进度稍后继续'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dctx).pop('drop'),
            child: const Text('结束这条暂停记录'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'open' && match != null) {
      await _openTimeFitCandidate(match);
    } else if (choice == 'drop') {
      await mozeRemoveTimeFitPaused(widget.workspaceScope, p.itemId);
      await _loadLastPaused();
    }
  }

  Widget _resumeLastBanner(BuildContext context) {
    final p = _lastPaused!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      key: const ValueKey('now-island-resume-last'),
      onTap: _resumeLastFromIsland,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(children: [
          Icon(Icons.play_arrow_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '继续上次 · ${p.title}${p.currentStep.isNotEmpty ? '（${p.currentStep}）' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text('直达',
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ]),
      ),
    );
  }

  Widget _actionDraftResumeRow(BuildContext context) {
    final d = _actionResumeDraft!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final nowMs = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final block = mozeActionDraftResumeBlock(
      d,
      currentWorkspaceId: widget.workspaceScope,
      nowMs: nowMs,
      sourceAvailable: true,
    );
    final canResume = block == null;
    final titleText = canResume
        ? '继续：${d.title} · 第 ${d.currentStepIndex + 1}/${d.stepCount} 步'
        : '${d.title} · ${actionDraftResumeBlockLabel(block)}';
    Future<void> openSession() async {
      await Navigator.of(context).push(MozePageRoute<void>(
        builder: (_) => ActionDraftSessionPage(
          draftId: d.draftId,
          store: ActionDraftStore.shared,
        ),
      ));
      if (mounted) await _loadLastPaused();
    }

    return Padding(
      key: const ValueKey('now-island-action-draft-resume'),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Icon(canResume ? Icons.play_arrow_rounded : Icons.info_outline,
                size: 17, color: canResume ? scheme.primary : scheme.tertiary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                titleText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: canResume ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ]),
          const SizedBox(height: 2),
          Wrap(
            spacing: 4,
            runSpacing: 0,
            alignment: WrapAlignment.end,
            children: [
              if (canResume)
                TextButton(
                  key: const ValueKey('now-island-action-draft-continue'),
                  onPressed: openSession,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('接着做', style: TextStyle(fontSize: 12)),
                )
              else ...[
                TextButton(
                  key: const ValueKey('now-island-action-draft-view'),
                  onPressed: openSession,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('查看当时进度', style: TextStyle(fontSize: 12)),
                ),
                TextButton(
                  key: const ValueKey('now-island-action-draft-drop'),
                  onPressed: () async {
                    await ActionDraftStore.shared.abandonPause(d.draftId);
                    if (mounted) await _loadLastPaused();
                  },
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text('放弃',
                      style: TextStyle(fontSize: 12, color: scheme.outline)),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _primaryResumeSlot(BuildContext context) {
    if (_preferActionDraftRow) return _actionDraftResumeRow(context);
    return _resumeLastBanner(context);
  }

  bool get _hasAnyResume => _actionResumeDraft != null || _lastPaused != null;

  @override
  void didUpdateWidget(covariant MozeV070NowIsland oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspaceScope != widget.workspaceScope ||
        oldWidget.embedded != widget.embedded) {
      _islands.unregister(
          'now:${oldWidget.workspaceScope}:${oldWidget.embedded ? 'home' : 'chat'}');
      _islands.register(_islandId);
      _error = null;
      _showFocusDetails = false;
      unawaited(_store.ensureLoaded(widget.workspaceScope));
      unawaited(_loadLastPaused());
    }
  }

  @override
  void dispose() {
    ActionDraftStore.shared.removeListener(_onActionDraftChanged);
    _store.removeListener(_changed);
    _center.removeListener(_changed);
    _islands.removeListener(_changed);
    _islands.unregister(_islandId);
    mozeTimeFitProgressRevision.removeListener(_onTimeFitProgressRev);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final focus = _focus();
    if (focus == null && _expanded) {
      _islands.close(_islandId);
      return;
    }
    setState(() {});
  }

  MozeTodayItem? _focus() {
    final now = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    return _center.focusFor(widget.workspaceScope,
        nowMs: now, tzOffsetMinutes: tz);
  }

  Future<void> _mute(MozeTodayItem focus) async {
    if (_muting) return;
    setState(() {
      _muting = true;
      _error = null;
    });
    try {
      final now = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final tz = DateTime.now().timeZoneOffset.inMinutes;
      await _store.muteToday(
        widget.workspaceScope,
        focus.id,
        true,
        nowMs: now,
        tzOffsetMinutes: tz,
      );
      if (mounted) {
        setState(() {
          _muting = false;
        });
        _islands.close(_islandId);
        mozeV070Report(
          context,
          mozeV070Label(context, 'Muted for today only', '仅今天不再提醒这件事'),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _muting = false;
          _error = mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not mute this item', '无法静音这项提醒'),
          );
        });
      }
    }
  }

  final Map<String, MozeTodayItem> _timeFitTodayMap = <String, MozeTodayItem>{};

  int? _timeFitEstimateFromText(String text) {
    final halfHour = RegExp(r'半小时').firstMatch(text);
    if (halfHour != null) return 30;
    final hour = RegExp(r'(\d{1,2}(?:\.\d+)?)\s*小时').firstMatch(text);
    if (hour != null) {
      final v = double.tryParse(hour.group(1) ?? '');
      if (v != null && v > 0 && v <= 12) return (v * 60).round();
    }
    final min = RegExp(r'(\d{1,3})\s*(?:分钟|min\b)', caseSensitive: false)
        .firstMatch(text);
    if (min != null) {
      final v = int.tryParse(min.group(1) ?? '');
      if (v != null && v > 0 && v <= 600) return v;
    }
    return null;
  }

  List<TimeFitCandidate> _timeFitCandidates() {
    final ws = widget.workspaceScope;
    final now = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    _timeFitTodayMap.clear();
    final out = <TimeFitCandidate>[];
    final seen = <String>{};

    for (final it
        in _center.todayItemsFor(ws, nowMs: now, tzOffsetMinutes: tz)) {
      if (it.muted) continue;
      final todoRef = it.actionKind == 'todo' ? (it.actionRef ?? '') : '';
      final candId = todoRef.isNotEmpty ? todoRef : it.id;
      if (candId.isEmpty || !seen.add(candId)) continue;
      _timeFitTodayMap[candId] = it;
      final avail = it.unavailableSources.isEmpty || it.fromLocalState;
      out.add(TimeFitCandidate(
        id: candId,
        title: it.title,
        sourceKind: todoRef.isNotEmpty ? 'todo' : 'today',
        rawKind: it.kind,
        detail: it.detail,
        dueAtMs: it.dueAtMs,
        estimateMinutes: _timeFitEstimateFromText('${it.title}\n${it.detail}'),
        available: avail,
        unavailableReason: avail
            ? null
            : mozeV070Label(
                context,
                'Source unavailable (offline or permission revoked)',
                '来源不可用（离线或权限已撤销）'),
        sourceRef: it.id,
      ));
    }
    for (final t in _store.todosFor(ws)) {
      if (!t.active || !seen.add(t.id)) continue;
      out.add(TimeFitCandidate(
        id: t.id,
        title: t.title,
        sourceKind: 'todo',
        rawKind: 'todo',
        detail: t.notes,
        dueAtMs: t.dueAtMs,
        estimateMinutes: _timeFitEstimateFromText('${t.title}\n${t.notes}'),
      ));
    }
    return out;
  }

  List<TimeFitBusyWindow> _timeFitBusy() {
    final ws = widget.workspaceScope;
    return [
      for (final e in [..._store.eventsFor(ws), ..._store.deviceEventsFor(ws)])
        if (e.status == 'active')
          TimeFitBusyWindow(
              startMs: e.startAtMs, endMs: e.endAtMs, title: e.title),
    ];
  }

  Future<void> _openTimeFitCandidate(TimeFitCandidate c) async {
    _islands.close(_islandId);
    if (c.sourceKind == 'todo') {
      await Navigator.of(context).push<String>(
        MozePageRoute<String>(
          builder: (_) => TimeFitWorkSessionPage(
            candidate: c,
            workspaceScope: widget.workspaceScope,
            nowMs: () => widget.nowMs ?? DateTime.now().millisecondsSinceEpoch,
            onCompleteCandidate: (cand) =>
                _store.completeTodo(widget.workspaceScope, cand.id),
            onOpenSource: (pageContext) {
              unawaited(Navigator.of(pageContext).push(MozePageRoute<void>(
                builder: (_) => MozeV070SchedulePage(
                  workspaceScope: widget.workspaceScope,
                  focusTodoId: c.id,
                ),
              )));
            },
          ),
        ),
      );
      if (mounted) {
        setState(() {});
        unawaited(_loadLastPaused());
      }
      return;
    }
    final orig = _timeFitTodayMap[c.id];
    if (orig != null) {
      await _open(orig);
      return;
    }
  }

  Widget _timeFitSection() {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          FifteenMinutesPanel(
            workspaceScope: widget.workspaceScope,
            nowMs: () => widget.nowMs ?? DateTime.now().millisecondsSinceEpoch,
            candidatesLoader: _timeFitCandidates,
            busyLoader: _timeFitBusy,
            onOpenCandidate: _openTimeFitCandidate,
            onCompleteCandidate: (c) => c.sourceKind == 'todo'
                ? _store.completeTodo(widget.workspaceScope, c.id)
                : Future<bool>.value(false),
            canComplete: (c) => c.sourceKind == 'todo',
          ),
        ],
      ),
    );
  }

  Future<void> _open(MozeTodayItem focus) async {
    final callback = widget.onOpenFocus ?? _center.openAttentionItem;
    if (callback == null) {
      _islands.request(_islandId);
      return;
    }
    try {
      await callback(focus);
      if (mounted) setState(() => _error = null);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = mozeV070FailureText(
            context,
            e,
            mozeV070Label(
                context, 'Open the linked item from its source', '请从原来源打开这个事项'),
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final focus = _focus();
    if (focus == null) {
      // 空闲且无暂停/可续做草案时收起；有续做时只展示一条主行动行，不叠重复入口。
      if (!widget.showWhenIdle && !_hasAnyResume) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: widget.margin,
        child: MozeV070IslandSurface(
          key: const ValueKey('v070-now-island-surface'),
          tone: MozeV070IslandTone.subtle,
          embedded: widget.embedded,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!_hasAnyResume || _expanded)
                InkWell(
                  key: const ValueKey('v070-now-idle-toggle'),
                  onTap: () => _islands.toggle(_islandId),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _hasAnyResume
                              ? mozeV070Label(
                                  context, 'Resume · more slots', '续做 · 更多空档')
                              : mozeV070Label(
                                  context,
                                  'Nothing needs attention right now',
                                  '现在没有需要处理的事项'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                      Icon(_expanded ? Icons.expand_less : Icons.expand_more,
                          size: 18),
                    ],
                  ),
                ),
              if (_hasAnyResume) _primaryResumeSlot(context),
              if (_expanded && widget.showWhenIdle) _timeFitSection(),
            ],
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compactDetail = focus.detail.trim().replaceAllMapped(
        RegExp(r'（(\d{1,2}:\d{2})\s*开始）'), (m) => ' · ${m[1]}');
    final summary = focus.title.trim().replaceAll(RegExp(r'\s+'), ' ');
    final sourceText = focus.fromLocalState
        ? mozeV070Label(context, 'Local verified state', '本机已核对状态')
        : mozeV070Label(context, 'Some sources unavailable', '部分来源不可用');
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final nowMs = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final changes = _expanded
        ? _center.changesSinceLast(
            widget.workspaceScope,
            nowMs: nowMs,
            tzOffsetMinutes: tz,
          )
        : null;
    final changeParts = <String>[
      if (changes != null && changes.added.isNotEmpty)
        mozeV070Label(context, '${changes.added.length} new',
            '新增 ${changes.added.length}'),
      if (changes != null && changes.rescheduled.isNotEmpty)
        mozeV070Label(context, '${changes.rescheduled.length} moved',
            '改期 ${changes.rescheduled.length}'),
      if (changes != null && changes.resolved.isNotEmpty)
        mozeV070Label(context, '${changes.resolved.length} resolved',
            '已解决 ${changes.resolved.length}'),
    ];
    final changeText = changeParts.isEmpty
        ? mozeV070Label(
            context, 'No change since the last check', '与上次核对相比没有变化')
        : changeParts.join(' · ');
    final lastChecked = focus.lastVerifiedAtMs == null
        ? ''
        : mozeV070Label(
            context,
            'Checked ${mozeFormatLocalTime(focus.lastVerifiedAtMs!, tz)}',
            '最后核对 ${mozeFormatLocalTime(focus.lastVerifiedAtMs!, tz)}',
          );
    return Padding(
      padding: widget.margin,
      child: MozeV070IslandSurface(
        key: const ValueKey('v070-now-island-surface'),
        padding: EdgeInsets.zero,
        tone: MozeV070IslandTone.normal,
        emphasis: _expanded && !widget.embedded,
        embedded: widget.embedded,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: _expanded,
              label: mozeV070Label(context, 'Now: $summary', '现在：$summary'),
              child: InkWell(
                key: const ValueKey('v070-now-island'),
                onTap: () => _islands.toggle(_islandId),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                        horizontal: widget.embedded ? 16 : 12, vertical: 6),
                    child: Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.11),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          mozeV070Label(context, 'NOW', '现在'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w700,
                            letterSpacing: .3,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.w600,
                            fontFeatures: MozeStyle.figures,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                    ]),
                  ),
                ),
              ),
            ),
            if (_hasAnyResume)
              Padding(
                padding: EdgeInsets.fromLTRB(
                    widget.embedded ? 16 : 12, 0, widget.embedded ? 16 : 12, 2),
                child: _primaryResumeSlot(context),
              ),
            MozeV070InlineBody(
              expanded: _expanded,
              onEscape: () => _islands.close(_islandId),
              child: Padding(
                padding: EdgeInsets.fromLTRB(widget.embedded ? 16 : 12, 0,
                    widget.embedded ? 16 : 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      focus.kind == 'source' || focus.detail.trim().isEmpty
                          ? focus.title
                          : (compactDetail.isNotEmpty
                              ? compactDetail
                              : focus.detail.trim()),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurface),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.tonalIcon(
                          key: const ValueKey('v070-now-handle'),
                          onPressed: () => unawaited(_open(focus)),
                          icon:
                              const Icon(Icons.arrow_forward_rounded, size: 17),
                          label: Text(mozeV070Label(context, 'Handle', '处理')),
                        ),
                        TextButton(
                          key: const ValueKey('v070-now-collapse'),
                          onPressed: () => _islands.close(_islandId),
                          child: Text(mozeV070Label(context, 'Collapse', '收起')),
                        ),
                        TextButton.icon(
                          key: const ValueKey('v070-now-mute'),
                          onPressed:
                              _muting ? null : () => unawaited(_mute(focus)),
                          icon: _muting
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.notifications_off_outlined,
                                  size: 16),
                          label: Text(
                              mozeV070Label(context, 'Not today', '今天别再提醒')),
                        ),
                      ],
                    ),
                    _timeFitSection(),
                    if (_error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _error!,
                        key: const ValueKey('v070-now-error'),
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.error),
                      ),
                    ],
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const ValueKey('v070-now-more-reasons'),
                        onPressed: () => setState(
                            () => _showFocusDetails = !_showFocusDetails),
                        child: Text(_showFocusDetails
                            ? mozeV070Label(context, 'Less status', '收起核对详情与变化')
                            : mozeV070Label(
                                context, 'More status & changes', '更多核对状态与变化')),
                      ),
                    ),
                    if (_showFocusDetails) ...[
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          MozeV070StatusPill(
                            label: sourceText,
                            tone: focus.fromLocalState
                                ? MozeTone.active
                                : MozeTone.attention,
                            icon: focus.fromLocalState
                                ? Icons.verified_outlined
                                : Icons.cloud_off_outlined,
                          ),
                          if (lastChecked.isNotEmpty)
                            Text(
                              lastChecked,
                              style: theme.textTheme.labelSmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                        ],
                      ),
                      if (focus.unavailableSources.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          mozeV070Label(
                            context,
                            'Unavailable: ${focus.unavailableSources.join(", ")}',
                            '暂不可用：${focus.unavailableSources.join("、")}',
                          ),
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.error),
                        ),
                      ],
                      if (changes != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          '${mozeV070Label(context, "Changes", "变化")} · $changeText',
                          key: const ValueKey('v070-now-changes'),
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
