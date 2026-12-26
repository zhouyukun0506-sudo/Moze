// Moze 0.7.0 F3/F5 proactive assistant: real source status, per-category
// reminders, quiet hours, and editable folder/task watcher rules.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../widgets/moze_product_components.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'followup_watch_700.dart';
import 'island_shell_700.dart';
import 'v070_assistant_center.dart';
import 'v070_delegation_page.dart';
import 'v070_followups_page.dart';
import 'v070_platform.dart';
import 'v070_preferences_page.dart';
import 'v070_schedule_view.dart';
import 'v070_ui_common.dart';
import 'unified_pending_panel_080.dart';
import 'personal_tools_page_080.dart';
import 'v070_watch.dart';
import '../../app/moze_error_boundary.dart';

class MozeV070AssistantPage extends StatefulWidget {
  const MozeV070AssistantPage({
    super.key,
    required this.workspaceScope,
    this.onOpenSchedule,
    this.onOpenFollowUps,
    this.onOpenPreferences,
    this.onOpenDelegation,
    this.focusRuleId,
  });

  final String workspaceScope;
  final VoidCallback? onOpenSchedule;
  final VoidCallback? onOpenFollowUps;
  final VoidCallback? onOpenPreferences;
  final VoidCallback? onOpenDelegation;
  final String? focusRuleId;

  @override
  State<MozeV070AssistantPage> createState() => _MozeV070AssistantPageState();
}

class _MozeV070AssistantPageState extends State<MozeV070AssistantPage> {
  final _store = MozeAssistant700Store.shared;
  final _center = MozeV070AssistantCenter.shared;
  final _watch = MozeV070WatchController.shared;
  Map<String, Object?> _permission = const {};
  String? _permissionError;
  int _watchSeq = 0;
  String? _busyRuleId;
  final GlobalKey _focusRuleKey = GlobalKey();
  bool _focusRuleScheduled = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _center.addListener(_changed);
    _watch.addListener(_changed);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
    unawaited(_refreshPermission());
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _center.removeListener(_changed);
    _watch.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _scheduleRuleReveal() {
    if (_focusRuleScheduled || widget.focusRuleId == null || !mounted) {
      return;
    }
    final present = _store
        .rulesFor(widget.workspaceScope)
        .any((r) => r.id == widget.focusRuleId);
    if (!present) return;
    _focusRuleScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _focusRuleKey.currentContext;
      if (target == null) {
        _focusRuleScheduled = false;
        return;
      }
      unawaited(Scrollable.ensureVisible(
        target,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: 0.18,
      ));
    });
  }

  Future<void> _refreshPermission() async {
    try {
      final res = await MozeV070Native.instance.reminderPermission();
      if (!mounted) return;
      setState(() {
        _permission = res;
        _permissionError = null;
      });
    } catch (e) {
      if (mounted) setState(() => _permissionError = '$e');
    }
  }

  Future<void> _requestPermission() async {
    try {
      final res =
          await MozeV070Native.instance.reminderPermission(request: true);
      if (!mounted) return;
      setState(() {
        _permission = res;
        _permissionError = null;
      });
      await _center.syncReminders(widget.workspaceScope, throwOnFailure: true);
    } catch (e) {
      if (mounted) {
        setState(() => _permissionError = mozeV070Label(
            context, 'Could not request notification access', '无法请求通知权限'));
      }
    }
  }

  Future<void> _updateSettings(Map<String, Object?> patch) async {
    try {
      await _store.updateAssistantSettings(widget.workspaceScope, patch);
      await _center.syncReminders(widget.workspaceScope, throwOnFailure: true);
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(
                context, 'Could not save assistant settings', '无法保存主动助手设置'),
          ),
          error: true,
        );
      }
    }
  }

  MozePreference? get _quietPref => _store
      .prefsFor(widget.workspaceScope)
      .where((p) =>
          p.kind == MozePrefKind.quietHours &&
          p.scope == MozePrefScope.global &&
          p.active)
      .firstOrNull;

  Future<void> _setQuietHours(bool enabled, int start, int end) async {
    try {
      final existing = _store
          .prefsFor(widget.workspaceScope)
          .where((p) =>
              p.kind == MozePrefKind.quietHours &&
              p.scope == MozePrefScope.global)
          .firstOrNull;
      final now = DateTime.now().millisecondsSinceEpoch;
      final pref = MozePreference(
        id: existing?.id ?? 'pref_quiet_global',
        kind: MozePrefKind.quietHours,
        scope: MozePrefScope.global,
        source: MozePrefSource.explicit,
        value: {'startHour': start, 'endHour': end},
        createdAtMs: existing?.createdAtMs ?? now,
        workspace: widget.workspaceScope,
        status: enabled ? 'active' : 'disabled',
        label: mozeV070Label(context, 'Quiet hours', '安静时段'),
        sourceRef:
            mozeV070Label(context, 'Active assistant settings', '主动助手设置'),
      );
      await _store.upsertPreference(widget.workspaceScope, pref);
      await _store.updateAssistantSettings(widget.workspaceScope, {
        'quietStartHour': -1,
        'quietEndHour': -1,
      });
      await _center.syncReminders(widget.workspaceScope, throwOnFailure: true);
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not save quiet hours', '无法保存安静时段'),
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _toggleRule(MozeWatchRule rule, bool paused) async {
    if (_busyRuleId != null) return;
    setState(() => _busyRuleId = rule.id);
    try {
      final updated =
          rule.copyWith(paused: paused ? true : false, enabled: true);
      await _store.upsertRule(
        widget.workspaceScope,
        updated,
      );
      if (!paused && updated.lastSnapshot == null) {
        await _watch.checkRule(
          widget.workspaceScope,
          updated,
          establishBaseline: true,
        );
      } else if (paused) {
        await _watch.cancelRuleAlerts(widget.workspaceScope, rule.id);
      }
      await _center.syncReminders(widget.workspaceScope, throwOnFailure: true);
      if (mounted) {
        mozeV070Report(
          context,
          paused
              ? mozeV070Label(context, 'Rule paused', '规则已暂停')
              : mozeV070Label(context, 'Rule resumed', '规则已恢复'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not update rule', '无法更新规则'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyRuleId = null);
    }
  }

  Future<void> _openWatchOriginal(
    MozeWatchRule rule,
    MozeWatchFileChange change,
  ) async {
    try {
      final res = await _watch.openOriginal(rule, change);
      if (!mounted) return;
      if (res['ok'] != true) {
        throw StateError(
          (res['error'] as String?) ??
              mozeV070Label(context, 'Could not open original', '无法打开原件'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not open original', '无法打开原件'),
          ),
          error: true,
        );
      }
    }
  }

  String _diffValue(String value) =>
      value.trim().isEmpty ? mozeV070Label(context, '(empty)', '（空）') : value;

  Future<void> _checkRule(MozeWatchRule rule, {required bool dryRun}) async {
    if (_busyRuleId != null || _watch.busy) return;
    setState(() => _busyRuleId = rule.id);
    try {
      final res = await _watch.checkRule(
        widget.workspaceScope,
        rule,
        dryRun: dryRun,
      );
      if (mounted) {
        if (dryRun) {
          final notes = res?.notes ?? const <String>[];
          _showCheckResult(
            context,
            mozeV070Label(
                context,
                'Dry run · zero writes / notifications / model calls',
                '试算 · 零写入、零通知、零模型调用'),
            notes,
          );
        } else {
          await _center.syncReminders(widget.workspaceScope,
              throwOnFailure: true);
          if (mounted) {
            final rec = _watch.lastCheckFor(rule.id);
            final notes = <String>[
              ...?res?.notes,
              if (rec?.error != null) rec!.error!,
            ];
            _showCheckResult(
              context,
              mozeV070Label(
                context,
                res == null
                    ? 'Check did not complete'
                    : res.notifications.isEmpty
                        ? 'Checked · no notification sent'
                        : 'Checked · ${res.notifications.length} local notification(s)',
                res == null
                    ? '检查未完成'
                    : res.notifications.isEmpty
                        ? '已检查 · 未发送通知'
                        : '已检查 · 生成 ${res.notifications.length} 条本地通知',
              ),
              notes,
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not check the rule', '无法检查规则'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyRuleId = null);
    }
  }

  void _showCheckResult(
      BuildContext context, String title, List<String> notes) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            child: Text(
              notes.isEmpty
                  ? mozeV070Label(
                      context, 'No extra details were recorded.', '没有额外记录。')
                  : notes.join('\n'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(mozeV070Label(context, 'Close', '关闭')),
          ),
        ],
      ),
    );
  }

  Future<void> _editRule([MozeWatchRule? existing]) async {
    final rule = await showModalBottomSheet<MozeWatchRule>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            0, 0, 0, MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: _WatchRuleEditorSheet(
          workspace: widget.workspaceScope,
          existing: existing,
          newId:
              'watch_${DateTime.now().microsecondsSinceEpoch}_${++_watchSeq}',
        ),
      ),
    );
    if (!mounted || rule == null) return;
    try {
      if (existing != null) {
        // Editing a rule's source, condition or action invalidates any queued
        // notification from the old definition.
        await _watch.cancelRuleAlerts(widget.workspaceScope, existing.id);
      }
      await _store.upsertRule(widget.workspaceScope, rule);
      if (rule.lastSnapshot == null) {
        // Establish a real baseline so existing files/tasks are not reported
        // as newly changed the first time this rule runs.
        await _watch.checkRule(
          widget.workspaceScope,
          rule,
          establishBaseline: true,
        );
      }
      await _center.syncReminders(widget.workspaceScope, throwOnFailure: true);
      if (mounted) {
        mozeV070Report(
          context,
          existing == null
              ? mozeV070Label(context, 'Watch rule saved', '监控规则已保存')
              : mozeV070Label(context, 'Watch rule updated', '监控规则已更新'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not save rule', '无法保存规则'),
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _deleteRule(MozeWatchRule rule) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(context, 'Delete watch rule?', '删除监控规则？')),
        content: Text(mozeV070Label(
          context,
          'Its local reminders stop immediately. No files or tasks are changed.',
          '对应本地提醒会立即停止；不会修改任何文件或任务。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-watch-delete-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Delete rule', '删除规则')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _store.removeRule(widget.workspaceScope, rule.id);
      await _watch.cancelRuleAlerts(widget.workspaceScope, rule.id);
      await _center.syncReminders(widget.workspaceScope, throwOnFailure: true);
      if (mounted) {
        mozeV070Report(
            context, mozeV070Label(context, 'Rule deleted', '规则已删除'));
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not delete rule', '无法删除规则'),
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _addProjectException(BuildContext ctx) async {
    final ctrl = TextEditingController();
    final result = await showDialog<(String, bool)>(
      context: ctx,
      builder: (d) => AlertDialog(
        title: const Text('添加主动提醒项目例外'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: '项目 ID 或项目名称', hintText: '例如：project-2026-annual'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
          TextButton(
            onPressed: () {
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.pop(d, (v, false));
            },
            child: const Text('加入静默'),
          ),
          FilledButton(
            onPressed: () {
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.pop(d, (v, true));
            },
            child: const Text('豁免上限'),
          ),
        ],
      ),
    );
    if (result == null) return;
    final settings = _store.assistantSettingsFor(widget.workspaceScope);
    if (result.$2) {
      final list = {for (final e in (settings['proactiveExemptProjects'] as List? ?? const [])) '$e', result.$1};
      await _updateSettings({'proactiveExemptProjects': list.toList()});
    } else {
      final list = {for (final e in (settings['proactiveMutedProjects'] as List? ?? const [])) '$e', result.$1};
      await _updateSettings({'proactiveMutedProjects': list.toList()});
    }
  }

  void _openSchedule() {
    final callback = widget.onOpenSchedule;
    if (callback != null) {
      callback();
      return;
    }
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070SchedulePage(
        workspaceScope: widget.workspaceScope,
      ),
    )));
  }

  void _openFollowUps() {
    final callback = widget.onOpenFollowUps;
    if (callback != null) {
      callback();
      return;
    }
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070FollowUpsPage(
        workspaceScope: widget.workspaceScope,
      ),
    )));
  }

  void _openPreferences() {
    final callback = widget.onOpenPreferences;
    if (callback != null) {
      callback();
      return;
    }
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070PreferencesPage(
        workspaceScope: widget.workspaceScope,
        onOpenSchedule: _openSchedule,
      ),
    )));
  }

  void _openDelegation() {
    final callback = widget.onOpenDelegation;
    if (callback != null) {
      callback();
      return;
    }
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070DelegationPage(
        workspaceScope: widget.workspaceScope,
      ),
    )));
  }

  Future<void> _showChanges() async {
    final diff = _center.changesSinceLast(widget.workspaceScope);
    final scheme = Theme.of(context).colorScheme;
    final risks = <MozeTodayItem>[
      ...diff.rescheduled,
      ..._center
          .todayItemsFor(widget.workspaceScope)
          .where((i) => i.kind == 'source'),
    ];
    final nextSteps = _center
        .todayItemsFor(widget.workspaceScope)
        .where((i) => i.kind != 'source' && !i.muted)
        .take(3)
        .toList();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            Text('每日简报 · 变化与下一步',
                style: Theme.of(sheetContext).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('只列新增、风险与建议下一步；免打扰期间低优先级提醒合并延后。点任意一项回原文。',
                style: Theme.of(sheetContext)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
            _briefingSectionTitle(sheetContext, '新增 · ${diff.added.length}'),
            for (final item in diff.added.take(5)) _briefingRow(sheetContext, item),
            if (diff.added.isEmpty)
              _briefingEmpty('自上次查看以来没有新增事项'),
            _briefingSectionTitle(sheetContext, '风险 · ${risks.length}'),
            for (final item in risks.take(6)) _briefingRow(sheetContext, item),
            if (risks.isEmpty) _briefingEmpty('暂未发现改期冲突或不可用来源风险'),
            _briefingSectionTitle(sheetContext, '建议下一步 · ${nextSteps.length}'),
            for (final item in nextSteps) _briefingRow(sheetContext, item),
            if (nextSteps.isEmpty) _briefingEmpty('当前无需跟进的新步骤'),
          ],
        ),
      ),
    );
  }

  Future<void> _openItem(MozeTodayItem item) async {
    final opener = _center.openAttentionItem;
    if (opener != null) {
      await opener(item);
      return;
    }
    switch (item.actionKind) {
      case 'event':
      case 'reminder':
      case 'todo':
        _openSchedule();
      case 'case':
        _openFollowUps();
      case 'plan':
        _openDelegation();
      default:
        await _showChanges();
    }
  }

  Widget _briefingSectionTitle(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 4),
        child: Text(title,
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(fontWeight: FontWeight.w700)),
      );

  Widget _briefingEmpty(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(text, style: Theme.of(context).textTheme.bodySmall),
      );

  Widget _briefingRow(BuildContext sheetContext, MozeTodayItem item) {
    return InkWell(
      onTap: () {
        Navigator.pop(sheetContext);
        unawaited(_openItem(item));
      },
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title,
                      style: Theme.of(sheetContext).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600)),
                  if (item.detail.isNotEmpty)
                    Text(item.detail,
                        style: Theme.of(sheetContext).textTheme.bodySmall),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _todayRow(MozeTodayItem item, ColorScheme scheme) {
    final unavailable = item.kind == 'source';
    final text = Theme.of(context).textTheme;
    final title = unavailable && item.unavailableSources.isNotEmpty
        ? item.unavailableSources.join(' · ')
        : item.title;
    final verified = item.lastVerifiedAtMs;
    final time = verified == null
        ? ''
        : mozeFormatLocalTime(
            verified, DateTime.now().timeZoneOffset.inMinutes);
    final detail = unavailable
        ? (time.isEmpty
            ? ''
            : mozeV070Label(context, 'Checked $time', '$time 核对'))
        : item.detail;
    if (unavailable) {
      return InkWell(
        key: ValueKey('v070-assistant-item-${item.id}'),
        onTap: () => unawaited(_openItem(item)),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
          child: Row(children: [
            Icon(Icons.info_outline_rounded,
                size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            if (detail.isNotEmpty &&
                MediaQuery.textScalerOf(context).scale(12) < 17) ...[
              const SizedBox(width: 8),
              Text(
                detail,
                style: text.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontFeatures: MozeStyle.figures,
                ),
              ),
            ],
            const SizedBox(width: 2),
            Icon(Icons.chevron_right_rounded,
                size: 17, color: scheme.onSurfaceVariant),
          ]),
        ),
      );
    }
    return InkWell(
        key: ValueKey('v070-assistant-item-${item.id}'),
        onTap: () => unawaited(_openItem(item)),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                    switch (item.kind) {
                      'departure' ||
                      'depart' =>
                        Icons.directions_walk_rounded,
                      'schedule' => Icons.event_outlined,
                      'followup' => Icons.mark_chat_unread_outlined,
                      _ => Icons.notifications_none_rounded,
                    },
                    color: scheme.primary,
                    size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(title,
                        style: text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontFeatures: MozeStyle.figures,
                          color: scheme.onSurface,
                        )),
                    if (detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(detail,
                          style: text.bodySmall?.copyWith(
                            height: 1.4,
                            fontFeatures: MozeStyle.figures,
                            color: scheme.onSurfaceVariant,
                          )),
                    ],
                  ])),
              if (item.requiresDecision || item.irreversible) ...[
                const SizedBox(width: 6),
                MozeV070StatusPill(
                  label: item.irreversible
                      ? mozeV070Label(context, 'Check', '需确认')
                      : mozeV070Label(context, 'Action', '待处理'),
                  tone: MozeTone.attention,
                ),
              ],
              const SizedBox(width: 4),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.chevron_right_rounded,
                    size: 19, color: scheme.onSurfaceVariant),
              ),
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final settings = _store.assistantSettingsFor(widget.workspaceScope);
    final rules = _store.rulesFor(widget.workspaceScope);
    _scheduleRuleReveal();
    final quiet = _quietPref;
    final quietValue = quiet?.value;
    final quietHours =
        quietValue is Map ? quietValue : const <Object?, Object?>{};
    final quietStart = quietHours['startHour'] is num
        ? (quietHours['startHour'] as num).toInt()
        : (settings['quietStartHour'] is num
            ? (settings['quietStartHour'] as num).toInt()
            : -1);
    final quietEnd = quietHours['endHour'] is num
        ? (quietHours['endHour'] as num).toInt()
        : (settings['quietEndHour'] is num
            ? (settings['quietEndHour'] as num).toInt()
            : -1);
    final quietEnabled = quietStart >= 0 && quietEnd >= 0;
    final items = _center.todayItemsFor(widget.workspaceScope);
    final unsupported = <String>[];
    if (_permission['granted'] != true && _permissionError == null) {
      unsupported.add(mozeV070Label(context, 'System notifications', '系统通知'));
    }
    final sourceSummary = _store.loadStateOf(widget.workspaceScope);
    final changes = _center.changesSinceLast(widget.workspaceScope);
    final changeCount = changes.added.length +
        changes.rescheduled.length +
        changes.resolved.length;
    final scheme = Theme.of(context).colorScheme;
    return MozeV070PageScaffold(
      title: mozeV070Label(context, 'Proactive assistant', '主动助手'),
      child: ListView(
        padding: const EdgeInsets.only(bottom: 30),
        children: [
          MozeV070StoreFailureNotice(
            store: _store,
            workspace: widget.workspaceScope,
            onRetry: () => unawaited(_store.retryLoad(widget.workspaceScope)),
          ),
          if (_center.focusReminderId != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: MozeV070InlineNotice(
                key: const ValueKey('v070-notification-focus'),
                message: mozeV070Label(
                  context,
                  'Opened from a local notification. Showing the current state of that item; nothing was executed automatically.',
                  '从本地通知进入，正在显示该事项的当前状态；没有自动执行任何操作。',
                ),
                action: TextButton(
                  onPressed: _center.clearFocusReminder,
                  child: Text(mozeV070Label(context, 'Clear', '清除')),
                ),
              ),
            ),
          if (_permissionError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                _permissionError!,
                style: TextStyle(color: scheme.error),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: MozeV070IslandSurface(
              emphasis: true,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Semantics(
                              header: true,
                              child: Text(mozeV070Label(context, 'Today', '今天'),
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleLarge
                                      ?.copyWith(fontWeight: FontWeight.w600))),
                          TextButton.icon(
                            key: const ValueKey('v070-assistant-changes'),
                            onPressed: () => unawaited(_showChanges()),
                            icon: const Icon(Icons.history_rounded, size: 18),
                            label: Text(mozeV070Label(
                                context,
                                changeCount == 0
                                    ? 'Recent changes'
                                    : '$changeCount changes',
                                changeCount == 0
                                    ? '近期变化'
                                    : '$changeCount 项变化')),
                          ),
                        ]),
                    if (!items.any((i) => i.kind != 'source'))
                      Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 16),
                          child: Text(
                              sourceSummary != 'ready'
                                  ? mozeV070Label(context, 'Loading your day…',
                                      '正在读取今天的安排…')
                                  : mozeV070Label(
                                      context,
                                      'Nothing pending in your local agenda',
                                      '本机暂无待处理事项'),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(color: scheme.onSurfaceVariant))),
                    for (final item
                        in items.where((i) => i.kind != 'source').take(8))
                      _todayRow(item, scheme),
                    if (items.any((i) => i.kind == 'source')) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.fromLTRB(10, 8, 8, 4),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.36),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
                              child: Text(
                                mozeV070Label(
                                  context,
                                  'Unavailable sources (not counted as free)',
                                  '来源状态 · 未授权或不可用不当作空闲',
                                ),
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                            for (final source
                                in items.where((i) => i.kind == 'source'))
                              _todayRow(source, scheme),
                          ],
                        ),
                      ),
                    ],
                  ]),
            ),
          ),
          MozeUnifiedPendingPanel(
            workspaceScope: widget.workspaceScope,
            onOpenFollowUps: _openFollowUps,
            onOpenSchedule: _openSchedule,
            onOpenDelegation: _openDelegation,
          ),
          MozeV070Section(
            title: '复习 · 出行 · 协作 · 模板',
            subtitle: '每项都有本地存储与真实执行路径',
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final e in const [
                      ('错题与复习', 0),
                      ('出行决策', 1),
                      ('协作分工', 2),
                      ('流程模板', 3),
                    ])
                      ActionChip(
                        label: Text(e.$1),
                        onPressed: () {
                          Navigator.of(context).push<void>(MozePageRoute<void>(
                            builder: (_) => MozePersonalToolsPage(
                              workspaceScope: widget.workspaceScope,
                              initialTab: e.$2,
                            ),
                          ));
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
          MozeV070Section(
            title: '一句话追问',
            subtitle: '直接问“刚才那件事怎么样了”，歧义时可点选',
            children: [
              MozeStatusQueryPanel(workspaceScope: widget.workspaceScope),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: MozeV070ActionStrip(actions: [
              (
                id: 'v070-open-schedule',
                icon: Icons.calendar_month_outlined,
                label: mozeV070Label(context, 'Schedule', '个人安排'),
                run: _openSchedule
              ),
              (
                id: 'v070-open-followups',
                icon: Icons.fact_check_outlined,
                label: mozeV070Label(context, 'Follow-ups', '跟进与证据'),
                run: _openFollowUps
              ),
              (
                id: 'v070-open-delegation',
                icon: Icons.devices_rounded,
                label: mozeV070Label(context, 'Delegate', '跨设备委托'),
                run: _openDelegation
              ),
              (
                id: 'v070-open-preferences',
                icon: Icons.tune_rounded,
                label: mozeV070Label(context, 'Preferences', '个人偏好'),
                run: _openPreferences
              ),
            ]),
          ),
          MozeV070Section(
            title: mozeV070Label(context, 'Reminders', '提醒'),
            children: [
              MozeV070IslandSurface(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final entry in const [
                          (
                            'morning',
                            'Morning brief',
                            '晨间摘要',
                            Icons.wb_twilight_rounded
                          ),
                          (
                            'departure',
                            'Before leaving',
                            '临近出发',
                            Icons.directions_walk_rounded
                          ),
                          (
                            'change',
                            'Plan changed',
                            '计划有变',
                            Icons.event_repeat_outlined
                          ),
                          (
                            'evening',
                            'Evening review',
                            '晚间回顾',
                            Icons.nights_stay_outlined
                          ),
                        ])
                          SwitchListTile(
                            key: ValueKey('v070-assistant-${entry.$1}'),
                            contentPadding: EdgeInsets.zero,
                            secondary: Icon(entry.$4,
                                size: 21, color: scheme.onSurfaceVariant),
                            title: Text(
                                mozeV070Label(context, entry.$2, entry.$3)),
                            value: settings[entry.$1] != false,
                            onChanged: (v) =>
                                unawaited(_updateSettings({entry.$1: v})),
                          ),
                        const Divider(),
                        SwitchListTile(
                          key: const ValueKey('v070-assistant-quiet'),
                          secondary: Icon(Icons.notifications_off_outlined,
                              size: 21, color: scheme.onSurfaceVariant),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                              mozeV070Label(context, 'Quiet hours', '安静时段')),
                          subtitle: Text(
                            quietEnabled
                                ? '${quietStart.toString().padLeft(2, '0')}:00 – ${quietEnd.toString().padLeft(2, '0')}:00'
                                : mozeV070Label(
                                    context,
                                    'Off · reminders can arrive any time',
                                    '关闭 · 随时可提醒'),
                          ),
                          value: quietEnabled,
                          onChanged: (v) => unawaited(_setQuietHours(
                            v,
                            quietEnabled ? quietStart : 22,
                            quietEnabled ? quietEnd : 7,
                          )),
                        ),
                        if (quietEnabled)
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              DropdownButton<int>(
                                key: const ValueKey(
                                    'v070-assistant-quiet-start'),
                                value: quietStart,
                                items: [
                                  for (var h = 0; h < 24; h++)
                                    DropdownMenuItem(
                                      value: h,
                                      child: Text(
                                          '${h.toString().padLeft(2, '0')}:00'),
                                    ),
                                ],
                                onChanged: (v) {
                                  if (v != null) {
                                    unawaited(
                                        _setQuietHours(true, v, quietEnd));
                                  }
                                },
                              ),
                              Text(mozeV070Label(context, 'to', '至')),
                              DropdownButton<int>(
                                key: const ValueKey('v070-assistant-quiet-end'),
                                value: quietEnd,
                                items: [
                                  for (var h = 0; h < 24; h++)
                                    DropdownMenuItem(
                                      value: h,
                                      child: Text(
                                          '${h.toString().padLeft(2, '0')}:00'),
                                    ),
                                ],
                                onChanged: (v) {
                                  if (v != null) {
                                    unawaited(
                                        _setQuietHours(true, quietStart, v));
                                  }
                                },
                              ),
                            ],
                          ),
                        const Divider(),
                        Row(
                          children: [
                            Expanded(
                              child: Text('每日主动提醒上限（显式出发提醒不受限）',
                                  style: Theme.of(context).textTheme.bodyMedium),
                            ),
                            DropdownButton<int>(
                              value: (settings['proactiveDailyCap'] as num?)?.toInt() ?? 5,
                              items: const [
                                DropdownMenuItem(value: 3, child: Text('3 条/天')),
                                DropdownMenuItem(value: 5, child: Text('5 条/天')),
                                DropdownMenuItem(value: 10, child: Text('10 条/天')),
                                DropdownMenuItem(value: 20, child: Text('20 条/天')),
                              ],
                              onChanged: (v) {
                                if (v != null) unawaited(_updateSettings({'proactiveDailyCap': v}));
                              },
                            ),
                          ],
                        ),
                        if (_center.lastProactiveSummaryFor(widget.workspaceScope).isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              '上次调度：保留 ${_center.lastProactiveSummaryFor(widget.workspaceScope)['shownCount']} 条主动提醒，合并或抑制 ${_center.lastProactiveSummaryFor(widget.workspaceScope)['suppressedCount']} 条'
                              '${(_center.lastProactiveSummaryFor(widget.workspaceScope)['reasons'] as List? ?? const []).isNotEmpty ? '（${(_center.lastProactiveSummaryFor(widget.workspaceScope)['reasons'] as List).take(2).join('；')}）' : ''}',
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final id in (settings['proactiveMutedProjects'] as List? ?? const []))
                              InputChip(
                                label: Text('静默项目 $id', style: const TextStyle(fontSize: 11)),
                                onDeleted: () {
                                  final clean = [for (final e in (settings['proactiveMutedProjects'] as List? ?? const [])) if ('$e' != '$id') '$e'];
                                  unawaited(_updateSettings({'proactiveMutedProjects': clean}));
                                },
                              ),
                            for (final id in (settings['proactiveExemptProjects'] as List? ?? const []))
                              InputChip(
                                label: Text('豁免项目 $id', style: const TextStyle(fontSize: 11)),
                                onDeleted: () {
                                  final clean = [for (final e in (settings['proactiveExemptProjects'] as List? ?? const [])) if ('$e' != '$id') '$e'];
                                  unawaited(_updateSettings({'proactiveExemptProjects': clean}));
                                },
                              ),
                            ActionChip(
                              label: const Text('+ 项目例外'),
                              onPressed: () => _addProjectException(context),
                            ),
                          ],
                        ),
                      ])),
            ],
          ),
          MozeV070Section(
            title: mozeV070Label(context, 'Notifications', '系统通知'),
            children: [
              MozeV070IslandSurface(
                tone: MozeV070IslandTone.normal,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  MozeV070StatusPill(
                                    label: _permission['granted'] == true
                                        ? mozeV070Label(context,
                                            'Notifications allowed', '已允许通知')
                                        : mozeV070Label(
                                            context,
                                            'Notifications not allowed',
                                            '未允许通知'),
                                    tone: _permission['granted'] == true
                                        ? MozeTone.active
                                        : MozeTone.attention,
                                  ),
                                  if (_permission['exactAlarmAllowed'] == false)
                                    MozeV070StatusPill(
                                      label: mozeV070Label(
                                          context,
                                          'Exact alarms restricted',
                                          '精确闹钟受限'),
                                      tone: MozeTone.attention,
                                    ),
                                ],
                              ),
                              if (_center.lastReminderSyncAtMs != null) ...[
                                const SizedBox(height: 5),
                                Text(
                                  mozeV070Label(
                                    context,
                                    'Last synced ${mozeFormatLocalTime(_center.lastReminderSyncAtMs!, DateTime.now().timeZoneOffset.inMinutes)}',
                                    '上次同步 ${mozeFormatLocalTime(_center.lastReminderSyncAtMs!, DateTime.now().timeZoneOffset.inMinutes)}',
                                  ),
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(
                                          color: scheme.onSurfaceVariant),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_permission['granted'] != true)
                          FilledButton.tonal(
                            key: const ValueKey('v070-assistant-permission'),
                            onPressed: () => unawaited(_requestPermission()),
                            child: Text(mozeV070Label(
                                context, 'Allow', '允许通知')),
                          )
                        else
                          TextButton.icon(
                            onPressed: () => unawaited(
                              _center.syncReminders(widget.workspaceScope),
                            ),
                            icon: const Icon(Icons.sync_rounded, size: 17),
                            label: Text(mozeV070Label(
                                context, 'Sync now', '立即同步')),
                          ),
                      ],
                    ),
                    if (_permission['granted'] != true)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: () => unawaited(
                            _center.syncReminders(widget.workspaceScope),
                          ),
                          icon: const Icon(Icons.sync_rounded, size: 17),
                          label: Text(mozeV070Label(
                              context, 'Sync reminders now', '立即同步提醒')),
                        ),
                      ),
                    if (_center.lastReminderError != null) ...[
                      const SizedBox(height: 5),
                      Text(
                        _center.lastReminderError!,
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.error),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          MozeV070Section(
            title: mozeV070Label(context, 'Change watchers', '变化监控规则'),
            subtitle: mozeV070Label(
              context,
              'Watch permitted folders, tasks, approvals, events and handoffs. Checks pause when you quit Moze and resume next time you open it.',
              '监控已授权的文件夹、任务、审批、日程和交接。退出 Moze 后暂停检查，下次打开时补查。',
            ),
            trailing: TextButton.icon(
              key: const ValueKey('v070-watch-add'),
              onPressed: () => _editRule(),
              icon: const Icon(Icons.add_rounded, size: 17),
              label: Text(mozeV070Label(context, 'Add rule', '新增规则')),
            ),
            children: [
              if (rules.isEmpty)
                MozeV070Empty(
                  compact: true,
                  icon: Icons.rule_folder_outlined,
                  title: mozeV070Label(context, 'No watcher rules', '还没有监控规则'),
                  message: mozeV070Label(
                    context,
                    'Watch a selected folder or task/approval events and notify only on verified changes.',
                    '可监听选定目录或任务/审批事件，只在核实到变化时提醒。',
                  ),
                )
              else
                for (final rule in rules) _ruleCard(context, rule),
            ],
          ),
        ],
      ),
    );
  }

  Widget _ruleCard(BuildContext context, MozeWatchRule rule) {
    final scheme = Theme.of(context).colorScheme;
    final rec = _watch.lastCheckFor(rule.id);
    final changes =
        rec != null && rec.changes.isNotEmpty ? rec.changes : rule.lastChanges;
    final lastSuccess = rule.lastSuccessAtMs;
    final lastAt = rec?.atMs ?? rule.lastCheckAtMs;
    final sourceLabel = rule.sourceKind == 'folder'
        ? mozeV070Label(context, 'Folder', '目录')
        : mozeV070Label(
            context, 'Task / approval / schedule / handoff', '任务/审批/日程/交接');
    final scopeLabel = rule.scopeLabel ??
        (rule.sourceKind == 'folder'
            ? rule.scope
            : switch (rule.scope) {
                'routines' => mozeV070Label(context, 'Tasks & runs', '任务与运行'),
                'approvals' =>
                  mozeV070Label(context, 'Approvals & messages', '审批与消息'),
                'schedules' =>
                  mozeV070Label(context, 'Schedule & follow-ups', '日程与跟进'),
                'delegations' =>
                  mozeV070Label(context, 'Delegations & receipts', '委托与回执'),
                _ => mozeV070Label(context, 'All local events', '全部本机事件'),
              });
    final busy = _busyRuleId == rule.id || _watch.busy;
    final expired = rule.lastReason == 'expired' ||
        (rule.stopAtMs > 0 &&
            rule.stopAtMs <= DateTime.now().millisecondsSinceEpoch);
    final statusTone = expired
        ? MozeTone.neutral
        : rule.paused
            ? MozeTone.attention
            : rec?.error != null
                ? MozeTone.error
                : rule.enabled
                    ? MozeTone.active
                    : MozeTone.neutral;
    final statusText = expired
        ? mozeV070Label(context, 'Expired', '已到期')
        : rule.paused
            ? mozeV070Label(context, 'Paused', '已暂停')
            : !rule.enabled
                ? mozeV070Label(context, 'Disabled', '未启用')
                : rec?.error != null
                    ? mozeV070Label(context, 'Source unavailable', '来源不可用')
                    : rule.lastReason == 'offline'
                        ? mozeV070Label(
                            context, 'Offline gap recorded', '已记录断网空档')
                        : mozeV070Label(context, 'Enabled', '已启用');
    final gaps = rule.offlineGaps;
    final focused = widget.focusRuleId == rule.id;
    final conditionLabel = switch (rule.condition) {
      'any_change' =>
        mozeV070Label(context, 'Any verifiable change', '任意可验证变化'),
      'content_changed' =>
        mozeV070Label(context, 'Content added or changed', '内容新增或变化'),
      'file_added' => mozeV070Label(context, 'New file added', '新文件'),
      'file_replaced' =>
        mozeV070Label(context, 'Same-name replacement', '同名替换'),
      'file_removed' => mozeV070Label(context, 'File removed', '文件移除'),
      'failed' => mozeV070Label(context, 'Task failed', '任务失败'),
      'failed_or_waiting' =>
        mozeV070Label(context, 'Failed / waiting', '失败或等待'),
      'waiting' => mozeV070Label(context, 'Waiting for decision', '等待决定'),
      'recovered' => mozeV070Label(context, 'Recovered', '恢复'),
      'result_arrived' => mozeV070Label(context, 'Result arrived', '结果到达'),
      'timeout' => mozeV070Label(context, 'Timed out', '超时'),
      _ => rule.condition,
    };
    final actionLabel = switch (rule.action) {
      'create_todo' => mozeV070Label(context, 'Create local todo', '创建本机待办'),
      'record_only' => mozeV070Label(context, 'Record only', '仅记录'),
      _ => mozeV070Label(context, 'Local notification', '本机提醒'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: focused ? _focusRuleKey : null,
        child: MozeV070IslandSurface(
          key: ValueKey('v070-watch-${rule.id}'),
          tone: focused
              ? MozeV070IslandTone.attention
              : MozeV070IslandTone.normal,
          emphasis: focused,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(rule.name,
                          style: Theme.of(context).textTheme.titleSmall),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          MozeV070StatusPill(
                            label: sourceLabel,
                            icon: rule.sourceKind == 'folder'
                                ? Icons.folder_outlined
                                : Icons.task_alt_outlined,
                          ),
                          MozeV070StatusPill(
                              label: statusText, tone: statusTone),
                          if (focused)
                            MozeV070StatusPill(
                              label: mozeV070Label(
                                  context, 'From notification', '来自通知'),
                              tone: MozeTone.attention,
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$scopeLabel · $conditionLabel · $actionLabel · ${rule.maxNotifications} ${mozeV070Label(context, "max", "次上限")}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: ValueKey('v070-watch-pause-${rule.id}'),
                  value: !rule.paused,
                  onChanged:
                      busy ? null : (v) => unawaited(_toggleRule(rule, !v)),
                ),
              ]),
              const SizedBox(height: 5),
              Text(
                [
                  mozeV070Label(
                    context,
                    'Last check: ${lastAt == null ? "not checked" : mozeFormatLocalTime(lastAt, DateTime.now().timeZoneOffset.inMinutes)}',
                    '上次检查：${lastAt == null ? "尚未检查" : mozeFormatLocalTime(lastAt, DateTime.now().timeZoneOffset.inMinutes)}',
                  ),
                  mozeV070Label(
                    context,
                    '${rule.notifyCount}/${rule.maxNotifications} notifications',
                    '已提醒 ${rule.notifyCount}/${rule.maxNotifications} 次',
                  ),
                  if (rule.stopAtMs > 0)
                    mozeV070Label(
                      context,
                      'Stops ${mozeV070DateTimeText(rule.stopAtMs, DateTime.now().timeZoneOffset.inMinutes)}',
                      '停止于 ${mozeV070DateTimeText(rule.stopAtMs, DateTime.now().timeZoneOffset.inMinutes)}',
                    ),
                ].join(' · '),
                style: Theme.of(context).textTheme.labelSmall,
              ),
              if (rule.lastReason != null && rule.lastReason!.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    mozeV070Label(context, 'Last reason: ${rule.lastReason}',
                        '上次原因：${rule.lastReason}'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (rule.sourceKind == 'folder')
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    mozeV070Label(
                      context,
                      'When the system pauses background work, this rule is checked the next time Moze opens and records the missed window.',
                      '应用被系统暂停后台时会记录漏检范围，并在下次打开 Moze 时继续检查。',
                    ),
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              if (gaps.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    mozeV070Label(
                      context,
                      '${gaps.length} offline gap(s); last: ${mozeV070DateTimeText(gaps.last.start, DateTime.now().timeZoneOffset.inMinutes)} → ${mozeV070DateTimeText(gaps.last.end, DateTime.now().timeZoneOffset.inMinutes)}',
                      '${gaps.length} 个断网空档；最近：${mozeV070DateTimeText(gaps.last.start, DateTime.now().timeZoneOffset.inMinutes)} → ${mozeV070DateTimeText(gaps.last.end, DateTime.now().timeZoneOffset.inMinutes)}',
                    ),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.error),
                  ),
                ),
              if (changes.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  mozeV070Label(context, 'Latest observed changes', '最近一次变化'),
                  style: Theme.of(context)
                      .textTheme
                      .labelMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                for (final change in changes.take(4))
                  Container(
                    key:
                        ValueKey('v070-watch-change-${rule.id}-${change.path}'),
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest
                          .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(children: [
                          Icon(
                            Icons.insert_drive_file_outlined,
                            size: 17,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              change.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          const SizedBox(width: 6),
                          MozeV070StatusPill(
                            label: change.version == null ||
                                    change.version!.isEmpty
                                ? mozeV070Label(
                                    context,
                                    change.changeKind,
                                    change.changeKind == 'added'
                                        ? '新增'
                                        : change.changeKind == 'content_changed'
                                            ? '内容变化'
                                            : '已变化',
                                  )
                                : 'v${change.version!.length > 10 ? change.version!.substring(0, 10) : change.version}',
                          ),
                        ]),
                        const SizedBox(height: 3),
                        Text(
                          [
                            change.path,
                            mozeV070DateTimeText(change.modifiedMs,
                                DateTime.now().timeZoneOffset.inMinutes),
                            change.beforeBytes == null
                                ? mozeV070Bytes(change.bytes)
                                : '${mozeV070Bytes(change.beforeBytes!)} → ${mozeV070Bytes(change.bytes)}',
                          ].join(' · '),
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          change.summary,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (change.diffs.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          for (final diff in change.diffs.take(8))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              child: Text(
                                '${diff.location}${diff.column == null ? "" : " · ${diff.column}"}: '
                                '${_diffValue(diff.before)} → ${_diffValue(diff.after)}',
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(
                                      color: scheme.onSurface,
                                    ),
                              ),
                            ),
                          if (change.diffs.length > 8 || change.truncated)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                mozeV070Label(
                                  context,
                                  'Showing a bounded excerpt. Open the original for the complete file.',
                                  '这里只显示有限差异；完整内容请打开原件。',
                                ),
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                        ],
                        if (rule.sourceKind == 'folder')
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              key: ValueKey(
                                  'v070-watch-open-${rule.id}-${change.path}'),
                              onPressed: () =>
                                  unawaited(_openWatchOriginal(rule, change)),
                              icon: const Icon(Icons.open_in_new_rounded,
                                  size: 16),
                              label: Text(mozeV070Label(
                                  context, 'Open full original', '打开完整原件')),
                            ),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              mozeV070Label(
                                context,
                                'Structured task/approval event · no separate original file',
                                '任务/审批结构化事件 · 没有独立原件文件',
                              ),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
              if (lastSuccess != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    mozeV070Label(
                      context,
                      'Last successful check: ${mozeV070DateTimeText(lastSuccess, DateTime.now().timeZoneOffset.inMinutes)}',
                      '上次成功检查：${mozeV070DateTimeText(lastSuccess, DateTime.now().timeZoneOffset.inMinutes)}',
                    ),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
              if (rec?.error != null) ...[
                const SizedBox(height: 4),
                Text(
                  rec!.error!,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.error),
                ),
              ],
              if (rec != null && rec.notes.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  rec.notes.take(2).join(' · '),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  OutlinedButton(
                    key: ValueKey('v070-watch-dry-${rule.id}'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_checkRule(rule, dryRun: true)),
                    child: Text(mozeV070Label(context, 'Dry run', '试算')),
                  ),
                  OutlinedButton(
                    key: ValueKey('v070-watch-check-${rule.id}'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_checkRule(rule, dryRun: false)),
                    child: Text(mozeV070Label(context, 'Check now', '立即检查')),
                  ),
                  TextButton(
                    key: ValueKey('v070-watch-edit-${rule.id}'),
                    onPressed: busy ? null : () => _editRule(rule),
                    child: Text(mozeV070Label(context, 'Edit', '编辑')),
                  ),
                  TextButton(
                    key: ValueKey('v070-watch-delete-${rule.id}'),
                    onPressed: busy ? null : () => unawaited(_deleteRule(rule)),
                    child: Text(mozeV070Label(context, 'Delete', '删除')),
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

class _WatchRuleEditorSheet extends StatefulWidget {
  const _WatchRuleEditorSheet({
    required this.workspace,
    required this.newId,
    this.existing,
  });

  final String workspace;
  final String newId;
  final MozeWatchRule? existing;

  @override
  State<_WatchRuleEditorSheet> createState() => _WatchRuleEditorSheetState();
}

class _WatchRuleEditorSheetState extends State<_WatchRuleEditorSheet> {
  final _watch = MozeV070WatchController.shared;
  late final TextEditingController _name;
  late final TextEditingController _maxNotifications;
  late final TextEditingController _debounceSeconds;
  late String _sourceKind;
  late String _scope;
  late String _scopeLabel;
  late String _condition;
  late String _action;
  late int _stopAtMs;
  String? _error;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _maxNotifications =
        TextEditingController(text: '${e?.maxNotifications ?? 5}');
    _debounceSeconds = TextEditingController(
      text: ((e?.debounceMs ?? 1200) / 1000).toStringAsFixed(1),
    );
    _sourceKind = e?.sourceKind ?? 'folder';
    _scope = (e?.scope ?? (_sourceKind == 'folder' ? '' : 'all')).trim();
    if (_sourceKind != 'folder' && _scope.isEmpty) _scope = 'all';
    _scopeLabel = e?.scopeLabel ?? '';
    _condition = e?.condition.isNotEmpty == true
        ? e!.condition
        : _sourceKind == 'folder'
            ? 'any_change'
            : 'failed_or_waiting';
    _action = e?.action.isNotEmpty == true ? e!.action : 'notify';
    _stopAtMs = e?.stopAtMs ??
        DateTime.now().add(const Duration(days: 7)).millisecondsSinceEpoch;
  }

  @override
  void dispose() {
    _name.dispose();
    _maxNotifications.dispose();
    _debounceSeconds.dispose();
    super.dispose();
  }

  List<(String, String)> _conditions() {
    if (_sourceKind == 'folder') {
      return [
        (
          'any_change',
          mozeV070Label(context, 'Any verifiable change', '任意可验证变化')
        ),
        ('file_added', mozeV070Label(context, 'New file added', '新增文件')),
        (
          'file_replaced',
          mozeV070Label(context, 'Same-name file replaced', '同名文件被替换')
        ),
        (
          'content_changed',
          mozeV070Label(context, 'Content added or changed', '内容新增或变化')
        ),
        ('file_removed', mozeV070Label(context, 'File removed', '文件被移除')),
      ];
    }
    final scoped = <(String, String)>[
      (
        'any_change',
        mozeV070Label(context, 'Any verifiable change', '任意可验证变化')
      ),
    ];
    void add(String id, String en, String zh) =>
        scoped.add((id, mozeV070Label(context, en, zh)));
    if (_scope == 'approvals') {
      add('failed_or_waiting', 'Failed / waiting state', '进入失败或等待状态');
      add('waiting', 'Waiting for my decision', '等待我决定');
      add('timeout', 'Timed out / expired', '超时或过期');
      return scoped;
    }
    if (_scope == 'schedules') {
      add('failed_or_waiting', 'Failed / waiting state', '进入失败或等待状态');
      add('result_arrived', 'Result or completion arrived', '结果到达或事项完成');
      add('timeout', 'Overdue / timed out', '到点未完成或超时');
      return scoped;
    }
    if (_scope == 'delegations') {
      add('failed_or_waiting', 'Failed / waiting state', '进入失败或等待状态');
      add('recovered', 'Recovered after failure/wait', '失败或等待后恢复');
      add('result_arrived', 'Receipt or result arrived', '回执或结果到达');
      add('timeout', 'Timed out / needs verify', '超时或待核对');
      return scoped;
    }
    add('failed', 'Task failed', '任务失败');
    add('failed_or_waiting', 'Failed / waiting state', '进入失败或等待状态');
    add('recovered', 'Recovered after failure/wait', '失败或等待后恢复');
    add('result_arrived', 'Result or completion arrived', '结果到达或事项完成');
    add('timeout', 'Timed out / expired', '超时或过期');
    return scoped;
  }

  List<(String, String)> _actions() => [
        (
          'notify',
          mozeV070Label(
            context,
            'Notify locally with verified difference',
            '本机提醒并显示可核实差异',
          )
        ),
        (
          'create_todo',
          mozeV070Label(
            context,
            'Create a local todo (no external action)',
            '创建一条本机待办（不执行外部动作）',
          )
        ),
        (
          'record_only',
          mozeV070Label(
            context,
            'Record the change without notifying',
            '仅记录变化，不发送提醒',
          )
        ),
      ];

  Future<void> _pickSource() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      if (_sourceKind == 'folder') {
        final res = await _watch.pickDirectory();
        if (!mounted) return;
        if (res['ok'] == true && res['grantId'] is String) {
          setState(() {
            _scope = res['grantId'] as String;
            _scopeLabel =
                res['label'] is String ? res['label'] as String : '目录';
            _error = null;
          });
        } else if (res['code'] != 'cancelled') {
          setState(() => _error = res['error'] is String
              ? res['error'] as String
              : mozeV070Label(context, 'Could not choose a folder', '无法选择目录'));
        }
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _releaseSource() async {
    final grantId = _scope.trim();
    if (_picking || grantId.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(
            context, 'Release folder permission?', '释放这个目录的访问权限？')),
        content: Text(mozeV070Label(
          context,
          'Moze stops reading this folder. Every rule using it pauses immediately, its pending reminders are cancelled, and cached snapshots/diffs are cleared. Original files and confirmed history are not deleted.',
          'Moze 将停止读取这个目录。所有使用该目录的规则会立即暂停、取消待发提醒，并清除缓存的快照与差异；原件和已确认历史不会被删除。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-watch-release-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Release permission', '释放权限')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _picking = true);
    try {
      final res = await _watch.revokeDirectory(widget.workspace, grantId);
      if (!mounted) return;
      if (res['ok'] != true) {
        setState(() {
          _picking = false;
          _error = (res['error'] as String?) ??
              mozeV070Label(
                  context, 'Could not release folder permission', '无法释放目录权限');
        });
        return;
      }
      setState(() {
        _picking = false;
        _scope = '';
        _scopeLabel = '';
        _error = null;
      });
      mozeV070Report(
        context,
        mozeV070Label(
            context,
            'Folder permission released; matching rules are paused',
            '目录权限已释放；相关规则已暂停'),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _picking = false;
        _error = mozeV070FailureText(
          context,
          e,
          mozeV070Label(
              context, 'Could not release folder permission', '无法释放目录权限'),
        );
      });
    }
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() =>
          _error = mozeV070Label(context, 'Enter a rule name', '请填写规则名称'));
      return;
    }
    if (_sourceKind == 'folder' && _scope.trim().isEmpty) {
      setState(() => _error = mozeV070Label(
          context, 'Choose the folder to watch first', '请先选择要监听的目录'));
      return;
    }
    if (_sourceKind != 'folder' && _scope.trim().isEmpty) {
      setState(() => _error = mozeV070Label(
          context, 'Choose which event scope to watch', '请选择事件范围'));
      return;
    }
    final maxN = int.tryParse(_maxNotifications.text.trim());
    if (maxN == null || maxN < 1 || maxN > 100) {
      setState(() => _error = mozeV070Label(
          context, 'Max notifications must be 1–100', '最多提醒次数需为 1–100'));
      return;
    }
    final debounce = double.tryParse(_debounceSeconds.text.trim());
    if (debounce == null || debounce < 0 || debounce > 60) {
      setState(() => _error = mozeV070Label(
          context, 'Merge window must be 0–60 seconds', '合并窗口需为 0–60 秒'));
      return;
    }
    if (_stopAtMs <= DateTime.now().millisecondsSinceEpoch) {
      setState(() => _error = mozeV070Label(
          context, 'Stop time must be in the future', '停止时间需晚于现在'));
      return;
    }
    final e = widget.existing;
    final identityChanged = e != null &&
        (e.sourceKind != _sourceKind ||
            e.scope != _scope ||
            e.condition != _condition);
    Navigator.pop(
      context,
      MozeWatchRule(
        id: e?.id ?? widget.newId,
        workspace: widget.workspace,
        name: name,
        sourceKind: _sourceKind,
        scope: _scope,
        condition: _condition,
        action: _action,
        stopAtMs: _stopAtMs,
        maxNotifications: maxN,
        enabled: e?.enabled ?? true,
        paused: e?.paused ?? false,
        notifyCount: identityChanged ? 0 : (e?.notifyCount ?? 0),
        lastCheckAtMs: e?.lastCheckAtMs,
        lastSuccessAtMs: e?.lastSuccessAtMs,
        lastReason: identityChanged ? null : e?.lastReason,
        lastNotifiedSignature:
            identityChanged ? null : e?.lastNotifiedSignature,
        lastSnapshot: identityChanged ? null : e?.lastSnapshot,
        offlineGaps: identityChanged ? const [] : (e?.offlineGaps ?? const []),
        scopeLabel: _scopeLabel.trim().isEmpty ? null : _scopeLabel.trim(),
        debounceMs: (debounce * 1000).round(),
        createdAtMs: e?.createdAtMs ?? DateTime.now().millisecondsSinceEpoch,
        lastChanges: identityChanged ? const [] : (e?.lastChanges ?? const []),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final conditions = _conditions();
    if (!conditions.any((c) => c.$1 == _condition)) {
      _condition = conditions.first.$1;
    }
    final actions = _actions();
    if (!actions.any((a) => a.$1 == _action)) {
      _action = 'notify';
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeV070Label(
              context,
              widget.existing == null
                  ? 'Add change watcher'
                  : 'Edit change watcher',
              widget.existing == null ? '新增变化监控' : '编辑变化监控',
            ),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            mozeV070Label(
              context,
              'A rule only reads the source you choose. It never runs shell commands, uploads files, or calls a paid model.',
              '规则只读取你选择的来源，不会执行 shell 命令、上传文件或调用付费模型。',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          MozeV070EditableField(
            key: const ValueKey('v070-watch-name'),
            controller: _name,
            label: mozeV070Label(context, 'Rule name', '规则名称'),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: const ValueKey('v070-watch-source'),
            initialValue: _sourceKind,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'Source', '来源'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              DropdownMenuItem(
                value: 'folder',
                child: Text(mozeV070Label(context,
                    'Selected folder / shared directory', '选定的文件或共享目录')),
              ),
              DropdownMenuItem(
                value: 'task_event',
                child: Text(mozeV070Label(
                    context,
                    'Task / approval / schedule / handoff events',
                    '任务、审批、日程与交接事件')),
              ),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _sourceKind = v;
                _scope = v == 'folder' ? '' : 'all';
                _scopeLabel = '';
                _condition = v == 'folder' ? 'any_change' : 'failed_or_waiting';
                _error = null;
              });
            },
          ),
          const SizedBox(height: 10),
          if (_sourceKind == 'folder')
            MozeV070IslandSurface(
              tone: MozeV070IslandTone.subtle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    const Icon(Icons.folder_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _scopeLabel.isEmpty
                            ? mozeV070Label(
                                context, 'No folder selected', '尚未选择目录')
                            : _scopeLabel,
                      ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('v070-watch-pick-folder'),
                      onPressed: _picking ? null : _pickSource,
                      child:
                          Text(mozeV070Label(context, 'Choose folder', '选择目录')),
                    ),
                  ]),
                  if (_scope.trim().isNotEmpty)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        key: const ValueKey('v070-watch-release-folder'),
                        onPressed: _picking ? null : _releaseSource,
                        child: Text(mozeV070Label(
                            context, 'Release permission', '释放目录权限')),
                      ),
                    ),
                ],
              ),
            )
          else
            DropdownButtonFormField<String>(
              key: const ValueKey('v070-watch-scope'),
              initialValue: _scope.isEmpty ? 'all' : _scope,
              decoration: InputDecoration(
                labelText: mozeV070Label(context, 'Event scope', '事件范围'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                DropdownMenuItem(
                    value: 'all',
                    child: Text(
                        mozeV070Label(context, 'All local events', '全部本机事件'))),
                DropdownMenuItem(
                    value: 'routines',
                    child:
                        Text(mozeV070Label(context, 'Tasks & runs', '任务与运行'))),
                DropdownMenuItem(
                    value: 'approvals',
                    child: Text(mozeV070Label(
                        context, 'Approvals & messages', '审批与消息'))),
                DropdownMenuItem(
                    value: 'schedules',
                    child: Text(mozeV070Label(
                        context, 'Schedule & follow-ups', '日程与跟进'))),
                DropdownMenuItem(
                    value: 'delegations',
                    child: Text(mozeV070Label(
                        context, 'Delegations & receipts', '委托与回执'))),
              ],
              onChanged: (v) {
                if (v != null) {
                  setState(() {
                    _scope = v;
                    final nextConditions = _conditions();
                    if (!nextConditions.any((c) => c.$1 == _condition)) {
                      _condition = nextConditions.first.$1;
                    }
                  });
                }
              },
            ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('v070-watch-condition-$_sourceKind'),
            initialValue: _condition,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'Trigger condition', '满足条件'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final c in conditions)
                DropdownMenuItem(value: c.$1, child: Text(c.$2)),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _condition = v);
            },
          ),
          const SizedBox(height: 4),
          Text(
            _sourceKind == 'folder'
                ? mozeV070Label(
                    context,
                    'The watcher compares verified bytes/content and ignores temporary save files. Binary or encrypted files report verifiable change only.',
                    '监控会比较可核实的字节与内容，并忽略临时保存文件；二进制或加密文件只报告可验证变化。',
                  )
                : mozeV070Label(
                    context,
                    'Task events are evaluated from real local task, approval, schedule and handoff snapshots. A condition fires only when the observed state changes into that condition.',
                    '任务事件来自真实的本机任务、审批、日程与交接快照；只有状态发生变化并进入所选条件时才会触发。',
                  ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: const ValueKey('v070-watch-action'),
            initialValue: _action,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'When matched, do', '满足条件后做什么'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final action in actions)
                DropdownMenuItem(
                  value: action.$1,
                  child: Text(action.$2),
                ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _action = v);
            },
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-watch-max'),
            controller: _maxNotifications,
            label: mozeV070Label(context, 'Max notifications', '最多提醒次数'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-watch-debounce'),
            controller: _debounceSeconds,
            label: mozeV070Label(
                context, 'Merge saves within (seconds)', '连续保存合并窗口（秒）'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 10),
          InkWell(
            key: const ValueKey('v070-watch-stop'),
            borderRadius: BorderRadius.circular(6),
            onTap: () async {
              final next = await mozeV070PickDateTime(
                context,
                initialMs: _stopAtMs,
                tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
              );
              if (next != null && mounted) setState(() => _stopAtMs = next);
            },
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: mozeV070Label(context, 'Stop watching at', '停止时间'),
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: const Icon(Icons.event_outlined, size: 17),
              ),
              child: Text(
                mozeV070DateTimeText(
                  _stopAtMs,
                  DateTime.now().timeZoneOffset.inMinutes,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            switch (_action) {
              'create_todo' => mozeV070Label(
                  context,
                  'When matched: create one local todo with the verified difference. No external operation, message or model call runs.',
                  '满足条件后：创建一条带可核实差异的本机待办，不会自动外发、执行外部操作或调用模型。',
                ),
              'record_only' => mozeV070Label(
                  context,
                  'When matched: only save the verified difference in this rule history; no notification is sent.',
                  '满足条件后：只在规则历史里记录可核实差异，不发送通知。',
                ),
              _ => mozeV070Label(
                  context,
                  'When matched: send a local notification with the verified difference; tapping it opens this rule. No external operation or model call runs.',
                  '满足条件后：发送带可核实差异的本机提醒，点通知会回到这条规则；不会自动外发、执行外部操作或调用模型。',
                ),
            },
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_sourceKind == 'folder') ...[
            const SizedBox(height: 4),
            Text(
              mozeV070Label(
                context,
                'Background limit: Android/macOS may pause observers when Moze is not active. In that case the rule runs the next time Moze opens and records the missed time range.',
                '后台限制：Moze 不在前台时，系统可能暂停监听；此时规则会在下次打开 Moze 时检查，并记录漏检时间范围。',
              ),
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!,
                key: const ValueKey('v070-watch-error'),
                style: TextStyle(color: scheme.error)),
          ],
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-watch-save'),
                onPressed: _save,
                child: Text(mozeV070Label(context, 'Save rule', '保存规则')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
