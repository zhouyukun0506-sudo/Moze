// Moze 0.7.0 F7 personal preferences: explicit / suggested / one-off scopes,
// editable consumers, provenance, expiry, disable and forget.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_components.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'island_shell_700.dart';
import 'v070_schedule_view.dart';
import 'v070_ui_common.dart';

String mozeV070PrefKindLabel(BuildContext context, MozePrefKind kind) =>
    switch (kind) {
      MozePrefKind.earlyArrival =>
        mozeV070Label(context, 'Meeting arrival buffer', '会议提前到场'),
      MozePrefKind.prepTime =>
        mozeV070Label(context, 'Departure prep time', '出发准备时间'),
      MozePrefKind.quietHours => mozeV070Label(context, 'Quiet hours', '安静时段'),
      MozePrefKind.preferredDevice =>
        mozeV070Label(context, 'Preferred device', '偏好设备'),
      MozePrefKind.fileDestination =>
        mozeV070Label(context, 'File destination', '文件去向'),
      MozePrefKind.replyStyle => mozeV070Label(context, 'Reply style', '回复习惯'),
    };

String mozeV070PrefScopeLabel(BuildContext context, MozePrefScope scope) =>
    switch (scope) {
      MozePrefScope.global => mozeV070Label(context, 'Global', '通用'),
      MozePrefScope.project => mozeV070Label(context, 'Project', '项目'),
      MozePrefScope.oneOff => mozeV070Label(context, 'This item only', '仅本次'),
    };

String _mozeV070PreferenceValueDisplay(
  BuildContext context,
  MozePrefKind kind,
  Object? value,
) {
  if (kind == MozePrefKind.fileDestination) {
    final token = '${value ?? ''}'.trim();
    if (token == 'task') {
      return mozeV070Label(
        context,
        'Delegation task folder',
        '委托任务文件夹',
      );
    }
    if (token == 'inbox') {
      return mozeV070Label(context, 'App inbox', '应用收件箱');
    }
  }
  return mozePreferenceDisplayValue(kind, value);
}

class MozeV070PreferencesPage extends StatefulWidget {
  const MozeV070PreferencesPage({
    super.key,
    required this.workspaceScope,
    this.onOpenSchedule,
  });

  final String workspaceScope;
  final VoidCallback? onOpenSchedule;

  @override
  State<MozeV070PreferencesPage> createState() =>
      _MozeV070PreferencesPageState();
}

class _MozeV070PreferencesPageState extends State<MozeV070PreferencesPage> {
  final _store = MozeAssistant700Store.shared;
  String? _busyId;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _addOrEdit([MozePreference? existing]) async {
    if (_busyId != null) return;
    final result = await showModalBottomSheet<MozePreference>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            0, 0, 0, MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: _PreferenceEditorSheet(
          workspace: widget.workspaceScope,
          existing: existing,
          newId: 'pref_${DateTime.now().microsecondsSinceEpoch}_${++_seq}',
        ),
      ),
    );
    if (!mounted || result == null) return;
    final id = result.id;
    setState(() => _busyId = id);
    try {
      await _store.upsertPreference(widget.workspaceScope, result);
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            existing == null ? 'Preference saved' : 'Preference updated',
            existing == null ? '偏好已保存' : '偏好已更新',
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not save preference', '无法保存偏好'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _toggle(MozePreference p) async {
    if (_busyId != null) return;
    setState(() => _busyId = p.id);
    try {
      final next = p.status == 'active' ? 'disabled' : 'active';
      await _store.setPreferenceStatus(widget.workspaceScope, p.id, next);
      if (mounted) {
        mozeV070Report(
          context,
          next == 'active'
              ? mozeV070Label(context, 'Preference enabled', '偏好已启用')
              : mozeV070Label(context, 'Preference paused', '偏好已暂时停用'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not update preference', '无法更新偏好'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _forget(MozePreference p) async {
    if (_busyId != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title:
            Text(mozeV070Label(context, 'Forget this preference?', '忘记这条偏好？')),
        content: Text(mozeV070Label(
          context,
          'Future schedules will stop using it. Already confirmed events keep their current times; you can review them in My schedule.',
          '以后安排不再使用它；已经确认的旧事项保持原定时间，可到“个人安排”中检查是否需要重算。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-pref-forget-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Forget', '忘记')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = p.id);
    try {
      final removed =
          await _store.forgetPreference(widget.workspaceScope, p.id);
      if (mounted) {
        mozeV070Report(
          context,
          removed
              ? mozeV070Label(context, 'Preference forgotten', '已忘记该偏好')
              : mozeV070Label(
                  context, 'Preference was already gone', '该偏好已不存在'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not forget preference', '无法忘记偏好'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _suggestFromRecent() async {
    if (_busyId != null) return;
    setState(() => _busyId = '__suggest__');
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final events = _store
          .eventsFor(widget.workspaceScope)
          .where((e) => e.source != 'device')
          .toList(growable: false);
      final early = mozeSuggestPreferenceFromHistory(
        seenValues: [
          for (final e in events)
            if (e.earlyArrivalMinutes > 0) e.earlyArrivalMinutes,
        ],
        kind: MozePrefKind.earlyArrival,
        id: 'pref_suggest_early_${widget.workspaceScope.hashCode}',
        workspace: widget.workspaceScope,
        nowMs: now,
      );
      final prep = mozeSuggestPreferenceFromHistory(
        seenValues: [
          for (final e in events)
            if (e.prepMinutes > 0) e.prepMinutes,
        ],
        kind: MozePrefKind.prepTime,
        id: 'pref_suggest_prep_${widget.workspaceScope.hashCode}',
        workspace: widget.workspaceScope,
        nowMs: now,
      );
      final suggestions = [
        if (early != null) early,
        if (prep != null) prep,
      ];
      if (suggestions.isEmpty) {
        if (mounted) {
          mozeV070Report(
            context,
            mozeV070Label(
              context,
              'No repeated preference yet. It takes at least two matching arrangements.',
              '暂时没有重复出现的偏好；至少需要两项一致的安排才会建议。',
            ),
          );
        }
        return;
      }
      await _store.saveSuggestedPreferences(
        widget.workspaceScope,
        suggestions,
      );
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Added ${suggestions.length} inactive suggestion(s). Confirm one before it affects future plans.',
            '已添加 ${suggestions.length} 条未启用建议；确认后才会影响以后安排。',
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not create suggestions', '无法生成偏好建议'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Set<String> get _ignoredOnceIds {
    final s = _store.assistantSettingsFor(widget.workspaceScope);
    if ((s['ignorePreferenceOnceSessionMs'] as num?)?.toInt() != _store.sessionBootMs) return const {};
    return {for (final e in (s['ignorePreferenceOnceIds'] as List? ?? const [])) '$e'};
  }

  Future<void> _toggleIgnoreThisRun(String id) async {
    final toggled = <String>{..._ignoredOnceIds};
    if (toggled.contains(id)) { toggled.remove(id); } else { toggled.add(id); }
    await _store.updateAssistantSettings(widget.workspaceScope, {
      'ignorePreferenceOnceIds': toggled.toList(),
      'ignorePreferenceOnceSessionMs': _store.sessionBootMs,
    });
    if (mounted) {
      setState(() {});
      mozeV070Report(context, toggled.contains(id) ? '本条偏好仅本次会话不使用，重启应用后自动恢复' : '已恢复本条偏好在本次会话生效');
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _store.prefsFor(widget.workspaceScope);
    final scheme = Theme.of(context).colorScheme;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    return MozeV070PageScaffold(
      title: mozeV070Label(context, 'Personal preferences', '个人偏好'),
      actions: [
        IconButton(
          key: const ValueKey('v070-pref-suggest'),
          tooltip: mozeV070Label(
              context, 'Suggest from recent arrangements', '从近期安排生成建议'),
          onPressed:
              _busyId == null ? () => unawaited(_suggestFromRecent()) : null,
          icon: const Icon(Icons.auto_awesome_outlined),
        ),
        IconButton(
          key: const ValueKey('v070-pref-add'),
          tooltip: mozeV070Label(context, 'Add preference', '新增偏好'),
          onPressed: () => _addOrEdit(),
          icon: const Icon(Icons.add_rounded),
        ),
      ],
      child: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          MozeV070StoreFailureNotice(
            store: _store,
            workspace: widget.workspaceScope,
            onRetry: () => unawaited(_store.retryLoad(widget.workspaceScope)),
          ),
          if (prefs.isEmpty)
            MozeV070Empty(
              icon: Icons.tune_outlined,
              title: mozeV070Label(context, 'No preferences yet', '还没有个人偏好'),
              message: mozeV070Label(
                context,
                'For example, arrive 10 minutes early for meetings. Suggestions require confirmation, and credentials or private addresses are never saved.',
                '比如每次开会提前 10 分钟到。建议经你确认才生效，凭据与私人地址不会被保存为偏好。',
              ),
              action: FilledButton.tonalIcon(
                onPressed: () => _addOrEdit(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(mozeV070Label(context, 'Add preference', '新增偏好')),
              ),
            )
          else
            MozeV070Section(
              title: mozeV070Label(context, 'Saved preferences', '已保存的偏好'),
              subtitle: mozeV070Label(
                context,
                'One-off entries override global ones only for their bound event. Project entries apply only to that project.',
                '“仅本次”只覆盖绑定事项；项目偏好只作用于对应项目；其余按通用偏好生效。',
              ),
              children: [
                for (final p in prefs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: MozeV070IslandSurface(
                      key: ValueKey('v070-pref-${p.id}'),
                      tone: p.active
                          ? MozeV070IslandTone.normal
                          : MozeV070IslandTone.subtle,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        p.label ??
                                            mozeV070PrefKindLabel(
                                                context, p.kind),
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleSmall,
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        p.kind == MozePrefKind.quietHours
                                            ? mozeV070Label(
                                                context,
                                                'Quiet ${_mozeV070PreferenceValueDisplay(context, p.kind, p.value)}',
                                                '安静时段 ${_mozeV070PreferenceValueDisplay(context, p.kind, p.value)}',
                                              )
                                            : mozeV070Label(
                                                context,
                                                '${mozeV070PrefKindLabel(context, p.kind)}: ${_mozeV070PreferenceValueDisplay(context, p.kind, p.value)}',
                                                '${mozeV070PrefKindLabel(context, p.kind)}：${_mozeV070PreferenceValueDisplay(context, p.kind, p.value)}',
                                              ),
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                Wrap(
                                  spacing: 4,
                                  children: [
                                    MozeV070StatusPill(
                                      label: mozeV070PrefScopeLabel(
                                          context, p.scope),
                                    ),
                                    MozeV070StatusPill(
                                      label: p.source ==
                                              MozePrefSource.suggested
                                          ? mozeV070Label(
                                              context, 'Suggested', '对话建议')
                                          : mozeV070Label(
                                              context, 'You set it', '你设置的'),
                                      tone: p.source == MozePrefSource.suggested
                                          ? MozeTone.attention
                                          : MozeTone.active,
                                    ),
                                  ],
                                ),
                              ]),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              if (p.projectId != null)
                                Text(
                                  mozeV070Label(
                                      context,
                                      'Project ${p.projectId}',
                                      '项目 ${p.projectId}'),
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              if (p.eventId != null)
                                Text(
                                  mozeV070Label(context, 'Event ${p.eventId}',
                                      '事项 ${p.eventId}'),
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              if (p.expiresAtMs != null)
                                Text(
                                  mozeV070Label(
                                    context,
                                    'Expires ${mozeV070DateTimeText(p.expiresAtMs!, tz)}',
                                    '到期 ${mozeV070DateTimeText(p.expiresAtMs!, tz)}',
                                  ),
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                            ],
                          ),
                          if (p.sourceRef != null &&
                              p.sourceRef!.trim().isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              mozeV070Label(
                                context,
                                'Source: ${p.sourceRef}',
                                '来源：${p.sourceRef}',
                              ),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                          if (p.expiresAtMs != null &&
                              p.expiresAtMs! <=
                                  DateTime.now().millisecondsSinceEpoch) ...[
                            const SizedBox(height: 4),
                            Text(
                              mozeV070Label(
                                  context, 'Expired · inactive', '已过期 · 不再生效'),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: scheme.error),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              TextButton(
                                key: ValueKey('v070-pref-ignore-run-${p.id}'),
                                onPressed: _busyId == null
                                    ? () => unawaited(_toggleIgnoreThisRun(p.id))
                                    : null,
                                child: Text(_ignoredOnceIds.contains(p.id)
                                    ? mozeV070Label(context, 'Use this run', '本次恢复使用')
                                    : mozeV070Label(context, 'Skip this run only', '仅本次不用')),
                              ),
                              OutlinedButton(
                                key: ValueKey('v070-pref-toggle-${p.id}'),
                                onPressed: _busyId == null
                                    ? () => unawaited(_toggle(p))
                                    : null,
                                child: Text(
                                  p.status == 'active'
                                      ? mozeV070Label(context, 'Pause', '暂时不用')
                                      : p.source == MozePrefSource.suggested &&
                                              p.status != 'active'
                                          ? mozeV070Label(context,
                                              'Confirm & enable', '确认启用')
                                          : mozeV070Label(
                                              context, 'Enable', '启用'),
                                ),
                              ),
                              TextButton(
                                key: ValueKey('v070-pref-edit-${p.id}'),
                                onPressed: _busyId == null
                                    ? () => _addOrEdit(p)
                                    : null,
                                child:
                                    Text(mozeV070Label(context, 'Edit', '修改')),
                              ),
                              TextButton(
                                key: ValueKey('v070-pref-forget-${p.id}'),
                                onPressed: _busyId == null
                                    ? () => unawaited(_forget(p))
                                    : null,
                                child: Text(
                                    mozeV070Label(context, 'Forget', '忘记')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          if (prefs.isNotEmpty) ...[
            if (widget.onOpenSchedule != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: OutlinedButton.icon(
                  onPressed: widget.onOpenSchedule,
                  icon: const Icon(Icons.event_repeat_outlined, size: 18),
                  label: Text(mozeV070Label(
                      context, 'Review schedules after changes', '查看受影响的个人安排')),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                mozeV070Label(
                  context,
                  'Suggestions need your approval. Removing a preference stops it applying to new events. Credentials, codes and private addresses are never saved as preferences.',
                  '建议经你确认才会生效。移除偏好后，新安排将不再使用它。凭据、验证码和私人地址不会被保存为偏好。',
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PreferenceEditorSheet extends StatefulWidget {
  const _PreferenceEditorSheet({
    required this.workspace,
    required this.newId,
    this.existing,
  });

  final String workspace;
  final String newId;
  final MozePreference? existing;

  @override
  State<_PreferenceEditorSheet> createState() => _PreferenceEditorSheetState();
}

class _PreferenceEditorSheetState extends State<_PreferenceEditorSheet> {
  late MozePrefKind _kind;
  late MozePrefScope _scope;
  late final TextEditingController _value;
  late final TextEditingController _label;
  late final TextEditingController _sourceRef;
  late final TextEditingController _projectId;
  late final TextEditingController _eventId;
  List<({String id, String label})> _projectOptions = const [];
  List<({String id, String label})> _eventOptions = const [];
  List<({String id, String label})> _deviceOptions = const [];
  bool _loadingProjects = false;
  bool _loadingDevices = false;
  bool _manualProject = false;
  bool _manualEvent = false;
  bool _manualDevice = false;
  String? _projectLoadError;
  String? _deviceLoadError;
  int _quietStart = 22;
  int _quietEnd = 7;
  int? _expiresAtMs;
  bool _locked = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _kind = e?.kind ?? MozePrefKind.earlyArrival;
    _scope = e?.scope ?? MozePrefScope.global;
    _value = TextEditingController(
      text: e == null
          ? (_kind == MozePrefKind.earlyArrival ? '10' : '')
          : e.kind == MozePrefKind.quietHours
              ? ''
              : '${e.value}',
    );
    if (e != null && e.kind == MozePrefKind.earlyArrival) {
      _value.text =
          e.value is num ? '${(e.value as num).toInt()}' : '${e.value}';
    }
    if (e != null && e.kind == MozePrefKind.prepTime) {
      _value.text =
          e.value is num ? '${(e.value as num).toInt()}' : '${e.value}';
    }
    if (e != null && e.kind == MozePrefKind.quietHours && e.value is Map) {
      final value = e.value as Map;
      final s = value['startHour'];
      final t = value['endHour'];
      if (s is num) _quietStart = s.toInt().clamp(0, 23);
      if (t is num) _quietEnd = t.toInt().clamp(0, 23);
    }
    _label = TextEditingController(text: e?.label ?? '');
    _sourceRef = TextEditingController(text: e?.sourceRef ?? '');
    _projectId = TextEditingController(text: e?.projectId ?? '');
    _eventId = TextEditingController(text: e?.eventId ?? '');
    _expiresAtMs = e?.expiresAtMs;
    _locked = e?.locked ?? false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(_loadEventOptions);
      unawaited(_loadProjects());
      unawaited(_loadDevices());
      unawaited(
          MozeAssistant700Store.shared.ensureLoaded(widget.workspace).then((_) {
        if (mounted) setState(_loadEventOptions);
      }));
    });
  }

  void _loadEventOptions() {
    final store = MozeAssistant700Store.shared;
    final options = <({String id, String label})>[];
    final seen = <String>{};
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    for (final event in store.eventsFor(widget.workspace)) {
      if (!event.active || event.id.trim().isEmpty) continue;
      if (!seen.add(event.id)) continue;
      options.add((
        id: event.id,
        label:
            '${event.title} · ${mozeV070DateTimeText(event.startAtMs, event.tzOffsetMinutes, date: true)}',
      ));
    }
    for (final draft in store.draftsFor(widget.workspace)) {
      if (draft.confirmed || draft.id.trim().isEmpty) continue;
      if (!seen.add(draft.id)) continue;
      final when = draft.startAtMs ?? draft.deadlineAtMs;
      options.add((
        id: draft.id,
        label: [
          mozeV070Label(context, 'Draft', '草稿'),
          draft.title.trim().isEmpty
              ? mozeV070Label(context, 'Untitled item', '未命名事项')
              : draft.title.trim(),
          if (when != null) mozeV070DateTimeText(when, tz, date: true),
        ].join(' · '),
      ));
    }
    final existing = _eventId.text.trim();
    if (existing.isNotEmpty && !seen.contains(existing)) {
      options.insert(
        0,
        (
          id: existing,
          label: mozeV070Label(
              context, 'Current binding · $existing', '当前绑定 · $existing'),
        ),
      );
    }
    _eventOptions = options;
  }

  Future<void> _loadProjects() async {
    setState(() {
      _loadingProjects = true;
      _projectLoadError = null;
    });
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'mozeWorkbench', {'action': 'list'});
      if (!mounted) return;
      final options = <({String id, String label})>[];
      final seen = <String>{};
      final bots = res?['bots'];
      if (bots is List) {
        for (final rawBot in bots) {
          if (rawBot is! Map) continue;
          final botName = '${rawBot['name'] ?? ''}'.trim();
          final projects = rawBot['projects'];
          if (projects is! List) continue;
          for (final rawProject in projects) {
            if (rawProject is! Map) continue;
            final id = '${rawProject['id'] ?? ''}'.trim();
            if (id.isEmpty || !seen.add(id)) continue;
            final name = '${rawProject['name'] ?? ''}'.trim();
            options.add((
              id: id,
              label: botName.isEmpty
                  ? (name.isEmpty ? id : name)
                  : '${botName.isEmpty ? '' : '$botName · '}${name.isEmpty ? id : name}',
            ));
          }
        }
      }
      final existing = _projectId.text.trim();
      if (existing.isNotEmpty && !seen.contains(existing)) {
        options.insert(
          0,
          (
            id: existing,
            label: mozeV070Label(
                context, 'Current binding · $existing', '当前绑定 · $existing'),
          ),
        );
      }
      setState(() {
        _projectOptions = options;
        _loadingProjects = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingProjects = false;
        _projectLoadError = mozeV070FailureText(
          context,
          e,
          mozeV070Label(context, 'Could not load projects', '无法读取项目列表'),
        );
      });
    }
  }

  Future<void> _loadDevices() async {
    setState(() {
      _loadingDevices = true;
      _deviceLoadError = null;
    });
    try {
      final rows = await mozeFrontendChannel
          .invokeListMethod<Object?>('getComputerConnections')
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      final options = <({String id, String label})>[];
      final seen = <String>{};
      for (final raw in rows ?? const <Object?>[]) {
        if (raw is! Map) continue;
        final id = '${raw['id'] ?? ''}'.trim();
        if (id.isEmpty || !seen.add(id)) continue;
        final rawLabel = '${raw['label'] ?? raw['serverName'] ?? ''}'.trim();
        final label = rawLabel.isEmpty ? id : rawLabel;
        final online = raw['online'] == true;
        options.add((
          id: id,
          label:
              '$label${online ? '' : ' · ${mozeV070Label(context, 'offline', '离线')}'}',
        ));
      }
      final existing = _value.text.trim();
      if (existing.isNotEmpty && !seen.contains(existing)) {
        options.insert(
          0,
          (
            id: existing,
            label: mozeV070Label(
                context, 'Current binding · $existing', '当前绑定 · $existing'),
          ),
        );
      }
      setState(() {
        _deviceOptions = options;
        _loadingDevices = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDevices = false;
        _deviceLoadError = mozeV070FailureText(
          context,
          e,
          mozeV070Label(context, 'Could not load paired devices', '无法读取已配对设备'),
        );
      });
    }
  }

  @override
  void dispose() {
    _value.dispose();
    _label.dispose();
    _sourceRef.dispose();
    _projectId.dispose();
    _eventId.dispose();
    super.dispose();
  }

  Object _resolvedValue() {
    if (_kind == MozePrefKind.quietHours) {
      return {'startHour': _quietStart, 'endHour': _quietEnd};
    }
    if (_kind == MozePrefKind.earlyArrival || _kind == MozePrefKind.prepTime) {
      return int.tryParse(_value.text.trim()) ?? _value.text.trim();
    }
    return _value.text.trim();
  }

  void _save() {
    final value = _resolvedValue();
    final validation = mozePreferenceValidationError(_kind, value);
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    final label = _label.text.trim().isEmpty ? null : _label.text.trim();
    if (mozeIsSensitivePreferenceText('${label ?? ''} $value')) {
      setState(() => _error = mozeV070Label(
            context,
            'Credentials, passwords, addresses and private contact details are not stored as preferences.',
            '凭据、密码、完整住址和联系人隐私不会存成偏好。',
          ));
      return;
    }
    if (_scope == MozePrefScope.project && _projectId.text.trim().isEmpty) {
      setState(() => _error = mozeV070Label(context,
          'Choose the project this preference applies to', '请选择这条偏好适用的项目'));
      return;
    }
    if (_scope == MozePrefScope.oneOff && _eventId.text.trim().isEmpty) {
      setState(() => _error = mozeV070Label(
          context,
          'Choose the item this one-off preference applies to',
          '请选择这条仅本次偏好适用的事项'));
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final projectLabel = _projectOptions
        .where((option) => option.id == _projectId.text.trim())
        .map((option) => option.label)
        .firstOrNull;
    final eventLabel = _eventOptions
        .where((option) => option.id == _eventId.text.trim())
        .map((option) => option.label)
        .firstOrNull;
    final sourceNote = _sourceRef.text.trim().isNotEmpty
        ? _sourceRef.text.trim()
        : _scope == MozePrefScope.project && projectLabel != null
            ? '${mozeV070Label(context, 'Project', '项目')} · $projectLabel'
            : _scope == MozePrefScope.oneOff && eventLabel != null
                ? '${mozeV070Label(context, 'Item', '事项')} · $eventLabel'
                : mozeV070Label(context, 'You set it', '你的设置');
    Navigator.pop(
      context,
      MozePreference(
        id: widget.existing?.id ?? widget.newId,
        kind: _kind,
        scope: _scope,
        source: MozePrefSource.explicit,
        value: value,
        createdAtMs: widget.existing?.createdAtMs ?? now,
        workspace: widget.workspace,
        projectId:
            _scope == MozePrefScope.project ? _projectId.text.trim() : null,
        eventId: _scope == MozePrefScope.oneOff ? _eventId.text.trim() : null,
        locked: _scope != MozePrefScope.oneOff && _locked,
        status: widget.existing?.status == 'disabled' ? 'disabled' : 'active',
        label: label,
        expiresAtMs: _expiresAtMs,
        sourceRef: sourceNote,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeV070Label(
              context,
              widget.existing == null ? 'Add preference' : 'Edit preference',
              widget.existing == null ? '新增偏好' : '修改偏好',
            ),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            mozeV070Label(
              context,
              'Only preferences with a real consumer affect schedules. This entry shows up as its provenance in previews.',
              '只有被实际功能读取的偏好才会影响安排；预览里会标出这条偏好的来源。',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<MozePrefKind>(
            key: const ValueKey('v070-pref-kind'),
            initialValue: _kind,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'Preference type', '偏好类型'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final kind in MozePrefKind.values)
                DropdownMenuItem(
                  value: kind,
                  child: Text(mozeV070PrefKindLabel(context, kind)),
                ),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _kind = v;
                _error = null;
                if (v == MozePrefKind.earlyArrival && _value.text.isEmpty) {
                  _value.text = '10';
                }
                if (v == MozePrefKind.fileDestination &&
                    !const {'task', 'inbox'}.contains(_value.text.trim())) {
                  _value.text = 'task';
                }
              });
            },
          ),
          const SizedBox(height: 10),
          if (_kind == MozePrefKind.quietHours)
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  key: const ValueKey('v070-pref-quiet-start'),
                  initialValue: _quietStart,
                  decoration: InputDecoration(
                    labelText: mozeV070Label(context, 'Quiet from', '静音开始'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (var h = 0; h < 24; h++)
                      DropdownMenuItem(
                        value: h,
                        child: Text('${h.toString().padLeft(2, '0')}:00'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _quietStart = v);
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField<int>(
                  key: const ValueKey('v070-pref-quiet-end'),
                  initialValue: _quietEnd,
                  decoration: InputDecoration(
                    labelText: mozeV070Label(context, 'Quiet until', '静音结束'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (var h = 0; h < 24; h++)
                      DropdownMenuItem(
                        value: h,
                        child: Text('${h.toString().padLeft(2, '0')}:00'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _quietEnd = v);
                  },
                ),
              ),
            ])
          else if (_kind == MozePrefKind.fileDestination)
            DropdownButtonFormField<String>(
              key: const ValueKey('v070-pref-file-destination'),
              initialValue: () {
                final raw =
                    _value.text.trim().isEmpty ? 'task' : _value.text.trim();
                return raw;
              }(),
              decoration: InputDecoration(
                labelText: mozeV070Label(
                  context,
                  'Default destination for received files',
                  '收到文件的默认去向',
                ),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                DropdownMenuItem(
                  value: 'task',
                  child: Text(mozeV070Label(
                    context,
                    'Delegation task folder',
                    '委托任务文件夹（默认）',
                  )),
                ),
                DropdownMenuItem(
                  value: 'inbox',
                  child: Text(mozeV070Label(
                    context,
                    'App inbox',
                    '应用收件箱',
                  )),
                ),
                if (!const {'task', 'inbox'}.contains(_value.text.trim()) &&
                    _value.text.trim().isNotEmpty)
                  DropdownMenuItem(
                    value: _value.text.trim(),
                    child: Text(mozeV070Label(
                      context,
                      'Existing value: ${_value.text.trim()}',
                      '当前值：${_value.text.trim()}',
                    )),
                  ),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _value.text = v);
              },
            )
          else if (_kind == MozePrefKind.preferredDevice)
            if (_loadingDevices)
              const LinearProgressIndicator(
                  key: ValueKey('v070-pref-devices-loading'))
            else if (_deviceOptions.isNotEmpty && !_manualDevice)
              DropdownButtonFormField<String>(
                key: const ValueKey('v070-pref-device-picker'),
                isExpanded: true,
                initialValue: _deviceOptions
                        .any((option) => option.id == _value.text.trim())
                    ? _value.text.trim()
                    : null,
                decoration: InputDecoration(
                  labelText: mozeV070Label(context, 'Preferred device', '偏好设备'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final option in _deviceOptions)
                    DropdownMenuItem(
                      value: option.id,
                      child: Text(
                        option.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _value.text = value;
                    _error = null;
                  });
                },
              )
            else ...[
              if (_deviceOptions.isEmpty)
                MozeV070InlineNotice(
                  message: _deviceLoadError ??
                      mozeV070Label(
                        context,
                        'No paired computers are available yet.',
                        '目前还没有已配对电脑。',
                      ),
                  error: _deviceLoadError != null,
                  action: TextButton(
                    onPressed: () => unawaited(_loadDevices()),
                    child: Text(mozeV070Label(context, 'Retry', '重试')),
                  ),
                ),
              if (!_manualDevice)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('v070-pref-device-manual-toggle'),
                    onPressed: () => setState(() => _manualDevice = true),
                    child: Text(mozeV070Label(
                        context, 'Enter existing device ID', '填写已有设备编号')),
                  ),
                ),
              if (_manualDevice)
                MozeV070EditableField(
                  key: const ValueKey('v070-pref-device-manual'),
                  controller: _value,
                  label: mozeV070Label(context, 'Device ID', '设备编号'),
                ),
            ]
          else
            MozeV070EditableField(
              key: const ValueKey('v070-pref-value'),
              controller: _value,
              label: switch (_kind) {
                MozePrefKind.earlyArrival =>
                  mozeV070Label(context, 'Minutes early', '提前分钟数'),
                MozePrefKind.prepTime =>
                  mozeV070Label(context, 'Preparation minutes', '准备分钟数'),
                MozePrefKind.preferredDevice =>
                  mozeV070Label(context, 'Device name or scope', '设备名称或范围'),
                MozePrefKind.fileDestination => '',
                MozePrefKind.replyStyle =>
                  mozeV070Label(context, 'Reply style', '回复习惯'),
                MozePrefKind.quietHours => '',
              },
              keyboardType: _kind == MozePrefKind.earlyArrival ||
                      _kind == MozePrefKind.prepTime
                  ? TextInputType.number
                  : TextInputType.text,
            ),
          const SizedBox(height: 10),
          DropdownButtonFormField<MozePrefScope>(
            key: const ValueKey('v070-pref-scope'),
            initialValue: _scope,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'Applies to', '适用范围'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final s in MozePrefScope.values)
                DropdownMenuItem(
                  value: s,
                  child: Text(mozeV070PrefScopeLabel(context, s)),
                ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _scope = v);
            },
          ),
          if (_scope == MozePrefScope.project) ...[
            const SizedBox(height: 10),
            if (_loadingProjects)
              const LinearProgressIndicator(
                  key: ValueKey('v070-pref-projects-loading'))
            else if (_projectOptions.isNotEmpty && !_manualProject)
              DropdownButtonFormField<String>(
                key: const ValueKey('v070-pref-project-picker'),
                isExpanded: true,
                initialValue: _projectOptions
                        .any((option) => option.id == _projectId.text.trim())
                    ? _projectId.text.trim()
                    : null,
                decoration: InputDecoration(
                  labelText: mozeV070Label(context, 'Project', '适用项目'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final option in _projectOptions)
                    DropdownMenuItem(
                      value: option.id,
                      child: Text(
                        option.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _projectId.text = value;
                    _error = null;
                  });
                },
              )
            else ...[
              MozeV070InlineNotice(
                message: _projectLoadError ??
                    mozeV070Label(
                      context,
                      'No projects are available yet. Create one in Tasks / Projects first.',
                      '还没有可选项目，请先在“任务 / 项目”中创建。',
                    ),
                error: _projectLoadError != null,
                action: TextButton(
                  onPressed: () => unawaited(_loadProjects()),
                  child: Text(mozeV070Label(context, 'Retry', '重试')),
                ),
              ),
              if (_projectLoadError != null && !_manualProject)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('v070-pref-project-manual-toggle'),
                    onPressed: () => setState(() => _manualProject = true),
                    child: Text(mozeV070Label(
                        context, 'Enter existing ID', '填写已有项目编号')),
                  ),
                ),
              if (_manualProject)
                MozeV070EditableField(
                  key: const ValueKey('v070-pref-project'),
                  controller: _projectId,
                  label: mozeV070Label(context, 'Project ID', '项目 ID'),
                ),
            ],
          ],
          if (_scope == MozePrefScope.oneOff) ...[
            const SizedBox(height: 10),
            if (_eventOptions.isNotEmpty && !_manualEvent)
              DropdownButtonFormField<String>(
                key: const ValueKey('v070-pref-event-picker'),
                isExpanded: true,
                initialValue: _eventOptions
                        .any((option) => option.id == _eventId.text.trim())
                    ? _eventId.text.trim()
                    : null,
                decoration: InputDecoration(
                  labelText: mozeV070Label(context, 'Item', '适用事项'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final option in _eventOptions)
                    DropdownMenuItem(
                      value: option.id,
                      child: Text(
                        option.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _eventId.text = value;
                    _error = null;
                  });
                },
              )
            else ...[
              if (_eventOptions.isEmpty)
                MozeV070InlineNotice(
                  message: mozeV070Label(
                    context,
                    'No items are available yet. Create a draft or schedule first.',
                    '还没有可选事项，请先创建草稿或日程。',
                  ),
                  action: TextButton(
                    key: const ValueKey('v070-pref-event-refresh'),
                    onPressed: () => setState(_loadEventOptions),
                    child: Text(mozeV070Label(context, 'Refresh', '刷新')),
                  ),
                ),
              if (_manualEvent)
                MozeV070EditableField(
                  key: const ValueKey('v070-pref-event'),
                  controller: _eventId,
                  label: mozeV070Label(context, 'Item ID', '事项 ID'),
                )
              else
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('v070-pref-event-manual-toggle'),
                    onPressed: () => setState(() => _manualEvent = true),
                    child: Text(mozeV070Label(
                        context, 'Enter an existing ID', '填写已有事项编号')),
                  ),
                ),
            ],
          ],
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-pref-label'),
            controller: _label,
            label:
                mozeV070Label(context, 'Display label (optional)', '显示名称（可选）'),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-pref-source'),
            controller: _sourceRef,
            label: mozeV070Label(context, 'Source note', '来源说明'),
          ),
          if (_scope != MozePrefScope.oneOff) ...[
            const SizedBox(height: 4),
            SwitchListTile(
              key: const ValueKey('v070-pref-lock'),
              contentPadding: EdgeInsets.zero,
              title: Text(
                mozeV070Label(
                  context,
                  'Lock this scope',
                  '锁定这个范围',
                ),
              ),
              subtitle: Text(
                mozeV070Label(
                  context,
                  'A locked project preference overrides a conflicting global preference. A locked global preference overrides unlocked project values. Safety and permissions always win.',
                  '锁定的项目偏好会优先于冲突的通用偏好；锁定的通用偏好会优先于未锁定的项目值。设备和安全权限始终优先。',
                ),
              ),
              value: _locked,
              onChanged: (value) => setState(() {
                _locked = value;
                _error = null;
              }),
            ),
          ],
          const SizedBox(height: 10),
          ListTile(
            key: const ValueKey('v070-pref-expiry'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: Text(
              _expiresAtMs == null
                  ? mozeV070Label(context, 'No expiry', '不过期')
                  : mozeV070DateTimeText(_expiresAtMs!, tz),
            ),
            trailing: _expiresAtMs == null
                ? const Icon(Icons.chevron_right)
                : IconButton(
                    tooltip: mozeV070Label(context, 'Clear expiry', '清除到期时间'),
                    onPressed: () => setState(() => _expiresAtMs = null),
                    icon: const Icon(Icons.close),
                  ),
            onTap: () async {
              final next = await mozeV070PickDateTime(
                context,
                initialMs: _expiresAtMs ??
                    DateTime.now()
                        .add(const Duration(days: 7))
                        .millisecondsSinceEpoch,
                tzOffsetMinutes: tz,
              );
              if (next != null && mounted) setState(() => _expiresAtMs = next);
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(_error!,
                key: const ValueKey('v070-pref-error'),
                style: TextStyle(color: scheme.error)),
          ],
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-pref-save'),
                onPressed: _save,
                child: Text(mozeV070Label(context, 'Save preference', '保存偏好')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class MozeV070PreferenceRoutePage extends StatelessWidget {
  const MozeV070PreferenceRoutePage({super.key, required this.workspaceScope});

  final String workspaceScope;

  @override
  Widget build(BuildContext context) {
    return MozeV070PreferencesPage(
      workspaceScope: workspaceScope,
      onOpenSchedule: () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => MozeV070SchedulePage(workspaceScope: workspaceScope),
        ),
      ),
    );
  }
}
