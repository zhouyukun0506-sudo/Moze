import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/sha256_digest.dart';
import '../../core/moze_diagnostics_log.dart';

enum HostItemStatus {
  unbound,
  pending,
  queued,
  running,
  unverified,
  conflict,
  completed,
  failed,
  cancelled,
  undone,
}

HostItemStatus hostItemStatusFromName(String? raw) {
  for (final s in HostItemStatus.values) {
    if (s.name == raw) return s;
  }
  return HostItemStatus.unbound;
}

class HostActionFailure implements Exception {
  const HostActionFailure(this.code, this.message, {this.fatalBatch = false});

  final String code;
  final String message;
  final bool fatalBatch;

  @override
  String toString() => '$code: $message';
}

class HostReconcileResult {
  const HostReconcileResult._(this.kind, this.receipt);

  factory HostReconcileResult.completed(Map<String, Object?> receipt) =>
      HostReconcileResult._('completed', receipt);
  factory HostReconcileResult.notExecuted() =>
      const HostReconcileResult._('not_executed', null);
  factory HostReconcileResult.unverified([String? reason]) =>
      HostReconcileResult._('unverified', reason == null ? null : {'reason': reason});

  final String kind;
  final Map<String, Object?>? receipt;

  bool get isCompleted => kind == 'completed';
  bool get isNotExecuted => kind == 'not_executed';
}

abstract interface class HostActionStore {
  Future<Map<String, Object?>?> load(String key);
  Future<void> save(String key, Map<String, Object?> value);
}

class HostActionItem {
  const HostActionItem({
    required this.id,
    required this.sourcePath,
    required this.label,
    required this.expectedSize,
    required this.expectedModified,
    required this.operation,
    this.directory,
    this.expectedSha256,
    this.confirmationScope = '',
    this.actionId = '',
    this.selected = true,
    this.skippedByUser = false,
    this.status = HostItemStatus.pending,
    this.message = '',
    this.errorCode,
    this.receipt,
    this.undoReceipt,
  });

  final String id;
  final String sourcePath;
  final String label;
  final int expectedSize;
  final int expectedModified;
  final String operation;
  final String? directory;
  final String? expectedSha256;
  final String confirmationScope;
  final String actionId;
  final bool selected;
  final bool skippedByUser;
  final HostItemStatus status;
  final String message;
  final String? errorCode;
  final Map<String, Object?>? receipt;
  final Map<String, Object?>? undoReceipt;

  bool get isBound => sourcePath.isNotEmpty;
  bool get isSettledOk =>
      status == HostItemStatus.completed || status == HostItemStatus.undone;

  HostActionItem copyWith({
    String? sourcePath,
    String? label,
    int? expectedSize,
    int? expectedModified,
    String? operation,
    String? directory,
    bool clearDirectory = false,
    String? expectedSha256,
    bool clearExpectedSha256 = false,
    String? confirmationScope,
    String? actionId,
    bool? selected,
    bool? skippedByUser,
    HostItemStatus? status,
    String? message,
    String? errorCode,
    bool clearErrorCode = false,
    Map<String, Object?>? receipt,
    Map<String, Object?>? undoReceipt,
  }) {
    return HostActionItem(
      id: id,
      sourcePath: sourcePath ?? this.sourcePath,
      label: label ?? this.label,
      expectedSize: expectedSize ?? this.expectedSize,
      expectedModified: expectedModified ?? this.expectedModified,
      operation: operation ?? this.operation,
      directory: clearDirectory ? null : (directory ?? this.directory),
      expectedSha256: clearExpectedSha256 ? null : (expectedSha256 ?? this.expectedSha256),
      confirmationScope: confirmationScope ?? this.confirmationScope,
      actionId: actionId ?? this.actionId,
      selected: selected ?? this.selected,
      skippedByUser: skippedByUser ?? this.skippedByUser,
      status: status ?? this.status,
      message: message ?? this.message,
      errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
      receipt: receipt ?? this.receipt,
      undoReceipt: undoReceipt ?? this.undoReceipt,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'sourcePath': sourcePath,
        'label': label,
        'expectedSize': expectedSize,
        'expectedModified': expectedModified,
        'operation': operation,
        if (directory != null) 'directory': directory,
        if (expectedSha256 != null) 'expectedSha256': expectedSha256,
        'confirmationScope': confirmationScope,
        'actionId': actionId,
        'selected': selected,
        'skippedByUser': skippedByUser,
        'status': status.name,
        'message': message,
        if (errorCode != null) 'errorCode': errorCode,
        if (receipt != null) 'receipt': jsonSafeMap(receipt!),
        if (undoReceipt != null) 'undoReceipt': jsonSafeMap(undoReceipt!),
      };

  static HostActionItem fromJson(Map<String, Object?> map) {
    Map<String, Object?>? readMap(Object? v) =>
        v is Map ? jsonSafeMap(Map<String, Object?>.from(v)) : null;
    return HostActionItem(
      id: '${map['id'] ?? ''}',
      sourcePath: '${map['sourcePath'] ?? ''}',
      label: '${map['label'] ?? ''}',
      expectedSize: (map['expectedSize'] as num?)?.toInt() ?? 0,
      expectedModified: (map['expectedModified'] as num?)?.toInt() ?? 0,
      operation: '${map['operation'] ?? 'move'}',
      directory: map['directory'] as String?,
      expectedSha256: map['expectedSha256'] as String?,
      confirmationScope: '${map['confirmationScope'] ?? ''}',
      actionId: '${map['actionId'] ?? ''}',
      selected: map['selected'] as bool? ?? true,
      skippedByUser: map['skippedByUser'] as bool? ?? false,
      status: hostItemStatusFromName(map['status'] as String?),
      message: '${map['message'] ?? ''}',
      errorCode: map['errorCode'] as String?,
      receipt: readMap(map['receipt']),
      undoReceipt: readMap(map['undoReceipt']),
    );
  }
}

Map<String, Object?> jsonSafeMap(Map<String, Object?> input) {
  Object? clean(Object? v) {
    if (v == null || v is String || v is num || v is bool) return v;
    if (v is Map) {
      return {for (final e in v.entries) '${e.key}': clean(e.value)};
    }
    if (v is List) return [for (final e in v) clean(e)];
    return '$v';
  }

  return {for (final e in input.entries) e.key: clean(e.value)};
}

abstract interface class HostActionAdapter {
  Future<void> preflight();
  Future<Map<String, Object?>> execute(HostActionItem item);
  Future<HostReconcileResult> reconcile(HostActionItem item);
  HostActionFailure classifyError(Object error);
  bool get supportsUndo;
  Future<Map<String, Object?>> undo(HostActionItem item);
}

class HostActionJournal extends ChangeNotifier {
  HostActionJournal({
    required this.storageKey,
    required this.store,
    required this.actionIdBuilder,
    this.itemActionIdBuilder,
    this.adapter,
  });

  final String storageKey;
  final HostActionStore store;
  final String Function(String sourcePath, int size, int modified)
      actionIdBuilder;
  final String Function(HostActionItem item)? itemActionIdBuilder;
  HostActionAdapter? adapter;

  List<HostActionItem> items = [];
  bool loaded = false;
  bool running = false;
  bool _cancelRequested = false;
  String? lastBatchMessage;
  Future<HostBatchSummary>? _inFlight;
  Future<HostBatchSummary>? _reconcileInFlight;

  bool get cancelRequested => _cancelRequested;

  Future<void> restore() async {
    if (loaded) return;
    loaded = true;
    try {
      final raw = await store.load(storageKey);
      final list = raw?['items'];
      if (list is List) {
        items = [
          for (final row in list)
            if (row is Map)
              _recoverOnLoad(
                  HostActionItem.fromJson(Map<String, Object?>.from(row))),
        ];
      }
      notifyListeners();
    } catch (_) {
      lastBatchMessage = '本机执行台账读取失败，已保持未执行状态。';
      notifyListeners();
    }
  }

  HostActionItem _recoverOnLoad(HostActionItem item) {
    if (item.status == HostItemStatus.running ||
        item.status == HostItemStatus.queued) {
      return item.copyWith(
        status: HostItemStatus.unverified,
        message: '上次会话未收到最终回执，重启后仅核对、不自动重写。',
      );
    }
    return item;
  }

  void setItemsIfIdle(List<HostActionItem> next) {
    if (running) return;
    items = next;
    notifyListeners();
  }

  void replaceItem(String id, HostActionItem next) {
    if (running) return;
    final i = items.indexWhere((e) => e.id == id);
    if (i >= 0) {
      items = [...items]..[i] = next;
      notifyListeners();
    }
  }

  void requestCancel() {
    if (!running) return;
    _cancelRequested = true;
    lastBatchMessage = '已请求取消，正在停止后续未执行项…';
    notifyListeners();
  }

  void _persistSyncGuard() {
    // Marker method kept tiny so tests never rely on it.
  }

  Future<bool> _persist() async {
    _persistSyncGuard();
    try {
      await store.save(storageKey, {
        'version': 1,
        'savedAtMs': DateTime.now().millisecondsSinceEpoch,
        'items': [for (final e in items) e.toJson()],
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<HostBatchSummary> confirmAndRun(List<HostActionItem> confirmed) {
    if (_inFlight != null) return _inFlight!;
    final future = _runConfirmed(confirmed);
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
  }

  Future<HostBatchSummary> _runConfirmed(List<HostActionItem> confirmed) async {
    final currentAdapter = adapter;
    if (currentAdapter == null || running) {
      return const HostBatchSummary(executed: 0, message: '当前环境不支持执行');
    }
    final bound = [
      for (final c in confirmed)
        if (c.sourcePath.isNotEmpty && c.selected) c,
    ];
    if (bound.isEmpty) {
      return const HostBatchSummary(executed: 0, message: '未选择已绑定的工作区文件');
    }
    final paths = [for (final e in bound) e.sourcePath];
    if (paths.toSet().length != paths.length) {
      lastBatchMessage = '多个条目绑定了同一个文件，请先去重再确认。';
      notifyListeners();
      return HostBatchSummary(executed: 0, message: lastBatchMessage!);
    }

    running = true;
    _cancelRequested = false;
    lastBatchMessage = null;
    final snapshot = List<HostActionItem>.from(items);

    final updates = <HostActionItem>[...items];
    // 弹窗取消勾选的项（此前处于已选可执行状态但未在本次 confirmed 子集内）
    // 标记为「本次跳过」并落盘 selected=false：不进执行/重试/核对/撤销，重开回读一致。
    final boundIds = {for (final c in bound) c.id};
    const preRunStatuses = {
      HostItemStatus.pending,
      HostItemStatus.conflict,
      HostItemStatus.failed,
      HostItemStatus.cancelled,
    };
    for (var i = 0; i < updates.length; i++) {
      final r = updates[i];
      if (r.selected &&
          !boundIds.contains(r.id) &&
          preRunStatuses.contains(r.status)) {
        updates[i] = r.copyWith(
          selected: false,
          skippedByUser: true,
          message: '本次跳过：未在本次确认范围内，未执行，不参与重试、核对或撤销。',
        );
      }
    }
    int applyAt(HostActionItem item) =>
        updates.indexWhere((e) => e.id == item.id);
    final canonicalItems = [
      for (final c in bound)
        [c.operation, c.sourcePath, c.expectedSize, c.expectedModified,
                c.directory ?? '', c.expectedSha256 ?? '']
            .join('~'),
    ]..sort();
    final confirmationScope =
        'cs${sha256HexOfString('$storageKey|${canonicalItems.join(';')}').substring(0, 16)}';
    for (final c in bound) {
      final scoped = c.copyWith(confirmationScope: confirmationScope);
      final actionId = itemActionIdBuilder?.call(scoped) ??
          actionIdBuilder(
              c.sourcePath, c.expectedSize, c.expectedModified);
      final prepared = scoped.copyWith(
        actionId: actionId,
        status: HostItemStatus.queued,
        message: '已确认，排队等待执行',
        clearErrorCode: true,
      );
      final idx = applyAt(prepared);
      if (idx >= 0) {
        updates[idx] = prepared;
      } else {
        updates.add(prepared);
      }
    }
    items = updates;
    if (!await _persist()) {
      items = snapshot;
      running = false;
      lastBatchMessage = '执行台账写入失败，未对任何文件做修改。';
      notifyListeners();
      return HostBatchSummary(executed: 0, message: lastBatchMessage!);
    }
    notifyListeners();

    var completedNow = 0;
    var failedOrConflict = 0;
    var unverifiedNow = 0;
    var cancelledCount = 0;
    var stopBatch = false;
    String? stopMessage;

    Future<void> cancelRemaining() async {
      var changed = false;
      for (var i = 0; i < items.length; i++) {
        if (items[i].status == HostItemStatus.queued) {
          items[i] = items[i].copyWith(
            status: HostItemStatus.cancelled,
            message: '已取消，未执行',
          );
          cancelledCount++;
          changed = true;
        }
      }
      if (changed) await _persist();
    }

    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.status != HostItemStatus.queued) continue;
      if (_cancelRequested || stopBatch) {
        await cancelRemaining();
        break;
      }
      try {
        await currentAdapter.preflight();
      } catch (error) {
        final failure = currentAdapter.classifyError(error);
        stopBatch = failure.fatalBatch;
        stopMessage = failure.message;
        items[i] = item.copyWith(
          status: HostItemStatus.pending,
          message: failure.message,
          errorCode: failure.code,
        );
        lastBatchMessage = failure.message;
        await cancelRemaining();
        await _persist();
        notifyListeners();
        break;
      }

      // Write-ahead journal entry must hit durable storage before any write.
      items[i] = item.copyWith(
        status: HostItemStatus.running,
        message: '正在执行并等待宿主回执…',
      );
      final wroteAhead = await _persist();
      notifyListeners();
      if (!wroteAhead) {
        items[i] = item.copyWith(
          status: HostItemStatus.pending,
          message: '台账落盘失败，未执行文件写入。',
        );
        await cancelRemaining();
        await _persist();
        lastBatchMessage = '台账落盘失败，已停止批量执行。';
        running = false;
        notifyListeners();
        return _summary();
      }

      Object? execError;
      try {
        await currentAdapter.execute(items[i]);
      } catch (error) {
        execError = error;
      }

      HostReconcileResult rec;
      try {
        rec = await currentAdapter.reconcile(items[i]);
      } catch (_) {
        rec = HostReconcileResult.unverified('reconcile_threw');
      }

      final current = items[i];
      if (rec.isCompleted && rec.receipt != null) {
        items[i] = current.copyWith(
          status: HostItemStatus.completed,
          receipt: rec.receipt,
          message: '已完成（宿主磁盘回读核实）',
          clearErrorCode: true,
        );
        completedNow++;
      } else if (execError != null) {
        final failure = currentAdapter.classifyError(execError);
        if (failure.code == 'file_version_conflict') {
          items[i] = current.copyWith(
            status: HostItemStatus.conflict,
            errorCode: failure.code,
            message: '版本冲突：确认后文件被修改，已暂停且未改动该文件。',
          );
          failedOrConflict++;
        } else if (failure.fatalBatch) {
          items[i] = current.copyWith(
            status: rec.isNotExecuted
                ? HostItemStatus.failed
                : HostItemStatus.unverified,
            errorCode: failure.code,
            message: rec.isNotExecuted
                ? failure.message
                : '执行中断且结果未能核对，保持待核实。${failure.message}',
          );
          if (rec.isNotExecuted) {
            failedOrConflict++;
          } else {
            unverifiedNow++;
          }
          stopBatch = true;
          stopMessage = failure.message;
        } else {
          items[i] = current.copyWith(
            status: rec.isNotExecuted
                ? HostItemStatus.failed
                : HostItemStatus.unverified,
            errorCode: failure.code,
            message: rec.isNotExecuted
                ? '执行失败（已核实未改动该文件）：${failure.message}'
                : '回执异常且文件状态未确认，保持待核实。',
          );
          if (rec.isNotExecuted) {
            failedOrConflict++;
          } else {
            unverifiedNow++;
          }
        }
      } else {
        items[i] = current.copyWith(
          status: HostItemStatus.unverified,
          message: rec.isNotExecuted
              ? '执行接口与回读结果不一致，保持待核实。'
              : '未收到可核实结果，保持待核实（可点重新核对，不会盲目重写）。',
        );
        unverifiedNow++;
      }
      final saved = await _persist();
      notifyListeners();
      if (!saved) {
        await cancelRemaining();
        await _persist();
        stopBatch = true;
        stopMessage = '回执落盘失败，后续项目未继续执行。';
      }
      if (stopBatch) {
        await cancelRemaining();
        await _persist();
        break;
      }
    }

    running = false;
    _cancelRequested = false;
    await _persist();
    final parts = <String>[
      if (completedNow > 0) '$completedNow 项已核实完成',
      if (failedOrConflict > 0) '$failedOrConflict 项未执行/冲突/失败',
      if (unverifiedNow > 0) '$unverifiedNow 项待核实',
      if (cancelledCount > 0) '$cancelledCount 项已取消未执行',
    ];
    lastBatchMessage = [
      if (parts.isNotEmpty) parts.join('，'),
      if (stopMessage != null) stopMessage,
      if (parts.isEmpty && stopMessage == null) '没有新的项目被执行（已完成项不会重复执行）',
    ].join('。');
    notifyListeners();
    return _summary();
  }

  HostBatchSummary _summary() {
    var completed = 0, pendingOrFailed = 0, unverified = 0, cancelled = 0;
    for (final e in items) {
      switch (e.status) {
        case HostItemStatus.completed:
        case HostItemStatus.undone:
          completed++;
          break;
        case HostItemStatus.unverified:
        case HostItemStatus.running:
        case HostItemStatus.queued:
          unverified++;
          break;
        case HostItemStatus.cancelled:
          cancelled++;
          break;
        default:
          pendingOrFailed++;
      }
    }
    return HostBatchSummary(
      executed: completed,
      message: lastBatchMessage ?? '',
      pendingOrFailed: pendingOrFailed,
      unverified: unverified,
      cancelled: cancelled,
    );
  }

  /// Read-only reconciliation of unverified items. Never executes a write.
  Future<HostBatchSummary> reconcileUnverified() {
    if (_reconcileInFlight != null) return _reconcileInFlight!;
    final future = _reconcileUnverifiedImpl();
    _reconcileInFlight = future;
    return future.whenComplete(() {
      if (identical(_reconcileInFlight, future)) _reconcileInFlight = null;
    });
  }

  Future<HostBatchSummary> _reconcileUnverifiedImpl() async {
    final currentAdapter = adapter;
    if (currentAdapter == null || running) return _summary();
    var changed = false;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.status != HostItemStatus.unverified) continue;
      try {
        final rec = await currentAdapter.reconcile(item);
        if (rec.isCompleted && rec.receipt != null) {
          items[i] = item.copyWith(
            status: HostItemStatus.completed,
            receipt: rec.receipt,
            message: '重启核对通过：原动作已完成，未重复写入。',
            clearErrorCode: true,
          );
          changed = true;
        } else if (rec.isNotExecuted) {
          items[i] = item.copyWith(
            status: HostItemStatus.pending,
            message: '已核实上次未执行，可重新确认后执行。',
            clearErrorCode: true,
          );
          changed = true;
        }
      } catch (e, st) {
          // Remain unverified when host cannot be reached.
          mozeLog.warn('host_action_journal', 'caught exception in host_action_journal.copyWith', e, st);
        }
    }
    if (changed) await _persist();
    notifyListeners();
    return _summary();
  }

  Future<int> undoCompleted(Set<String> itemIds) async {
    final currentAdapter = adapter;
    if (currentAdapter == null || running || !currentAdapter.supportsUndo) {
      return 0;
    }
    running = true;
    notifyListeners();
    var undoneCount = 0;
    try {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (!itemIds.contains(item.id) ||
            item.status != HostItemStatus.completed) {
          continue;
        }
        try {
          final undoReceipt = await currentAdapter.undo(item);
          items[i] = item.copyWith(
            status: HostItemStatus.undone,
            undoReceipt: undoReceipt,
            message: '已撤销并回读核实（原完成记录已转为已撤销）',
          );
          undoneCount++;
        } catch (error) {
          final failure = currentAdapter.classifyError(error);
          items[i] = item.copyWith(
            status: HostItemStatus.completed,
            message: '撤销未执行或未完成：${failure.message}（该项仍保持原已完成状态）',
            errorCode: failure.code,
          );
        }
        await _persist();
        notifyListeners();
      }
    } finally {
      running = false;
      notifyListeners();
    }
    return undoneCount;
  }
}

class HostBatchSummary {
  const HostBatchSummary({
    required this.executed,
    required this.message,
    this.pendingOrFailed = 0,
    this.unverified = 0,
    this.cancelled = 0,
  });

  final int executed;
  final String message;
  final int pendingOrFailed;
  final int unverified;
  final int cancelled;
}
