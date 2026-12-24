// Moze 0.7.0 F3 assistant center: real reminders, quiet hours, changes, data
// sources and notification tap focus. No paid model / OCR / push services.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../widgets/moze_attention_center.dart';
import '../v060/source_ref.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'followup_watch_700.dart';
import 'proactive_rules_080.dart' show MozeProactiveCandidate, MozeProactivePolicy, selectMozeProactiveAlerts;
import 'unified_snooze_080.dart';
import 'v070_delegation.dart';
import 'v070_followup_evidence.dart';
import 'v070_intake.dart';
import 'v070_platform.dart';
import 'v070_watch.dart';
import '../../core/moze_diagnostics_log.dart';

class MozeV070AssistantCenter extends ChangeNotifier {
  MozeV070AssistantCenter._();
  static final MozeV070AssistantCenter shared = MozeV070AssistantCenter._();

  bool _initialized = false;
  Timer? _debounce;
  final Set<String> _activeWorkspaces = {};
  final Map<String, String> _lastChangeSignature = {};
  final Map<String, List<MozeTodayItem>> _realSourceExtras = {};
  final Map<String, List<String>> _realUnavailableSources = {};
  final Map<String, DateTime> _lastCalendarRefresh = {};
  final Map<String, DateTime> _lastFollowUpEvidenceCheck = {};
  final Set<String> _followUpEvidenceChecking = {};
  final Map<String, Future<void>> _reminderSyncChains = {};
  DateTime? _lastPlanRecovery;
  int? lastReminderSyncAtMs;
  Map<String, Object?> lastReminderPermission = const {};
  String? focusReminderId;
  String? lastReminderError;
  bool lastReminderSyncSucceeded = true;
  final Map<String, Map<String, Object?>> _proactiveSummaries = {};
  Map<String, Object?> lastProactiveSummaryFor(String workspace) =>
      _proactiveSummaries[workspace] ?? const <String, Object?>{};
  Future<void> Function(MozeTodayItem item)? openAttentionItem;

  void init() {
    if (_initialized) return;
    _initialized = true;
    _activeWorkspaces.add('local');
    MozeAssistant700Store.shared.addListener(_onStoreChanged);
    MozeV070WatchController.shared.onRemindersChanged = syncReminders;
    MozeV070WatchController.shared.init();
  }

  void _onStoreChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      _debounce = null;
      for (final ws in _activeWorkspaces) {
        unawaited(syncReminders(ws));
        MozeV070WatchController.shared.notifyLocalEventsChanged(ws);
      }
    });
  }

  void cancelPendingReminderSync() {
    _debounce?.cancel();
    _debounce = null;
    MozeV070WatchController.shared.cancelPendingChecks();
  }

  void bindWorkspace(String workspace) {
    init();
    _activeWorkspaces.add(workspace);
    final now = DateTime.now();
    final last = _lastCalendarRefresh[workspace];
    if (last == null || now.difference(last) >= const Duration(seconds: 60)) {
      _lastCalendarRefresh[workspace] = now;
      unawaited(MozeV070CalendarService.shared.refresh(workspace: workspace));
    }
  }

  void requestFocusReminder(String reminderId) {
    if (!reminderId.startsWith('v070_')) return;
    focusReminderId = reminderId;
    notifyListeners();
  }

  void clearFocusReminder() {
    if (focusReminderId == null) return;
    focusReminderId = null;
    notifyListeners();
  }

  void bindAttentionOpener(Future<void> Function(MozeTodayItem item)? opener) {
    openAttentionItem = opener;
  }

  void _kickFollowUpEvidenceCheck(String workspace, int nowMs) {
    if (_followUpEvidenceChecking.contains(workspace)) return;
    final last = _lastFollowUpEvidenceCheck[workspace];
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 2)) {
      return;
    }
    final store = MozeAssistant700Store.shared;
    final hasExternal = store.casesFor(workspace).any((item) =>
        item.category == MozeFollowUpCategory.waitingThem &&
        item.evidenceKind == 'external_confirmation' &&
        item.status != MozeFollowUpStatus.suggested &&
        item.status != MozeFollowUpStatus.fulfilled &&
        item.status != MozeFollowUpStatus.cancelled);
    if (!hasExternal) return;
    _lastFollowUpEvidenceCheck[workspace] = DateTime.now();
    _followUpEvidenceChecking.add(workspace);
    unawaited(() async {
      try {
        await MozeV070FollowUpEvidenceChecker.shared
            .checkWorkspace(workspace, nowMs: nowMs);
      } catch (e, st) {
          // Source failures are represented on the case and never crash a tick.
          mozeLog.warn('v070_assistant_center', 'caught exception in v070_assistant_center.checkWorkspace', e, st);
        } finally {
        _followUpEvidenceChecking.remove(workspace);
      }
    }());
  }

  /// Real task/approval/handoff rows supplied by the product shell. Keeping
  /// them here lets the compact now island and reminder sync share one
  /// de-duplicated ordering without re-querying unrelated screens.
  void setRealSourceExtras(
    String workspace,
    List<MozeTodayItem> items, {
    List<String> unavailableSources = const [],
  }) {
    final next = [
      for (final item in items)
        if (item.workspace == workspace) item,
    ];
    final old = _realSourceExtras[workspace] ?? const <MozeTodayItem>[];
    final oldUnavailable =
        _realUnavailableSources[workspace] ?? const <String>[];
    final nextUnavailable = [
      for (final source in unavailableSources)
        if (source.trim().isNotEmpty) source.trim(),
    ];
    if (old.length == next.length &&
        oldUnavailable.length == nextUnavailable.length &&
        List.generate(nextUnavailable.length,
            (i) => oldUnavailable[i] == nextUnavailable[i]).every((v) => v) &&
        List.generate(old.length, (i) => i).every((i) {
          final a = old[i];
          final b = next[i];
          return a.id == b.id &&
              a.title == b.title &&
              a.detail == b.detail &&
              a.dueAtMs == b.dueAtMs &&
              a.requiresDecision == b.requiresDecision &&
              a.muted == b.muted;
        })) {
      return;
    }
    _realSourceExtras[workspace] = List.unmodifiable(next);
    _realUnavailableSources[workspace] = List.unmodifiable(nextUnavailable);
    MozeV070WatchController.shared.notifyTaskSourcesChanged(workspace);
    notifyListeners();
  }

  List<String> _calendarUnavailable() {
    final calendar = MozeV070CalendarService.shared;
    if (!calendar.available) return const ['系统日历（不可用）'];
    if (!calendar.readGranted) return const ['系统日历（未授权）'];
    if (calendar.error != null && calendar.error!.trim().isNotEmpty) {
      return const ['系统日历（读取失败）'];
    }
    return const [];
  }

  List<String> _unavailableFor(
    String workspace,
    List<String> explicit,
  ) {
    final base = explicit.isNotEmpty
        ? explicit
        : (_realUnavailableSources[workspace] ?? const <String>[]);
    final out = [...base];
    for (final calendarSource in _calendarUnavailable()) {
      if (!out.any((source) => source.startsWith('系统日历'))) {
        out.add(calendarSource);
      }
    }
    return out;
  }

  List<MozeTodayItem> _planDerivedItems(String workspace, int nowMs) {
    final out = <MozeTodayItem>[];
    for (final p in MozeAssistant700Store.shared.plansFor(workspace)) {
      if (p.status == 'cancelled' || p.status == 'done') continue;
      final activeStep = p.steps
          .where((s) =>
              s.status == MozeDelegationStepStatus.failed ||
              s.status == MozeDelegationStepStatus.awaitingUser ||
              s.status == MozeDelegationStepStatus.awaitingVerify ||
              s.status == MozeDelegationStepStatus.ready ||
              s.status == MozeDelegationStepStatus.running)
          .firstOrNull;
      if (activeStep == null) continue;
      final needs = activeStep.requiresDecision ||
          activeStep.status == MozeDelegationStepStatus.awaitingUser ||
          activeStep.status == MozeDelegationStepStatus.failed ||
          activeStep.status == MozeDelegationStepStatus.awaitingVerify ||
          p.status == 'needsVerify';
      final detail = switch (activeStep.status) {
        MozeDelegationStepStatus.failed =>
          '步骤失败：${activeStep.error ?? activeStep.title}',
        MozeDelegationStepStatus.awaitingVerify => '回执待核对，不会重复上传或写入',
        MozeDelegationStepStatus.awaitingUser => '等待你决定：${activeStep.title}',
        MozeDelegationStepStatus.running => '正在执行：${activeStep.title}',
        MozeDelegationStepStatus.ready => '下一步：${activeStep.title}',
        _ => activeStep.title,
      };
      out.add(MozeTodayItem(
        id: 'plan:${p.id}',
        workspace: workspace,
        kind: activeStep.status == MozeDelegationStepStatus.failed
            ? 'failedTask'
            : 'delegation',
        title: p.title.trim().isEmpty ? activeStep.title : p.title,
        detail: detail,
        dueAtMs: null,
        requiresDecision: needs,
        irreversible: false,
        sourceIds: [p.id, ...p.receipts.keys],
        fromLocalState: true,
        lastVerifiedAtMs: nowMs,
        actionRef: p.id,
        actionKind: 'plan',
      ));
    }
    return out;
  }

  /// One authoritative local projection of today's items, including real
  /// attention rows, watch/delegation state, personal events, cases and
  /// local todos. Nothing here performs a paid model call.
  List<MozeTodayItem> todayItemsFor(
    String workspace, {
    int? nowMs,
    int? tzOffsetMinutes,
    List<String> unavailableSources = const [],
  }) {
    final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final tz = tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes;
    final unavailable = _unavailableFor(workspace, unavailableSources);
    final store = MozeAssistant700Store.shared;
    unawaited(MozeUnifiedSnoozeStore.shared.ensureLoaded(refreshDevices: true));
    final deviceEvents = MozeV070CalendarService.shared.deviceEvents
        .where((e) => e.workspace == workspace)
        .toList(growable: false);
    return store.todayItems(
      workspace,
      nowMs: at,
      tzOffsetMinutes: tz,
      extras: [
        ...(_realSourceExtras[workspace] ?? const <MozeTodayItem>[]),
        ..._planDerivedItems(workspace, at),
      ],
      unavailableSources: unavailable,
      externalEvents: deviceEvents,
    );
  }

  MozeTodayItem? focusFor(
    String workspace, {
    int? nowMs,
    int? tzOffsetMinutes,
    List<String> unavailableSources = const [],
  }) {
    final items = todayItemsFor(
      workspace,
      nowMs: nowMs,
      tzOffsetMinutes: tzOffsetMinutes,
      unavailableSources: unavailableSources,
    ).where((i) => !i.muted && i.kind != 'source').toList(growable: false);
    return items.isEmpty ? null : items.first;
  }

  /// Shows what changed since the last persisted briefing without changing
  /// reminders, source state or task progress.
  MozeBriefingDiff changesSinceLast(
    String workspace, {
    int? nowMs,
    int? tzOffsetMinutes,
    List<String> unavailableSources = const [],
  }) {
    final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final tz = tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes;
    final unavailable = _unavailableFor(workspace, unavailableSources);
    unawaited(MozeUnifiedSnoozeStore.shared.ensureLoaded(refreshDevices: true));
    final deviceEvents = MozeV070CalendarService.shared.deviceEvents
        .where((e) => e.workspace == workspace)
        .toList(growable: false);
    return MozeAssistant700Store.shared.briefingChangesSinceLast(
      workspace,
      nowMs: at,
      tzOffsetMinutes: tz,
      extras: [
        ...(_realSourceExtras[workspace] ?? const <MozeTodayItem>[]),
        ..._planDerivedItems(workspace, at),
      ],
      unavailableSources: unavailable,
      externalEvents: deviceEvents,
    );
  }

  /// Real list of active attention items converted into today briefing rows.
  List<MozeTodayItem> todayExtrasFromAttention(
    String workspace,
    Iterable<MozeAttentionItem> items, {
    required int nowMs,
  }) {
    final out = <MozeTodayItem>[];
    for (final item in items) {
      if (item.workspace != workspace || item.expired) continue;
      final isApproval = item.kind == MozeAttentionKind.approval;
      final failed = item.reason == MozeAttentionReason.taskFailed ||
          item.reason == MozeAttentionReason.taskInterrupted ||
          item.reason == MozeAttentionReason.messageFailed;
      final waiting = item.reason == MozeAttentionReason.taskWaiting ||
          item.reason == MozeAttentionReason.approvalRequest ||
          item.reason == MozeAttentionReason.approvalReview;
      final detail = switch (item.reason) {
        MozeAttentionReason.approvalRequest => '等待你确认的操作',
        MozeAttentionReason.approvalReview => '等待你复核',
        MozeAttentionReason.taskWaiting => '任务等待你决定',
        MozeAttentionReason.taskFailed => '任务失败，需要处理',
        MozeAttentionReason.taskInterrupted => '任务中断，需要检查',
        MozeAttentionReason.messageAwaiting => '消息等待确认发送',
        MozeAttentionReason.messageDueUnsent => '消息到点未发送',
        MozeAttentionReason.messageFailed => '消息发送失败',
      };
      final preview = item.preview?.trim();
      final title = preview != null && preview.isNotEmpty
          ? preview.substring(0, preview.length.clamp(0, 60))
          : (item.conversationTitle.trim().isNotEmpty
              ? item.conversationTitle.trim()
              : detail);
      out.add(MozeTodayItem(
        id: 'attention:${item.eventId}',
        workspace: workspace,
        kind: isApproval
            ? 'approval'
            : (failed ? 'failedTask' : (waiting ? 'approval' : 'result')),
        title: title,
        detail: detail,
        dueAtMs: item.at?.millisecondsSinceEpoch,
        requiresDecision: isApproval ||
            waiting ||
            item.reason == MozeAttentionReason.messageAwaiting,
        irreversible: item.kind == MozeAttentionKind.message,
        sourceIds: [
          item.eventId,
          if (item.runId != null) item.runId!,
          if (item.sendId != null) item.sendId!
        ],
        fromLocalState: true,
        lastVerifiedAtMs: item.at?.millisecondsSinceEpoch ?? nowMs,
        actionRef: item.eventId,
        actionKind: 'attention',
      ));
    }
    return out;
  }

  Map<String, Object?> _changeAlertFor(
      String ws, MozeBriefingDiff diff, int nowMs) {
    final parts = <String>[];
    if (diff.rescheduled.isNotEmpty)
      parts.add('改期 ${diff.rescheduled.length} 项');
    if (diff.added.isNotEmpty) parts.add('新增 ${diff.added.length} 项');
    if (diff.resolved.isNotEmpty) parts.add('已解决 ${diff.resolved.length} 项');
    if (diff.waiting.isNotEmpty) parts.add('仍在等 ${diff.waiting.length} 项');
    final first = diff.rescheduled.isNotEmpty
        ? diff.rescheduled.first
        : (diff.added.isNotEmpty
            ? diff.added.first
            : (diff.resolved.isNotEmpty ? diff.resolved.first : null));
    final detail =
        first == null ? parts.join('，') : '${first.title} · ${parts.join('，')}';
    return {
      'reminderId':
          'v070_change_${ws}_${mozeSha256Hex(parts.join('|') + detail).substring(0, 12)}',
      'dueAtMs': nowMs + 1500,
      'title': '计划有变',
      'body': detail,
      'workspace': ws,
      'targetKind': 'change',
      'createdAtMs': nowMs,
    };
  }

  /// Refreshes today's briefing with real sources, dedupes the change
  /// notification signature, and updates native reminders.
  MozeBriefingDiff refreshBriefing(
    String workspace, {
    required int nowMs,
    int tzOffsetMinutes = 540,
    List<MozeTodayItem> extras = const [],
    List<String> unavailableSources = const [],
  }) {
    final store = MozeAssistant700Store.shared;
    final calendar = MozeV070CalendarService.shared;
    final unavailable = _unavailableFor(workspace, unavailableSources);
    final mergedExtras = [
      ...extras,
      ...(_realSourceExtras[workspace] ?? const <MozeTodayItem>[]),
      ..._planDerivedItems(workspace, nowMs),
    ];
    final allEvents = [
      ...store.eventsFor(workspace),
      ...calendar.deviceEvents.where((e) => e.workspace == workspace)
    ];
    final diff = store.refreshBriefing(
      workspace,
      nowMs: nowMs,
      tzOffsetMinutes: tzOffsetMinutes,
      extras: mergedExtras,
      unavailableSources: unavailable,
      externalEvents:
          calendar.deviceEvents.where((e) => e.workspace == workspace).toList(),
    );
    final settings = store.assistantSettingsFor(workspace);
    final meaningful = diff.added.isNotEmpty ||
        diff.rescheduled.isNotEmpty ||
        diff.resolved.isNotEmpty;
    if (meaningful && settings['change'] != false) {
      final sig = [
        for (final i in diff.rescheduled) '${i.id}:${i.dueAtMs}:${i.title}',
        for (final i in diff.added) '${i.id}:${i.dueAtMs}',
        for (final i in diff.resolved) '${i.id}',
      ].join('|');
      if (_lastChangeSignature[workspace] != sig) {
        _lastChangeSignature[workspace] = sig;
        final alert = _changeAlertFor(workspace, diff, nowMs);
        store.queueAlert(workspace, alert);
        unawaited(syncReminders(workspace));
      }
    }
    // allEvents referenced only to keep source coupling explicit for future
    // persistence-backed calendar entries.
    assert(allEvents.length >= 0);
    return diff;
  }

  ({int start, int end, String? label}) _quietHoursFor(
      String workspace, int nowMs) {
    final store = MozeAssistant700Store.shared;
    final pref = mozeQuietHoursFor(
      prefs: store.prefsFor(workspace),
      workspace: workspace,
      nowMs: nowMs,
    );
    if (pref != null)
      return (
        start: pref.startHour,
        end: pref.endHour,
        label: pref.sourceLabel
      );
    final settings = store.assistantSettingsFor(workspace);
    final s = settings['quietStartHour'] is num
        ? (settings['quietStartHour'] as num).toInt()
        : -1;
    final e = settings['quietEndHour'] is num
        ? (settings['quietEndHour'] as num).toInt()
        : -1;
    return (start: s, end: e, label: s >= 0 && e >= 0 ? '主动助手安静时段' : null);
  }

  int _nextLocalHour(int nowMs, int tzOffsetMinutes, int hour) {
    // Use the device's local calendar so DST transitions add or remove the
    // real hour instead of keeping a stale fixed UTC offset.
    final local = DateTime.fromMillisecondsSinceEpoch(nowMs);
    var targetLocal = DateTime(local.year, local.month, local.day, hour);
    var targetMs = targetLocal.millisecondsSinceEpoch;
    if (targetMs <= nowMs) {
      targetLocal = DateTime(local.year, local.month, local.day + 1, hour);
      targetMs = targetLocal.millisecondsSinceEpoch;
    }
    return targetMs;
  }

  /// Rebuilds all local reminders for a workspace and syncs them with the OS.
  ///
  /// Native calls are serialized per workspace so a slower, older snapshot
  /// cannot overwrite the latest one after two edits finish close together.
  /// Background callers keep the safe default; UI handlers that report a
  /// result to the person pass [throwOnFailure] and surface the failure.
  Future<void> syncReminders(
    String workspace, {
    bool throwOnFailure = false,
  }) {
    final previous = _reminderSyncChains[workspace] ?? Future<void>.value();
    final chained = previous.catchError((_) {}).then((_) async {
      await _syncRemindersNow(workspace, throwOnFailure: throwOnFailure);
    });
    _reminderSyncChains[workspace] = chained;
    return chained.whenComplete(() {
      if (identical(_reminderSyncChains[workspace], chained)) {
        _reminderSyncChains.remove(workspace);
      }
    });
  }

  Future<void> _syncRemindersNow(
    String workspace, {
    required bool throwOnFailure,
  }) async {
    _activeWorkspaces.add(workspace);
    final store = MozeAssistant700Store.shared;
    if (!store.isLoaded(workspace)) {
      lastReminderSyncSucceeded = true;
      return;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final settings = store.assistantSettingsFor(workspace);
    final hideBody = settings['hideNotificationContent'] != false;
    final quiet = _quietHoursFor(workspace, nowMs);
    final dayKeyNow = mozeLocalDayKey(nowMs, tz);
    final responsibleDevice = workspace == 'local'
        ? (defaultTargetPlatform == TargetPlatform.macOS
            ? '本机 Mac'
            : defaultTargetPlatform == TargetPlatform.android
                ? '本机 Android'
                : '本机')
        : '${workspace.substring(4)} 的 Mac';
    await MozeUnifiedSnoozeStore.shared.ensureLoaded();
    final items = <Map<String, Object?>>[];
    void addItem(Map<String, Object?> item, {bool proactive = false, int priority = 1}) {
      var due = (item['dueAtMs'] as num?)?.toInt() ?? 0;
      if (due <= 0) return;
      if (quiet.start >= 0 &&
          quiet.end >= 0 &&
          mozeInQuietHours(due, tz, quiet.start, quiet.end)) {
        // Defer rather than drop: the item must reappear as soon as the quiet
        // window ends, without changing its in-app due time or task state.
        due = mozeFirstTimeAfterQuietHours(
          due,
          tz,
          quiet.start,
          quiet.end,
        );
      }
      final copy = Map<String, Object?>.from(item);
      copy['dueAtMs'] = due;
      copy['hideBody'] = hideBody;
      copy['responsibleDevice'] = responsibleDevice;
      if (proactive) {
        copy['_proactive'] = true;
        copy['_priority'] = priority;
      }
      final body = copy['body'];
      if (body is String && body.trim().isNotEmpty && !body.contains('负责')) {
        copy['body'] = '${body.trim()} · 由$responsibleDevice负责';
      }
      items.add(copy);
    }

    // Departure / arrival / preparation / conditional reminders for events.
    // Recurring masters are expanded into the next two weeks so each
    // occurrence gets a concrete, independent OS reminder identity.
    final reminderEvents = mozeEffectiveOccurrences(
      store.eventsFor(workspace),
      fromMs: nowMs - 2 * 3600 * 1000,
      toMs: nowMs + 14 * 24 * 3600 * 1000,
      max: 500,
    );
    for (final e in reminderEvents) {
      if (!e.active) continue;
      if (e.startAtMs < nowMs - 2 * 3600 * 1000) continue;
      for (final r in e.reminders.where((r) => r.active)) {
        if (r.atMs <= nowMs + 500) continue;
        final todayId = 'reminder:${e.id}:${r.id}';
        if (store.isMutedToday(workspace, todayId,
            nowMs: nowMs, tzOffsetMinutes: tz)) {
          continue;
        }
        if (r.kind == 'followup') {
          addItem({
            'reminderId': 'v070_ev_${e.id}_${r.id}',
            'dueAtMs': r.atMs,
            'title': '条件提醒 · ${e.title}',
            'body':
                '${r.label}；${mozeFormatLocalTime(e.startAtMs, e.tzOffsetMinutes)} 开始。轻点核实或改期',
            'workspace': workspace,
            'targetKind': 'event',
            'targetRef': e.id,
            'hideBody': hideBody,
          });
        } else if (settings['departure'] != false) {
          final when = mozeFormatLocalTime(r.atMs, e.tzOffsetMinutes);
          addItem({
            'reminderId': 'v070_ev_${e.id}_${r.id}',
            'dueAtMs': r.atMs,
            'title': '$when ${r.kind == 'prep' ? '开始准备' : '出发'} · ${e.title}',
            'body':
                '${e.location ?? e.title} · ${mozeFormatLocalTime(e.startAtMs, e.tzOffsetMinutes)} 开始${e.travelMinutes > 0 ? " · 路程 ${e.travelMinutes} 分钟" : ""}',
            'workspace': workspace,
            'targetKind': 'event',
            'targetRef': e.id,
            'hideBody': hideBody,
          });
        }
      }
      // Fallback for imported/external events with travel info but no reminders.
      if (e.reminders.isEmpty &&
          e.travelMinutes > 0 &&
          settings['departure'] != false) {
        final depart =
            e.startAtMs - (e.earlyArrivalMinutes + e.travelMinutes) * 60000;
        final departItemId = 'event:${e.id}:depart';
        if (depart > nowMs + 500 &&
            !store.isMutedToday(workspace, departItemId,
                nowMs: nowMs, tzOffsetMinutes: tz)) {
          addItem({
            'reminderId': 'v070_ev_${e.id}_depart_fallback',
            'dueAtMs': depart,
            'title':
                '${mozeFormatLocalTime(depart, e.tzOffsetMinutes)} 出发 · ${e.title}',
            'body':
                '路程 ${e.travelMinutes} 分钟，${mozeFormatLocalTime(e.startAtMs, e.tzOffsetMinutes)} 开始',
            'workspace': workspace,
            'targetKind': 'event',
            'targetRef': e.id,
            'hideBody': hideBody,
          });
        }
      }
    }

    // Follow-up cases.
    for (final c in store.casesFor(workspace)) {
      if (c.status != MozeFollowUpStatus.active &&
          c.status != MozeFollowUpStatus.newReply &&
          c.status != MozeFollowUpStatus.unknown &&
          c.status != MozeFollowUpStatus.snoozed) continue;
      if (c.muted) continue;
      if (MozeUnifiedSnoozeStore.shared.isCaseSnoozed(c.id, nowMs: nowMs)) continue;
      final due =
          c.status == MozeFollowUpStatus.snoozed && c.snoozeUntilMs != null
              ? (c.snoozeUntilMs! > c.dueAtMs ? c.snoozeUntilMs! : c.dueAtMs)
              : c.dueAtMs;
      if (due <= nowMs + 500) continue;
      if (store.isMutedToday(workspace, 'case:${c.id}',
          nowMs: nowMs, tzOffsetMinutes: tz)) {
        continue;
      }
      addItem({
        'reminderId': 'v070_case_${c.id}',
        'dueAtMs': due,
        'title': '跟进 · ${c.title}',
        'body': '${c.deliverable} · 到期核对证据（不会自动发送消息）',
        'workspace': workspace,
        'targetKind': 'case',
        'targetRef': c.id,
        'hideBody': hideBody,
      }, proactive: true, priority: c.status == MozeFollowUpStatus.newReply ? 2 : 1);
    }

    // Local todos with an explicit due time. Undated todos stay in the list
    // and never receive an invented reminder.
    for (final t in store.todosFor(workspace)) {
      if (!t.active) continue;
      final due = t.dueAtMs;
      if (due == null || due <= nowMs + 500) continue;
      if (store.isMutedToday(workspace, 'todo:${t.id}',
          nowMs: nowMs, tzOffsetMinutes: tz)) {
        continue;
      }
      addItem({
        'reminderId': 'v070_todo_${t.id}',
        'dueAtMs': due,
        'title': '待办 · ${t.title}',
        'body': '截止 ${mozeFormatLocalTime(due, tz, date: true)}；轻点查看本地待办',
        'workspace': workspace,
        'targetKind': 'todo',
        'targetRef': t.id,
        'hideBody': hideBody,
      });
    }

    // Morning briefing & evening omissions.
    final dayKey = dayKeyNow;
    if (settings['morning'] != false) {
      final due = _nextLocalHour(nowMs, tz, 8);
      final pending = todayItemsFor(
        workspace,
        nowMs: due,
        tzOffsetMinutes: tz,
      ).where((i) => i.muted != true && i.kind != 'source').toList();
      if (pending.isNotEmpty) {
        addItem({
          'reminderId': 'v070_morning_${workspace}_${mozeLocalDayKey(due, tz)}',
          'dueAtMs': due,
          'title': '早间安排 · 今天最值得注意的事',
          'body':
              '${pending.length} 项：${pending.take(2).map((i) => i.title).join('；')}',
          'workspace': workspace,
          'targetKind': 'morning',
          'hideBody': hideBody,
        });
      }
    }
    if (settings['evening'] != false) {
      final due = _nextLocalHour(nowMs, tz, 21);
      final pending = todayItemsFor(
        workspace,
        nowMs: due,
        tzOffsetMinutes: tz,
      ).where((i) => i.muted != true && i.kind != 'source').toList();
      if (pending.isNotEmpty) {
        addItem({
          'reminderId': 'v070_evening_${workspace}_${mozeLocalDayKey(due, tz)}',
          'dueAtMs': due,
          'title': '晚间漏项 · ${pending.length} 项仍待处理',
          'body': pending.take(2).map((i) => i.title).join('；'),
          'workspace': workspace,
          'targetKind': 'evening',
          'hideBody': hideBody,
        });
      }
    }

    // Watch and change alerts are persisted with the workspace. Retain each
    // one through its effective delivery time (including a quiet-hours
    // deferral) so a later resync cannot cancel a pending OS notification.
    final expiredAlertIds = <String>{};
    for (final alert in store.alertsFor(workspace)) {
      final originalDue = (alert['dueAtMs'] as num?)?.toInt() ?? 0;
      if (originalDue <= 0) {
        final id = alert['reminderId'];
        if (id is String && id.isNotEmpty) expiredAlertIds.add(id);
        continue;
      }
      if (!mozeAlertRetainedAt(
        nowMs,
        originalDue,
        tz,
        quiet.start,
        quiet.end,
      )) {
        final id = alert['reminderId'];
        if (id is String && id.isNotEmpty) expiredAlertIds.add(id);
        continue;
      }
      addItem({...alert, 'hideBody': hideBody}, proactive: true, priority: alert['priority'] is num ? (alert['priority'] as num).toInt() : 1);
    }
    if (expiredAlertIds.isNotEmpty) {
      try {
        await store.removeAlerts(workspace, reminderIds: expiredAlertIds);
      } catch (e, st) {
          // Expired alerts stay in storage for a later retry; they are already // excluded from this payload when their delivery window has elapsed.
          mozeLog.warn('v070_assistant_center', 'caught exception in v070_assistant_center.removeAlerts', e, st);
        }
    }
    // Keep only future items and current-day ephemeral alerts; native sync
    // cancels anything no longer present.
    // Apply real proactive daily cap, project exceptions, ignore-once and
    // source deduplication. Explicit departure/todo time alarms are untouched.
    final policy = MozeProactivePolicy(
      dailyCap: (settings['proactiveDailyCap'] as num?)?.toInt() ?? 5,
      exemptProjectIds: {
        for (final e in (settings['proactiveExemptProjects'] as List? ?? const [])) '$e'
      },
      mutedProjectIds: {
        for (final e in (settings['proactiveMutedProjects'] as List? ?? const [])) '$e'
      },
    );
    final ignoredOnce = {
      for (final e in (settings['proactiveIgnoredOnce'] as List? ?? const [])) '$e'
    };
    final fixed = <String, Map<String, Object?>>{};
    final proactiveByKey = <String, Map<String, Object?>>{};
    for (final rawItem in items) {
      final due = (rawItem['dueAtMs'] as num?)?.toInt() ?? 0;
      if (due <= nowMs) continue;
      final item = Map<String, Object?>.from(rawItem);
      final reminderId = '${item['reminderId'] ?? ''}';
      if (item['_proactive'] == true) {
        final targetKey = '${item['targetKind'] ?? 'alert'}:${item['targetRef'] ?? reminderId}';
        final itemKey = '$reminderId|$targetKey';
        proactiveByKey.putIfAbsent(itemKey, () => item);
      } else {
        fixed.putIfAbsent(reminderId, () => item);
      }
    }
    final candidates = <MozeProactiveCandidate>[];
    final itemByEventKey = <String, Map<String, Object?>>{};
    for (final entry in proactiveByKey.entries) {
      final item = entry.value;
      final eventKey = '${item['targetKind'] ?? 'alert'}:${item['targetRef'] ?? item['reminderId']}';
      if (itemByEventKey.containsKey(eventKey)) continue;
      itemByEventKey[eventKey] = item;
      candidates.add(MozeProactiveCandidate(
        eventKey: eventKey,
        title: '${item['title'] ?? ''}',
        atMs: (item['dueAtMs'] as num).toInt(),
        sourceDevice: '$responsibleDevice',
        priority: (item['_priority'] as num?)?.toInt() ?? 1,
      ));
    }
    final decision = selectMozeProactiveAlerts(
      candidates: candidates,
      policy: policy,
      nowMs: nowMs,
      tzOffsetMinutes: tz,
      ignoredOnceKeys: ignoredOnce,
    );
    final merged = <Map<String, Object?>>[
      ...fixed.values,
      for (final c in decision.shown)
        if (itemByEventKey[c.eventKey] != null) itemByEventKey[c.eventKey]!,
    ]..sort((a, b) =>
        ((a['dueAtMs'] as num?)?.toInt() ?? 0).compareTo((b['dueAtMs'] as num?)?.toInt() ?? 0));
    _proactiveSummaries[workspace] = {
      'shownCount': decision.shown.length,
      'suppressedCount': decision.suppressedReasons.length + (proactiveByKey.length - candidates.length),
      'reasons': decision.suppressedReasons.values.toSet().toList(),
      'dailyCap': policy.dailyCap,
    };
    final payload = [
      for (final item in merged)
        {
          for (final e in item.entries)
            if (!e.key.startsWith('_')) e.key: e.value,
        },
    ];
    try {
      final res = await MozeV070Native.instance.syncReminders(payload);
      lastReminderSyncAtMs = nowMs;
      lastReminderPermission = res;
      lastReminderSyncSucceeded = res['ok'] != false;
      lastReminderError = res['granted'] == false
          ? (res['reason'] == 'exact_alarm_restricted'
              ? '系统限制了精确闹钟；提醒可能稍有延迟，可在系统设置中允许'
              : res['reason'] == 'qa_isolated_in_app_only'
                  ? '当前隔离环境仅使用应用内提醒，未注册系统通知'
                  : res['reason'] == 'notification_status_unavailable'
                      ? '无法读取系统通知权限状态；提醒已保存在应用内，请稍后重试'
                      : '系统通知未开启；提醒只会保存在应用内')
          : (res['ok'] == false
              ? (res['error'] as String?) ?? '本地提醒同步失败'
              : null);
      if (res['ok'] == false && throwOnFailure) {
        throw StateError(lastReminderError ?? '本地提醒同步失败');
      }
    } catch (e) {
      lastReminderSyncSucceeded = false;
      lastReminderError = '本地提醒同步失败：$e';
      notifyListeners();
      if (throwOnFailure) rethrow;
    }
    assert(dayKey.isNotEmpty);
    notifyListeners();
  }

  /// Foreground tick: checks watcher rules from real snapshots and refreshes
  /// calendar/today; never runs paid models.
  Future<void> tick(String workspace, {bool Function()? shouldContinue}) async {
    bool alive() => shouldContinue == null || shouldContinue();
    init();
    _activeWorkspaces.add(workspace);
    final store = MozeAssistant700Store.shared;
    if (!store.isLoaded(workspace)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _kickFollowUpEvidenceCheck(workspace, now);
    final nowDate = DateTime.now();
    final lastCalendarRefresh = _lastCalendarRefresh[workspace];
    if (lastCalendarRefresh == null ||
        nowDate.difference(lastCalendarRefresh) >=
            const Duration(seconds: 60)) {
      _lastCalendarRefresh[workspace] = nowDate;
      await MozeV070CalendarService.shared.refresh(workspace: workspace);
      if (!alive()) return;
    }
    for (final rule in store.rulesFor(workspace)) {
      if (!alive()) return;
      final expired = rule.stopAtMs > 0 && now >= rule.stopAtMs;
      if (expired) {
        if (rule.enabled || !rule.paused || rule.lastReason != 'expired') {
          await store.upsertRule(
            workspace,
            rule.copyWith(
              enabled: false,
              paused: true,
              lastReason: 'expired',
              lastCheckAtMs: now,
            ),
          );
          if (!alive()) return;
          await MozeV070WatchController.shared
              .cancelRuleAlerts(workspace, rule.id);
        }
        continue;
      }
      if (!rule.enabled || rule.paused) {
        continue;
      }
      final last = MozeV070WatchController.shared.lastCheckFor(rule.id);
      if (last == null || now - last.atMs >= 15000) {
        if (!alive()) return;
        await MozeV070WatchController.shared
            .checkRule(workspace, rule, dryRun: false);
        if (!alive()) return;
      }
    }
    if (_lastPlanRecovery == null ||
        nowDate.difference(_lastPlanRecovery!) >= const Duration(seconds: 45)) {
      _lastPlanRecovery = nowDate;
      for (final plan in store.plansFor(workspace)) {
        if (plan.paused ||
            plan.status == 'cancelled' ||
            plan.status == 'done' ||
            plan.status == 'expired') {
          continue;
        }
        final needsReadOnlyVerification = plan.status == 'needsVerify' ||
            plan.steps.any(
                (s) => s.status == MozeDelegationStepStatus.awaitingVerify);
        if (!needsReadOnlyVerification) continue;
        await MozeV070DelegationController.shared
            .resumeVerify(workspace, plan.id);
      }
    }
    unawaited(MozeUnifiedSnoozeStore.shared.ensureLoaded(refreshDevices: true));
    final deviceEvents = MozeV070CalendarService.shared.deviceEvents
        .where((e) => e.workspace == workspace)
        .toList(growable: false);
    if (!alive()) return;
    await store.expireFollowUpSnoozes(workspace, nowMs: now);
    if (!alive()) return;
    store.refreshBriefing(
      workspace,
      nowMs: now,
      tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      extras: [
        ...(_realSourceExtras[workspace] ?? const <MozeTodayItem>[]),
        ..._planDerivedItems(workspace, now),
      ],
      unavailableSources:
          _realUnavailableSources[workspace] ?? const <String>[],
      externalEvents: deviceEvents,
    );
    if (!alive()) return;
    await syncReminders(workspace);
    notifyListeners();
  }
}
