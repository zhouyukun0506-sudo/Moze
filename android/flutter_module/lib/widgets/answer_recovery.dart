import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';

/// Answer recovery (506 items 20-23).
///
/// Delivery verification (a send reaching the server) and answer verification
/// (the reply belonging to a request/turn) are separate facts. This file owns
/// the answer side: protocol models, the read-only recovery API, the event /
/// snapshot merger and the interruption prompt. Nothing here creates a turn or
/// sends a message except [AnswerRecoveryApi.continueAnswer], which is only
/// called after an explicit cost confirmation.

enum AnswerRunState { generating, completed, interrupted, stopped, unknown }

AnswerRunState answerRunStateFrom(Object? raw) => switch (raw) {
      'generating' => AnswerRunState.generating,
      'completed' => AnswerRunState.completed,
      'interrupted' => AnswerRunState.interrupted,
      'stopped' => AnswerRunState.stopped,
      _ => AnswerRunState.unknown,
    };

String _safeString(Object? raw, {int max = 4000}) {
  if (raw is! String) return '';
  final value = raw.trim();
  return value.length > max ? value.substring(0, max) : value;
}

String? _optionalString(Object? raw, {int max = 400}) {
  if (raw is! String) return null;
  final value = raw.trim();
  if (value.isEmpty) return null;
  return value.length > max ? value.substring(0, max) : value;
}

int? _optionalInt(Object? raw) => raw is num ? raw.toInt() : raw is String ? int.tryParse(raw) : null;

class AnswerRecoveryCapabilities {
  const AnswerRecoveryCapabilities({
    this.answerStatus = false,
    this.snapshot = false,
    this.safeContinue = false,
    this.idempotentContinue = false,
  });

  final bool answerStatus;
  final bool snapshot;
  final bool safeContinue;
  final bool idempotentContinue;

  static const unsupported = AnswerRecoveryCapabilities();

  /// Continue is shown only when the server can continue safely AND has a
  /// reliable idempotency ledger. Without both, recovery stays read-only.
  bool get canOfferContinue => safeContinue && idempotentContinue;

  factory AnswerRecoveryCapabilities.fromMap(Object? raw) {
    if (raw is! Map) return unsupported;
    return AnswerRecoveryCapabilities(
      answerStatus: raw['answerStatus'] == true,
      snapshot: raw['snapshot'] == true,
      safeContinue: raw['safeContinue'] == true,
      idempotentContinue: raw['idempotentContinue'] == true,
    );
  }
}

class AnswerToolCard {
  const AnswerToolCard({required this.itemId, required this.name, required this.status});
  final String itemId;
  final String name;
  final String status;

  factory AnswerToolCard.fromMap(Map<Object?, Object?> raw) => AnswerToolCard(
        itemId: _safeString(raw['itemId'], max: 200),
        name: _safeString(raw['name'], max: 200),
        status: switch (raw['status']) {
          'done' => 'done',
          'failed' => 'failed',
          _ => 'running',
        },
      );
}

class AnswerRecoveryStatus {
  const AnswerRecoveryStatus({
    required this.state,
    required this.reason,
    required this.capabilities,
    this.runId,
    this.requestMessageId,
    this.replyMessageId,
    this.replyText,
    this.partialText = '',
    this.startedAt,
    this.updatedAt,
    this.canContinue = false,
    this.appliedEventIds = const [],
    this.toolCards = const [],
  });

  final AnswerRunState state;
  final String reason;
  final AnswerRecoveryCapabilities capabilities;
  final String? runId;
  final String? requestMessageId;
  final String? replyMessageId;
  final String? replyText;
  final String partialText;
  final int? startedAt;
  final int? updatedAt;
  final bool canContinue;
  final List<String> appliedEventIds;
  final List<AnswerToolCard> toolCards;

  /// Continue is offered only for a clearly interrupted answer, never for one
  /// the person stopped, and only with both safe-continue capabilities.
  bool get canOfferContinue =>
      state == AnswerRunState.interrupted &&
      canContinue &&
      capabilities.canOfferContinue &&
      runId != null &&
      requestMessageId != null;

  factory AnswerRecoveryStatus.fromMap(Map<Object?, Object?> raw) {
    final capabilities = AnswerRecoveryCapabilities.fromMap(raw['capabilities']);
    final live = raw['live'] is Map ? raw['live'] as Map : const <Object?, Object?>{};
    final appliedRaw = live['appliedEventIds'];
    final applied = <String>[
      if (appliedRaw is List)
        for (final item in appliedRaw)
          if (item is String && item.isNotEmpty && item.length <= 200) item,
    ];
    final cardsRaw = live['toolCards'];
    final cards = <AnswerToolCard>[
      if (cardsRaw is List)
        for (final card in cardsRaw)
          if (card is Map) AnswerToolCard.fromMap(card),
    ];
    final topPartial = raw['partialText'];
    final livePartial = live['partialText'];
    final partial = topPartial is String && topPartial.isNotEmpty
        ? topPartial
        : livePartial is String
            ? livePartial
            : '';
    final replyText = raw['replyText'];
    return AnswerRecoveryStatus(
      state: answerRunStateFrom(raw['state']),
      reason: _safeString(raw['reason'], max: 80),
      capabilities: capabilities,
      runId: _optionalString(raw['runId'], max: 200),
      requestMessageId: _optionalString(raw['requestMessageId'], max: 200),
      replyMessageId: _optionalString(raw['replyMessageId'], max: 200),
      replyText: replyText is String ? replyText : null,
      partialText: partial,
      startedAt: _optionalInt(raw['startedAt']),
      updatedAt: _optionalInt(raw['updatedAt']),
      canContinue: raw['canContinue'] == true,
      appliedEventIds: applied,
      toolCards: cards,
    );
  }
}

class AnswerRecoveryResult {
  const AnswerRecoveryResult({
    required this.supported,
    this.explicitlyUnsupported = false,
    this.errorCode,
    this.status,
    this.messages = const [],
    this.hasSnapshot = false,
    this.hasMore = false,
    this.activeLeafId,
    this.capabilities = AnswerRecoveryCapabilities.unsupported,
  });

  const AnswerRecoveryResult.unsupported({this.errorCode = 'unsupported', this.explicitlyUnsupported = true})
      : supported = false,
        status = null,
        messages = const [],
        hasSnapshot = false,
        hasMore = false,
        activeLeafId = null,
        capabilities = AnswerRecoveryCapabilities.unsupported;

  const AnswerRecoveryResult.failed({this.errorCode = 'unavailable'})
      : supported = false,
        explicitlyUnsupported = false,
        status = null,
        messages = const [],
        hasSnapshot = false,
        hasMore = false,
        activeLeafId = null,
        capabilities = AnswerRecoveryCapabilities.unsupported;

  final bool supported;

  /// True when the host/server explicitly lacks the capability (old server).
  final bool explicitlyUnsupported;
  final String? errorCode;
  final AnswerRecoveryStatus? status;
  final List<Map<String, Object?>> messages;
  final bool hasSnapshot;
  final bool hasMore;
  final String? activeLeafId;
  final AnswerRecoveryCapabilities capabilities;
}

class AnswerContinueResult {
  const AnswerContinueResult({
    this.accepted = false,
    this.alreadyContinued = false,
    this.unsupported = false,
    this.unconfirmed = false,
    this.replayed = false,
    this.newRequest = false,
    this.mayHaveCost = false,
    this.idempotent = false,
    this.code,
    this.kind,
    this.turnId,
    this.continuedFromTurnId,
    this.requestMessageId,
    this.message,
  });

  const AnswerContinueResult.unsupported({this.code = 'unsupported'})
      : accepted = false,
        alreadyContinued = false,
        unsupported = true,
        unconfirmed = false,
        replayed = false,
        newRequest = false,
        mayHaveCost = false,
        idempotent = false,
        kind = null,
        turnId = null,
        continuedFromTurnId = null,
        requestMessageId = null,
        message = null;

  const AnswerContinueResult.unconfirmed({this.code = 'timeout', this.message})
      : accepted = false,
        alreadyContinued = false,
        unsupported = false,
        unconfirmed = true,
        replayed = false,
        newRequest = false,
        mayHaveCost = false,
        idempotent = false,
        kind = null,
        turnId = null,
        continuedFromTurnId = null,
        requestMessageId = null;

  final bool accepted;
  final bool alreadyContinued;
  final bool unsupported;
  final bool unconfirmed;
  final bool replayed;
  final bool newRequest;
  final bool mayHaveCost;
  final bool idempotent;
  final String? code;
  final String? kind;
  final String? turnId;
  final String? continuedFromTurnId;
  final String? requestMessageId;
  final String? message;

  /// After any of these the page should read the authoritative snapshot; it
  /// must never treat a lost receipt as permission to continue again.
  bool get needsResync => accepted || alreadyContinued || unconfirmed || code == 'continue_conflict';
}

/// Host bridge contract (mirrors verifyChatSend, pinned to sendWorkspace):
/// - recoverChatAnswer: GET /api/threads/<thread>/answer-recovery (or
///   /answer-status when includeSnapshot is false) with sendId/messageId/turnId.
///   Return the server JSON plus "ok": true and "threadId"; on 404/405/501 or an
///   old host return {"ok": false, "unsupported": true, "code": "..."}.
/// - continueChatAnswer: POST /api/threads/<thread>/continue-answer with
///   continueId, confirmCost: true and identifiers. Return server JSON; HTTP
///   4xx/5xx error bodies keep code/turnId/kind/replayed. A transport failure
///   must return code "continue_unconfirmed", never a success.
/// Missing methods throw MissingPluginException and degrade to read-only.
class AnswerRecoveryApi {
  AnswerRecoveryApi._();

  static const String recoverMethod = 'recoverChatAnswer';
  static const String continueMethod = 'continueChatAnswer';
  static final Random _random = Random.secure();

  static String newContinueId() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return 'cont_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }

  static bool _looksUnsupported(Object? raw) {
    if (raw is! Map) return false;
    final code = raw['code'];
    return raw['unsupported'] == true ||
        code == 'answer_recovery_unavailable' ||
        code == 'continue_unsupported' ||
        code == 'not_supported' ||
        code == 'unsupported';
  }

  /// Read-only: authoritative snapshot + answer status. Zero inference.
  static Future<AnswerRecoveryResult> recover({
    required String workspace,
    required String botId,
    required String groupId,
    required String threadId,
    String? sendId,
    String? messageId,
    String? turnId,
    bool includeSnapshot = true,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        recoverMethod,
        {
          'sendWorkspace': workspace,
          'botId': botId,
          'groupId': groupId,
          'threadId': threadId,
          if (sendId != null && sendId.isNotEmpty) 'sendId': sendId,
          if (messageId != null && messageId.isNotEmpty) 'messageId': messageId,
          if (turnId != null && turnId.isNotEmpty) 'turnId': turnId,
          'includeSnapshot': includeSnapshot,
        },
      ).timeout(timeout);
      if (raw == null) return const AnswerRecoveryResult.failed(errorCode: 'empty');
      if (raw['unsupported'] == true || _looksUnsupported(raw)) {
        return AnswerRecoveryResult.unsupported(errorCode: _optionalString(raw['code']) ?? 'unsupported');
      }
      if (raw['ok'] == false) {
        return raw['unsupported'] == true
            ? const AnswerRecoveryResult.unsupported()
            : AnswerRecoveryResult.failed(errorCode: _optionalString(raw['code']) ?? 'failed');
      }
      final rawThread = raw['threadId'];
      if (rawThread != null && rawThread != threadId) {
        return const AnswerRecoveryResult.failed(errorCode: 'thread_mismatch');
      }
      if (raw['verified'] != true) {
        if (_looksUnsupported(raw)) {
          return AnswerRecoveryResult.unsupported(errorCode: _optionalString(raw['code']) ?? 'unsupported');
        }
        return AnswerRecoveryResult.failed(errorCode: _optionalString(raw['code']) ?? 'unverified');
      }
      final capabilities = AnswerRecoveryCapabilities.fromMap(raw['capabilities']);
      final status = AnswerRecoveryStatus.fromMap(raw);
      var messages = const <Map<String, Object?>>[];
      var hasSnapshot = false;
      var hasMore = false;
      String? activeLeafId;
      final snapshot = raw['snapshot'];
      if (snapshot is Map) {
        final rows = snapshot['messages'];
        if (rows is List) {
          hasSnapshot = true;
          messages = [
            for (final row in rows)
              if (row is Map) Map<String, Object?>.from(row),
          ];
        }
        hasMore = snapshot['hasMore'] == true;
        activeLeafId = _optionalString(snapshot['activeLeafId'], max: 200);
      }
      return AnswerRecoveryResult(
        supported: true,
        status: status,
        messages: messages,
        hasSnapshot: hasSnapshot,
        hasMore: hasMore,
        activeLeafId: activeLeafId,
        capabilities: capabilities,
      );
    } on MissingPluginException {
      return const AnswerRecoveryResult.unsupported(errorCode: 'unsupported_host');
    } on PlatformException catch (error) {
      final detail = error.message ?? '';
      if (error.code == 'unsupported' ||
          error.code == 'not_supported' ||
          error.code == 'missing_plugin' ||
          detail.contains('MissingPluginException') ||
          detail.contains('404') ||
          detail.contains('501')) {
        return AnswerRecoveryResult.unsupported(errorCode: error.code);
      }
      return AnswerRecoveryResult.failed(errorCode: error.code);
    } on TimeoutException {
      return const AnswerRecoveryResult.failed(errorCode: 'timeout');
    } catch (_) {
      return const AnswerRecoveryResult.failed(errorCode: 'unavailable');
    }
  }

  /// Explicit, user-confirmed continuation. Always sends confirmCost: true;
  /// callers must show the cost dialog first and reuse the same continueId for
  /// retries of the same answer.
  static Future<AnswerContinueResult> continueAnswer({
    required String workspace,
    required String botId,
    required String groupId,
    required String threadId,
    required String continueId,
    String? sendId,
    String? messageId,
    String? turnId,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        continueMethod,
        {
          'sendWorkspace': workspace,
          'botId': botId,
          'groupId': groupId,
          'threadId': threadId,
          'continueId': continueId,
          'confirmCost': true,
          if (sendId != null && sendId.isNotEmpty) 'sendId': sendId,
          if (messageId != null && messageId.isNotEmpty) 'messageId': messageId,
          if (turnId != null && turnId.isNotEmpty) 'turnId': turnId,
        },
      ).timeout(timeout);
      if (raw == null) return const AnswerContinueResult.unconfirmed(code: 'empty');
      final rawThread = raw['threadId'];
      if (rawThread != null && rawThread != threadId) {
        return const AnswerContinueResult.unconfirmed(code: 'thread_mismatch');
      }
      final code = _optionalString(raw['code'], max: 80);
      if (raw['ok'] == true) {
        final replayed = raw['replayed'] == true;
        return AnswerContinueResult(
          accepted: true,
          replayed: replayed,
          newRequest: raw['newRequest'] is bool ? raw['newRequest'] as bool : !replayed,
          mayHaveCost: raw['mayHaveCost'] == true,
          idempotent: raw['idempotent'] == true,
          code: code,
          kind: _optionalString(raw['kind'], max: 40) ?? 'new_turn',
          turnId: _optionalString(raw['turnId'], max: 200),
          continuedFromTurnId: _optionalString(raw['continuedFromTurnId'], max: 200),
          requestMessageId: _optionalString(raw['requestMessageId'], max: 200),
        );
      }
      if (_looksUnsupported(raw)) {
        return AnswerContinueResult.unsupported(code: code ?? 'continue_unsupported');
      }
      if (code == 'already_continued' || code == 'continue_in_progress') {
        return AnswerContinueResult(
          alreadyContinued: true,
          replayed: true,
          mayHaveCost: raw['mayHaveCost'] == true,
          idempotent: true,
          code: code,
          kind: _optionalString(raw['kind'], max: 40) ?? 'new_turn',
          turnId: _optionalString(raw['turnId'], max: 200),
          continuedFromTurnId: _optionalString(raw['continuedFromTurnId'], max: 200),
          requestMessageId: _optionalString(raw['requestMessageId'], max: 200),
          message: _optionalString(raw['error'], max: 240),
        );
      }
      if (code == 'continue_unconfirmed' || code == 'continue_conflict') {
        return AnswerContinueResult.unconfirmed(code: code, message: _optionalString(raw['error'], max: 240));
      }
      return AnswerContinueResult(
        code: code ?? 'refused',
        message: _optionalString(raw['error'], max: 240),
      );
    } on MissingPluginException {
      return const AnswerContinueResult.unsupported(code: 'unsupported_host');
    } on PlatformException catch (error) {
      final detail = error.message ?? '';
      if (error.code == 'unsupported' ||
          error.code == 'not_supported' ||
          detail.contains('MissingPluginException')) {
        return AnswerContinueResult.unsupported(code: error.code);
      }
      return AnswerContinueResult.unconfirmed(code: error.code, message: error.message);
    } on TimeoutException {
      return const AnswerContinueResult.unconfirmed(code: 'timeout');
    } catch (_) {
      return const AnswerContinueResult.unconfirmed(code: 'transport');
    }
  }
}

class AnswerRecoveryEvent {
  const AnswerRecoveryEvent({
    this.eventId,
    this.type = '',
    this.threadId,
    this.turnId,
    this.itemId,
    this.itemType,
    this.streamKind,
    this.delta = '',
    this.text = '',
    this.toolTitle,
    this.ok,
    this.seq,
  });

  final String? eventId;
  final String type;
  final String? threadId;
  final String? turnId;
  final String? itemId;
  final String? itemType;
  final String? streamKind;
  final String delta;
  final String text;
  final String? toolTitle;
  final bool? ok;
  final int? seq;

  factory AnswerRecoveryEvent.fromFrame(Map<String, Object?> frame) {
    final event = frame['event'];
    if (event is! Map) return const AnswerRecoveryEvent(type: '');
    final map = Map<String, Object?>.from(event);
    final seqRaw = frame['seq'];
    return AnswerRecoveryEvent(
      eventId: _optionalString(map['eventId'], max: 200),
      type: _safeString(map['type'], max: 80),
      threadId: _optionalString(map['threadId'], max: 200),
      turnId: _optionalString(map['turnId'], max: 200),
      itemId: _optionalString(map['itemId'], max: 200),
      itemType: _optionalString(map['itemType'], max: 80),
      streamKind: _optionalString(map['streamKind'], max: 80),
      delta: map['delta'] is String ? map['delta'] as String : '',
      text: map['text'] is String ? map['text'] as String : '',
      toolTitle: _optionalString(map['title'], max: 200),
      ok: map['ok'] is bool ? map['ok'] as bool : null,
      seq: seqRaw is num ? seqRaw.toInt() : null,
    );
  }
}

class _DeltaChunk {
  const _DeltaChunk(this.eventId, this.delta);
  final String? eventId;
  final String delta;
}

class _AnswerRunBuffer {
  _AnswerRunBuffer(this.turnId);

  String turnId;
  String baseText = '';
  bool itemCompleted = false;
  String? itemText;
  final SplayTreeMap<int, _DeltaChunk> sequenced = SplayTreeMap<int, _DeltaChunk>();
  final List<_DeltaChunk> unsequenced = [];
  final Map<String, AnswerToolCard> toolCards = {};
  final Set<String> appliedEventIds = {};
  bool ended = false;
  bool interrupted = false;
  bool stoppedByPerson = false;
  String? finalText;
  String? finalMessageId;
  int? lastSeq;

  String get streamingText {
    if (itemCompleted && itemText != null) return itemText!;
    final buffer = StringBuffer(baseText);
    for (final chunk in sequenced.values) {
      buffer.write(chunk.delta);
    }
    for (final chunk in unsequenced) {
      buffer.write(chunk.delta);
    }
    return buffer.toString();
  }

  String get allText => finalText ?? streamingText;

  void dropApplied(Set<String> applied) {
    appliedEventIds.addAll(applied);
    if (itemCompleted && itemText != null && applied.isNotEmpty) {
      // The snapshot text is authoritative; item.completed text stays as the
      // full item unless the snapshot supplied the same partial.
    }
    sequenced.removeWhere((_, chunk) {
      final id = chunk.eventId;
      return id != null && appliedEventIds.contains(id);
    });
    unsequenced.removeWhere((chunk) {
      final id = chunk.eventId;
      return id != null && appliedEventIds.contains(id);
    });
  }

  void replaceWithSnapshotPartial(String text, {Iterable<String> applied = const [], int? lastSeq}) {
    baseText = text;
    itemCompleted = false;
    itemText = null;
    unsequenced.clear();
    dropApplied(applied.toSet());
    // Keep only chunks not attested as part of the snapshot partial.
    final keep = <int, _DeltaChunk>{};
    for (final entry in sequenced.entries) {
      final id = entry.value.eventId;
      if (id != null && appliedEventIds.contains(id)) continue;
      keep[entry.key] = entry.value;
    }
    sequenced
      ..clear()
      ..addAll(keep);
    if (lastSeq != null) this.lastSeq = lastSeq;
  }
}

/// Merges authoritative snapshots with runtime events by message id and event
/// sequence. Coverage: duplicate chunks (same eventId or same seq), out-of-order
/// chunks (sorted by seq), tool cards, long code blocks and app restart (a new
/// merger reading the authoritative snapshot).
class AnswerStreamMerger {
  AnswerStreamMerger(this.threadId, {this.sendId, this.messageId});

  final String threadId;
  final String? sendId;
  final String? messageId;

  AnswerRecoveryStatus? _status;
  bool _supported = true;
  bool _explicitlyUnsupported = false;
  AnswerRunState _state = AnswerRunState.unknown;
  final List<Map<String, Object?>> _messages = [];
  final Map<String, Map<String, Object?>> _messagesById = {};
  final Map<String, _AnswerRunBuffer> _runs = {};
  String? _activeTurnId;
  String? _finalText;
  String? _finalMessageId;
  String _preserved = '';
  bool _hasRecoveryStatus = false;
  final Set<String> _seenEventIds = {};
  final Queue<String> _seenOrder = Queue<String>();
  final Set<String> _snapshotAppliedIds = {};
  bool _needsResync = false;

  bool get supported => _supported;
  bool get explicitlyUnsupported => _explicitlyUnsupported;
  AnswerRunState get state => _state;
  AnswerRecoveryStatus? get status => _status;
  String? get finalReplyText => _finalText;
  String? get finalReplyMessageId => _finalMessageId;
  String? get currentTurnId => _activeTurnId ?? _status?.runId;
  bool get needsResync => _needsResync;

  List<Map<String, Object?>> get messages => List.unmodifiable([
        for (final row in _messages) Map<String, Object?>.unmodifiable(row),
      ]);

  String get streamingText {
    final run = _activeRun();
    if (_state != AnswerRunState.generating) return '';
    return run?.streamingText ?? '';
  }

  String get preservedText {
    if (_state == AnswerRunState.completed) return '';
    if (_preserved.isNotEmpty) return _preserved;
    return _status?.partialText ?? '';
  }

  List<AnswerToolCard> get toolCards =>
      List.unmodifiable(_activeRun()?.toolCards.values.toList(growable: false) ?? const <AnswerToolCard>[]);

  _AnswerRunBuffer? _activeRun() {
    final turn = _activeTurnId ?? _status?.runId;
    if (turn != null) return _runs[turn] ?? _runs[_activeTurnId];
    if (_runs.isNotEmpty) return _runs[_runs.keys.last];
    return null;
  }

  _AnswerRunBuffer _runFor(String? turnId) {
    final id = (turnId != null && turnId.isNotEmpty)
        ? turnId
        : (_activeTurnId ?? 'current');
    final existing = _runs[id];
    if (existing != null) return existing;
    final created = _AnswerRunBuffer(id);
    _runs[id] = created;
    _activeTurnId = id;
    return created;
  }

  bool _rememberEvent(String? eventId) {
    if (eventId == null || eventId.isEmpty) return true;
    if (!_seenEventIds.add(eventId)) return false;
    _seenOrder.addLast(eventId);
    while (_seenOrder.length > 4096) {
      final old = _seenOrder.removeFirst();
      _seenEventIds.remove(old);
    }
    return true;
  }

  void _replaceMessages(List<Map<String, Object?>> rows) {
    _messages
      ..clear()
      ..addAll(rows.map((row) => Map<String, Object?>.from(row)));
    _messagesById
      ..clear()
      ..addEntries(_messages.map((row) => MapEntry('${row['id'] ?? ''}', row)));
  }

  void _upsertMessage(Map<String, Object?> row) {
    final id = '${row['id'] ?? ''}';
    if (id.isEmpty) return;
    final existingIndex = _messages.indexWhere((item) => '${item['id'] ?? ''}' == id);
    if (existingIndex >= 0) {
      final merged = <String, Object?>{..._messages[existingIndex], ...row};
      _messages[existingIndex] = merged;
      _messagesById[id] = merged;
    } else {
      final copy = Map<String, Object?>.from(row);
      _messages.add(copy);
      _messagesById[id] = copy;
    }
  }

  Map<String, Object?>? _findTargetRequest() {
    if (sendId != null && sendId!.isNotEmpty) {
      for (final row in _messages.reversed) {
        if (row['role'] == 'user' && row['sendId'] == sendId) return row;
      }
    }
    if (messageId != null && messageId!.isNotEmpty) {
      for (final row in _messages) {
        if (row['id'] == messageId) return row;
      }
    }
    for (final row in _messages.reversed) {
      if (row['role'] == 'user' &&
          row['kind'] == 'text' &&
          (row['text'] is String) &&
          '${row['text']}'.trim().isNotEmpty) {
        return row;
      }
    }
    return null;
  }

  /// Applies the authoritative recovery response. A completed answer fills the
  /// final reply; a generating answer installs the snapshot partial and lets
  /// later events continue from it; interrupted/stopped answers keep partial text.
  void applyResult(AnswerRecoveryResult result) {
    if (!result.supported) {
      _supported = false;
      _explicitlyUnsupported = result.explicitlyUnsupported;
      return;
    }
    _supported = true;
    _explicitlyUnsupported = false;
    _needsResync = false;
    final status = result.status;
    if (result.hasSnapshot) {
      _replaceMessages(result.messages);
    }
    if (status == null) return;
    _status = status;
    _hasRecoveryStatus = true;
    _snapshotAppliedIds
      ..clear()
      ..addAll(status.appliedEventIds);
    final run = _runFor(status.runId);
    for (final id in status.appliedEventIds) {
      run.appliedEventIds.add(id);
    }
    for (final card in status.toolCards) {
      run.toolCards[card.itemId] = card;
    }
    switch (status.state) {
      case AnswerRunState.completed:
        _state = AnswerRunState.completed;
        run.ended = true;
        _preserved = '';
        var text = status.replyText;
        String? replyId = status.replyMessageId;
        if (replyId != null && (text == null || text.isEmpty)) {
          final row = _messagesById[replyId];
          if (row != null && row['text'] is String) text = row['text'] as String;
        }
        if ((replyId == null || replyId.isEmpty) && text != null) {
          // Snapshot messages may carry the terminal row; find it by request/turn.
          for (final row in _messages.reversed) {
            if (row['role'] == 'bot' &&
                row['kind'] == 'text' &&
                row['turnSucceeded'] == true &&
                (status.runId == null || row['turnId'] == status.runId) &&
                (status.requestMessageId == null || row['requestMessageId'] == status.requestMessageId)) {
              replyId = _optionalString(row['id'], max: 200);
              text = row['text'] is String ? row['text'] as String : text;
              break;
            }
          }
        }
        if (text != null && text.isNotEmpty) {
          _finalText = text;
          _finalMessageId = replyId;
          run.finalText = text;
          run.finalMessageId = replyId;
          if (replyId != null && replyId.isNotEmpty) {
            _upsertMessage({
              'id': replyId,
              'role': 'bot',
              'kind': 'text',
              'text': text,
              if (status.runId != null) 'turnId': status.runId,
              if (status.requestMessageId != null) 'requestMessageId': status.requestMessageId,
              'turnTerminal': true,
              'turnSucceeded': true,
            });
          }
        }
        break;
      case AnswerRunState.generating:
        _state = AnswerRunState.generating;
        run.ended = false;
        run.interrupted = false;
        run.replaceWithSnapshotPartial(status.partialText, applied: status.appliedEventIds);
        _preserved = run.streamingText;
        break;
      case AnswerRunState.interrupted:
        _state = AnswerRunState.interrupted;
        run.ended = true;
        run.interrupted = true;
        run.replaceWithSnapshotPartial(status.partialText, applied: status.appliedEventIds);
        _preserved = run.streamingText;
        break;
      case AnswerRunState.stopped:
        _state = AnswerRunState.stopped;
        run.ended = true;
        run.stoppedByPerson = true;
        run.replaceWithSnapshotPartial(status.partialText, applied: status.appliedEventIds);
        _preserved = run.streamingText;
        break;
      case AnswerRunState.unknown:
        _state = AnswerRunState.unknown;
        if (status.partialText.isNotEmpty) {
          run.replaceWithSnapshotPartial(status.partialText, applied: status.appliedEventIds);
          _preserved = run.streamingText;
        }
        break;
    }
  }

  /// Read-only local snapshot fallback (getChatSnapshot). Fills the final
  /// reply when the transcript already has one; never starts inference.
  void applyLocalSnapshot(List<Map<String, Object?>> rows, {bool busy = false}) {
    final before = _state;
    _replaceMessages(rows);
    if (_hasRecoveryStatus && before != AnswerRunState.unknown) return;
    final request = _findTargetRequest();
    if (request == null) return;
    final requestId = _optionalString(request['id'], max: 200);
    Map<String, Object?>? terminal;
    for (final row in _messages.reversed) {
      if (row['role'] != 'bot' || row['kind'] != 'text') continue;
      if (row['turnSucceeded'] != true) continue;
      if (requestId != null && row['requestMessageId'] == requestId) {
        terminal = row;
        break;
      }
      if (row['requestMessageId'] == null && row['at'] is num && request['at'] is num && (row['turnId'] == null || !_messages.any((m) => m['requestMessageId'] == requestId))) {
        terminal = row;
        break;
      }
    }
    if (terminal != null) {
      _state = AnswerRunState.completed;
      _finalText = terminal['text'] is String ? terminal['text'] as String : '';
      _finalMessageId = _optionalString(terminal['id'], max: 200);
      _preserved = '';
      return;
    }
    if (busy) {
      _state = AnswerRunState.generating;
    }
  }

  /// Consumes one runtime frame/event. Returns true when visible state changed.
  bool consumeEvent(AnswerRecoveryEvent event) {
    if (event.threadId != null && event.threadId!.isNotEmpty && event.threadId != threadId) return false;
    if (event.type.isEmpty) return false;
    if (!_rememberEvent(event.eventId)) return false;
    if (event.eventId != null && _snapshotAppliedIds.contains(event.eventId)) return false;
    switch (event.type) {
      case 'turn.started':
        final run = _AnswerRunBuffer(event.turnId ?? event.eventId ?? 'current');
        _runs[run.turnId] = run;
        _activeTurnId = run.turnId;
        if (_state == AnswerRunState.completed || _state == AnswerRunState.interrupted || _state == AnswerRunState.unknown) {
          _state = AnswerRunState.generating;
        }
        _preserved = '';
        return true;
      case 'content.delta':
        if (event.streamKind != 'assistant_text' || event.delta.isEmpty) return false;
        final run = _runFor(event.turnId);
        if (run.stoppedByPerson) return false;
        if (_state == AnswerRunState.completed || _state == AnswerRunState.stopped) return false;
        if (run.itemCompleted) {
          // A new assistant item after tool work starts a fresh streamed item.
          run.itemCompleted = false;
          run.itemText = null;
          run.baseText = '';
          run.sequenced.clear();
          run.unsequenced.clear();
        }
        final seq = event.seq;
        if (seq != null) {
          if (run.sequenced.containsKey(seq)) return false;
          run.sequenced[seq] = _DeltaChunk(event.eventId, event.delta);
          run.lastSeq = seq;
        } else {
          final duplicate = event.eventId != null && run.unsequenced.any((chunk) => chunk.eventId == event.eventId);
          if (duplicate) return false;
          run.unsequenced.add(_DeltaChunk(event.eventId, event.delta));
        }
        if (_state != AnswerRunState.interrupted && _state != AnswerRunState.stopped) {
          _state = AnswerRunState.generating;
        }
        _preserved = run.streamingText;
        return true;
      case 'item.completed':
        if (event.itemType == 'assistant_text') {
          final run = _runFor(event.turnId);
          run.itemCompleted = true;
          run.itemText = event.text;
          run.baseText = '';
          run.sequenced.clear();
          run.unsequenced.clear();
          if (_state != AnswerRunState.stopped) {
            _state = run.ended ? _state : AnswerRunState.generating;
          }
          _preserved = run.streamingText;
          return true;
        }
        if (event.itemType == 'tool') {
          final run = _runFor(event.turnId);
          final itemId = event.itemId ?? event.eventId ?? 'tool';
          final existing = run.toolCards[itemId];
          run.toolCards[itemId] = AnswerToolCard(
            itemId: itemId,
            name: existing?.name ?? 'tool',
            status: event.ok == true ? 'done' : 'failed',
          );
          return true;
        }
        return false;
      case 'item.started':
        if (event.itemType != 'tool') return false;
        final run = _runFor(event.turnId);
        final itemId = event.itemId ?? event.eventId ?? 'tool';
        run.toolCards[itemId] = AnswerToolCard(
          itemId: itemId,
          name: event.toolTitle ?? 'tool',
          status: 'running',
        );
        return true;
      case 'turn.completed':
        final run = _runFor(event.turnId);
        run.ended = true;
        if (event.ok == true) {
          final text = run.itemCompleted && run.itemText != null
              ? run.itemText!
              : run.streamingText;
          run.finalText = text;
          _finalText = text;
          _finalMessageId = run.finalMessageId;
          _state = AnswerRunState.completed;
          _preserved = '';
        } else {
          run.interrupted = true;
          if (_state != AnswerRunState.stopped) _state = AnswerRunState.interrupted;
          _preserved = run.streamingText.isNotEmpty ? run.streamingText : _preserved;
        }
        return true;
      case 'runtime.error':
        final run = _runFor(event.turnId);
        if (_state == AnswerRunState.stopped || run.stoppedByPerson) return false;
        run.ended = true;
        run.interrupted = true;
        _state = AnswerRunState.interrupted;
        _preserved = run.streamingText.isNotEmpty ? run.streamingText : _preserved;
        return true;
      case 'session.exited':
        final run = _runFor(event.turnId);
        if (run.ended) return false;
        run.ended = true;
        run.interrupted = true;
        if (_state != AnswerRunState.stopped && _state != AnswerRunState.completed) {
          _state = AnswerRunState.interrupted;
          _preserved = run.streamingText.isNotEmpty ? run.streamingText : _preserved;
        }
        return true;
      default:
        return false;
    }
  }

  void upsertMessage(Map<String, Object?> row) {
    if (_hasRecoveryStatus) return;
    _upsertMessage(row);
  }

  void markNeedsResync() {
    _needsResync = true;
  }
}

class AnswerRecoveryCard extends StatelessWidget {
  const AnswerRecoveryCard({
    super.key,
    required this.state,
    required this.supported,
    required this.canContinue,
    required this.resyncing,
    required this.continuing,
    required this.onResync,
    required this.onKeep,
    this.onContinue,
    this.onViewConversation,
    this.capabilities = AnswerRecoveryCapabilities.unsupported,
    this.notice,
  });

  final AnswerRunState state;
  final bool supported;
  final bool canContinue;
  final bool resyncing;
  final bool continuing;
  final VoidCallback onResync;
  final VoidCallback onKeep;
  final VoidCallback? onContinue;
  final VoidCallback? onViewConversation;
  final AnswerRecoveryCapabilities capabilities;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chinese = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    String t(String en, String zh) => chinese ? zh : en;
    final busy = resyncing || continuing;
    final showContinue = supported && state == AnswerRunState.interrupted && canContinue && capabilities.canOfferContinue && onContinue != null;
    final String title;
    final String detail;
    final IconData icon;
    if (!supported) {
      icon = Icons.cloud_off_outlined;
      title = t('This server cannot verify the answer', '当前服务端无法核对回答');
      detail = t('Only re-syncing and viewing the conversation are available.',
          '仅支持重新同步和查看会话。');
    } else {
      switch (state) {
        case AnswerRunState.generating:
          icon = Icons.sync_outlined;
          title = t('Still generating', '仍在生成');
          detail = t('Re-sync to read the latest snapshot and keep following this run.',
              '重新同步可读取最新快照并继续接收本轮内容。');
          break;
        case AnswerRunState.completed:
          icon = Icons.check_circle_outline;
          title = t('Answer complete', '回答已完成');
          detail = t('The final reply was filled in from the conversation snapshot.',
              '已从会话快照补齐最终回复。');
          break;
        case AnswerRunState.interrupted:
          icon = Icons.error_outline;
          title = t('Answer interrupted', '回答已中断');
          detail = showContinue
              ? t('The text received so far is kept. Continuing starts a new request and may use credits.',
                  '已收到的文字会保留。继续会新发一次请求，可能产生费用。')
              : t('The text received so far is kept. Safe continue is unavailable, so recovery is read-only.',
                  '已收到的文字会保留。当前不支持安全继续，仅可只读恢复。');
          break;
        case AnswerRunState.stopped:
          icon = Icons.stop_circle_outlined;
          title = t('You stopped this answer', '你已停止这条回答');
          detail = t('Stopped answers never resume on their own. The received text is kept.',
              '主动停止的回答不会自动恢复，已收到的文字会保留。');
          break;
        case AnswerRunState.unknown:
          icon = Icons.help_outline;
          title = t('Answer status unknown', '回答状态未知');
          detail = t('The server has no clear record for this answer. Re-sync or view the conversation.',
              '服务端没有这条回答的明确记录，可重新同步或查看会话。');
          break;
      }
    }
    final buttons = <Widget>[];
    if (!supported) {
      buttons.add(OutlinedButton(
        key: const ValueKey('answer-recovery-resync'),
        onPressed: busy ? null : onResync,
        child: Text(resyncing ? t('Re-syncing…', '正在重新同步…') : t('Re-sync', '重新同步')),
      ));
      if (onViewConversation != null) {
        buttons.add(TextButton(
          key: const ValueKey('answer-recovery-view'),
          onPressed: busy ? null : onViewConversation,
          child: Text(t('View conversation', '查看会话')),
        ));
      }
    } else {
      buttons.add(OutlinedButton(
        key: const ValueKey('answer-recovery-resync'),
        onPressed: busy ? null : onResync,
        child: Text(resyncing ? t('Re-syncing…', '正在重新同步…') : t('Re-sync', '重新同步')),
      ));
      if (showContinue) {
        buttons.add(FilledButton.tonal(
          key: const ValueKey('answer-recovery-continue'),
          onPressed: busy ? null : onContinue,
          child: Text(continuing ? t('Continuing…', '正在继续…') : t('Continue from here', '从这里继续')),
        ));
      }
      if (state == AnswerRunState.unknown && onViewConversation != null) {
        buttons.add(TextButton(
          key: const ValueKey('answer-recovery-view'),
          onPressed: busy ? null : onViewConversation,
          child: Text(t('View conversation', '查看会话')),
        ));
      }
      if (state != AnswerRunState.completed) {
        buttons.add(TextButton(
          key: const ValueKey('answer-recovery-keep'),
          onPressed: busy ? null : onKeep,
          child: Text(t('Keep as is', '保留现状')),
        ));
      } else if (onViewConversation != null) {
        buttons.add(TextButton(
          key: const ValueKey('answer-recovery-view'),
          onPressed: busy ? null : onViewConversation,
          child: Text(t('View conversation', '查看会话')),
        ));
      }
    }
    final accent = state == AnswerRunState.stopped && supported
        ? scheme.onSurfaceVariant
        : supported
            ? scheme.primary
            : scheme.onSurfaceVariant;
    return Semantics(
      container: true,
      liveRegion: false,
      label: title,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Card(
              key: const ValueKey('answer-recovery-card'),
              margin: EdgeInsets.zero,
              color: scheme.surfaceContainerHigh,
              shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: AppIcon(icon, size: 18, color: accent, semanticLabel: title),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            title,
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(detail, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    if (notice != null && notice!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(notice!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: accent)),
                    ],
                    if (buttons.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: buttons),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Explicit confirmation before a continuation that issues a new request and
/// may cost money. Returns true only on a deliberate confirm tap.
Future<bool> showContinueAnswerConfirmDialog(BuildContext context) async {
  final chinese = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
  String t(String en, String zh) => chinese ? zh : en;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(t('Continue from here?', '从这里继续？')),
      content: Text(
        t(
          'This starts a new request in this conversation and may use model credits. It continues the interrupted answer instead of replaying the old message. If no reply arrives, re-sync before trying again.',
          '这会在当前会话中新发一次请求，可能产生模型费用。它会继续这条被中断的回答，而不是重放旧消息。若没有收到结果，请先重新同步，不要重复点击。',
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('answer-continue-cancel'),
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(t('Cancel', '取消')),
        ),
        FilledButton(
          key: const ValueKey('answer-continue-confirm'),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(t('Continue', '继续')),
        ),
      ],
    ),
  );
  return confirmed == true;
}
