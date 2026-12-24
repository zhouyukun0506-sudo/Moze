import 'dart:async';

import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../features/v060/v060.dart';
import 'moze_chat_inbox.dart' show MozeInboxText, mozeInboxTime;
import 'moze_delivery_status.dart';
import 'moze_product_components.dart';
import '../core/moze_diagnostics_log.dart';

/// A message saved on this phone becomes "due but unsent" after this window.
/// Freshly queued messages are normal work and never raise an attention dot.
const Duration mozeDeliveryDueAfter = Duration(minutes: 2);

/// Snooze choices are intentionally fixed: a snooze can never be longer than
/// [mozeMaxSnoozeDuration], so a backwards system clock cannot trap an item.
const Duration mozeSnoozeDuration = Duration(hours: 1);
const Duration mozeMaxSnoozeDuration = Duration(hours: 24);

/// Local widget-state key for snooze records. Only stable attention keys and
/// timestamps are stored here. Message bodies, titles and snapshots are never
/// persisted.
const String mozeAttentionSnoozeKey = 'moze_att_snooze_v1';

enum MozeAttentionKind { message, approval, task }

enum MozeAttentionReason {
  messageAwaiting,
  messageDueUnsent,
  messageFailed,
  approvalRequest,
  approvalReview,
  taskWaiting,
  taskFailed,
  taskInterrupted,
}

enum MozeAttentionSource { messages, inbox, workbench }

enum MozeAttentionSourceStatus { idle, loading, ready, stale, failed }

enum MozeAttentionUnavailableReason { deleted, offline, revoked }

class MozeAttentionUnavailable implements Exception {
  const MozeAttentionUnavailable(this.reason, {this.detail});
  final MozeAttentionUnavailableReason reason;
  final String? detail;

  @override
  String toString() => 'MozeAttentionUnavailable(${reason.name})';
}

String? _opt(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _str(Object? value) => _opt(value) ?? '';

DateTime? _msDate(Object? raw) {
  if (raw is! num || !raw.isFinite || raw <= 0) return null;
  var value = raw.toInt();
  if (value < 100000000000) value *= 1000;
  if (value <= 0 || value > 8640000000000000) return null;
  return DateTime.fromMillisecondsSinceEpoch(value);
}

List<Map<String, Object?>> _mapList(Object? raw) => raw is List
    ? [
        for (final row in raw)
          if (row is Map) Map<String, Object?>.from(row),
      ]
    : const <Map<String, Object?>>[];

Map<String, Object?> _map(Object? raw) =>
    raw is Map ? Map<String, Object?>.from(raw) : const <String, Object?>{};

typedef MozeAttentionTitleResolver = String Function(
    String botId, String groupId, String threadId);
typedef MozeAttentionBotResolver = String Function(String botId);

/// One concrete reason the current workspace needs the person.
class MozeAttentionItem {
  const MozeAttentionItem({
    required this.workspace,
    required this.deviceId,
    required this.deviceLabel,
    required this.source,
    required this.kind,
    required this.reason,
    required this.eventId,
    required this.botId,
    required this.groupId,
    required this.threadId,
    required this.conversationTitle,
    this.preview,
    this.at,
    this.unread = false,
    this.messageId,
    this.sendId,
    this.noticeId,
    this.runId,
    this.turnId,
    this.requestId,
    this.requester,
    this.capability,
    this.scope,
    this.expiresAt,
    this.expired = false,
    this.snoozable = false,
    this.status,
    this.taskStatus,
    this.uncertain = false,
    this.reasonDetail,
    this.step,
  });

  final String workspace;
  final String deviceId;
  final String deviceLabel;
  final MozeAttentionSource source;
  final MozeAttentionKind kind;
  final MozeAttentionReason reason;

  /// Stable within a conversation: derived from a send id, inbox row id,
  /// notification hash or task state, never from list position.
  final String eventId;
  final String botId;
  final String groupId;
  final String threadId;
  final String conversationTitle;

  /// In-memory delivery preview only. A persisted ledger entry has no body.
  final String? preview;
  final DateTime? at;
  final bool unread;
  final String? messageId;
  final String? sendId;
  final String? noticeId;

  /// Exact run/turn identifiers when the task or notice source recorded them.
  /// Null means the source did not know; never inferred from time or position.
  final String? runId;
  final String? turnId;
  final String? requestId;
  final String? requester;
  final String? capability;
  final String? scope;
  final DateTime? expiresAt;
  final bool expired;
  final bool snoozable;
  final MozeSendStatus? status;
  final String? taskStatus;
  final bool uncertain;
  final String? reasonDetail;
  final String? step;

  String get conversationKey => '$botId|$groupId|$threadId';

  /// Workspace + device + conversation + stable event id.
  String get dedupeKey =>
      '$workspace\u0000$deviceId\u0000$conversationKey\u0000$eventId';
}

class MozeAttentionSourceState {
  const MozeAttentionSourceState({
    required this.status,
    this.error,
    this.updatedAt,
    this.loading = false,
  });

  final MozeAttentionSourceStatus status;
  final String? error;
  final DateTime? updatedAt;
  final bool loading;

  bool get notUpdated =>
      status == MozeAttentionSourceStatus.stale ||
      status == MozeAttentionSourceStatus.failed;
}

class MozeAttentionConversation {
  const MozeAttentionConversation({
    required this.key,
    required this.workspace,
    required this.deviceId,
    required this.deviceLabel,
    required this.botId,
    required this.groupId,
    required this.threadId,
    required this.title,
    required this.items,
    required this.latestAt,
    required this.unread,
    required this.messages,
    required this.approvals,
    required this.tasks,
    required this.pending,
  });

  final String key;
  final String workspace;
  final String deviceId;
  final String deviceLabel;
  final String botId;
  final String groupId;
  final String threadId;
  final String title;
  final List<MozeAttentionItem> items;
  final DateTime? latestAt;
  final int unread;
  final int messages;
  final int approvals;
  final int tasks;

  /// Messages and tasks that still need a person; approvals are counted apart.
  final int pending;
}

class MozeAttentionCounts {
  const MozeAttentionCounts({
    required this.items,
    required this.conversations,
    required this.unread,
    required this.pending,
    required this.approvals,
    required this.messages,
    required this.tasks,
    required this.snoozed,
  });

  static const empty = MozeAttentionCounts(
    items: 0,
    conversations: 0,
    unread: 0,
    pending: 0,
    approvals: 0,
    messages: 0,
    tasks: 0,
    snoozed: 0,
  );

  final int items;
  final int conversations;
  final int unread;
  final int pending;
  final int approvals;
  final int messages;
  final int tasks;
  final int snoozed;
}

/// Fresh queued sends are normal work. Only confirmation, failure or a send
/// that is still unsent after [mozeDeliveryDueAfter] needs the person.
bool mozeDeliveryNeedsAttention(MozeDeliveryEntry entry, DateTime now) {
  if (entry.status == MozeSendStatus.awaitingConfirmation ||
      entry.status == MozeSendStatus.failed) {
    return true;
  }
  if (entry.status != MozeSendStatus.queuedOnPhone) return false;
  final at = entry.createdAt;
  if (at == null) return true;
  return now.difference(at) >= mozeDeliveryDueAfter;
}

String _threadTitle(
  String botId,
  String groupId,
  String threadId,
  String? hint,
  MozeAttentionTitleResolver? resolver,
) {
  final direct = _opt(hint);
  if (direct != null) return direct;
  final resolved = _opt(resolver?.call(botId, groupId, threadId));
  return resolved ?? '';
}

/// Aggregate every attention source for one workspace/device. The caller owns
/// workspace scoping and stale/fresh source replacement; this function only
/// transforms the current snapshots into deduplicated items.
List<MozeAttentionItem> mozeBuildAttentionItems({
  required String workspace,
  required String deviceId,
  required String deviceLabel,
  required List<MozeDeliveryEntry> deliveries,
  required List<Map<String, Object?>> inboxNeedsYou,
  required List<Map<String, Object?>> workbenchTasks,
  required List<Map<String, Object?>> workbenchNotices,
  required List<Map<String, Object?>> workbenchReviews,
  required DateTime now,
  MozeAttentionTitleResolver? threadTitleFor,
  MozeAttentionBotResolver? botNameFor,
}) {
  final raw = <MozeAttentionItem>[];

  // 1. Local delivery ledger: never persisted bodies; preview may be null.
  for (final entry in deliveries) {
    if (entry.workspace != workspace) continue;
    if (!mozeDeliveryNeedsAttention(entry, now)) continue;
    final MozeAttentionReason reason;
    var snoozable = false;
    switch (entry.status) {
      case MozeSendStatus.awaitingConfirmation:
        reason = MozeAttentionReason.messageAwaiting;
      case MozeSendStatus.failed:
        reason = MozeAttentionReason.messageFailed;
        snoozable = true;
      case MozeSendStatus.queuedOnPhone:
        reason = MozeAttentionReason.messageDueUnsent;
      case MozeSendStatus.delivered:
        continue;
    }
    final title = _threadTitle(entry.botId, entry.groupId, entry.threadId, null,
        threadTitleFor);
    raw.add(MozeAttentionItem(
      workspace: workspace,
      deviceId: deviceId,
      deviceLabel: deviceLabel,
      source: MozeAttentionSource.messages,
      kind: MozeAttentionKind.message,
      reason: reason,
      eventId: 'message:${entry.sendId}',
      botId: entry.botId,
      groupId: entry.groupId,
      threadId: entry.threadId,
      conversationTitle: title,
      preview: _opt(entry.text),
      at: entry.createdAt,
      messageId: entry.messageId,
      sendId: entry.sendId,
      snoozable: snoozable,
      status: entry.status,
      reasonDetail: _opt(entry.reason),
    ));
  }

  // 2. Inbox asks: approvals waiting for the person. Never auto-approve from
  // here; the item only points at the original conversation/card.
  final approvalScopes = <String>{};
  for (final row in inboxNeedsYou) {
    final kindRaw = _str(row['kind']).toLowerCase();
    final card = _map(row['card']);
    final isApproval = kindRaw == 'approval' ||
        kindRaw == 'ask' ||
        kindRaw == 'question' ||
        card.isNotEmpty ||
        _opt(row['requestId']) != null;
    if (!isApproval) continue;
    final id = _opt(row['id']) ??
        _opt(row['requestId']) ??
        _opt(row['messageId']);
    if (id == null) continue;
    final requestId = _opt(row['requestId']) ?? _opt(card['requestId']) ?? id;
    final origin = _map(row['origin']);
    final from = _map(row['from']);
    final botId = _opt(row['botId']) ?? _opt(from['botId']) ?? _opt(origin['botId']) ?? '';
    final groupId = _opt(row['groupId']) ?? _opt(origin['groupId']) ?? '';
    final threadId = _opt(row['threadId']) ?? _opt(origin['threadId']) ?? '';
    final isAsk = kindRaw == 'ask' || kindRaw == 'approval' || kindRaw == 'question';
    final messageId = _opt(row['messageId']) ?? _opt(origin['messageId']) ?? (isAsk ? id : null);
    final expiresAt = _msDate(row['expiresAt'] ??
        row['expires'] ??
        card['expiresAt'] ??
        card['expires']);
    final expired = row['expired'] == true ||
        _str(row['state']).toLowerCase() == 'expired' ||
        _str(row['status']).toLowerCase() == 'expired' ||
        (expiresAt != null && !expiresAt.isAfter(now));
    final title = _threadTitle(botId, groupId, threadId,
        _opt(row['threadTitle']) ?? _opt(origin['title']), threadTitleFor);
    approvalScopes.add('$botId|$groupId|$threadId');
    approvalScopes.add('$botId||$threadId');
    raw.add(MozeAttentionItem(
      workspace: workspace,
      deviceId: deviceId,
      deviceLabel: deviceLabel,
      source: MozeAttentionSource.inbox,
      kind: MozeAttentionKind.approval,
      reason: MozeAttentionReason.approvalRequest,
      eventId: 'approval:$id',
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      conversationTitle: title,
      at: _msDate(row['at']),
      unread: row['unread'] == true,
      messageId: messageId,
      requestId: requestId,
      requester: _opt(row['requester']) ?? _opt(row['fromName']) ?? _opt(from['name']),
      capability: _opt(row['capability']) ?? _opt(card['tool']) ?? _opt(card['requestType']),
      scope: _opt(row['scope']) ?? _opt(card['scope']) ?? _opt(card['subtitle']) ?? _opt(row['text']),
      expiresAt: expiresAt,
      expired: expired,
      reasonDetail: _opt(kindRaw),
    ));
  }

  // 3. Workbench: failed/interrupted tasks, failed notices, waiting tasks and
  // host-side draft reviews.
  final taskByScope = <String, Map<String, Object?>>{};
  final taskByThread = <String, Map<String, Object?>>{};
  for (final task in workbenchTasks) {
    final botId = _str(task['botId']);
    final threadId = _str(task['threadId']);
    if (threadId.isEmpty) continue;
    taskByScope['$botId|$threadId'] = task;
    taskByThread.putIfAbsent(threadId, () => task);
  }
  String botNameOf(String botId, String? hint) =>
      _opt(hint) ?? _opt(botNameFor?.call(botId)) ?? botId;

  // Task row state: waiting / failed / interrupted only. Running, parked,
  // done, older and idle are normal work and never create attention items.
  for (final task in workbenchTasks) {
    final status = _str(task['status']);
    if (status != 'waiting' && status != 'failed' && status != 'interrupted') {
      continue;
    }
    final botId = _str(task['botId']);
    final threadId = _str(task['threadId']);
    if (botId.isEmpty && threadId.isEmpty) continue;
    final hint = _opt(task['title']);
    final title = _threadTitle(botId, '', threadId, hint, threadTitleFor);
    final updated = _msDate(task['updated'] ?? task['started']);
    if (status == 'waiting') {
      if (approvalScopes.contains('$botId||$threadId') ||
          approvalScopes.contains('$botId|$threadId')) {
        continue;
      }
      raw.add(MozeAttentionItem(
        workspace: workspace,
        deviceId: deviceId,
        deviceLabel: deviceLabel,
        source: MozeAttentionSource.workbench,
        kind: MozeAttentionKind.approval,
        reason: MozeAttentionReason.taskWaiting,
        eventId: 'task-waiting:${task['updated'] ?? '0'}',
        botId: botId,
        groupId: '',
        threadId: threadId,
        conversationTitle: title,
        at: updated,
        unread: task['unread'] == true,
        requester: botNameOf(botId, _opt(task['botName'])),
        scope: hint ?? title,
        taskStatus: status,
        runId: _opt(task['runId']),
        turnId: _opt(task['turnId']),
      ));
    } else {
      raw.add(MozeAttentionItem(
        workspace: workspace,
        deviceId: deviceId,
        deviceLabel: deviceLabel,
        source: MozeAttentionSource.workbench,
        kind: MozeAttentionKind.task,
        reason: status == 'failed'
            ? MozeAttentionReason.taskFailed
            : MozeAttentionReason.taskInterrupted,
        eventId: 'task:$status:${task['updated'] ?? '0'}',
        botId: botId,
        groupId: '',
        threadId: threadId,
        conversationTitle: title,
        at: updated,
        snoozable: true,
        taskStatus: status,
        step: _opt(task['step']),
        runId: _opt(task['runId']),
        turnId: _opt(task['turnId']),
      ));
    }
  }

  // Failed task notices identify distinct past runs in one conversation.
  final failedNoticeScopes = <String>{};
  for (final notice in workbenchNotices) {
    final id = _opt(notice['id']);
    if (id == null || notice['success'] != false || notice['read'] == true) {
      continue;
    }
    final botId = _str(notice['botId']);
    final threadId = _str(notice['threadId']);
    if (botId.isEmpty && threadId.isEmpty) continue;
    failedNoticeScopes.add('$botId|$threadId');
    final task = taskByScope['$botId|$threadId'] ?? taskByThread[threadId];
    final title = _threadTitle(
        botId, '', threadId, _opt(task?['title']), threadTitleFor);
    raw.add(MozeAttentionItem(
      workspace: workspace,
      deviceId: deviceId,
      deviceLabel: deviceLabel,
      source: MozeAttentionSource.workbench,
      kind: MozeAttentionKind.task,
      reason: MozeAttentionReason.taskFailed,
      eventId: 'notice:$id',
      botId: botId,
      groupId: '',
      threadId: threadId,
      conversationTitle: title,
      at: _msDate(notice['at']),
      noticeId: id,
      snoozable: true,
      taskStatus: 'failed',
      runId: _opt(notice['runId']),
      turnId: _opt(notice['turnId']),
    ));
  }

  // A failed task row duplicates the newest failed notice for the same run.
  if (failedNoticeScopes.isNotEmpty) {
    raw.removeWhere((item) =>
        item.kind == MozeAttentionKind.task &&
        item.noticeId == null &&
        item.taskStatus == 'failed' &&
        failedNoticeScopes.contains('${item.botId}|${item.threadId}'));
  }

  for (final review in workbenchReviews) {
    final botId = _str(review['botId']);
    final threadId = _str(review['threadId']);
    if (botId.isEmpty && threadId.isEmpty) continue;
    final task = taskByScope['$botId|$threadId'] ?? taskByThread[threadId];
    final hint = _opt(task?['title']) ?? _opt(review['title']);
    final title = _threadTitle(botId, '', threadId, hint, threadTitleFor);
    final expiresAt = _msDate(review['expires'] ?? review['expiresAt']);
    final expired = review['expired'] == true ||
        (expiresAt != null && !expiresAt.isAfter(now));
    final unknown = review['unknown'] == true;
    raw.add(MozeAttentionItem(
      workspace: workspace,
      deviceId: deviceId,
      deviceLabel: deviceLabel,
      source: MozeAttentionSource.workbench,
      kind: MozeAttentionKind.approval,
      reason: MozeAttentionReason.approvalReview,
      eventId: 'review:$botId:$threadId',
      botId: botId,
      groupId: '',
      threadId: threadId,
      conversationTitle: title,
      at: _msDate(review['at']),
      requester: _opt(review['requester']),
      capability: _opt(review['capability']),
      scope: _opt(review['scope']) ?? hint ?? title,
      expiresAt: expiresAt,
      expired: expired,
      uncertain: unknown,
      taskStatus: unknown ? 'unknown' : 'review',
      reasonDetail: 'review',
    ));
  }

  final unique = <String, MozeAttentionItem>{};
  for (final item in raw) {
    unique.putIfAbsent(item.dedupeKey, () => item);
  }
  final items = unique.values.toList()
    ..sort((a, b) {
      final cmp = (b.at?.millisecondsSinceEpoch ?? 0)
          .compareTo(a.at?.millisecondsSinceEpoch ?? 0);
      if (cmp != 0) return cmp;
      final kindCmp = a.kind.index.compareTo(b.kind.index);
      if (kindCmp != 0) return kindCmp;
      return a.eventId.compareTo(b.eventId);
    });
  return List.unmodifiable(items);
}

/// One row per workspace + device + conversation. Counts stay separate.
List<MozeAttentionConversation> mozeGroupAttentionItems(
    Iterable<MozeAttentionItem> items) {
  final groups = <String, List<MozeAttentionItem>>{};
  for (final item in items) {
    final key =
        '${item.workspace}\u0000${item.deviceId}\u0000${item.conversationKey}';
    groups.putIfAbsent(key, () => <MozeAttentionItem>[]).add(item);
  }
  final result = <MozeAttentionConversation>[];
  for (final entry in groups.entries) {
    final rows = entry.value.toList()
      ..sort((a, b) => (b.at?.millisecondsSinceEpoch ?? 0)
          .compareTo(a.at?.millisecondsSinceEpoch ?? 0));
    final first = rows.first;
    DateTime? latest;
    for (final row in rows) {
      if (row.at != null && (latest == null || row.at!.isAfter(latest))) {
        latest = row.at;
      }
    }
    var rawTitle = '';
    for (final row in rows) {
      final candidate = row.conversationTitle.trim();
      if (candidate.isNotEmpty) {
        rawTitle = candidate;
        break;
      }
    }
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : first.threadId.isNotEmpty
            ? first.threadId
            : first.botId.isNotEmpty
                ? first.botId
                : 'Conversation';
    final messages =
        rows.where((row) => row.kind == MozeAttentionKind.message).length;
    final approvals =
        rows.where((row) => row.kind == MozeAttentionKind.approval).length;
    final tasks =
        rows.where((row) => row.kind == MozeAttentionKind.task).length;
    result.add(MozeAttentionConversation(
      key: entry.key,
      workspace: first.workspace,
      deviceId: first.deviceId,
      deviceLabel: first.deviceLabel,
      botId: first.botId,
      groupId: first.groupId,
      threadId: first.threadId,
      title: title,
      items: List.unmodifiable(rows),
      latestAt: latest,
      unread: rows.where((row) => row.unread).length,
      messages: messages,
      approvals: approvals,
      tasks: tasks,
      pending: messages + tasks,
    ));
  }
  result.sort((a, b) {
    final cmp = (b.latestAt?.millisecondsSinceEpoch ?? 0)
        .compareTo(a.latestAt?.millisecondsSinceEpoch ?? 0);
    if (cmp != 0) return cmp;
    return a.key.compareTo(b.key);
  });
  return List.unmodifiable(result);
}

String mozeAttentionTitle(MozeAttentionItem item, {required bool zh}) {
  return switch (item.reason) {
    MozeAttentionReason.messageAwaiting =>
      zh ? '消息发送结果待确认' : 'Message needs confirmation',
    MozeAttentionReason.messageDueUnsent =>
      zh ? '消息到期仍未发送' : 'Message still unsent',
    MozeAttentionReason.messageFailed =>
      zh ? '消息未送达' : 'Message not delivered',
    MozeAttentionReason.approvalRequest =>
      zh ? '需要你批准的请求' : 'Approval needed',
    MozeAttentionReason.approvalReview => item.uncertain
        ? (zh ? '核对手机写入结果' : 'Check the phone’s draft write')
        : (zh ? '手机补写等待你确认' : 'Draft awaiting your approval'),
    MozeAttentionReason.taskWaiting =>
      zh ? '任务等待你确认' : 'Task needs your confirmation',
    MozeAttentionReason.taskFailed => zh ? '任务失败' : 'Task failed',
    MozeAttentionReason.taskInterrupted =>
      zh ? '任务已中断' : 'Task was interrupted',
  };
}

String mozeAttentionNextStep(MozeAttentionItem item, {required bool zh}) {
  if (item.expired) {
    return zh
        ? '此请求已过期，无法继续确认。请回原会话重新发起。'
        : 'This request expired and can no longer be approved. Ask again in the conversation.';
  }
  return switch (item.reason) {
    MozeAttentionReason.messageAwaiting => zh
        ? '打开会话核对结果，不要直接重发。'
        : 'Open the conversation and verify before resending.',
    MozeAttentionReason.messageDueUnsent =>
      zh ? '打开会话继续发送或撤回。' : 'Open the conversation to send or cancel it.',
    MozeAttentionReason.messageFailed =>
      zh ? '打开会话查看原因后重试。' : 'Open the conversation to review and retry.',
    MozeAttentionReason.approvalRequest => zh
        ? '在原会话中查看并决定是否批准。'
        : 'Review the request in the original conversation.',
    MozeAttentionReason.approvalReview =>
      zh ? '打开任务会话审核草稿。' : 'Open the task conversation to review the draft.',
    MozeAttentionReason.taskWaiting =>
      zh ? '打开会话确认。' : 'Open the conversation to confirm.',
    MozeAttentionReason.taskFailed =>
      zh ? '打开运行记录定位失败步骤。' : 'Open the run record to find the failed step.',
    MozeAttentionReason.taskInterrupted =>
      zh ? '打开运行记录核对中断位置。' : 'Open the run record to check where it stopped.',
  };
}

String mozeAttentionRequester(MozeAttentionItem item, {required bool zh}) {
  final raw = item.requester?.trim();
  if (raw != null && raw.isNotEmpty) return raw;
  return switch (item.reason) {
    MozeAttentionReason.approvalReview => zh ? '已配对手机' : 'Paired phone',
    MozeAttentionReason.approvalRequest ||
    MozeAttentionReason.taskWaiting =>
      zh ? '助手' : 'Assistant',
    _ => '',
  };
}

String mozeAttentionCapability(MozeAttentionItem item, {required bool zh}) {
  final raw = item.capability?.trim();
  if (raw != null && raw.isNotEmpty) return raw;
  return switch (item.reason) {
    MozeAttentionReason.approvalRequest => zh ? '工具或操作' : 'Tool or action',
    MozeAttentionReason.approvalReview => item.uncertain
        ? (zh ? '核对草稿写入' : 'Check draft write')
        : (zh ? '写入草稿' : 'Draft edit'),
    MozeAttentionReason.taskWaiting => zh ? '任务确认' : 'Task confirmation',
    _ => zh ? '操作' : 'Action',
  };
}

String mozeAttentionScope(MozeAttentionItem item, {required bool zh}) {
  final raw = item.scope?.trim();
  if (raw != null && raw.isNotEmpty) return raw;
  return item.conversationTitle.trim().isNotEmpty
      ? item.conversationTitle.trim()
      : (zh ? '当前会话' : 'This conversation');
}

String mozeAttentionDevice(MozeAttentionItem item, {required bool zh}) {
  final raw = item.deviceLabel.trim();
  return raw.isNotEmpty ? raw : (zh ? '本机' : 'This device');
}

String mozeAttentionWhen(DateTime? at, DateTime now, MozeInboxText text) {
  if (at == null) return '';
  String two(int n) => '$n'.padLeft(2, '0');
  final clock = '${two(at.hour)}:${two(at.minute)}';
  final dayDiff = DateTime.utc(now.year, now.month, now.day)
      .difference(DateTime.utc(at.year, at.month, at.day))
      .inDays;
  if (dayDiff == 0) return '${text('Today', '今天')} $clock';
  if (dayDiff == 1) return '${text('Yesterday', '昨天')} $clock';
  return '${at.year}/${two(at.month)}/${two(at.day)} $clock';
}

String mozeAttentionTimeShort(DateTime? at, DateTime now, MozeInboxText text) =>
    at == null
        ? ''
        : mozeInboxTime(at.millisecondsSinceEpoch, now, text);

String mozeSnoozeUntilText(
    DateTime until, DateTime now, MozeInboxText text) {
  String two(int n) => '$n'.padLeft(2, '0');
  final clock = '${two(until.hour)}:${two(until.minute)}';
  final sameDay =
      until.year == now.year && until.month == now.month && until.day == now.day;
  if (sameDay) return '${text('Today', '今天')} $clock';
  final sameYear = until.year == now.year;
  final date = sameYear
      ? '${until.month}/${until.day}'
      : '${until.year}/${until.month}/${until.day}';
  return '$date $clock';
}

String mozeAttentionDeliveryDetail(MozeAttentionItem item, {required bool zh}) {
  return switch (item.reasonDetail) {
    'paused' => zh ? '发送已暂停' : 'Delivery paused',
    'refused' => zh ? '服务端已拒绝' : 'Refused by the server',
    'conflict' => zh ? '待核对内容冲突' : 'Conflicting content needs review',
    'verify_unavailable' => zh ? '暂时无法核对发送状态' : 'Send status could not be verified',
    'timeout' => zh ? '等待回执超时' : 'Receipt timed out',
    'unconfirmed' => zh ? '未收到确认回执' : 'No confirmation receipt',
    'unknown' => zh ? '发送状态未知' : 'Send status unknown',
    _ => '',
  };
}

String mozeAttentionSearchText(MozeAttentionItem item, {required bool zh}) {
  return [
    mozeAttentionTitle(item, zh: zh),
    item.conversationTitle,
    item.preview ?? '',
    mozeAttentionRequester(item, zh: zh),
    mozeAttentionCapability(item, zh: zh),
    mozeAttentionScope(item, zh: zh),
    mozeAttentionDevice(item, zh: zh),
    mozeAttentionNextStep(item, zh: zh),
    mozeAttentionDeliveryDetail(item, zh: zh),
  ].join(' ').toLowerCase();
}

String mozeAttentionItemKey(MozeAttentionItem item) =>
    '${item.eventId}@${item.botId}|${item.groupId}|${item.threadId}';

MozeAttentionUnavailableReason mozeClassifyAttentionOpenFailure(Object error) {
  if (error is MozeAttentionUnavailable) return error.reason;
  final text = error is PlatformException
      ? '${error.code} ${error.message ?? ''}'
      : '$error';
  final lower = text.toLowerCase();
  if (lower.contains('revoke') ||
      lower.contains('forbidden') ||
      lower.contains('unauthori') ||
      lower.contains('403') ||
      lower.contains('grant') ||
      lower.contains('permission')) {
    return MozeAttentionUnavailableReason.revoked;
  }
  if (lower.contains('no such') ||
      lower.contains('not found') ||
      lower.contains('404') ||
      lower.contains('missing') ||
      lower.contains('deleted') ||
      lower.contains('archived') ||
      lower.contains('gone')) {
    return MozeAttentionUnavailableReason.deleted;
  }
  return MozeAttentionUnavailableReason.offline;
}

class MozeSnoozeRecord {
  const MozeSnoozeRecord({required this.untilMs, required this.durationMs});

  final int untilMs;
  final int durationMs;

  /// A backwards clock jump cannot extend a snooze past its own duration.
  bool activeAt(int nowMs) {
    final left = untilMs - nowMs;
    return left > 0 &&
        durationMs > 0 &&
        durationMs <= mozeMaxSnoozeDuration.inMilliseconds &&
        left <= durationMs;
  }

  Map<String, Object?> toRecord() => {'until': untilMs, 'duration': durationMs};

  static MozeSnoozeRecord? parse(Object? raw) {
    if (raw is! Map) return null;
    final until = raw['until'];
    final duration = raw['duration'];
    if (until is! num || duration is! num || !until.isFinite || !duration.isFinite) {
      return null;
    }
    final u = until.toInt();
    final d = duration.toInt();
    if (u <= 0 || d <= 0 || d > mozeMaxSnoozeDuration.inMilliseconds) return null;
    return MozeSnoozeRecord(untilMs: u, durationMs: d);
  }
}

/// Holds only in-memory source snapshots plus local snooze display records.
/// Snoozing never mutates a task, approval or message and never syncs.
class MozeAttentionController extends ChangeNotifier {
  MozeAttentionController({
    String workspace = 'local',
    String deviceId = 'local',
    String deviceLabel = '',
    DateTime Function()? clock,
    MethodChannel? channel,
  })  : _workspace = workspace,
        _deviceId = deviceId,
        _deviceLabel = deviceLabel,
        _clock = clock ?? DateTime.now,
        _channel = channel ?? mozeFrontendChannel;

  String _workspace;
  String _deviceId;
  String _deviceLabel;
  final DateTime Function() _clock;
  final MethodChannel _channel;
  MozeAttentionTitleResolver? _threadTitleFor;
  MozeAttentionBotResolver? _botNameFor;

  List<MozeDeliveryEntry> _deliveries = const [];
  bool _deliveriesReady = false;
  bool _deliveriesLoading = false;
  DateTime? _deliveriesUpdatedAt;

  List<Map<String, Object?>> _inbox = const [];
  MozeAttentionSourceStatus _inboxStatus = MozeAttentionSourceStatus.idle;
  String? _inboxError;
  DateTime? _inboxUpdatedAt;
  bool _inboxLoading = false;

  List<Map<String, Object?>> _tasks = const [];
  List<Map<String, Object?>> _notices = const [];
  List<Map<String, Object?>> _reviews = const [];
  MozeAttentionSourceStatus _workbenchStatus = MozeAttentionSourceStatus.idle;
  String? _workbenchError;
  DateTime? _workbenchUpdatedAt;
  bool _workbenchLoading = false;

  final Map<String, MozeSnoozeRecord> _snoozes = {};
  bool _snoozeLoaded = false;
  bool _snoozeLoading = false;
  Future<void>? _snoozeLoad;
  bool _disposed = false;

  String get workspace => _workspace;
  String get deviceId => _deviceId;
  String get deviceLabel => _deviceLabel;
  DateTime now() => _clock();

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void updateResolvers({
    MozeAttentionTitleResolver? threadTitleFor,
    MozeAttentionBotResolver? botNameFor,
  }) {
    _threadTitleFor = threadTitleFor;
    _botNameFor = botNameFor;
  }

  void configure({
    required String workspace,
    required String deviceId,
    required String deviceLabel,
  }) {
    if (_workspace == workspace &&
        _deviceId == deviceId &&
        _deviceLabel == deviceLabel) {
      return;
    }
    _workspace = workspace;
    _deviceId = deviceId;
    _deviceLabel = deviceLabel;
    _deliveries = const [];
    _deliveriesReady = false;
    _deliveriesLoading = false;
    _deliveriesUpdatedAt = null;
    _inbox = const [];
    _inboxStatus = MozeAttentionSourceStatus.idle;
    _inboxError = null;
    _inboxUpdatedAt = null;
    _inboxLoading = false;
    _tasks = const [];
    _notices = const [];
    _reviews = const [];
    _workbenchStatus = MozeAttentionSourceStatus.idle;
    _workbenchError = null;
    _workbenchUpdatedAt = null;
    _workbenchLoading = false;
    _notify();
  }

  void beginDeliveriesLoading() {
    _deliveriesLoading = true;
    _notify();
  }

  void beginInboxLoading() {
    _inboxLoading = true;
    _notify();
  }

  void beginWorkbenchLoading() {
    _workbenchLoading = true;
    _notify();
  }

  void updateDeliveries(List<MozeDeliveryEntry> entries) {
    _deliveries = List.unmodifiable(
        entries.where((entry) => entry.workspace == _workspace));
    _deliveriesReady = true;
    _deliveriesLoading = false;
    _deliveriesUpdatedAt = _clock();
    _pruneSnoozes();
    _notify();
  }

  /// A successful read replaces the previous inbox list completely, so an
  /// item the peer already resolved disappears. A failed read keeps the last
  /// successful list marked stale; it never becomes an empty "all handled".
  void updateInbox(Map<String, Object?>? snapshot, {String? error}) {
    _inboxLoading = false;
    final raw = snapshot?['needsYou'];
    final failure = error ??
        (snapshot?['error'] is String && (snapshot!['error'] as String).isNotEmpty
            ? snapshot['error'] as String
            : null);
    if (snapshot != null && raw is List && failure == null) {
      _inbox = [
        for (final row in raw)
          if (row is Map) Map<String, Object?>.from(row),
      ];
      _inboxStatus = MozeAttentionSourceStatus.ready;
      _inboxError = null;
      _inboxUpdatedAt = _clock();
    } else {
      _inboxError = failure ?? 'unavailable';
      if (_inboxStatus == MozeAttentionSourceStatus.ready ||
          _inboxStatus == MozeAttentionSourceStatus.stale) {
        _inboxStatus = MozeAttentionSourceStatus.stale;
      } else {
        _inboxStatus = MozeAttentionSourceStatus.failed;
        _inbox = const [];
      }
    }
    _pruneSnoozes();
    _notify();
  }

  /// A successful workbench read replaces tasks, notices and reviews. A failed
  /// read keeps the previous snapshot marked stale.
  void updateWorkbench(Map<String, Object?>? snapshot, {String? error}) {
    _workbenchLoading = false;
    final rawTasks = snapshot?['tasks'];
    final failure = error ??
        (snapshot?['error'] is String && (snapshot!['error'] as String).isNotEmpty
            ? snapshot['error'] as String
            : null);
    if (snapshot != null && rawTasks is List && failure == null) {
      _tasks = _mapList(rawTasks);
      _notices = _mapList(snapshot['notices']);
      _reviews = _mapList(snapshot['reviews']);
      _workbenchStatus = MozeAttentionSourceStatus.ready;
      _workbenchError = null;
      _workbenchUpdatedAt = _clock();
    } else {
      _workbenchError = failure ?? 'unavailable';
      if (_workbenchStatus == MozeAttentionSourceStatus.ready ||
          _workbenchStatus == MozeAttentionSourceStatus.stale) {
        _workbenchStatus = MozeAttentionSourceStatus.stale;
      } else {
        _workbenchStatus = MozeAttentionSourceStatus.failed;
        _tasks = const [];
        _notices = const [];
        _reviews = const [];
      }
    }
    _pruneSnoozes();
    _notify();
  }

  Map<MozeAttentionSource, MozeAttentionSourceState> sourceStates() {
    MozeAttentionSourceStatus base(
            MozeAttentionSourceStatus current, bool loading, bool ready) =>
        loading &&
                (current == MozeAttentionSourceStatus.idle ||
                    current == MozeAttentionSourceStatus.loading)
            ? MozeAttentionSourceStatus.loading
            : current;
    return {
      MozeAttentionSource.messages: MozeAttentionSourceState(
        status: base(
            _deliveriesReady
                ? MozeAttentionSourceStatus.ready
                : MozeAttentionSourceStatus.idle,
            _deliveriesLoading,
            _deliveriesReady),
        updatedAt: _deliveriesUpdatedAt,
        loading: _deliveriesLoading,
      ),
      MozeAttentionSource.inbox: MozeAttentionSourceState(
        status: base(_inboxStatus, _inboxLoading, _inboxStatus == MozeAttentionSourceStatus.ready),
        error: _inboxError,
        updatedAt: _inboxUpdatedAt,
        loading: _inboxLoading,
      ),
      MozeAttentionSource.workbench: MozeAttentionSourceState(
        status: base(_workbenchStatus, _workbenchLoading,
            _workbenchStatus == MozeAttentionSourceStatus.ready),
        error: _workbenchError,
        updatedAt: _workbenchUpdatedAt,
        loading: _workbenchLoading,
      ),
    };
  }

  bool get hasStaleSources =>
      sourceStates().values.any((state) => state.notUpdated);

  bool get hasLoadingSources => sourceStates().values.any((state) =>
      state.loading ||
      state.status == MozeAttentionSourceStatus.idle ||
      state.status == MozeAttentionSourceStatus.loading);

  List<MozeAttentionItem> items({DateTime? at}) => liveItems(at: at);

  List<MozeAttentionItem> liveItems({DateTime? at}) =>
      mozeBuildAttentionItems(
        workspace: _workspace,
        deviceId: _deviceId,
        deviceLabel: _deviceLabel,
        deliveries: _deliveries,
        inboxNeedsYou: _inbox,
        workbenchTasks: _tasks,
        workbenchNotices: _notices,
        workbenchReviews: _reviews,
        now: at ?? _clock(),
        threadTitleFor: _threadTitleFor,
        botNameFor: _botNameFor,
      );

  bool isSnoozed(MozeAttentionItem item, int nowMs) {
    if (!item.snoozable) return false;
    final record = _snoozes[item.dedupeKey];
    return record != null && record.activeAt(nowMs);
  }

  DateTime? snoozedUntil(MozeAttentionItem item, {DateTime? at}) {
    final nowMs = (at ?? _clock()).millisecondsSinceEpoch;
    if (!isSnoozed(item, nowMs)) return null;
    return DateTime.fromMillisecondsSinceEpoch(_snoozes[item.dedupeKey]!.untilMs);
  }

  List<MozeAttentionConversation> conversations({
    MozeAttentionKind? cause,
    bool snoozedOnly = false,
    String query = '',
    bool zh = false,
    DateTime? at,
  }) {
    final moment = at ?? _clock();
    final nowMs = moment.millisecondsSinceEpoch;
    final needle = query.trim().toLowerCase();
    final items = liveItems(at: moment).where((item) {
      if (cause != null && item.kind != cause) return false;
      final snoozed = isSnoozed(item, nowMs);
      if (snoozedOnly != snoozed) return false;
      if (needle.isNotEmpty &&
          !mozeAttentionSearchText(item, zh: zh).contains(needle)) {
        return false;
      }
      return true;
    }).toList();
    return mozeGroupAttentionItems(items);
  }

  MozeAttentionCounts counts({
    bool zh = false,
    DateTime? at,
    Set<MozeAttentionSource>? sources,
  }) {
    final moment = at ?? _clock();
    final nowMs = moment.millisecondsSinceEpoch;
    final active = <MozeAttentionItem>[];
    var snoozed = 0;
    for (final item in liveItems(at: moment)) {
      if (sources != null && !sources.contains(item.source)) continue;
      if (isSnoozed(item, nowMs)) {
        snoozed++;
      } else {
        active.add(item);
      }
    }
    return MozeAttentionCounts(
      items: active.length,
      conversations: mozeGroupAttentionItems(active).length,
      unread: active.where((item) => item.unread).length,
      pending:
          active.where((item) => item.kind != MozeAttentionKind.approval).length,
      approvals:
          active.where((item) => item.kind == MozeAttentionKind.approval).length,
      messages:
          active.where((item) => item.kind == MozeAttentionKind.message).length,
      tasks: active.where((item) => item.kind == MozeAttentionKind.task).length,
      snoozed: snoozed,
    );
  }

  /// Hidden with zero layout cost when there is nothing to handle and
  /// nothing snoozed. If a previously loaded source goes stale, keep the entry
  /// visible with an honest "not updated" state instead of claiming everything
  /// is handled. A source that never loaded is not advertised in the list; the
  /// attention view and the home connection states report it honestly.
  bool get showsAttention {
    final current = counts();
    if (current.items > 0 || current.snoozed > 0) return true;
    return sourceStates()
        .values
        .any((state) => state.status == MozeAttentionSourceStatus.stale);
  }

  Future<void> ensureSnoozesLoaded() {
    if (_snoozeLoaded) return Future<void>.value();
    return _snoozeLoad ??= _loadSnoozes();
  }

  Future<void> _loadSnoozes() async {
    _snoozeLoading = true;
    _notify();
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': mozeAttentionSnoozeKey},
      ).timeout(const Duration(seconds: 4), onTimeout: () => null);
      if (raw != null && raw['v'] == 1 && raw['items'] is Map) {
        for (final entry in (raw['items'] as Map).entries) {
          final key = '${entry.key}';
          final record = MozeSnoozeRecord.parse(entry.value);
          if (key.isNotEmpty && key.length <= 400 && record != null) {
            _snoozes[key] = record;
          }
        }
      }
    } catch (e, st) {
          // Best effort. The snooze still works in memory for this session.
          mozeLog.warn('moze_attention_center', 'caught exception in moze_attention_center.parse', e, st);
        } finally {
      _snoozeLoaded = true;
      _snoozeLoading = false;
      _snoozeLoad = null;
      _pruneSnoozes();
      _notify();
    }
  }

  bool get snoozeLoaded => _snoozeLoaded;
  bool get snoozeLoading => _snoozeLoading;

  Future<void> snooze(
    MozeAttentionItem item, {
    Duration duration = mozeSnoozeDuration,
  }) async {
    if (!item.snoozable) return;
    final ms = duration.inMilliseconds;
    if (ms <= 0 || ms > mozeMaxSnoozeDuration.inMilliseconds) return;
    final nowMs = _clock().millisecondsSinceEpoch;
    _snoozes[item.dedupeKey] =
        MozeSnoozeRecord(untilMs: nowMs + ms, durationMs: ms);
    _notify();
    await _persistSnoozes();
  }

  Future<void> unsnooze(MozeAttentionItem item) async {
    if (_snoozes.remove(item.dedupeKey) == null) return;
    _notify();
    await _persistSnoozes();
  }

  Future<void> _persistSnoozes() async {
    if (!_snoozeLoaded) return;
    final state = <String, Object?>{
      'v': 1,
      'items': {
        for (final entry in _snoozes.entries)
          entry.key: entry.value.toRecord(),
      },
    };
    try {
      await _channel.invokeMethod<void>(
        'saveWidgetState',
        {'key': mozeAttentionSnoozeKey, 'state': state},
      ).timeout(const Duration(seconds: 4));
    } catch (e, st) {
          // Local display preference only; in-memory snooze remains active.
          mozeLog.warn('moze_attention_center', 'caught exception in moze_attention_center.Duration', e, st);
        }
  }

  void _pruneSnoozes() {
    if (!_snoozeLoaded || _snoozes.isEmpty) return;
    final liveKeys =
        liveItems(at: _clock()).map((item) => item.dedupeKey).toSet();
    final prefix = '$_workspace\u0000$_deviceId\u0000';
    var changed = false;
    _snoozes.removeWhere((key, _) {
      if (!key.startsWith(prefix)) return false;
      final parts = key.split('\u0000');
      final eventId =
          parts.length >= 4 ? parts.sublist(3).join('\u0000') : '';
      final bool sourceReady;
      if (eventId.startsWith('message:')) {
        sourceReady = _deliveriesReady;
      } else if (eventId.startsWith('notice:') ||
          eventId.startsWith('task:') ||
          eventId.startsWith('task-waiting:') ||
          eventId.startsWith('review:')) {
        sourceReady = _workbenchStatus == MozeAttentionSourceStatus.ready ||
            _workbenchStatus == MozeAttentionSourceStatus.stale;
      } else {
        sourceReady = false;
      }
      if (!sourceReady || liveKeys.contains(key)) return false;
      changed = true;
      return true;
    });
    if (changed) unawaited(_persistSnoozes());
  }
}

bool _isZh(MozeInboxText text) => text('en', 'zh') == 'zh';

String mozeAttentionSourceLabel(
  MozeAttentionSource source, {
  required bool zh,
}) =>
    switch (source) {
      MozeAttentionSource.messages => zh ? '消息' : 'Messages',
      MozeAttentionSource.inbox => zh ? '授权' : 'Approvals',
      MozeAttentionSource.workbench => zh ? '任务' : 'Tasks',
    };

String mozeAttentionSourceStateText(
  MozeAttentionSource source,
  MozeAttentionSourceState state, {
  required bool zh,
}) {
  final label = mozeAttentionSourceLabel(source, zh: zh);
  if (state.status == MozeAttentionSourceStatus.stale) {
    return zh
        ? '$label来源未更新，显示上次结果。'
        : '$label source not updated — showing the last result.';
  }
  if (state.status == MozeAttentionSourceStatus.failed) {
    return zh ? '$label来源不可用，尚未检查。' : '$label source unavailable — not checked.';
  }
  return '';
}

/// Conversation-list entry. Hidden with zero layout cost when nothing needs
/// attention and every source is up to date.
enum MozeAttentionEntryScope { all, outsideInbox }

class MozeAttentionEntry extends StatelessWidget {
  const MozeAttentionEntry({
    super.key,
    required this.text,
    required this.counts,
    required this.sourceStates,
    required this.onOpen,
    this.offline = false,
    this.onVerifyWorkspace,
    this.scope = MozeAttentionEntryScope.all,
  });

  final MozeInboxText text;
  final MozeAttentionCounts counts;
  final Map<MozeAttentionSource, MozeAttentionSourceState> sourceStates;
  final VoidCallback onOpen;
  final bool offline;
  final MozeAttentionEntryScope scope;

  /// Read-only workspace recheck (message receipts, answer state, file landing).
  final VoidCallback? onVerifyWorkspace;

  @override
  Widget build(BuildContext context) {
    final zh = _isZh(text);
    final stale = sourceStates.values.where((state) => state.notUpdated).length;
    final loading = sourceStates.values
        .any((state) => state.loading || state.status == MozeAttentionSourceStatus.loading);
    final hasActive = counts.items > 0;
    final hasSnoozed = counts.snoozed > 0;
    if (!hasActive && !hasSnoozed && stale == 0) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final attention = MozeStyle.color(context, MozeTone.attention);
    late final String title;
    late final String subtitle;
    if (hasActive) {
      final outsideInbox = scope == MozeAttentionEntryScope.outsideInbox;
      title = outsideInbox
          ? (zh
              ? '工作台与待发消息 · ${counts.items} 项待确认'
              : counts.items == 1
                  ? 'Tasks & sends · 1 needs review'
                  : 'Tasks & sends · ${counts.items} need review')
          : (zh
              ? '${counts.items} 件需要你处理'
              : counts.items == 1
                  ? '1 thing needs you'
                  : '${counts.items} things need you');
      final parts = outsideInbox
          ? <String>[
              if (counts.tasks > 0)
                text('${counts.tasks} tasks', '${counts.tasks} 项任务'),
              if (counts.messages > 0)
                text('${counts.messages} queued sends',
                    '${counts.messages} 条待发消息'),
              if (counts.approvals > 0)
                text('${counts.approvals} approvals',
                    '${counts.approvals} 项待审批'),
              text('Not counted in Inbox filters', '不计入下方收件箱筛选'),
            ]
          : <String>[
              text('${counts.unread} unread', '未读 ${counts.unread}'),
              text('${counts.pending} pending', '待处理 ${counts.pending}'),
              text('${counts.approvals} approvals',
                  '待审批 ${counts.approvals}'),
              if (hasSnoozed)
                text('${counts.snoozed} snoozed', '已延后 ${counts.snoozed}'),
            ];
      subtitle = parts.join(' · ');
    } else if (hasSnoozed) {
      title = zh
          ? '${counts.snoozed} 条已延后提醒'
          : counts.snoozed == 1
              ? '1 snoozed reminder'
              : '${counts.snoozed} snoozed reminders';
      subtitle = text('View or cancel snooze', '查看或取消延后');
    } else {
      title = text('Attention status not fully updated',
          '待处理状态未完整更新');
      subtitle = text('Some sources did not respond. Tap to check.',
          '部分来源未响应，点按查看。');
    }
    final notes = <String>[
      if (stale > 0)
        text('Some sources not updated', '部分来源未更新'),
      if (offline) text('Workspace offline', '工作区离线'),
      if (loading) text('Updating…', '正在更新…'),
    ];
    final semantics = [title, subtitle, ...notes].join(', ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        label: semantics,
        onTap: onOpen,
        excludeSemantics: true,
        child: Material(
          color: SurfaceLevel.card.colorOf(scheme),
          shape: AppShape.md,
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
            key: const ValueKey('attention-entry'),
            onTap: onOpen,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(children: [
                  SizedBox.square(
                    dimension: 22,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        AppIcon(
                          hasActive
                              ? Icons.notifications_active_outlined
                              : stale > 0
                                  ? Icons.sync_problem_outlined
                                  : Icons.snooze_outlined,
                          size: 20,
                          color: hasActive
                              ? attention
                              : scheme.onSurfaceVariant,
                        ),
                        if (hasActive)
                          PositionedDirectional(
                            top: -1,
                            end: -2,
                            child: ExcludeSemantics(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: scheme.error,
                                  shape: BoxShape.circle,
                                ),
                                child: const SizedBox.square(dimension: 8),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.subheadline
                              .of(context, emphasized: true),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: MozeStyle.metadata(context),
                        ),
                        if (notes.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              notes.join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: MozeStyle.metadata(context).copyWith(
                                color: stale > 0
                                    ? MozeStyle.color(context, MozeTone.attention)
                                    : null,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  ExcludeSemantics(
                    child: AppIcon(Icons.chevron_right,
                        size: 20, color: scheme.onSurfaceVariant),
                  ),
                ]),
              ),
            ),
              ),
              if (onVerifyWorkspace != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const ValueKey('attention-verify-workspace'),
                      onPressed: onVerifyWorkspace,
                      icon: const Icon(Icons.fact_check_outlined, size: 18),
                      label: Text(text(
                          'Verify this workspace', '核对当前工作区')),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The "Needs me" view: counts, cause filters (all/messages/approvals/tasks),
/// per-conversation rows, honest stale/empty states, approval details and
/// in-app snooze controls.
class MozeAttentionView extends StatefulWidget {
  const MozeAttentionView({
    super.key,
    required this.controller,
    required this.text,
    required this.onRetry,
    required this.onOpenItem,
    required this.onOpenDevices,
    required this.onBackToChats,
    this.query = '',
    this.workspaceOffline = false,
    this.clock,
    this.onVerifyWorkspace,
  });

  final MozeAttentionController controller;
  final MozeInboxText text;
  final VoidCallback onRetry;
  final Future<void> Function(MozeAttentionItem item) onOpenItem;
  final VoidCallback onOpenDevices;
  final VoidCallback onBackToChats;
  final String query;
  final bool workspaceOffline;
  final DateTime Function()? clock;
  final VoidCallback? onVerifyWorkspace;

  @override
  State<MozeAttentionView> createState() => _MozeAttentionViewState();
}

class _MozeAttentionViewState extends State<MozeAttentionView> {
  MozeAttentionKind? _cause;
  bool _showSnoozed = false;
  bool _busy = false;
  MozeAttentionUnavailableReason? _issue;
  String? _issueTitle;
  // Next-item flow: the last opened row and the order it had in the current
  // filter. Resolved/snoozed rows disappear on refresh; the next action finds
  // the nearest still-present row without changing the filter or read state.
  MozeAttentionItem? _lastOpened;
  List<String> _lastOrder = const [];

  DateTime _now() => widget.clock?.call() ?? widget.controller.now();

  List<MozeAttentionItem> _orderedItems(
          List<MozeAttentionConversation> conversations) =>
      [for (final conversation in conversations) ...conversation.items];

  MozeAttentionItem? _nextAfter(List<MozeAttentionItem> items) {
    final opened = _lastOpened;
    if (opened == null || items.isEmpty) return null;
    final openedKey = mozeAttentionItemKey(opened);
    final byKey = <String, MozeAttentionItem>{
      for (final item in items) mozeAttentionItemKey(item): item,
    };
    final anchor = _lastOrder.indexOf(openedKey);
    if (anchor >= 0) {
      for (var i = anchor + 1; i < _lastOrder.length; i++) {
        final hit = byKey[_lastOrder[i]];
        if (hit != null) return hit;
      }
      // A read-only look at the last row has no next item yet; once it is
      // resolved elsewhere and disappears, fall back to the nearest survivor.
      if (byKey.containsKey(openedKey)) return null;
      MozeAttentionItem? best;
      var bestDistance = 1 << 30;
      var bestRank = 1 << 30;
      for (final entry in byKey.entries) {
        if (entry.key == openedKey) continue;
        final index = _lastOrder.indexOf(entry.key);
        if (index < 0) {
          if (best == null) best = entry.value;
          continue;
        }
        final distance = (index - anchor).abs();
        final rank = index > anchor ? 0 : 1;
        if (distance < bestDistance ||
            (distance == bestDistance && rank < bestRank)) {
          bestDistance = distance;
          bestRank = rank;
          best = entry.value;
        }
      }
      return best;
    }
    for (final item in items) {
      if (mozeAttentionItemKey(item) != openedKey) return item;
    }
    return null;
  }

  Future<void> _open(MozeAttentionItem item) async {
    if (_busy) return;
    final zh = _isZh(widget.text);
    final before = _orderedItems(widget.controller.conversations(
      cause: _cause,
      snoozedOnly: _showSnoozed,
      query: widget.query,
      zh: zh,
      at: _now(),
    ));
    setState(() {
      _busy = true;
      _issue = null;
      _issueTitle = null;
      _lastOpened = item;
      _lastOrder = before.map(mozeAttentionItemKey).toList(growable: false);
    });
    try {
      await widget.onOpenItem(item);
    } catch (error) {
      if (mounted) {
        setState(() {
          _issue = mozeClassifyAttentionOpenFailure(error);
          _issueTitle = mozeAttentionTitle(item, zh: _isZh(widget.text));
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _nextFeedbackText(bool zh, bool unverified) => zh
      ? (unverified
          ? '当前筛选已没有下一项。部分来源仍待核实，不代表全部已处理。'
          : '当前筛选已没有下一项。')
      : (unverified
          ? 'No next item in this filter. Some sources are still unverified, so this does not mean everything is handled.'
          : 'No next item in this filter.');

  Future<void> _snooze(MozeAttentionItem item) async {
    await widget.controller.snooze(item);
    if (mounted) {
      showMozeNotice(
        context,
        _isZh(widget.text)
            ? '已在本应用内延后 1 小时，不会发送系统通知。'
            : 'Snoozed for 1 hour in this app only. No system notification is sent.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.text;
    final zh = _isZh(t);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final now = _now();
        final controller = widget.controller;
        final counts = controller.counts(at: now, zh: zh);
        final states = controller.sourceStates();
        final conversations = controller.conversations(
          cause: _cause,
          snoozedOnly: _showSnoozed,
          query: widget.query,
          zh: zh,
          at: now,
        );
        final scheme = Theme.of(context).colorScheme;
        final staleSources = states.entries
            .where((entry) => entry.value.notUpdated)
            .toList(growable: false);
        final loading = controller.hasLoadingSources;
        final hasQuery = widget.query.trim().isNotEmpty;
        final hasSnoozable =
            controller.items(at: now).any((item) => item.snoozable);
        final causes = <(String, String)>[
          ('all', t('All', '全部')),
          ('message', t('Messages', '消息')),
          ('approval', t('Approvals', '授权')),
          ('task', t('Tasks', '任务')),
        ];
        final causeValue = _cause == null
            ? 'all'
            : _cause == MozeAttentionKind.message
                ? 'message'
                : _cause == MozeAttentionKind.approval
                    ? 'approval'
                    : 'task';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.workspaceOffline)
              _BannerCard(
                key: const ValueKey('attention-workspace-offline'),
                icon: Icons.cloud_off_outlined,
                tone: MozeTone.error,
                title: t('Workspace offline', '工作区离线'),
                message: t(
                  'Items below come from the last update. Reconnect to refresh.',
                  '以下事项来自上次更新。重新连接后再刷新。',
                ),
                actions: [
                  if (widget.onVerifyWorkspace != null)
                    TextButton(
                      key: const ValueKey('attention-verify-workspace'),
                      onPressed: widget.onVerifyWorkspace,
                      child: Text(t('Verify this workspace', '核对当前工作区')),
                    ),
                  TextButton(
                    key: const ValueKey('attention-offline-retry'),
                    onPressed: widget.onRetry,
                    child: Text(t('Retry', '重试')),
                  ),
                  TextButton(
                    key: const ValueKey('attention-check-connection'),
                    onPressed: widget.onOpenDevices,
                    child: Text(t('Check connection', '检查连接')),
                  ),
                ],
              ),
            if (_issue != null) _issueCard(context, zh),
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _CountChip(
                    key: const ValueKey('attention-count-unread'),
                    label: t('Unread', '未读'),
                    value: counts.unread,
                    text: t,
                  ),
                  _CountChip(
                    key: const ValueKey('attention-count-pending'),
                    label: t('Pending', '待处理'),
                    value: counts.pending,
                    text: t,
                  ),
                  _CountChip(
                    key: const ValueKey('attention-count-approvals'),
                    label: t('Approvals', '待审批'),
                    value: counts.approvals,
                    text: t,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SegmentedControl<String>(
                segments: causes,
                value: causeValue,
                keyFor: (id) => ValueKey('attention-cause-$id'),
                onChanged: (id) {
                  setState(() {
                    _cause = switch (id) {
                      'message' => MozeAttentionKind.message,
                      'approval' => MozeAttentionKind.approval,
                      'task' => MozeAttentionKind.task,
                      _ => null,
                    };
                  });
                },
              ),
            ),
            if (counts.snoozed > 0 || _showSnoozed)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('attention-toggle-snoozed'),
                  onPressed: () => setState(() => _showSnoozed = !_showSnoozed),
                  icon: AppIcon(
                      _showSnoozed ? Icons.arrow_back : Icons.snooze_outlined,
                      size: 18),
                  label: Text(
                    _showSnoozed
                        ? t('Back to active (${counts.items})',
                            '返回待处理 (${counts.items})')
                        : t('View snoozed (${counts.snoozed})',
                            '查看已延后 (${counts.snoozed})'),
                  ),
                ),
              ),
            for (final entry in staleSources)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _WarningLine(
                  key: ValueKey('attention-stale-${entry.key.name}'),
                  message: mozeAttentionSourceStateText(entry.key, entry.value,
                      zh: zh),
                  retryLabel: t('Retry', '重试'),
                  onRetry: widget.onRetry,
                ),
              ),
            if (_lastOpened != null)
              Builder(builder: (context) {
                final next = _nextAfter(_orderedItems(conversations));
                final unverified = widget.workspaceOffline ||
                    staleSources.isNotEmpty ||
                    loading;
                if (next != null) {
                  final nextLabel = [
                    mozeAttentionTitle(next, zh: zh),
                    if (next.conversationTitle.trim().isNotEmpty)
                      next.conversationTitle.trim(),
                  ].join(' · ');
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      key: const ValueKey('attention-next-bar'),
                      color: SurfaceLevel.card.colorOf(scheme),
                      shape: AppShape.md,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          alignment: WrapAlignment.spaceBetween,
                          children: [
                            Text(
                              '${t('Next in this filter', '当前筛选的下一项')}: $nextLabel',
                              style: MozeStyle.metadata(context)
                                  .copyWith(color: scheme.onSurface),
                            ),
                            FilledButton.tonal(
                              key: const ValueKey('attention-next-item'),
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_open(next)),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 40),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12),
                              ),
                              child: Text(t('Next item', '下一项')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _nextFeedbackText(zh, unverified),
                      key: const ValueKey('attention-next-feedback'),
                      style: MozeStyle.metadata(context),
                    ),
                  ),
                );
              }),
            if (hasSnoozable || counts.snoozed > 0 || _showSnoozed)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  t(
                    'Snooze only hides the reminder in this app. It does not change the task, approval or message, and no system notification is sent.',
                    '延后仅在本应用内隐藏提醒，不会更改任务、授权或消息状态，也不会发送系统通知。',
                  ),
                  key: const ValueKey('attention-snooze-note'),
                  style: MozeStyle.metadata(context),
                ),
              ),
            ListenableBuilder(
              listenable: MozeFollowUpReminderStore.shared,
              builder: (remCtx, _) {
                final due = MozeFollowUpReminderStore.shared.dueAttentionItems(
                  now: now,
                );
                if (due.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: MozeReminderListSection(
                    store: MozeFollowUpReminderStore.shared,
                    includeFuture: false,
                    onOpenReminder: (rem) {
                      MozeFollowUpReminderStore.shared
                          .markArrived(rem.reminderId);
                      final src = rem.source;
                      if (src.threadId?.isNotEmpty == true) {
                        unawaited(widget.onOpenItem(MozeAttentionItem(
                          workspace: src.workspace,
                          deviceId: src.deviceId ?? 'local',
                          deviceLabel: '',
                          source: MozeAttentionSource.messages,
                          kind: MozeAttentionKind.message,
                          reason: MozeAttentionReason.messageAwaiting,
                          eventId: rem.reminderId,
                          botId: src.botId ?? '',
                          groupId: src.groupId ?? '',
                          threadId: src.threadId!,
                          conversationTitle: rem.title,
                          messageId: src.messageId,
                          runId: src.runId,
                        )));
                      }
                    },
                  ),
                );
              },
            ),
            if (conversations.isEmpty &&
                MozeFollowUpReminderStore.shared.dueAttentionItems(now: now).isEmpty)
              _empty(context, counts, states, loading, staleSources.isNotEmpty,
                  hasQuery)
            else if (conversations.isNotEmpty)
              for (final conversation in conversations)
                _conversationCard(context, conversation, now, zh, t, scheme),
          ],
        );
      },
    );
  }

  Widget _issueCard(BuildContext context, bool zh) {
    final t = widget.text;
    final reason = _issue!;
    final (title, message, actionLabel, IconData icon) = switch (reason) {
      MozeAttentionUnavailableReason.deleted => (
          t('This item is no longer available', '该事项已不存在'),
          t(
            'It may already have been handled or removed in the original conversation.',
            '它可能已在原会话中处理或被删除。',
          ),
          t('Refresh', '刷新'),
          Icons.inventory_2_outlined,
        ),
      MozeAttentionUnavailableReason.offline => (
          t('Workspace is offline', '工作区离线'),
          t(
            'Moze could not reach this workspace, so the target could not be opened. Reconnect and try again.',
            '暂时无法连接该工作区，未能打开目标。请重新连接后再试。',
          ),
          t('Retry', '重试'),
          Icons.cloud_off_outlined,
        ),
      MozeAttentionUnavailableReason.revoked => (
          t('Access was revoked', '授权已撤销'),
          t(
            'This device no longer has access to that workspace. Reconnect or pair it again to continue.',
            '本机已无法访问该工作区。请重新连接或配对后再继续。',
          ),
          t('Manage devices', '管理设备'),
          Icons.link_off_outlined,
        ),
    };
    return _BannerCard(
      key: const ValueKey('attention-open-issue'),
      icon: icon,
      tone: MozeTone.attention,
      title: title,
      message: [
        if (_issueTitle != null && _issueTitle!.isNotEmpty) _issueTitle!,
        message,
      ].join(' · '),
      actions: [
        TextButton(
          key: const ValueKey('attention-issue-retry'),
          onPressed: () {
            if (reason == MozeAttentionUnavailableReason.revoked) {
              widget.onOpenDevices();
            } else {
              setState(() {
                _issue = null;
                _issueTitle = null;
              });
              widget.onRetry();
            }
          },
          child: Text(actionLabel),
        ),
        if (reason == MozeAttentionUnavailableReason.offline)
          TextButton(
            key: const ValueKey('attention-issue-devices'),
            onPressed: widget.onOpenDevices,
            child: Text(t('Check connection', '检查连接')),
          ),
        TextButton(
          key: const ValueKey('attention-issue-back'),
          onPressed: () {
            setState(() {
              _issue = null;
              _issueTitle = null;
            });
            widget.onBackToChats();
          },
          child: Text(t('Back to chats', '返回会话列表')),
        ),
      ],
    );
  }

  Widget _empty(
    BuildContext context,
    MozeAttentionCounts counts,
    Map<MozeAttentionSource, MozeAttentionSourceState> states,
    bool loading,
    bool stale,
    bool hasQuery,
  ) {
    final t = widget.text;
    if (hasQuery) {
      return MozeFeedback(
        icon: Icons.search_off_outlined,
        title: t('No matching items', '没有匹配的事项'),
      );
    }
    if (_showSnoozed) {
      if (_cause != null) {
        return MozeFeedback(
          icon: Icons.snooze_outlined,
          title: t('No snoozed items in this category', '该分类下没有已延后事项'),
          actionLabel: t('Show all', '查看全部'),
          onAction: () => setState(() => _cause = null),
        );
      }
      return MozeFeedback(
        icon: Icons.snooze_outlined,
        title: t('No snoozed reminders', '没有已延后的提醒'),
        actionLabel: t('Back to active', '返回待处理'),
        onAction: () => setState(() => _showSnoozed = false),
      );
    }
    if (counts.items == 0) {
      if (stale || (loading && counts.snoozed == 0)) {
        if (!stale && loading) {
          return MozeFeedback(
            kind: MozeFeedbackKind.loading,
            title: t('Checking what needs you…', '正在检查待处理事项…'),
            message: t(
              'Wait for every source before assuming everything is handled.',
              '请等待各来源返回，暂不能视为已全部处理。',
            ),
          );
        }
        return MozeFeedback(
          error: true,
          icon: Icons.sync_problem_outlined,
          title: t('Some sources could not be updated',
              '部分来源未能更新'),
          message: t(
            'This is not a confirmation that everything is handled. Retry to check again.',
            '这不代表所有事项都已处理。请重试以重新检查。',
          ),
          actionLabel: t('Retry', '重试'),
          actionKey: const ValueKey('attention-empty-retry'),
          onAction: widget.onRetry,
        );
      }
      if (counts.snoozed > 0) {
        return MozeFeedback(
          icon: Icons.snooze_outlined,
          title: t('Nothing else needs you right now', '目前没有其他需要你处理的事项'),
          message: t(
            'Snoozed reminders stay hidden in this app until they are due again.',
            '已延后的提醒会在到期前隐藏在本应用内。',
          ),
          actionLabel: t('View snoozed', '查看已延后'),
          onAction: () => setState(() => _showSnoozed = true),
        );
      }
      return MozeFeedback(
        icon: Icons.task_alt_outlined,
        title: t('Nothing needs you right now', '目前没有需要你处理的事项'),
        message: t(
          'Queued messages and running tasks stay out of this list until they need action.',
          '正常排队的消息和运行中的任务不会出现在这里，直到确实需要你处理。',
        ),
      );
    }
    if (_cause != null) {
      return MozeFeedback(
        icon: Icons.filter_alt_off_outlined,
        title: t('No items in this category', '该分类下没有事项'),
        actionLabel: t('Show all', '查看全部'),
        onAction: () => setState(() => _cause = null),
      );
    }
    return MozeFeedback(
      icon: Icons.task_alt_outlined,
      title: t('Nothing else needs you right now', '目前没有其他需要你处理的事项'),
      actionLabel: counts.snoozed > 0
          ? t('View snoozed', '查看已延后')
          : null,
      onAction: counts.snoozed > 0
          ? () => setState(() => _showSnoozed = true)
          : null,
    );
  }

  Widget _conversationCard(
    BuildContext context,
    MozeAttentionConversation conversation,
    DateTime now,
    bool zh,
    MozeInboxText t,
    ColorScheme scheme,
  ) {
    final device = conversation.deviceLabel.trim().isNotEmpty
        ? conversation.deviceLabel
        : (zh ? '本机' : 'This device');
    final latest = mozeAttentionWhen(conversation.latestAt, now, t);
    final counts = [
      t('${conversation.unread} unread', '未读 ${conversation.unread}'),
      t('${conversation.pending} pending', '待处理 ${conversation.pending}'),
      t('${conversation.approvals} approvals', '待审批 ${conversation.approvals}'),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        key: ValueKey(
            'attention-conversation-${conversation.botId}|${conversation.groupId}|${conversation.threadId}'),
        color: SurfaceLevel.card.colorOf(scheme),
        shape: AppShape.md,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                conversation.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.subheadline.of(context, emphasized: true),
              ),
              const SizedBox(height: 2),
              Text(
                [device, if (latest.isNotEmpty) latest].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: MozeStyle.metadata(context),
              ),
              const SizedBox(height: 2),
              Text(
                counts,
                key: ValueKey(
                    'attention-conversation-counts-${conversation.botId}|${conversation.groupId}|${conversation.threadId}'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: MozeStyle.metadata(context),
              ),
              const SizedBox(height: 6),
              for (final item in conversation.items)
                _itemTile(context, item, now, zh, t, scheme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _itemTile(
    BuildContext context,
    MozeAttentionItem item,
    DateTime now,
    bool zh,
    MozeInboxText t,
    ColorScheme scheme,
  ) {
    final key = mozeAttentionItemKey(item);
    final title = mozeAttentionTitle(item, zh: zh);
    final device = mozeAttentionDevice(item, zh: zh);
    final when = mozeAttentionWhen(item.at, now, t);
    final snoozedUntil = widget.controller.snoozedUntil(item, at: now);
    final tone = item.expired
        ? MozeTone.error
        : switch (item.kind) {
            MozeAttentionKind.message => item.reason ==
                    MozeAttentionReason.messageAwaiting
                ? MozeTone.attention
                : MozeTone.error,
            MozeAttentionKind.approval => MozeTone.attention,
            MozeAttentionKind.task => MozeTone.error,
          };
    final icon = switch (item.kind) {
      MozeAttentionKind.message => switch (item.reason) {
          MozeAttentionReason.messageAwaiting => Icons.help_outline,
          MozeAttentionReason.messageDueUnsent => Icons.schedule_send_outlined,
          _ => Icons.error_outline,
        },
      MozeAttentionKind.approval => item.expired
          ? Icons.event_busy_outlined
          : Icons.verified_user_outlined,
      MozeAttentionKind.task => item.reason == MozeAttentionReason.taskInterrupted
          ? Icons.pause_circle_outline
          : Icons.error_outline,
    };
    final deliveryDetail = mozeAttentionDeliveryDetail(item, zh: zh);
    final actionLabel = switch (item.kind) {
      MozeAttentionKind.message =>
        item.reason == MozeAttentionReason.messageAwaiting
            ? t('Verify in conversation', '去会话核对')
            : t('Open conversation', '打开会话'),
      MozeAttentionKind.approval => item.expired
          ? t('Expired', '已过期')
          : t('Review approval', '查看授权'),
      MozeAttentionKind.task => item.reason == MozeAttentionReason.taskWaiting
          ? t('Open conversation', '打开会话')
          : t('Open run record', '查看运行记录'),
    };
    final canOpen = !item.expired;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        container: true,
        child: DecoratedBox(
          key: ValueKey('attention-item-$key'),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: .38),
            borderRadius: BorderRadius.circular(AppCorner.sm),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: AppIcon(icon,
                          size: 19,
                          color: MozeStyle.color(context, tone),
                          semanticLabel: title),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                title,
                                style: MozeStyle.title(context).copyWith(
                                  fontSize: 15,
                                  color: scheme.onSurface,
                                ),
                              ),
                              if (item.expired)
                                MozeStatusLabel(t('Expired', '已过期'),
                                    tone: MozeTone.error),
                              if (snoozedUntil != null)
                                MozeStatusLabel(t('Snoozed', '已延后'),
                                    tone: MozeTone.neutral),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${t('Source device', '来源设备')}: $device · ${when.isEmpty ? t('Time unknown', '时间未知') : when}',
                            key: ValueKey('attention-meta-$key'),
                            style: MozeStyle.metadata(context),
                          ),
                          if (item.preview != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              '“${item.preview}”',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: MozeStyle.metadata(context).copyWith(
                                color: scheme.onSurfaceVariant,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ],
                          if (item.step != null)
                            Text(
                              t('Step: ${item.step}', '步骤：${item.step}'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: MozeStyle.metadata(context),
                            ),
                          if (deliveryDetail.isNotEmpty)
                            Text(
                              deliveryDetail,
                              style: MozeStyle.metadata(context).copyWith(
                                color: MozeStyle.color(context, tone),
                              ),
                            ),
                          if (item.kind == MozeAttentionKind.approval) ...[
                            const SizedBox(height: 3),
                            Text(
                              '${t('Requester', '申请方')}: ${mozeAttentionRequester(item, zh: zh)}',
                              key: ValueKey('attention-requester-$key'),
                              style: MozeStyle.metadata(context)
                                  .copyWith(color: scheme.onSurface),
                            ),
                            Text(
                              '${t('Capability', '能力')}: ${mozeAttentionCapability(item, zh: zh)}',
                              key: ValueKey('attention-capability-$key'),
                              style: MozeStyle.metadata(context)
                                  .copyWith(color: scheme.onSurface),
                            ),
                            Text(
                              '${t('Scope', '范围')}: ${mozeAttentionScope(item, zh: zh)}',
                              key: ValueKey('attention-scope-$key'),
                              style: MozeStyle.metadata(context)
                                  .copyWith(color: scheme.onSurface),
                            ),
                          ],
                          if (snoozedUntil != null)
                            Text(
                              t(
                                'Snoozed in this app until ${mozeSnoozeUntilText(snoozedUntil, now, t)}. No system notification will be sent.',
                                '已在本应用内延后至 ${mozeSnoozeUntilText(snoozedUntil, now, t)}，不会发送系统通知。',
                              ),
                              key: ValueKey('attention-snoozed-until-$key'),
                              style: MozeStyle.metadata(context),
                            ),
                          const SizedBox(height: 2),
                          Text(
                            '${t('Next step', '下一步')}: ${mozeAttentionNextStep(item, zh: zh)}',
                            key: ValueKey('attention-next-$key'),
                            style: MozeStyle.metadata(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.tonal(
                      key: ValueKey('attention-open-$key'),
                      onPressed: canOpen && !_busy ? () => unawaited(_open(item)) : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(48, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: Text(actionLabel, textAlign: TextAlign.center),
                    ),
                    if (item.snoozable && snoozedUntil == null)
                      TextButton(
                        key: ValueKey('attention-snooze-$key'),
                        onPressed: _busy ? null : () => unawaited(_snooze(item)),
                        child: Text(t('Snooze 1 hour', '稍后 1 小时')),
                      ),
                    if (item.snoozable && snoozedUntil != null)
                      TextButton(
                        key: ValueKey('attention-unsnooze-$key'),
                        onPressed: _busy
                            ? null
                            : () => unawaited(widget.controller.unsnooze(item)),
                        child: Text(t('Cancel snooze', '取消延后')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({
    super.key,
    required this.label,
    required this.value,
    required this.text,
  });

  final String label;
  final int value;
  final MozeInboxText text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: '$label $value',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: context.raisedSurfaceLevel.colorOf(scheme),
          shape: AppShape.full,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Text(
            '$label $value',
            style: MozeStyle.metadata(context).copyWith(
              color: scheme.onSurface,
              fontFeatures: MozeStyle.figures,
            ),
          ),
        ),
      ),
    );
  }
}

class _WarningLine extends StatelessWidget {
  const _WarningLine({
    super.key,
    required this.message,
    required this.retryLabel,
    required this.onRetry,
  });

  final String message;
  final String retryLabel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AppIcon(Icons.sync_problem_outlined,
              size: 18, color: MozeStyle.color(context, MozeTone.attention)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: MozeStyle.metadata(context).copyWith(color: scheme.onSurface),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: Text(retryLabel),
          ),
        ],
      ),
    );
  }
}

class _BannerCard extends StatelessWidget {
  const _BannerCard({
    super.key,
    required this.icon,
    required this.tone,
    required this.title,
    required this.message,
    required this.actions,
  });

  final IconData icon;
  final MozeTone tone;
  final String title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = MozeStyle.color(context, tone);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Color.alphaBlend(
            color.withValues(alpha: .08), SurfaceLevel.card.colorOf(scheme)),
        shape: AppShape.md,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: AppIcon(icon, size: 20, color: color),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: AppTextStyle.subheadline
                                .of(context, emphasized: true)),
                        if (message.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(message, style: MozeStyle.metadata(context)),
                        ],
                      ],
                    ),
                  ),
                ),
              ]),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: actions,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
