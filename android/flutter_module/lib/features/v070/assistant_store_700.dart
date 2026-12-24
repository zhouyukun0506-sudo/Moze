// Moze 0.7.0 (700) F3 today briefing + shared assistant store.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/moze_bridge.dart';
import '../v060/source_ref.dart';
import 'action_schedule_700.dart';
import 'privacy_exclusions_080.dart';
import 'followup_watch_700.dart';
import 'delegation_voice_700.dart';

class MozeStoreFailure implements Exception {
  const MozeStoreFailure(this.message, {this.code = 'store_failed'});
  final String message;
  final String code;
  @override
  String toString() => message;
}

class MozeTodayItem {
  const MozeTodayItem({
    required this.id,
    required this.workspace,
    required this.kind,
    required this.title,
    required this.detail,
    this.dueAtMs,
    this.requiresDecision = false,
    this.irreversible = false,
    this.sourceIds = const [],
    this.fromLocalState = true,
    this.unavailableSources = const [],
    this.muted = false,
    this.lastVerifiedAtMs,
    this.actionRef,
    this.actionKind,
  });
  final String id;
  final String workspace;
  final String
      kind; // departure | arrival | followup | approval | failedTask | result | schedule | source
  final String title;
  final String detail;
  final int? dueAtMs;
  final bool requiresDecision;
  final bool irreversible;
  final List<String> sourceIds;
  final bool fromLocalState;
  final List<String> unavailableSources;
  final bool muted;
  final int? lastVerifiedAtMs;
  final String? actionRef;
  final String? actionKind;

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'kind': kind,
        'title': title,
        'detail': detail,
        if (dueAtMs != null) 'dueAtMs': dueAtMs,
        'requiresDecision': requiresDecision,
        'irreversible': irreversible,
        'sourceIds': sourceIds,
        'fromLocalState': fromLocalState,
        'unavailableSources': unavailableSources,
        'muted': muted,
        if (lastVerifiedAtMs != null) 'lastVerifiedAtMs': lastVerifiedAtMs,
        if (actionRef != null) 'actionRef': actionRef,
        if (actionKind != null) 'actionKind': actionKind,
      };

  static MozeTodayItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final workspace = raw['workspace'];
    if (id is! String || workspace is! String) return null;
    List<String> strings(Object? value) => value is List
        ? value.whereType<String>().toList(growable: false)
        : const [];
    int? number(Object? value) => value is num ? value.toInt() : null;
    return MozeTodayItem(
      id: id,
      workspace: workspace,
      kind: raw['kind'] is String ? raw['kind'] as String : 'schedule',
      title: raw['title'] is String ? raw['title'] as String : '',
      detail: raw['detail'] is String ? raw['detail'] as String : '',
      dueAtMs: number(raw['dueAtMs']),
      requiresDecision: raw['requiresDecision'] == true,
      irreversible: raw['irreversible'] == true,
      sourceIds: strings(raw['sourceIds']),
      fromLocalState: raw['fromLocalState'] != false,
      unavailableSources: strings(raw['unavailableSources']),
      muted: raw['muted'] == true,
      lastVerifiedAtMs: number(raw['lastVerifiedAtMs']),
      actionRef: raw['actionRef'] is String ? raw['actionRef'] as String : null,
      actionKind:
          raw['actionKind'] is String ? raw['actionKind'] as String : null,
    );
  }
}

int _todayUrgency(MozeTodayItem i, int nowMs) {
  var score = 0;
  if (i.dueAtMs != null) {
    final delta = i.dueAtMs! - nowMs;
    if (delta <= 0)
      score += 100;
    else if (delta <= 30 * 60000)
      score += 60;
    else if (delta <= 2 * 3600000)
      score += 35;
    else
      score += 10;
  }
  if (i.irreversible) score += 30;
  if (i.requiresDecision) score += 20;
  if (i.kind == 'departure') score += 15;
  return score;
}

String mozeLocalDayKey(int epochMs, int tzOffsetMinutes) {
  final l = DateTime.fromMillisecondsSinceEpoch(
      epochMs + tzOffsetMinutes * 60000,
      isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year.toString().padLeft(4, '0')}-${two(l.month)}-${two(l.day)}';
}

/// Merges schedule, follow-ups and optional attention items; dedupes by linked
/// source identity; sorts by urgency / irreversible deadline / decision need.
List<MozeTodayItem> mozeBuildTodayBriefing({
  required String workspace,
  required int nowMs,
  Iterable<MozeScheduleEvent> events = const [],
  Iterable<MozeFollowUpCase> cases = const [],
  Iterable<MozeTodayItem> extras = const [],
  Set<String> mutedIds = const {},
  List<String> unavailableSources = const [],
  int quietStartHour = -1,
  int quietEndHour = -1,
  int tzOffsetMinutes = 540,
  Map<String, String> mutedDayKeys = const {},
}) {
  final todayKey = mozeLocalDayKey(nowMs, tzOffsetMinutes);
  bool isMuted(String id, bool inlineMuted) =>
      inlineMuted || mutedIds.contains(id) || mutedDayKeys[id] == todayKey;
  final merged = <String, MozeTodayItem>{};
  void put(MozeTodayItem item) {
    if (item.workspace != workspace) return; // strict workspace isolation
    final key = item.id;
    final muted = isMuted(key, item.muted);
    final existing = merged[key];
    if (existing == null) {
      merged[key] = muted ? _copyMuted(item) : item;
      return;
    }
    // Deduplicate: keep earliest due, merge provenance and unavailable sources.
    final sources =
        {...existing.sourceIds, ...item.sourceIds}.toList(growable: false);
    merged[key] = MozeTodayItem(
      id: key,
      workspace: workspace,
      kind: existing.kind,
      title: existing.title,
      detail: existing.detail,
      dueAtMs: existing.dueAtMs != null && item.dueAtMs != null
          ? (existing.dueAtMs! < item.dueAtMs!
              ? existing.dueAtMs
              : item.dueAtMs)
          : (existing.dueAtMs ?? item.dueAtMs),
      requiresDecision: existing.requiresDecision || item.requiresDecision,
      irreversible: existing.irreversible || item.irreversible,
      sourceIds: sources,
      fromLocalState: existing.fromLocalState && item.fromLocalState,
      unavailableSources: {
        ...existing.unavailableSources,
        ...item.unavailableSources
      }.toList(growable: false),
      muted: existing.muted || item.muted || muted,
      lastVerifiedAtMs: existing.lastVerifiedAtMs ?? item.lastVerifiedAtMs,
      actionRef: existing.actionRef ?? item.actionRef,
      actionKind: existing.actionKind ?? item.actionKind,
    );
  }

  for (final e in events) {
    if (!e.active || e.workspace != workspace) continue;
    // Ignore far-future items for today's briefing unless within 36h.
    if (e.startAtMs - nowMs > 36 * 3600000 || nowMs - e.endAtMs > 2 * 3600000)
      continue;
    final early = e.earlyArrivalMinutes * 60000;
    final travel = e.travelMinutes * 60000;
    final arrive = e.startAtMs - early;
    final depart = arrive - travel;
    final tz = e.tzOffsetMinutes;
    if (e.travelMinutes > 0 || e.earlyArrivalMinutes > 0) {
      final time = mozeFormatLocalTime(depart, tz);
      put(MozeTodayItem(
        id: 'event:${e.id}:depart',
        workspace: workspace,
        kind: 'departure',
        title: e.travelMinutes > 0 ? '$time 出发' : '$time 到场',
        detail: '${e.title}（${mozeFormatLocalTime(e.startAtMs, tz)} 开始）',
        dueAtMs: depart,
        requiresDecision: false,
        irreversible: true,
        sourceIds: [e.id],
        actionRef: e.id,
        actionKind: 'event',
      ));
    }
    put(MozeTodayItem(
      id: 'event:${e.id}:start',
      workspace: workspace,
      kind: 'schedule',
      title: e.title,
      detail: e.location ?? '本地日程',
      dueAtMs: e.startAtMs,
      requiresDecision: e.kind == MozeScheduleKind.todo && !e.movable,
      sourceIds: [e.id],
      actionRef: e.id,
      actionKind: 'event',
    ));
    for (final r in e.reminders.where((x) => x.active)) {
      put(MozeTodayItem(
        id: 'reminder:${e.id}:${r.id}',
        workspace: workspace,
        kind: 'followup',
        title: r.label.isEmpty ? '提醒' : r.label,
        detail: mozeFormatLocalTime(r.atMs, e.tzOffsetMinutes),
        dueAtMs: r.atMs,
        requiresDecision: false,
        irreversible: true,
        sourceIds: [e.id],
        actionRef: e.id,
        actionKind: 'reminder',
      ));
    }
  }
  for (final c in cases) {
    if (c.workspace != workspace || !c.isOpen) continue;
    final overdue = c.dueAtMs <= nowMs;
    put(MozeTodayItem(
      id: 'case:${c.id}',
      workspace: workspace,
      kind: 'followup',
      title: c.title,
      detail: switch (c.status) {
        MozeFollowUpStatus.newReply => '有新回复，但承诺尚未兑现',
        MozeFollowUpStatus.unknown => '还无法核实',
        _ => overdue ? '到期：等待证据核实' : c.deliverable,
      },
      dueAtMs: c.dueAtMs,
      requiresDecision: overdue && c.evidenceSourceId == null,
      sourceIds: [if (c.sourceMessageId != null) c.sourceMessageId!, c.id],
      actionRef: c.id,
      actionKind: 'case',
    ));
  }
  extras.forEach(put);
  if (unavailableSources.isNotEmpty) {
    for (final u in unavailableSources) {
      put(MozeTodayItem(
        id: 'source:$u',
        workspace: workspace,
        kind: 'source',
        title: '来源不可用：$u',
        detail:
            '最后核对时间：${DateTime.fromMillisecondsSinceEpoch(nowMs).toIso8601String()}',
        fromLocalState: false,
        unavailableSources: [u],
        lastVerifiedAtMs: nowMs,
      ));
    }
  }
  final out = merged.values.toList()
    ..sort((a, b) {
      final sa = _todayUrgency(a, nowMs);
      final sb = _todayUrgency(b, nowMs);
      if (sa != sb) return sb.compareTo(sa);
      final da = a.dueAtMs ?? 8640000000000000;
      final db = b.dueAtMs ?? 8640000000000000;
      return da.compareTo(db);
    });
  return out;
}

MozeTodayItem _copyMuted(MozeTodayItem i) => MozeTodayItem(
      id: i.id,
      workspace: i.workspace,
      kind: i.kind,
      title: i.title,
      detail: i.detail,
      dueAtMs: i.dueAtMs,
      requiresDecision: i.requiresDecision,
      irreversible: i.irreversible,
      sourceIds: i.sourceIds,
      fromLocalState: i.fromLocalState,
      unavailableSources: i.unavailableSources,
      muted: true,
      lastVerifiedAtMs: i.lastVerifiedAtMs,
      actionRef: i.actionRef,
      actionKind: i.actionKind,
    );

extension _FollowUpOpen on MozeFollowUpCase {
  bool get isOpen =>
      status == MozeFollowUpStatus.active ||
      status == MozeFollowUpStatus.newReply ||
      status == MozeFollowUpStatus.unknown ||
      status == MozeFollowUpStatus.suggested ||
      status == MozeFollowUpStatus.snoozed;
}

class MozeBriefingDiff {
  const MozeBriefingDiff(
      {required this.added,
      required this.rescheduled,
      required this.resolved,
      required this.unchanged,
      required this.waiting});
  final List<MozeTodayItem> added;
  final List<MozeTodayItem> rescheduled;
  final List<MozeTodayItem> resolved;
  final List<MozeTodayItem> unchanged;
  final List<MozeTodayItem> waiting;
}

MozeBriefingDiff mozeDiffBriefings(
    List<MozeTodayItem> previous, List<MozeTodayItem> current) {
  final prev = {for (final i in previous) i.id: i};
  final cur = {for (final i in current) i.id: i};
  final added = <MozeTodayItem>[];
  final rescheduled = <MozeTodayItem>[];
  final resolved = <MozeTodayItem>[];
  final unchanged = <MozeTodayItem>[];
  final waiting = <MozeTodayItem>[];
  for (final i in current) {
    final old = prev[i.id];
    if (old == null) {
      added.add(i);
    } else if ((old.dueAtMs ?? 0) != (i.dueAtMs ?? 0) ||
        old.title != i.title ||
        old.detail != i.detail) {
      rescheduled.add(i);
    } else if (i.requiresDecision) {
      waiting.add(i);
    } else {
      unchanged.add(i);
    }
  }
  for (final old in previous) {
    if (!cur.containsKey(old.id)) resolved.add(old);
  }
  return MozeBriefingDiff(
      added: added,
      rescheduled: rescheduled,
      resolved: resolved,
      unchanged: unchanged,
      waiting: waiting);
}

bool _sameBriefing(List<MozeTodayItem> a, List<MozeTodayItem> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i];
    final y = b[i];
    if (x.id != y.id ||
        x.workspace != y.workspace ||
        x.kind != y.kind ||
        x.title != y.title ||
        x.detail != y.detail ||
        x.dueAtMs != y.dueAtMs ||
        x.requiresDecision != y.requiresDecision ||
        x.irreversible != y.irreversible ||
        x.fromLocalState != y.fromLocalState ||
        x.muted != y.muted ||
        x.actionRef != y.actionRef ||
        x.actionKind != y.actionKind) {
      return false;
    }
  }
  return true;
}

bool mozeInQuietHours(
    int epochMs, int tzOffsetMinutes, int startHour, int endHour) {
  if (startHour < 0 || endHour < 0 || startHour == endHour) return false;
  final l = DateTime.fromMillisecondsSinceEpoch(
      epochMs + tzOffsetMinutes * 60000,
      isUtc: true);
  if (startHour < endHour) return l.hour >= startHour && l.hour < endHour;
  return l.hour >= startHour || l.hour < endHour; // crosses midnight
}

/// Returns the first moment after a quiet window when an item that fell inside
/// it may be delivered. Uses the device's local wall clock so DST transitions
/// keep the configured end hour instead of a stale fixed UTC offset.
int mozeFirstTimeAfterQuietHours(
  int epochMs,
  int tzOffsetMinutes,
  int startHour,
  int endHour,
) {
  if (!mozeInQuietHours(epochMs, tzOffsetMinutes, startHour, endHour)) {
    return epochMs;
  }
  // Evaluate the wall clock in the caller-provided offset. Using the host's
  // local DateTime here would shift the end boundary whenever the workspace
  // or test time zone differs from the machine time zone.
  final wall = DateTime.fromMillisecondsSinceEpoch(
    epochMs + tzOffsetMinutes * 60000,
    isUtc: true,
  );
  var targetWall = DateTime.utc(
    wall.year,
    wall.month,
    wall.day,
    endHour,
  );
  final targetMs = targetWall.millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  if (startHour > endHour && wall.hour >= startHour) {
    targetWall = DateTime.utc(wall.year, wall.month, wall.day + 1, endHour);
    return targetWall.millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  }
  if (targetMs <= epochMs) {
    targetWall = DateTime.utc(wall.year, wall.month, wall.day + 1, endHour);
    return targetWall.millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  }
  return targetMs;
}

/// Effective OS delivery time for a short-lived alert, including a quiet-hours
/// deferral computed in the caller's workspace time zone.
int mozeAlertDeliveryDueMs(
  int dueAtMs,
  int tzOffsetMinutes,
  int quietStartHour,
  int quietEndHour,
) {
  if (dueAtMs <= 0) return dueAtMs;
  if (quietStartHour < 0 || quietEndHour < 0) return dueAtMs;
  if (!mozeInQuietHours(
      dueAtMs, tzOffsetMinutes, quietStartHour, quietEndHour)) {
    return dueAtMs;
  }
  return mozeFirstTimeAfterQuietHours(
    dueAtMs,
    tzOffsetMinutes,
    quietStartHour,
    quietEndHour,
  );
}

/// Alerts remain persisted for five minutes after their effective delivery so
/// a foreground resync can never cancel a pending or just-fired OS reminder.
bool mozeAlertRetainedAt(
  int nowMs,
  int dueAtMs,
  int tzOffsetMinutes,
  int quietStartHour,
  int quietEndHour,
) {
  final effective = mozeAlertDeliveryDueMs(
    dueAtMs,
    tzOffsetMinutes,
    quietStartHour,
    quietEndHour,
  );
  return effective > 0 && nowMs <= effective + 5 * 60 * 1000;
}

class MozeDraftSchedulePreview {
  const MozeDraftSchedulePreview({
    required this.event,
    required this.earlyArrivalMinutes,
    required this.prepMinutes,
    required this.earlySourceLabel,
    required this.prepSourceLabel,
    required this.conflicts,
    this.travelMissing = false,
  });
  final MozeScheduleEvent event;
  final int earlyArrivalMinutes;
  final int prepMinutes;
  final String earlySourceLabel;
  final String prepSourceLabel;
  final List<MozeScheduleConflict> conflicts;
  final bool travelMissing;
}

class MozeConfirmResult {
  const MozeConfirmResult({
    required this.ok,
    this.alreadyConfirmed = false,
    this.needsInput = false,
    this.event,
    this.todo,
    this.followUp,
    this.conflicts = const [],
    this.message = '',
  });
  final bool ok;
  final bool alreadyConfirmed;
  final bool needsInput;
  final MozeScheduleEvent? event;
  final MozeLocalTodo? todo;
  final MozeFollowUpCase? followUp;
  final List<MozeScheduleConflict> conflicts;
  final String message;
}

class _WsSnapshot {
  _WsSnapshot({
    required this.drafts,
    required this.events,
    required this.cases,
    required this.rules,
    required this.plans,
    required this.prefs,
    required this.alerts,
    required this.mutedDayKeys,
    required this.mutedTz,
    required this.lastBriefing,
    required this.briefingInitialized,
    required this.undoStack,
    required this.assistantSettings,
    required this.todos,
  });
  final List<MozeActionDraft> drafts;
  final List<MozeScheduleEvent> events;
  final List<MozeLocalTodo> todos;
  final List<MozeFollowUpCase> cases;
  final List<MozeWatchRule> rules;
  final List<MozeDelegationPlan> plans;
  final List<MozePreference> prefs;
  final List<Map<String, Object?>> alerts;
  final Map<String, String> mutedDayKeys;
  final Map<String, int> mutedTz;
  final List<MozeTodayItem> lastBriefing;
  final bool briefingInitialized;
  final List<List<MozeScheduleEvent>> undoStack;
  final Map<String, Object?> assistantSettings;
}

class MozeAssistant700Store extends ChangeNotifier {
  MozeAssistant700Store._();
  static final MozeAssistant700Store shared = MozeAssistant700Store._();

  static const int schemaVersion = 1;
  static String storageKey(String workspace) =>
      'moze_assistant700_${mozeSha256Hex(workspace).substring(0, 16)}';

  final Map<String, List<MozeActionDraft>> _drafts = {};
  final Map<String, List<MozeScheduleEvent>> _events = {};
  final Map<String, List<MozeLocalTodo>> _todos = {};
  final Map<String, List<MozeFollowUpCase>> _cases = {};
  final Map<String, List<MozeWatchRule>> _rules = {};
  final Map<String, List<MozeDelegationPlan>> _plans = {};
  final Map<String, List<MozePreference>> _prefs = {};
  // Short-lived reminders produced by change detection and watcher rules.
  // Persisting them keeps a foreground resync after restart from cancelling a
  // notification that is still pending or deferred by quiet hours.
  final Map<String, List<Map<String, Object?>>> _alerts = {};
  // Device calendar events are a read-through mirror of the OS calendar, not
  // local records; they participate in conflict checks and today's briefing.
  final Map<String, List<MozeScheduleEvent>> _deviceEvents = {};
  final Map<String, Map<String, Object?>> _assistantSettings = {};
  // itemId -> local day key on which "today" mute expires (cross-day/timezone safe).
  final Map<String, Map<String, String>> _mutedDayKeys = {};
  final Map<String, Map<String, int>> _mutedTz = {};
  final Map<String, List<MozeTodayItem>> _lastBriefing = {};
  final Set<String> _briefingInitialized = {};
  // Each reschedule stores the complete event list before the change so undo
  // also restores single-occurrence exceptions created or shifted with it.
  final Map<String, List<List<MozeScheduleEvent>>> _undoStack = {};
  final Map<String, int> _revisions = {};
  final Map<String, String> _loadState = {}; // idle | loading | ready | failed
  final Map<String, String?> _loadError = {};
  final Map<String, String?> _saveError = {};
  final Map<String, Future<bool>> _loadTasks = {};
  final Map<String, Future<bool>> _persistTasks = {};
  final Map<String, bool> _dirty = {};
  final Map<String, Future<void>> _opChains = {};

  // ------------------------------------------------------------------ reads
  List<MozeActionDraft> draftsFor(String ws) =>
      List.unmodifiable(_drafts[ws] ?? const []);
  List<MozeScheduleEvent> eventsFor(String ws) =>
      List.unmodifiable(_events[ws] ?? const []);
  List<MozeLocalTodo> todosFor(String ws) =>
      List.unmodifiable(_todos[ws] ?? const []);
  List<MozeFollowUpCase> casesFor(String ws) =>
      List.unmodifiable(_cases[ws] ?? const []);
  List<MozeWatchRule> rulesFor(String ws) =>
      List.unmodifiable(_rules[ws] ?? const []);
  List<MozeDelegationPlan> plansFor(String ws) =>
      List.unmodifiable(_plans[ws] ?? const []);
  List<MozePreference> prefsFor(String ws) =>
      List.unmodifiable(_prefs[ws] ?? const []);
  List<Map<String, Object?>> alertsFor(String ws) => List.unmodifiable(
        [
          for (final alert in _alerts[ws] ?? const <Map<String, Object?>>[])
            Map<String, Object?>.unmodifiable(alert),
        ],
      );
  List<MozeScheduleEvent> deviceEventsFor(String ws) =>
      List.unmodifiable(_deviceEvents[ws] ?? const []);
  Map<String, Object?> assistantSettingsFor(String ws) => {
        'morning': true,
        'departure': true,
        'change': true,
        'evening': true,
        'quietStartHour': -1,
        'quietEndHour': -1,
        'hideNotificationContent': true,
        'calendarReadOnly': false,
        ...(_assistantSettings[ws] ?? const <String, Object?>{}),
      };
  int get revisionOverall => _revisions.values.fold<int>(0, (a, b) => a + b);
  int revisionFor(String workspace) => _revisions[workspace] ?? 0;
  String loadStateOf(String ws) => _loadState[ws] ?? 'idle';
  bool isLoaded(String ws) => _loadState[ws] == 'ready';
  String? loadErrorOf(String ws) => _loadError[ws];
  String? saveErrorOf(String ws) => _saveError[ws];
  bool canUndoReschedule(String ws) => (_undoStack[ws] ?? const []).isNotEmpty;

  MozeScheduleEvent? eventById(String ws, String id) {
    for (final e in _events[ws] ?? const <MozeScheduleEvent>[]) {
      if (e.id == id) return e;
    }
    return null;
  }

  MozeActionDraft? draftById(String ws, String id) {
    for (final d in _drafts[ws] ?? const <MozeActionDraft>[]) {
      if (d.id == id) return d;
    }
    return null;
  }

  // ------------------------------------------------------------- persistence
  Map<String, Object?> _stateFor(String ws) => {
        'schemaVersion': schemaVersion,
        'workspace': ws,
        'drafts': [
          for (final d in _drafts[ws] ?? const <MozeActionDraft>[]) d.toJson()
        ],
        'events': [
          for (final e in _events[ws] ?? const <MozeScheduleEvent>[]) e.toJson()
        ],
        'todos': [
          for (final t in _todos[ws] ?? const <MozeLocalTodo>[]) t.toJson()
        ],
        'cases': [
          for (final c in _cases[ws] ?? const <MozeFollowUpCase>[]) c.toJson()
        ],
        'rules': [
          for (final r in _rules[ws] ?? const <MozeWatchRule>[]) r.toJson()
        ],
        'plans': [
          for (final p in _plans[ws] ?? const <MozeDelegationPlan>[]) p.toJson()
        ],
        'prefs': [
          for (final p in _prefs[ws] ?? const <MozePreference>[]) p.toJson()
        ],
        'alerts': [
          for (final alert in _alerts[ws] ?? const <Map<String, Object?>>[])
            Map<String, Object?>.from(alert),
        ],
        'assistant': assistantSettingsFor(ws),
        'mutedToday': {
          for (final e
              in (_mutedDayKeys[ws] ?? const <String, String>{}).entries)
            e.key: {
              'dayKey': e.value,
              'tzOffsetMinutes':
                  (_mutedTz[ws] ?? const <String, int>{})[e.key] ?? 0
            },
        },
        'briefing': {
          'initialized': _briefingInitialized.contains(ws),
          'items': [
            for (final i in _lastBriefing[ws] ?? const <MozeTodayItem>[])
              i.toJson(),
          ],
        },
      };

  /// Returns true only after a successful load (or an empty verified read).
  /// Concurrent callers share the same in-flight future. Mutations always
  /// await this future before applying, so a late load can never overwrite an
  /// edit and an early edit can never overwrite unread stored state.
  Future<bool> ensureLoaded(String workspace, {bool force = false}) {
    final state = _loadState[workspace] ?? 'idle';
    if (!force && state == 'ready') return Future.value(true);
    final running = _loadTasks[workspace];
    if (running != null && !force) return running;
    final task = _load(workspace, force: force);
    _loadTasks[workspace] = task;
    return task.whenComplete(() {
      if (identical(_loadTasks[workspace], task)) _loadTasks.remove(workspace);
    });
  }

  Future<bool> _load(String workspace, {required bool force}) async {
    _loadState[workspace] = 'loading';
    _loadError[workspace] = null;
    // Loading is often kicked off from initState while the widget tree is
    // building. Defer the loading notification so a listener never calls
    // setState synchronously during that build.
    scheduleMicrotask(() {
      if (_loadState[workspace] == 'loading') notifyListeners();
    });
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': storageKey(workspace)},
      ).timeout(const Duration(seconds: 5));
      if (raw == null || raw.isEmpty) {
        // No prior record for this workspace is a valid empty state.
        _loadState[workspace] = 'ready';
        notifyListeners();
        return true;
      }
      if (raw['schemaVersion'] != schemaVersion) {
        throw const FormatException('unsupported_schema');
      }
      if (raw['workspace'] != workspace) {
        throw const FormatException('workspace_mismatch');
      }
      List<Map<String, Object?>> rows(Object? value, String key) {
        if (value == null) return const [];
        if (value is! List) throw FormatException('bad_$key');
        return [
          for (final r in value)
            if (r is Map)
              Map<String, Object?>.from(r)
            else
              throw FormatException('bad_$key')
        ];
      }

      final drafts = <MozeActionDraft>[];
      for (final r in rows(raw['drafts'], 'drafts')) {
        final v = MozeActionDraft.fromJson(r);
        if (v != null) drafts.add(v);
      }
      final events = <MozeScheduleEvent>[];
      for (final r in rows(raw['events'], 'events')) {
        final v = MozeScheduleEvent.fromJson(r);
        if (v != null) events.add(v);
      }
      final todos = <MozeLocalTodo>[];
      if (raw['todos'] != null) {
        for (final r in rows(raw['todos'], 'todos')) {
          final v = MozeLocalTodo.fromJson(r);
          if (v != null && v.workspace == workspace) todos.add(v);
        }
      }
      final cases = <MozeFollowUpCase>[];
      for (final r in rows(raw['cases'], 'cases')) {
        final v = MozeFollowUpCase.fromJson(r);
        if (v != null) cases.add(v);
      }
      final rules = <MozeWatchRule>[];
      for (final r in rows(raw['rules'], 'rules')) {
        final v = MozeWatchRule.fromJson(r);
        if (v != null) rules.add(v);
      }
      final plans = <MozeDelegationPlan>[];
      for (final r in rows(raw['plans'], 'plans')) {
        final v = MozeDelegationPlan.fromJson(r);
        if (v != null) plans.add(v);
      }
      final prefs = <MozePreference>[];
      for (final r in rows(raw['prefs'], 'prefs')) {
        final v = MozePreference.fromJson(r);
        if (v != null) prefs.add(v);
      }
      final alerts = <Map<String, Object?>>[];
      if (raw['alerts'] != null) {
        for (final r in rows(raw['alerts'], 'alerts')) {
          final reminderId = r['reminderId'];
          final due = r['dueAtMs'];
          if (reminderId is! String ||
              reminderId.isEmpty ||
              due is! num ||
              due <= 0) {
            continue;
          }
          if (r['workspace'] != null && r['workspace'] != workspace) {
            continue;
          }
          alerts.add({
            ...r,
            'workspace': workspace,
          });
        }
      }
      final assistant = <String, Object?>{};
      if (raw['assistant'] is Map) {
        for (final e in (raw['assistant'] as Map).entries) {
          assistant['${e.key}'] = e.value;
        }
      }
      final muted = <String, String>{};
      final mutedTz = <String, int>{};
      final rawMuted = raw['mutedToday'];
      if (rawMuted is Map) {
        for (final e in rawMuted.entries) {
          final v = e.value;
          if (v is Map && v['dayKey'] is String) {
            muted['${e.key}'] = v['dayKey'] as String;
            mutedTz['${e.key}'] = v['tzOffsetMinutes'] is num
                ? (v['tzOffsetMinutes'] as num).toInt()
                : 0;
          } else if (v is List) {
            // Legacy format from earlier dev builds: no day identity, discard safely.
            continue;
          }
        }
      } else if (rawMuted is List) {
        // Legacy list cannot be proven to belong to today; ignore rather than
        // wrongly muting an item on a later day.
      }
      final briefing = <MozeTodayItem>[];
      var briefingInitialized = false;
      final rawBriefing = raw['briefing'];
      if (rawBriefing is Map) {
        briefingInitialized = rawBriefing['initialized'] == true;
        if (rawBriefing['items'] is List) {
          for (final row in rawBriefing['items'] as List) {
            final item = MozeTodayItem.fromJson(row);
            if (item != null && item.workspace == workspace) briefing.add(item);
          }
        }
      }
      _drafts[workspace] = drafts;
      _events[workspace] = events;
      _todos[workspace] = todos;
      _cases[workspace] = cases;
      _rules[workspace] = rules;
      _plans[workspace] = plans;
      _prefs[workspace] = prefs;
      _alerts[workspace] = alerts;
      _assistantSettings[workspace] = assistant;
      _mutedDayKeys[workspace] = muted;
      _mutedTz[workspace] = mutedTz;
      _lastBriefing[workspace] = briefing;
      if (briefingInitialized) {
        _briefingInitialized.add(workspace);
      } else {
        _briefingInitialized.remove(workspace);
      }
      _loadState[workspace] = 'ready';
      _loadError[workspace] = null;
      notifyListeners();
      return true;
    } catch (error) {
      _loadState[workspace] = 'failed';
      _loadError[workspace] = error is FormatException
          ? '读取到的数据格式不受支持（${error.message}）'
          : '读取失败，未修改原有数据';
      // Keep whatever in-memory state exists; mutations stay blocked until retry.
      notifyListeners();
      return false;
    }
  }

  _WsSnapshot _snapshot(String ws) => _WsSnapshot(
        drafts: List<MozeActionDraft>.from(_drafts[ws] ?? const []),
        events: List<MozeScheduleEvent>.from(_events[ws] ?? const []),
        todos: List<MozeLocalTodo>.from(_todos[ws] ?? const []),
        cases: List<MozeFollowUpCase>.from(_cases[ws] ?? const []),
        rules: List<MozeWatchRule>.from(_rules[ws] ?? const []),
        plans: List<MozeDelegationPlan>.from(_plans[ws] ?? const []),
        prefs: List<MozePreference>.from(_prefs[ws] ?? const []),
        alerts: [
          for (final alert in _alerts[ws] ?? const <Map<String, Object?>>[])
            Map<String, Object?>.from(alert),
        ],
        mutedDayKeys: Map<String, String>.from(_mutedDayKeys[ws] ?? const {}),
        mutedTz: Map<String, int>.from(_mutedTz[ws] ?? const {}),
        lastBriefing: List<MozeTodayItem>.from(_lastBriefing[ws] ?? const []),
        briefingInitialized: _briefingInitialized.contains(ws),
        undoStack: [
          for (final snapshot
              in _undoStack[ws] ?? const <List<MozeScheduleEvent>>[])
            List<MozeScheduleEvent>.from(snapshot),
        ],
        assistantSettings:
            Map<String, Object?>.from(_assistantSettings[ws] ?? const {}),
      );

  void _restore(String ws, _WsSnapshot s) {
    _drafts[ws] = List<MozeActionDraft>.from(s.drafts);
    _events[ws] = List<MozeScheduleEvent>.from(s.events);
    _todos[ws] = List<MozeLocalTodo>.from(s.todos);
    _cases[ws] = List<MozeFollowUpCase>.from(s.cases);
    _rules[ws] = List<MozeWatchRule>.from(s.rules);
    _plans[ws] = List<MozeDelegationPlan>.from(s.plans);
    _prefs[ws] = List<MozePreference>.from(s.prefs);
    _alerts[ws] = [
      for (final alert in s.alerts) Map<String, Object?>.from(alert),
    ];
    _mutedDayKeys[ws] = Map<String, String>.from(s.mutedDayKeys);
    _mutedTz[ws] = Map<String, int>.from(s.mutedTz);
    _lastBriefing[ws] = List<MozeTodayItem>.from(s.lastBriefing);
    if (s.briefingInitialized) {
      _briefingInitialized.add(ws);
    } else {
      _briefingInitialized.remove(ws);
    }
    _undoStack[ws] = [
      for (final snapshot in s.undoStack)
        List<MozeScheduleEvent>.from(snapshot),
    ];
    _assistantSettings[ws] = Map<String, Object?>.from(s.assistantSettings);
  }

  int _persistGeneration = 0;

  Future<bool> _persist(String ws) {
    _dirty[ws] = true;
    final running = _persistTasks[ws];
    if (running != null) return running;
    final task = _drainPersist(ws, _persistGeneration);
    _persistTasks[ws] = task;
    return task;
  }

  Future<bool> _drainPersist(String ws, int generation) async {
    var ok = true;
    try {
      while (_dirty[ws] == true && generation == _persistGeneration) {
        _dirty[ws] = false;
        try {
          await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
            'key': storageKey(ws),
            'state': _stateFor(ws),
          }).timeout(const Duration(seconds: 5));
          _saveError[ws] = null;
        } catch (_) {
          ok = false;
          _saveError[ws] = '保存失败，改动未写入本机存储；请重试';
          _dirty[ws] =
              true; // keep pending so a later retry writes the latest snapshot
          break;
        }
      }
    } finally {
      if (ok && generation == _persistGeneration) _dirty[ws] = false;
      if (generation == _persistGeneration) _persistTasks.remove(ws);
    }
    if (!ok) notifyListeners();
    return ok;
  }

  /// Retries pending writes and reports whether the latest snapshot is saved.
  Future<bool> flush(String ws) async {
    if (_persistTasks[ws] == null && _dirty[ws] != true) {
      // Nothing pending: still verify persistence can be written now.
      _dirty[ws] = true;
    }
    final ok = await _persist(ws);
    if (ok) notifyListeners();
    return ok;
  }

  Future<bool> retryLoad(String ws) => ensureLoaded(ws, force: true);

  Future<T> _serialize<T>(String ws, Future<T> Function() action) {
    final previous = _opChains[ws] ?? Future<void>.value();
    final completer = Completer<T>();
    _opChains[ws] = previous.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  /// Runs a mutation transaction: waits for load, snapshots, applies, persists;
  /// any failure or unconfirmed save restores the previous state and throws.
  Future<T> _mutate<T>(String ws, T Function() apply,
      {bool requireLoad = true}) {
    return _serialize<T>(ws, () async {
      if (requireLoad) {
        final loaded = await ensureLoaded(ws);
        if (!loaded) {
          throw MozeStoreFailure(loadErrorOf(ws) ?? '数据尚未加载完成，未执行修改',
              code: 'load_failed');
        }
      }
      final snapshot = _snapshot(ws);
      T result;
      try {
        result = apply();
      } catch (error) {
        _restore(ws, snapshot);
        rethrow;
      }
      _revisions[ws] = (_revisions[ws] ?? 0) + 1;
      notifyListeners();
      final saved = await _persist(ws);
      if (!saved) {
        _restore(ws, snapshot);
        notifyListeners();
        throw MozeStoreFailure(saveErrorOf(ws) ?? '保存失败，改动已撤销',
            code: 'save_failed');
      }
      return result;
    });
  }

  // ------------------------------------------------------------ drafts/actions
  /// Adds a draft returned by another intake path (voice / PDF / OCR) without
  /// re-parsing away structured fields; still deduplicated by identity.
  Future<MozeActionDraft> addDraft(String workspace, MozeActionDraft draft) {
    return _mutate(workspace, () {
      final list = List<MozeActionDraft>.from(_drafts[workspace] ?? const []);
      final i = list.indexWhere((d) => d.id == draft.id);
      if (i >= 0) {
        list[i] = draft;
      } else {
        list.insert(0, draft);
      }
      _drafts[workspace] = list;
      return draft;
    });
  }

  int get sessionBootMs => _sessionBootMs;
  final int _sessionBootMs = DateTime.now().millisecondsSinceEpoch;

  Set<String> _activeIgnoreOnceIds(String ws) {
    final s = _assistantSettings[ws];
    if (s == null) return const {};
    if ((s['ignorePreferenceOnceSessionMs'] as num?)?.toInt() != _sessionBootMs) {
      return const {};
    }
    return {for (final e in (s['ignorePreferenceOnceIds'] as List? ?? const [])) '$e'};
  }

  MozePrefResolution _resolvePrefs({
    required String workspace,
    required MozePrefKind kind,
    required int nowMs,
    String? projectId,
    String? eventId,
    bool ignoreMemory = false,
  }) =>
      mozeResolvePreference(
        prefs: _prefs[workspace] ?? const [],
        kind: kind,
        workspace: workspace,
        nowMs: nowMs,
        projectId: projectId,
        eventId: eventId,
        ignoreMemory: ignoreMemory,
        ignoreIds: _activeIgnoreOnceIds(workspace),
      );

  ({
    int early,
    int prep,
    String earlyLabel,
    String prepLabel,
    String? earlyPrefId,
    String? prepPrefId,
    bool ignoreMemory,
  }) _resolveDraftPrefs({
    required String workspace,
    required MozeActionDraft draft,
    required int nowMs,
    String? projectId,
    bool ignoreMemory = false,
  }) {
    MozePrefResolution resolveWithEventAliases(MozePrefKind kind) {
      final aliases = <String>{draft.id};
      if (draft.id.startsWith('ev_')) {
        aliases.add(draft.id.substring(3));
      } else {
        aliases.add('ev_${draft.id}');
      }
      MozePrefResolution? first;
      for (final eventId in aliases) {
        final resolution = _resolvePrefs(
          workspace: workspace,
          kind: kind,
          nowMs: nowMs,
          projectId: projectId,
          eventId: eventId,
          ignoreMemory: ignoreMemory,
        );
        first ??= resolution;
        if (resolution.scope == MozePrefScope.oneOff) return resolution;
      }
      return first!;
    }

    final earlyRes = resolveWithEventAliases(MozePrefKind.earlyArrival);
    final prepRes = resolveWithEventAliases(MozePrefKind.prepTime);
    int? asInt(Object? v) => v is num ? v.toInt() : int.tryParse('$v');
    final earlyPref = asInt(earlyRes.value);
    final prepPref = asInt(prepRes.value);
    // A one-off exception for this exact event overrides everything; otherwise
    // explicit text in this draft wins over remembered defaults.
    final early = (earlyRes.scope == MozePrefScope.oneOff && earlyPref != null)
        ? earlyPref
        : (draft.earlyArrivalMinutes ?? earlyPref ?? 0);
    final prep = (prepRes.scope == MozePrefScope.oneOff && prepPref != null)
        ? prepPref
        : (draft.prepMinutes ?? prepPref ?? 0);
    final earlyLabel = draft.earlyArrivalMinutes != null &&
            !(earlyRes.scope == MozePrefScope.oneOff && earlyPref != null)
        ? '提前 $early 分钟，来自本条原句'
        : (earlyPref != null ? earlyRes.sourceLabel : '未设置提前到场');
    final prepLabel = draft.prepMinutes != null &&
            !(prepRes.scope == MozePrefScope.oneOff && prepPref != null)
        ? '准备 $prep 分钟，来自本条原句'
        : (prepPref != null ? prepRes.sourceLabel : '未设置准备时间');
    final earlyFromPref = earlyPref != null &&
        !(draft.earlyArrivalMinutes != null &&
            earlyRes.scope != MozePrefScope.oneOff);
    final prepFromPref = prepPref != null &&
        !(draft.prepMinutes != null && prepRes.scope != MozePrefScope.oneOff);
    return (
      early: early,
      prep: prep,
      earlyLabel: earlyLabel,
      prepLabel: prepLabel,
      earlyPrefId: ignoreMemory || !earlyFromPref ? null : earlyRes.prefId,
      prepPrefId: ignoreMemory || !prepFromPref ? null : prepRes.prefId,
      ignoreMemory: ignoreMemory,
    );
  }

  /// Shared preview computation used by the editor, conflict checker and
  /// final save. Nothing is written.
  MozeDraftSchedulePreview previewDraftSchedule(
    String workspace,
    MozeActionDraft draft, {
    MozeActionKind kind = MozeActionKind.schedule,
    int? nowMs,
    String? projectId,
    bool ignoreMemory = false,
    int? travelOverride,
  }) {
    final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final resolved = _resolveDraftPrefs(
      workspace: workspace,
      draft: draft,
      nowMs: at,
      projectId: projectId,
      ignoreMemory: ignoreMemory,
    );
    final effective = travelOverride == null
        ? draft
        : draft.copyWith(travelMinutes: travelOverride);
    final builtEvent = mozeBuildScheduleEventFromDraft(
      draft: effective,
      kind: kind,
      nowMs: at,
      earlyArrivalMinutes: resolved.early,
      prepMinutes: resolved.prep,
      projectId: projectId ?? effective.projectId,
    );
    final event = builtEvent.copyWith(
      earlyPrefId: resolved.earlyPrefId,
      prepPrefId: resolved.prepPrefId,
      earlySourceLabel: resolved.earlyLabel,
      prepSourceLabel: resolved.prepLabel,
      clearPreferenceLinks: true,
    );
    final others = [
      ...(_events[workspace] ?? const <MozeScheduleEvent>[]),
      ...(_deviceEvents[workspace] ?? const <MozeScheduleEvent>[])
    ]
        .where((e) => e.id != event.id && e.id != 'ev_${draft.id}')
        .toList(growable: false);
    final conflicts =
        (kind == MozeActionKind.schedule || draft.startAtMs != null)
            ? mozeDetectScheduleConflicts(event, others)
            : const <MozeScheduleConflict>[];
    return MozeDraftSchedulePreview(
      event: event,
      earlyArrivalMinutes: resolved.early,
      prepMinutes: resolved.prep,
      earlySourceLabel: resolved.earlyLabel,
      prepSourceLabel: resolved.prepLabel,
      conflicts: conflicts,
      travelMissing: draft.travelMinutes == null &&
          draft.location != null &&
          draft.location!.trim().isNotEmpty,
    );
  }

  /// Confirms a draft into a todo/schedule/follow-up. Idempotent: repeating a
  /// confirmation for the same draft identity returns the existing record.
  Future<MozeConfirmResult> confirmDraft(
    String workspace,
    MozeActionDraft draft, {
    required MozeActionKind kind,
    int? nowMs,
    String? projectId,
    bool ignoreMemory = false,
    bool travelConfirmed = false,
    String? bindingAccountId,
    String? bindingThreadId,
    String? counterpartAddress,
    String? bindingDeviceId,
    String? sourceBotId,
    String? sourceMessageId,
    String? sourceThreadId,
    String? deliverableName,
    String? deliverableDigest,
    bool manualEvidence = false,
    int? snoozedUntilMs,
  }) {
    return _serialize(workspace, () async {
      final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      if (!await ensureLoaded(workspace)) {
        return MozeConfirmResult(
            ok: false, message: loadErrorOf(workspace) ?? '数据尚未加载完成');
      }
      // Always use the latest saved draft for this id, never a stale caller copy.
      final latest = draftById(workspace, draft.id) ?? draft;
      final effectiveProjectId = projectId ?? latest.projectId;
      // Idempotent duplicate confirmation across every possible destination.
      // One draft can only become one local object, even if the person taps
      // another action after a network retry or a slow save.
      final existingEvent = eventById(workspace, 'ev_${latest.id}');
      if (existingEvent != null) {
        return MozeConfirmResult(
            ok: true,
            alreadyConfirmed: true,
            event: existingEvent,
            message: '这条草案已经确认过，未重复创建');
      }
      for (final t in _todos[workspace] ?? const <MozeLocalTodo>[]) {
        if (t.id == 'todo_${latest.id}') {
          return MozeConfirmResult(
              ok: true,
              alreadyConfirmed: true,
              todo: t,
              message: '这条草案已经确认过，未重复创建');
        }
      }
      for (final c in _cases[workspace] ?? const <MozeFollowUpCase>[]) {
        if (c.id == 'case_${latest.id}') {
          return MozeConfirmResult(
              ok: true,
              alreadyConfirmed: true,
              followUp: c,
              message: '这条跟进已经创建过，未重复创建');
        }
      }
      if (kind == MozeActionKind.todo) {
        final todo = MozeLocalTodo(
          id: 'todo_${latest.id}',
          workspace: workspace,
          title: latest.title.trim().isEmpty ? '待办' : latest.title.trim(),
          createdAtMs: at,
          notes: latest.rawText.trim(),
          dueAtMs: latest.deadlineAtMs ?? latest.startAtMs,
          sourceEventId: latest.sourceEventId,
          projectId: projectId,
        );
        return _commitOnExistingChain(workspace, () {
          _todos[workspace] = [todo, ...(_todos[workspace] ?? const [])];
          final updated = latest.copyWith(kind: kind, confirmed: true);
          final list =
              List<MozeActionDraft>.from(_drafts[workspace] ?? const []);
          final i = list.indexWhere((d) => d.id == latest.id);
          if (i >= 0) {
            list[i] = updated;
          } else {
            list.insert(0, updated);
          }
          _drafts[workspace] = list;
          return MozeConfirmResult(ok: true, todo: todo, message: '已存为本地待办');
        });
      }
      if (kind == MozeActionKind.followup) {
        final bound = bindingAccountId != null &&
            bindingThreadId != null &&
            counterpartAddress != null &&
            counterpartAddress.trim().isNotEmpty;
        final deviceBound = bindingDeviceId != null;
        if (!manualEvidence && !bound && !deviceBound) {
          return const MozeConfirmResult(
              ok: false, message: '请先绑定具体授权账号、联系人邮箱与邮件线程，或明确选择手动证据，再启用跟进');
        }
        final caseId = 'case_${latest.id}';
        MozeFollowUpCategory category;
        if (deviceBound) {
          category = MozeFollowUpCategory.waitingDeviceOrRun;
        } else if (latest.kind == MozeActionKind.todo &&
            latest.counterpart == null) {
          category = MozeFollowUpCategory.oweThem;
        } else {
          category = MozeFollowUpCategory.waitingThem;
        }
        final evidenceKind = manualEvidence
            ? 'manual'
            : deviceBound
                ? (deliverableDigest != null
                    ? 'file_received'
                    : 'device_receipt')
                : 'external_confirmation';
        final c = MozeFollowUpCase(
          id: caseId,
          workspace: workspace,
          category: category,
          title: latest.title,
          deliverable: latest.bringItems.isNotEmpty
              ? latest.bringItems.first
              : latest.title,
          deliverableName: deliverableName ??
              (latest.bringItems.isNotEmpty ? latest.bringItems.first : null),
          deliverableDigest: deliverableDigest,
          dueAtMs: snoozedUntilMs ??
              latest.followUpAtMs ??
              latest.deadlineAtMs ??
              latest.startAtMs ??
              (at + 3600000),
          createdAtMs: at,
          counterpartName: latest.counterpart,
          counterpartAddress: counterpartAddress,
          counterpartAccountId: bindingAccountId,
          counterpartThreadId: bindingThreadId,
          sourceBotId: sourceBotId,
          sourceThreadId: sourceThreadId ?? bindingThreadId,
          sourceMessageId: sourceMessageId ?? latest.sourceEventId,
          evidenceKind: evidenceKind,
          evidenceSourceId:
              bindingThreadId ?? bindingAccountId ?? bindingDeviceId,
          status: MozeFollowUpStatus.active,
          allowedAccounts:
              bindingAccountId == null ? const [] : [bindingAccountId],
          allowedThreadIds:
              bindingThreadId == null ? const [] : [bindingThreadId],
          allowedDeviceIds:
              bindingDeviceId == null ? const [] : [bindingDeviceId],
          projectId: projectId,
        );
        return _commitOnExistingChain(workspace, () {
          _cases[workspace] = [c, ...(_cases[workspace] ?? const [])];
          final updated = latest.copyWith(kind: kind, confirmed: true);
          final list =
              List<MozeActionDraft>.from(_drafts[workspace] ?? const []);
          final i = list.indexWhere((d) => d.id == latest.id);
          if (i >= 0) {
            list[i] = updated;
          } else {
            list.insert(0, updated);
          }
          _drafts[workspace] = list;
          return MozeConfirmResult(
              ok: true, followUp: c, message: '已建立跟进（尚未发送消息）');
        });
      }
      // Schedule / todo path.
      if (kind == MozeActionKind.schedule &&
          latest.travelMinutes == null &&
          latest.location != null &&
          latest.location!.trim().isNotEmpty &&
          !travelConfirmed) {
        return const MozeConfirmResult(
            ok: false,
            needsInput: true,
            message: '没有提供路程时间，也没有可用路线来源。请填写路程分钟，或选择“不计算路程”后再排入。');
      }
      // Keep preview, conflict detection and the final persisted values on one
      // calculation path. A caller cannot show one time and save another.
      final sharedPreview = previewDraftSchedule(
        workspace,
        latest,
        kind: kind,
        nowMs: at,
        projectId: effectiveProjectId,
        ignoreMemory: ignoreMemory,
        travelOverride:
            travelConfirmed && latest.travelMinutes == null ? 0 : null,
      );
      final previewEvent = sharedPreview.event;
      final conflicts = kind == MozeActionKind.schedule
          ? sharedPreview.conflicts
          : const <MozeScheduleConflict>[];
      if (conflicts.isNotEmpty) {
        return MozeConfirmResult(
            ok: false,
            event: previewEvent,
            conflicts: conflicts,
            message: '发现冲突，请先选择替代时段或修改安排');
      }
      return _commitOnExistingChain(workspace, () {
        final list =
            List<MozeScheduleEvent>.from(_events[workspace] ?? const []);
        final i = list.indexWhere((e) => e.id == previewEvent.id);
        if (i >= 0) {
          list[i] = previewEvent;
        } else {
          list.insert(0, previewEvent);
        }
        _events[workspace] = list;
        final updated = latest.copyWith(kind: kind, confirmed: true);
        final drafts =
            List<MozeActionDraft>.from(_drafts[workspace] ?? const []);
        final j = drafts.indexWhere((d) => d.id == latest.id);
        if (j >= 0) {
          drafts[j] = updated;
        } else {
          drafts.insert(0, updated);
        }
        _drafts[workspace] = drafts;
        return MozeConfirmResult(
            ok: true, event: previewEvent, message: '已排入本地日程');
      });
    });
  }

  /// Applies a mutation inside an already-running serialized section and
  /// persists with rollback, without waiting on itself through _mutate.
  Future<T> _commitOnExistingChain<T>(
      String workspace, T Function() apply) async {
    final snapshot = _snapshot(workspace);
    T result;
    try {
      result = apply();
    } catch (_) {
      _restore(workspace, snapshot);
      rethrow;
    }
    _revisions[workspace] = (_revisions[workspace] ?? 0) + 1;
    notifyListeners();
    final saved = await _persist(workspace);
    if (!saved) {
      _restore(workspace, snapshot);
      notifyListeners();
      throw MozeStoreFailure(saveErrorOf(workspace) ?? '保存失败，改动已撤销',
          code: 'save_failed');
    }
    return result;
  }

  // ------------------------------------------------------------ schedule ops
  Future<void> upsertTodo(String workspace, MozeLocalTodo todo) async {
    await _mutate(workspace, () {
      final list = List<MozeLocalTodo>.from(_todos[workspace] ?? const []);
      final i = list.indexWhere((t) => t.id == todo.id);
      if (i >= 0) {
        list[i] = todo;
      } else {
        list.insert(0, todo);
      }
      _todos[workspace] = list;
    });
  }

  Future<bool> completeTodo(String workspace, String todoId,
      {int? nowMs}) async {
    final list = _todos[workspace] ?? const <MozeLocalTodo>[];
    final found = list.where((t) => t.id == todoId).firstOrNull;
    if (found == null) return false;
    await upsertTodo(
      workspace,
      found.copyWith(
        status: 'done',
        completedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return true;
  }

  Future<bool> removeTodo(String workspace, String todoId) async {
    if (!(_todos[workspace] ?? const <MozeLocalTodo>[])
        .any((t) => t.id == todoId)) {
      return false;
    }
    await _mutate(workspace, () {
      _todos[workspace] = (_todos[workspace] ?? const <MozeLocalTodo>[])
          .where((t) => t.id != todoId)
          .toList(growable: false);
    });
    return true;
  }

  Future<void> addEvent(String workspace, MozeScheduleEvent e) async {
    await _mutate(workspace, () {
      _events[workspace] = [e, ...(_events[workspace] ?? const [])];
    });
  }

  Future<void> upsertEvent(String workspace, MozeScheduleEvent e) async {
    await _mutate(workspace, () {
      final list = List<MozeScheduleEvent>.from(_events[workspace] ?? const []);
      final i = list.indexWhere((x) => x.id == e.id);
      if (i >= 0) {
        list[i] = e;
      } else {
        list.insert(0, e);
      }
      _events[workspace] = list;
    });
  }

  ({bool ok, List<MozeScheduleConflict> conflicts}) previewConflicts(
      String ws, MozeScheduleEvent e) {
    final c = mozeDetectScheduleConflicts(
      e,
      (_events[ws] ?? const <MozeScheduleEvent>[]).where((x) => x.id != e.id),
    );
    return (ok: c.isEmpty, conflicts: c);
  }

  Future<MozeReschedulePlan?> rescheduleEvent(
    String ws,
    String eventId,
    int newStartAtMs, {
    bool allowConflicts = false,
  }) async {
    return _mutate(ws, () {
      final events = _events[ws] ?? const <MozeScheduleEvent>[];
      final i = events.indexWhere((e) => e.id == eventId);
      if (i < 0) throw const MozeStoreFailure('事件不存在', code: 'missing');
      final e = events[i];
      if (e.locked) throw const MozeStoreFailure('固定安排不可移动', code: 'locked');
      final plan = mozePlanReschedule(
          event: e, newStartAtMs: newStartAtMs, others: events);
      if (!allowConflicts && plan.remainingConflicts.isNotEmpty) {
        throw MozeStoreFailure('新时间仍与 ${plan.remainingConflicts.length} 项安排冲突',
            code: 'conflict');
      }
      final updated = plan.newEvent.copyWith(reminders: [
        ...plan.changedReminders,
        ...plan.unchangedReminders,
      ]);
      // Snapshot the whole event list so undo also restores every occurrence
      // exception shifted with a recurring master.
      _undoStack[ws] = [
        ...(_undoStack[ws] ?? const <List<MozeScheduleEvent>>[]),
        List<MozeScheduleEvent>.from(events),
      ];
      final list = List<MozeScheduleEvent>.from(events);
      list[i] = updated;
      final delta = newStartAtMs - e.startAtMs;
      if (e.isRecurring && e.recurrenceSourceId == null && delta != 0) {
        for (var j = 0; j < list.length; j++) {
          final item = list[j];
          if (item.recurrenceSourceId != e.id) continue;
          final original = item.originalOccurrenceStartMs;
          list[j] = item.copyWith(
            startAtMs: item.startAtMs + delta,
            endAtMs: item.endAtMs + delta,
            originalOccurrenceStartMs:
                original == null ? null : original + delta,
            reminders: [
              for (final r in item.reminders)
                r.fixedClock || r.kind == 'followup'
                    ? r
                    : MozeScheduleReminder(
                        id: r.id,
                        atMs: r.atMs + delta,
                        kind: r.kind,
                        label: r.label,
                        fixedClock: r.fixedClock,
                        active: r.active,
                      ),
            ],
          );
        }
        list[i] = updated.copyWith(excludedOccurrenceStarts: [
          ...updated.excludedOccurrenceStarts.map((start) => start + delta),
        ]);
      }
      final finalEvent = list[i];
      _events[ws] = list;
      return MozeReschedulePlan(
        eventId: eventId,
        oldEvent: e,
        newEvent: finalEvent,
        oldDepartMs: plan.oldDepartMs,
        newDepartMs: plan.newDepartMs,
        changedReminders: plan.changedReminders,
        unchangedReminders: plan.unchangedReminders,
        remainingConflicts: plan.remainingConflicts,
      );
    });
  }

  Future<bool> undoReschedule(String ws) async {
    if ((_undoStack[ws] ?? const []).isEmpty) return false;
    return _mutate(ws, () {
      final stack = _undoStack[ws]!;
      final previousEvents = stack.last;
      _undoStack[ws] = stack.sublist(0, stack.length - 1);
      _events[ws] = List<MozeScheduleEvent>.from(previousEvents);
      return true;
    });
  }

  Future<void> setEventStatus(String ws, String eventId, String status) async {
    await _mutate(ws, () {
      final list = List<MozeScheduleEvent>.from(_events[ws] ?? const []);
      final i = list.indexWhere((e) => e.id == eventId);
      if (i < 0) throw const MozeStoreFailure('事件不存在', code: 'missing');
      list[i] = list[i].copyWith(status: status);
      _events[ws] = list;
    });
  }

  /// Creates a single-occurrence exception for a recurring master event.
  Future<MozeScheduleEvent> createRecurrenceException(
    String ws,
    String masterId,
    int occurrenceStartMs, {
    int? newStartAtMs,
    String? title,
    String? location,
    String status = 'active',
  }) async {
    return _mutate(ws, () {
      final events = _events[ws] ?? const <MozeScheduleEvent>[];
      final resolvedMasterId = masterId.split('#occ#').first;
      final master = events.where((e) => e.id == resolvedMasterId).firstOrNull;
      if (master == null)
        throw const MozeStoreFailure('重复日程不存在', code: 'missing');
      final duration = master.endAtMs - master.startAtMs;
      final start = newStartAtMs ?? occurrenceStartMs;
      final delta = start - occurrenceStartMs;
      final shiftedReminders = [
        for (final r in master.reminders)
          r.fixedClock
              ? r
              : MozeScheduleReminder(
                  id: r.id,
                  atMs: r.atMs + delta,
                  kind: r.kind,
                  label: r.label,
                  fixedClock: false,
                  active: r.active,
                ),
      ];
      final exception = MozeScheduleEvent(
        id: '${master.id}#ex#$occurrenceStartMs',
        workspace: ws,
        title: title ?? master.title,
        startAtMs: start,
        endAtMs: start + duration,
        kind: master.kind,
        movable: master.movable,
        locked: master.locked,
        earlyArrivalMinutes: master.earlyArrivalMinutes,
        travelMinutes: master.travelMinutes,
        prepMinutes: master.prepMinutes,
        tzOffsetMinutes: master.tzOffsetMinutes,
        source: master.source,
        reminders: shiftedReminders,
        location: location ?? master.location,
        projectId: master.projectId,
        recurrenceSourceId: master.id,
        originalOccurrenceStartMs: occurrenceStartMs,
        status: status,
      );
      final updatedMaster = master.copyWith(excludedOccurrenceStarts: [
        ...{...master.excludedOccurrenceStarts, occurrenceStartMs},
      ]);
      final list = List<MozeScheduleEvent>.from(events);
      final mi = list.indexWhere((e) => e.id == master.id);
      if (mi >= 0) list[mi] = updatedMaster;
      final existing = list.indexWhere((e) => e.id == exception.id);
      if (existing >= 0) {
        list[existing] = exception;
      } else {
        list.insert(0, exception);
      }
      _events[ws] = list;
      return exception;
    });
  }

  Future<int> importIcs(String ws, String raw,
      {int tzOffsetMinutes = 540}) async {
    return _mutate(ws, () {
      final parsed =
          mozeParseIcs(raw, workspace: ws, tzOffsetMinutes: tzOffsetMinutes);
      final existing = _events[ws] ?? const <MozeScheduleEvent>[];
      final have = {for (final e in existing) e.id};
      final unique =
          parsed.where((e) => have.add(e.id)).toList(growable: false);
      if (unique.isNotEmpty) _events[ws] = [...unique, ...existing];
      return unique.length;
    });
  }

  // ------------------------------------------------------------ follow-ups
  Future<void> upsertCase(String ws, MozeFollowUpCase c) async {
    await _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((x) => x.id == c.id);
      if (i >= 0) {
        list[i] = c;
      } else {
        list.insert(0, c);
      }
      _cases[ws] = list;
    });
  }

  /// Explicit user action only: the person has checked the source themselves
  /// (or no external account is connected). This changes the evidence kind to
  /// manual first, so an external-confirmation case can never auto-complete
  /// from a chat or assistant message.
  Future<MozeFollowUpCase?> completeFollowUpManually(
    String ws,
    String caseId, {
    String reason = '用户手动核对并标记完成',
    int? nowMs,
  }) async {
    return _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((c) => c.id == caseId);
      if (i < 0) return null;
      final updated = list[i].copyWith(
        evidenceKind: 'manual',
        status: MozeFollowUpStatus.fulfilled,
        completionReason: reason,
        muted: false,
        clearSnooze: true,
      );
      list[i] = updated;
      _cases[ws] = list;
      return updated;
    });
  }

  Future<MozeFollowUpCase?> snoozeFollowUp(
    String ws,
    String caseId,
    int untilMs,
  ) async {
    return _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((c) => c.id == caseId);
      if (i < 0) return null;
      final updated = list[i].copyWith(
        status: MozeFollowUpStatus.snoozed,
        snoozeUntilMs: untilMs,
      );
      list[i] = updated;
      _cases[ws] = list;
      return updated;
    });
  }

  Future<MozeFollowUpCase?> rescheduleFollowUp(
    String ws,
    String caseId,
    int dueAtMs,
  ) async {
    return _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((c) => c.id == caseId);
      if (i < 0) return null;
      final current = list[i];
      final updated = current.copyWith(
        dueAtMs: dueAtMs,
        status: MozeFollowUpStatus.active,
        muted: false,
        clearSnooze: true,
        completionReason: '',
      );
      list[i] = updated;
      _cases[ws] = list;
      return updated;
    });
  }

  /// Converts expired temporary mutes back to normal follow-ups. If the
  /// original due time was already past, the snooze end becomes the next
  /// check time so the item remains visible instead of silently disappearing.
  Future<int> expireFollowUpSnoozes(String ws, {required int nowMs}) async {
    final current = _cases[ws] ?? const <MozeFollowUpCase>[];
    final expired = current
        .where((c) =>
            c.status == MozeFollowUpStatus.snoozed &&
            c.snoozeUntilMs != null &&
            c.snoozeUntilMs! <= nowMs)
        .toList(growable: false);
    if (expired.isEmpty) return 0;
    await _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      for (var i = 0; i < list.length; i++) {
        final c = list[i];
        if (c.status != MozeFollowUpStatus.snoozed ||
            c.snoozeUntilMs == null ||
            c.snoozeUntilMs! > nowMs) {
          continue;
        }
        final until = c.snoozeUntilMs!;
        list[i] = c.copyWith(
          status: MozeFollowUpStatus.active,
          dueAtMs: c.dueAtMs > until ? c.dueAtMs : until,
          clearSnooze: true,
          muted: false,
        );
      }
      _cases[ws] = list;
    });
    return expired.length;
  }

  Future<MozeFollowUpCase?> cancelFollowUp(String ws, String caseId) async {
    return _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((c) => c.id == caseId);
      if (i < 0) return null;
      final updated = list[i].copyWith(
        status: MozeFollowUpStatus.cancelled,
        completionReason: '用户取消跟进',
        muted: true,
        clearSnooze: true,
      );
      list[i] = updated;
      _cases[ws] = list;
      return updated;
    });
  }

  Future<MozeFollowUpCase?> reopenFollowUp(String ws, String caseId) async {
    return _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((c) => c.id == caseId);
      if (i < 0) return null;
      final updated = list[i].copyWith(
        status: MozeFollowUpStatus.active,
        completionReason: '',
        muted: false,
        clearSnooze: true,
      );
      list[i] = updated;
      _cases[ws] = list;
      return updated;
    });
  }

  /// Applies evaluated evidence to a case; preserves manual override when set.
  Future<MozeFollowUpCase?> applyFollowUpEvidence(
      String ws, String caseId, List<MozeEvidenceEvent> events) async {
    return _mutate(ws, () {
      final list = List<MozeFollowUpCase>.from(_cases[ws] ?? const []);
      final i = list.indexWhere((c) => c.id == caseId);
      if (i < 0) return null;
      final current = list[i];
      // Suggestions are inert until the person explicitly enables them.
      if (current.status == MozeFollowUpStatus.suggested) return current;
      final ev = mozeEvaluateFollowUpCase(current, events);
      final keepSnooze = current.status == MozeFollowUpStatus.snoozed &&
          ev.status != MozeFollowUpStatus.fulfilled;
      final updated = current.copyWith(
        status: keepSnooze ? MozeFollowUpStatus.snoozed : ev.status,
        completionReason: ev.status == MozeFollowUpStatus.fulfilled
            ? ev.reason
            : current.completionReason,
      );
      list[i] = updated;
      _cases[ws] = list;
      return updated;
    });
  }

  // --------------------------------------------------------- today/mute ops
  /// Mutes an item only for the current local day; persisted with the local
  /// date key so crossing midnight or changing timezone ends the mute.
  Future<void> muteToday(
    String ws,
    String itemId,
    bool muted, {
    required int nowMs,
    required int tzOffsetMinutes,
  }) async {
    await _mutate(ws, () {
      final day = mozeLocalDayKey(nowMs, tzOffsetMinutes);
      final keys = Map<String, String>.from(_mutedDayKeys[ws] ?? const {});
      final tzMap = Map<String, int>.from(_mutedTz[ws] ?? const {});
      if (muted) {
        keys[itemId] = day;
        tzMap[itemId] = tzOffsetMinutes;
      } else {
        keys.remove(itemId);
        tzMap.remove(itemId);
      }
      // Prune expired day keys so they cannot resurface if the clock moves back.
      final today = mozeLocalDayKey(nowMs, tzOffsetMinutes);
      keys.removeWhere((_, d) => d != today);
      _mutedDayKeys[ws] = keys;
      _mutedTz[ws] = {
        for (final k in keys.keys) k: tzMap[k] ?? tzOffsetMinutes
      };
    });
  }

  bool isMutedToday(String ws, String itemId,
      {required int nowMs, required int tzOffsetMinutes}) {
    final day = mozeLocalDayKey(nowMs, tzOffsetMinutes);
    return (_mutedDayKeys[ws] ?? const <String, String>{})[itemId] == day;
  }

  List<MozeTodayItem> todayItems(
    String ws, {
    required int nowMs,
    int tzOffsetMinutes = 540,
    List<MozeTodayItem> extras = const [],
    List<String> unavailableSources = const [],
    List<MozeScheduleEvent> externalEvents = const [],
    int quietStartHour = -1,
    int quietEndHour = -1,
  }) {
    final day = mozeLocalDayKey(nowMs, tzOffsetMinutes);
    final activeMutes = <String>{
      for (final e in (_mutedDayKeys[ws] ?? const <String, String>{}).entries)
        if (e.value == day) e.key,
    };
    final rawEvents = [...(_events[ws] ?? const <MozeScheduleEvent>[])];
    final seenIds = {for (final e in rawEvents) e.id};
    for (final e in externalEvents) {
      if (e.workspace == ws && seenIds.add(e.id)) rawEvents.add(e);
    }
    // Recurring masters are expanded across the briefing window; otherwise a
    // weekly/monthly event would disappear after its first start date.
    final mergedEvents = mozeEffectiveOccurrences(
      rawEvents,
      fromMs: nowMs - 48 * 3600000,
      toMs: nowMs + 72 * 3600000,
      max: 800,
    );
    final all = mozeBuildTodayBriefing(
      workspace: ws,
      nowMs: nowMs,
      events: mergedEvents,
      cases: _cases[ws] ?? const [],
      extras: extras,
      mutedIds: activeMutes,
      unavailableSources: unavailableSources,
      quietStartHour: quietStartHour,
      quietEndHour: quietEndHour,
      tzOffsetMinutes: tzOffsetMinutes,
      mutedDayKeys: _mutedDayKeys[ws] ?? const {},
    );
    for (final todo in _todos[ws] ?? const <MozeLocalTodo>[]) {
      if (!todo.active || todo.workspace != ws) continue;
      final due = todo.dueAtMs;
      if (due != null && due - nowMs > 36 * 3600000) continue;
      all.add(MozeTodayItem(
        id: 'todo:${todo.id}',
        workspace: ws,
        kind: 'todo',
        title: todo.title,
        detail: due == null
            ? '本地待办 · 无截止时间'
            : '待办 · 截止 ${mozeFormatLocalTime(due, tzOffsetMinutes, date: true)}',
        dueAtMs: due,
        sourceIds: [
          todo.id,
          if (todo.sourceEventId != null) todo.sourceEventId!
        ],
        actionRef: todo.id,
        actionKind: 'todo',
      ));
    }
    all.sort((a, b) {
      final sa = _todayUrgency(a, nowMs);
      final sb = _todayUrgency(b, nowMs);
      if (sa != sb) return sb.compareTo(sa);
      final da = a.dueAtMs ?? 8640000000000000;
      final db = b.dueAtMs ?? 8640000000000000;
      return da.compareTo(db);
    });
    // Drop expired source rows from previous briefings.
    return all
        .where((i) =>
            i.kind != 'source' ||
            unavailableSources.any((u) => i.id == 'source:$u'))
        .toList(growable: false);
  }

  MozeBriefingDiff refreshBriefing(
    String ws, {
    required int nowMs,
    int tzOffsetMinutes = 540,
    List<MozeTodayItem> extras = const [],
    List<String> unavailableSources = const [],
    List<MozeScheduleEvent> externalEvents = const [],
  }) {
    final next = todayItems(
      ws,
      nowMs: nowMs,
      tzOffsetMinutes: tzOffsetMinutes,
      extras: extras,
      unavailableSources: unavailableSources,
      externalEvents: externalEvents,
    );
    final hadBaseline = _briefingInitialized.contains(ws);
    final prev = _lastBriefing[ws] ?? const <MozeTodayItem>[];
    _lastBriefing[ws] = next;
    _briefingInitialized.add(ws);
    if (!hadBaseline || !_sameBriefing(prev, next)) {
      _revisions[ws] = (_revisions[ws] ?? 0) + 1;
      notifyListeners();
      unawaited(_persist(ws));
    }
    // The first projection establishes a persisted baseline. It must not
    // masquerade as "everything changed" on first launch or after restart.
    if (!hadBaseline) {
      return const MozeBriefingDiff(
        added: [],
        rescheduled: [],
        resolved: [],
        unchanged: [],
        waiting: [],
      );
    }
    return mozeDiffBriefings(prev, next);
  }

  /// Compares the current local projection with the last persisted briefing
  /// without writing anything. Used by the in-app “what changed?” view.
  MozeBriefingDiff briefingChangesSinceLast(
    String ws, {
    required int nowMs,
    int tzOffsetMinutes = 540,
    List<MozeTodayItem> extras = const [],
    List<String> unavailableSources = const [],
    List<MozeScheduleEvent> externalEvents = const [],
  }) {
    final next = todayItems(
      ws,
      nowMs: nowMs,
      tzOffsetMinutes: tzOffsetMinutes,
      extras: extras,
      unavailableSources: unavailableSources,
      externalEvents: externalEvents,
    );
    return mozeDiffBriefings(
        _lastBriefing[ws] ?? const <MozeTodayItem>[], next);
  }

  // ------------------------------------------------------------ watchers
  /// Adds a change-detection alert to the persisted workspace projection.
  /// This follows the same optimistic local update as briefing persistence;
  /// [_persist] records a visible save error if the host cannot write it.
  void queueAlert(String ws, Map<String, Object?> alert) {
    final reminderId = alert['reminderId'];
    if (reminderId is! String || reminderId.isEmpty) return;
    final normalized = <String, Object?>{
      ...alert,
      'workspace': ws,
    };
    final list = List<Map<String, Object?>>.from(
        _alerts[ws] ?? const <Map<String, Object?>>[]);
    final i = list.indexWhere((a) => a['reminderId'] == reminderId);
    if (i >= 0) {
      list[i] = normalized;
    } else {
      list.add(normalized);
    }
    _alerts[ws] = list;
    _revisions[ws] = (_revisions[ws] ?? 0) + 1;
    notifyListeners();
    unawaited(_persist(ws));
  }

  Future<void> addAlerts(String ws, List<Map<String, Object?>> alerts) async {
    final valid = [
      for (final alert in alerts)
        if (alert['reminderId'] is String &&
            (alert['reminderId'] as String).isNotEmpty &&
            alert['dueAtMs'] is num &&
            (alert['dueAtMs'] as num) > 0)
          <String, Object?>{
            ...alert,
            'workspace': ws,
          },
    ];
    if (valid.isEmpty) return;
    await _mutate(ws, () {
      final list = List<Map<String, Object?>>.from(
          _alerts[ws] ?? const <Map<String, Object?>>[]);
      for (final alert in valid) {
        final i =
            list.indexWhere((a) => a['reminderId'] == alert['reminderId']);
        if (i >= 0) {
          list[i] = alert;
        } else {
          list.add(alert);
        }
      }
      _alerts[ws] = list;
    });
  }

  Future<void> removeAlerts(
    String ws, {
    Set<String> reminderIds = const {},
    String? prefix,
  }) async {
    if (reminderIds.isEmpty && (prefix == null || prefix.isEmpty)) return;
    final existing = _alerts[ws] ?? const <Map<String, Object?>>[];
    final hasMatch = existing.any((alert) {
      final id = '${alert['reminderId'] ?? ''}';
      return reminderIds.contains(id) ||
          (prefix != null && prefix.isNotEmpty && id.startsWith(prefix));
    });
    if (!hasMatch) return;
    await _mutate(ws, () {
      _alerts[ws] = [
        for (final alert in _alerts[ws] ?? const <Map<String, Object?>>[])
          if (!reminderIds.contains('${alert['reminderId'] ?? ''}') &&
              !(prefix != null &&
                  prefix.isNotEmpty &&
                  '${alert['reminderId'] ?? ''}'.startsWith(prefix)))
            alert,
      ];
    });
  }

  Future<void> upsertRule(String ws, MozeWatchRule r) async {
    await _mutate(ws, () {
      final list = List<MozeWatchRule>.from(_rules[ws] ?? const []);
      final i = list.indexWhere((x) => x.id == r.id);
      if (i >= 0) {
        list[i] = r;
      } else {
        list.insert(0, r);
      }
      _rules[ws] = list;
    });
  }

  Future<void> removeRule(String ws, String id) async {
    await _mutate(ws, () {
      _rules[ws] = (_rules[ws] ?? const <MozeWatchRule>[])
          .where((r) => r.id != id)
          .toList(growable: false);
    });
  }

  /// Applies a check result produced from real platform snapshots; dry-run
  /// results never persist. Returns false when persistence failed.
  Future<MozeWatchCheckResult> applyWatchResult(
      String ws, MozeWatchCheckResult res,
      {required int nowMs,
      List<Map<String, Object?>> addAlerts = const [],
      String? removeAlertPrefix}) async {
    if (res.isDryRun) return res;
    await _mutate(ws, () {
      final list = List<MozeWatchRule>.from(_rules[ws] ?? const []);
      final i = list.indexWhere((r) => r.id == res.ruleId);
      if (i >= 0) list[i] = res.nextRule;
      _rules[ws] = list;
      final alerts = List<Map<String, Object?>>.from(
          _alerts[ws] ?? const <Map<String, Object?>>[]);
      if (removeAlertPrefix != null && removeAlertPrefix.isNotEmpty) {
        alerts.removeWhere((alert) =>
            '${alert['reminderId'] ?? ''}'.startsWith(removeAlertPrefix));
      }
      for (final raw in addAlerts) {
        final reminderId = raw['reminderId'];
        if (reminderId is! String || reminderId.isEmpty) continue;
        final alert = <String, Object?>{...raw, 'workspace': ws};
        final j = alerts.indexWhere((a) => a['reminderId'] == reminderId);
        if (j >= 0) {
          alerts[j] = alert;
        } else {
          alerts.add(alert);
        }
      }
      _alerts[ws] = alerts;
    });
    return res;
  }

  // ------------------------------------------------------------ plans
  Future<void> upsertPlan(String ws, MozeDelegationPlan p) async {
    await _mutate(ws, () {
      final list = List<MozeDelegationPlan>.from(_plans[ws] ?? const []);
      final i = list.indexWhere((x) => x.id == p.id);
      if (i >= 0) {
        list[i] = p;
      } else {
        list.insert(0, p);
      }
      _plans[ws] = list;
    });
  }

  Future<MozeDelegationApplyResult> applyPlanEvent(
      String ws, String planId, MozeDelegationEvent ev,
      {bool verifyFoundOutput = false, int? nowMs}) async {
    return _mutate(ws, () {
      final list = List<MozeDelegationPlan>.from(_plans[ws] ?? const []);
      final i = list.indexWhere((p) => p.id == planId);
      if (i < 0) {
        return MozeDelegationApplyResult(
            MozeDelegationPlan(
              id: planId,
              workspace: ws,
              title: '',
              initiatorDevice: 'phone',
              steps: const [],
              createdAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
            ),
            '计划不存在');
      }
      final res = mozeApplyDelegationEvent(list[i], ev,
          verifyFoundOutput: verifyFoundOutput);
      if (!res.duplicate) {
        list[i] = res.plan;
        _plans[ws] = list;
      }
      return res;
    });
  }

  // ------------------------------------------------------------ preferences
  Future<void> upsertPreference(String ws, MozePreference p) async {
    if (mozeIsSensitivePreferenceText('${p.label ?? ''} ${p.value}')) {
      throw const MozeStoreFailure('这类敏感信息不会保存为个人偏好', code: 'sensitive');
    }
    await _mutate(ws, () {
      final list = List<MozePreference>.from(_prefs[ws] ?? const []);
      final i = list.indexWhere((x) => x.id == p.id);
      if (i >= 0) {
        list[i] = p;
      } else {
        list.insert(0, p);
      }
      _prefs[ws] = list;
    });
  }

  Future<MozePreference?> setPreferenceStatus(
      String ws, String id, String status) async {
    return _mutate(ws, () {
      final list = List<MozePreference>.from(_prefs[ws] ?? const []);
      final i = list.indexWhere((p) => p.id == id);
      if (i < 0) return null;
      list[i] = list[i].copyWith(status: status);
      _prefs[ws] = list;
      return list[i];
    });
  }

  /// Forgets a preference: removes it from future resolution; existing
  /// confirmed events stay unchanged (UI offers proactive recompute).
  Future<bool> forgetPreference(String ws, String id) async {
    if (!(_prefs[ws] ?? const <MozePreference>[]).any((p) => p.id == id))
      return false;
    return _mutate(ws, () {
      _prefs[ws] = (_prefs[ws] ?? const <MozePreference>[])
          .where((p) => p.id != id)
          .toList(growable: false);
      return true;
    });
  }

  Future<void> saveSuggestedPreferences(
      String ws, List<MozePreference> suggestions) async {
    await _mutate(ws, () {
      final list = List<MozePreference>.from(_prefs[ws] ?? const []);
      for (final s in suggestions) {
        if (s.source != MozePrefSource.suggested) continue;
        if (MozePrivacyExclusions.shared.isPrivateSourceRef(s.sourceRef) ||
            MozePrivacyExclusions.shared.isPrivateSourceRef(s.id)) {
          continue;
        }
        if (!list.any((p) =>
            p.id == s.id ||
            (p.kind == s.kind &&
                p.value == s.value &&
                p.source == MozePrefSource.suggested))) {
          list.add(s);
        }
      }
      _prefs[ws] = list;
    });
  }

  /// Corrects an existing preference: disables the old row in the same atomic
  /// transaction and inserts a fresh explicit active entry with audit link.
  Future<MozePreference> correctPreference(
      String ws, String id, Object value, {String? note, int? nowMs}) async {
    final error = mozePreferenceValidationError(
        (prefsFor(ws).where((p) => p.id == id).firstOrNull?.kind) ??
            MozePrefKind.earlyArrival, value);
    if (error != null) throw MozeStoreFailure(error, code: 'invalid');
    if (mozeIsSensitivePreferenceText('$value ${note ?? ''}')) {
      throw const MozeStoreFailure('这类敏感信息不会保存为个人偏好', code: 'sensitive');
    }
    return _mutate(ws, () {
      final list = List<MozePreference>.from(_prefs[ws] ?? const []);
      final i = list.indexWhere((p) => p.id == id);
      if (i < 0) throw const MozeStoreFailure('未找到要更正的偏好', code: 'missing');
      final old = list[i];
      final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final next = MozePreference(
        id: '${old.id}_corr_$at',
        kind: old.kind,
        scope: old.scope,
        source: MozePrefSource.explicit,
        value: value,
        createdAtMs: at,
        workspace: old.workspace,
        projectId: old.projectId,
        eventId: old.eventId,
        status: 'active',
        label: old.label,
        expiresAtMs: old.expiresAtMs,
        sourceRef: '更正自 ${old.id}${note != null ? ' · $note' : ''}',
        locked: old.locked,
      );
      list[i] = old.copyWith(status: 'disabled');
      list.insert(0, next);
      _prefs[ws] = list;
      return next;
    });
  }

  /// Replaces the read-through device calendar mirror for conflict/today use.
  void setDeviceEvents(String ws, List<MozeScheduleEvent> events) {
    _deviceEvents[ws] = List<MozeScheduleEvent>.unmodifiable(events);
    notifyListeners();
  }

  Future<void> updateAssistantSettings(
      String ws, Map<String, Object?> settings) async {
    await _mutate(ws, () {
      final next = Map<String, Object?>.from(assistantSettingsFor(ws));
      for (final e in settings.entries) {
        next[e.key] = e.value;
      }
      _assistantSettings[ws] = next;
    });
  }

  void resetForTest() {
    _persistGeneration++;
    _dirty.clear();
    _persistTasks.clear();
    _drafts.clear();
    _events.clear();
    _todos.clear();
    _cases.clear();
    _rules.clear();
    _plans.clear();
    _prefs.clear();
    _alerts.clear();
    _mutedDayKeys.clear();
    _mutedTz.clear();
    _lastBriefing.clear();
    _briefingInitialized.clear();
    _undoStack.clear();
    _revisions.clear();
    _loadState.clear();
    _loadError.clear();
    _saveError.clear();
    _loadTasks.clear();
    _persistTasks.clear();
    _dirty.clear();
    _opChains.clear();
    _deviceEvents.clear();
    _assistantSettings.clear();
  }
}
