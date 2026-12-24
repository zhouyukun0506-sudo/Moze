/// Single source of truth for the answer text a person sees while a turn runs
/// and while its persisted rows arrive.
///
/// Rules:
/// - `item.completed` and `turn.completed` never erase visible text. An item is
///   removed from live rendering only in the same synchronous pass that confirms
///   its persisted row exists in the transcript's message list.
/// - Chunks dedupe by `eventId` (or exact frame identity), never by text: two
///   chunks both saying "哈哈" are two real chunks.
/// - Multi-tool turns produce multiple answer items (`turnId#ordinal`), optionally
///   bound by upstream `itemId`. Tool activity never clears earlier items.
/// - Global SSE `seq` gaps are not treated as packet loss for this turn.
class LiveAnswerItem {
  LiveAnswerItem({
    required this.turnId,
    required this.ordinal,
    required this.key,
  });

  final String turnId;
  final int ordinal;
  final String key;

  String text = '';
  String? itemId;
  bool completed = false;
  bool turnEnded = false;
  bool? turnOk;
  bool sawDelta = false;
  bool finalOnly = false;

  /// The persisted message id this live item was handed off to (null while
  /// still rendered from the live state).
  String? persistedId;

  Map<String, Object?> toRow({
    String reasoning = '',
    int? reasoningMs,
  }) {
    return <String, Object?>{
      'id': 'live:$key',
      'liveKey': key,
      'localLive': true,
      'role': 'bot',
      'kind': 'text',
      'text': text,
      'turnId': turnId,
      'streaming': !turnEnded,
      if (reasoning.isNotEmpty) 'reasoning': reasoning,
      if (reasoningMs != null) 'reasoningMs': reasoningMs,
      'liveDelivery': finalOnly ? 'final' : 'delta',
    };
  }
}

class LiveAnswerTracker {
  LiveAnswerTracker({required this.threadId});

  final String threadId;

  final List<LiveAnswerItem> items = <LiveAnswerItem>[];

  /// Persisted row id -> stable live row key. Keeps the list `ValueKey` and
  /// `ChatMarkdown` subtree identical across the live-to-persisted handoff.
  final Map<String, String> liveKeyByRowId = <String, String>{};

  final Set<String> _seenEventIds = <String>{};
  final List<String> _seenEventOrder = <String>[];

  String activeTurnId = '';
  String reasoning = '';
  int? reasoningMs;
  int? turnStartedAtMs;
  bool busy = false;
  String phase = 'idle';

  /// Increments on any visible change (text, reasoning, membership, busy).
  int revision = 0;

  /// Increments only when rendered list membership changes (new item added or
  /// item handed off). Plain token deltas never bump it so the page can update
  /// just the active bubble via its ValueListenableBuilder.
  int structuralRevision = 0;

  bool get hasLiveText => items.any((item) => item.text.isNotEmpty);

  bool _rememberEvent(String? eventId) {
    if (eventId == null || eventId.isEmpty) return true;
    if (!_seenEventIds.add(eventId)) return false;
    _seenEventOrder.add(eventId);
    if (_seenEventOrder.length > 4096) {
      final drop = _seenEventOrder.removeAt(0);
      _seenEventIds.remove(drop);
    }
    return true;
  }

  static bool _isTextRow(Map<String, Object?> row) {
    if (row['localLive'] == true) return false;
    final role = '${row['role'] ?? ''}'.toLowerCase();
    if (role == 'user') return false;
    final kind = '${row['kind'] ?? 'text'}';
    if (kind != 'text') return false;
    if (row['tool'] != null || row['card'] != null) return false;
    return '${row['text'] ?? ''}'.trim().isNotEmpty;
  }

  LiveAnswerItem? _openItemFor(String turnId, String? itemId) {
    for (var i = items.length - 1; i >= 0; i--) {
      final it = items[i];
      if (it.turnEnded) break;
      if (it.completed) continue;
      if (turnId.isNotEmpty && it.turnId.isNotEmpty && it.turnId != turnId) {
        continue;
      }
      if (itemId != null &&
          itemId.isNotEmpty &&
          it.itemId != null &&
          it.itemId!.isNotEmpty &&
          it.itemId != itemId) {
        continue;
      }
      return it;
    }
    return null;
  }

  LiveAnswerItem _newItem(String turnId, {String? itemId, bool finalOnly = false}) {
    var ordinal = 0;
    for (final it in items) {
      if (it.turnId == turnId && it.ordinal >= ordinal) ordinal = it.ordinal + 1;
    }
    final key = turnId.isEmpty ? 'turn#$ordinal#${revision + 1}' : '$turnId#$ordinal';
    final item = LiveAnswerItem(turnId: turnId, ordinal: ordinal, key: key)
      ..itemId = (itemId != null && itemId.isNotEmpty) ? itemId : null
      ..finalOnly = finalOnly;
    items.add(item);
    return item;
  }

  /// Feed one runtime event (already routed once by the global event hub).
  /// Returns true if visible state changed.
  bool consumeRuntimeEvent(Map<String, Object?> event) {
    final type = '${event['type'] ?? ''}';
    if (type.isEmpty) return false;
    if (!_rememberEvent(event['eventId']?.toString())) return false;

    final eventThread = '${event['threadId'] ?? ''}';
    if (eventThread.isNotEmpty && eventThread != threadId) return false;
    final turnId = '${event['turnId'] ?? ''}';
    final effectiveTurn = turnId.isNotEmpty ? turnId : activeTurnId;
    final membershipBefore = _membershipSignature();

    var changed = false;
    switch (type) {
      case 'turn.started':
        activeTurnId = turnId.isNotEmpty ? turnId : activeTurnId;
        busy = true;
        phase = 'thinking';
        reasoning = '';
        turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
        changed = true;
      case 'turn.opening':
        // Opening is a status hint, never answer text.
        busy = true;
        changed = true;
      case 'content.delta':
        final streamKind = '${event['streamKind'] ?? 'assistant_text'}';
        final delta = '${event['delta'] ?? ''}';
        if (delta.isEmpty) return false;
        if (streamKind == 'reasoning_text') {
          reasoning = (reasoning + delta);
          if (reasoning.length > 12000) {
            reasoning = reasoning.substring(reasoning.length - 12000);
          }
          busy = true;
          if (!hasLiveText) phase = 'thinking';
          changed = true;
        } else if (streamKind == 'assistant_text') {
          final itemId = event['itemId']?.toString();
          final isFinalDelivery = event['delivery'] == 'final';
          final target = _openItemFor(effectiveTurn, itemId) ??
              _newItem(
                effectiveTurn,
                itemId: itemId,
                finalOnly: isFinalDelivery,
              );
          if (isFinalDelivery && !target.sawDelta) target.finalOnly = true;
          target.sawDelta = true;
          target.text += delta;
          activeTurnId = effectiveTurn.isNotEmpty ? effectiveTurn : target.turnId;
          busy = true;
          phase = 'executing';
          changed = true;
        }
      case 'item.started':
        if ('${event['itemType'] ?? ''}' == 'tool') {
          busy = true;
          phase = 'executing';
          // Close current text segment so post-tool text starts a new answer
          // item rather than gluing onto pre-tool prose without a break.
          final last = _openItemFor(effectiveTurn, null);
          if (last != null && last.text.isNotEmpty) last.completed = true;
          changed = true;
        }
      case 'item.completed':
        final itemType = '${event['itemType'] ?? ''}';
        if (itemType == 'assistant_text') {
          final itemId = event['itemId']?.toString();
          var target = _openItemFor(effectiveTurn, itemId);
          target ??= _newItem(effectiveTurn, itemId: itemId, finalOnly: true);
          if (itemId != null && itemId.isNotEmpty) target.itemId = itemId;
          final finalText = event['text'];
          if (finalText is String && finalText.trim().isNotEmpty) {
            // Authoritative completed text replaces streamed accumulation (it
            // may carry redaction or goal-envelope trimming). Never append both.
            target.text = finalText;
          }
          target.completed = true;
          if (target.text.isNotEmpty && !target.sawDelta) target.finalOnly = true;
          changed = true;
        } else if (itemType == 'tool') {
          busy = true;
          phase = 'executing';
          final last = _openItemFor(effectiveTurn, null);
          if (last != null && last.text.isNotEmpty) last.completed = true;
          changed = true;
        }
      case 'turn.completed':
        final ok = event['ok'] == true;
        for (final it in items) {
          final matchTurn = effectiveTurn.isEmpty || it.turnId == effectiveTurn;
          if (!matchTurn) continue;
          it.completed = true;
          it.turnEnded = true;
          it.turnOk = ok;
        }
        busy = false;
        phase = 'idle';
        changed = true;
      case 'runtime.error':
        if (event['terminal'] == true) {
          for (final it in items) {
            if (effectiveTurn.isEmpty || it.turnId == effectiveTurn) {
              it.completed = true;
              it.turnEnded = true;
              it.turnOk = false;
            }
          }
          busy = false;
          phase = 'idle';
          changed = true;
        }
      case 'session.exited':
        for (final it in items) {
          it.completed = true;
          it.turnEnded = true;
          it.turnOk ??= false;
        }
        busy = false;
        phase = 'idle';
        changed = true;
    }

    if (!changed) return false;
    revision++;
    if (_membershipSignature() != membershipBefore) structuralRevision++;
    return true;
  }

  /// Bind live items to persisted assistant rows already present in [messages].
  /// Matched items are removed from [items] in the same synchronous call that
  /// records their liveKey on their persisted row id, so the next frame renders
  /// exactly one row, at the same slot, with the same key, and never neither.
  bool reconcileWithMessages(List<Map<String, Object?>> messages) {
    if (items.isEmpty) return false;
    final membershipBefore = _membershipSignature();
    final candidates = <Map<String, Object?>>[
      for (final row in messages)
        if (_isTextRow(row) && '${row['id'] ?? ''}'.isNotEmpty) row,
    ];
    final used = <String>{};
    final matchedItems = <LiveAnswerItem>{};

    bool matchesItemRowTurn(LiveAnswerItem it, Map<String, Object?> row) {
      final rt = '${row['turnId'] ?? ''}';
      return rt.isEmpty || it.turnId.isEmpty || rt == it.turnId;
    }

    // Pass 1: explicit itemId binding (exact).
    for (final it in items) {
      final iid = it.itemId;
      if (iid == null || iid.isEmpty) continue;
      for (final row in candidates) {
        final rid = '${row['id']}';
        if (used.contains(rid)) continue;
        if ('${row['itemId'] ?? ''}' == iid && matchesItemRowTurn(it, row)) {
          used.add(rid);
          matchedItems.add(it);
          it.persistedId = rid;
          liveKeyByRowId[rid] = it.key;
          break;
        }
      }
    }

    // Pass 2: turnId + ordinal binding among still-unconsumed rows. Positional
    // order (not text equality) means repeated "哈哈" items map 1:1 and never
    // collapse into one row or steal each other's row.
    final byTurn = <String, List<Map<String, Object?>>>{};
    for (final row in candidates) {
      final rid = '${row['id']}';
      if (used.contains(rid)) continue;
      final rt = '${row['turnId'] ?? ''}';
      if (rt.isEmpty) continue;
      byTurn.putIfAbsent(rt, () => <Map<String, Object?>>[]).add(row);
    }
    final openByTurn = <String, List<LiveAnswerItem>>{};
    for (final it in items) {
      if (matchedItems.contains(it) || it.turnId.isEmpty) continue;
      openByTurn.putIfAbsent(it.turnId, () => <LiveAnswerItem>[]).add(it);
    }
    for (final entry in openByTurn.entries) {
      final groupItems = entry.value;
      final groupRows = byTurn[entry.key];
      if (groupRows == null || groupRows.isEmpty) continue;
      final count = groupItems.length < groupRows.length
          ? groupItems.length
          : groupRows.length;
      for (var k = 0; k < count; k++) {
        final it = groupItems[k];
        final row = groupRows[k];
        final rid = '${row['id']}';
        used.add(rid);
        matchedItems.add(it);
        it.persistedId = rid;
        liveKeyByRowId[rid] = it.key;
      }
    }

    // Pass 3: fallback for items/rows with no turnId — exact full-text match,
    // consuming each row at most once so duplicates never merge.
    for (final it in items) {
      if (matchedItems.contains(it) || it.text.isEmpty) continue;
      for (final row in candidates) {
        final rid = '${row['id']}';
        if (used.contains(rid)) continue;
        if ('${row['text'] ?? ''}'.trim() == it.text.trim()) {
          used.add(rid);
          matchedItems.add(it);
          it.persistedId = rid;
          liveKeyByRowId[rid] = it.key;
          break;
        }
      }
    }

    if (matchedItems.isEmpty) return false;
    items.removeWhere(matchedItems.contains);
    while (liveKeyByRowId.length > 128) {
      liveKeyByRowId.remove(liveKeyByRowId.keys.first);
    }
    revision++;
    if (_membershipSignature() != membershipBefore) structuralRevision++;
    return true;
  }

  LiveAnswerItem? itemByKey(String key) {
    for (final it in items) {
      if (it.key == key) return it;
    }
    return null;
  }

  String _membershipSignature() =>
      items.map((it) => it.key).join(',');

  void reset() {
    items.clear();
    liveKeyByRowId.clear();
    _seenEventIds.clear();
    _seenEventOrder.clear();
    activeTurnId = '';
    reasoning = '';
    reasoningMs = null;
    turnStartedAtMs = null;
    busy = false;
    phase = 'idle';
    revision++;
    structuralRevision++;
  }
}
