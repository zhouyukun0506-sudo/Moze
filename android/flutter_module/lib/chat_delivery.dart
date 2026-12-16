part of 'main.dart';

// Each request is bound to exactly one workspace, owner, and thread. Native
// code pins the transport again; this check also fences a late native reply.
Future<String?> _chatWorkspace() async {
  final state = await MozeWorkspaceApi.getActiveWorkspace()
      .timeout(const Duration(seconds: 5), onTimeout: () => null);
  if (state == null) return null;
  if (state['mode'] == 'local') return 'local';
  final id = state['id'];
  return state['mode'] == 'mac' && id is String && id.trim().isNotEmpty
      ? 'mac:$id'
      : null;
}

enum _ChatReceipt { sent, queued, steered, steeringUnknown, offlineQueued }

enum _SendIssue {
  target('Reopen this conversation before sending.', '请重新打开会话后发送。'),
  scope('Workspace changed. Reopen the conversation.', '工作区已变化，请重新打开会话。'),
  pending('A message is already being sent.', '这条消息正在发送。'),
  held('Review the paused item before sending again.', '请先核对暂停的待发消息。'),
  removed('Paused item removed. Your current draft is intact.', '暂停项已移除，当前草稿已保留。'),
  unsupported('This conversation does not support that action.', '此会话不支持该操作。'),
  goal('Turn off goal mode before sending a follow-up.', '请关闭目标模式后再追加消息。'),
  composing('Finish composing the current text first.', '请先完成当前拼写。'),
  refused('Message declined. Check the conversation and permissions.', '发送被拒绝，请检查会话和权限。'),
  timeout('No receipt yet. Check the conversation before retrying.', '接收超时，请核对会话后再重试。'),
  unknown('Send unconfirmed. Check the conversation before retrying.', '发送结果待确认，请核对会话后再重试。');

  const _SendIssue(this.en, this.zh);
  final String en;
  final String zh;
  PlatformException error(BuildContext context) => PlatformException(
    code: 'moze_send_$name',
    message: context.mounted ? _text(context, en, zh) : en,
  );
}

typedef _ChatTarget = ({String bot, String group, String thread});
final _chatId = RegExp(r'^[A-Za-z0-9_-]{1,120}$');

bool _validChatTarget(_ChatTarget target) =>
    _chatId.hasMatch(target.thread) &&
    ((target.bot.isEmpty && _chatId.hasMatch(target.group)) ||
        (target.group.isEmpty && _chatId.hasMatch(target.bot)));

class _ChatDelivery {
  static final _random = math.Random.secure();
  static final _busy = <(String, _ChatTarget)>{};
  // A transport error does not prove that the server rejected the message.
  // Keep a small, process-local retry ledger, never written to disk or logs.
  // Re-submitting the exact payload uses the same server idempotency key.
  static final _uncertain = LinkedHashMap<Record, String>();
  static final _recentCards = LinkedHashMap<Record, DateTime>();

  static String _id() => base64Url
      .encode(List<int>.generate(18, (_) => _random.nextInt(256)));

  static _ChatReceipt _receipt(
      Object? result, _ChatTarget target, String sendId) {
    if (result is! Map) throw _SendIssue.unknown;
    if (result['ok'] == false || result['error'] != null) {
      throw _SendIssue.refused;
    }
    if ((result.containsKey('ok') && result['ok'] != true) ||
        (result.containsKey('threadId') && result['threadId'] != target.thread) ||
        (result.containsKey('botId') && result['botId'] != target.bot) ||
        (result.containsKey('groupId') && result['groupId'] != target.group) ||
        (result.containsKey('sendId') && result['sendId'] != sendId) ||
        (result.containsKey('queued') && result['queued'] is! bool) ||
        (result.containsKey('steered') && result['steered'] is! bool)) {
      throw _SendIssue.unknown;
    }
    final message = result['message'];
    if (message != null &&
        (message is! Map ||
            (message['sendId'] != null && message['sendId'] != sendId) ||
            (message['threadId'] != null && message['threadId'] != target.thread))) {
      throw _SendIssue.unknown;
    }
    final id = message is Map ? message['id'] : result['messageId'];
    bool validId(Object? value) =>
        value is String && value.trim().isNotEmpty && value != 'null';
    if (result['queued'] == true) {
      if (result['steered'] == true || !validId(result['queueId']) || validId(id)) {
        throw _SendIssue.unknown;
      }
      return _ChatReceipt.queued;
    }
    if (!validId(id)) throw _SendIssue.unknown;
    return result['steered'] == true ? _ChatReceipt.steered : _ChatReceipt.sent;
  }

  static Future<_ChatReceipt> _steerRoom(
      _ChatTarget target, String workspace, String queue) async {
    try {
      final result = await _native.invokeMethod<Object?>(
          'steerQueuedChatMessage', {
        'sendWorkspace': workspace,
        'threadId': target.thread,
        'groupId': target.group,
        'queueId': queue,
      }).timeout(const Duration(seconds: 12));
      if (result is! Map) return _ChatReceipt.steeringUnknown;
      if (result['ok'] == false) return _ChatReceipt.queued;
      if (result['threadId'] != target.thread ||
          result['ok'] != true || result['error'] != null) {
        return _ChatReceipt.steeringUnknown;
      }
      if (result['queued'] == true && result['steered'] != true) {
        return _ChatReceipt.queued;
      }
      final queues = result['queueIds'];
      if (result['steered'] == true && result['queued'] != true &&
          queues is List && queues.isNotEmpty && queues.first == queue) {
        return _ChatReceipt.steered;
      }
    } catch (_) {
      // The first receipt remains authoritative even when stage two fails.
    }
    return _ChatReceipt.steeringUnknown;
  }

  // Only ordinary private messages to an explicitly selected paired Mac
  // participate. Do not replay cards, attachment tags, goal mode or steering.
  static PhoneDeliveryQueue _outbox(String workspace, _ChatTarget target) =>
      PhoneDeliveryQueue.forThread(
        deviceId: workspace.substring(4),
        grantId: 'paired-mac',
        botId: target.bot,
        threadId: target.thread,
      );

  static PhoneDeliveryRequest _pairedSend(PhoneDeliveryQueue queue,
      String workspace, _ChatTarget target, bool Function() current,
      void Function(_ChatReceipt) received) =>
      (kind, body) async {
        if (kind != 'chat.send' || !current() ||
            await _chatWorkspace() != workspace || !current()) {
          throw const PhoneDeliveryException(retryable: true);
        }
        final id = body['clientId'] as String;
        try {
          final raw = await _native.invokeMethod<Object?>('sendChatMessage', {
            'botId': target.bot, 'groupId': '', 'threadId': target.thread,
            'sendId': id, 'sendWorkspace': workspace, 'text': body['text'],
            'outboxScope': queue.scope, 'outboxStorageId': queue.storageId,
          }).timeout(const Duration(seconds: 35));
          final receipt = _receipt(raw, target, id);
          received(receipt);
          return {'accepted': true};
        } on PlatformException catch (error) {
          throw PhoneDeliveryException(retryable: error.code == 'chat_send_failed');
        } on _SendIssue catch (issue) {
          throw PhoneDeliveryException(retryable: issue == _SendIssue.unknown);
        }
      };

  static final _notified = <String>{};

  // Never discard a held send automatically or submit the current composer as
  // a side effect of the review dialog. Re-check both identity and revision.
  static Future<Never> _reviewHeld(PhoneDeliveryQueue queue, BuildContext? context,
      bool Function() current, String workspace) async {
    final held = queue.heldText;
    if (held == null || context == null || !context.mounted || !current() ||
        ModalRoute.of(context)?.isCurrent == false) {
      throw _SendIssue.held;
    }
    final remove = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_text(ctx,'Delivery paused','已暂停发送')),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_text(ctx,'Check this Mac conversation before discarding:',
                '请核对 Mac 会话，确认后再丢弃这条待发消息：')),
            const SizedBox(height: 10),
            SelectableText(held),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx,false),
              child: Text(_text(ctx,'Keep','保留'))),
          TextButton(onPressed: () => Navigator.pop(ctx,true),
              child: Text(_text(ctx,'Discard paused item','丢弃暂停项'))),
        ],
      ),
    );
    if (remove != true) throw _SendIssue.held;
    if (!current() || await _chatWorkspace() != workspace || !current()) {
      throw _SendIssue.scope;
    }
    await queue.discardHeld();
    throw _SendIssue.removed;
  }

  static Future<void> resumePairedOutbox(
      _ChatTarget target, Future<String?> selection, bool Function() current,
      void Function(String) notice, BuildContext context) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !_validChatTarget(target) || target.group.isNotEmpty || !current()) {
      return;
    }
    final workspace = await selection;
    if (workspace == null || !workspace.startsWith('mac:') || !current()) return;
    final key = (workspace, target);
    if (!_busy.add(key)) return;
    try {
      final queue = _outbox(workspace, target);
      await queue.restore();
      if (!current() || !queue.isPending) return;
      final status = queue.blocked ? PhoneDeliveryState.refused :
          await queue.flush(_pairedSend(queue,workspace,target,current,(_) {}));
      if (context.mounted && current()) {
        if (status == PhoneDeliveryState.delivered) {
          notice(_text(context,'Offline messages delivered.','已补发离线消息。'));
        } else if (status == PhoneDeliveryState.refused &&
            queue.heldId != null && _notified.add(queue.heldId!)) {
          if (_notified.length > 32) _notified.remove(_notified.first);
          notice(_text(context,'Delivery paused. Tap Send to review.',
              '待发消息已暂停，点击发送可核对。'));
        }
      }
    } catch (_) {
      // Keychain locked, grant changed or app returning to its own workspace:
      // never fall back to the phone or another computer.
    } finally {
      _busy.remove(key);
    }
  }

  static Future<_ChatReceipt> send({
    required _ChatTarget target,
    required String? workspace,
    required bool Function() current,
    required String text,
    String? reply,
    BuildContext? reviewContext,
    bool card = false,
    bool goal = false,
    String? followUp,
  }) async {
    if (!_validChatTarget(target) || text.trim().isEmpty || !current()) {
      throw _SendIssue.target;
    }
    if (workspace == null) throw _SendIssue.scope;
    if (followUp != null && goal) throw _SendIssue.goal;
    if (followUp != null &&
        followUp != 'queue' && followUp != 'steer') {
      throw _SendIssue.unsupported;
    }
    final scope = (workspace, target);
    final key = (scope, text, reply, goal, followUp);
    if (!_busy.add(scope)) throw _SendIssue.pending;
    try {
      final active = await _chatWorkspace();
      if (active != workspace || !current()) throw _SendIssue.scope;
      if (card) {
        final now = DateTime.now();
        _recentCards.removeWhere((_, when) =>
            now.difference(when).abs() > const Duration(milliseconds: 650));
        if (_recentCards.containsKey(key)) throw _SendIssue.pending;
      }
      if (defaultTargetPlatform == TargetPlatform.android &&
          workspace.startsWith('mac:') && target.group.isEmpty && !card &&
          !goal && reply == null && followUp == null &&
          !text.contains('<attached-') && utf8.encode(text).length <= 8192) {
        final queue = _outbox(workspace, target);
        await queue.restore();
        if (queue.blocked) {
          if (reviewContext == null || !reviewContext.mounted) throw _SendIssue.held;
          await _reviewHeld(queue, reviewContext, current, workspace);
        }
        if (!current()) throw _SendIssue.scope;
        _ChatReceipt? confirmed;
        final status = await queue.send(text, _pairedSend(queue, workspace, target,
            current, (receipt) => confirmed = receipt));
        if (!current() || await _chatWorkspace() != workspace || !current()) {
          throw _SendIssue.scope;
        }
        if (status == PhoneDeliveryState.delivered && confirmed != null) {
          return confirmed!;
        }
        if (status == PhoneDeliveryState.pending) return _ChatReceipt.offlineQueued;
        throw _SendIssue.refused;
      }
      final id = _uncertain.remove(key) ?? _id();
      _uncertain[key] = id;
      if (_uncertain.length > 16) _uncertain.remove(_uncertain.keys.first);
      final result = await _native.invokeMethod<Object?>('sendChatMessage', {
        'botId': target.bot,
        'groupId': target.group,
        'threadId': target.thread,
        'sendId': id,
        'sendWorkspace': workspace,
        'text': text,
        if (reply != null) 'replyToId': reply,
        if (goal) 'goal': true,
        // The channel endpoint automatically queues when busy. It does not
        // understand followUp, so never send a fake steer to a room.
        if (followUp != null && target.group.isEmpty) 'followUp': followUp,
      }).timeout(const Duration(seconds: 35));
      if (!current() || await _chatWorkspace() != workspace || !current()) {
        throw _SendIssue.scope;
      }
      final receipt = _receipt(result, target, id);
      if (target.group.isNotEmpty &&
          followUp == 'steer' &&
          receipt == _ChatReceipt.queued) {
        // /messages accepts the line exactly once. /queue/:id/steer moves
        // that receipt only; it must never be given a second message body.
        final ack = result as Map;
        final queue = ack['queueId'] as String;
        if (ack['ok'] != true || ack['threadId'] != target.thread ||
            !_chatId.hasMatch(queue)) {
          throw _SendIssue.unknown;
        }
        final outcome = await _steerRoom(target, workspace, queue);
        if (!current() || await _chatWorkspace() != workspace || !current()) {
          throw _SendIssue.scope;
        }
        _uncertain.remove(key);
        return outcome;
      }
      _uncertain.remove(key);
      if (card) {
        _recentCards[key] = DateTime.now();
        if (_recentCards.length > 8) _recentCards.remove(_recentCards.keys.first);
      }
      return receipt;
    } on TimeoutException {
      throw _SendIssue.timeout;
    } on _SendIssue {
      rethrow;
    } catch (_) {
      // Native messages can include server bodies or private paths.
      throw _SendIssue.unknown;
    } finally {
      _busy.remove(scope);
    }
  }
}

Future<void> _sendHomeBoardPrompt({
  required BuildContext context,
  required String threadId,
  required String prompt,
  required String? workspace,
  required bool Function() current,
  required List<Map<String, Object?>> threads,
  required List<Map<String, Object?>> bots,
}) async {
  try {
    final text = prompt.trim();
    if (!current() || !_chatId.hasMatch(threadId) || text.isEmpty) {
      throw _SendIssue.target;
    }
    final targets = <_ChatTarget>{};
    void add(Object? bot, Object? group) {
      final target = (bot: '${bot ?? ''}', group: '${group ?? ''}', thread: threadId);
      if (!_validChatTarget(target)) throw _SendIssue.target;
      targets.add(target);
    }
    for (final thread in threads) {
      if (thread['threadId'] == threadId) add(thread['botId'], thread['groupId']);
    }
    for (final bot in bots) {
      if (bot['threadId'] == threadId ||
          bot['mainThreadId'] == threadId ||
          _maps(bot['tasks']).any((task) => task['threadId'] == threadId)) {
        add(bot['id'], null);
      }
    }
    if (targets.isEmpty) {
      if (workspace == null || await _chatWorkspace() != workspace || !current()) {
        throw _SendIssue.scope;
      }
      final data = await _native.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot', {'surface': 'rooms'}).timeout(const Duration(seconds: 8));
      for (final room in _maps(data?['rooms'])) {
        if (room['threadId'] == threadId ||
            _maps(room['threads']).any((row) => row['threadId'] == threadId)) {
          add(null, room['id']);
        }
      }
    }
    if (targets.length != 1) throw _SendIssue.target;
    await _ChatDelivery.send(
      target: targets.single, workspace: workspace, current: current,
      text: text, card: true,
    );
  } on _SendIssue catch (issue) {
    throw issue.error(context);
  } catch (_) {
    throw _SendIssue.unknown.error(context);
  }
}

