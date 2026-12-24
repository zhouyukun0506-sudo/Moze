import 'package:flutter/widgets.dart';

import '../v081/delta_models_801.dart';

/// Controller for the "away changes" banner and unread-new-reply badge (805, 3.2).
///
/// Wraps [AwayChangesLedger] without changing 804 cursor/persistence semantics:
/// - first sight establishes a read baseline instead of reporting history;
/// - foregrounding and paging never advance the read cursor;
/// - only explicit read-up-to / read-all or thread purge moves cursor state.
class AwayChangesController extends ChangeNotifier {
  AwayChangesController({
    AwayChangesLedger? ledger,
    bool Function(String threadId)? isThreadRevoked,
  })  : _ledger = ledger ?? AwayChangesLedger.shared,
        _isThreadRevoked = isThreadRevoked ?? _neverRevoked;

  static bool _neverRevoked(String _) => false;

  final AwayChangesLedger _ledger;
  final bool Function(String threadId) _isThreadRevoked;

  AwayChangeSummary? _summary;
  String? _initialAnchorId;
  bool _disposed = false;

  String? _lastThreadId;
  List<Map<String, Object?>> _lastMessages = const <Map<String, Object?>>[];
  bool _lastIsZh = true;

  AwayChangesLedger get ledger => _ledger;
  AwayChangeSummary? get summary => _summary;
  String? get initialAnchorId => _initialAnchorId;

  /// Loads persisted schemaVersion 2 cursors once (delegated to the ledger).
  Future<void> restore() => _ledger.restore();

  /// Recomputes the summary from currently alive bot rows.
  ///
  /// Call with `notify: false` when the caller already wraps this in `setState`.
  void recompute({
    required String? threadId,
    required List<Map<String, Object?>> messages,
    bool isZh = true,
    bool Function(String threadId)? isRevoked,
    Set<String>? freshMessageIds,
    bool notify = true,
  }) {
    _lastThreadId = threadId;
    _lastMessages = messages;
    _lastIsZh = isZh;
    final revoked = isRevoked ?? _isThreadRevoked;
    if (threadId == null || threadId.isEmpty) {
      _setSummary(null, notify: notify);
      return;
    }
    if (revoked(threadId)) {
      _ledger.purgeThread(threadId);
      _setSummary(null, notify: notify);
      return;
    }
    final botRows = <Map<String, Object?>>[
      for (final m in messages)
        if ('${m['role'] ?? ''}' != 'user' &&
            '${m['id'] ?? ''}'.isNotEmpty &&
            '${m['kind'] ?? 'text'}' == 'text')
          m,
    ];
    _ledger.observeAliveBotMessages(threadId, botRows, freshIds: freshMessageIds);
    final next = _ledger.summaryFor(
      threadId,
      botRows,
      isFailed: (m) => m['turnSucceeded'] == false,
      needsDecision: (m) =>
          m['requestPending'] == true || '${m['kind'] ?? ''}' == 'request',
      labelOf: (m) {
        final t = '${m['text'] ?? ''}'.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (t.isEmpty) return isZh ? '新回复' : 'New reply';
        return t.length <= 32 ? t : '${t.substring(0, 32)}…';
      },
    );
    _setSummary(next, notify: notify);
  }

  /// Explicit user action ("读到这里"); persists cursor and recomputes summary.
  Future<void> markReadUpTo(String threadId, int cursor) async {
    if (threadId.isEmpty) return;
    await _ledger.markReadUpTo(threadId, cursor);
    if (_disposed) return;
    recompute(
      threadId: _lastThreadId ?? threadId,
      messages: _lastMessages,
      isZh: _lastIsZh,
    );
  }

  /// Explicit user action ("全部已读"); never called merely by foregrounding.
  Future<void> markAllRead() async {
    final s = _summary;
    if (s != null) await markReadUpTo(s.threadId, s.maxLiveCursor);
  }

  /// Records the reading anchor on the first locate tap for back-to-position.
  void captureInitialAnchor(String? anchorId, {bool notify = true}) {
    if (_initialAnchorId != null || anchorId == null || anchorId.isEmpty) {
      return;
    }
    _initialAnchorId = anchorId;
    if (notify) _notify();
  }

  /// Drops cached summary and cursors for a revoked/deleted thread.
  void purgeThread(String threadId, {bool notify = true}) {
    _ledger.purgeThread(threadId);
    _setSummary(null, notify: notify);
  }

  void clearSummary({bool notify = true}) => _setSummary(null, notify: notify);

  void _setSummary(AwayChangeSummary? next, {required bool notify}) {
    if (_sameSummary(_summary, next)) return;
    _summary = next;
    if (notify) _notify();
  }

  static bool _sameSummary(AwayChangeSummary? a, AwayChangeSummary? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.threadId != b.threadId ||
        a.cursorBaseline != b.cursorBaseline ||
        a.maxLiveCursor != b.maxLiveCursor ||
        a.entries.length != b.entries.length) {
      return false;
    }
    for (var i = 0; i < a.entries.length; i++) {
      final x = a.entries[i];
      final y = b.entries[i];
      if (x.messageId != y.messageId ||
          x.cursor != y.cursor ||
          x.kind != y.kind ||
          x.label != y.label ||
          x.offsetInList != y.offsetInList) {
        return false;
      }
    }
    return true;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// InheritedWidget scope for injecting/reading [AwayChangesController].
class AwayChangesScope extends InheritedNotifier<AwayChangesController> {
  const AwayChangesScope({
    super.key,
    required AwayChangesController controller,
    required super.child,
  }) : super(notifier: controller);

  AwayChangesController get controller => notifier!;

  static AwayChangesController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<AwayChangesScope>()
        ?.controller;
  }

  static AwayChangesController of(BuildContext context) {
    final controller = maybeOf(context);
    assert(controller != null, 'AwayChangesScope not found in context');
    return controller!;
  }
}
