import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/moze_bridge.dart';
import '../../core/sha256_digest.dart';
import '../v070/action_schedule_700.dart';
import '../v070/assistant_store_700.dart';
import 'action_draft_model_803.dart';

class ActionDraftExecutionResult {
  const ActionDraftExecutionResult({
    required this.draftId,
    required this.ok,
    required this.message,
    required this.completedCount,
    required this.failedOrConflictCount,
    required this.unverifiedCount,
    required this.skippedCount,
  });

  final String draftId;
  final bool ok;
  final String message;
  final int completedCount;
  final int failedOrConflictCount;
  final int unverifiedCount;
  final int skippedCount;
}

class _PersistedAssistantSnapshot {
  const _PersistedAssistantSnapshot(this.todos, this.events);

  final List<MozeLocalTodo> todos;
  final List<MozeScheduleEvent> events;

  MozeLocalTodo? todoById(String id) {
    for (final t in todos) {
      if (t.id == id) return t;
    }
    return null;
  }

  MozeScheduleEvent? activeEventById(String id) {
    for (final e in events) {
      if (e.id == id && e.status == 'active') return e;
    }
    return null;
  }

  MozeScheduleEvent? anyEventById(String id) {
    for (final e in events) {
      if (e.id == id) return e;
    }
    return null;
  }
}

/// 803 统一行动草案仓库。
///
/// 生产默认构造：读写走宿主 `mozeFrontendChannel`（getWidgetState/saveWidgetState），
/// 子项落地走真实 `MozeAssistant700Store.shared`，执行后从宿主持久化快照独立回读。
/// 测试只在原生 MethodChannel 边界替换隔离宿主实现，内部不注入任何假执行结果。
class ActionDraftStore extends ChangeNotifier {
  ActionDraftStore({
    Future<Map<String, Object?>?> Function(String key)? readState,
    Future<void> Function(String key, Map<String, Object?> value)? writeState,
    MozeAssistant700Store? assistantStore,
    int Function()? nowMs,
    Future<void> Function(File target, List<int> bytes)? fileWriteBoundary,
    Future<List<int>> Function(File target)? fileReadBoundary,
  })  : _readState = readState ?? _defaultRead,
        _writeState = writeState ?? _defaultWrite,
        _assistant = assistantStore ?? MozeAssistant700Store.shared,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
        _fileWriteBoundary = fileWriteBoundary,
        _fileReadBoundary = fileReadBoundary;

  static final ActionDraftStore shared = ActionDraftStore();

  static const String storageKey = 'moze_action_drafts_v1';

  static Future<Map<String, Object?>?> _defaultRead(String key) async {
    return mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getWidgetState', {'key': key});
  }

  static Future<void> _defaultWrite(
      String key, Map<String, Object?> value) async {
    await mozeFrontendChannel
        .invokeMethod<void>('saveWidgetState', {'key': key, 'state': value});
  }

  final Future<Map<String, Object?>?> Function(String key) _readState;
  final Future<void> Function(String key, Map<String, Object?> value) _writeState;
  final MozeAssistant700Store _assistant;
  final int Function() _nowMs;

  /// 测试在文件 I/O 边界替换（生产默认 null 走真实磁盘）；用于模拟“写入已提交但回执丢失”。
  final Future<void> Function(File target, List<int> bytes)? _fileWriteBoundary;
  final Future<List<int>> Function(File target)? _fileReadBoundary;

  final Map<String, ActionDraft> _drafts = <String, ActionDraft>{};
  final Map<String, Future<ActionDraftExecutionResult>> _inFlight = {};
  final Set<String> _reconciling = <String>{};
  bool _loaded = false;
  Future<void>? _loading;

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _loadFromDisk().whenComplete(() => _loading = null);
  }

  Future<void> _loadFromDisk() async {
    try {
      final raw = await _readState(storageKey);
      final map = raw?['drafts'];
      if (map is Map) {
        for (final entry in map.entries) {
          final id = '${entry.key}';
          final v = entry.value;
          if (id.isEmpty || v is! Map) continue;
          final parsed = ActionDraft.fromJson(
              {for (final e in v.entries) '${e.key}': e.value});
          if (parsed.draftId.isEmpty) continue;
          // 重启时处于 executing 的草案降为 reconciling（有未核实项时），绝不自动补写。
          _drafts[id] = _recoverLoaded(parsed);
        }
      }
      _loaded = true;
      notifyListeners();
    } catch (_) {
      _loaded = true;
      notifyListeners();
    }
  }

  ActionDraft _recoverLoaded(ActionDraft d) {
    if (d.state != ActionDraftLifecycle.executing) return d;
    final nextItems = [
      for (final it in d.items)
        if (it.status == ActionDraftItemStatus.pending &&
            d.confirmedItemIds.contains(it.id) &&
            !it.skippedByUser)
          it.copyWith(
            status: ActionDraftItemStatus.unverified,
            message: '上次会话中断，重启后先核对目标是否已生效，不自动重写。',
          )
        else
          it,
    ];
    final hasUnverified = nextItems
        .any((e) => e.status == ActionDraftItemStatus.unverified);
    return d.copyWith(
      items: nextItems,
      state: hasUnverified
          ? ActionDraftLifecycle.reconciling
          : ActionDraftLifecycle.partial,
      updatedAtMs: _nowMs(),
    );
  }

  Future<void> _persist() async {
    await _writeState(storageKey, {
      'schemaVersion': 1,
      'savedAtMs': _nowMs(),
      'drafts': {
        for (final entry in _drafts.entries)
          entry.key: entry.value.toJson(forDisk: true),
      },
    });
  }

  ActionDraft? get(String draftId) => _drafts[draftId];

  List<ActionDraft> get allDrafts => List.unmodifiable(_drafts.values);

  List<ActionDraft> forWorkspace(String workspaceId) {
    final list = [
      for (final d in _drafts.values)
        if (d.workspaceId == workspaceId) d,
    ]..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return List.unmodifiable(list);
  }

  List<ActionDraft> forSourceMessage(String workspaceId, String messageId) {
    if (messageId.isEmpty) return const [];
    final list = [
      for (final d in _drafts.values)
        if (d.workspaceId == workspaceId &&
            d.sourceMessageId == messageId &&
            (d.confirmedItemIds.isNotEmpty ||
                d.state == ActionDraftLifecycle.succeeded ||
                d.state == ActionDraftLifecycle.partial ||
                d.state == ActionDraftLifecycle.reconciling ||
                d.state == ActionDraftLifecycle.undone ||
                d.pausedAtMs != null))
          d,
    ]..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List.unmodifiable(list);
  }

  /// 预演打开时登记本地草案（不对外写任何日程/待办）；取消时由 discardUnconfirmed 清理。
  Future<void> savePreviewDraft(ActionDraft draft) async {
    await ensureLoaded();
    final existing = _drafts[draft.draftId];
    final merged = draft.copyWith(
      state: draft.state == ActionDraftLifecycle.draft
          ? ActionDraftLifecycle.previewed
          : draft.state,
      updatedAtMs: _nowMs(),
    );
    _drafts[draft.draftId] = existing == null
        ? merged
        : merged.copyWith(
            confirmedItemIds: merged.confirmedItemIds.isEmpty
                ? existing.confirmedItemIds
                : merged.confirmedItemIds,
          );
    await _persist();
    notifyListeners();
  }

  Future<void> discardUnconfirmed(String draftId) async {
    final d = _drafts[draftId];
    if (d == null) return;
    if (d.confirmedItemIds.isNotEmpty ||
        d.items.any((e) => e.status == ActionDraftItemStatus.completed)) {
      return;
    }
    _drafts.remove(draftId);
    await _persist();
    notifyListeners();
  }

  /// 默认勾选逻辑：首次全选无冲突项；重开则以上次 `confirmedItemIds` 为准。
  ActionDraft applyReopenDefaults(ActionDraft draft) {
    final prevConfirmed = draft.confirmedItemIds.toSet();
    final nextItems = [
      for (final it in draft.items)
        it.copyWith(
          selected: draft.confirmedItemIds.isEmpty
              ? it.conflictReason == null
              : prevConfirmed.contains(it.id) &&
                  it.status != ActionDraftItemStatus.skipped,
        ),
    ];
    return draft.copyWith(items: nextItems);
  }

  Future<ActionDraft> evaluateConflicts(String workspaceId, ActionDraft draft) async {
    final nextItems = <ActionDraftItem>[];
    for (final it in draft.items) {
      if (it.title.trim().isEmpty) {
        nextItems.add(it.copyWith(conflictReason: '标题不能为空'));
        continue;
      }
      if (it.kind == ActionDraftItemKind.file &&
          (it.filePath == null || it.filePath!.trim().isEmpty)) {
        nextItems.add(it.copyWith(conflictReason: '未指定目标文件路径'));
        continue;
      }
      if (it.kind == ActionDraftItemKind.schedule) {
        final start = it.dueAtMs;
        if (start == null) {
          nextItems.add(it.copyWith(conflictReason: '联动日程缺少明确开始时间，请补充或取消该项'));
          continue;
        }
        final candidate = MozeScheduleEvent(
          id: it.targetId ?? 'ev_ad_${_safeId(draft.draftId)}_${it.id}',
          workspace: draft.workspaceId,
          title: it.title,
          startAtMs: start,
          endAtMs: it.endAtMs ?? (start + const Duration(minutes: 30).inMilliseconds),
          tzOffsetMinutes: DateTime.fromMillisecondsSinceEpoch(start).timeZoneOffset.inMinutes,
        );
        final check = _assistant.previewConflicts(workspaceId, candidate);
        if (!check.ok) {
          final msg = check.conflicts
              .map((c) => c.message)
              .where((s) => s.trim().isNotEmpty)
              .take(2)
              .join('；');
          nextItems.add(it.copyWith(
            conflictReason: msg.isEmpty ? '与现有日程冲突' : msg,
            status: it.status == ActionDraftItemStatus.conflict
                ? ActionDraftItemStatus.conflict
                : it.status,
          ));
          continue;
        }
      }
      nextItems.add(it.copyWith(
        clearConflictReason: true,
        status: it.status == ActionDraftItemStatus.conflict
            ? ActionDraftItemStatus.pending
            : it.status,
      ));
    }
    return draft.copyWith(items: nextItems, updatedAtMs: _nowMs());
  }

  Future<void> persistDraftUpdate(ActionDraft draft) async {
    await ensureLoaded();
    _drafts[draft.draftId] = draft.copyWith(updatedAtMs: _nowMs());
    notifyListeners();
    await _persist();
  }

  static String _safeId(String raw) {
    final s = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return s.length <= 40 ? s : s.substring(0, 40);
  }

  String _targetIdFor(ActionDraft draft, ActionDraftItem item) =>
      (item.targetId != null && item.targetId!.isNotEmpty)
          ? item.targetId!
          : (item.kind == ActionDraftItemKind.todo
              ? 'todo_ad_${_safeId(draft.draftId)}_${item.id}'
              : 'ev_ad_${_safeId(draft.draftId)}_${item.id}');

  String _todoNotes(ActionDraft draft, ActionDraftItem item) {
    final tags = draft.safeSourceTag;
    final n = item.notes.trim();
    return n.isEmpty ? tags : '$n $tags';
  }

  Future<_PersistedAssistantSnapshot> _readPersistedAssistant(String ws) async {
    final raw = await _readState(MozeAssistant700Store.storageKey(ws));
    final todosRaw = raw?['todos'];
    final eventsRaw = raw?['events'];
    final todos = <MozeLocalTodo>[
      if (todosRaw is List)
        for (final r in todosRaw)
          if (MozeLocalTodo.fromJson(r) != null) MozeLocalTodo.fromJson(r)!,
    ];
    final events = <MozeScheduleEvent>[
      if (eventsRaw is List)
        for (final r in eventsRaw)
          if (MozeScheduleEvent.fromJson(r) != null) MozeScheduleEvent.fromJson(r)!,
    ];
    return _PersistedAssistantSnapshot(todos, events);
  }

  bool _todoMatches(MozeLocalTodo t, String title, int? dueAtMs) =>
      t.title.trim() == title.trim() &&
      t.dueAtMs == dueAtMs &&
      t.status == 'active';

  bool _eventMatches(MozeScheduleEvent e, String title, int startAtMs, int endAtMs) =>
      e.title.trim() == title.trim() &&
      e.startAtMs == startAtMs &&
      e.endAtMs == endAtMs &&
      e.status == 'active';

  Future<ActionDraftExecutionResult> executeDraft(
    String draftId, {
    required Set<String> selectedItemIds,
    String? currentWorkspaceId,
    String? allowedFileRoot,
  }) {
    final running = _inFlight[draftId];
    if (running != null) return running;
    final future = _executeDraftImpl(
      draftId,
      selectedItemIds: selectedItemIds,
      currentWorkspaceId: currentWorkspaceId,
      allowedFileRoot: allowedFileRoot,
    );
    _inFlight[draftId] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[draftId], future)) _inFlight.remove(draftId);
    });
  }

  Future<ActionDraftExecutionResult> _executeDraftImpl(
    String draftId, {
    required Set<String> selectedItemIds,
    String? currentWorkspaceId,
    String? allowedFileRoot,
  }) async {
    await ensureLoaded();
    final draft = _drafts[draftId];
    if (draft == null) {
      return const ActionDraftExecutionResult(
        draftId: '',
        ok: false,
        message: '草案不存在，未执行任何写入。',
        completedCount: 0,
        failedOrConflictCount: 0,
        unverifiedCount: 0,
        skippedCount: 0,
      );
    }
    if (currentWorkspaceId != null && draft.workspaceId != currentWorkspaceId) {
      return ActionDraftExecutionResult(
        draftId: draftId,
        ok: false,
        message: '工作区已切换（当前 $currentWorkspaceId，草案属于 ${draft.workspaceId}），未写入任何目标。',
        completedCount: draft.completedItems.length,
        failedOrConflictCount: draft.failedOrConflictCount,
        unverifiedCount: draft.unverifiedCount,
        skippedCount: draft.skippedCount,
      );
    }

    await _assistant.ensureLoaded(draft.workspaceId);

    // 写前先把跳过项与已确认集合并落盘（跳过项不进入执行/重试/核对/撤销）。
    final preparedItems = <ActionDraftItem>[];
    for (final it in draft.items) {
      final inSelection = selectedItemIds.contains(it.id);
      final preRunnable = it.status == ActionDraftItemStatus.pending ||
          it.status == ActionDraftItemStatus.failed ||
          it.status == ActionDraftItemStatus.conflict ||
          it.status == ActionDraftItemStatus.skipped;
      if (!inSelection && preRunnable && it.conflictReason != null) {
        preparedItems.add(it.copyWith(
          selected: true,
          skippedByUser: false,
          status: ActionDraftItemStatus.conflict,
          message: it.conflictReason!,
        ));
      } else if (!inSelection && preRunnable) {
        preparedItems.add(it.copyWith(
          selected: false,
          skippedByUser: true,
          status: ActionDraftItemStatus.skipped,
          message: '本次跳过：未在本次确认范围内，未执行，不参与重试、核对或撤销。',
          clearConflictReason: true,
          clearReceipt: true,
        ));
      } else if (inSelection && it.status == ActionDraftItemStatus.skipped) {
        preparedItems.add(it.copyWith(
          selected: true,
          skippedByUser: false,
          status: ActionDraftItemStatus.pending,
          message: '',
        ));
      } else {
        preparedItems.add(it);
      }
    }

    var current = draft.copyWith(
      items: preparedItems,
      confirmedItemIds: selectedItemIds.toList(growable: false),
      state: ActionDraftLifecycle.executing,
      updatedAtMs: _nowMs(),
    );
    _drafts[draftId] = current;
    final wroteAhead = await _tryPersist();
    if (!wroteAhead) {
      current = draft.copyWith(
        items: [
          for (final it in draft.items)
            it.copyWith(
              message: '草案台账落盘失败，未执行任何写入。',
            ),
        ],
        state: draft.state,
      );
      _drafts[draftId] = current;
      notifyListeners();
      return _resultFrom(current, message: current.items.first.message);
    }
    notifyListeners();

    final nextItems = List<ActionDraftItem>.from(current.items);
    for (var i = 0; i < nextItems.length; i++) {
      final it = nextItems[i];
      if (!selectedItemIds.contains(it.id)) continue;
      if (it.status != ActionDraftItemStatus.pending &&
          it.status != ActionDraftItemStatus.failed &&
          it.status != ActionDraftItemStatus.conflict) {
        continue;
      }
      nextItems[i] = await _applyOne(current, it, allowedFileRoot: allowedFileRoot);
      current = current.copyWith(items: List<ActionDraftItem>.from(nextItems));
      _drafts[draftId] = current;
      await _tryPersist();
      notifyListeners();
    }

    final reconciledState = _computeFinalState(current);
    current = current.copyWith(
      state: reconciledState,
      clearPausedAtMs: reconciledState == ActionDraftLifecycle.succeeded,
      updatedAtMs: _nowMs(),
    );
    _drafts[draftId] = current;
    await _tryPersist();
    notifyListeners();
    return _resultFrom(current, message: _summaryMessage(current));
  }

  static ActionDraftLifecycle _computeFinalState(ActionDraft d) {
    if (d.unverifiedCount > 0) return ActionDraftLifecycle.reconciling;
    final hasFailedOrConflict = d.items.any((e) =>
        e.status == ActionDraftItemStatus.failed ||
        e.status == ActionDraftItemStatus.conflict);
    if (hasFailedOrConflict) return ActionDraftLifecycle.partial;
    final stillPending = d.items.any((e) =>
        e.status == ActionDraftItemStatus.pending && e.selected && !e.skippedByUser);
    if (stillPending) return ActionDraftLifecycle.partial;
    return ActionDraftLifecycle.succeeded;
  }

  static String _summaryMessage(ActionDraft d) {
    if (d.unverifiedCount > 0) {
      return '有 ${d.unverifiedCount} 项尚未核实结果，保持待核对（未盲目重写）。';
    }
    final done = d.completedItems.length;
    final bad = d.failedOrConflictCount;
    if (bad > 0) return '已更新 $done 项，$bad 项未执行/冲突，已逐项回读。';
    if (d.state == ActionDraftLifecycle.succeeded) {
      return done > 0 ? '已更新 $done 项（已落盘核实）。' : '没有需要新执行的项目。';
    }
    return '已处理 $done 项。';
  }

  ActionDraftExecutionResult _resultFrom(ActionDraft d, {required String message}) {
    return ActionDraftExecutionResult(
      draftId: d.draftId,
      ok: d.unverifiedCount == 0 && d.failedOrConflictCount == 0 && d.state != ActionDraftLifecycle.partial,
      message: message,
      completedCount: d.completedItems.length,
      failedOrConflictCount: d.failedOrConflictCount,
      unverifiedCount: d.unverifiedCount,
      skippedCount: d.skippedCount,
    );
  }

  Future<bool> _tryPersist() async {
    try {
      await _persist();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<ActionDraftItem> _applyOne(ActionDraft draft, ActionDraftItem item,
      {String? allowedFileRoot}) async {
    if (item.kind == ActionDraftItemKind.file) {
      return _applyFile(draft, item, allowedFileRoot: allowedFileRoot ?? draft.exportDirectory);
    }
    if (item.conflictReason != null && item.conflictReason!.trim().isNotEmpty) {
      return item.copyWith(
        status: ActionDraftItemStatus.conflict,
        message: item.conflictReason!,
        skippedByUser: false,
      );
    }
    final targetId = _targetIdFor(draft, item);
    final ws = draft.workspaceId;
    try {
      final snap = await _readPersistedAssistant(ws);
      if (item.kind == ActionDraftItemKind.todo) {
        final expectedDue = item.dueAtMs;
        final existing = snap.todoById(targetId);
        if (existing != null && _todoMatches(existing, item.title, expectedDue)) {
          return item.copyWith(
            targetId: targetId,
            status: ActionDraftItemStatus.completed,
            receipt: existing.toJson(),
            skippedByUser: false,
            message: '已完成（目标已是预期状态，未重复写入）',
          );
        }
        final todo = MozeLocalTodo(
          id: targetId,
          workspace: ws,
          title: item.title.trim(),
          createdAtMs: existing?.createdAtMs ?? draft.createdAtMs,
          notes: _todoNotes(draft, item),
          dueAtMs: expectedDue,
          sourceEventId: draft.sourceMessageId,
          status: 'active',
        );
        Object? execError;
        try {
          await _assistant.upsertTodo(ws, todo);
        } catch (e) {
          execError = e;
        }
        return await _readbackTodo(
          ws, item, targetId, todo.title, expectedDue, execError, existing,
        );
      } else {
        final start = item.dueAtMs ?? draft.updatedAtMs;
        final end = item.endAtMs ?? (start + const Duration(minutes: 30).inMilliseconds);
        final candidate = MozeScheduleEvent(
          id: targetId,
          workspace: ws,
          title: item.title.trim(),
          startAtMs: start,
          endAtMs: end,
          tzOffsetMinutes:
              DateTime.fromMillisecondsSinceEpoch(start).timeZoneOffset.inMinutes,
        );
        final conflict = _assistant.previewConflicts(ws, candidate);
        if (!conflict.ok) {
          final msg = conflict.conflicts
              .map((e) => e.message)
              .where((s) => s.trim().isNotEmpty)
              .take(2)
              .join('；');
          return item.copyWith(
            targetId: targetId,
            status: ActionDraftItemStatus.conflict,
            conflictReason: msg.isEmpty ? '与现有日程冲突' : msg,
            message: msg.isEmpty ? '与现有日程冲突，未写入。' : msg,
            skippedByUser: false,
          );
        }
        final existing = snap.activeEventById(targetId);
        if (existing != null &&
            _eventMatches(existing, item.title.trim(), start, end)) {
          return item.copyWith(
            targetId: targetId,
            status: ActionDraftItemStatus.completed,
            receipt: existing.toJson(),
            skippedByUser: false,
            clearConflictReason: true,
            message: '已完成（日程已是预期状态，未重复写入）',
          );
        }
        final ev = candidate;
        Object? execError;
        try {
          await _assistant.upsertEvent(ws, ev);
        } catch (e) {
          execError = e;
        }
        return await _readbackEvent(
          ws, item, targetId, item.title, start, end, execError, existing,
        );
      }
    } catch (e) {
      return item.copyWith(
        targetId: targetId,
        status: ActionDraftItemStatus.unverified,
        message: '回读目标存储异常，结果保持待核实：$e',
      );
    }
  }

  Future<ActionDraftItem> _readbackTodo(
    String ws,
    ActionDraftItem item,
    String targetId,
    String title,
    int? dueAtMs,
    Object? execError,
    MozeLocalTodo? before,
  ) async {
    try {
      final after = (await _readPersistedAssistant(ws)).todoById(targetId);
      if (after != null && _todoMatches(after, title, dueAtMs)) {
        return item.copyWith(
          targetId: targetId,
          status: ActionDraftItemStatus.completed,
          receipt: after.toJson(),
          beforeSnapshot: item.beforeSnapshot ??
              before?.toJson(),
          clearBeforeSnapshot:
              item.beforeSnapshot == null && before == null,
          skippedByUser: false,
          clearConflictReason: true,
          message: '已完成（已从本机落盘存储回读核实）',
        );
      }
      final unchangedAfterFailure = after == null
          ? before == null
          : before != null &&
              after.title == before.title &&
              after.dueAtMs == before.dueAtMs &&
              after.status == before.status;
      if (execError != null && unchangedAfterFailure) {
        return item.copyWith(
          targetId: targetId,
          status: ActionDraftItemStatus.failed,
          message: '写入未生效（已回读确认目标未变化）：$execError',
          clearConflictReason: true,
        );
      }
      return item.copyWith(
        targetId: targetId,
        status: ActionDraftItemStatus.unverified,
        message: '未收到可核实落盘结果，保持待核实（可点立即核对，不会盲目重写）。',
      );
    } catch (_) {
      return item.copyWith(
        targetId: targetId,
        status: ActionDraftItemStatus.unverified,
        message: '回读落盘存储失败，保持待核实（可点立即核对）。',
      );
    }
  }

  Future<ActionDraftItem> _readbackEvent(
    String ws,
    ActionDraftItem item,
    String targetId,
    String title,
    int startAtMs,
    int endAtMs,
    Object? execError,
    MozeScheduleEvent? before,
  ) async {
    try {
      final after = (await _readPersistedAssistant(ws)).activeEventById(targetId);
      if (after != null && _eventMatches(after, title, startAtMs, endAtMs)) {
        return item.copyWith(
          targetId: targetId,
          status: ActionDraftItemStatus.completed,
          receipt: after.toJson(),
          beforeSnapshot: item.beforeSnapshot ??
              before?.toJson(),
          clearBeforeSnapshot:
              item.beforeSnapshot == null && before == null,
          skippedByUser: false,
          clearConflictReason: true,
          message: '已完成（已从本机落盘存储回读核实）',
        );
      }
      final unchangedAfterFailure = after == null
          ? before == null
          : before != null &&
              after.startAtMs == before.startAtMs &&
              after.title == before.title;
      if (execError != null && unchangedAfterFailure) {
        return item.copyWith(
          targetId: targetId,
          status: ActionDraftItemStatus.failed,
          message: '写入未生效（已回读确认目标未变化）：$execError',
          clearConflictReason: true,
        );
      }
      return item.copyWith(
        targetId: targetId,
        status: ActionDraftItemStatus.unverified,
        message: '日程未收到可核实落盘结果，保持待核实（不会盲目重写）。',
      );
    } catch (_) {
      return item.copyWith(
        targetId: targetId,
        status: ActionDraftItemStatus.unverified,
        message: '日程回读落盘存储失败，保持待核实。',
      );
    }
  }

  /// 只读核对：绝不写目标。核实已生效则标 completed，核实未生效则转回 pending 供用户手动重试。
  Future<ActionDraftExecutionResult> reconcileDraft(
    String draftId, {
    String? allowedFileRoot,
  }) async {
    await ensureLoaded();
    if (_reconciling.contains(draftId)) {
      final d = _drafts[draftId];
      return _resultFrom(d!, message: '正在核对中，请稍候。');
    }
    final draft = _drafts[draftId];
    if (draft == null) {
      return const ActionDraftExecutionResult(
        draftId: '',
        ok: false,
        message: '草案不存在。',
        completedCount: 0,
        failedOrConflictCount: 0,
        unverifiedCount: 0,
        skippedCount: 0,
      );
    }
    _reconciling.add(draftId);
    try {
      _PersistedAssistantSnapshot? snap;
      try {
        snap = await _readPersistedAssistant(draft.workspaceId);
      } catch (_) {
        snap = null;
      }
      final nextItems = <ActionDraftItem>[];
      for (final it in draft.items) {
        if (it.kind == ActionDraftItemKind.file) {
          if (it.status == ActionDraftItemStatus.unverified ||
              it.status == ActionDraftItemStatus.completed) {
            nextItems.add(await _reconcileFileItem(draft, it, allowedFileRoot: allowedFileRoot));
          } else {
            nextItems.add(it);
          }
          continue;
        }
        if (it.status != ActionDraftItemStatus.unverified) {
          nextItems.add(it);
          continue;
        }
        if (snap == null || it.targetId == null) {
          nextItems.add(it);
          continue;
        }
        if (it.kind == ActionDraftItemKind.todo) {
          final t = snap.todoById(it.targetId!);
          if (t != null && _todoMatches(t, it.title, it.dueAtMs)) {
            nextItems.add(it.copyWith(
              status: ActionDraftItemStatus.completed,
              receipt: t.toJson(),
              message: '核对通过：目标已生效，未重复写入。',
            ));
          } else {
            nextItems.add(it.copyWith(
              status: ActionDraftItemStatus.pending,
              selected: true,
              skippedByUser: false,
              message: '已核实上次未写入目标，需手动点重试才会执行。',
            ));
          }
        } else {
          final e = snap.activeEventById(it.targetId!);
          final end = it.endAtMs ??
              (it.dueAtMs ?? draft.updatedAtMs) +
                  const Duration(minutes: 30).inMilliseconds;
          if (e != null &&
              _eventMatches(e, it.title, it.dueAtMs ?? draft.updatedAtMs, end)) {
            nextItems.add(it.copyWith(
              status: ActionDraftItemStatus.completed,
              receipt: e.toJson(),
              message: '核对通过：日程已生效，未重复写入。',
            ));
          } else {
            nextItems.add(it.copyWith(
              status: ActionDraftItemStatus.pending,
              selected: true,
              skippedByUser: false,
              message: '已核实上次未写入日程，需手动点重试才会执行。',
            ));
          }
        }
      }
      final next = draft.copyWith(
        items: nextItems,
        state: ActionDraftLifecycle.reconciling,
        updatedAtMs: _nowMs(),
      );
      final settled = next.copyWith(state: _computeFinalState(next));
      _drafts[draftId] = settled;
      await _tryPersist();
      notifyListeners();
      return _resultFrom(settled, message: _summaryMessage(settled));
    } finally {
      _reconciling.remove(draftId);
    }
  }

  /// 撤销本次已完成的本地可逆子项。跳过、冲突、失败项绝不进入撤销。
  /// 撤销前核对目标是否被外部修改过；被改过则不覆盖、不虚报撤销成功。
  Future<ActionDraftExecutionResult> undoDraft(String draftId) async {
    await ensureLoaded();
    final draft = _drafts[draftId];
    if (draft == null) {
      return const ActionDraftExecutionResult(
        draftId: '',
        ok: false,
        message: '草案不存在。',
        completedCount: 0,
        failedOrConflictCount: 0,
        unverifiedCount: 0,
        skippedCount: 0,
      );
    }
    var nextItems = List<ActionDraftItem>.from(draft.items);
    var undoneNow = 0;
    var refusedCount = 0;
    for (var i = 0; i < nextItems.length; i++) {
      final it = nextItems[i];
      if (it.status != ActionDraftItemStatus.completed || !it.reversibleLocal) {
        continue;
      }
      if (it.kind == ActionDraftItemKind.file) {
        nextItems[i] = await _undoFileItem(draft, it);
        if (nextItems[i].status == ActionDraftItemStatus.undone) {
          undoneNow++;
        } else if (nextItems[i].message.contains('未自动') || nextItems[i].message.contains('未通过')) {
          refusedCount++;
        }
        continue;
      }
      final targetId = it.targetId ?? '';
      if (targetId.isEmpty) continue;
      try {
        final snap = await _readPersistedAssistant(draft.workspaceId);
        final receipt = it.receipt;
        final recTitle = '${receipt?['title'] ?? it.title}'.trim();
        final recDue = (receipt?['dueAtMs'] as num?)?.toInt() ?? it.dueAtMs;
        final recStart = (receipt?['startAtMs'] as num?)?.toInt() ??
            it.dueAtMs ??
            draft.updatedAtMs;
        final recEnd = (receipt?['endAtMs'] as num?)?.toInt() ??
            (it.endAtMs ?? (recStart + const Duration(minutes: 30).inMilliseconds));
        if (it.kind == ActionDraftItemKind.todo) {
          final cur = snap.todoById(targetId);
          if (cur != null && !_todoMatches(cur, recTitle, recDue)) {
            refusedCount++;
            nextItems[i] = it.copyWith(
                message: '目标在完成后已被外部修改，为避免覆盖未自动撤销。');
            continue;
          }
          if (it.beforeSnapshot != null) {
            final prev = MozeLocalTodo.fromJson(it.beforeSnapshot);
            if (prev != null) await _assistant.upsertTodo(draft.workspaceId, prev);
          } else if (cur != null) {
            await _assistant.removeTodo(draft.workspaceId, targetId);
          }
          final after = (await _readPersistedAssistant(draft.workspaceId)).todoById(targetId);
          final verified = it.beforeSnapshot != null
              ? _todoMatchesSnapshot(after, it.beforeSnapshot!)
              : after == null;
          if (verified) {
            undoneNow++;
            nextItems[i] = it.copyWith(
              status: ActionDraftItemStatus.undone,
              message: '已撤销并回读核实。',
            );
          } else {
            refusedCount++;
            nextItems[i] = it.copyWith(message: '撤销后回读未通过，保持原状态待核对。');
          }
        } else {
          final cur = snap.anyEventById(targetId);
          if (cur != null &&
              cur.status == 'active' &&
              !_eventMatches(cur, recTitle, recStart, recEnd)) {
            refusedCount++;
            nextItems[i] = it.copyWith(
                message: '日程在完成后已被外部修改，未自动撤销。');
            continue;
          }
          if (it.beforeSnapshot != null) {
            final prev = MozeScheduleEvent.fromJson(it.beforeSnapshot);
            if (prev != null) await _assistant.upsertEvent(draft.workspaceId, prev);
          } else if (cur != null && cur.status == 'active') {
            await _assistant.setEventStatus(draft.workspaceId, targetId, 'cancelled');
          }
          final snapAfter = await _readPersistedAssistant(draft.workspaceId);
          final verified = it.beforeSnapshot != null
              ? _eventMatchesSnapshot(snapAfter.anyEventById(targetId), it.beforeSnapshot!)
              : (snapAfter.anyEventById(targetId) == null ||
                  snapAfter.anyEventById(targetId)!.status == 'cancelled');
          if (verified) {
            undoneNow++;
            nextItems[i] = it.copyWith(
              status: ActionDraftItemStatus.undone,
              message: '已撤销并回读核实。',
            );
          } else {
            refusedCount++;
            nextItems[i] = it.copyWith(message: '撤销后回读未通过，保持原状态待核对。');
          }
        }
      } catch (e) {
        refusedCount++;
        nextItems[i] = it.copyWith(message: '撤销失败：$e');
      }
    }
    final remainingCompleted = nextItems
        .where((e) => e.status == ActionDraftItemStatus.completed)
        .length;
    final nextState = remainingCompleted == 0 && undoneNow > 0
        ? ActionDraftLifecycle.undone
        : (refusedCount > 0 || remainingCompleted > 0
            ? ActionDraftLifecycle.partial
            : draft.state);
    final next = draft.copyWith(
      items: nextItems,
      state: nextState,
      clearPausedAtMs: true,
      updatedAtMs: _nowMs(),
    );
    _drafts[draftId] = next;
    await _tryPersist();
    notifyListeners();
    final msg = undoneNow > 0 && refusedCount == 0
        ? '已撤销 $undoneNow 项并回读核实。'
        : undoneNow > 0
            ? '已撤销 $undoneNow 项，$refusedCount 项因目标已变化未自动撤销。'
            : '没有可撤销的项或目标已被外部修改，未做更改。';
    return ActionDraftExecutionResult(
      draftId: draftId,
      ok: undoneNow > 0 && refusedCount == 0,
      message: msg,
      completedCount: next.completedItems.length,
      failedOrConflictCount: next.failedOrConflictCount,
      unverifiedCount: next.unverifiedCount,
      skippedCount: next.skippedCount,
    );
  }

  bool _todoMatchesSnapshot(MozeLocalTodo? actual, Map<String, Object?> snap) {
    final prev = MozeLocalTodo.fromJson(snap);
    if (prev == null || actual == null) return actual == null;
    return actual.title == prev.title &&
        actual.dueAtMs == prev.dueAtMs &&
        actual.status == prev.status;
  }

  bool _eventMatchesSnapshot(MozeScheduleEvent? actual, Map<String, Object?> snap) {
    final prev = MozeScheduleEvent.fromJson(snap);
    if (prev == null || actual == null) return actual == null;
    return actual.title == prev.title &&
        actual.startAtMs == prev.startAtMs &&
        actual.endAtMs == prev.endAtMs &&
        actual.status == prev.status;
  }

  /// 返回 null 严格表示文件不存在；读取失败必须抛出，绝不可把“读失败”伪装成“未变化”。
  Future<List<int>?> _readFileOrNull(File f) async {
    if (_fileReadBoundary != null) {
      if (!await f.exists()) return null;
      return await _fileReadBoundary(f);
    }
    return f.existsSync() ? f.readAsBytesSync() : null;
  }

  bool _isPathAllowed(String path, String? root) {
    if (!path.startsWith('/')) return false;
    if (root == null || root.isEmpty) return true;
    final cleanRoot = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
    return path == cleanRoot || path.startsWith('$cleanRoot/');
  }

  Future<void> _writeFileAtomic(File f, List<int> bytes) async {
    if (_fileWriteBoundary != null) {
      await _fileWriteBoundary(f, bytes);
      return;
    }
    final tmp = File('${f.path}.ad_tmp');
    tmp.writeAsBytesSync(bytes, flush: true);
    if (f.existsSync()) {
      f.deleteSync();
    }
    tmp.renameSync(f.path);
  }

  Future<ActionDraftItem> _applyFile(
    ActionDraft draft,
    ActionDraftItem item, {
    String? allowedFileRoot,
  }) async {
    final path = item.filePath?.trim() ?? '';
    if (path.isEmpty || !_isPathAllowed(path, allowedFileRoot)) {
      return item.copyWith(
        status: ActionDraftItemStatus.conflict,
        message: path.isEmpty ? '目标文件路径为空，未执行。' : '目标文件不在当前工作区允许目录内，未写入。',
      );
    }
    if (item.conflictReason != null && item.fileContent == null) {
      return item.copyWith(status: ActionDraftItemStatus.conflict, message: item.conflictReason!);
    }
    final bytes = utf8.encode(item.fileContent ?? '');
    final expectedSha = sha256HexOfBytes(bytes);
    final target = File(path);
    try {
      List<int>? beforeBytes;
      try {
        beforeBytes = await _readFileOrNull(target);
      } catch (e) {
        return item.copyWith(
          status: ActionDraftItemStatus.unverified,
          message: '写入前无法读取目标现状，为安全起见未执行写入：$e',
        );
      }
      final beforeSha = beforeBytes == null ? null : sha256HexOfBytes(beforeBytes);
      // 反例防线：没有提交过动作，目标却已存在同内容/相似文件 -> 绝不冒充本次成功。
      if (item.receipt == null && beforeBytes != null && beforeSha == expectedSha) {
        return item.copyWith(
          status: ActionDraftItemStatus.conflict,
          message: '目标文件已存在相同内容，但本次草案未提交过写入，不计为本次成功。',
        );
      }
      final beforeSnap = <String, Object?>{
        'exists': beforeBytes != null,
        if (beforeBytes != null) 'contentBase64': base64Encode(beforeBytes),
        if (beforeSha != null) 'sha256': beforeSha,
      };
      Object? writeError;
      try {
        await _writeFileAtomic(target, bytes);
      } catch (e) {
        writeError = e; // 可能写入已提交但回执丢失：必须立刻独立回读磁盘
      }
      List<int>? readBack;
      var readFailed = false;
      try {
        readBack = await _readFileOrNull(target);
      } catch (_) {
        readFailed = true;
      }
      if (!readFailed && readBack != null && sha256HexOfBytes(readBack) == expectedSha && _bytesEqual(readBack, bytes)) {
        final st = target.statSync();
        return item.copyWith(
          targetId: path,
          status: ActionDraftItemStatus.completed,
          beforeSnapshot: item.beforeSnapshot ?? beforeSnap,
          clearBeforeSnapshot: false,
          receipt: {
            'path': path,
            'sha256': expectedSha,
            'size': readBack.length,
            'modifiedMs': st.modified.millisecondsSinceEpoch,
          },
          message: writeError != null
              ? '回执异常，但已从磁盘独立回读确认内容一致（未重复写入）'
              : '已写入文件并独立回读 SHA-256 一致',
        );
      }
      if (writeError != null && !readFailed) {
        final unchanged = (beforeBytes == null && readBack == null) ||
            (beforeBytes != null && readBack != null && _bytesEqual(beforeBytes, readBack));
        if (unchanged) {
          return item.copyWith(
            targetId: path,
            status: ActionDraftItemStatus.failed,
            beforeSnapshot: item.beforeSnapshot ?? beforeSnap,
            message: '文件写入失败且已回读确认未改变：$writeError',
          );
        }
      }
      return item.copyWith(
        targetId: path,
        status: ActionDraftItemStatus.unverified,
        beforeSnapshot: item.beforeSnapshot ?? beforeSnap,
        message: '文件结果未能从磁盘核实，保持待核对（可点立即核对，不会盲目重写）。',
      );
    } catch (e) {
      return item.copyWith(
        status: ActionDraftItemStatus.unverified,
        targetId: path,
        message: '文件核对异常，保持待核实：$e',
      );
    }
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<ActionDraftItem> _reconcileFileItem(
    ActionDraft draft,
    ActionDraftItem item, {
    String? allowedFileRoot,
  }) async {
    final path = item.filePath ?? item.targetId ?? '';
    if (path.isEmpty || !_isPathAllowed(path, allowedFileRoot ?? draft.exportDirectory)) {
      return item.copyWith(
        status: ActionDraftItemStatus.conflict,
        message: '目标路径不在允许范围，保持待核实。',
      );
    }
    final f = File(path);
    List<int>? bytes;
    try {
      if (await f.exists()) {
        bytes = _fileReadBoundary != null ? await _fileReadBoundary(f) : await f.readAsBytes();
      }
    } catch (_) {
      return item;
    }
    if (item.status == ActionDraftItemStatus.completed) {
      final expectedSha = '${item.receipt?['sha256'] ?? ''}';
      final actualSha = bytes == null ? null : sha256HexOfBytes(bytes);
      if (bytes != null && expectedSha.isNotEmpty && actualSha == expectedSha) {
        return item; // 仍为同一内容，成功结论成立
      }
      return item.copyWith(
        status: ActionDraftItemStatus.conflict,
        message: bytes == null
            ? '核对发现目标文件已不存在，原完成结果作废。'
            : '核对发现目标文件内容已变化（与完成回执 SHA-256 不符），原完成结果作废。',
      );
    }
    // unverified
    final expectedSha = sha256HexOfBytes(utf8.encode(item.fileContent ?? ''));
    if (bytes != null && sha256HexOfBytes(bytes) == expectedSha) {
      return item.copyWith(
        status: ActionDraftItemStatus.completed,
        targetId: path,
        receipt: {
          'path': path,
          'sha256': expectedSha,
          'size': bytes.length,
          'modifiedMs': f.statSync().modified.millisecondsSinceEpoch,
        },
        message: '核对通过：磁盘内容已与预期一致，未重复写入。',
      );
    }
    return item.copyWith(
      status: ActionDraftItemStatus.pending,
      selected: true,
      skippedByUser: false,
      message: '已核实磁盘上尚无本次预期内容，需手动重试才会执行。',
    );
  }

  Future<ActionDraftItem> _undoFileItem(ActionDraft draft, ActionDraftItem item) async {
    final path = item.filePath ?? item.targetId ?? '';
    if (path.isEmpty) return item;
    final f = File(path);
    final expectedReceiptSha = '${item.receipt?['sha256'] ?? ''}';
    try {
      final curBytes = f.existsSync() ? f.readAsBytesSync() : null;
      final curSha = curBytes == null ? null : sha256HexOfBytes(curBytes);
      if (expectedReceiptSha.isEmpty || curSha != expectedReceiptSha) {
        return item.copyWith(message: '目标文件完成后已被外部修改（哈希不符），未自动覆盖撤销。');
      }
      final before = item.beforeSnapshot;
      if (before != null && before['exists'] == true) {
        final prevBytes = base64Decode('${before['contentBase64']}');
        final tmp = File('$path.undo_tmp');
        tmp.writeAsBytesSync(prevBytes, flush: true);
        if (f.existsSync()) f.deleteSync();
        tmp.renameSync(path);
        final back = f.readAsBytesSync();
        if (sha256HexOfBytes(back) != before['sha256']) {
          return item.copyWith(message: '撤销后回读哈希不一致，保持原状态。');
        }
      } else {
        if (f.existsSync()) f.deleteSync();
        if (f.existsSync()) {
          return item.copyWith(message: '撤销删除后回读文件仍存在，未判定成功。');
        }
      }
      return item.copyWith(status: ActionDraftItemStatus.undone, message: '已撤销并回读文件核实。');
    } catch (e) {
      return item.copyWith(message: '撤销失败：$e');
    }
  }

  Future<void> pauseDraft(
    String draftId, {
    required int currentStepIndex,
    required int remainingMinutes,
    required String stepAnchor,
    int stepOffset = 0,
    String stepDigest = '',
    required Map<String, String> stepFormDraft,
  }) async {
    final d = _drafts[draftId];
    if (d == null) return;
    final clampedIndex =
        currentStepIndex.clamp(0, d.stepCount - 1).toInt();
    _drafts[draftId] = d.copyWith(
      pausedAtMs: _nowMs(),
      currentStepIndex: clampedIndex,
      remainingMinutes: remainingMinutes.clamp(1, 240).toInt(),
      stepAnchor: stepAnchor,
      stepOffset: stepOffset,
      stepDigest: stepDigest,
      stepFormDraft: stepFormDraft,
      updatedAtMs: _nowMs(),
    );
    await _persist();
    notifyListeners();
  }

  /// 放弃暂停（只清暂停状态；已确认完成的结果记录保留）。
  Future<void> abandonPause(String draftId) async {
    final d = _drafts[draftId];
    if (d == null) return;
    if (d.completedItems.isEmpty && d.unverifiedCount == 0) {
      _drafts.remove(draftId);
    } else {
      _drafts[draftId] = d.copyWith(
        clearPausedAtMs: true,
        updatedAtMs: _nowMs(),
      );
    }
    await _persist();
    notifyListeners();
  }

  Future<void> deleteDraft(String draftId) async {
    if (_drafts.remove(draftId) != null) {
      await _persist();
      notifyListeners();
    }
  }

  Future<void> markSourceRevoked(String draftId) async {
    final d = _drafts[draftId];
    if (d == null || d.sourceRevoked) return;
    _drafts[draftId] = d.copyWith(
      excerpt: '',
      sourceRevoked: true,
      clearPausedAtMs: true,
      updatedAtMs: _nowMs(),
    );
    await _persist();
    notifyListeners();
  }

  Future<void> markThreadRevoked(String workspaceId, String threadId) async {
    var changed = false;
    for (final entry in _drafts.entries.toList()) {
      final d = entry.value;
      if (d.workspaceId == workspaceId &&
          d.threadId == threadId &&
          !d.sourceRevoked) {
        _drafts[entry.key] = d.copyWith(
          excerpt: '',
          sourceRevoked: true,
          clearPausedAtMs: true,
          updatedAtMs: _nowMs(),
        );
        changed = true;
      }
    }
    if (changed) {
      await _persist();
      notifyListeners();
    }
  }
}
