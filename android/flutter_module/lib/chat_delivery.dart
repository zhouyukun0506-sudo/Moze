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

enum _ChatReceipt {
  sent,
  queued,
  steered,
  steeringUnknown,
  offlineQueued,
  awaitingConfirmation
}

enum _SendIssue {
  target('Reopen this conversation before sending.', '请重新打开会话后发送。'),
  scope('Workspace changed. Reopen the conversation.', '工作区已变化，请重新打开会话。'),
  pending('A message is already being sent.', '这条消息正在发送。'),
  held('Review the paused item before sending again.', '请先核对暂停的待发消息。'),
  removed('Paused item removed. Your current draft is intact.', '暂停项已移除，当前草稿已保留。'),
  unsupported('This conversation does not support that action.', '此会话不支持该操作。'),
  goal('Turn off goal mode before sending a follow-up.', '请关闭目标模式后再追加消息。'),
  composing('Finish composing the current text first.', '请先完成当前拼写。'),
  budget('Daily or per-task model budget exceeded. Review budget settings to continue.', '已达到当前模型预算上限，请调整预算后再试。'),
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

  static ({_ChatReceipt receipt, String? messageId}) _receipt(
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
      return (receipt: _ChatReceipt.queued, messageId: null);
    }
    if (!validId(id)) throw _SendIssue.unknown;
    return (
      receipt: result['steered'] == true ? _ChatReceipt.steered : _ChatReceipt.sent,
      messageId: id as String,
    );
  }

  static Future<_ChatReceipt> _steerRoom(
      _ChatTarget target, String workspace, String queue) async {
    try {
      final args = <String, Object?>{
        'sendWorkspace': workspace,
        'threadId': target.thread,
        'groupId': target.group,
        'queueId': queue,
      };
      if (workspace == 'local') {
        validateSteerQueuedChatMessage(args);
      }
      final result = await _native
          .invokeMethod<Object?>('steerQueuedChatMessage', args)
          .timeout(const Duration(seconds: 12));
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
    } catch (e, st) {
          // The first receipt remains authoritative even when stage two fails.
          mozeLog.warn('chat_delivery', 'caught exception in chat_delivery', e, st);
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

  static PhoneDeliveryRequest _pairedSend(
      PhoneDeliveryQueue queue,
      String workspace,
      _ChatTarget target,
      bool Function() current,
      FutureOr<void> Function(String sendId, _ChatReceipt receipt, String? messageId)
          accepted,
      {void Function(String sendId)? onAttempt}) =>
      (kind, body) async {
        if (kind != 'chat.send' || !current() ||
            await _chatWorkspace() != workspace || !current()) {
          throw const PhoneDeliveryException(retryable: true);
        }
        final id = body['clientId'] as String;
        onAttempt?.call(id);
        try {
          final raw = await _native.invokeMethod<Object?>('sendChatMessage', {
            'botId': target.bot, 'groupId': '', 'threadId': target.thread,
            'sendId': id, 'sendWorkspace': workspace, 'text': body['text'],
            'outboxScope': queue.scope, 'outboxStorageId': queue.storageId,
          }).timeout(const Duration(seconds: 35));
          final receipt = _receipt(raw, target, id);
          await accepted(id, receipt.receipt, receipt.messageId);
          return {'accepted': true};
        } on PlatformException catch (error) {
          throw PhoneDeliveryException(retryable: error.code == 'chat_send_failed');
        } on _SendIssue catch (issue) {
          throw PhoneDeliveryException(retryable: issue == _SendIssue.unknown);
        }
      };

  static MozeDeliveryEntry _entryFor(
    String workspace,
    _ChatTarget target,
    String sendId, {
    required MozeSendStatus status,
    String? messageId,
    String? reason,
    String? fingerprint,
  }) =>
      MozeDeliveryEntry(
        sendId: sendId,
        workspace: workspace,
        botId: target.bot,
        groupId: target.group,
        threadId: target.thread,
        status: status,
        messageId: messageId,
        createdAt: DateTime.now(),
        fingerprint: fingerprint,
        reason: reason,
      );

  static Future<void> _record(
    MozeDeliveryLedger ledger,
    MozeDeliveryEntry entry, {
    String? text,
  }) async {
    try {
      await ledger.record(entry, text: text);
    } catch (e, st) {
          // Delivery state is local metadata; a storage error never changes a // send decision or hides a real receipt.
          mozeLog.warn('chat_delivery', 'caught exception in chat_delivery.record', e, st);
        }
  }

  /// Ask the host/server whether an earlier attempt with this sendId reached
  /// the peer. Anything except an explicit confirmed/absent answer stays
  /// unverified and must not be resent.
  static Future<PhoneVerificationResult> _verifyNative({
    required String workspace,
    required _ChatTarget target,
    required String sendId,
    required String text,
    String? replyToId,
    bool goal = false,
  }) async {
    try {
      final raw = await _native.invokeMethod<Object?>('verifyChatSend', {
        'sendWorkspace': workspace,
        'botId': target.bot,
        'groupId': target.group,
        'threadId': target.thread,
        'sendId': sendId,
        'text': text,
        if (replyToId != null) 'replyToId': replyToId,
        if (goal) 'mode': 'goal',
      }).timeout(const Duration(seconds: 12));
      if (raw is! Map || raw['ok'] == false) {
        return const PhoneVerificationResult.unknown();
      }
      if (raw['threadId'] != null && raw['threadId'] != target.thread) {
        return const PhoneVerificationResult.unknown();
      }
      final messageId = raw['messageId'];
      final safeMessageId = messageId is String &&
              messageId.trim().isNotEmpty &&
              messageId.length <= 200
          ? messageId
          : null;
      return switch (raw['state']) {
        'confirmed' => PhoneVerificationResult.confirmed(messageId: safeMessageId),
        'absent' => const PhoneVerificationResult.absent(),
        'conflict' || 'cancelled' => const PhoneVerificationResult.conflict(),
        _ => const PhoneVerificationResult.unknown(),
      };
    } catch (_) {
      return const PhoneVerificationResult.unknown();
    }
  }

  /// The transcript is the strongest receipt check: if the message is already
  /// there it must never be sent again. If the transcript has no sendId fields
  /// at all (an older endpoint) it cannot verify anything.
  static Future<PhoneVerificationResult> _verifyPaired({
    required String workspace,
    required _ChatTarget target,
    required Map<String, Object?> item,
    required bool Function() current,
    List<Map<String, Object?>>? snapshotMessages,
  }) async {
    final sendId = item['id'];
    final text = item['text'];
    if (sendId is! String || text is! String) {
      return const PhoneVerificationResult.unknown();
    }
    if (snapshotMessages != null) {
      for (final row in snapshotMessages) {
        if (row['sendId'] == sendId) {
          final id = row['id'];
          return PhoneVerificationResult.confirmed(
              messageId: id is String && id.isNotEmpty ? id : null);
        }
      }
      if (snapshotMessages.isNotEmpty &&
          !snapshotMessages.any((row) => row.containsKey('sendId'))) {
        return const PhoneVerificationResult.unknown();
      }
    } else {
      try {
        final snapshot = await _native.invokeMapMethod<String, Object?>(
            'getChatSnapshot', {
          'botId': target.bot,
          'groupId': target.group,
          'threadId': target.thread,
        }).timeout(const Duration(seconds: 12));
        if (!current()) return const PhoneVerificationResult.unknown();
        final rows = snapshot?['messages'];
        if (rows is List) {
          final messages = <Map<String, Object?>>[
            for (final row in rows)
              if (row is Map) Map<String, Object?>.from(row),
          ];
          for (final row in messages) {
            if (row['sendId'] == sendId) {
              final id = row['id'];
              return PhoneVerificationResult.confirmed(
                  messageId: id is String && id.isNotEmpty ? id : null);
            }
          }
          if (messages.isNotEmpty &&
              !messages.any((row) => row.containsKey('sendId'))) {
            return const PhoneVerificationResult.unknown();
          }
        }
      } catch (e, st) {
          // Fall through to the explicit send-status check.
          mozeLog.warn('chat_delivery', 'caught exception in chat_delivery.unknown', e, st);
        }
    }
    if (!current()) return const PhoneVerificationResult.unknown();
    return _verifyNative(
      workspace: workspace,
      target: target,
      sendId: sendId,
      text: text,
    );
  }

  static Future<List<Map<String, Object?>>> outboxItems(
      String workspace, _ChatTarget target) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !workspace.startsWith('mac:') ||
        target.group.isNotEmpty ||
        !_validChatTarget(target)) {
      return const [];
    }
    try {
      final queue = _outbox(workspace, target);
      await queue.restore();
      return queue.items;
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> resolveOutboxConfirmed(
      String workspace, _ChatTarget target, String sendId) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !workspace.startsWith('mac:') ||
        target.group.isNotEmpty ||
        !_validChatTarget(target)) {
      return false;
    }
    try {
      final queue = _outbox(workspace, target);
      await queue.restore();
      return await queue.resolveConfirmed(sendId);
    } catch (_) {
      return false;
    }
  }

  static Future<({PhoneCancelOutcome outcome, String? text})> cancelQueued(
      String workspace, _ChatTarget target, String sendId) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !workspace.startsWith('mac:') ||
        target.group.isNotEmpty ||
        !_validChatTarget(target)) {
      return (outcome: PhoneCancelOutcome.notCancellable, text: null);
    }
    try {
      final queue = _outbox(workspace, target);
      await queue.restore();
      final result = await queue.cancelPending(sendId);
      if (result.outcome == PhoneCancelOutcome.cancelled) {
        await MozeDeliveryLedger.forWorkspace(workspace).remove(sendId);
      }
      return (outcome: result.outcome, text: result.text);
    } catch (_) {
      return (outcome: PhoneCancelOutcome.failed, text: null);
    }
  }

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
            MozeSelectableText(held),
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

  /// After an app restart the persisted delivery ledger keeps only the sendId
  /// and a one-way fingerprint, never the message body. send-status needs the
  /// original body to prove a match, so a persisted entry without in-memory
  /// text must not call it (and the current draft is never a substitute).
  /// Only an authorized transcript snapshot carrying sendId fields can confirm
  /// it safely; otherwise the entry stays pending confirmation.
  static bool hasVerificationParams(MozeDeliveryEntry entry,
          {String? inMemoryText}) =>
      inMemoryText != null &&
      inMemoryText.trim().isNotEmpty &&
      entry.fingerprint != null;

  static Future<MozeSendStatus> reconcilePersistedPending({
    required MozeDeliveryLedger ledger,
    required String sendId,
    required List<Map<String, Object?>> snapshotMessages,
  }) async {
    final entry = ledger.bySendId(sendId);
    if (entry == null) return MozeSendStatus.failed;
    if (entry.status == MozeSendStatus.delivered) return MozeSendStatus.delivered;
    for (final row in snapshotMessages) {
      if (row['sendId'] == sendId) {
        final id = row['id'];
        await ledger.markDelivered(
          sendId,
          messageId: id is String && id.isNotEmpty ? id : null,
        );
        return MozeSendStatus.delivered;
      }
    }
    if (entry.status == MozeSendStatus.awaitingConfirmation &&
        !hasVerificationParams(entry, inMemoryText: entry.text)) {
      // No body in memory and no matching transcript row: stay pending. An
      // older snapshot without sendId fields cannot prove anything either.
      await ledger.markStatus(sendId, MozeSendStatus.awaitingConfirmation,
          messageId: entry.messageId, reason: 'params_missing');
    }
    return entry.status;
  }

  static Future<void> resumePairedOutbox(
      _ChatTarget target, Future<String?> selection, bool Function() current,
      void Function(String) notice, BuildContext context,
      {void Function()? onChanged}) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !_validChatTarget(target) || target.group.isNotEmpty || !current()) {
      return;
    }
    final workspace = await selection;
    if (workspace == null || !workspace.startsWith('mac:') || !current()) return;
    final key = (workspace, target);
    if (!_busy.add(key)) return;
    final ledger = MozeDeliveryLedger.forWorkspace(workspace);
    try {
      final queue = _outbox(workspace, target);
      await queue.restore();
      if (!current() || !queue.isPending) return;
      await ledger.ensureLoaded();
      if (queue.blocked) {
        final heldId = queue.heldId;
        if (heldId != null) {
          await _record(
              ledger,
              _entryFor(workspace, target, heldId,
                  status: MozeSendStatus.failed, reason: 'paused'),
              text: queue.heldText);
        }
        onChanged?.call();
        if (context.mounted && current() &&
            heldId != null && _notified.add(heldId)) {
          if (_notified.length > 32) _notified.remove(_notified.first);
          notice(_text(context, 'Delivery paused. Tap Send to review.',
              '待发消息已暂停，点击发送可核对。'));
        }
        return;
      }
      final before = queue.items;
      final textById = {
        for (final row in before)
          if (row['id'] is String) row['id'] as String: row['text'] as String? ?? '',
      };
      List<Map<String, Object?>>? snapshotMessages;
      try {
        final snapshot = await _native.invokeMapMethod<String, Object?>(
            'getChatSnapshot', {
          'botId': target.bot,
          'groupId': target.group,
          'threadId': target.thread,
        }).timeout(const Duration(seconds: 12));
        if (!current()) return;
        final rows = snapshot?['messages'];
        if (rows is List) {
          snapshotMessages = [
            for (final row in rows)
              if (row is Map) Map<String, Object?>.from(row),
          ];
        }
      } catch (e, st) {
          // The explicit send-status check still runs before any resend.
          mozeLog.warn('chat_delivery', 'caught exception in chat_delivery.from', e, st);
        }
      if (!current()) return;
      String? attemptedId;
      final confirmedIds = <String, String?>{};
      final status = await queue.flush(
        _pairedSend(
          queue,
          workspace,
          target,
          current,
          (id, receipt, messageId) async {
            await _record(
                ledger,
                _entryFor(workspace, target, id,
                    status: MozeSendStatus.delivered, messageId: messageId),
                text: textById[id]);
            onChanged?.call();
          },
          onAttempt: (id) => attemptedId = id,
        ),
        verify: (kind, item) => _verifyPaired(
          workspace: workspace,
          target: target,
          item: item,
          current: current,
          snapshotMessages: snapshotMessages,
        ),
        onConfirmed: (id, messageId) => confirmedIds[id] = messageId,
      );
      if (!current()) return;
      if (status == PhoneDeliveryState.delivered) {
        for (final row in before) {
          final id = row['id'];
          if (id is! String) continue;
          if (ledger.bySendId(id) == null) {
            await _record(
                ledger,
                _entryFor(workspace, target, id,
                    status: MozeSendStatus.delivered,
                    messageId: confirmedIds[id]),
                text: textById[id]);
          } else {
            await ledger.markDelivered(id, messageId: confirmedIds[id]);
          }
        }
        onChanged?.call();
        if (context.mounted && current()) {
          notice(_text(context, 'Offline messages delivered.', '已补发离线消息。'));
        }
      } else if (status == PhoneDeliveryState.pending) {
        final pending = queue.items;
        if (attemptedId == null) {
          final firstId = pending.isEmpty ? null : pending.first['id'];
          for (final row in pending) {
            final id = row['id'];
            if (id is! String) continue;
            await _record(
                ledger,
                _entryFor(workspace, target, id,
                    status: id == firstId
                        ? MozeSendStatus.awaitingConfirmation
                        : MozeSendStatus.queuedOnPhone,
                    reason: id == firstId ? 'verify_unavailable' : null),
                text: row['text'] as String?);
          }
          onChanged?.call();
          if (context.mounted && current()) {
            notice(_text(
                context,
                'Send result pending confirmation. Check the conversation before retrying.',
                '发送结果待确认，请先核对会话，不要重复发送。'));
          }
        } else {
          for (final row in pending) {
            final id = row['id'];
            if (id is! String) continue;
            await _record(
                ledger,
                _entryFor(workspace, target, id,
                    status: MozeSendStatus.queuedOnPhone),
                text: row['text'] as String?);
          }
          onChanged?.call();
        }
      } else {
        final blocked = queue.blocked;
        if (blocked) {
          final heldId = queue.heldId;
          if (heldId != null) {
            await _record(
                ledger,
                _entryFor(workspace, target, heldId,
                    status: MozeSendStatus.failed, reason: 'paused'),
                text: queue.heldText);
          }
          onChanged?.call();
          if (context.mounted && current() &&
              heldId != null && _notified.add(heldId)) {
            if (_notified.length > 32) _notified.remove(_notified.first);
            notice(_text(context, 'Delivery paused. Tap Send to review.',
                '待发消息已暂停，点击发送可核对。'));
          }
        } else {
          onChanged?.call();
        }
      }
    } catch (e, st) {
          // Keychain locked, grant changed or app returning to its own workspace: // never fall back to the phone or another computer.
          mozeLog.warn('chat_delivery', 'caught exception in chat_delivery.call', e, st);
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
    final ledger = MozeDeliveryLedger.forWorkspace(workspace);
    final fingerprint = mozeDeliveryFingerprint(
      workspace: workspace,
      botId: target.bot,
      groupId: target.group,
      threadId: target.thread,
      text: text,
      replyToId: reply,
      goal: goal,
      followUp: followUp,
    );
    String? directId;
    try {
      final active = await _chatWorkspace();
      if (active != workspace || !current()) throw _SendIssue.scope;
      final policySettings =
          MozeAssistant700Store.shared.assistantSettingsFor(workspace);
      final budgetPolicy = MozeModelBudgetPolicy(
        perTaskUsd:
            (policySettings['perTaskBudgetUsd'] as num?)?.toDouble() ?? 2.0,
        dailyUsd:
            (policySettings['dailyBudgetUsd'] as num?)?.toDouble() ?? 10.0,
        allowPaidOrExternalRetrySwitch:
            policySettings['allowPaidRetrySwitch'] == true,
      );
      final todaySpend =
          (policySettings['todayModelSpendUsd'] as num?)?.toDouble() ?? 0.0;
      final taskSpendMap = policySettings['taskModelSpendUsd'];
      final taskSpend = taskSpendMap is Map
          ? ((taskSpendMap[target.thread] as num?)?.toDouble() ?? 0.0)
          : 0.0;
      final nextCallEstimatedUsd =
          (policySettings['nextCallEstimatedUsd'] as num?)?.toDouble() ?? 0.05;
      final gate = evaluateMozeBudgetGate(
        task: MozeTaskCostSummary(
          taskId: target.thread,
          modelCalls: 0,
          toolCalls: 0,
          toolDurationMs: 0,
          retries: 0,
          cachedTokens: 0,
          knownBillUsd: taskSpend,
          estimatedCostUsd: 0.0,
          unknownCostCount: 0,
        ),
        todayKnownPlusEstimatedUsd: todaySpend,
        nextCallEstimatedUsd: nextCallEstimatedUsd,
        policy: budgetPolicy,
      );
      if (!gate.canRun) {
        if (reviewContext == null || !reviewContext.mounted) {
          throw _SendIssue.budget;
        }
        final proceed = await showDialog<bool>(
          context: reviewContext,
          builder: (d) => AlertDialog(
            title: Text(_text(d, 'Model budget reached', '已达模型预算上限')),
            content: Text(gate.reason),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: Text(_text(d, 'Pause & keep draft', '暂停并保留草稿')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: Text(_text(d, 'Send anyway', '仍要发送')),
              ),
            ],
          ),
        );
        if (proceed != true || !current()) throw _SendIssue.budget;
      }
      await ledger.ensureLoaded();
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
        _ChatReceipt? confirmedReceipt;
        String? attemptedId;
        final priorIds = [
          for (final row in queue.items)
            if (row['id'] is String) row['id'] as String,
        ];
        final status = await queue.send(
          text,
          _pairedSend(
            queue,
            workspace,
            target,
            current,
            (id, receipt, messageId) async {
              confirmedReceipt = receipt;
              await _record(
                  ledger,
                  _entryFor(workspace, target, id,
                      status: MozeSendStatus.delivered, messageId: messageId),
                  text: text);
            },
            onAttempt: (id) => attemptedId = id,
          ),
          verify: (kind, item) => _verifyPaired(
            workspace: workspace,
            target: target,
            item: item,
            current: current,
          ),
          onConfirmed: (id, messageId) {
            unawaited(_record(
                ledger,
                _entryFor(workspace, target, id,
                    status: MozeSendStatus.delivered, messageId: messageId),
                text: text));
          },
        );
        if (!current() || await _chatWorkspace() != workspace || !current()) {
          throw _SendIssue.scope;
        }
        if (status == PhoneDeliveryState.delivered && confirmedReceipt != null) {
          return confirmedReceipt!;
        }
        if (status == PhoneDeliveryState.delivered) {
          // Verified as already present in the transcript; no resend occurred.
          for (final id in priorIds) {
            await ledger.markDelivered(id);
          }
          return _ChatReceipt.sent;
        }
        if (status == PhoneDeliveryState.pending) {
          final remaining = queue.items;
          if (attemptedId == null) {
            final firstId = remaining.isEmpty ? null : remaining.first['id'];
            for (final row in remaining) {
              final id = row['id'];
              if (id is! String) continue;
              final awaiting = id == firstId;
              await _record(
                  ledger,
                  _entryFor(workspace, target, id,
                      status: awaiting
                          ? MozeSendStatus.awaitingConfirmation
                          : MozeSendStatus.queuedOnPhone,
                      reason: awaiting ? 'verify_unavailable' : null),
                  text: row['text'] as String?);
            }
            return _ChatReceipt.awaitingConfirmation;
          }
          final attempted = attemptedId;
          for (final row in remaining) {
            final id = row['id'];
            if (id is! String) continue;
            await _record(
                ledger,
                _entryFor(workspace, target, id,
                    status: MozeSendStatus.queuedOnPhone),
                text: row['text'] as String?);
          }
          if (attempted != null) {
            await _record(
                ledger,
                _entryFor(workspace, target, attempted,
                    status: MozeSendStatus.queuedOnPhone),
                text: text);
          }
          return _ChatReceipt.offlineQueued;
        }
        final failedId = attemptedId ?? queue.heldId ?? queue.pendingMessageId;
        if (failedId != null) {
          await _record(
              ledger,
              _entryFor(workspace, target, failedId,
                  status: MozeSendStatus.failed,
                  reason: queue.blocked ? 'paused' : 'refused'),
              text: queue.heldText ?? text);
        }
        throw _SendIssue.refused;
      }
      directId = _uncertain[key];
      final persistedPending = ledger.pendingByFingerprint(fingerprint);
      var retry = false;
      if (persistedPending != null) {
        directId = persistedPending.sendId;
        retry = true;
      } else if (directId != null) {
        retry = true;
      } else {
        directId = _id();
      }
      _uncertain[key] = directId;
      if (_uncertain.length > 16) _uncertain.remove(_uncertain.keys.first);
      if (retry) {
        final verdict = await _verifyNative(
          workspace: workspace,
          target: target,
          sendId: directId,
          text: text,
          replyToId: reply,
          goal: goal,
        );
        if (!current() || await _chatWorkspace() != workspace || !current()) {
          throw _SendIssue.scope;
        }
        if (verdict.outcome == PhoneVerificationOutcome.confirmed) {
          _uncertain.remove(key);
          await _record(
              ledger,
              _entryFor(workspace, target, directId,
                  status: MozeSendStatus.delivered,
                  messageId: verdict.messageId),
              text: text);
          if (card) {
            _recentCards[key] = DateTime.now();
            if (_recentCards.length > 8) {
              _recentCards.remove(_recentCards.keys.first);
            }
          }
          return _ChatReceipt.sent;
        }
        if (verdict.outcome == PhoneVerificationOutcome.conflict) {
          _uncertain.remove(key);
          await _record(
              ledger,
              _entryFor(workspace, target, directId,
                  status: MozeSendStatus.failed, reason: 'conflict'),
              text: text);
          throw _SendIssue.refused;
        }
        if (verdict.outcome == PhoneVerificationOutcome.unknown) {
          await _record(
              ledger,
              _entryFor(workspace, target, directId,
                  status: MozeSendStatus.awaitingConfirmation,
                  reason: 'verify_unavailable',
                  fingerprint: fingerprint),
              text: text);
          throw _SendIssue.unknown;
        }
        // absent: the server verified it has no receipt, so retrying the same
        // sendId cannot create a second message.
      }
      final sendArgs = <String, Object?>{
        'botId': target.bot,
        'groupId': target.group,
        'threadId': target.thread,
        'sendId': directId,
        'sendWorkspace': workspace,
        'text': text,
        if (reply != null) 'replyToId': reply,
        if (goal) 'goal': true,
        // The channel endpoint automatically queues when busy. It does not
        // understand followUp, so never send a fake steer to a room.
        if (followUp != null && target.group.isEmpty) 'followUp': followUp,
      };
      if (workspace == 'local') {
        validateSendChatMessage(sendArgs);
      }
      final result = await _native
          .invokeMethod<Object?>('sendChatMessage', sendArgs)
          .timeout(const Duration(seconds: 35));
      if (!current() || await _chatWorkspace() != workspace || !current()) {
        throw _SendIssue.scope;
      }
      final receipt = _receipt(result, target, directId);
      if (target.group.isNotEmpty &&
          followUp == 'steer' &&
          receipt.receipt == _ChatReceipt.queued) {
        // /messages accepts the line exactly once. /queue/:id/steer moves
        // that receipt only; it must never be given a second message body.
        final ack = result as Map;
        final queueId = ack['queueId'] as String;
        if (ack['ok'] != true || ack['threadId'] != target.thread ||
            !_chatId.hasMatch(queueId)) {
          throw _SendIssue.unknown;
        }
        final outcome = await _steerRoom(target, workspace, queueId);
        if (!current() || await _chatWorkspace() != workspace || !current()) {
          throw _SendIssue.scope;
        }
        _uncertain.remove(key);
        await _record(
            ledger,
            _entryFor(workspace, target, directId,
                status: MozeSendStatus.delivered, messageId: receipt.messageId),
            text: text);
        return outcome;
      }
      _uncertain.remove(key);
      await _record(
          ledger,
          _entryFor(workspace, target, directId,
              status: MozeSendStatus.delivered, messageId: receipt.messageId),
          text: text);
      final updatedSettings =
          Map<String, Object?>.from(MozeAssistant700Store.shared.assistantSettingsFor(workspace));
      final updatedTaskMap = Map<String, Object?>.from(
        (updatedSettings['taskModelSpendUsd'] as Map?) ?? const <String, Object?>{},
      );
      updatedTaskMap[target.thread] = taskSpend + nextCallEstimatedUsd;
      unawaited(MozeAssistant700Store.shared.updateAssistantSettings(workspace, {
        'todayModelSpendUsd': todaySpend + nextCallEstimatedUsd,
        'taskModelSpendUsd': updatedTaskMap,
      }));
      if (card) {
        _recentCards[key] = DateTime.now();
        if (_recentCards.length > 8) _recentCards.remove(_recentCards.keys.first);
      }
      return receipt.receipt;
    } on TimeoutException {
      if (directId != null) {
        await _record(
            ledger,
            _entryFor(workspace, target, directId,
                status: MozeSendStatus.awaitingConfirmation,
                reason: 'timeout',
                fingerprint: fingerprint),
            text: text);
      }
      throw _SendIssue.timeout;
    } on _SendIssue catch (issue) {
      if (directId != null &&
          (issue == _SendIssue.refused || issue == _SendIssue.unknown)) {
        if (issue == _SendIssue.refused) {
          _uncertain.remove(key);
          await _record(
              ledger,
              _entryFor(workspace, target, directId,
                  status: MozeSendStatus.failed, reason: 'refused'),
              text: text);
        } else {
          await _record(
              ledger,
              _entryFor(workspace, target, directId,
                  status: MozeSendStatus.awaitingConfirmation,
                  reason: 'unconfirmed',
                  fingerprint: fingerprint),
              text: text);
        }
      }
      rethrow;
    } catch (_) {
      // Native messages can include server bodies or private paths.
      if (directId != null) {
        await _record(
            ledger,
            _entryFor(workspace, target, directId,
                status: MozeSendStatus.awaitingConfirmation,
                reason: 'unknown',
                fingerprint: fingerprint),
            text: text);
      }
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
    if (!context.mounted) throw issue;
    throw issue.error(context);
  } catch (_) {
    if (!context.mounted) rethrow;
    throw _SendIssue.unknown.error(context);
  }
}



/// Test-only: clear in-memory delivery state between independent widgets.
void resetMozeDeliveryStateForTesting() {
  MozeDeliveryLedger.resetForTesting();
  _ChatDelivery._busy.clear();
  _ChatDelivery._uncertain.clear();
  _ChatDelivery._recentCards.clear();
  _ChatDelivery._notified.clear();
}
