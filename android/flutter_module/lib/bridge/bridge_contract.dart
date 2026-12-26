/// Self-contained bridge contract validation (805 scope item 2.4).
///
/// Mirrors `lib/bridge/contract/*.json` and the guards in
/// `android/macos_host/macos/Runner/MozeFrontendBridge.swift`.
/// Pure Dart so unit and contract tests can run without a device channel.
library;

/// Structured contract failure surfaced before dispatching a platform call.
class BridgeContractError implements Exception {
  const BridgeContractError(this.code, this.message, {this.field});

  final String code;
  final String message;
  final String? field;

  Map<String, Object?> toMap() => <String, Object?>{
        'ok': false,
        'code': code,
        'error': message,
        if (field != null) 'field': field,
      };

  @override
  String toString() =>
      'BridgeContractError($code${field == null ? '' : ', $field'}: $message)';
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

void _checkAllowedKeys(
    String method, Map<String, Object?> args, Set<String> allowed) {
  for (final key in args.keys) {
    if (!allowed.contains(key)) {
      throw BridgeContractError(
          'unexpected_field', '$method does not accept field "$key".',
          field: key);
    }
  }
}

void _checkOptionalStringType(String method, Map<String, Object?> args, String key) {
  if (args.containsKey(key) && args[key] != null && args[key] is! String) {
    throw BridgeContractError(
        'invalid_field_type', '$method.$key must be a string.', field: key);
  }
}

void _checkTarget(String method, Map<String, Object?> args, {bool xor = false}) {
  final bot = _nonEmptyString(args['botId']);
  final group = _nonEmptyString(args['groupId']);
  if (args['botId'] != null && args['botId'] is! String) {
    throw BridgeContractError(
        'invalid_field_type', '$method.botId must be a string.', field: 'botId');
  }
  if (args['groupId'] != null && args['groupId'] is! String) {
    throw BridgeContractError('invalid_field_type', '$method.groupId must be a string.',
        field: 'groupId');
  }
  if (xor) {
    if ((bot == null) == (group == null)) {
      throw BridgeContractError('invalid_target',
          '$method requires exactly one non-empty botId or groupId.');
    }
  } else if (bot == null && group == null) {
    throw BridgeContractError('invalid_target',
        '$method requires a non-empty botId or groupId.');
  }
}

/// Validates `chatThreadAction` (fork, delete, rename, pin, archive, export, incognito).
/// Throws [BridgeContractError] instead of forwarding an invalid payload.
void validateChatThreadAction(Map<String, Object?> args) {
  _checkAllowedKeys('chatThreadAction', args, const <String>{
    'action', 'threadId', 'botId', 'groupId', 'messageId', 'branchLeafId',
    'latest', 'title', 'pinned', 'clientRequestId', 'incognito',
  });
  final action = args['action'];
  if (action is! String ||
      !const <String>{
        'rename', 'pin', 'archive', 'unarchive', 'delete', 'fork', 'export',
        'incognito',
      }.contains(action)) {
    throw BridgeContractError(
        'invalid_action', 'chatThreadAction.action is unsupported.', field: 'action');
  }
  final threadId = _nonEmptyString(args['threadId']);
  if (threadId == null) {
    throw BridgeContractError('invalid_thread_id',
        'chatThreadAction.threadId must be a non-empty string.',
        field: 'threadId');
  }
  _checkTarget('chatThreadAction', args);
  if (action == 'incognito') {
    final group = _nonEmptyString(args['groupId']);
    if (group != null) {
      throw BridgeContractError('incognito_group_unsupported',
          'Group conversations do not support incognito mode.',
          field: 'groupId');
    }
    final inc = args['incognito'];
    if (inc != null && inc is! bool && inc is! Map) {
      throw BridgeContractError('invalid_incognito',
          'chatThreadAction.incognito must be null, a boolean, or an options object.',
          field: 'incognito');
    }
    if (inc is Map) {
      final ttl = inc['ttlMs'];
      if (ttl != null && (ttl is! int || ttl <= 0)) {
        throw BridgeContractError('invalid_incognito_ttl',
            'chatThreadAction.incognito.ttlMs must be a positive integer.',
            field: 'incognito.ttlMs');
      }
      final localOnly = inc['localOnly'];
      if (localOnly != null && localOnly is! bool) {
        throw BridgeContractError('invalid_incognito_local_only',
            'chatThreadAction.incognito.localOnly must be a boolean.',
            field: 'incognito.localOnly');
      }
    }
  }
  for (final key in const [
    'messageId', 'branchLeafId', 'title', 'clientRequestId'
  ]) {
    _checkOptionalStringType('chatThreadAction', args, key);
  }
  if (args['latest'] != null && args['latest'] is! bool) {
    throw BridgeContractError('invalid_field_type',
        'chatThreadAction.latest must be a boolean.', field: 'latest');
  }
  if (args['pinned'] != null && args['pinned'] is! bool) {
    throw BridgeContractError('invalid_field_type',
        'chatThreadAction.pinned must be a boolean.', field: 'pinned');
  }
  for (final key in const ['messageId', 'branchLeafId', 'clientRequestId']) {
    final value = args[key];
    if (value is String && value.isNotEmpty && value.trim().isEmpty) {
      throw BridgeContractError('invalid_field',
          'chatThreadAction.$key cannot be whitespace only.', field: key);
    }
  }
  if (action == 'fork') {
    final messageId = _nonEmptyString(args['messageId']);
    final branchLeafId = _nonEmptyString(args['branchLeafId']);
    if (messageId == null && args['latest'] == false) {
      throw BridgeContractError('invalid_fork_target',
          'fork requires messageId or latest=true.', field: 'messageId');
    }
    // ISS-02 (0.8.1): originTid (threadId) was sent as branchLeafId/messageId.
    if (messageId == threadId) {
      throw BridgeContractError(
          'invalid_fork_target',
          'fork messageId must be a message id, not the threadId (ISS-02).',
          field: 'messageId');
    }
    if (branchLeafId == threadId) {
      throw BridgeContractError(
          'invalid_fork_target',
          'fork branchLeafId must be a message id, not the threadId (ISS-02).',
          field: 'branchLeafId');
    }
  }
}

/// Builds a validated `chatThreadAction` fork payload for a specific message.
Map<String, Object?> buildForkThreadAction({
  String botId = '',
  String groupId = '',
  required String threadId,
  String? messageId,
  String? branchLeafId,
  bool latest = false,
  String? title,
  String? clientRequestId,
}) {
  final payload = <String, Object?>{
    'action': 'fork',
    'botId': botId,
    'groupId': groupId,
    'threadId': threadId,
    if (messageId != null && messageId.trim().isNotEmpty)
      'messageId': messageId.trim()
    else
      'latest': true,
    if (branchLeafId != null && branchLeafId.trim().isNotEmpty)
      'branchLeafId': branchLeafId.trim(),
    if (title != null && title.trim().isNotEmpty) 'title': title,
    if (clientRequestId != null && clientRequestId.isNotEmpty)
      'clientRequestId': clientRequestId,
  };
  if (latest && (messageId == null || messageId.trim().isEmpty)) {
    payload['latest'] = true;
  }
  validateChatThreadAction(payload);
  return payload;
}

/// Validates `sendChatMessage` matching Swift `sendChatMessage` guards.
void validateSendChatMessage(Map<String, Object?> args) {
  _checkAllowedKeys('sendChatMessage', args, const <String>{
    'sendWorkspace', 'botId', 'groupId', 'threadId', 'sendId', 'text', 'goal',
    'replyToId', 'followUp',
  });
  if (args['sendWorkspace'] != 'local') {
    throw BridgeContractError('invalid_workspace',
        'sendChatMessage.sendWorkspace must be "local".', field: 'sendWorkspace');
  }
  _checkTarget('sendChatMessage', args, xor: true);
  final threadId = _nonEmptyString(args['threadId']);
  if (threadId == null) {
    throw BridgeContractError('invalid_thread_id',
        'sendChatMessage.threadId must be a non-empty string.',
        field: 'threadId');
  }
  final sendId = args['sendId'];
  if (sendId is! String || sendId.length < 16 || sendId.length > 80) {
    throw BridgeContractError('invalid_send_id',
        'sendChatMessage.sendId must be 16..80 characters.', field: 'sendId');
  }
  final text = args['text'];
  if (text is! String || text.trim().isEmpty) {
    throw BridgeContractError('invalid_text',
        'sendChatMessage.text must be non-empty text.', field: 'text');
  }
  if (args['goal'] != null && args['goal'] is! bool) {
    throw BridgeContractError('invalid_field_type',
        'sendChatMessage.goal must be a boolean.', field: 'goal');
  }
  _checkOptionalStringType('sendChatMessage', args, 'replyToId');
  if (args.containsKey('followUp') && args['followUp'] != null) {
    final group = _nonEmptyString(args['groupId']);
    final followUp = args['followUp'];
    if (group != null || args['goal'] == true || followUp is! String ||
        !const <String>['queue', 'steer'].contains(followUp)) {
      throw BridgeContractError('invalid_follow_up',
          'followUp must be queue/steer on a local non-goal bot chat.',
          field: 'followUp');
    }
  }
}

/// Validates `stopChat` matching Swift `stopChat` guards.
void validateStopChat(Map<String, Object?> args) {
  _checkAllowedKeys('stopChat', args,
      const <String>{'botId', 'groupId', 'threadId'});
  _checkTarget('stopChat', args);
  if (_nonEmptyString(args['threadId']) == null) {
    throw BridgeContractError('invalid_thread_id',
        'stopChat.threadId must be a non-empty string.', field: 'threadId');
  }
}

/// Validates `steerQueuedChatMessage` matching Swift guards.
void validateSteerQueuedChatMessage(Map<String, Object?> args) {
  _checkAllowedKeys('steerQueuedChatMessage', args, const <String>{
    'sendWorkspace', 'botId', 'groupId', 'threadId', 'queueId',
  });
  if (args['sendWorkspace'] != 'local' ||
      _nonEmptyString(args['botId']) != null) {
    throw BridgeContractError('invalid_target',
        'steerQueuedChatMessage only supports local group queues.');
  }
  for (final key in const ['groupId', 'threadId', 'queueId']) {
    if (_nonEmptyString(args[key]) == null) {
      throw BridgeContractError('invalid_field',
          'steerQueuedChatMessage.$key must be a non-empty string.', field: key);
    }
  }
}

/// Translates validated bridge arguments into the exact HTTP request that
/// `MozeFrontendBridge.swift` issues against the local OpenMausBot server.
Map<String, Object?> bridgeHttpPlan(
    String method, Map<String, Object?> args) {
  switch (method) {
    case 'chatThreadAction':
      validateChatThreadAction(args);
      final action = args['action'] as String;
      final group = _nonEmptyString(args['groupId']);
      final ownerPath = group != null
          ? '/api/groups/${Uri.encodeComponent(group)}'
          : '/api/bots/${Uri.encodeComponent(_nonEmptyString(args['botId'])!)}';
      final thread = Uri.encodeComponent(_nonEmptyString(args['threadId'])!);
      if (action == 'delete') {
        return <String, Object?>{
          'method': 'DELETE',
          'path': '$ownerPath/tasks/$thread',
        };
      }
      if (action == 'fork') {
        final messageId = _nonEmptyString(args['messageId']);
        final body = <String, Object?>{
          if (messageId != null) 'messageId': messageId else 'latest': true,
          if (_nonEmptyString(args['branchLeafId']) != null)
            'branchLeafId': _nonEmptyString(args['branchLeafId']),
          if (_nonEmptyString(args['title']) != null)
            'title': _nonEmptyString(args['title']),
          if (_nonEmptyString(args['clientRequestId']) != null)
            'clientRequestId': _nonEmptyString(args['clientRequestId']),
        };
        return <String, Object?>{
          'method': 'POST',
          'path': '$ownerPath/tasks/$thread/forks',
          'body': body,
        };
      }
      throw BridgeContractError('unsupported_http_plan',
          'bridgeHttpPlan covers fork/delete, not "$action".');
    case 'sendChatMessage':
      validateSendChatMessage(args);
      final group = _nonEmptyString(args['groupId']);
      final bot = _nonEmptyString(args['botId']);
      final path = group != null
          ? '/api/groups/${Uri.encodeComponent(group)}/messages'
          : '/api/bots/${Uri.encodeComponent(bot!)}/messages';
      final body = <String, Object?>{
        'threadId': _nonEmptyString(args['threadId']),
        'text': args['text'],
        'sendId': args['sendId'],
        'mode': args['goal'] == true ? 'goal' : 'chat',
        if (_nonEmptyString(args['replyToId']) != null)
          'replyToId': _nonEmptyString(args['replyToId']),
        if (args['followUp'] != null) 'followUp': args['followUp'],
      };
      return <String, Object?>{
        'method': 'POST',
        'path': path,
        'body': body,
      };
    case 'stopChat':
      validateStopChat(args);
      final group = _nonEmptyString(args['groupId']);
      final bot = _nonEmptyString(args['botId']);
      return <String, Object?>{
        'method': 'POST',
        'path': group != null
            ? '/api/groups/${Uri.encodeComponent(group)}/interrupt'
            : '/api/bots/${Uri.encodeComponent(bot!)}/interrupt',
        'body': <String, Object?>{'threadId': _nonEmptyString(args['threadId'])},
      };
    case 'steerQueuedChatMessage':
      validateSteerQueuedChatMessage(args);
      final group = Uri.encodeComponent(_nonEmptyString(args['groupId'])!);
      final queue = Uri.encodeComponent(_nonEmptyString(args['queueId'])!);
      return <String, Object?>{
        'method': 'POST',
        'path': '/api/groups/$group/queue/$queue/steer',
        'body': <String, Object?>{
          'threadId': _nonEmptyString(args['threadId']),
        },
      };
    default:
      throw BridgeContractError(
          'unsupported_method', 'No HTTP plan for bridge method "$method".');
  }
}
