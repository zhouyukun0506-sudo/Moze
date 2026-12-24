import 'value_coercion.dart';

/// Turn lifecycle snapshot for a chat run (`TurnState` / SSE status).
class TurnState {
  const TurnState({
    this.turnId,
    this.threadId,
    this.requestMessageId,
    this.status = 'idle',
    this.requestPending = false,
    this.turnTerminal = false,
    this.turnSucceeded,
    this.text = '',
  });

  factory TurnState.fromMap(Object? raw) {
    final map = domainMap(raw);
    final explicitStatus = domainString(map['status']).trim();
    final terminal = domainBool(map['turnTerminal']) ||
        (map['running'] is bool && map['running'] == false);
    final succeeded = map['turnSucceeded'] == null
        ? null
        : domainBool(map['turnSucceeded']);
    final status = explicitStatus.isNotEmpty
        ? explicitStatus
        : succeeded == false
            ? 'failed'
            : domainBool(map['requestPending']) || map['running'] == true
                ? 'running'
                : terminal
                    ? 'completed'
                    : 'idle';
    return TurnState(
      turnId: domainNullableString(map['turnId'] ?? map['runId']),
      threadId: domainNullableString(map['threadId']),
      requestMessageId: domainNullableString(map['requestMessageId']),
      status: status,
      requestPending: domainBool(map['requestPending']),
      turnTerminal: terminal,
      turnSucceeded: succeeded,
      text: domainString(map['text'] ?? map['partialText']),
    );
  }

  final String? turnId;
  final String? threadId;
  final String? requestMessageId;
  final String status;
  final bool requestPending;
  final bool turnTerminal;
  final bool? turnSucceeded;
  final String text;

  bool get isRunning => status == 'running' || requestPending || !turnTerminal && (turnId?.isNotEmpty ?? false);

  TurnState copyWith({
    String? turnId,
    String? threadId,
    String? requestMessageId,
    String? status,
    bool? requestPending,
    bool? turnTerminal,
    Object? turnSucceeded = _sentinel,
    String? text,
  }) {
    return TurnState(
      turnId: turnId ?? this.turnId,
      threadId: threadId ?? this.threadId,
      requestMessageId: requestMessageId ?? this.requestMessageId,
      status: status ?? this.status,
      requestPending: requestPending ?? this.requestPending,
      turnTerminal: turnTerminal ?? this.turnTerminal,
      turnSucceeded: identical(turnSucceeded, _sentinel)
          ? this.turnSucceeded
          : turnSucceeded as bool?,
      text: text ?? this.text,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        if (turnId != null) 'turnId': turnId,
        if (threadId != null) 'threadId': threadId,
        if (requestMessageId != null) 'requestMessageId': requestMessageId,
        'status': status,
        'requestPending': requestPending,
        'turnTerminal': turnTerminal,
        if (turnSucceeded != null) 'turnSucceeded': turnSucceeded,
        if (text.isNotEmpty) 'text': text,
      };

  @override
  bool operator ==(Object other) =>
      other is TurnState &&
      other.turnId == turnId &&
      other.threadId == threadId &&
      other.requestMessageId == requestMessageId &&
      other.status == status &&
      other.requestPending == requestPending &&
      other.turnTerminal == turnTerminal &&
      other.turnSucceeded == turnSucceeded &&
      other.text == text;

  @override
  int get hashCode => Object.hash(
      turnId, threadId, requestMessageId, status, requestPending, turnTerminal, turnSucceeded, text);
}

const Object _sentinel = Object();
