import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/moze_bridge.dart';
import 'assistant_store_700.dart';
import 'unified_pending_080.dart';
import '../../core/moze_diagnostics_log.dart';

/// Shared durable snooze state for unified pending items. Also consulted by
/// native reminder sync so a snoozed case does not keep an active OS reminder.
class MozeUnifiedSnoozeStore extends ChangeNotifier {
  MozeUnifiedSnoozeStore._();
  static final MozeUnifiedSnoozeStore shared = MozeUnifiedSnoozeStore._();
  static final String storageKey = 'mozeUnifiedSnooze080';
  static final int sessionBootMs = DateTime.now().millisecondsSinceEpoch;

  final Map<String, Map<String, Object?>> _records = {};
  Set<String> onlineDeviceIds = <String>{};
  Map<String, String> pairedDevices = <String, String>{};
  bool loaded = false;
  Future<void>? _loading;

  Future<void> ensureLoaded({bool refreshDevices = false}) async {
    if (refreshDevices) unawaited(_loadDevices());
    if (loaded) return;
    final existing = _loading;
    if (existing != null) return existing;
    final task = _load();
    _loading = task;
    return task;
  }

  Future<void> _load() async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getWidgetState',
          {'key': storageKey}).timeout(const Duration(seconds: 6));
      final items = raw?['items'];
      if (items is Map) {
        _records.clear();
        for (final e in items.entries) {
          if (e.value is Map) {
            _records['${e.key}'] = Map<String, Object?>.from(e.value as Map);
          }
        }
      }
    } catch (e, st) {
          // Missing channel keeps in-memory snooze state usable.
          mozeLog.warn('unified_snooze_080', 'caught exception in unified_snooze_080.from', e, st);
        }
    loaded = true;
    _loading = null;
    notifyListeners();
    await _loadDevices();
  }

  Future<void> _loadDevices() async {
    try {
      final rows = await mozeFrontendChannel
          .invokeListMethod<Object?>('getComputerConnections')
          .timeout(const Duration(seconds: 6));
      final ids = <String>{};
      final paired = <String, String>{};
      for (final r in rows ?? const []) {
        if (r is Map && '${r['id'] ?? ''}'.isNotEmpty) {
          final id = '${r['id']}';
          paired[id] = '${r['label'] ?? r['serverName'] ?? id}';
          if (r['online'] == true) ids.add(id);
        }
      }
      onlineDeviceIds = ids;
      pairedDevices = paired;
      notifyListeners();
    } catch (e, st) {
          mozeLog.warn('unified_snooze_080', 'caught exception in unified_snooze_080.notifyListeners', e, st);
        }
  }

  Future<void> _persist() async {
    await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
      'key': storageKey,
      'state': {
        'version': 1,
        'items': {
          for (final e in _records.entries)
            e.key: Map<String, Object?>.from(e.value),
        },
      },
    });
  }

  bool isActiveRecord(Map<String, Object?> rec, int nowMs) {
    final tag = '${rec['snoozeTag'] ?? ''}';
    final untilMs = (rec['snoozeUntilMs'] as num?)?.toInt();
    if (tag == 'next_open') {
      final snoozedAt = (rec['snoozedAtMs'] as num?)?.toInt() ?? nowMs;
      // Released only on the next process/session open, never immediately.
      return snoozedAt >= sessionBootMs;
    }
    return !mozeIsSnoozeDueNow(
      snoozeTag: tag,
      snoozeUntilMs: untilMs,
      nowMs: nowMs,
      onlineDeviceIds: onlineDeviceIds,
    );
  }

  bool isSnoozed(MozeUnifiedPendingItem item, {int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final rec = _records[item.key];
    return rec != null && isActiveRecord(rec, now);
  }

  bool isCaseSnoozed(String caseId, {required int nowMs}) {
    for (final rec in _records.values) {
      final ids =
          (rec['caseIds'] as List? ?? const []).map((c) => '$c').toList();
      if (ids.contains(caseId) && isActiveRecord(rec, nowMs)) return true;
    }
    return false;
  }

  Map<String, Map<String, Object?>> activeRecords(int nowMs) => {
        for (final e in _records.entries)
          if (isActiveRecord(e.value, nowMs))
            e.key: Map<String, Object?>.from(e.value),
      };

  Future<Map<String, Object?>?> snoozeItem(
    MozeUnifiedPendingItem item,
    MozeSnoozeDecision decision, {
    required int nowMs,
    String workspace = 'local',
  }) async {
    if (!decision.allowed) return null;
    final previous = _records[item.key];
    final caseIds = <String>[];
    final cases = MozeAssistant700Store.shared.casesFor(workspace);
    for (final c in cases) {
      final stem = c.id.startsWith('case_') ? c.id.substring(5) : null;
      final candidateKey = stem != null ? 'item:$stem' : 'case:${c.id}';
      if (item.key == candidateKey ||
          item.key == 'case:${c.id}' ||
          item.sourceRefs.contains(c.id) ||
          item.title == c.title && item.sourceKinds.contains('followup')) {
        caseIds.add(c.id);
      }
    }
    final rec = <String, Object?>{
      'title': item.title,
      'snoozeTag': decision.snoozeTag,
      if (decision.snoozeUntilMs != null)
        'snoozeUntilMs': decision.snoozeUntilMs,
      'snoozedAtMs': nowMs,
      'caseIds': caseIds,
    };
    _records[item.key] = rec;
    notifyListeners();
    try {
      await _persist();
    } catch (e, st) {
          mozeLog.warn('unified_snooze_080', 'caught exception in unified_snooze_080._persist', e, st);
        }
    return previous;
  }

  Future<void> restorePrevious(
      String itemKey, Map<String, Object?>? previous) async {
    if (previous == null) {
      _records.remove(itemKey);
    } else {
      _records[itemKey] = Map<String, Object?>.from(previous);
    }
    notifyListeners();
    try {
      await _persist();
    } catch (e, st) {
          mozeLog.warn('unified_snooze_080', 'caught exception in unified_snooze_080._persist', e, st);
        }
  }

  void resetForTest() {
    _records.clear();
    loaded = false;
    onlineDeviceIds = <String>{};
    pairedDevices = <String, String>{};
    notifyListeners();
  }
}
