import 'package:flutter/foundation.dart';
import '../../core/moze_bridge.dart';
import 'source_ref.dart';
import '../../core/moze_diagnostics_log.dart';

enum MozeReminderTargetKind { message, routineRun, docVersion }

enum MozeReminderStatus { pending, completed, cancelled }

enum MozeReminderBucket { overdue, today, upcoming, completed }

class MozeFollowUpReminder {
  const MozeFollowUpReminder({
    this.schemaVersion = 1,
    required this.reminderId,
    required this.workspace,
    required this.deviceId,
    required this.targetKind,
    required this.source,
    required this.title,
    required this.createdAtMs,
    required this.dueAtMs,
    this.cancelIfReplied = false,
    this.status = MozeReminderStatus.pending,
    this.completedAtMs,
    this.snoozeCount = 0,
    this.hideBodyInNotification = true,
  });

  final int schemaVersion;
  final String reminderId;
  final String workspace;
  final String deviceId;
  final MozeReminderTargetKind targetKind;
  final MozeSourceRef source;
  final String title;
  final int createdAtMs;
  final int dueAtMs;
  final bool cancelIfReplied;
  final MozeReminderStatus status;
  final int? completedAtMs;
  final int snoozeCount;
  final bool hideBodyInNotification;

  MozeReminderBucket bucketAt(DateTime now) {
    if (status != MozeReminderStatus.pending) return MozeReminderBucket.completed;
    final nowMs = now.millisecondsSinceEpoch;
    if (dueAtMs <= nowMs) return MozeReminderBucket.overdue;
    final endOfToday = DateTime(now.year, now.month, now.day, 23, 59, 59, 999)
        .millisecondsSinceEpoch;
    if (dueAtMs <= endOfToday) return MozeReminderBucket.today;
    return MozeReminderBucket.upcoming;
  }

  MozeFollowUpReminder copyWith({
    String? title,
    int? dueAtMs,
    bool? cancelIfReplied,
    MozeReminderStatus? status,
    int? completedAtMs,
    int? snoozeCount,
  }) =>
      MozeFollowUpReminder(
        schemaVersion: schemaVersion,
        reminderId: reminderId,
        workspace: workspace,
        deviceId: deviceId,
        targetKind: targetKind,
        source: source,
        title: title ?? this.title,
        createdAtMs: createdAtMs,
        dueAtMs: dueAtMs ?? this.dueAtMs,
        cancelIfReplied: cancelIfReplied ?? this.cancelIfReplied,
        status: status ?? this.status,
        completedAtMs: completedAtMs ?? this.completedAtMs,
        snoozeCount: snoozeCount ?? this.snoozeCount,
        hideBodyInNotification: hideBodyInNotification,
      );

  Map<String, Object?> toJson() => {
        'schemaVersion': schemaVersion,
        'reminderId': reminderId,
        'workspace': workspace,
        'deviceId': deviceId,
        'targetKind': targetKind.name,
        'source': source.toJson(),
        'title': title,
        'createdAtMs': createdAtMs,
        'dueAtMs': dueAtMs,
        'cancelIfReplied': cancelIfReplied,
        'status': status.name,
        if (completedAtMs != null) 'completedAtMs': completedAtMs,
        'snoozeCount': snoozeCount,
        'hideBody': hideBodyInNotification,
      };

  Map<String, Object?> toNativeScheduleArgs() => {
        'reminderId': reminderId,
        'dueAtMs': dueAtMs,
        'workspace': workspace,
        'deviceId': deviceId,
        'targetKind': targetKind.name,
        'title': title,
        'hideBody': hideBodyInNotification,
        'status': status.name,
        if (source.botId != null) 'botId': source.botId,
        if (source.groupId != null) 'groupId': source.groupId,
        if (source.threadId != null) 'threadId': source.threadId,
        if (source.messageId != null) 'messageId': source.messageId,
        if (source.runId != null) 'runId': source.runId,
        if (source.docId != null) 'docId': source.docId,
        if (source.docVersionId != null) 'docVersionId': source.docVersionId,
      };

  static MozeFollowUpReminder? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['reminderId'];
    final ws = raw['workspace'];
    final dev = raw['deviceId'];
    final title = raw['title'];
    final src = MozeSourceRef.fromJson(raw['source']);
    if (id is! String ||
        ws is! String ||
        dev is! String ||
        title is! String ||
        src == null) {
      return null;
    }
    final kind = MozeReminderTargetKind.values.firstWhere(
      (k) => k.name == raw['targetKind'],
      orElse: () => MozeReminderTargetKind.message,
    );
    final status = MozeReminderStatus.values.firstWhere(
      (s) => s.name == raw['status'],
      orElse: () => MozeReminderStatus.pending,
    );
    return MozeFollowUpReminder(
      schemaVersion: 1,
      reminderId: id,
      workspace: ws,
      deviceId: dev,
      targetKind: kind,
      source: src,
      title: title,
      createdAtMs:
          raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      dueAtMs: raw['dueAtMs'] is num ? (raw['dueAtMs'] as num).toInt() : 0,
      cancelIfReplied: raw['cancelIfReplied'] == true,
      status: status,
      completedAtMs: raw['completedAtMs'] is num
          ? (raw['completedAtMs'] as num).toInt()
          : null,
      snoozeCount:
          raw['snoozeCount'] is num ? (raw['snoozeCount'] as num).toInt() : 0,
      hideBodyInNotification: raw['hideBody'] != false,
    );
  }
}

/// Device-local follow-up reminder store (F6 + UI 10).
/// Never executes tasks, never sends chat messages, never consumes model quota,
/// and never replicates reminders across device handoffs.
class MozeFollowUpReminderStore extends ChangeNotifier {
  MozeFollowUpReminderStore._();
  static final MozeFollowUpReminderStore shared = MozeFollowUpReminderStore._();

  static const String storageKey = 'moze_followup_reminders_v1';
  final List<MozeFollowUpReminder> _items = <MozeFollowUpReminder>[];
  bool _loaded = false;
  bool _systemNotificationGranted = true;
  String? _permissionReason;
  String? _activeReturnReminderId;
  int _seq = 0;

  List<MozeFollowUpReminder> get all => List.unmodifiable(_items);
  bool get systemNotificationGranted => _systemNotificationGranted;
  String? get permissionReason => _permissionReason;
  String? get activeReturnReminderId => _activeReturnReminderId;

  List<MozeFollowUpReminder> pendingInBucket(
    MozeReminderBucket bucket, {
    DateTime? now,
  }) {
    final t = now ?? DateTime.now();
    return _items
        .where((r) =>
            r.status == MozeReminderStatus.pending && r.bucketAt(t) == bucket)
        .toList(growable: false)
      ..sort((a, b) => a.dueAtMs.compareTo(b.dueAtMs));
  }

  /// Due now or overdue (surface on "需要我处理" without future items crowding it).
  List<MozeFollowUpReminder> dueAttentionItems({DateTime? now}) =>
      pendingInBucket(MozeReminderBucket.overdue, now: now);

  MozeFollowUpReminder? byId(String reminderId) {
    for (final r in _items) {
      if (r.reminderId == reminderId) return r;
    }
    return null;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final perm = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getReminderNotificationPermission',
      );
      if (perm != null) {
        _systemNotificationGranted = perm['granted'] == true;
        _permissionReason = perm['reason'] as String?;
      }
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': storageKey},
      );
      final raw = res?['items'];
      if (raw is List) {
        _items.clear();
        for (final row in raw) {
          final parsed = MozeFollowUpReminder.fromJson(row);
          if (parsed != null) _items.add(parsed);
        }
        await _syncNative();
      }
      notifyListeners();
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.notifyListeners', e, st);
        }
  }

  Future<MozeFollowUpReminder> createReminder({
    required String workspace,
    required String deviceId,
    required MozeReminderTargetKind targetKind,
    required MozeSourceRef source,
    required String title,
    required int dueAtMs,
    bool cancelIfReplied = false,
    bool hideBodyInNotification = true,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cleanTitle =
        title.trim().isEmpty ? 'Follow-up reminder' : title.trim();
    final reminder = MozeFollowUpReminder(
      reminderId: 'rem_${now}_${++_seq}',
      workspace: workspace,
      deviceId: deviceId,
      targetKind: targetKind,
      source: source,
      title: cleanTitle,
      createdAtMs: now,
      dueAtMs: dueAtMs,
      cancelIfReplied: cancelIfReplied,
      hideBodyInNotification: hideBodyInNotification,
    );
    _items.insert(0, reminder);
    notifyListeners();
    await _persist();
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'scheduleFollowUpReminder',
        reminder.toNativeScheduleArgs(),
      );
      if (res != null) {
        _systemNotificationGranted = res['granted'] == true;
        _permissionReason = res['reason'] as String?;
      }
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.toNativeScheduleArgs', e, st);
        }
    notifyListeners();
    return reminder;
  }

  Future<void> reschedule(String reminderId, int nextDueAtMs) async {
    final idx = _items.indexWhere((r) => r.reminderId == reminderId);
    if (idx < 0) return;
    // Cancel old OS alarm/notification before scheduling the replacement time.
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'cancelFollowUpReminder',
        {'reminderId': reminderId},
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.indexWhere', e, st);
        }
    final updated = _items[idx].copyWith(
      dueAtMs: nextDueAtMs,
      status: MozeReminderStatus.pending,
    );
    _items[idx] = updated;
    if (_activeReturnReminderId == reminderId) _activeReturnReminderId = null;
    notifyListeners();
    await _persist();
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'scheduleFollowUpReminder',
        updated.toNativeScheduleArgs(),
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.toNativeScheduleArgs', e, st);
        }
  }

  Future<void> snooze(String reminderId, Duration by, {DateTime? now}) async {
    final idx = _items.indexWhere((r) => r.reminderId == reminderId);
    if (idx < 0) return;
    final base = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final updated = _items[idx].copyWith(
      dueAtMs: base + by.inMilliseconds,
      status: MozeReminderStatus.pending,
      snoozeCount: _items[idx].snoozeCount + 1,
    );
    _items[idx] = updated;
    if (_activeReturnReminderId == reminderId) _activeReturnReminderId = null;
    notifyListeners();
    await _persist();
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'scheduleFollowUpReminder',
        updated.toNativeScheduleArgs(),
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.toNativeScheduleArgs', e, st);
        }
  }

  Future<void> complete(String reminderId) async {
    final idx = _items.indexWhere((r) => r.reminderId == reminderId);
    if (idx < 0) return;
    _items[idx] = _items[idx].copyWith(
      status: MozeReminderStatus.completed,
      completedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (_activeReturnReminderId == reminderId) _activeReturnReminderId = null;
    notifyListeners();
    await _persist();
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'cancelFollowUpReminder',
        {'reminderId': reminderId},
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders._persist', e, st);
        }
  }

  Future<void> reopen(String reminderId) async {
    final idx = _items.indexWhere((r) => r.reminderId == reminderId);
    if (idx < 0) return;
    final updated = _items[idx].copyWith(status: MozeReminderStatus.pending);
    _items[idx] = updated;
    notifyListeners();
    await _persist();
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'scheduleFollowUpReminder',
        updated.toNativeScheduleArgs(),
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.toNativeScheduleArgs', e, st);
        }
  }

  Future<void> cancel(String reminderId) async {
    final idx = _items.indexWhere((r) => r.reminderId == reminderId);
    if (idx < 0) return;
    _items[idx] = _items[idx].copyWith(status: MozeReminderStatus.cancelled);
    if (_activeReturnReminderId == reminderId) _activeReturnReminderId = null;
    notifyListeners();
    await _persist();
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'cancelFollowUpReminder',
        {'reminderId': reminderId},
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders._persist', e, st);
        }
  }

  /// Strictly checks whether a bound `(workspace, threadId)` received a valid
  /// settled reply AFTER [reminder.createdAtMs].
  /// Never treats typing indicators, system notices, automated prompts, or
  /// other branches as a reply. Unknown state returns false (never auto-completes).
  bool hasVerifiedSubsequentReply({
    required MozeFollowUpReminder reminder,
    required String workspace,
    required String threadId,
    required List<Map<String, Object?>> settledThreadMessages,
  }) {
    if (!reminder.cancelIfReplied) return false;
    if (reminder.source.workspace != workspace ||
        reminder.source.threadId != threadId) {
      return false;
    }
    for (final msg in settledThreadMessages) {
      if (msg['kind'] != 'text') continue;
      final role = msg['role'];
      if (role != 'bot') continue;
      if (msg['requestPending'] == true) continue;
      if (role == 'bot' &&
          msg['turnId'] != null &&
          msg['turnTerminal'] == false) {
        continue;
      }
      if (msg['automated'] == true) continue;
      if (msg['id'] == reminder.source.messageId) continue;
      final at = msg['at'] is num ? (msg['at'] as num).toInt() : 0;
      if (at > reminder.createdAtMs) {
        return true;
      }
    }
    return false;
  }

  Future<void> reconcileReplies({
    required String workspace,
    required String threadId,
    required List<Map<String, Object?>> settledThreadMessages,
  }) async {
    final matching = _items
        .where((r) =>
            r.status == MozeReminderStatus.pending &&
            r.cancelIfReplied &&
            hasVerifiedSubsequentReply(
              reminder: r,
              workspace: workspace,
              threadId: threadId,
              settledThreadMessages: settledThreadMessages,
            ))
        .map((r) => r.reminderId)
        .toList(growable: false);
    for (final id in matching) {
      await cancel(id);
    }
  }

  void markArrived(String? reminderId) {
    _activeReturnReminderId = reminderId;
    notifyListeners();
  }

  void clearArrived() {
    if (_activeReturnReminderId == null) return;
    _activeReturnReminderId = null;
    notifyListeners();
  }

  static int presetDueMs(String preset, DateTime now) {
    return switch (preset) {
      '1h' => now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      'tomorrow9' => DateTime(now.year, now.month, now.day + 1, 9, 0)
          .millisecondsSinceEpoch,
      _ => now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
    };
  }

  Future<void> _persist() async {
    try {
      await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': storageKey,
        'state': {
          'schemaVersion': 1,
          'items': _items.map((r) => r.toJson()).toList(growable: false),
        },
      });
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.toList', e, st);
        }
  }

  Future<void> _syncNative() async {
    try {
      await mozeFrontendChannel.invokeMethod<Object?>(
        'syncFollowUpReminders',
        {
          'items': _items
              .where((r) => r.status == MozeReminderStatus.pending)
              .map((r) => r.toNativeScheduleArgs())
              .toList(growable: false),
        },
      );
    } catch (e, st) {
          mozeLog.warn('followup_reminders', 'caught exception in followup_reminders.toList', e, st);
        }
  }

  @visibleForTesting
  void resetForTest() {
    _items.clear();
    _loaded = false;
    _systemNotificationGranted = true;
    _permissionReason = null;
    _activeReturnReminderId = null;
  }
}
