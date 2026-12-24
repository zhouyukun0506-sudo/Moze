// Moze 0.7.0 F2/F3 personal schedule, todos, ICS import, device calendar
// consent, conflict preview/reschedule and verified OS writes.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../widgets/moze_product_components.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'island_shell_700.dart';
import 'v070_intake.dart';
import 'v070_platform.dart';
import 'v070_ui_common.dart';

String _schedulePrefScopeLabel(
  BuildContext context,
  MozePrefScope scope,
) =>
    switch (scope) {
      MozePrefScope.global => mozeV070Label(context, 'Global', '通用'),
      MozePrefScope.project => mozeV070Label(context, 'Project', '项目'),
      MozePrefScope.oneOff => mozeV070Label(context, 'This item only', '仅本次'),
    };

class MozeV070SchedulePage extends StatelessWidget {
  const MozeV070SchedulePage({
    super.key,
    required this.workspaceScope,
    this.focusEventId,
    this.focusTodoId,
  });

  final String workspaceScope;
  final String? focusEventId;
  final String? focusTodoId;

  @override
  Widget build(BuildContext context) {
    return MozeV070PageScaffold(
      title: mozeV070Label(context, 'My schedule', '个人安排'),
      child: MozeV070PersonalScheduleView(
        workspaceScope: workspaceScope,
        focusEventId: focusEventId,
        focusTodoId: focusTodoId,
      ),
    );
  }
}

class MozeV070PersonalScheduleView extends StatefulWidget {
  const MozeV070PersonalScheduleView({
    super.key,
    required this.workspaceScope,
    this.embedded = false,
    this.focusEventId,
    this.focusTodoId,
  });

  final String workspaceScope;
  final bool embedded;
  final String? focusEventId;
  final String? focusTodoId;

  @override
  State<MozeV070PersonalScheduleView> createState() =>
      _MozeV070PersonalScheduleViewState();
}

class _MozeV070PersonalScheduleViewState
    extends State<MozeV070PersonalScheduleView> {
  final _store = MozeAssistant700Store.shared;
  final _calendar = MozeV070CalendarService.shared;
  final ScrollController _scroll = ScrollController();
  final Map<String, GlobalKey> _eventKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _todoKeys = <String, GlobalKey>{};
  int _manualSeq = 0;
  bool _requestingCalendar = false;
  bool _showCalendars = false;
  String? _busyId;
  String? _expandedEventId;
  String? _highlightedTodoId;
  int _revealGeneration = 0;
  bool _focusRevealScheduled = false;
  bool _focusRevealDone = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _calendar.addListener(_changed);
    _expandedEventId = widget.focusEventId;
    _highlightedTodoId =
        widget.focusEventId == null ? widget.focusTodoId : null;
    unawaited(_store.ensureLoaded(widget.workspaceScope));
    unawaited(_calendar.ensureLoaded(widget.workspaceScope));
  }

  @override
  void didUpdateWidget(covariant MozeV070PersonalScheduleView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspaceScope != widget.workspaceScope) {
      _expandedEventId = widget.focusEventId;
      _highlightedTodoId =
          widget.focusEventId == null ? widget.focusTodoId : null;
      _focusRevealScheduled = false;
      _focusRevealDone = false;
      _revealGeneration++;
      unawaited(_store.ensureLoaded(widget.workspaceScope));
      unawaited(_calendar.ensureLoaded(widget.workspaceScope));
    } else if (oldWidget.focusEventId != widget.focusEventId ||
        oldWidget.focusTodoId != widget.focusTodoId) {
      _expandedEventId = widget.focusEventId;
      _highlightedTodoId =
          widget.focusEventId == null ? widget.focusTodoId : null;
      _focusRevealScheduled = false;
      _focusRevealDone = false;
      _revealGeneration++;
    }
  }

  @override
  void dispose() {
    _revealGeneration++;
    _store.removeListener(_changed);
    _calendar.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
  }

  GlobalKey _eventKey(String id) => _eventKeys.putIfAbsent(id, GlobalKey.new);
  GlobalKey _todoKey(String id) => _todoKeys.putIfAbsent(id, GlobalKey.new);

  MozeScheduleEvent? _resolveEventTarget(
    List<MozeScheduleEvent> upcoming,
    String? ref,
  ) {
    final targetId = ref?.trim();
    if (targetId == null || targetId.isEmpty) return null;
    for (final e in upcoming) {
      if (e.id == targetId) return e;
    }
    for (final e in upcoming) {
      if (e.id.split('#occ#').first == targetId ||
          e.recurrenceSourceId == targetId) {
        return e;
      }
    }
    return null;
  }

  MozeLocalTodo? _resolveTodoTarget(
    List<MozeLocalTodo> todos,
    String? ref,
  ) {
    final targetId = ref?.trim();
    if (targetId == null || targetId.isEmpty) return null;
    for (final t in todos) {
      if (t.id == targetId) return t;
    }
    return null;
  }

  void _scheduleFocusReveal(GlobalKey? targetKey) {
    if (_focusRevealDone ||
        _focusRevealScheduled ||
        targetKey == null ||
        !_store.isLoaded(widget.workspaceScope)) {
      return;
    }
    _focusRevealScheduled = true;
    final gen = ++_revealGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusRevealScheduled = false;
      if (!mounted || gen != _revealGeneration) return;
      _focusRevealDone = true;
      unawaited(_revealKeyWhenReady(targetKey, gen));
    });
  }

  void _jumpToEvent(String eventId) {
    _focusRevealDone = true;
    _focusRevealScheduled = false;
    final gen = ++_revealGeneration;
    setState(() {
      _expandedEventId = eventId;
      _highlightedTodoId = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_revealKeyWhenReady(_eventKey(eventId), gen));
    });
  }

  void _jumpToTodo(String todoId) {
    _focusRevealDone = true;
    _focusRevealScheduled = false;
    final gen = ++_revealGeneration;
    setState(() {
      _highlightedTodoId = todoId;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_revealKeyWhenReady(_todoKey(todoId), gen));
    });
  }

  Future<void> _revealKeyWhenReady(GlobalKey targetKey, int gen) async {
    if (!mounted || gen != _revealGeneration) return;
    final reduced = MediaQuery.disableAnimationsOf(context);
    Future<void> nextFrame() {
      final completer = Completer<void>();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!completer.isCompleted) completer.complete();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
      return completer.future;
    }

    var jumpedToTop = false;
    for (var step = 0;
        step < 60 && mounted && gen == _revealGeneration;
        step++) {
      if (targetKey.currentContext != null) break;
      if (!_scroll.hasClients) {
        await nextFrame();
        continue;
      }
      final pos = _scroll.position;
      final delta = (pos.viewportDimension * 0.75).clamp(160.0, 480.0);
      final next = (pos.pixels + delta).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      if ((next - pos.pixels).abs() < 1.0) {
        if (!jumpedToTop && pos.pixels > pos.minScrollExtent + 1.0) {
          jumpedToTop = true;
          _scroll.jumpTo(pos.minScrollExtent);
          await nextFrame();
          continue;
        }
        break;
      }
      _scroll.jumpTo(next);
      await nextFrame();
    }
    if (!mounted || gen != _revealGeneration) return;
    final targetContext = targetKey.currentContext;
    if (targetContext == null || !targetContext.mounted) return;
    await Scrollable.ensureVisible(
      targetContext,
      duration: reduced ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: 0.15,
    );
    if (!mounted || gen != _revealGeneration || reduced) return;
    await nextFrame();
    if (!mounted || gen != _revealGeneration) return;
    final settledContext = targetKey.currentContext;
    if (settledContext != null && settledContext.mounted) {
      await Scrollable.ensureVisible(
        settledContext,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        alignment: 0.15,
      );
    }
  }

  Future<bool> _guard(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not save this change', '无法保存这次修改'),
          ),
          error: true,
        );
      }
      return false;
    }
  }

  bool _isGeneratedOccurrence(MozeScheduleEvent event) =>
      event.id.contains('#occ#');

  MozeScheduleEvent _storedEventFor(MozeScheduleEvent event) {
    if (!_isGeneratedOccurrence(event)) {
      return _store.eventById(widget.workspaceScope, event.id) ?? event;
    }
    final baseId = event.id.split('#occ#').first;
    return _store.eventById(widget.workspaceScope, baseId) ?? event;
  }

  int _occurrenceStart(MozeScheduleEvent event) =>
      int.tryParse(event.id.split('#occ#').last) ?? event.startAtMs;

  Future<void> _requestCalendar() async {
    if (_requestingCalendar) return;
    setState(() => _requestingCalendar = true);
    try {
      final res = await _calendar.requestPermission();
      if (!mounted) return;
      if (res['readGranted'] != true && res['writeGranted'] != true) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Calendar access was not granted. Local schedule and ICS import still work.',
            '未授予系统日历权限；本地安排和 .ics 导入仍可用。',
          ),
          error: true,
        );
      } else {
        await _calendar.refresh(workspace: widget.workspaceScope);
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(
                context, 'Could not request calendar access', '无法请求系统日历权限'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _requestingCalendar = false);
    }
  }

  Future<void> _newEvent() async {
    final result = await showModalBottomSheet<MozeScheduleEvent>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            0, 0, 0, MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: _NewScheduleEventSheet(
          workspace: widget.workspaceScope,
          manualId:
              'manual_${DateTime.now().microsecondsSinceEpoch}_${++_manualSeq}',
        ),
      ),
    );
    if (!mounted || result == null) return;
    mozeV070Report(
      context,
      mozeV070Label(
        context,
        'Saved locally${result.deviceEventId != null ? " and verified in the device calendar" : ""}',
        '已保存到本机${result.deviceEventId != null ? "，并已回读核对系统日历" : ""}',
      ),
    );
  }

  Future<void> _newTodo() async {
    final result = await showModalBottomSheet<_TodoDraft>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            0, 0, 0, MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: const _NewTodoSheet(),
      ),
    );
    if (!mounted || result == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final todo = MozeLocalTodo(
      id: 'todo_${now}_${++_manualSeq}',
      workspace: widget.workspaceScope,
      title: result.title,
      createdAtMs: now,
      notes: result.notes,
      dueAtMs: result.dueAtMs,
    );
    final ok =
        await _guard(() => _store.upsertTodo(widget.workspaceScope, todo));
    if (ok && mounted) {
      mozeV070Report(context, mozeV070Label(context, 'Todo saved', '待办已保存'));
    }
  }

  Future<void> _importIcs() async {
    final raw = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            0, 0, 0, MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: const _IcsImportSheet(),
      ),
    );
    if (!mounted || raw == null || raw.trim().isEmpty) return;
    try {
      final added = await _store.importIcs(
        widget.workspaceScope,
        raw,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      );
      if (mounted) {
        mozeV070Report(
          context,
          added == 0
              ? mozeV070Label(context, 'These events are already imported',
                  '这些日程已导入过，未重复创建')
              : mozeV070Label(
                  context,
                  'Imported $added event(s) as local-only. No sync was started.',
                  '已导入 $added 项日程（仅本机，不保持同步）。',
                ),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(context, e,
              mozeV070Label(context, 'ICS import failed', 'ICS 导入失败')),
          error: true,
        );
      }
    }
  }

  Future<void> _reschedule(MozeScheduleEvent event) async {
    final updated = await showModalBottomSheet<MozeScheduleEvent>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            0, 0, 0, MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: _RescheduleSheet(
          workspace: widget.workspaceScope,
          event: event,
        ),
      ),
    );
    if (!mounted || updated == null) return;
    setState(() => _expandedEventId = updated.id);
    mozeV070Report(
      context,
      mozeV070Label(
        context,
        'Rescheduled to ${mozeV070DateTimeText(updated.startAtMs, updated.tzOffsetMinutes)}',
        '已改到 ${mozeV070DateTimeText(updated.startAtMs, updated.tzOffsetMinutes)}',
      ),
    );
  }

  Future<void> _undoReschedule() async {
    final ok = await _guard(() => _store.undoReschedule(widget.workspaceScope));
    if (ok && mounted) {
      mozeV070Report(
          context, mozeV070Label(context, 'Reschedule undone', '已撤销本轮改排'));
    }
  }

  Future<void> _showPreferenceProvenance(
    String? prefId,
    String fallbackLabel,
  ) async {
    final pref = prefId == null
        ? null
        : _store
            .prefsFor(widget.workspaceScope)
            .where((p) => p.id == prefId)
            .firstOrNull;
    if (pref == null) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title:
              Text(mozeV070Label(dialogContext, 'Preference source', '偏好来源')),
          content: Text(fallbackLabel),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(mozeV070Label(dialogContext, 'Close', '关闭')),
            ),
          ],
        ),
      );
      return;
    }
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 4, 20, 20 + MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                mozeV070Label(sheetContext, 'Why this time?', '为什么是这个时间？'),
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                fallbackLabel,
                key: const ValueKey('v070-pref-provenance-label'),
                style: Theme.of(sheetContext).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                mozeV070Label(
                  sheetContext,
                  'Scope: ${_schedulePrefScopeLabel(sheetContext, pref.scope)} · Source: ${pref.sourceRef ?? mozeV070Label(sheetContext, "You set it", "你的设置")}',
                  '适用范围：${_schedulePrefScopeLabel(sheetContext, pref.scope)} · 来源：${pref.sourceRef ?? mozeV070Label(sheetContext, "You set it", "你的设置")}',
                ),
                style: Theme.of(sheetContext).textTheme.bodySmall,
              ),
              if (pref.expiresAtMs != null) ...[
                const SizedBox(height: 3),
                Text(
                  mozeV070Label(
                    sheetContext,
                    'Expires ${mozeV070DateTimeText(pref.expiresAtMs!, tz)} · ${pref.expiresAtMs! <= DateTime.now().millisecondsSinceEpoch ? "expired" : "active"}',
                    '到期 ${mozeV070DateTimeText(pref.expiresAtMs!, tz)} · ${pref.expiresAtMs! <= DateTime.now().millisecondsSinceEpoch ? "已过期" : "有效"}',
                  ),
                  style: Theme.of(sheetContext).textTheme.labelSmall,
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (pref.kind == MozePrefKind.earlyArrival ||
                      pref.kind == MozePrefKind.prepTime)
                    OutlinedButton(
                      key: const ValueKey('v070-pref-provenance-edit'),
                      onPressed: () async {
                        final edited = await _editNumericPreference(pref);
                        if (edited && sheetContext.mounted) {
                          Navigator.pop(sheetContext);
                          if (mounted) {
                            mozeV070Report(
                              context,
                              mozeV070Label(
                                context,
                                'Preference updated. Existing events were not silently changed; use “Recompute” to review them.',
                                '偏好已更新。旧安排没有被静默改写；可点“按当前偏好重算”检查。',
                              ),
                            );
                          }
                        }
                      },
                      child: Text(mozeV070Label(sheetContext, 'Edit', '修改')),
                    ),
                  OutlinedButton(
                    key: const ValueKey('v070-pref-provenance-toggle'),
                    onPressed: () async {
                      final next = pref.active ? 'disabled' : 'active';
                      await _guard(() => _store.setPreferenceStatus(
                          widget.workspaceScope, pref.id, next));
                      if (sheetContext.mounted) Navigator.pop(sheetContext);
                    },
                    child: Text(
                      pref.active
                          ? mozeV070Label(
                              sheetContext, 'Do not use for now', '暂时不用')
                          : mozeV070Label(sheetContext, 'Use again', '恢复使用'),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('v070-pref-provenance-forget'),
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: sheetContext,
                        builder: (dialogContext) => AlertDialog(
                          title: Text(mozeV070Label(dialogContext,
                              'Forget this preference?', '忘记这条偏好？')),
                          content: Text(mozeV070Label(
                            dialogContext,
                            'Existing confirmed arrangements stay as they are. You can review them with “Recompute from preferences”.',
                            '已确认的安排保持不变，可稍后用“按当前偏好重算”逐项检查。',
                          )),
                          actions: [
                            TextButton(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, false),
                              child: Text(
                                  mozeV070Label(dialogContext, 'Cancel', '取消')),
                            ),
                            FilledButton(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, true),
                              child: Text(
                                  mozeV070Label(dialogContext, 'Forget', '忘记')),
                            ),
                          ],
                        ),
                      );
                      if (ok == true) {
                        await _guard(() => _store.forgetPreference(
                            widget.workspaceScope, pref.id));
                        if (sheetContext.mounted) Navigator.pop(sheetContext);
                      }
                    },
                    child: Text(
                      mozeV070Label(sheetContext, 'Forget', '忘记'),
                      style: TextStyle(
                          color: Theme.of(sheetContext).colorScheme.error),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> _editNumericPreference(MozePreference pref) async {
    final text = TextEditingController(text: '${pref.value}');
    String? error;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setLocal) => AlertDialog(
          title: Text(mozeV070Label(
              dialogContext,
              pref.kind == MozePrefKind.earlyArrival
                  ? 'Minutes early'
                  : 'Preparation minutes',
              pref.kind == MozePrefKind.earlyArrival ? '提前分钟数' : '准备分钟数')),
          content: TextField(
            controller: text,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              errorText: error,
              border: const OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
            ),
            FilledButton(
              onPressed: () async {
                final n = int.tryParse(text.text.trim());
                final validation = mozePreferenceValidationError(pref.kind, n);
                if (validation != null) {
                  setLocal(() => error = validation);
                  return;
                }
                try {
                  await _store.upsertPreference(
                    widget.workspaceScope,
                    pref.copyWith(value: n),
                  );
                  if (dialogContext.mounted) {
                    Navigator.pop(dialogContext, true);
                  }
                } catch (e) {
                  setLocal(() => error = '$e');
                }
              },
              child: Text(mozeV070Label(dialogContext, 'Save', '保存')),
            ),
          ],
        ),
      ),
    );
    text.dispose();
    return result == true;
  }

  Future<void> _recomputeWithPreferences(MozeScheduleEvent event) async {
    if (_busyId != null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final draftId =
        event.id.startsWith('ev_') ? event.id.substring(3) : event.id;
    final draft = MozeActionDraft(
      id: draftId,
      workspace: widget.workspaceScope,
      rawText: event.title,
      receivedAtMs: now,
      tzOffsetMinutes: event.tzOffsetMinutes,
      title: event.title,
      startAtMs: event.startAtMs,
      endAtMs: event.endAtMs,
      location: event.location,
      travelMinutes: event.travelMinutes,
      // Null lets the same preference resolver used by preview and save
      // re-evaluate current preferences without copying old values forward.
      earlyArrivalMinutes: null,
      prepMinutes: null,
    );
    final preview = _store.previewDraftSchedule(
      widget.workspaceScope,
      draft,
      kind: MozeActionKind.schedule,
      nowMs: now,
    );
    if (preview.conflicts.isNotEmpty) {
      if (mounted) {
        mozeV070Report(context, preview.conflicts.first.message, error: true);
      }
      return;
    }
    final unchanged =
        preview.earlyArrivalMinutes == event.earlyArrivalMinutes &&
            preview.prepMinutes == event.prepMinutes &&
            preview.event.earlyPrefId == event.earlyPrefId &&
            preview.event.prepPrefId == event.prepPrefId;
    if (unchanged) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070Label(
              context, 'Already matches current preferences', '已与当前偏好一致'),
        );
      }
      return;
    }
    final tz = event.tzOffsetMinutes;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(
            dialogContext, 'Recompute this event?', '按当前偏好重算这项安排？')),
        content: Text(
          mozeV070Label(
            dialogContext,
            'Arrive ${mozeFormatLocalTime(event.startAtMs - event.earlyArrivalMinutes * 60000, tz)} → ${mozeFormatLocalTime(event.startAtMs - preview.earlyArrivalMinutes * 60000, tz)}\n'
                'Prep ${event.prepMinutes} → ${preview.prepMinutes} min\n'
                '${preview.earlySourceLabel} · ${preview.prepSourceLabel}\n'
                'Only this local event changes; its linked device calendar copy is not rewritten automatically.',
            '到场 ${mozeFormatLocalTime(event.startAtMs - event.earlyArrivalMinutes * 60000, tz)} → ${mozeFormatLocalTime(event.startAtMs - preview.earlyArrivalMinutes * 60000, tz)}\n'
                '准备 ${event.prepMinutes} → ${preview.prepMinutes} 分钟\n'
                '${preview.earlySourceLabel} · ${preview.prepSourceLabel}\n'
                '只修改本机这一项；关联的系统日历副本不会自动改写。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-recompute-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(dialogContext, 'Apply', '应用')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = event.id);
    try {
      final followUps = event.reminders
          .where((r) => r.kind == 'followup' || r.kind == 'custom')
          .toList(growable: false);
      final updated = event.copyWith(
        earlyArrivalMinutes: preview.earlyArrivalMinutes,
        prepMinutes: preview.prepMinutes,
        earlyPrefId: preview.event.earlyPrefId,
        prepPrefId: preview.event.prepPrefId,
        earlySourceLabel: preview.earlySourceLabel,
        prepSourceLabel: preview.prepSourceLabel,
        clearPreferenceLinks: true,
        reminders: [
          ...followUps,
          ...preview.event.reminders
              .where((r) => r.kind != 'followup' && r.kind != 'custom'),
        ],
      );
      await _store.upsertEvent(widget.workspaceScope, updated);
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070Label(context, 'Event recomputed from current preferences',
              '已按当前偏好重算这项安排'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not recompute', '无法重算')),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _syncSystemCalendar(MozeScheduleEvent event) async {
    if (_busyId != null) return;
    setState(() => _busyId = event.id);
    try {
      var resolved = _storedEventFor(event);
      if (resolved.recurrenceSourceId != null) {
        resolved = _store.eventById(
              widget.workspaceScope,
              resolved.recurrenceSourceId!,
            ) ??
            resolved;
      }
      if (_calendar.readOnlyMode ||
          _store.assistantSettingsFor(
                  widget.workspaceScope)['calendarReadOnly'] ==
              true) {
        mozeV070Report(
          context,
          mozeV070Label(
              context,
              'Calendar is in read-only mode; nothing was written.',
              '系统日历处于只读模式，未写入系统日历。'),
          error: true,
        );
        return;
      }
      var status = await _calendar.permissionStateOrRefresh();
      if (status['readGranted'] != true || status['writeGranted'] != true) {
        final requested = await _calendar.requestPermission();
        status = requested;
      }
      if (!mounted) return;
      if (status['readGranted'] != true || status['writeGranted'] != true) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Calendar read/write permission is required before writing.',
            '写入前需要系统日历读写权限。',
          ),
          error: true,
        );
        return;
      }
      if (_calendar.calendars.isEmpty) {
        await _calendar.refresh(workspace: widget.workspaceScope);
      }
      if (!mounted) return;
      final linkedCalendarId = resolved.deviceCalendarId;
      final writable = _calendar.calendars
          .where((c) =>
              !c.readOnly &&
              (linkedCalendarId == null || c.id == linkedCalendarId))
          .toList(growable: false);
      if (writable.isEmpty) {
        mozeV070Report(
          context,
          linkedCalendarId != null
              ? mozeV070Label(
                  context,
                  'The linked device calendar is no longer available or writable. Remove the old copy before writing to another calendar.',
                  '原系统日历已不可用或不可写；请先移除旧副本，再写入其他日历。',
                )
              : mozeV070Label(
                  context,
                  'No writable device calendar is available',
                  '没有可写的系统日历',
                ),
          error: true,
        );
        return;
      }
      final selected = linkedCalendarId ??
          writable.where((c) => c.primary).firstOrNull?.id ??
          writable.first.id;
      var choice = selected;
      final confirmed = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) {
          var local = choice;
          return StatefulBuilder(builder: (ctx, setSheet) {
            return SafeArea(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                children: [
                  Text(
                    mozeV070Label(
                        context, 'Write to device calendar', '写入系统日历'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    mozeV070Label(
                      context,
                      'Moze will write once, read the event back, and only report saved after verification.',
                      'Moze 会写入一次并回读核对，只有核对一致才显示已保存。',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (linkedCalendarId != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      mozeV070Label(
                        context,
                        'This copy is already linked to a device calendar. Its destination cannot be changed in place.',
                        '这份副本已绑定系统日历；不能在原地更改目标日历。',
                      ),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (writable.length == 1)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.event_available_rounded),
                      title: Text(writable.first.name),
                      subtitle: Text(
                        writable.first.account.isEmpty
                            ? writable.first.id
                            : writable.first.account,
                      ),
                    )
                  else
                    ...writable.map((c) => RadioListTile<String>(
                          value: c.id,
                          groupValue: local,
                          onChanged: (v) {
                            if (v != null) setSheet(() => local = v);
                          },
                          title: Text(c.name),
                          subtitle: Text(
                            c.account.isEmpty ? c.id : c.account,
                          ),
                        )),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(sheetContext),
                        child: Text(mozeV070Label(context, 'Cancel', '取消')),
                      ),
                      FilledButton(
                        key: const ValueKey('v070-calendar-write-confirm'),
                        onPressed: () => Navigator.pop(sheetContext, local),
                        child: Text(mozeV070Label(
                            context, 'Write this event', '写入这一项')),
                      ),
                    ],
                  ),
                ],
              ),
            );
          });
        },
      );
      if (confirmed == null || !mounted) return;
      choice = confirmed;

      Future<Map<String, Object?>> write({
        bool wholeSeries = false,
        bool confirmedSingle = false,
        bool confirmedShared = false,
      }) =>
          _calendar.writeEventToSystem(
            widget.workspaceScope,
            event,
            calendarId: choice,
            wholeSeries: wholeSeries,
            confirmedSingle: confirmedSingle,
            confirmedShared: confirmedShared,
            expectedStartAtMs: event.startAtMs,
          );

      var wholeSeries = false;
      var confirmedSingle = false;
      var confirmedShared = false;
      var res = await write();
      for (var guard = 0;
          guard < 4 &&
              res['ok'] != true &&
              res['status'] == 'requires_confirmation';
          guard++) {
        final reason = res['reason'] as String?;
        if (!mounted) return;
        if (reason == 'recurring_series') {
          final selectedScope = await showDialog<String>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(mozeV070Label(
                dialogContext,
                'Change a repeating event?',
                '修改重复日程？',
              )),
              content: Text(mozeV070Label(
                dialogContext,
                'Confirm whether to change the whole series or only this occurrence. Both choices update the system calendar.',
                '请确认修改整个系列还是仅本次；两种选择都会更新系统日历。',
              )),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
                ),
                OutlinedButton(
                  key: const ValueKey('v070-calendar-sync-single'),
                  onPressed: () => Navigator.pop(dialogContext, 'one'),
                  child: Text(
                      mozeV070Label(dialogContext, 'This occurrence', '仅本次')),
                ),
                FilledButton(
                  key: const ValueKey('v070-calendar-sync-series'),
                  onPressed: () => Navigator.pop(dialogContext, 'series'),
                  child: Text(
                      mozeV070Label(dialogContext, 'Whole series', '整个系列')),
                ),
              ],
            ),
          );
          if (selectedScope == null || !mounted) return;
          wholeSeries = selectedScope == 'series';
          confirmedSingle = selectedScope == 'one';
        } else {
          final ok = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(mozeV070Label(
                dialogContext,
                'Update a shared invitation?',
                '修改多人邀请？',
              )),
              content: Text(mozeV070Label(
                dialogContext,
                'Other people may receive an update. Confirm before writing.',
                '其他参与者可能收到变更通知。确认后才会写入。',
              )),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
                ),
                FilledButton(
                  key: const ValueKey('v070-calendar-sync-shared'),
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: Text(
                      mozeV070Label(dialogContext, 'Confirm update', '确认修改')),
                ),
              ],
            ),
          );
          if (ok != true || !mounted) return;
          confirmedShared = true;
        }
        res = await write(
          wholeSeries: wholeSeries,
          confirmedSingle: confirmedSingle,
          confirmedShared: confirmedShared,
        );
      }
      if (!mounted) return;
      if (res['ok'] == true && res['status'] == 'saved') {
        if (mounted) {
          mozeV070Report(
            context,
            mozeV070Label(
              context,
              'Device calendar write verified by read-back.',
              '系统日历写入已回读核对。',
            ),
          );
        }
      } else {
        mozeV070Report(
          context,
          (res['error'] as String?) ??
              mozeV070Label(context, 'Device calendar write was not confirmed',
                  '系统日历写入未确认'),
          error: true,
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(
                context, 'Device calendar operation failed', '系统日历操作失败'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _removeSystemEvent(MozeScheduleEvent event) async {
    final master = event.recurrenceSourceId != null
        ? (_store.eventById(widget.workspaceScope, event.recurrenceSourceId!) ??
            _storedEventFor(event))
        : _storedEventFor(event);
    final recurring = event.isRecurring || master.isRecurring;
    final singleContext =
        _isGeneratedOccurrence(event) || event.recurrenceSourceId != null;
    var wholeSeries = recurring && !singleContext;
    var confirmedSingle = false;
    final occurrenceStart = singleContext
        ? (event.originalOccurrenceStartMs ?? _occurrenceStart(event))
        : null;
    if (recurring && singleContext) {
      final scope = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(mozeV070Label(
            dialogContext,
            'Remove a repeating event?',
            '移除重复日程？',
          )),
          content: Text(mozeV070Label(
            dialogContext,
            'Choose whether to remove only this occurrence or the whole series from the device calendar. The local schedule stays.',
            '请选择只移除系统日历中的本次，还是整个系列；本机安排会保留。',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
            ),
            OutlinedButton(
              key: const ValueKey('v070-calendar-remove-occurrence'),
              onPressed: () => Navigator.pop(dialogContext, 'one'),
              child:
                  Text(mozeV070Label(dialogContext, 'This occurrence', '仅本次')),
            ),
            FilledButton(
              key: const ValueKey('v070-calendar-remove-series'),
              onPressed: () => Navigator.pop(dialogContext, 'series'),
              child: Text(mozeV070Label(dialogContext, 'Whole series', '整个系列')),
            ),
          ],
        ),
      );
      if (scope == null || !mounted) return;
      wholeSeries = scope == 'series';
      confirmedSingle = scope == 'one';
    } else {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(mozeV070Label(
            dialogContext,
            'Remove device calendar copy?',
            '移除系统日历副本？',
          )),
          content: Text(mozeV070Label(
            dialogContext,
            'Only the system calendar copy is removed; the local record and any received files stay.',
            '只移除系统日历里的副本；本机记录和已收到的文件都会保留。',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
            ),
            FilledButton(
              key: const ValueKey('v070-calendar-remove-confirm'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(mozeV070Label(dialogContext, 'Remove', '移除')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    try {
      var res = await _calendar.removeEventFromSystem(
        widget.workspaceScope,
        event,
        wholeSeries: wholeSeries,
        confirmedSingle: confirmedSingle,
        occurrenceStartAtMs: occurrenceStart,
      );
      for (var guard = 0;
          guard < 2 &&
              res['ok'] != true &&
              res['status'] == 'requires_confirmation';
          guard++) {
        if (!mounted) return;
        final shared = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(mozeV070Label(
                dialogContext, 'Remove shared event?', '移除多人事件？')),
            content: Text(mozeV070Label(
              dialogContext,
              'This event has other attendees and may notify them.',
              '这是多人事件，移除可能通知其他参与者。',
            )),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(mozeV070Label(dialogContext, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-calendar-remove-shared'),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(mozeV070Label(dialogContext, 'Remove', '确认移除')),
              ),
            ],
          ),
        );
        if (shared != true || !mounted) return;
        res = await _calendar.removeEventFromSystem(
          widget.workspaceScope,
          event,
          wholeSeries: wholeSeries,
          confirmedSingle: confirmedSingle,
          confirmedShared: true,
          occurrenceStartAtMs: occurrenceStart,
        );
      }
      if (!mounted) return;
      if (res['ok'] == true) {
        mozeV070Report(context,
            mozeV070Label(context, 'Removed from device calendar', '已从系统日历移除'));
      } else {
        mozeV070Report(
          context,
          (res['error'] as String?) ??
              mozeV070Label(context, 'Could not remove', '移除失败'),
          error: true,
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
              context, e, mozeV070Label(context, 'Could not remove', '移除失败')),
          error: true,
        );
      }
    }
  }

  Future<void> _completeEvent(MozeScheduleEvent event) async {
    final ok = await _guard(() async {
      if (_isGeneratedOccurrence(event)) {
        await _store.createRecurrenceException(
          widget.workspaceScope,
          event.id.split('#occ#').first,
          _occurrenceStart(event),
          status: 'done',
        );
      } else {
        await _store.setEventStatus(widget.workspaceScope, event.id, 'done');
      }
    });
    if (ok && mounted) {
      mozeV070Report(
        context,
        _isGeneratedOccurrence(event)
            ? mozeV070Label(context, 'This occurrence marked done', '本次已标记完成')
            : mozeV070Label(context, 'Marked done', '已标记完成'),
      );
    }
  }

  Future<void> _cancelEvent(MozeScheduleEvent event) async {
    var wholeSeries = false;
    if (_isGeneratedOccurrence(event)) {
      final choice = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(mozeV070Label(
              dialogContext, 'Cancel a repeating event', '取消重复日程')),
          content: Text(mozeV070Label(
            dialogContext,
            'Choose whether to cancel only this occurrence or the whole series.',
            '请选择只取消这一次，还是取消整个重复系列。',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(mozeV070Label(dialogContext, 'Keep', '保留')),
            ),
            OutlinedButton(
              key: const ValueKey('v070-cancel-occurrence'),
              onPressed: () => Navigator.pop(dialogContext, 'one'),
              child:
                  Text(mozeV070Label(dialogContext, 'This occurrence', '仅本次')),
            ),
            FilledButton(
              key: const ValueKey('v070-cancel-series'),
              onPressed: () => Navigator.pop(dialogContext, 'series'),
              child: Text(mozeV070Label(dialogContext, 'Whole series', '整个系列')),
            ),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      wholeSeries = choice == 'series';
    }
    final ok = await _guard(() async {
      if (_isGeneratedOccurrence(event) && !wholeSeries) {
        await _store.createRecurrenceException(
          widget.workspaceScope,
          event.id.split('#occ#').first,
          _occurrenceStart(event),
          status: 'cancelled',
        );
      } else {
        await _store.setEventStatus(
          widget.workspaceScope,
          wholeSeries ? event.id.split('#occ#').first : event.id,
          'cancelled',
        );
      }
    });
    if (ok && mounted) {
      mozeV070Report(
        context,
        _isGeneratedOccurrence(event) && !wholeSeries
            ? mozeV070Label(context, 'This occurrence cancelled', '本次安排已取消')
            : mozeV070Label(context, 'Local event cancelled', '本机安排已取消'),
      );
    }
  }

  Future<void> _editRecurrence(MozeScheduleEvent event) async {
    var stored = _storedEventFor(event);
    if (stored.recurrenceSourceId != null) {
      stored = _store.eventById(
            widget.workspaceScope,
            stored.recurrenceSourceId!,
          ) ??
          stored;
    }
    if (stored.source == 'device') {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Device calendar repetitions are read-only here. Change them in the system calendar app.',
            '系统日历里的重复日程在此只读；请到系统日历应用中修改。',
          ),
          error: true,
        );
      }
      return;
    }
    final rrule = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          0,
          0,
          0,
          MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: _RecurrenceSheet(
          initialRrule: stored.rrule,
          startAtMs: stored.startAtMs,
          tzOffsetMinutes: stored.tzOffsetMinutes,
        ),
      ),
    );
    if (!mounted || rrule == null) return;
    final clear = rrule.trim().isEmpty;
    if (!clear && rrule == (stored.rrule ?? '')) return;
    try {
      await _store.upsertEvent(
        widget.workspaceScope,
        stored.copyWith(
          rrule: clear ? null : rrule,
          clearRrule: clear,
        ),
      );
      if (mounted) {
        mozeV070Report(
          context,
          clear
              ? mozeV070Label(context, 'Repeat removed', '已取消重复')
              : mozeV070Label(context, 'Repeat pattern saved', '重复规则已保存'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not save repeat pattern', '无法保存重复规则'),
          ),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final scheme = Theme.of(context).colorScheme;
    final rawEvents = _store
        .eventsFor(widget.workspaceScope)
        .where((e) => e.active)
        .toList(growable: false);
    final events = mozeEffectiveOccurrences(
      rawEvents,
      fromMs: now - 24 * 3600 * 1000,
      toMs: now + 730 * 24 * 3600 * 1000,
      max: 600,
    )..sort((a, b) => a.startAtMs.compareTo(b.startAtMs));
    final todos =
        _store.todosFor(widget.workspaceScope).where((t) => t.active).toList();
    final deviceEvents = _calendar.deviceEvents
        .where((e) => e.workspace == widget.workspaceScope && e.active)
        .toList(growable: false)
      ..sort((a, b) => a.startAtMs.compareTo(b.startAtMs));
    final today = _store.todayItems(
      widget.workspaceScope,
      nowMs: now,
      tzOffsetMinutes: tz,
      externalEvents: deviceEvents,
    );
    final todayEvents = events
        .where((e) =>
            mozeLocalDayKey(e.startAtMs, e.tzOffsetMinutes) ==
            mozeLocalDayKey(now, tz))
        .toList(growable: false);
    final upcoming = events
        .where((e) => e.endAtMs >= now - 2 * 3600000)
        .take(20)
        .toList(growable: false);
    final pendingToday = today
        .where((i) => i.kind != 'schedule' && i.kind != 'source')
        .take(6)
        .toList(growable: false);
    final activeEventIds = {for (final e in upcoming) e.id};
    _eventKeys.removeWhere((id, _) => !activeEventIds.contains(id));
    final activeTodoIds = {for (final t in todos) t.id};
    _todoKeys.removeWhere((id, _) => !activeTodoIds.contains(id));
    final focusEvent = widget.focusEventId;
    final focusTodo = widget.focusTodoId;
    final focusEventMatch = _resolveEventTarget(upcoming, focusEvent);
    final focusTodoMatch =
        focusEvent == null ? _resolveTodoTarget(todos, focusTodo) : null;
    final effectiveExpandedEventId = focusEvent != null &&
            _expandedEventId == focusEvent &&
            focusEventMatch != null
        ? focusEventMatch.id
        : _expandedEventId;
    final effectiveHighlightedTodoId = _highlightedTodoId ?? focusTodoMatch?.id;
    final focusRevealKey = focusEventMatch != null
        ? _eventKey(focusEventMatch.id)
        : (focusTodoMatch != null ? _todoKey(focusTodoMatch.id) : null);
    _scheduleFocusReveal(focusRevealKey);
    final seenEventKeyIds = <String>{};
    final seenTodoKeyIds = <String>{};

    return ListView(
      key: const PageStorageKey('v070-personal-schedule'),
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(
        0,
        widget.embedded ? 4 : 0,
        0,
        28 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        MozeV070StoreFailureNotice(
          store: _store,
          workspace: widget.workspaceScope,
          onRetry: () => unawaited(_store.retryLoad(widget.workspaceScope)),
        ),
        if (_store.saveErrorOf(widget.workspaceScope) != null)
          const SizedBox.shrink(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: MozeV070ActionStrip(actions: [
            (
              id: 'v070-schedule-new',
              icon: Icons.add_rounded,
              label: mozeV070Label(context, 'New event', '新建安排'),
              run: _newEvent
            ),
            (
              id: 'v070-todo-new',
              icon: Icons.checklist_rounded,
              label: mozeV070Label(context, 'New todo', '新建待办'),
              run: _newTodo
            ),
            (
              id: 'v070-schedule-import-ics',
              icon: Icons.file_upload_outlined,
              label: mozeV070Label(context, 'Import .ics', '导入 .ics'),
              run: _importIcs
            ),
            if (_store.canUndoReschedule(widget.workspaceScope))
              (
                id: 'v070-schedule-undo',
                icon: Icons.undo_rounded,
                label: mozeV070Label(context, 'Undo reschedule', '撤销改排'),
                run: _undoReschedule
              ),
          ]),
        ),
        if (pendingToday.isNotEmpty)
          MozeV070Section(
            title: mozeV070Label(context, 'Up next', '接下来'),
            children: [
              for (final item in pendingToday)
                Builder(builder: (context) {
                  final targetEvent = item.actionKind == 'event' ||
                          item.actionKind == 'reminder'
                      ? _resolveEventTarget(upcoming, item.actionRef)
                      : null;
                  final targetTodo =
                      targetEvent == null && item.actionKind == 'todo'
                          ? _resolveTodoTarget(todos, item.actionRef)
                          : null;
                  final VoidCallback? onTap = targetEvent != null
                      ? () => _jumpToEvent(targetEvent.id)
                      : (targetTodo != null
                          ? () => _jumpToTodo(targetTodo.id)
                          : null);
                  final reachable = onTap != null;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: MozeV070IslandSurface(
                      key: ValueKey('v070-schedule-upnext-${item.id}'),
                      tone: MozeV070IslandTone.attention,
                      padding: EdgeInsets.zero,
                      child: InkWell(
                        onTap: onTap,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          child: Row(children: [
                            Icon(
                              item.kind == 'departure'
                                  ? Icons.directions_walk_rounded
                                  : item.kind == 'followup'
                                      ? Icons.fact_check_outlined
                                      : Icons.schedule_outlined,
                              size: 20,
                              color: scheme.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(item.title,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontFeatures: MozeStyle.figures,
                                          )),
                                  if (item.detail.trim().isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      item.detail,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                            fontFeatures: MozeStyle.figures,
                                          ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (reachable)
                              Icon(Icons.chevron_right_rounded,
                                  size: 18, color: scheme.onSurfaceVariant),
                          ]),
                        ),
                      ),
                    ),
                  );
                }),
            ],
          ),
        if (todos.isNotEmpty)
          MozeV070Section(
            title: mozeV070Label(context, 'Todos', '待办'),
            children: [
              for (final todo in todos)
                Builder(builder: (context) {
                  final highlighted = effectiveHighlightedTodoId == todo.id;
                  return Container(
                    key: seenTodoKeyIds.add(todo.id) ? _todoKey(todo.id) : null,
                    child: ListTile(
                      key: ValueKey('v070-todo-${todo.id}'),
                      selected: highlighted,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      selectedTileColor:
                          scheme.primaryContainer.withValues(alpha: 0.35),
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 10),
                      leading: Checkbox(
                        value: false,
                        onChanged: (v) async {
                          if (v != true) return;
                          final ok = await _guard(() => _store.completeTodo(
                              widget.workspaceScope, todo.id,
                              nowMs: DateTime.now().millisecondsSinceEpoch));
                          if (ok && context.mounted) {
                            mozeV070Report(
                                context,
                                mozeV070Label(
                                    context, 'Todo completed', '待办已完成'));
                          }
                        },
                      ),
                      title: Text(todo.title,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        todo.dueAtMs == null
                            ? mozeV070Label(context, 'No due time', '无截止时间')
                            : mozeV070Label(
                                context,
                                'Due ${mozeV070DateTimeText(todo.dueAtMs!, tz)}',
                                '截止 ${mozeV070DateTimeText(todo.dueAtMs!, tz)}',
                              ),
                      ),
                      trailing: IconButton(
                        tooltip: mozeV070Label(context, 'Delete todo', '删除待办'),
                        icon:
                            const Icon(Icons.delete_outline_rounded, size: 20),
                        onPressed: () async {
                          final ok = await _guard(() => _store.removeTodo(
                              widget.workspaceScope, todo.id));
                          if (ok && context.mounted) {
                            mozeV070Report(
                                context,
                                mozeV070Label(
                                    context, 'Todo deleted', '待办已删除'));
                          }
                        },
                      ),
                    ),
                  );
                }),
            ],
          ),
        if (upcoming.isNotEmpty)
          MozeV070Section(
            title: mozeV070Label(context, 'Agenda', '日程'),
            children: [
              for (final event in upcoming)
                Builder(builder: (context) {
                  final card = _eventCard(
                    context,
                    event,
                    tz,
                    isToday: todayEvents.contains(event),
                    expandedOverride: effectiveExpandedEventId == event.id,
                  );
                  return seenEventKeyIds.add(event.id)
                      ? KeyedSubtree(key: _eventKey(event.id), child: card)
                      : card;
                }),
            ],
          )
        else
          MozeV070Section(
            title: mozeV070Label(context, 'Agenda', '日程'),
            children: [
              MozeV070Empty(
                icon: Icons.event_available_outlined,
                title: mozeV070Label(context, 'No personal events', '还没有个人安排'),
                message: mozeV070Label(
                  context,
                  'Create an event, import an .ics file, or share a notice to Moze.',
                  '可以新建安排、导入 .ics，或把通知分享给 Moze。',
                ),
              ),
            ],
          ),
        MozeV070Section(
          title: mozeV070Label(context, 'Device calendar', '系统日历'),
          trailing: TextButton(
            key: const ValueKey('v070-calendar-toggle'),
            onPressed: () => setState(() => _showCalendars = !_showCalendars),
            child: Text(
              _showCalendars
                  ? mozeV070Label(context, 'Hide', '收起')
                  : mozeV070Label(context, 'Calendars', '选择日历'),
            ),
          ),
          children: [
            MozeV070IslandSurface(
              tone: MozeV070IslandTone.normal,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (!_calendar.readGranted && !_calendar.writeGranted)
                        MozeV070StatusPill(
                          label: mozeV070Label(
                            context,
                            'Not authorized · not counted as free',
                            '未授权读写 · 不当作空闲',
                          ),
                          tone: MozeTone.attention,
                          icon: Icons.lock_outline_rounded,
                        )
                      else ...[
                        MozeV070StatusPill(
                          label: _calendar.readGranted
                              ? mozeV070Label(context, 'Read allowed', '已允许读取')
                              : mozeV070Label(
                                  context, 'Read not granted', '未授权读取'),
                          tone: _calendar.readGranted
                              ? MozeTone.active
                              : MozeTone.attention,
                          icon: _calendar.readGranted
                              ? Icons.verified_outlined
                              : Icons.lock_outline_rounded,
                        ),
                        MozeV070StatusPill(
                          label: _calendar.writeGranted
                              ? mozeV070Label(context, 'Write allowed', '已允许写入')
                              : mozeV070Label(
                                  context, 'Write not granted', '未授权写入'),
                          tone: _calendar.writeGranted
                              ? MozeTone.active
                              : MozeTone.neutral,
                        ),
                      ],
                      if (_calendar.lastSyncAtMs != null)
                        Text(
                          mozeV070Label(
                            context,
                            'Last read ${mozeFormatLocalTime(_calendar.lastSyncAtMs!, tz)}',
                            '上次读取 ${mozeFormatLocalTime(_calendar.lastSyncAtMs!, tz)}',
                          ),
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                  if (_calendar.error != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _calendar.error == '未授权读取系统日历；不会把未授权当作空闲'
                          ? mozeV070Label(
                              context,
                              'Allow access to check conflicts in selected calendars.',
                              '授权后才能核对所选日历中的冲突。')
                          : _calendar.error!,
                      key: const ValueKey('v070-calendar-error'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: _calendar.readGranted
                              ? scheme.error
                              : scheme.onSurfaceVariant),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (!_calendar.readGranted || !_calendar.writeGranted)
                        FilledButton.tonalIcon(
                          key: const ValueKey('v070-calendar-request'),
                          onPressed:
                              _requestingCalendar ? null : _requestCalendar,
                          icon: _requestingCalendar
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.calendar_month_outlined,
                                  size: 18),
                          label: Text(mozeV070Label(
                              context, 'Allow calendar access', '授权日历访问')),
                        ),
                      FilterChip(
                        key: const ValueKey('v070-calendar-readonly-chip'),
                        label: Text(
                            mozeV070Label(context, 'Read-only mode', '只读模式')),
                        selected: _calendar.readOnlyMode,
                        onSelected: (selected) async {
                          await _calendar.setReadOnlyMode(
                              widget.workspaceScope, selected);
                          if (!context.mounted) return;
                          mozeV070Report(
                            context,
                            selected
                                ? mozeV070Label(
                                    context,
                                    'Calendar is read-only: writes are blocked, reading and reconciliation stay on.',
                                    '已开启只读模式：禁止写入系统日历，读取与对账保持开启。')
                                : mozeV070Label(
                                    context,
                                    'Calendar write mode enabled.',
                                    '已允许经确认的日历写入。'),
                          );
                        },
                      ),
                      TextButton.icon(
                        key: const ValueKey('v070-calendar-refresh'),
                        onPressed: _calendar.loading
                            ? null
                            : () => unawaited(_calendar.refresh(
                                workspace: widget.workspaceScope)),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(
                            mozeV070Label(context, 'Read selected', '读取所选')),
                      ),
                    ],
                  ),
                  if (_calendar.loading)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                ],
              ),
            ),
            if (_calendar.reconcileDiffs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  key: const ValueKey('v070-calendar-reconcile-diffs'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color:
                        scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        mozeV070Label(
                          context,
                          'System calendar reconciliation: ${_calendar.reconcileDiffs.length} difference(s)',
                          '系统日历对账：发现 ${_calendar.reconcileDiffs.length} 处差异（未自动覆盖）',
                        ),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      for (final d in _calendar.reconcileDiffs) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                  '${d.kindLabel(zh: Localizations.localeOf(context).languageCode.startsWith('zh'))} · ${d.title}',
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(fontWeight: FontWeight.w600)),
                              Text(d.summary,
                                  style:
                                      Theme.of(context).textTheme.labelSmall),
                              for (final f in d.fields)
                                Text('${f.label}：${f.before} → ${f.after}',
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            if (_showCalendars && _calendar.readGranted)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final cal in _calendar.calendars)
                          FilterChip(
                            key: ValueKey('v070-calendar-${cal.id}'),
                            label: Text(cal.name),
                            selected:
                                _calendar.selectedCalendarIds.contains(cal.id),
                            onSelected: (selected) => unawaited(
                              _calendar.setCalendarSelected(cal.id, selected),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        SizedBox(
                          width: 150,
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText:
                                  mozeV070Label(context, 'Past days', '读取过去'),
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<int>(
                                key: const ValueKey('v070-calendar-past-range'),
                                value: _calendar.readPastDays,
                                isDense: true,
                                isExpanded: true,
                                items: [
                                  for (final days in const [0, 1, 3, 7, 14, 30])
                                    DropdownMenuItem(
                                      value: days,
                                      child: Text(mozeV070Label(
                                        context,
                                        days == 0
                                            ? 'Today only'
                                            : '$days day(s)',
                                        days == 0 ? '仅今天' : '$days 天',
                                      )),
                                    ),
                                ],
                                onChanged: _calendar.loading
                                    ? null
                                    : (days) {
                                        if (days == null) return;
                                        unawaited(_calendar.setReadRange(
                                          pastDays: days,
                                          futureDays: _calendar.readFutureDays,
                                        ));
                                      },
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 150,
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText:
                                  mozeV070Label(context, 'Future days', '读取未来'),
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<int>(
                                key: const ValueKey(
                                    'v070-calendar-future-range'),
                                value: _calendar.readFutureDays,
                                isDense: true,
                                isExpanded: true,
                                items: [
                                  for (final days in const [
                                    1,
                                    3,
                                    7,
                                    14,
                                    30,
                                    60,
                                    90
                                  ])
                                    DropdownMenuItem(
                                      value: days,
                                      child: Text(
                                          '$days ${mozeV070Label(context, "day(s)", "天")}'),
                                    ),
                                ],
                                onChanged: _calendar.loading
                                    ? null
                                    : (days) {
                                        if (days == null) return;
                                        unawaited(_calendar.setReadRange(
                                          pastDays: _calendar.readPastDays,
                                          futureDays: days,
                                        ));
                                      },
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      mozeV070Label(
                        context,
                        'Only the selected calendars and this window are read. Changing the window refreshes the local busy/free mirror.',
                        '只读取所选日历和这个时间范围；更改范围后会刷新本机忙闲镜像。',
                      ),
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            if (deviceEvents.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final event in deviceEvents.take(8))
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Icon(
                    event.locked
                        ? Icons.lock_clock_outlined
                        : Icons.event_outlined,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  title: Text(event.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    '${mozeV070DateTimeText(event.startAtMs, tz)} – ${mozeFormatLocalTime(event.endAtMs, tz)}'
                    '${event.location == null || event.location!.isEmpty ? "" : " · ${event.location}"}'
                    ' · ${mozeV070Label(context, event.locked ? "Busy" : "Free", event.locked ? "忙碌" : "空闲")}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _eventCard(
    BuildContext context,
    MozeScheduleEvent event,
    int tz, {
    required bool isToday,
    bool? expandedOverride,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final expanded = expandedOverride ?? (_expandedEventId == event.id);
    final storedEvent = _storedEventFor(event);
    final timeline = mozeActionTimeline(MozeActionDraft(
      id: event.id,
      workspace: event.workspace,
      rawText: event.title,
      receivedAtMs: event.startAtMs,
      tzOffsetMinutes: event.tzOffsetMinutes,
      title: event.title,
      startAtMs: event.startAtMs,
      endAtMs: event.endAtMs,
      travelMinutes: event.travelMinutes,
      earlyArrivalMinutes: event.earlyArrivalMinutes,
      prepMinutes: event.prepMinutes,
    ));
    final reminders = event.reminders.where((r) => r.active).toList();
    final kindLabel = switch (event.kind) {
      MozeScheduleKind.fixed => mozeV070Label(context, 'Fixed', '固定'),
      MozeScheduleKind.todo => mozeV070Label(context, 'Todo', '待办'),
      MozeScheduleKind.focus => mozeV070Label(context, 'Focus', '专注'),
      MozeScheduleKind.prep => mozeV070Label(context, 'Prep', '准备'),
      MozeScheduleKind.travel => mozeV070Label(context, 'Travel', '路程'),
    };
    final sourceLabel = switch (event.source) {
      'ics' => mozeV070Label(context, 'ICS · local only', 'ICS · 仅本机'),
      'device' => mozeV070Label(context, 'Device calendar', '系统日历'),
      _ => storedEvent.deviceEventId != null
          ? mozeV070Label(context, 'Local + device verified', '本机 + 系统已核对')
          : mozeV070Label(context, 'Local only', '仅本机'),
    };
    final hasDeparture = timeline != null &&
        (event.travelMinutes > 0 || event.earlyArrivalMinutes > 0);
    final departText = hasDeparture
        ? mozeV070Label(
            context,
            'Leave ${mozeFormatLocalTime(timeline.departAtMs, event.tzOffsetMinutes)}',
            '${mozeFormatLocalTime(timeline.departAtMs, event.tzOffsetMinutes)} 出发',
          )
        : '';
    final locationText = event.location?.trim() ?? '';
    final primaryMeta = [
      '${mozeFormatLocalTime(event.startAtMs, event.tzOffsetMinutes)}–${mozeFormatLocalTime(event.endAtMs, event.tzOffsetMinutes)}',
      if (departText.isNotEmpty) departText,
      if (isToday) mozeV070Label(context, 'Today', '今天'),
    ];
    final secondaryMeta = [
      if (locationText.isNotEmpty) locationText,
      kindLabel,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: MozeV070IslandSurface(
        key: ValueKey('v070-schedule-event-${event.id}'),
        tone: MozeV070IslandTone.normal,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => setState(() {
                _focusRevealDone = true;
                _expandedEventId = expanded ? null : event.id;
              }),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 10, 14),
                child: Row(children: [
                  SizedBox(
                    width: MediaQuery.textScalerOf(context)
                        .scale(42)
                        .clamp(44.0, 66.0),
                    child: Column(children: [
                      Text(
                          mozeV070Label(
                              context,
                              MaterialLocalizations.of(context)
                                  .formatShortDate(mozeV070LocalWallClock(
                                      event.startAtMs, event.tzOffsetMinutes))
                                  .split(' ')
                                  .first,
                              '${mozeV070LocalWallClock(event.startAtMs, event.tzOffsetMinutes).month}月'),
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(color: scheme.primary)),
                      Text(
                          '${mozeV070LocalWallClock(event.startAtMs, event.tzOffsetMinutes).day}',
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(
                                  height: 1.15, fontWeight: FontWeight.w600)),
                    ]),
                  ),
                  Container(
                      width: 2,
                      height: 36,
                      margin:
                          const EdgeInsetsDirectional.only(start: 8, end: 14),
                      decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: .48),
                          borderRadius: BorderRadius.circular(2))),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                event.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (event.locked) ...[
                              const SizedBox(width: 6),
                              Icon(Icons.lock_outline,
                                  size: 14, color: scheme.onSurfaceVariant),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          primaryMeta.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontFeatures: MozeStyle.figures,
                                  ),
                        ),
                        if (secondaryMeta.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            secondaryMeta.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                          ),
                        ],
                        if (event.allDay ||
                            event.recurrenceSourceId != null ||
                            event.isRecurring ||
                            storedEvent.deviceEventId != null) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 3,
                            children: [
                              if (storedEvent.deviceEventId != null)
                                MozeV070StatusPill(
                                  label: mozeV070Label(
                                      context, 'Calendar synced', '已核对系统日历'),
                                  tone: MozeTone.active,
                                ),
                              if (event.allDay)
                                MozeV070StatusPill(
                                  label:
                                      mozeV070Label(context, 'All day', '全天'),
                                ),
                              if (event.recurrenceSourceId != null)
                                MozeV070StatusPill(
                                  label: mozeV070Label(
                                      context, 'Single exception', '单次例外'),
                                  tone: MozeTone.attention,
                                )
                              else if (event.isRecurring)
                                MozeV070StatusPill(
                                  label:
                                      mozeV070Label(context, 'Repeats', '重复'),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                ]),
              ),
            ),
            MozeV070InlineBody(
              expanded: expanded,
              onEscape: () => setState(() {
                _focusRevealDone = true;
                _expandedEventId = null;
              }),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        MozeV070StatusPill(label: sourceLabel),
                        if (event.earlyArrivalMinutes > 0)
                          MozeV070StatusPill(
                            label: mozeV070Label(
                                context,
                                'Arrive ${event.earlyArrivalMinutes} min early',
                                '提前 ${event.earlyArrivalMinutes} 分钟到'),
                          ),
                        if (event.travelMinutes > 0)
                          MozeV070StatusPill(
                            label: mozeV070Label(
                                context,
                                'Travel ${event.travelMinutes} min',
                                '路程 ${event.travelMinutes} 分钟'),
                          ),
                        if (event.prepMinutes > 0)
                          MozeV070StatusPill(
                            label: mozeV070Label(
                                context,
                                'Prep ${event.prepMinutes} min',
                                '准备 ${event.prepMinutes} 分钟'),
                          ),
                        if (event.earlyPrefId != null ||
                            event.earlyArrivalMinutes > 0)
                          ActionChip(
                            key: ValueKey('v070-event-early-pref-${event.id}'),
                            avatar: const Icon(Icons.tune_rounded, size: 14),
                            label: Text(
                              event.earlySourceLabel ??
                                  mozeV070Label(
                                    context,
                                    'Arrive ${event.earlyArrivalMinutes} min early',
                                    '提前 ${event.earlyArrivalMinutes} 分钟到',
                                  ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            onPressed: () => unawaited(
                              _showPreferenceProvenance(
                                event.earlyPrefId,
                                event.earlySourceLabel ??
                                    mozeV070Label(
                                      context,
                                      'Arrive ${event.earlyArrivalMinutes} min early',
                                      '提前 ${event.earlyArrivalMinutes} 分钟到',
                                    ),
                              ),
                            ),
                          ),
                        if (event.prepPrefId != null || event.prepMinutes > 0)
                          ActionChip(
                            key: ValueKey('v070-event-prep-pref-${event.id}'),
                            avatar: const Icon(Icons.tune_rounded, size: 14),
                            label: Text(
                              event.prepSourceLabel ??
                                  mozeV070Label(
                                    context,
                                    'Prep ${event.prepMinutes} min',
                                    '准备 ${event.prepMinutes} 分钟',
                                  ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            onPressed: () => unawaited(
                              _showPreferenceProvenance(
                                event.prepPrefId,
                                event.prepSourceLabel ??
                                    mozeV070Label(
                                      context,
                                      'Prep ${event.prepMinutes} min',
                                      '准备 ${event.prepMinutes} 分钟',
                                    ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (timeline != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        mozeV070Label(
                          context,
                          'Arrive ${mozeFormatLocalTime(timeline.arriveAtMs, event.tzOffsetMinutes)} · Depart ${mozeFormatLocalTime(timeline.departAtMs, event.tzOffsetMinutes)}${timeline.prepStartAtMs != null ? " · Prep ${mozeFormatLocalTime(timeline.prepStartAtMs!, event.tzOffsetMinutes)}" : ""}',
                          '到场 ${mozeFormatLocalTime(timeline.arriveAtMs, event.tzOffsetMinutes)} · 出发 ${mozeFormatLocalTime(timeline.departAtMs, event.tzOffsetMinutes)}${timeline.prepStartAtMs != null ? " · 准备 ${mozeFormatLocalTime(timeline.prepStartAtMs!, event.tzOffsetMinutes)}" : ""}',
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    if (reminders.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      for (final r in reminders)
                        Text(
                          '${mozeFormatLocalTime(r.atMs, event.tzOffsetMinutes)} · ${r.label.isEmpty ? mozeV070Label(context, "Reminder", "提醒") : r.label}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (!event.locked && event.source != 'device')
                          OutlinedButton.icon(
                            key: ValueKey('v070-event-reschedule-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () => unawaited(_reschedule(event)),
                            icon: const Icon(Icons.edit_calendar_outlined,
                                size: 17),
                            label: Text(
                                mozeV070Label(context, 'Reschedule', '改时间')),
                          ),
                        if (event.source != 'device')
                          OutlinedButton.icon(
                            key: ValueKey('v070-event-system-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () => unawaited(_syncSystemCalendar(event)),
                            icon: _busyId == event.id
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.calendar_month_outlined,
                                    size: 17),
                            label: Text(mozeV070Label(
                                context,
                                storedEvent.deviceEventId == null
                                    ? 'Write to device calendar'
                                    : 'Update device calendar',
                                storedEvent.deviceEventId == null
                                    ? '写入系统日历'
                                    : '更新系统日历')),
                          ),
                        if (event.source != 'device' &&
                            !_isGeneratedOccurrence(event))
                          OutlinedButton.icon(
                            key: ValueKey('v070-event-recompute-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () =>
                                    unawaited(_recomputeWithPreferences(event)),
                            icon: const Icon(Icons.tune_rounded, size: 17),
                            label: Text(mozeV070Label(context,
                                'Recompute from preferences', '按当前偏好重算')),
                          ),
                        if (event.source != 'device')
                          OutlinedButton.icon(
                            key: ValueKey('v070-event-repeat-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () => unawaited(_editRecurrence(event)),
                            icon: const Icon(Icons.repeat_rounded, size: 17),
                            label: Text(mozeV070Label(
                                context, 'Repeat pattern', '重复规则')),
                          ),
                        if (event.source != 'device' &&
                            storedEvent.deviceEventId != null)
                          TextButton.icon(
                            key: ValueKey(
                                'v070-event-remove-system-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () => unawaited(_removeSystemEvent(event)),
                            icon: const Icon(Icons.link_off_rounded, size: 17),
                            label: Text(mozeV070Label(
                                context, 'Remove device copy', '移除系统日历副本')),
                          ),
                        if (event.kind != MozeScheduleKind.fixed)
                          TextButton(
                            key: ValueKey('v070-event-done-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () => unawaited(_completeEvent(event)),
                            child: Text(mozeV070Label(context, 'Done', '完成')),
                          ),
                        if (event.source != 'device')
                          TextButton(
                            key: ValueKey('v070-event-cancel-${event.id}'),
                            onPressed: _busyId != null
                                ? null
                                : () => unawaited(_cancelEvent(event)),
                            child: Text(
                                mozeV070Label(context, 'Cancel event', '取消安排')),
                          ),
                      ],
                    ),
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

class _TodoDraft {
  const _TodoDraft(this.title, this.notes, this.dueAtMs);
  final String title;
  final String notes;
  final int? dueAtMs;
}

class _NewTodoSheet extends StatefulWidget {
  const _NewTodoSheet();

  @override
  State<_NewTodoSheet> createState() => _NewTodoSheetState();
}

class _NewTodoSheetState extends State<_NewTodoSheet> {
  final _title = TextEditingController();
  final _notes = TextEditingController();
  int? _dueAtMs;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(mozeV070Label(context, 'New local todo', '新建本机待办'),
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          MozeV070EditableField(
            key: const ValueKey('v070-todo-title'),
            controller: _title,
            label: mozeV070Label(context, 'Title', '事项'),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-todo-notes'),
            controller: _notes,
            label: mozeV070Label(context, 'Notes (optional)', '备注（可选）'),
            maxLines: 3,
          ),
          const SizedBox(height: 10),
          ListTile(
            key: const ValueKey('v070-todo-due'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: Text(_dueAtMs == null
                ? mozeV070Label(context, 'No due time', '无截止时间')
                : mozeV070DateTimeText(_dueAtMs!, tz)),
            trailing: _dueAtMs == null
                ? const Icon(Icons.chevron_right)
                : IconButton(
                    tooltip: mozeV070Label(context, 'Clear due time', '清除截止时间'),
                    onPressed: () => setState(() => _dueAtMs = null),
                    icon: const Icon(Icons.close),
                  ),
            onTap: () async {
              final next = await mozeV070PickDateTime(
                context,
                initialMs: _dueAtMs ??
                    DateTime.now()
                        .add(const Duration(hours: 2))
                        .millisecondsSinceEpoch,
                tzOffsetMinutes: tz,
              );
              if (next != null && mounted) setState(() => _dueAtMs = next);
            },
          ),
          if (_error != null)
            Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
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
                key: const ValueKey('v070-todo-save'),
                onPressed: () {
                  if (_title.text.trim().isEmpty) {
                    setState(() => _error =
                        mozeV070Label(context, 'Enter a title', '请填写事项'));
                    return;
                  }
                  Navigator.pop(
                    context,
                    _TodoDraft(
                      _title.text.trim(),
                      _notes.text.trim(),
                      _dueAtMs,
                    ),
                  );
                },
                child: Text(mozeV070Label(context, 'Save todo', '保存待办')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _IcsImportSheet extends StatefulWidget {
  const _IcsImportSheet();

  @override
  State<_IcsImportSheet> createState() => _IcsImportSheetState();
}

class _IcsImportSheetState extends State<_IcsImportSheet> {
  final _text = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final picked = await MozeV070Native.instance.pickFiles(source: 'files');
      if (!mounted) return;
      if (picked.error != null) {
        setState(() {
          _loading = false;
          _error = picked.error;
        });
        return;
      }
      if (picked.files.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      final f = picked.files.first;
      final res = await MozeV070Native.instance.analyzeContent(
        path: f.path,
        name: f.name,
        mime: f.mime,
      );
      if (!mounted) return;
      final text = res['text'] is String ? res['text'] as String : '';
      if (text.trim().isEmpty) {
        setState(() {
          _loading = false;
          _error = mozeV070Label(
              context,
              'The selected file has no extractable .ics text.',
              '所选文件没有可读取的 .ics 文字。');
        });
        return;
      }
      _text.text = text;
      setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = mozeV070Label(
              context, 'Could not read the selected file', '无法读取所选文件');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(mozeV070Label(context, 'Import standard .ics', '导入标准 .ics'),
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            mozeV070Label(
              context,
              'Imported events are local-only snapshots. Moze does not claim a live subscription or two-way sync.',
              '导入后只是本机快照，不代表订阅、双向同步或自动更新。',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('v070-ics-text'),
            controller: _text,
            minLines: 5,
            maxLines: 10,
            decoration: InputDecoration(
              labelText:
                  mozeV070Label(context, 'Paste .ics content', '粘贴 .ics 内容'),
              border: const OutlineInputBorder(),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('v070-ics-pick-file'),
                onPressed: _loading ? null : _pick,
                icon: _loading
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.attach_file_rounded, size: 17),
                label: Text(
                    mozeV070Label(context, 'Choose .ics file', '选择 .ics 文件')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-ics-import'),
                onPressed: () {
                  if (_text.text.trim().isEmpty) {
                    setState(() => _error = mozeV070Label(
                        context,
                        'Paste or choose .ics content first',
                        '请先粘贴或选择 .ics 内容'));
                    return;
                  }
                  Navigator.pop(context, _text.text);
                },
                child: Text(mozeV070Label(context, 'Import', '导入')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NewScheduleEventSheet extends StatefulWidget {
  const _NewScheduleEventSheet({
    required this.workspace,
    required this.manualId,
  });

  final String workspace;
  final String manualId;

  @override
  State<_NewScheduleEventSheet> createState() => _NewScheduleEventSheetState();
}

class _NewScheduleEventSheetState extends State<_NewScheduleEventSheet> {
  final _store = MozeAssistant700Store.shared;
  final _title = TextEditingController();
  final _location = TextEditingController();
  final _travel = TextEditingController();
  final _early = TextEditingController();
  final _prep = TextEditingController();
  late final int _nowMs;
  late int _startAtMs;
  late int _endAtMs;
  MozeScheduleKind _kind = MozeScheduleKind.fixed;
  bool _movable = false;
  bool _ignoreMemory = false;
  String? _rrule;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nowMs = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final local =
        DateTime.fromMillisecondsSinceEpoch(_nowMs + tz * 60000, isUtc: true);
    _startAtMs =
        DateTime.utc(local.year, local.month, local.day, local.hour + 1)
                .millisecondsSinceEpoch -
            tz * 60000;
    _endAtMs = _startAtMs + 3600000;
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _travel.dispose();
    _early.dispose();
    _prep.dispose();
    super.dispose();
  }

  int? _parseOptionalInt(TextEditingController controller, int max) {
    final raw = controller.text.trim();
    if (raw.isEmpty) return null;
    final n = int.tryParse(raw);
    if (n == null || n < 0 || n > max) return -1;
    return n;
  }

  MozeActionDraft _draft() {
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final travel = _parseOptionalInt(_travel, 600);
    final early = _parseOptionalInt(_early, 240);
    final prep = _parseOptionalInt(_prep, 480);
    return MozeActionDraft(
      id: widget.manualId,
      workspace: widget.workspace,
      rawText: [
        _title.text.trim(),
        if (_location.text.trim().isNotEmpty) '地点 ${_location.text.trim()}',
        if (travel != null && travel >= 0) '路程 $travel 分钟',
        if (early != null && early >= 0) '提前 $early 分钟到',
        if (prep != null && prep >= 0) '准备 $prep 分钟',
      ].where((s) => s.isNotEmpty).join('；'),
      receivedAtMs: _nowMs,
      tzOffsetMinutes: tz,
      title: _title.text.trim(),
      startAtMs: _startAtMs,
      endAtMs: _endAtMs,
      location: _location.text.trim().isEmpty ? null : _location.text.trim(),
      travelMinutes: travel != null && travel >= 0 ? travel : null,
      earlyArrivalMinutes: early != null && early >= 0 ? early : null,
      prepMinutes: prep != null && prep >= 0 ? prep : null,
      evidence: {
        'title': MozeFieldEvidence(
            quote: _title.text.trim().isEmpty
                ? mozeV070Label(context, 'manual entry', '手动填写')
                : _title.text.trim()),
      },
      kind: MozeActionKind.schedule,
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    final draft = _draft();
    if (draft.title.trim().isEmpty) {
      setState(() => _error = mozeV070Label(context, 'Enter a title', '请填写标题'));
      return;
    }
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final travel = _parseOptionalInt(_travel, 600);
    final early = _parseOptionalInt(_early, 240);
    final prep = _parseOptionalInt(_prep, 480);
    if (travel == -1 || early == -1 || prep == -1) {
      setState(() => _error = mozeV070Label(
          context, 'Minutes are outside the valid range', '分钟数超出有效范围'));
      return;
    }
    final preview = _store.previewDraftSchedule(
      widget.workspace,
      draft,
      kind: MozeActionKind.schedule,
      nowMs: _nowMs,
      ignoreMemory: _ignoreMemory,
    );
    if (preview.travelMissing) {
      setState(() => _error = mozeV070Label(
            context,
            'A location is set but travel time is missing. Enter travel minutes, or set travel to 0 if you do not need a departure reminder.',
            '填写了地点但缺少路程时间。请填写路程分钟；不需要出发提醒时可把路程设为 0。',
          ));
      return;
    }
    if (preview.conflicts.isNotEmpty) {
      setState(() => _error = preview.conflicts.first.message);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final existing = _store.eventById(widget.workspace, 'ev_${draft.id}');
      if (existing != null) {
        if (mounted) Navigator.pop(context, existing);
        return;
      }
      final event = preview.event.copyWith(
        kind: _kind,
        movable: _movable ||
            _kind == MozeScheduleKind.focus ||
            _kind == MozeScheduleKind.todo,
        locked: !_movable && _kind == MozeScheduleKind.fixed,
        tzOffsetMinutes: tz,
        rrule: _rrule,
      );
      await _store.addEvent(widget.workspace, event);
      if (mounted) Navigator.pop(context, event);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not save the event', '无法保存安排'));
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final draft = _draft();
    final preview = _store.previewDraftSchedule(
      widget.workspace,
      draft,
      kind: MozeActionKind.schedule,
      nowMs: _nowMs,
      ignoreMemory: _ignoreMemory,
    );
    final otherEvents = [
      ..._store.eventsFor(widget.workspace),
      ..._store.deviceEventsFor(widget.workspace),
    ];
    final alternatives = preview.conflicts.isEmpty
        ? const <MozeScheduleCandidate>[]
        : mozeFindAlternativeSlots(
            event: preview.event,
            others: otherEvents,
            windowStartMs: _startAtMs - 12 * 3600000,
            windowEndMs: _startAtMs + 36 * 3600000,
          ).options;
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .9,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(mozeV070Label(context, 'New personal event', '新建个人安排'),
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    mozeV070Label(
                      context,
                      'This creates a local record first. Nothing is written to the device calendar or sent to another device until you explicitly confirm that separate action.',
                      '先保存为本机安排；系统日历写入与其他设备传输需要另行明确确认。',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  MozeV070EditableField(
                    key: const ValueKey('v070-event-title'),
                    controller: _title,
                    label: mozeV070Label(context, 'Title', '标题'),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: _timeButton(
                        context,
                        key: const ValueKey('v070-event-start'),
                        label: mozeV070Label(context, 'Starts', '开始'),
                        value: _startAtMs,
                        tz: tz,
                        onPick: () async {
                          final next = await mozeV070PickDateTime(
                            context,
                            initialMs: _startAtMs,
                            tzOffsetMinutes: tz,
                          );
                          if (next != null && mounted) {
                            final duration = _endAtMs - _startAtMs;
                            setState(() {
                              _startAtMs = next;
                              _endAtMs =
                                  next + (duration > 0 ? duration : 3600000);
                            });
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _timeButton(
                        context,
                        key: const ValueKey('v070-event-end'),
                        label: mozeV070Label(context, 'Ends', '结束'),
                        value: _endAtMs,
                        tz: tz,
                        onPick: () async {
                          final next = await mozeV070PickDateTime(
                            context,
                            initialMs: _endAtMs,
                            tzOffsetMinutes: tz,
                          );
                          if (next != null && mounted && next > _startAtMs) {
                            setState(() => _endAtMs = next);
                          }
                        },
                      ),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<MozeScheduleKind>(
                    key: const ValueKey('v070-event-kind'),
                    initialValue: _kind,
                    decoration: InputDecoration(
                      labelText: mozeV070Label(context, 'Kind', '类型'),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem(
                          value: MozeScheduleKind.fixed,
                          child: Text(
                              mozeV070Label(context, 'Fixed event', '固定日程'))),
                      DropdownMenuItem(
                          value: MozeScheduleKind.focus,
                          child: Text(mozeV070Label(
                              context, 'Movable focus block', '可移动专注时间'))),
                      DropdownMenuItem(
                          value: MozeScheduleKind.prep,
                          child: Text(mozeV070Label(
                              context, 'Preparation block', '准备时段'))),
                      DropdownMenuItem(
                          value: MozeScheduleKind.travel,
                          child: Text(
                              mozeV070Label(context, 'Travel block', '路程时段'))),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() {
                        _kind = v;
                        if (v == MozeScheduleKind.focus) _movable = true;
                      });
                    },
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(mozeV070Label(context, 'Movable', '可移动')),
                    subtitle: Text(mozeV070Label(
                      context,
                      'Locked events are never proposed as movable in conflict checks.',
                      '固定事项不会在冲突处理时被自动移动。',
                    )),
                    value: _movable,
                    onChanged: _kind == MozeScheduleKind.fixed
                        ? (v) => setState(() {
                              _movable = v;
                              _kind = v
                                  ? MozeScheduleKind.focus
                                  : MozeScheduleKind.fixed;
                            })
                        : null,
                  ),
                  const SizedBox(height: 6),
                  MozeV070EditableField(
                    key: const ValueKey('v070-event-location'),
                    controller: _location,
                    label:
                        mozeV070Label(context, 'Location (optional)', '地点（可选）'),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: MozeV070EditableField(
                        key: const ValueKey('v070-event-travel'),
                        controller: _travel,
                        label: mozeV070Label(context, 'Travel min', '路程分钟'),
                        keyboardType: TextInputType.number,
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: MozeV070EditableField(
                        key: const ValueKey('v070-event-early'),
                        controller: _early,
                        label: mozeV070Label(
                            context, 'Arrive early min', '提前到场分钟'),
                        keyboardType: TextInputType.number,
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: MozeV070EditableField(
                        key: const ValueKey('v070-event-prep'),
                        controller: _prep,
                        label: mozeV070Label(context, 'Prep min', '准备分钟'),
                        keyboardType: TextInputType.number,
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(mozeV070Label(
                        context,
                        'Do not use personal memory for this event',
                        '本次不使用个人记忆')),
                    subtitle: Text(mozeV070Label(
                      context,
                      'Empty arrival/prep fields will remain manual for this event.',
                      '未填写的提前/准备字段会保持为空，等待手动填写。',
                    )),
                    value: _ignoreMemory,
                    onChanged: (v) => setState(() => _ignoreMemory = v),
                  ),
                  ListTile(
                    key: const ValueKey('v070-event-repeat'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.repeat_rounded),
                    title: Text(mozeV070Label(context, 'Repeat', '重复')),
                    subtitle: Text(
                      _rrule == null
                          ? mozeV070Label(context, 'Does not repeat', '不重复')
                          : _describeRrule(context, _rrule!, tz),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () async {
                      final next = await showModalBottomSheet<String>(
                        context: context,
                        isScrollControlled: true,
                        useSafeArea: true,
                        showDragHandle: true,
                        builder: (sheetContext) => Padding(
                          padding: EdgeInsets.fromLTRB(
                            0,
                            0,
                            0,
                            MediaQuery.viewInsetsOf(sheetContext).bottom,
                          ),
                          child: _RecurrenceSheet(
                            initialRrule: _rrule,
                            startAtMs: _startAtMs,
                            tzOffsetMinutes: tz,
                          ),
                        ),
                      );
                      if (next != null && mounted) {
                        setState(
                            () => _rrule = next.trim().isEmpty ? null : next);
                      }
                    },
                  ),
                  const SizedBox(height: 6),
                  MozeV070IslandSurface(
                    tone: MozeV070IslandTone.subtle,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                            mozeV070Label(
                                context,
                                'Preview · same rules as final save',
                                '预览 · 与最终保存同一套计算'),
                            style: Theme.of(context).textTheme.labelLarge),
                        const SizedBox(height: 5),
                        Text(
                          '${mozeV070Label(context, "Arrive", "到场")} ${mozeFormatLocalTime(preview.event.startAtMs - preview.earlyArrivalMinutes * 60000, tz)}'
                          ' · ${mozeV070Label(context, "Depart", "出发")} ${mozeFormatLocalTime(preview.event.startAtMs - (preview.earlyArrivalMinutes + preview.event.travelMinutes) * 60000, tz)}'
                          '${preview.prepMinutes > 0 ? " · ${mozeV070Label(context, "Prep", "准备")} ${mozeFormatLocalTime(preview.event.startAtMs - (preview.earlyArrivalMinutes + preview.event.travelMinutes + preview.prepMinutes) * 60000, tz)}" : ""}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${preview.earlySourceLabel} · ${preview.prepSourceLabel}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        if (preview.travelMissing) ...[
                          const SizedBox(height: 6),
                          Text(
                            mozeV070Label(
                              context,
                              'Travel time is missing. Fill it in, or set it to 0 to skip a departure reminder.',
                              '未提供路程时间。请填写；不需要出发提醒时可填 0。',
                            ),
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.error),
                          ),
                        ],
                        if (preview.conflicts.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          for (final c in preview.conflicts)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text(
                                c.message,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: scheme.error),
                              ),
                            ),
                        ],
                        if (alternatives.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (var i = 0; i < alternatives.length; i++)
                                ActionChip(
                                  key: ValueKey('v070-new-event-alt-$i'),
                                  label: Text(mozeV070Label(
                                    context,
                                    'Use ${mozeFormatLocalTime(alternatives[i].startAtMs, tz)}',
                                    '改到 ${mozeFormatLocalTime(alternatives[i].startAtMs, tz)}',
                                  )),
                                  onPressed: () {
                                    final duration = _endAtMs - _startAtMs;
                                    setState(() {
                                      _startAtMs = alternatives[i].startAtMs;
                                      _endAtMs =
                                          alternatives[i].startAtMs + duration;
                                    });
                                  },
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Text(_error!,
                  key: const ValueKey('v070-event-error'),
                  style: TextStyle(color: scheme.error)),
            ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  child: Text(mozeV070Label(context, 'Cancel', '取消')),
                ),
                FilledButton(
                  key: const ValueKey('v070-event-save'),
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(mozeV070Label(
                          context, 'Preview & save locally', '确认保存到本机')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _timeButton(
    BuildContext context, {
    required Key key,
    required String label,
    required int value,
    required int tz,
    required VoidCallback onPick,
  }) =>
      InkWell(
        key: key,
        borderRadius: BorderRadius.circular(6),
        onTap: onPick,
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            isDense: true,
            border: const OutlineInputBorder(),
            suffixIcon: const Icon(Icons.schedule_outlined, size: 17),
          ),
          child: Text(mozeV070DateTimeText(value, tz)),
        ),
      );
}

String _describeRrule(BuildContext context, String rrule, int tz) {
  final spec = MozeRecurrenceSpec.tryParse(rrule, tzOffsetMinutes: tz);
  if (spec == null) {
    return mozeV070Label(context, 'Custom repeat rule', '自定义重复规则');
  }
  final interval = spec.interval;
  final unit = switch (spec.freq) {
    'DAILY' => interval == 1
        ? mozeV070Label(context, 'day', '天')
        : mozeV070Label(context, 'days', '天'),
    'WEEKLY' => interval == 1
        ? mozeV070Label(context, 'week', '周')
        : mozeV070Label(context, 'weeks', '周'),
    'MONTHLY' => interval == 1
        ? mozeV070Label(context, 'month', '个月')
        : mozeV070Label(context, 'months', '个月'),
    _ => interval == 1
        ? mozeV070Label(context, 'year', '年')
        : mozeV070Label(context, 'years', '年'),
  };
  final base = interval == 1
      ? switch (spec.freq) {
          'DAILY' => mozeV070Label(context, 'Every day', '每天'),
          'WEEKLY' => mozeV070Label(context, 'Every week', '每周'),
          'MONTHLY' => mozeV070Label(context, 'Every month', '每月'),
          _ => mozeV070Label(context, 'Every year', '每年'),
        }
      : '${mozeV070Label(context, "Every", "每")} $interval $unit';
  if (spec.count != null) {
    return '$base · ${mozeV070Label(context, "${spec.count} times", "共 ${spec.count} 次")}';
  }
  if (spec.untilMs != null) {
    return '$base · ${mozeV070Label(context, "until", "至")} ${mozeV070DateTimeText(spec.untilMs!, tz).split(" ").first}';
  }
  return base;
}

class _RecurrenceSheet extends StatefulWidget {
  const _RecurrenceSheet({
    required this.initialRrule,
    required this.startAtMs,
    required this.tzOffsetMinutes,
  });

  final String? initialRrule;
  final int startAtMs;
  final int tzOffsetMinutes;

  @override
  State<_RecurrenceSheet> createState() => _RecurrenceSheetState();
}

class _RecurrenceSheetState extends State<_RecurrenceSheet> {
  final _intervalController = TextEditingController();
  final _countController = TextEditingController();
  String? _freq;
  String _endMode = 'never';
  int _interval = 1;
  final Set<int> _weekdays = <int>{};
  int? _untilMs;
  String? _error;
  bool _unsupportedOriginal = false;

  DateTime get _startLocal => DateTime.fromMillisecondsSinceEpoch(
        widget.startAtMs + widget.tzOffsetMinutes * 60000,
        isUtc: true,
      );

  @override
  void initState() {
    super.initState();
    final raw = widget.initialRrule?.trim();
    final parsed = MozeRecurrenceSpec.tryParse(
      raw,
      tzOffsetMinutes: widget.tzOffsetMinutes,
    );
    if (parsed != null) {
      _freq = parsed.freq;
      _interval = parsed.interval;
      _weekdays.addAll(parsed.weekdays);
      if (parsed.count != null) {
        _endMode = 'count';
        _countController.text = '${parsed.count}';
      } else if (parsed.untilMs != null) {
        _endMode = 'until';
        _untilMs = parsed.untilMs;
      }
    } else if (raw != null && raw.isNotEmpty) {
      _unsupportedOriginal = true;
    }
    _intervalController.text = '$_interval';
  }

  @override
  void dispose() {
    _intervalController.dispose();
    _countController.dispose();
    super.dispose();
  }

  MozeRecurrenceSpec? _spec() {
    final freq = _freq;
    if (freq == null) return null;
    return MozeRecurrenceSpec(
      freq: freq,
      interval: int.tryParse(_intervalController.text.trim()) ?? 0,
      weekdays: List<int>.unmodifiable(_weekdays.toList()..sort()),
      count: _endMode == 'count'
          ? int.tryParse(_countController.text.trim())
          : null,
      untilMs: _endMode == 'until' ? _untilMs : null,
    );
  }

  void _setInterval(int next) {
    final clamped = next.clamp(1, 366);
    setState(() {
      _interval = clamped;
      _intervalController.text = '$clamped';
      _error = null;
    });
  }

  Future<void> _pickUntil() async {
    final initial = _untilMs ?? widget.startAtMs + 30 * 24 * 3600000;
    final picked = await mozeV070PickDateTime(
      context,
      initialMs: initial,
      tzOffsetMinutes: widget.tzOffsetMinutes,
      includeTime: false,
    );
    if (picked == null || !mounted) return;
    final local = DateTime.fromMillisecondsSinceEpoch(
      picked + widget.tzOffsetMinutes * 60000,
      isUtc: true,
    );
    final endOfDay = DateTime.utc(
          local.year,
          local.month,
          local.day,
          23,
          59,
          59,
        ).millisecondsSinceEpoch -
        widget.tzOffsetMinutes * 60000;
    setState(() {
      _untilMs = endOfDay;
      _error = null;
    });
  }

  void _setFreq(String? next) {
    setState(() {
      _freq = next;
      _error = null;
      if (next == 'WEEKLY' && _weekdays.isEmpty) {
        _weekdays.add(_startLocal.weekday);
      }
    });
  }

  void _save() {
    final spec = _spec();
    if (spec == null) {
      Navigator.pop(context, '');
      return;
    }
    if (_endMode == 'until' && _untilMs == null) {
      setState(() => _error = mozeV070Label(
            context,
            'Choose an end date, or select “Never”.',
            '请选择结束日期，或改为“永不结束”。',
          ));
      return;
    }
    if (_endMode == 'count' && _countController.text.trim().isEmpty) {
      setState(() => _error = mozeV070Label(
            context,
            'Enter how many times this should repeat.',
            '请填写重复次数。',
          ));
      return;
    }
    final validation = mozeValidateRecurrenceSpec(
      spec,
      startAtMs: widget.startAtMs,
    );
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    Navigator.pop(
      context,
      spec.toRrule(tzOffsetMinutes: widget.tzOffsetMinutes),
    );
  }

  List<MozeScheduleEvent> _preview(MozeRecurrenceSpec spec) {
    if (mozeValidateRecurrenceSpec(spec, startAtMs: widget.startAtMs) != null) {
      return const <MozeScheduleEvent>[];
    }
    final probe = MozeScheduleEvent(
      id: 'recurrence_preview',
      workspace: 'preview',
      title: 'preview',
      startAtMs: widget.startAtMs,
      endAtMs: widget.startAtMs + 3600000,
      tzOffsetMinutes: widget.tzOffsetMinutes,
      rrule: spec.toRrule(tzOffsetMinutes: widget.tzOffsetMinutes),
    );
    return mozeOccurrences(
      probe,
      fromMs: widget.startAtMs,
      toMs: widget.startAtMs + 3660 * 24 * 3600000,
      max: 4,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final spec = _spec();
    final preview = spec == null ? const <MozeScheduleEvent>[] : _preview(spec);
    final unit = switch (_freq) {
      'DAILY' => mozeV070Label(context, 'day(s)', '天'),
      'WEEKLY' => mozeV070Label(context, 'week(s)', '周'),
      'MONTHLY' => mozeV070Label(context, 'month(s)', '个月'),
      'YEARLY' => mozeV070Label(context, 'year(s)', '年'),
      _ => '',
    };
    Widget dayChip(int weekday, String shortLabel) {
      final selected = _weekdays.contains(weekday);
      return FilterChip(
        key: ValueKey('v070-recurrence-weekday-$weekday'),
        selected: selected,
        showCheckmark: false,
        label: Text(shortLabel),
        onSelected: (value) {
          setState(() {
            if (value) {
              _weekdays.add(weekday);
            } else {
              _weekdays.remove(weekday);
            }
            _error = null;
          });
        },
      );
    }

    return SingleChildScrollView(
      key: const ValueKey('v070-recurrence-sheet'),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeV070Label(context, 'Repeat pattern', '重复规则'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            mozeV070Label(
              context,
              'The rule keeps this event’s local start time. Single changes stay separate exceptions.',
              '重复会保持这个安排的本机开始时间；单独修改会保留为单次例外。',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_unsupportedOriginal) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                mozeV070Label(
                  context,
                  'This event has a custom repeat rule outside this editor. Choosing a simple rule here replaces it.',
                  '当前自定义重复规则不在这个编辑器支持的范围内；在这里选择简单规则会替换它。',
                ),
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                key: const ValueKey('v070-recurrence-none'),
                selected: _freq == null,
                label: Text(mozeV070Label(context, 'Does not repeat', '不重复')),
                onSelected: (_) => _setFreq(null),
              ),
              ChoiceChip(
                key: const ValueKey('v070-recurrence-daily'),
                selected: _freq == 'DAILY',
                label: Text(mozeV070Label(context, 'Daily', '每天')),
                onSelected: (_) => _setFreq('DAILY'),
              ),
              ChoiceChip(
                key: const ValueKey('v070-recurrence-weekly'),
                selected: _freq == 'WEEKLY',
                label: Text(mozeV070Label(context, 'Weekly', '每周')),
                onSelected: (_) => _setFreq('WEEKLY'),
              ),
              ChoiceChip(
                key: const ValueKey('v070-recurrence-monthly'),
                selected: _freq == 'MONTHLY',
                label: Text(mozeV070Label(context, 'Monthly', '每月')),
                onSelected: (_) => _setFreq('MONTHLY'),
              ),
              ChoiceChip(
                key: const ValueKey('v070-recurrence-yearly'),
                selected: _freq == 'YEARLY',
                label: Text(mozeV070Label(context, 'Yearly', '每年')),
                onSelected: (_) => _setFreq('YEARLY'),
              ),
            ],
          ),
          if (_freq != null) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  mozeV070Label(context, 'Every', '间隔'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(width: 8),
                IconButton(
                  key: const ValueKey('v070-recurrence-interval-minus'),
                  tooltip: mozeV070Label(context, 'Decrease interval', '减少间隔'),
                  onPressed:
                      _interval > 1 ? () => _setInterval(_interval - 1) : null,
                  icon: const Icon(Icons.remove_circle_outline_rounded),
                ),
                SizedBox(
                  width: 58,
                  child: TextField(
                    key: const ValueKey('v070-recurrence-interval'),
                    controller: _intervalController,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      final parsed = int.tryParse(value.trim());
                      setState(() {
                        _interval = parsed ?? 0;
                        _error = null;
                      });
                    },
                  ),
                ),
                IconButton(
                  key: const ValueKey('v070-recurrence-interval-plus'),
                  tooltip: mozeV070Label(context, 'Increase interval', '增加间隔'),
                  onPressed: _interval < 366
                      ? () => _setInterval(_interval + 1)
                      : null,
                  icon: const Icon(Icons.add_circle_outline_rounded),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    unit,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
            if (_freq == 'WEEKLY') ...[
              const SizedBox(height: 8),
              Text(
                mozeV070Label(context, 'Repeat on', '重复日'),
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  dayChip(1, mozeV070Label(context, 'Mon', '一')),
                  dayChip(2, mozeV070Label(context, 'Tue', '二')),
                  dayChip(3, mozeV070Label(context, 'Wed', '三')),
                  dayChip(4, mozeV070Label(context, 'Thu', '四')),
                  dayChip(5, mozeV070Label(context, 'Fri', '五')),
                  dayChip(6, mozeV070Label(context, 'Sat', '六')),
                  dayChip(7, mozeV070Label(context, 'Sun', '日')),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Text(
              mozeV070Label(context, 'Ends', '结束'),
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  key: const ValueKey('v070-recurrence-end-never'),
                  selected: _endMode == 'never',
                  label: Text(mozeV070Label(context, 'Never', '永不')),
                  onSelected: (_) => setState(() {
                    _endMode = 'never';
                    _error = null;
                  }),
                ),
                ChoiceChip(
                  key: const ValueKey('v070-recurrence-end-until'),
                  selected: _endMode == 'until',
                  label: Text(mozeV070Label(context, 'On date', '结束日期')),
                  onSelected: (_) => setState(() {
                    _endMode = 'until';
                    _untilMs ??= widget.startAtMs + 30 * 24 * 3600000;
                    _error = null;
                  }),
                ),
                ChoiceChip(
                  key: const ValueKey('v070-recurrence-end-count'),
                  selected: _endMode == 'count',
                  label: Text(mozeV070Label(context, 'After count', '重复次数')),
                  onSelected: (_) => setState(() {
                    _endMode = 'count';
                    if (_countController.text.trim().isEmpty) {
                      _countController.text = '10';
                    }
                    _error = null;
                  }),
                ),
              ],
            ),
            if (_endMode == 'until') ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('v070-recurrence-until-date'),
                onPressed: _pickUntil,
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(
                  _untilMs == null
                      ? mozeV070Label(context, 'Choose end date', '选择结束日期')
                      : '${mozeV070Label(context, "Ends", "结束")} ${mozeV070DateTimeText(_untilMs!, widget.tzOffsetMinutes).split(" ").first}',
                ),
              ),
            ],
            if (_endMode == 'count') ...[
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('v070-recurrence-count'),
                controller: _countController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText:
                      mozeV070Label(context, 'Number of occurrences', '重复次数'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
            ],
            const SizedBox(height: 12),
            MozeV070IslandSurface(
              tone: MozeV070IslandTone.subtle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    mozeV070Label(context, 'Next occurrences', '接下来'),
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 4),
                  if (preview.isEmpty)
                    Text(
                      mozeV070Label(
                        context,
                        'This rule does not produce another occurrence.',
                        '这条规则不会产生后续安排。',
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  else
                    for (final occurrence in preview)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          mozeV070DateTimeText(
                            occurrence.startAtMs,
                            widget.tzOffsetMinutes,
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                ],
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              key: const ValueKey('v070-recurrence-error'),
              style: TextStyle(color: scheme.error),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-recurrence-save'),
                onPressed: _save,
                child: Text(mozeV070Label(context, 'Save repeat', '保存重复规则')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RescheduleSheet extends StatefulWidget {
  const _RescheduleSheet({required this.workspace, required this.event});

  final String workspace;
  final MozeScheduleEvent event;

  @override
  State<_RescheduleSheet> createState() => _RescheduleSheetState();
}

class _RescheduleSheetState extends State<_RescheduleSheet> {
  final _store = MozeAssistant700Store.shared;
  late int _newStartAtMs;
  bool _singleOccurrence = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _newStartAtMs = widget.event.startAtMs + 3600000;
  }

  bool get _recurring => widget.event.isRecurring;

  MozeReschedulePlan _plan() => mozePlanReschedule(
        event: widget.event,
        newStartAtMs: _newStartAtMs,
        others: [
          ..._store.eventsFor(widget.workspace),
          ..._store.deviceEventsFor(widget.workspace),
        ].where((e) => e.id != widget.event.id),
      );

  Future<void> _save() async {
    if (_saving) return;
    if (widget.event.locked) {
      setState(() => _error = mozeV070Label(context,
          'This arrangement is locked and cannot be moved.', '这是固定安排，不能移动。'));
      return;
    }
    final plan = _plan();
    if (plan.remainingConflicts.isNotEmpty) {
      setState(() => _error = plan.remainingConflicts.first.message);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      late final MozeScheduleEvent updated;
      if (_recurring && _singleOccurrence) {
        updated = await _store.createRecurrenceException(
          widget.workspace,
          widget.event.id,
          widget.event.originalOccurrenceStartMs ?? widget.event.startAtMs,
          newStartAtMs: _newStartAtMs,
        );
      } else {
        final plan = await _store.rescheduleEvent(
          widget.workspace,
          widget.event.id,
          _newStartAtMs,
        );
        if (plan == null) {
          throw const MozeStoreFailure('改排未返回结果', code: 'missing');
        }
        updated = plan.newEvent;
      }
      if (mounted) Navigator.pop(context, updated);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not reschedule', '无法改排'));
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tz = widget.event.tzOffsetMinutes;
    final plan = _plan();
    final candidates = mozeFindAlternativeSlots(
      event: plan.newEvent,
      others: [
        ..._store.eventsFor(widget.workspace),
        ..._store.deviceEventsFor(widget.workspace),
      ].where((e) => e.id != widget.event.id),
      windowStartMs: _newStartAtMs - 12 * 3600000,
      windowEndMs: _newStartAtMs + 36 * 3600000,
    ).options;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(mozeV070Label(context, 'Reschedule', '改排时间'),
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(widget.event.title,
              style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 10),
          if (widget.event.locked)
            Text(
              mozeV070Label(
                  context,
                  'This is a fixed arrangement. It is never proposed as movable.',
                  '固定安排不会作为可移动项。'),
              style: TextStyle(color: scheme.error),
            ),
          if (_recurring) ...[
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                    value: false,
                    label:
                        Text(mozeV070Label(context, 'Whole series', '整个系列'))),
                ButtonSegment(
                    value: true,
                    label:
                        Text(mozeV070Label(context, 'This occurrence', '仅本次'))),
              ],
              selected: {_singleOccurrence},
              onSelectionChanged: (v) =>
                  setState(() => _singleOccurrence = v.first),
            ),
            const SizedBox(height: 8),
          ],
          InkWell(
            key: const ValueKey('v070-reschedule-time'),
            borderRadius: BorderRadius.circular(6),
            onTap: widget.event.locked
                ? null
                : () async {
                    final next = await mozeV070PickDateTime(
                      context,
                      initialMs: _newStartAtMs,
                      tzOffsetMinutes: tz,
                    );
                    if (next != null && mounted) {
                      setState(() {
                        _newStartAtMs = next;
                        _error = null;
                      });
                    }
                  },
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: mozeV070Label(context, 'New start', '新的开始时间'),
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: const Icon(Icons.schedule_outlined, size: 18),
              ),
              child: Text(mozeV070DateTimeText(_newStartAtMs, tz)),
            ),
          ),
          const SizedBox(height: 10),
          MozeV070IslandSurface(
            tone: plan.remainingConflicts.isEmpty
                ? MozeV070IslandTone.subtle
                : MozeV070IslandTone.error,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  mozeV070Label(
                    context,
                    '${mozeFormatLocalTime(widget.event.startAtMs, tz)} → ${mozeFormatLocalTime(_newStartAtMs, tz)}',
                    '时间 ${mozeFormatLocalTime(widget.event.startAtMs, tz)} → ${mozeFormatLocalTime(_newStartAtMs, tz)}',
                  ),
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (plan.oldDepartMs != null && plan.newDepartMs != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    mozeV070Label(
                      context,
                      'Departure ${mozeFormatLocalTime(plan.oldDepartMs!, tz)} → ${mozeFormatLocalTime(plan.newDepartMs!, tz)}',
                      '出发 ${mozeFormatLocalTime(plan.oldDepartMs!, tz)} → ${mozeFormatLocalTime(plan.newDepartMs!, tz)}',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (plan.changedReminders.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                      mozeV070Label(context, 'Reminders that change', '会变动的提醒'),
                      style: Theme.of(context).textTheme.labelMedium),
                  for (final r in plan.changedReminders)
                    Text(
                      '${r.label.isEmpty ? mozeV070Label(context, "Reminder", "提醒") : r.label}: ${mozeFormatLocalTime(r.atMs, tz)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
                if (plan.unchangedReminders.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(mozeV070Label(context, 'Reminders that stay', '保持不变的提醒'),
                      style: Theme.of(context).textTheme.labelMedium),
                  for (final r in plan.unchangedReminders)
                    Text(
                      '${r.label.isEmpty ? mozeV070Label(context, "Reminder", "提醒") : r.label}: ${mozeFormatLocalTime(r.atMs, tz)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
                if (plan.remainingConflicts.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  for (final c in plan.remainingConflicts)
                    Text(
                      c.message,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.error),
                    ),
                ],
                if (candidates.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(mozeV070Label(context, 'Available alternatives', '可选时段'),
                      style: Theme.of(context).textTheme.labelMedium),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < candidates.length; i++)
                        ActionChip(
                          key: ValueKey('v070-reschedule-alt-$i'),
                          label: Text(mozeV070Label(
                            context,
                            '${mozeFormatLocalTime(candidates[i].startAtMs, tz)}–${mozeFormatLocalTime(candidates[i].endAtMs, tz)}',
                            '改到 ${mozeFormatLocalTime(candidates[i].startAtMs, tz)}–${mozeFormatLocalTime(candidates[i].endAtMs, tz)}',
                          )),
                          onPressed: () => setState(() {
                            _newStartAtMs = candidates[i].startAtMs;
                            _error = null;
                          }),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: scheme.error)),
          ],
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-reschedule-confirm'),
                onPressed: _saving || widget.event.locked ? null : _save,
                child: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        mozeV070Label(context, 'Confirm reschedule', '确认改排')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
