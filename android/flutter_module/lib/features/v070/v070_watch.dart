// Moze 0.7.0 F5 watcher controller: real folder snapshots via SAF/macOS and
// real task/plan events, deterministic diff via followup_watch_700.dart.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/moze_bridge.dart';
import '../v060/source_ref.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'followup_watch_700.dart';
import 'v070_intake.dart';
import 'v070_platform.dart';

class MozeV070WatchCheckRecord {
  const MozeV070WatchCheckRecord({
    required this.atMs,
    required this.dryRun,
    required this.checkedFiles,
    required this.notifications,
    required this.notes,
    required this.ruleId,
    this.error,
    this.changes = const [],
  });
  final int atMs;
  final bool dryRun;
  final int checkedFiles;
  final List<String> notifications;
  final List<String> notes;
  final String ruleId;
  final String? error;
  final List<MozeWatchFileChange> changes;
}

class MozeV070WatchController extends ChangeNotifier {
  MozeV070WatchController._();
  static final MozeV070WatchController shared = MozeV070WatchController._();

  final Map<String, MozeV070WatchCheckRecord> _lastChecks = {};
  final Map<String, String> _grantLabels = {};
  final Map<String, Set<String>> _grantWorkspaces = {};
  final Map<String, Timer> _eventDebounces = {};
  final Map<String, Timer> _pendingRechecks = {};
  final Map<String, Timer> _taskEventDebounces = {};
  final Map<String, int> _selfMutationRevision = {};
  StreamSubscription<Map<String, Object?>>? _nativeSubscription;
  Future<void> Function(String ws)? onRemindersChanged;
  int _alertSeq = 0;
  bool _checking = false;
  bool _initialized = false;

  bool get busy => _checking;
  MozeV070WatchCheckRecord? lastCheckFor(String ruleId) => _lastChecks[ruleId];
  String? grantLabel(String grantId) => _grantLabels[grantId];

  /// Native filesystem observers emit only a change notification. The rule
  /// engine still performs its own bounded snapshot and deterministic diff;
  /// missing an OS event is covered by the foreground tick, while a live
  /// event reacts without waiting for the next poll.
  void init() {
    if (_initialized) return;
    _initialized = true;
    MozeV070Native.init();
    _nativeSubscription = MozeV070Native.rawEvents.listen((event) {
      if (event['type'] != 'watch') return;
      final grantId = event['grantId'];
      if (grantId is! String || grantId.isEmpty) return;
      final workspaces = _grantWorkspaces[grantId];
      if (workspaces == null || workspaces.isEmpty) return;
      for (final ws in workspaces.toList(growable: false)) {
        final key = '$ws|$grantId';
        _eventDebounces.remove(key)?.cancel();
        _eventDebounces[key] = Timer(const Duration(milliseconds: 260), () {
          _eventDebounces.remove(key);
          unawaited(_checkGrantChange(ws, grantId));
        });
      }
    });
  }

  Future<void> _checkGrantChange(String ws, String grantId) async {
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded(ws);
    final rules = store
        .rulesFor(ws)
        .where((r) =>
            r.enabled &&
            !r.paused &&
            r.sourceKind == 'folder' &&
            r.scope == grantId)
        .toList(growable: false);
    for (final rule in rules) {
      if (!_checking) {
        await checkRule(ws, rule, dryRun: false);
      } else {
        // A coalesced event can arrive while the previous snapshot is still
        // running. Retry once shortly after instead of dropping the change.
        _scheduleRecheck(
            ws, rule.id, DateTime.now().millisecondsSinceEpoch + 420);
      }
    }
  }

  void _scheduleRecheck(String ws, String ruleId, int atMs) {
    final key = '$ws|$ruleId';
    _pendingRechecks.remove(key)?.cancel();
    final delay =
        (atMs - DateTime.now().millisecondsSinceEpoch + 80).clamp(80, 60000);
    _pendingRechecks[key] = Timer(Duration(milliseconds: delay), () {
      _pendingRechecks.remove(key);
      unawaited(() async {
        final store = MozeAssistant700Store.shared;
        await store.ensureLoaded(ws);
        final rule = store
            .rulesFor(ws)
            .where((r) =>
                r.id == ruleId &&
                r.enabled &&
                !r.paused &&
                (r.stopAtMs <= 0 ||
                    r.stopAtMs > DateTime.now().millisecondsSinceEpoch))
            .firstOrNull;
        if (rule != null) {
          await checkRule(ws, rule, dryRun: false);
        }
      }());
    });
  }

  /// Wakes task/approval/schedule/handoff watcher rules when the shared
  /// product store or live attention sources actually change. The watcher's
  /// own rule/todo bookkeeping is fenced by its post-write revision so a rule
  /// cannot satisfy itself.
  void notifyLocalEventsChanged(String ws) {
    final store = MozeAssistant700Store.shared;
    if (!store.isLoaded(ws)) return;
    if (_selfMutationRevision[ws] == store.revisionFor(ws)) return;
    _scheduleTaskEventCheck(ws);
  }

  /// Live task/approval sources may change without mutating the v070 store.
  void notifyTaskSourcesChanged(String ws) {
    _selfMutationRevision.remove(ws);
    _scheduleTaskEventCheck(ws);
  }

  void _scheduleTaskEventCheck(String ws) {
    _taskEventDebounces.remove(ws)?.cancel();
    _taskEventDebounces[ws] = Timer(const Duration(milliseconds: 320), () {
      _taskEventDebounces.remove(ws);
      unawaited(() async {
        final store = MozeAssistant700Store.shared;
        if (!store.isLoaded(ws)) return;
        if (_selfMutationRevision[ws] == store.revisionFor(ws) &&
            _selfMutationRevision.containsKey(ws)) {
          return;
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        final rules = store
            .rulesFor(ws)
            .where((r) =>
                r.enabled &&
                !r.paused &&
                r.sourceKind == 'task_event' &&
                (r.stopAtMs <= 0 || r.stopAtMs > now))
            .toList(growable: false);
        for (final rule in rules) {
          if (!_checking) {
            await checkRule(ws, rule, dryRun: false);
          } else {
            _scheduleRecheck(ws, rule.id, now + 420);
          }
        }
      }());
    });
  }

  Future<Map<String, Object?>> pickDirectory() async {
    final res = await MozeV070Native.instance.pickDirectory(purpose: 'watch');
    if (res['ok'] == true && res['grantId'] is String) {
      final grantId = res['grantId'] as String;
      _grantLabels[grantId] = (res['label'] as String?) ?? '已选目录';
      _grantWorkspaces.putIfAbsent(grantId, () => <String>{});
      notifyListeners();
    }
    return res;
  }

  /// Revokes a folder grant and immediately removes every derived snapshot,
  /// diff and pending alert for rules that depended on it. Confirmed historical
  /// records remain, while future checks cannot read the directory.
  Future<Map<String, Object?>> revokeDirectory(
    String ws,
    String grantId,
  ) async {
    // A folder grant can be referenced by rules in more than one workspace.
    // Capture every known consumer before clearing the in-memory grant map.
    final affectedWorkspaces = <String>{
      ws,
      ...?_grantWorkspaces[grantId],
    };
    final res =
        await MozeV070Native.instance.releaseWatchDirectory(grantId: grantId);
    if (res['ok'] != true) return res;
    _grantLabels.remove(grantId);
    _grantWorkspaces.remove(grantId);
    final store = MozeAssistant700Store.shared;
    var affectedCount = 0;
    final failedWorkspaces = <String>[];
    for (final targetWs in affectedWorkspaces) {
      try {
        await store.ensureLoaded(targetWs);
        final affected = store
            .rulesFor(targetWs)
            .where((r) => r.sourceKind == 'folder' && r.scope == grantId)
            .toList(growable: false);
        for (final rule in affected) {
          _pendingRechecks.remove('$targetWs|${rule.id}')?.cancel();
          await cancelRuleAlerts(targetWs, rule.id);
          await store.upsertRule(
            targetWs,
            rule.copyWith(
              paused: true,
              enabled: false,
              lastReason: 'permission_revoked',
              clearSnapshot: true,
              clearLastChanges: true,
              clearLastNotifiedSignature: true,
            ),
          );
          affectedCount++;
        }
      } catch (_) {
        failedWorkspaces.add(targetWs);
      }
    }
    notifyListeners();
    return {
      ...res,
      'ok': true,
      'affectedRules': affectedCount,
      'grantId': grantId,
      if (failedWorkspaces.isNotEmpty) 'partial': true,
      if (failedWorkspaces.isNotEmpty)
        'error': '目录权限已释放，但部分工作区的暂停状态未能保存；重新打开后会再次停止读取',
    };
  }

  /// Opens a file only through the previously granted watch-tree identity and
  /// a relative path. The host never receives an arbitrary absolute path.
  Future<Map<String, Object?>> openOriginal(
    MozeWatchRule rule,
    MozeWatchFileChange change,
  ) {
    if (rule.sourceKind != 'folder') {
      return Future.value(const {
        'ok': false,
        'code': 'virtual_source',
        'error': '任务事件来源是本地结构化记录，没有独立原件文件',
      });
    }
    return MozeV070Native.instance.watchOpen(
      grantId: rule.scope,
      relativePath: change.path,
    );
  }

  /// Builds virtual files from real task/run data plus delegation plan events,
  /// filtered to the rule's selected scope so an approvals rule never reacts to
  /// an unrelated schedule edit (and vice versa).
  Future<({List<MozeWatchedFile> files, String? error})> _taskEventFiles(
    String ws, {
    required String scope,
  }) async {
    final files = <MozeWatchedFile>[];
    final now = DateTime.now();
    final selectedScope = scope.trim().toLowerCase();
    bool includes(String category) =>
        selectedScope.isEmpty ||
        selectedScope == 'all' ||
        selectedScope == category;
    void addEvent(String category, String id, Map<String, Object?> payload) {
      final safe = id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
      final content = jsonEncode({
        'scope': category,
        'id': id,
        ...payload,
      });
      final name = '${category}_$safe.txt';
      files.add(MozeWatchedFile(
        path: 'task_event/$name',
        name: name,
        modifiedMs: now.millisecondsSinceEpoch,
        bytes: content.length,
        content: content,
        version: mozeSha256Hex(content).substring(0, 16),
      ));
    }

    String? sourceError;
    if (includes('routines')) {
      try {
        final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot',
          {'surface': 'routines'},
        ).timeout(const Duration(seconds: 8));
        if (res == null || res['error'] != null) {
          sourceError = res?['error']?.toString() ?? '任务与运行来源不可用';
        } else {
          final runs = res['runs'];
          if (runs is List) {
            for (final row in runs) {
              if (row is! Map) continue;
              final id = row['id'];
              if (id is! String || id.isEmpty) continue;
              addEvent('routines', id, {
                'kind': 'task_run',
                'status': '${row['status'] ?? ''}',
                'error': '${row['error'] ?? ''}',
                'output': '${row['output'] ?? ''}'.trim().length > 16000
                    ? '${row['output']}'.trim().substring(0, 16000)
                    : '${row['output'] ?? ''}'.trim(),
                'attention': '${row['attention'] ?? ''}'.trim(),
                'goalStatus': '${row['goalStatus'] ?? ''}'.trim(),
                'partial': row['partial'] == true,
                'finishedAt': row['finishedAt'] is num ? row['finishedAt'] : 0,
                'result': row['result'] != null ||
                        '${row['resultText'] ?? ''}'.trim().isNotEmpty ||
                        '${row['output'] ?? ''}'.trim().isNotEmpty
                    ? 'present'
                    : '',
                'resultText': '${row['resultText'] ?? ''}',
              });
            }
          }
          final routines = res['routines'];
          if (routines is List) {
            for (final row in routines) {
              if (row is! Map) continue;
              final id = row['id'];
              if (id is! String || id.isEmpty) continue;
              addEvent('routines', id, {
                'kind': 'routine',
                'enabled': row['enabled'] == true ? 'true' : 'false',
                'paused': row['enabled'] == true ? '' : 'paused',
                'lastStatus': '${row['lastStatus'] ?? ''}',
                'lastError': '${row['lastError'] ?? ''}',
                'lastAt': row['lastAt'] is num ? row['lastAt'] : 0,
                'nextRunAt': row['nextRunAt'] is num ? row['nextRunAt'] : 0,
              });
            }
          }
        }
      } catch (e) {
        sourceError = '任务与运行来源不可用：$e';
      }
    }
    if (includes('approvals')) {
      try {
        final inbox =
            await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot',
          {'surface': 'inbox'},
        ).timeout(const Duration(seconds: 8));
        if (inbox == null || inbox['error'] != null) {
          sourceError ??= inbox?['error']?.toString() ?? '审批与消息来源不可用';
        } else {
          final rows = inbox['needsYou'];
          if (rows is List) {
            for (final raw in rows) {
              if (raw is! Map) continue;
              final id =
                  '${raw['eventId'] ?? raw['id'] ?? raw['messageId'] ?? ''}';
              if (id.isEmpty) continue;
              addEvent('approvals', id, {
                'kind': '${raw['kind'] ?? ''}',
                'status':
                    '${raw['status'] ?? (raw['expired'] == true ? 'expired' : 'pending')}',
                'requestId': '${raw['requestId'] ?? ''}',
                'expired': raw['expired'] == true,
              });
            }
          }
        }
      } catch (e) {
        sourceError ??= '审批与消息来源不可用：$e';
      }
    }
    // Personal schedule, follow-up, todo and delegated plan events are local
    // first-class sources; changes here can satisfy F5 rules without a model.
    final store = MozeAssistant700Store.shared;
    if (includes('schedules')) {
      for (final e in store.eventsFor(ws)) {
        addEvent('schedules', e.id, {
          'kind': 'event',
          'title': e.title,
          'status': e.status,
          'startAtMs': e.startAtMs,
          'endAtMs': e.endAtMs,
          'source': e.source,
          'reminders': e.reminders.where((r) => r.active).length,
        });
      }
      for (final c in store.casesFor(ws)) {
        addEvent('schedules', c.id, {
          'kind': 'followup',
          'title': c.title,
          'status': c.status.name,
          'dueAtMs': c.dueAtMs,
          'evidenceKind': c.evidenceKind,
          'completionReason': c.completionReason ?? '',
        });
      }
      for (final t in store.todosFor(ws)) {
        // Watcher-created todos must never feed back into the same rule.
        if (t.id.startsWith('todo_watch_')) continue;
        addEvent('schedules', t.id, {
          'kind': 'todo',
          'title': t.title,
          'status': t.status,
          'dueAtMs': t.dueAtMs,
        });
      }
      for (final d in MozeV070CalendarService.shared.deviceEvents
          .where((e) => e.workspace == ws)) {
        addEvent('schedules', 'device_${d.id}', {
          'kind': 'device_event',
          'title': d.title,
          'status': d.status,
          'startAtMs': d.startAtMs,
          'endAtMs': d.endAtMs,
        });
      }
    }
    if (includes('delegations')) {
      for (final p in store.plansFor(ws)) {
        addEvent('delegations', p.id, {
          'kind': 'delegation',
          'status': p.status,
          'paused': p.paused ? 'paused' : 'active',
          'steps': p.steps.map((s) => '${s.id}:${s.status.name}').join(','),
          'receipts': (p.receipts.keys.toList()..sort()),
        });
      }
    }
    return (files: files, error: sourceError);
  }

  List<MozeWatchedFile> _filesFromSnapshot(Map<String, Object?> res) {
    final raw = res['files'];
    if (raw is! List) return const [];
    final out = <MozeWatchedFile>[];
    for (final row in raw) {
      if (row is! Map) continue;
      final m = Map<String, Object?>.from(row);
      final rel =
          (m['relativePath'] ?? m['path'] ?? m['name']) as String? ?? '';
      final name = m['name'] as String? ?? rel.split('/').last;
      final bytes = m['bytes'] is num ? (m['bytes'] as num).toInt() : 0;
      final version = m['version'] is String ? m['version'] as String : null;
      final content = m['content'] is String ? m['content'] as String : null;
      out.add(MozeWatchedFile(
        path: rel,
        name: name,
        modifiedMs:
            m['modifiedMs'] is num ? (m['modifiedMs'] as num).toInt() : 0,
        bytes: bytes,
        content: content,
        version: version,
      ));
    }
    // Real device calendar changes can also be watched as task/schedule events.
    return out;
  }

  Future<MozeWatchCheckResult?> checkRule(
    String ws,
    MozeWatchRule rule, {
    bool dryRun = false,
    int? nowMs,
    bool establishBaseline = false,
  }) async {
    if (_checking) {
      if (!dryRun) {
        _scheduleRecheck(
          ws,
          rule.id,
          (nowMs ?? DateTime.now().millisecondsSinceEpoch) + 420,
        );
      }
      return null;
    }
    _checking = true;
    notifyListeners();
    final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    try {
      final store = MozeAssistant700Store.shared;
      await store.ensureLoaded(ws);
      List<MozeWatchedFile> files = const [];
      var permissionGranted = true;
      var online = true;
      String? sourceError;
      if (rule.sourceKind == 'folder') {
        (_grantWorkspaces[rule.scope] ??= <String>{}).add(ws);
        final snapshot =
            await MozeV070Native.instance.watchSnapshot(grantId: rule.scope);
        if (snapshot['ok'] != true || snapshot['granted'] == false) {
          final code = snapshot['code'] as String? ?? 'unavailable';
          if (code == 'permission_revoked' || code == 'missing') {
            permissionGranted = false;
            sourceError = snapshot['error'] as String? ?? '目录权限已撤销或不可用';
          } else {
            online = false;
            sourceError = snapshot['error'] as String? ?? '目录暂时不可读';
          }
        } else {
          files = _filesFromSnapshot(snapshot);
        }
      } else if (rule.sourceKind == 'task_event') {
        final task = await _taskEventFiles(ws, scope: rule.scope);
        files = task.files;
        if (task.error != null) {
          online = false;
          sourceError = task.error;
        }
      } else {
        permissionGranted = false;
        sourceError = '不支持的监听来源';
      }
      final storedRule =
          store.rulesFor(ws).where((r) => r.id == rule.id).firstOrNull;
      final ruleStillCurrent =
          storedRule != null && _sameWatchConfig(storedRule, rule);
      // Always diff against the latest persisted snapshot, not whatever rule
      // copy the calling screen happened to hold before an in-flight check.
      final baseRule = ruleStillCurrent ? storedRule : rule;
      final baseline =
          !dryRun && (establishBaseline || baseRule.lastSnapshot == null);
      final pure = mozeCheckFolderWatch(
        rule: baseRule,
        files: files,
        nowMs: at,
        permissionGranted: permissionGranted,
        online: online,
        dryRun: dryRun,
        debounceMs: baseRule.debounceMs,
        establishBaseline: baseline,
        deferBurst: !dryRun && baseRule.debounceMs > 0,
      );
      final effectiveRule = ruleStillCurrent ? storedRule : rule;
      final action = effectiveRule.action.trim().isEmpty
          ? 'notify'
          : effectiveRule.action.trim();
      final suppressRuleAlerts = !permissionGranted ||
          !effectiveRule.enabled ||
          effectiveRule.paused ||
          (effectiveRule.stopAtMs > 0 && at > effectiveRule.stopAtMs);
      final alertPrefix = 'v070_watch_${rule.id}_';
      final newAlerts = <Map<String, Object?>>[];
      if (!dryRun &&
          ruleStillCurrent &&
          !suppressRuleAlerts &&
          action == 'notify' &&
          pure.notifications.isNotEmpty) {
        for (final message in pure.notifications) {
          _alertSeq++;
          newAlerts.add({
            'reminderId': 'v070_watch_${rule.id}_${at}_$_alertSeq',
            'dueAtMs': at + 1200,
            'title': effectiveRule.name,
            'body': message,
            'workspace': ws,
            'targetKind': 'watch',
            'targetRef': rule.id,
            'createdAtMs': at,
          });
        }
      }
      var shouldResyncReminders = false;
      if (!dryRun && ruleStillCurrent) {
        await store.applyWatchResult(
          ws,
          pure,
          nowMs: at,
          addAlerts: newAlerts,
          removeAlertPrefix: suppressRuleAlerts ? alertPrefix : null,
        );
        _selfMutationRevision[ws] = store.revisionFor(ws);
        shouldResyncReminders = newAlerts.isNotEmpty || suppressRuleAlerts;
      } else if (!dryRun &&
          storedRule != null &&
          !storedRule.paused &&
          storedRule.enabled &&
          (storedRule.stopAtMs <= 0 || storedRule.stopAtMs > at)) {
        // The person changed or replaced the rule while the snapshot was in
        // flight. Never overwrite that newer definition with older results.
        _scheduleRecheck(ws, rule.id, at + 420);
      }
      String? actionError;
      if (!dryRun &&
          ruleStillCurrent &&
          !suppressRuleAlerts &&
          pure.triggers.isNotEmpty &&
          action == 'create_todo') {
        try {
          for (final message in pure.triggers) {
            final id =
                'todo_watch_${rule.id}_${mozeSha256Hex(message).substring(0, 12)}';
            await store.upsertTodo(
              ws,
              MozeLocalTodo(
                id: id,
                workspace: ws,
                title: '检查变化：${effectiveRule.name}',
                notes: message,
                createdAtMs: at,
                dueAtMs: at + 24 * 3600 * 1000,
              ),
            );
          }
          _selfMutationRevision[ws] = store.revisionFor(ws);
        } catch (e) {
          actionError = '创建本地待办失败：$e';
        }
      }
      final rec = MozeV070WatchCheckRecord(
        atMs: at,
        dryRun: dryRun,
        checkedFiles: pure.checkedFiles,
        notifications: pure.notifications,
        notes: pure.notes,
        ruleId: rule.id,
        error: actionError ?? sourceError,
        changes: pure.changes,
      );
      _lastChecks[rule.id] = rec;
      if (!dryRun && suppressRuleAlerts) {
        _pendingRechecks.remove('$ws|${rule.id}')?.cancel();
      }
      if (!dryRun && shouldResyncReminders) {
        await onRemindersChanged?.call(ws);
      }
      if (!dryRun && pure.scheduledRecheckAtMs != null) {
        _scheduleRecheck(ws, rule.id, pure.scheduledRecheckAtMs!);
      } else {
        _pendingRechecks.remove('$ws|${rule.id}')?.cancel();
      }
      notifyListeners();
      return pure;
    } catch (e) {
      _lastChecks[rule.id] = MozeV070WatchCheckRecord(
        atMs: at,
        dryRun: dryRun,
        checkedFiles: 0,
        notifications: const [],
        notes: const [],
        ruleId: rule.id,
        error: '检查失败：$e',
      );
      notifyListeners();
      return null;
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  bool _sameWatchConfig(MozeWatchRule a, MozeWatchRule b) =>
      a.id == b.id &&
      a.workspace == b.workspace &&
      a.name == b.name &&
      a.sourceKind == b.sourceKind &&
      a.scope == b.scope &&
      a.condition == b.condition &&
      a.action == b.action &&
      a.stopAtMs == b.stopAtMs &&
      a.maxNotifications == b.maxNotifications &&
      a.enabled == b.enabled &&
      a.paused == b.paused &&
      a.debounceMs == b.debounceMs;

  List<Map<String, Object?>> pendingAlertsFor(String ws, {required int nowMs}) {
    return [
      for (final alert in MozeAssistant700Store.shared.alertsFor(ws))
        if (alert['targetKind'] == 'watch') alert,
    ];
  }

  /// Cancels scheduled watch notifications for one rule after pause, delete,
  /// expiry or permission revocation and asks the reminder layer to resync.
  Future<void> cancelRuleAlerts(String ws, String ruleId) async {
    _pendingRechecks.remove('$ws|$ruleId')?.cancel();
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded(ws);
    await store.removeAlerts(ws, prefix: 'v070_watch_${ruleId}_');
    notifyListeners();
    await onRemindersChanged?.call(ws);
  }

  /// Cancels debounced work that was scheduled by the current UI owner.
  /// The controller itself is shared, so this must not tear down native
  /// observers or confirmed check history; it only prevents timers from
  /// firing after the owner has gone away.
  void cancelPendingChecks() {
    for (final timer in _eventDebounces.values) {
      timer.cancel();
    }
    _eventDebounces.clear();
    for (final timer in _pendingRechecks.values) {
      timer.cancel();
    }
    _pendingRechecks.clear();
    for (final timer in _taskEventDebounces.values) {
      timer.cancel();
    }
    _taskEventDebounces.clear();
  }

  void resetForTest() {
    cancelPendingChecks();
    unawaited(_nativeSubscription?.cancel());
    _nativeSubscription = null;
    _initialized = false;
    _taskEventDebounces.clear();
    _selfMutationRevision.clear();
    _lastChecks.clear();
    _grantLabels.clear();
    _grantWorkspaces.clear();
    _checking = false;
  }
}
