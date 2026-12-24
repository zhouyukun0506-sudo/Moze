import 'value_coercion.dart';

/// Immutable chat transcript message. Tolerant of missing/mistyped bridge keys
/// and preserves unknown fields for lossless round-trips at bridge boundaries.
class ChatMessage {
  static const _knownKeys = {
    'id', 'messageId', 'role', 'kind', 'text', 'content', 'threadId', 'botId',
    'turnId', 'runId', 'requestMessageId', 'turnTerminal', 'turnSucceeded',
    'requestPending', 'createdAtMs', 'createdAt', 'attachments', 'extra',
  };

  const ChatMessage({
    required this.id,
    this.role = 'bot',
    this.kind = 'text',
    this.text = '',
    this.threadId,
    this.botId,
    this.turnId,
    this.requestMessageId,
    this.turnTerminal = false,
    this.turnSucceeded,
    this.requestPending = false,
    this.createdAtMs,
    this.attachments = const [],
    this.extra = const {},
  });

  factory ChatMessage.fromMap(Object? raw) {
    final map = domainMap(raw);
    final attachmentsRaw = map['attachments'];
    return ChatMessage(
      id: domainString(map['id'] ?? map['messageId']).trim(),
      role: domainString(map['role'], 'bot'),
      kind: domainString(map['kind'], 'text'),
      text: domainString(map['text'] ?? map['content']),
      threadId: domainNullableString(map['threadId']),
      botId: domainNullableString(map['botId']),
      turnId: domainNullableString(map['turnId'] ?? map['runId']),
      requestMessageId: domainNullableString(map['requestMessageId']),
      turnTerminal: domainBool(map['turnTerminal']),
      turnSucceeded: map['turnSucceeded'] == null
          ? null
          : domainBool(map['turnSucceeded']),
      requestPending: domainBool(map['requestPending']),
      createdAtMs: domainInt(map['createdAtMs'] ?? map['createdAt']),
      attachments: domainMapList(attachmentsRaw is List ? attachmentsRaw : null),
      extra: domainExtra(map, _knownKeys),
    );
  }

  final String id;
  final String role;
  final String kind;
  final String text;
  final String? threadId;
  final String? botId;
  final String? turnId;
  final String? requestMessageId;
  final bool turnTerminal;
  final bool? turnSucceeded;
  final bool requestPending;
  final int? createdAtMs;
  final List<Map<String, Object?>> attachments;
  final Map<String, Object?> extra;

  bool get isUser => role == 'user';
  bool get isFailed => turnSucceeded == false;

  ChatMessage copyWith({
    String? id,
    String? role,
    String? kind,
    String? text,
    String? threadId,
    String? botId,
    String? turnId,
    String? requestMessageId,
    bool? turnTerminal,
    Object? turnSucceeded = _sentinel,
    bool? requestPending,
    int? createdAtMs,
    List<Map<String, Object?>>? attachments,
    Map<String, Object?>? extra,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      role: role ?? this.role,
      kind: kind ?? this.kind,
      text: text ?? this.text,
      threadId: threadId ?? this.threadId,
      botId: botId ?? this.botId,
      turnId: turnId ?? this.turnId,
      requestMessageId: requestMessageId ?? this.requestMessageId,
      turnTerminal: turnTerminal ?? this.turnTerminal,
      turnSucceeded: identical(turnSucceeded, _sentinel)
          ? this.turnSucceeded
          : turnSucceeded as bool?,
      requestPending: requestPending ?? this.requestPending,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      attachments: attachments ?? this.attachments,
      extra: extra ?? this.extra,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        ...extra,
        'id': id,
        'role': role,
        'kind': kind,
        'text': text,
        if (threadId != null) 'threadId': threadId,
        if (botId != null) 'botId': botId,
        if (turnId != null) 'turnId': turnId,
        if (requestMessageId != null) 'requestMessageId': requestMessageId,
        'turnTerminal': turnTerminal,
        if (turnSucceeded != null) 'turnSucceeded': turnSucceeded,
        if (requestPending) 'requestPending': true,
        if (createdAtMs != null) 'createdAtMs': createdAtMs,
        if (attachments.isNotEmpty) 'attachments': attachments,
      };

  @override
  bool operator ==(Object other) =>
      other is ChatMessage &&
      other.id == id &&
      other.role == role &&
      other.kind == kind &&
      other.text == text &&
      other.threadId == threadId &&
      other.botId == botId &&
      other.turnId == turnId &&
      other.requestMessageId == requestMessageId &&
      other.turnTerminal == turnTerminal &&
      other.turnSucceeded == turnSucceeded &&
      other.requestPending == requestPending &&
      other.createdAtMs == createdAtMs &&
      domainDeepEquals(other.attachments, attachments) &&
      domainDeepEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(
        id, role, kind, text, threadId, botId, turnId, requestMessageId,
        turnTerminal, turnSucceeded, requestPending, createdAtMs,
      );

  @override
  String toString() => 'ChatMessage(id: $id, role: $role, kind: $kind)';
}

const Object _sentinel = Object();
