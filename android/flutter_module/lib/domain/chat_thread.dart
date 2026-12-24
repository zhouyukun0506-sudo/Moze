import 'value_coercion.dart';

class ChatThread {
  static const _knownKeys = {
    'threadId', 'id', 'botId', 'groupId', 'title', 'pinned', 'archived',
    'createdAtMs', 'createdAt', 'updatedAtMs', 'updatedAt',
  };

  const ChatThread({
    required this.threadId,
    this.botId,
    this.groupId,
    this.title = '',
    this.pinned = false,
    this.archived = false,
    this.createdAtMs,
    this.updatedAtMs,
    this.extra = const {},
  });

  factory ChatThread.fromMap(Object? raw) {
    final map = domainMap(raw);
    return ChatThread(
      threadId: domainString(map['threadId'] ?? map['id']).trim(),
      botId: domainNullableString(map['botId']),
      groupId: domainNullableString(map['groupId']),
      title: domainString(map['title']),
      pinned: domainBool(map['pinned']),
      archived: domainBool(map['archived']),
      createdAtMs: domainInt(map['createdAtMs'] ?? map['createdAt']),
      updatedAtMs: domainInt(map['updatedAtMs'] ?? map['updatedAt']),
      extra: domainExtra(map, _knownKeys),
    );
  }

  final String threadId;
  final String? botId;
  final String? groupId;
  final String title;
  final bool pinned;
  final bool archived;
  final int? createdAtMs;
  final int? updatedAtMs;
  final Map<String, Object?> extra;

  ChatThread copyWith({
    String? threadId,
    String? botId,
    String? groupId,
    String? title,
    bool? pinned,
    bool? archived,
    int? createdAtMs,
    int? updatedAtMs,
    Map<String, Object?>? extra,
  }) {
    return ChatThread(
      threadId: threadId ?? this.threadId,
      botId: botId ?? this.botId,
      groupId: groupId ?? this.groupId,
      title: title ?? this.title,
      pinned: pinned ?? this.pinned,
      archived: archived ?? this.archived,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      extra: extra ?? this.extra,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        ...extra,
        'threadId': threadId,
        if (botId != null) 'botId': botId,
        if (groupId != null) 'groupId': groupId,
        'title': title,
        if (pinned) 'pinned': pinned,
        if (archived) 'archived': archived,
        if (createdAtMs != null) 'createdAtMs': createdAtMs,
        if (updatedAtMs != null) 'updatedAtMs': updatedAtMs,
      };

  @override
  bool operator ==(Object other) =>
      other is ChatThread &&
      other.threadId == threadId &&
      other.botId == botId &&
      other.groupId == groupId &&
      other.title == title &&
      other.pinned == pinned &&
      other.archived == archived &&
      other.createdAtMs == createdAtMs &&
      other.updatedAtMs == updatedAtMs &&
      domainDeepEquals(other.extra, extra);

  @override
  int get hashCode =>
      Object.hash(threadId, botId, groupId, title, pinned, archived, createdAtMs, updatedAtMs);
}
