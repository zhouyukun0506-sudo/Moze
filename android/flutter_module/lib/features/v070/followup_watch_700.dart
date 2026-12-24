// Moze 0.7.0 (700) F4 follow-up evidence cases + F5 change watchers.
import 'dart:convert';

enum MozeFollowUpCategory { oweThem, waitingThem, waitingDeviceOrRun }

enum MozeFollowUpStatus {
  suggested,
  active,
  newReply,
  fulfilled,
  cancelled,
  snoozed,
  unknown
}

class MozeFollowUpCase {
  const MozeFollowUpCase({
    required this.id,
    required this.workspace,
    required this.category,
    required this.title,
    required this.deliverable,
    required this.dueAtMs,
    required this.createdAtMs,
    this.counterpartName,
    this.counterpartAddress,
    this.counterpartAccountId,
    this.counterpartThreadId,
    this.sourceBotId,
    this.sourceThreadId,
    this.sourceMessageId,
    this.evidenceKind = 'external_confirmation',
    this.evidenceSourceId,
    this.status = MozeFollowUpStatus.suggested,
    this.completionReason,
    this.reminderId,
    this.legacyCancelIfReplied = false,
    this.muted = false,
    this.snoozeUntilMs,
    this.allowedAccounts = const [],
    this.allowedThreadIds = const [],
    this.allowedDeviceIds = const [],
    this.deliverableName,
    this.deliverableDigest,
    this.projectId,
  });
  final String id;
  final String workspace;
  final MozeFollowUpCategory category;
  final String title;
  final String deliverable;
  final int dueAtMs;
  final int createdAtMs;
  final String? counterpartName;
  final String? counterpartAddress;
  final String? counterpartAccountId;
  final String? counterpartThreadId;
  final String? sourceBotId;
  final String? sourceThreadId;
  final String? sourceMessageId;
  final String
      evidenceKind; // external_confirmation | file_received | device_receipt | manual
  final String? evidenceSourceId;
  final MozeFollowUpStatus status;
  final String? completionReason;
  final String? reminderId;
  final bool legacyCancelIfReplied;
  final bool muted;
  final int? snoozeUntilMs;
  final List<String> allowedAccounts;
  final List<String> allowedThreadIds;
  final List<String> allowedDeviceIds;
  final String? deliverableName;
  final String? deliverableDigest;
  final String? projectId;

  MozeFollowUpCase copyWith({
    MozeFollowUpCategory? category,
    String? title,
    String? deliverable,
    int? dueAtMs,
    String? counterpartName,
    String? counterpartAddress,
    String? counterpartAccountId,
    String? counterpartThreadId,
    String? sourceBotId,
    String? sourceThreadId,
    String? sourceMessageId,
    bool clearSourceLink = false,
    bool replaceSourceLink = false,
    String? evidenceKind,
    String? evidenceSourceId,
    MozeFollowUpStatus? status,
    String? completionReason,
    String? reminderId,
    bool? muted,
    int? snoozeUntilMs,
    bool clearSnooze = false,
    bool? legacyCancelIfReplied,
    List<String>? allowedAccounts,
    List<String>? allowedThreadIds,
    List<String>? allowedDeviceIds,
    String? deliverableName,
    String? deliverableDigest,
    String? projectId,
    bool clearCounterpartName = false,
    bool clearCounterpartAddress = false,
    bool clearCounterpartAccount = false,
    bool clearCounterpartThread = false,
    bool clearEvidenceSource = false,
    bool clearDeliverableName = false,
    bool clearDeliverableDigest = false,
    bool clearProject = false,
  }) =>
      MozeFollowUpCase(
        id: id,
        workspace: workspace,
        category: category ?? this.category,
        title: title ?? this.title,
        deliverable: deliverable ?? this.deliverable,
        dueAtMs: dueAtMs ?? this.dueAtMs,
        createdAtMs: createdAtMs,
        counterpartName: clearCounterpartName
            ? null
            : (counterpartName ?? this.counterpartName),
        counterpartAddress: clearCounterpartAddress
            ? null
            : (counterpartAddress ?? this.counterpartAddress),
        counterpartAccountId: clearCounterpartAccount
            ? null
            : (counterpartAccountId ?? this.counterpartAccountId),
        counterpartThreadId: clearCounterpartThread
            ? null
            : (counterpartThreadId ?? this.counterpartThreadId),
        sourceBotId: clearSourceLink
            ? null
            : replaceSourceLink
                ? sourceBotId
                : (sourceBotId ?? this.sourceBotId),
        sourceThreadId: clearSourceLink
            ? null
            : replaceSourceLink
                ? sourceThreadId
                : (sourceThreadId ?? this.sourceThreadId),
        sourceMessageId: clearSourceLink
            ? null
            : replaceSourceLink
                ? sourceMessageId
                : (sourceMessageId ?? this.sourceMessageId),
        evidenceKind: evidenceKind ?? this.evidenceKind,
        evidenceSourceId: clearEvidenceSource
            ? null
            : (evidenceSourceId ?? this.evidenceSourceId),
        status: status ?? this.status,
        completionReason: completionReason ?? this.completionReason,
        reminderId: reminderId ?? this.reminderId,
        legacyCancelIfReplied:
            legacyCancelIfReplied ?? this.legacyCancelIfReplied,
        muted: muted ?? this.muted,
        snoozeUntilMs:
            clearSnooze ? null : (snoozeUntilMs ?? this.snoozeUntilMs),
        allowedAccounts: allowedAccounts ?? this.allowedAccounts,
        allowedThreadIds: allowedThreadIds ?? this.allowedThreadIds,
        allowedDeviceIds: allowedDeviceIds ?? this.allowedDeviceIds,
        deliverableName: clearDeliverableName
            ? null
            : (deliverableName ?? this.deliverableName),
        deliverableDigest: clearDeliverableDigest
            ? null
            : (deliverableDigest ?? this.deliverableDigest),
        projectId: clearProject ? null : (projectId ?? this.projectId),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'category': category.name,
        'title': title,
        'deliverable': deliverable,
        'dueAtMs': dueAtMs,
        'createdAtMs': createdAtMs,
        if (counterpartName != null) 'counterpartName': counterpartName,
        if (counterpartAddress != null)
          'counterpartAddress': counterpartAddress,
        if (counterpartAccountId != null)
          'counterpartAccountId': counterpartAccountId,
        if (counterpartThreadId != null)
          'counterpartThreadId': counterpartThreadId,
        if (sourceBotId != null) 'sourceBotId': sourceBotId,
        if (sourceThreadId != null) 'sourceThreadId': sourceThreadId,
        if (sourceMessageId != null) 'sourceMessageId': sourceMessageId,
        'evidenceKind': evidenceKind,
        if (evidenceSourceId != null) 'evidenceSourceId': evidenceSourceId,
        'status': status.name,
        if (completionReason != null) 'completionReason': completionReason,
        if (reminderId != null) 'reminderId': reminderId,
        'legacyCancelIfReplied': legacyCancelIfReplied,
        'muted': muted,
        if (snoozeUntilMs != null) 'snoozeUntilMs': snoozeUntilMs,
        'allowedAccounts': allowedAccounts,
        'allowedThreadIds': allowedThreadIds,
        'allowedDeviceIds': allowedDeviceIds,
        if (deliverableName != null) 'deliverableName': deliverableName,
        if (deliverableDigest != null) 'deliverableDigest': deliverableDigest,
        if (projectId != null) 'projectId': projectId,
      };

  static MozeFollowUpCase? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    if (id is! String || ws is! String) return null;
    int mi(String k) => raw[k] is num ? (raw[k] as num).toInt() : 0;
    return MozeFollowUpCase(
      id: id,
      workspace: ws,
      category: MozeFollowUpCategory.values.firstWhere(
          (c) => c.name == raw['category'],
          orElse: () => MozeFollowUpCategory.waitingThem),
      title: raw['title'] is String ? raw['title'] as String : '',
      deliverable:
          raw['deliverable'] is String ? raw['deliverable'] as String : '',
      dueAtMs: mi('dueAtMs'),
      createdAtMs: mi('createdAtMs'),
      counterpartName: raw['counterpartName'] is String
          ? raw['counterpartName'] as String
          : null,
      counterpartAddress: raw['counterpartAddress'] is String
          ? raw['counterpartAddress'] as String
          : null,
      counterpartAccountId: raw['counterpartAccountId'] is String
          ? raw['counterpartAccountId'] as String
          : null,
      counterpartThreadId: raw['counterpartThreadId'] is String
          ? raw['counterpartThreadId'] as String
          : null,
      sourceBotId:
          raw['sourceBotId'] is String ? raw['sourceBotId'] as String : null,
      sourceThreadId: raw['sourceThreadId'] is String
          ? raw['sourceThreadId'] as String
          : null,
      sourceMessageId: raw['sourceMessageId'] is String
          ? raw['sourceMessageId'] as String
          : null,
      evidenceKind: raw['evidenceKind'] is String
          ? raw['evidenceKind'] as String
          : 'external_confirmation',
      evidenceSourceId: raw['evidenceSourceId'] is String
          ? raw['evidenceSourceId'] as String
          : null,
      status: MozeFollowUpStatus.values.firstWhere(
          (s) => s.name == raw['status'],
          orElse: () => MozeFollowUpStatus.suggested),
      completionReason: raw['completionReason'] is String
          ? raw['completionReason'] as String
          : null,
      reminderId:
          raw['reminderId'] is String ? raw['reminderId'] as String : null,
      legacyCancelIfReplied: raw['legacyCancelIfReplied'] == true,
      muted: raw['muted'] == true,
      snoozeUntilMs: raw['snoozeUntilMs'] is num
          ? (raw['snoozeUntilMs'] as num).toInt()
          : null,
      allowedAccounts: raw['allowedAccounts'] is List
          ? (raw['allowedAccounts'] as List)
              .whereType<String>()
              .toList(growable: false)
          : const [],
      allowedThreadIds: raw['allowedThreadIds'] is List
          ? (raw['allowedThreadIds'] as List)
              .whereType<String>()
              .toList(growable: false)
          : const [],
      allowedDeviceIds: raw['allowedDeviceIds'] is List
          ? (raw['allowedDeviceIds'] as List)
              .whereType<String>()
              .toList(growable: false)
          : const [],
      deliverableName: raw['deliverableName'] is String
          ? raw['deliverableName'] as String
          : null,
      deliverableDigest: raw['deliverableDigest'] is String
          ? raw['deliverableDigest'] as String
          : null,
      projectId: raw['projectId'] is String ? raw['projectId'] as String : null,
    );
  }
}

class MozeEvidenceEvent {
  const MozeEvidenceEvent({
    required this.id,
    required this.kind,
    required this.atMs,
    this.workspace = 'local',
    this.accountId,
    this.threadId,
    this.senderName,
    this.senderAddress,
    this.fromAssistant = false,
    this.autoReply = false,
    this.isCc = false,
    this.subject,
    this.text = '',
    this.fileDigest,
    this.deliverableName,
    this.revoked = false,
    this.offline = false,
    this.deviceId,
    this.fromDeviceId,
    this.fileVersion,
    this.sourceId,
  });
  final String id;
  final String
      kind; // chat_message | email | chat_message | file_received | device_receipt | manual | call | read_receipt
  final int atMs;
  final String workspace;
  final String? accountId;
  final String? threadId;
  final String? senderName;
  final String? senderAddress;
  final bool fromAssistant;
  final bool autoReply;
  final bool isCc;
  final String? subject;
  final String text;
  final String? fileDigest;
  final String? deliverableName;
  final bool revoked;
  final bool offline;
  final String? deviceId;
  final String? fromDeviceId;
  final String? fileVersion;
  final String? sourceId;
}

class MozeFollowUpEvaluation {
  const MozeFollowUpEvaluation({
    required this.caseId,
    required this.status,
    required this.reason,
    required this.acceptedEvidenceIds,
    required this.ignoredEvidenceIds,
    this.awaitingEvidence = false,
  });
  final String caseId;
  final MozeFollowUpStatus status;
  final String reason;
  final List<String> acceptedEvidenceIds;
  final List<String> ignoredEvidenceIds;
  final bool awaitingEvidence;
}

/// Conservative confirmation-text check for externally visible replies.
/// Negated / deferred phrases ("尚未确认", "无法确认", "稍后确认", "待确认",
/// "收到，稍后答复") never count as a promise being kept.
bool mozeIsExternalConfirmationText(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return false;
  final negativeOrDeferred = RegExp(
      r'尚未确认|还未确认|还没确认|未确认|没有确认|没确认|无法确认|不能确认|未能确认|确认不了|'
      r'暂未确认|暂不确认|暂缓确认|待确认|待核实|需要确认|需确认|请确认|确认中|'
      r'稍后确认|晚点确认|回头确认|改天确认|明天确认|之后确认|再确认|核实后确认|确认后再|'
      r'不确认|还没定|未定|不确定|不知道|还没答复|未答复|稍后答复|稍后回复|晚点回复|'
      r'回头再说|晚些回复|收到[，,。!！\s]*$|收到[，,。!！\s]*(?:了)?[，,。!！\s]*(?:稍后|晚点|回头)|'
      r'\b(?:not\s+(?:yet\s+)?confirmed|unconfirmed|cannot\s+confirm|can.t\s+confirm|'
      r'unable\s+to\s+confirm|still\s+confirming|pending\s+confirmation|'
      r'awaiting\s+confirmation|confirm(?:\s+this)?\s+later|will\s+(?:check\s+and\s+)?confirm|'
      r'will\s+get\s+back|not\s+(?:yet\s+)?decided|tentative|need\s+to\s+confirm|'
      r'needs\s+confirmation|please\s+confirm|once\s+confirmed|after\s+confirming)\b',
      caseSensitive: false);
  if (negativeOrDeferred.hasMatch(text)) return false;
  return RegExp(
          r'已确认|确认收到|确认无误|已交付|已发送|已付款|已到账|已下单|已完成|已办妥|'
          r'可以交付|已经交付|已经确认|没有问题|没问题[，,。!！\s]*(?:已|可以)?确认?|'
          r'\b(?:confirmed|approved|delivered|completed|paid|done)\b',
          caseSensitive: false)
      .hasMatch(text);
}

String? _normDigest(String? value) {
  if (value == null) return null;
  final v = value.trim().toLowerCase();
  if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(v)) return null;
  return v;
}

String _normalizeCounterpart(String? raw) {
  if (raw == null) return '';
  final value = raw.trim();
  if (value.isEmpty) return '';
  final email = RegExp(r'<([^<>\s]+@[^<>\s]+)>').firstMatch(value)?.group(1);
  return (email ?? value).trim().toLowerCase();
}

/// Deterministic evidence evaluation:
/// - Assistant replies in the same thread NEVER fulfill an external waiting
///   case (legacy cancelIfReplied is preserved only for legacy cases).
/// - auto-replies, CC, wrong thread/account, same display name, revoked or
///   offline sources cannot fulfill.
/// - Negated/deferred replies ("尚未确认", "无法确认", "稍后确认", "收到，稍后答复")
///   produce at most newReply and never fulfill.
/// - File arrival must match the bound deliverable name, a real SHA-256 digest
///   and allowed device identity when configured; a filename alone never fulfils.
MozeFollowUpEvaluation mozeEvaluateFollowUpCase(
  MozeFollowUpCase c,
  Iterable<MozeEvidenceEvent> events,
) {
  if (c.status == MozeFollowUpStatus.fulfilled ||
      c.status == MozeFollowUpStatus.cancelled) {
    return MozeFollowUpEvaluation(
        caseId: c.id,
        status: c.status,
        reason: c.completionReason ?? 'final',
        acceptedEvidenceIds: const [],
        ignoredEvidenceIds: const []);
  }
  if (c.status == MozeFollowUpStatus.suggested) {
    return MozeFollowUpEvaluation(
        caseId: c.id,
        status: MozeFollowUpStatus.suggested,
        reason: '建议尚未由用户确认启用，不能自动完成',
        acceptedEvidenceIds: const [],
        ignoredEvidenceIds: const [],
        awaitingEvidence: true);
  }
  final accepted = <String>[];
  final ignored = <String>[];
  // A later source outage must not erase an already verified new reply. The
  // promise is still unfulfilled, so this can never promote to completion.
  var newReply = c.status == MozeFollowUpStatus.newReply;
  var awaiting = false;
  final eventsSorted = events.toList()
    ..sort((a, b) => a.atMs.compareTo(b.atMs));
  for (final e in eventsSorted) {
    if (e.workspace != c.workspace) continue;
    if (e.atMs < c.createdAtMs) continue;
    if (e.revoked || e.offline) {
      ignored.add(e.id);
      awaiting = true;
      continue;
    }
    // Legacy "cancel if assistant replied" keeps old semantics only.
    if (c.legacyCancelIfReplied &&
        e.kind == 'chat_message' &&
        e.fromAssistant &&
        e.threadId == c.sourceThreadId) {
      accepted.add(e.id);
      return MozeFollowUpEvaluation(
          caseId: c.id,
          status: MozeFollowUpStatus.fulfilled,
          reason: 'legacy assistant reply condition',
          acceptedEvidenceIds: accepted,
          ignoredEvidenceIds: ignored);
    }
    if (e.fromAssistant) {
      ignored.add(e.id);
      continue;
    }
    if (e.autoReply || e.isCc) {
      ignored.add(e.id);
      continue;
    }
    if (e.kind == 'read_receipt' ||
        e.kind == 'call' ||
        e.kind == 'chat_message') {
      ignored.add(e.id);
      continue;
    }
    if (c.category == MozeFollowUpCategory.waitingDeviceOrRun) {
      if (e.kind == 'device_receipt') {
        final sourceBound = c.evidenceSourceId == null ||
            e.id == c.evidenceSourceId ||
            e.sourceId == c.evidenceSourceId ||
            e.threadId == c.evidenceSourceId;
        final accountBound = c.allowedAccounts.isEmpty ||
            (e.accountId != null && c.allowedAccounts.contains(e.accountId));
        final device = e.deviceId ?? e.fromDeviceId;
        final deviceBound = c.allowedDeviceIds.isEmpty ||
            (device != null && c.allowedDeviceIds.contains(device));
        if (sourceBound && accountBound && deviceBound) {
          accepted.add(e.id);
          return MozeFollowUpEvaluation(
              caseId: c.id,
              status: MozeFollowUpStatus.fulfilled,
              reason: 'device/task receipt verified',
              acceptedEvidenceIds: accepted,
              ignoredEvidenceIds: ignored);
        }
        ignored.add(e.id);
        continue;
      }
      if (e.kind == 'file_received') {
        final expectedName = c.deliverableName?.trim();
        final actualName = e.deliverableName?.trim();
        final digest = _normDigest(e.fileDigest);
        final expectedDigest = _normDigest(c.deliverableDigest);
        final device = e.deviceId ?? e.fromDeviceId;
        final nameOk = expectedName == null || expectedName.isEmpty
            ? (actualName != null && actualName.isNotEmpty)
            : actualName == expectedName;
        final digestOk =
            expectedDigest != null ? digest == expectedDigest : digest != null;
        final deviceOk = c.allowedDeviceIds.isEmpty ||
            (device != null && c.allowedDeviceIds.contains(device));
        final sourceOk = c.evidenceSourceId == null ||
            e.sourceId == c.evidenceSourceId ||
            e.threadId == c.evidenceSourceId;
        if (nameOk && digestOk && deviceOk && sourceOk) {
          accepted.add(e.id);
          return MozeFollowUpEvaluation(
              caseId: c.id,
              status: MozeFollowUpStatus.fulfilled,
              reason: 'file identity, source and SHA-256 digest verified',
              acceptedEvidenceIds: accepted,
              ignoredEvidenceIds: ignored);
        }
        ignored.add(e.id);
        continue;
      }
      if (c.evidenceKind == 'manual' && e.kind == 'manual') {
        accepted.add(e.id);
        return MozeFollowUpEvaluation(
            caseId: c.id,
            status: MozeFollowUpStatus.fulfilled,
            reason: 'manual evidence confirmed by user',
            acceptedEvidenceIds: accepted,
            ignoredEvidenceIds: ignored);
      }
      ignored.add(e.id);
      continue;
    }
    if (c.category == MozeFollowUpCategory.oweThem) {
      if (e.kind == 'manual' || e.kind == 'device_receipt') {
        accepted.add(e.id);
        return MozeFollowUpEvaluation(
            caseId: c.id,
            status: MozeFollowUpStatus.fulfilled,
            reason: 'manual completion recorded',
            acceptedEvidenceIds: accepted,
            ignoredEvidenceIds: ignored);
      }
      ignored.add(e.id);
      continue;
    }
    // waitingThem: must match bound account + thread/source and evidence kind.
    if (e.kind == 'manual' && c.evidenceKind == 'manual') {
      accepted.add(e.id);
      return MozeFollowUpEvaluation(
          caseId: c.id,
          status: MozeFollowUpStatus.fulfilled,
          reason: 'manual evidence confirmed by user',
          acceptedEvidenceIds: accepted,
          ignoredEvidenceIds: ignored);
    }
    if (c.evidenceKind == 'manual') {
      if (e.kind == 'manual') {
        accepted.add(e.id);
        return MozeFollowUpEvaluation(
            caseId: c.id,
            status: MozeFollowUpStatus.fulfilled,
            reason: 'manual evidence confirmed by user',
            acceptedEvidenceIds: accepted,
            ignoredEvidenceIds: ignored);
      }
      ignored.add(e.id);
      continue;
    }
    if (c.evidenceKind != 'external_confirmation') {
      if (c.evidenceKind == 'file_received' && e.kind == 'file_received') {
        final expectedName = c.deliverableName?.trim();
        final actualName = e.deliverableName?.trim();
        final digest = _normDigest(e.fileDigest);
        final expectedDigest = _normDigest(c.deliverableDigest);
        final device = e.deviceId ?? e.fromDeviceId;
        final nameOk = expectedName == null || expectedName.isEmpty
            ? (actualName != null && actualName.isNotEmpty)
            : actualName == expectedName;
        final digestOk =
            expectedDigest != null ? digest == expectedDigest : digest != null;
        final deviceOk = c.allowedDeviceIds.isEmpty ||
            (device != null && c.allowedDeviceIds.contains(device));
        if (nameOk && digestOk && deviceOk) {
          accepted.add(e.id);
          return MozeFollowUpEvaluation(
              caseId: c.id,
              status: MozeFollowUpStatus.fulfilled,
              reason:
                  'target file identity, source and SHA-256 digest verified',
              acceptedEvidenceIds: accepted,
              ignoredEvidenceIds: ignored);
        }
      }
      ignored.add(e.id);
      continue;
    }
    final hasAccountBinding =
        c.allowedAccounts.isNotEmpty || c.counterpartAccountId != null;
    final hasThreadBinding = c.allowedThreadIds.isNotEmpty ||
        c.counterpartThreadId != null ||
        c.evidenceSourceId != null;
    if (!hasAccountBinding || !hasThreadBinding) {
      // Not bound to a verifiable account/thread: never infer fulfilment.
      awaiting = true;
      ignored.add(e.id);
      continue;
    }
    if (c.allowedAccounts.isNotEmpty &&
        (e.accountId == null || !c.allowedAccounts.contains(e.accountId))) {
      ignored.add(e.id);
      continue;
    }
    if (c.allowedThreadIds.isNotEmpty &&
        (e.threadId == null || !c.allowedThreadIds.contains(e.threadId))) {
      ignored.add(e.id);
      continue;
    }
    if (c.counterpartAccountId != null &&
        e.accountId != c.counterpartAccountId) {
      ignored.add(e.id);
      continue;
    }
    if (c.counterpartThreadId != null && e.threadId != c.counterpartThreadId) {
      ignored.add(e.id);
      continue;
    }
    if (c.counterpartAddress != null &&
        c.counterpartAddress!.trim().isNotEmpty) {
      final expected = _normalizeCounterpart(c.counterpartAddress);
      final actual = _normalizeCounterpart(e.senderAddress ?? e.senderName);
      if (expected.isEmpty || actual != expected) {
        ignored.add(e.id);
        continue;
      }
    }
    if (c.evidenceSourceId != null &&
        e.threadId != c.evidenceSourceId &&
        e.sourceId != c.evidenceSourceId) {
      ignored.add(e.id);
      continue;
    }
    if (c.counterpartName != null &&
        c.allowedThreadIds.isEmpty &&
        c.counterpartThreadId == null &&
        e.senderName != c.counterpartName) {
      ignored.add(e.id);
      continue;
    }
    if (e.kind != 'email' && e.kind != 'manual') {
      ignored.add(e.id);
      continue;
    }
    if (e.kind == 'manual') {
      // Manual evidence is only allowed when the user explicitly configured it.
      ignored.add(e.id);
      continue;
    }
    final text = e.text.trim();
    if (text.isEmpty) {
      ignored.add(e.id);
      continue;
    }
    if (mozeIsExternalConfirmationText(text)) {
      accepted.add(e.id);
      return MozeFollowUpEvaluation(
          caseId: c.id,
          status: MozeFollowUpStatus.fulfilled,
          reason: 'verified confirmation from bound source',
          acceptedEvidenceIds: accepted,
          ignoredEvidenceIds: ignored);
    }
    newReply = true;
    ignored.add(e.id);
  }
  final bound = c.category != MozeFollowUpCategory.waitingThem ||
      c.evidenceKind == 'manual' ||
      ((c.allowedAccounts.isNotEmpty || c.counterpartAccountId != null) &&
          (c.allowedThreadIds.isNotEmpty ||
              c.counterpartThreadId != null ||
              c.evidenceSourceId != null));
  return MozeFollowUpEvaluation(
    caseId: c.id,
    status: newReply
        ? MozeFollowUpStatus.newReply
        : (awaiting ? MozeFollowUpStatus.unknown : c.status),
    reason: newReply
        ? '有新回复，但承诺尚未兑现'
        : awaiting
            ? '来源离线或已撤权，还无法核实'
            : bound
                ? '尚无法核实（不能把未连接当作对方没回）'
                : '尚未绑定可核实的账号与线程，不能判定完成',
    acceptedEvidenceIds: accepted,
    ignoredEvidenceIds: ignored,
    awaitingEvidence: awaiting || !bound || c.evidenceSourceId == null,
  );
}

String mozeDraftFollowUpNudge(MozeFollowUpCase c, {String? replyStyle}) {
  final who = c.counterpartName?.trim();
  final greeting = (who == null || who.isEmpty) ? '你好' : '$who，你好';
  final style = replyStyle?.trim();
  final tone = style == null || style.isEmpty ? '' : '\n（语气偏好：$style）';
  final deliverable = c.deliverableName?.trim().isNotEmpty == true
      ? c.deliverableName!.trim()
      : c.deliverable;
  return '$greeting：\n想跟进一下「$deliverable」，截止时间请参考原约定。方便时请确认当前进度。$tone\n（这是供你修改的催办草稿，Moze 不会自动发送。）';
}

// ---------------------------------------------------------------- F5 watchers

class MozeWatchedFile {
  const MozeWatchedFile({
    required this.path,
    required this.name,
    required this.modifiedMs,
    required this.bytes,
    this.content,
    this.version,
  });
  final String path;
  final String name;
  final int modifiedMs;
  final int bytes;
  final String? content;
  final String? version;
}

class MozeWatchDiffLine {
  const MozeWatchDiffLine({
    required this.location,
    required this.before,
    required this.after,
    this.column,
    this.truncated = false,
  });
  final String location;
  final String before;
  final String after;
  final String? column;
  final bool truncated;
  Map<String, Object?> toJson() => {
        'location': location,
        'before': before,
        'after': after,
        if (column != null) 'column': column,
        'truncated': truncated
      };
  static MozeWatchDiffLine? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final location = raw['location'];
    final before = raw['before'];
    final after = raw['after'];
    if (location is! String || before is! String || after is! String) {
      return null;
    }
    return MozeWatchDiffLine(
      location: location,
      before: before,
      after: after,
      column: raw['column'] is String ? raw['column'] as String : null,
      truncated: raw['truncated'] == true,
    );
  }
}

class MozeWatchFileChange {
  const MozeWatchFileChange({
    required this.path,
    required this.name,
    required this.changeKind,
    required this.summary,
    required this.modifiedMs,
    required this.bytes,
    required this.canSummarize,
    required this.diffs,
    required this.truncated,
    this.version,
    this.beforeBytes,
    this.reason = '',
  });
  final String path;
  final String name;
  final String changeKind;
  final String summary;
  final String? version;
  final int modifiedMs;
  final int bytes;
  final int? beforeBytes;
  final bool canSummarize;
  final bool truncated;
  final List<MozeWatchDiffLine> diffs;
  final String reason;

  Map<String, Object?> toJson() => {
        'path': path,
        'name': name,
        'changeKind': changeKind,
        'summary': summary,
        if (version != null) 'version': version,
        'modifiedMs': modifiedMs,
        'bytes': bytes,
        if (beforeBytes != null) 'beforeBytes': beforeBytes,
        'canSummarize': canSummarize,
        'truncated': truncated,
        'diffs': [for (final d in diffs) d.toJson()],
        'reason': reason,
      };

  static MozeWatchFileChange? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    final name = raw['name'];
    if (path is! String || name is! String) return null;
    return MozeWatchFileChange(
      path: path,
      name: name,
      changeKind: raw['changeKind'] is String
          ? raw['changeKind'] as String
          : 'content_changed',
      summary: raw['summary'] is String ? raw['summary'] as String : '',
      version: raw['version'] is String ? raw['version'] as String : null,
      modifiedMs:
          raw['modifiedMs'] is num ? (raw['modifiedMs'] as num).toInt() : 0,
      bytes: raw['bytes'] is num ? (raw['bytes'] as num).toInt() : 0,
      beforeBytes: raw['beforeBytes'] is num
          ? (raw['beforeBytes'] as num).toInt()
          : null,
      canSummarize: raw['canSummarize'] == true,
      truncated: raw['truncated'] == true,
      diffs: raw['diffs'] is List
          ? [
              for (final d in raw['diffs'] as List)
                if (MozeWatchDiffLine.fromJson(d) case final line?) line,
            ]
          : const [],
      reason: raw['reason'] is String ? raw['reason'] as String : '',
    );
  }
}

class MozeWatchEvaluation {
  const MozeWatchEvaluation({
    required this.changed,
    required this.changeKind,
    required this.diffs,
    required this.canSummarize,
    required this.summary,
    required this.notify,
    required this.reason,
    this.fileVersion,
    this.truncated = false,
  });
  final bool changed;
  final String
      changeKind; // added | content_changed | same_content_touched | removed | unchanged | ignored_temp
  final List<MozeWatchDiffLine> diffs;
  final bool canSummarize;
  final String summary;
  final bool notify;
  final String reason;
  final String? fileVersion;
  final bool truncated;
}

bool mozeIsTempWatchFile(String name) {
  final l = name.toLowerCase();
  return l.endsWith('.tmp') ||
      l.endsWith('.part') ||
      l.endsWith('.lock') ||
      l.endsWith('~') ||
      l.startsWith('.~') ||
      l.startsWith('._') ||
      l.startsWith('.');
}

/// Compare one current file against its previous version. Pure: zero writes,
/// zero notifications, zero model calls (dry-run safe).
MozeWatchEvaluation mozeEvaluateFileChange({
  required MozeWatchedFile current,
  MozeWatchedFile? previous,
}) {
  if (mozeIsTempWatchFile(current.name)) {
    return const MozeWatchEvaluation(
        changed: false,
        changeKind: 'ignored_temp',
        diffs: [],
        canSummarize: false,
        summary: '临时文件已忽略',
        notify: false,
        reason: 'temp_file');
  }
  if (previous == null) {
    return MozeWatchEvaluation(
        changed: true,
        changeKind: 'added',
        diffs: const [],
        canSummarize: false,
        summary: '发现新文件 ${current.name}（${current.bytes} B）',
        notify: true,
        reason: 'added',
        fileVersion: current.version);
  }
  if (current.content == null || previous.content == null) {
    final bytesChanged =
        current.bytes != previous.bytes || current.version != previous.version;
    return MozeWatchEvaluation(
        changed: bytesChanged,
        changeKind: bytesChanged ? 'content_changed' : 'same_content_touched',
        diffs: const [],
        canSummarize: false,
        summary: bytesChanged ? '文件字节/版本发生变化，内容不可解析，仅报告可验证变化' : '内容未变（仅时间变化）',
        notify: bytesChanged,
        reason: bytesChanged ? 'binary_or_unparseable_changed' : 'time_only',
        fileVersion: current.version);
  }
  if (current.content == previous.content) {
    return MozeWatchEvaluation(
        changed: false,
        changeKind: 'same_content_touched',
        diffs: const [],
        canSummarize: true,
        summary: '内容未变（仅修改时间或文件名事件）',
        notify: false,
        reason: 'same_content',
        fileVersion: current.version);
  }
  final ext = current.name.toLowerCase();
  final isCsv = ext.endsWith('.csv');
  final diffs = <MozeWatchDiffLine>[];
  var truncated = false;
  if (isCsv) {
    final oldRows = _csvRows(previous.content!);
    final newRows = _csvRows(current.content!);
    final headers = newRows.isNotEmpty
        ? newRows.first
        : (oldRows.isNotEmpty ? oldRows.first : <String>[]);
    final oldBody =
        oldRows.length > 1 ? oldRows.skip(1).toList() : <List<String>>[];
    final newBody =
        newRows.length > 1 ? newRows.skip(1).toList() : <List<String>>[];
    final maxRows =
        oldBody.length > newBody.length ? oldBody.length : newBody.length;
    csvRows:
    for (var r = 0; r < maxRows; r++) {
      final a = r < oldBody.length ? oldBody[r] : <String>[];
      final b = r < newBody.length ? newBody[r] : <String>[];
      final cols = a.length > b.length ? a.length : b.length;
      for (var c = 0; c < cols; c++) {
        final av = c < a.length ? a[c] : '';
        final bv = c < b.length ? b[c] : '';
        if (av != bv) {
          if (diffs.length >= 20) {
            truncated = true;
            break csvRows;
          }
          final col = c < headers.length ? headers[c] : 'col${c + 1}';
          diffs.add(MozeWatchDiffLine(
              location: 'row ${r + 1}', before: av, after: bv, column: col));
        }
      }
    }
    return MozeWatchEvaluation(
        changed: true,
        changeKind: 'content_changed',
        diffs: diffs,
        canSummarize: true,
        summary: diffs.isEmpty
            ? 'CSV 发生格式级变化'
            : '${diffs.first.column} 从 ${diffs.first.before} 变为 ${diffs.first.after}（共 ${diffs.length} 处${truncated ? "，已截断显示" : ""}）',
        notify: true,
        reason: 'csv_changed',
        fileVersion: current.version,
        truncated: truncated);
  }
  final oldLines = previous.content!.split(RegExp(r'\r?\n'));
  final newLines = current.content!.split(RegExp(r'\r?\n'));
  final maxLines =
      oldLines.length > newLines.length ? oldLines.length : newLines.length;
  for (var i = 0; i < maxLines; i++) {
    final a = i < oldLines.length ? oldLines[i] : '';
    final b = i < newLines.length ? newLines[i] : '';
    if (a != b) {
      if (diffs.length >= 30) {
        truncated = true;
        break;
      }
      diffs.add(
          MozeWatchDiffLine(location: 'line ${i + 1}', before: a, after: b));
    }
  }
  return MozeWatchEvaluation(
      changed: true,
      changeKind: 'content_changed',
      diffs: diffs,
      canSummarize: true,
      summary: diffs.isEmpty
          ? '文本内容发生变化'
          : '${diffs.first.location}: ${diffs.first.before} → ${diffs.first.after}（共 ${diffs.length} 处${truncated ? "，已截断显示" : ""}）',
      notify: true,
      reason: 'text_changed',
      fileVersion: current.version,
      truncated: truncated);
}

List<List<String>> _csvRows(String content) {
  final rows = <List<String>>[];
  for (final line in content.split(RegExp(r'\r?\n'))) {
    if (line.isEmpty) continue;
    final out = <String>[];
    final buf = StringBuffer();
    var inQuote = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuote && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuote = !inQuote;
        }
      } else if (ch == ',' && !inQuote) {
        out.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    out.add(buf.toString().trim());
    rows.add(out);
  }
  return rows;
}

class MozeWatchRule {
  const MozeWatchRule({
    required this.id,
    required this.workspace,
    required this.name,
    required this.sourceKind,
    required this.scope,
    required this.condition,
    required this.action,
    required this.stopAtMs,
    required this.maxNotifications,
    this.enabled = true,
    this.paused = false,
    this.notifyCount = 0,
    this.lastCheckAtMs,
    this.lastSuccessAtMs,
    this.lastReason,
    this.lastNotifiedSignature,
    this.lastSnapshot,
    this.offlineGaps = const [],
    this.scopeLabel,
    this.debounceMs = 1200,
    this.createdAtMs = 0,
    this.lastChanges = const [],
  });
  final String id;
  final String workspace;
  final String name;
  final String
      sourceKind; // folder | task_event | schedule_event | handoff_event
  final String scope;
  final String condition;
  final String action;
  final int stopAtMs;
  final int maxNotifications;
  final bool enabled;
  final bool paused;
  final int notifyCount;
  final int? lastCheckAtMs;
  final int? lastSuccessAtMs;
  final String? lastReason;
  final String? lastNotifiedSignature;
  final Map<String, Map<String, Object?>>? lastSnapshot;
  final List<({int start, int end})> offlineGaps;
  final String? scopeLabel;
  final int debounceMs;
  final int createdAtMs;
  final List<MozeWatchFileChange> lastChanges;

  MozeWatchRule copyWith({
    bool? enabled,
    bool? paused,
    int? notifyCount,
    int? lastCheckAtMs,
    int? lastSuccessAtMs,
    String? lastReason,
    String? lastNotifiedSignature,
    Map<String, Map<String, Object?>>? lastSnapshot,
    List<({int start, int end})>? offlineGaps,
    String? scopeLabel,
    List<MozeWatchFileChange>? lastChanges,
    bool clearSnapshot = false,
    bool clearLastChanges = false,
    bool clearLastReason = false,
    bool clearLastNotifiedSignature = false,
  }) =>
      MozeWatchRule(
        id: id,
        workspace: workspace,
        name: name,
        sourceKind: sourceKind,
        scope: scope,
        condition: condition,
        action: action,
        stopAtMs: stopAtMs,
        maxNotifications: maxNotifications,
        enabled: enabled ?? this.enabled,
        paused: paused ?? this.paused,
        notifyCount: notifyCount ?? this.notifyCount,
        lastCheckAtMs: lastCheckAtMs ?? this.lastCheckAtMs,
        lastSuccessAtMs: lastSuccessAtMs ?? this.lastSuccessAtMs,
        lastReason: clearLastReason ? null : (lastReason ?? this.lastReason),
        lastNotifiedSignature: clearLastNotifiedSignature
            ? null
            : (lastNotifiedSignature ?? this.lastNotifiedSignature),
        lastSnapshot:
            clearSnapshot ? null : (lastSnapshot ?? this.lastSnapshot),
        offlineGaps: offlineGaps ?? this.offlineGaps,
        scopeLabel: scopeLabel ?? this.scopeLabel,
        debounceMs: debounceMs,
        createdAtMs: createdAtMs,
        lastChanges:
            clearLastChanges ? const [] : (lastChanges ?? this.lastChanges),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'name': name,
        'sourceKind': sourceKind,
        'scope': scope,
        'condition': condition,
        'action': action,
        'stopAtMs': stopAtMs,
        'maxNotifications': maxNotifications,
        'enabled': enabled,
        'paused': paused,
        'notifyCount': notifyCount,
        if (lastCheckAtMs != null) 'lastCheckAtMs': lastCheckAtMs,
        if (lastSuccessAtMs != null) 'lastSuccessAtMs': lastSuccessAtMs,
        if (lastReason != null) 'lastReason': lastReason,
        if (lastNotifiedSignature != null)
          'lastNotifiedSignature': lastNotifiedSignature,
        if (lastSnapshot != null) 'lastSnapshot': lastSnapshot,
        'offlineGaps': [
          for (final g in offlineGaps) {'start': g.start, 'end': g.end}
        ],
        if (scopeLabel != null) 'scopeLabel': scopeLabel,
        'debounceMs': debounceMs,
        'createdAtMs': createdAtMs,
        'lastChanges': [for (final c in lastChanges) c.toJson()],
      };
  static MozeWatchRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    if (id is! String || ws is! String) return null;
    int mi(String k) => raw[k] is num ? (raw[k] as num).toInt() : 0;
    return MozeWatchRule(
      id: id,
      workspace: ws,
      name: raw['name'] is String ? raw['name'] as String : '',
      sourceKind:
          raw['sourceKind'] is String ? raw['sourceKind'] as String : 'folder',
      scope: raw['scope'] is String ? raw['scope'] as String : '',
      condition: raw['condition'] is String ? raw['condition'] as String : '',
      action: raw['action'] is String ? raw['action'] as String : '',
      stopAtMs: mi('stopAtMs'),
      maxNotifications: mi('maxNotifications'),
      enabled: raw['enabled'] != false,
      paused: raw['paused'] == true,
      notifyCount: mi('notifyCount'),
      lastCheckAtMs: raw['lastCheckAtMs'] is num
          ? (raw['lastCheckAtMs'] as num).toInt()
          : null,
      lastSuccessAtMs: raw['lastSuccessAtMs'] is num
          ? (raw['lastSuccessAtMs'] as num).toInt()
          : null,
      lastReason:
          raw['lastReason'] is String ? raw['lastReason'] as String : null,
      lastNotifiedSignature: raw['lastNotifiedSignature'] is String
          ? raw['lastNotifiedSignature'] as String
          : null,
      lastSnapshot: raw['lastSnapshot'] is Map
          ? {
              for (final e in (raw['lastSnapshot'] as Map).entries)
                if (e.value is Map)
                  '${e.key}': Map<String, Object?>.from(e.value as Map)
            }
          : null,
      offlineGaps: raw['offlineGaps'] is List
          ? [
              for (final g in raw['offlineGaps'] as List)
                if (g is Map && g['start'] is num && g['end'] is num)
                  (
                    start: (g['start'] as num).toInt(),
                    end: (g['end'] as num).toInt()
                  )
            ]
          : const [],
      scopeLabel:
          raw['scopeLabel'] is String ? raw['scopeLabel'] as String : null,
      debounceMs:
          raw['debounceMs'] is num ? (raw['debounceMs'] as num).toInt() : 1200,
      createdAtMs:
          raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      lastChanges: raw['lastChanges'] is List
          ? [
              for (final c in raw['lastChanges'] as List)
                if (MozeWatchFileChange.fromJson(c) case final change?) change,
            ]
          : const [],
    );
  }
}

class MozeWatchCheckResult {
  const MozeWatchCheckResult({
    required this.ruleId,
    required this.notifications,
    required this.nextRule,
    required this.checkedFiles,
    required this.notes,
    required this.isDryRun,
    this.changes = const [],
    this.triggers = const [],
    this.scheduledRecheckAtMs,
  });
  final String ruleId;
  final List<String> notifications;
  final MozeWatchRule nextRule;
  final int checkedFiles;
  final List<String> notes;
  final bool isDryRun;
  final List<MozeWatchFileChange> changes;

  /// Condition-satisfying trigger messages independent of the selected action.
  /// `notifications` is the subset that should reach the notification channel;
  /// `create_todo` and `record_only` consume this list without notifying.
  final List<String> triggers;

  /// When a debounced change is staged, the controller checks again at this
  /// timestamp to settle the burst into one final diff/notification.
  final int? scheduledRecheckAtMs;
}

MozeWatchedFile? _watchFileFromSnapshot(
  Map<String, Object?>? raw, {
  required MozeWatchedFile fallback,
}) {
  if (raw == null) return null;
  return MozeWatchedFile(
    path: raw['path'] is String ? raw['path'] as String : fallback.path,
    name: raw['name'] is String ? raw['name'] as String : fallback.name,
    modifiedMs:
        raw['modifiedMs'] is num ? (raw['modifiedMs'] as num).toInt() : 0,
    bytes: raw['bytes'] is num ? (raw['bytes'] as num).toInt() : 0,
    content: raw['content'] is String ? raw['content'] as String : null,
    version: raw['signature'] is String ? raw['signature'] as String : null,
  );
}

Map<String, Object?> _watchSnapshotEntry(
  MozeWatchedFile file, {
  required int debounceUntilMs,
  Map<String, Object?>? pendingBase,
  bool pendingAbsent = false,
  String? pendingKind,
  int? pendingSinceMs,
}) =>
    {
      'path': file.path,
      'name': file.name,
      'modifiedMs': file.modifiedMs,
      'bytes': file.bytes,
      if (file.content != null) 'content': file.content,
      'signature': file.version ?? file.content?.hashCode.toString(),
      'version': file.version,
      'debounceUntilMs': debounceUntilMs,
      if (pendingKind != null) 'pendingKind': pendingKind,
      if (pendingSinceMs != null) 'pendingSinceMs': pendingSinceMs,
      if (pendingAbsent) 'pendingAbsent': true,
      if (pendingBase != null) 'pendingBase': pendingBase,
    };

Map<String, Object?>? _watchStableBase(Map<String, Object?> raw) {
  final base = raw['pendingBase'];
  return base is Map ? Map<String, Object?>.from(base) : null;
}

bool _watchPendingKind(Map<String, Object?> raw, String kind) =>
    raw['pendingKind'] == kind;

int _watchDebounceUntil(Map<String, Object?> raw) =>
    raw['debounceUntilMs'] is num ? (raw['debounceUntilMs'] as num).toInt() : 0;

Map<String, Object?>? _watchPayload(MozeWatchedFile file) {
  final content = file.content;
  if (content == null || content.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(content);
    return decoded is Map ? Map<String, Object?>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}

String _watchNormalizedState(Map<String, Object?>? payload) {
  if (payload == null) return '';
  final parts = <String>[
    '${payload['status'] ?? ''}',
    '${payload['lastStatus'] ?? ''}',
    '${payload['state'] ?? ''}',
    '${payload['enabled'] ?? ''}',
    '${payload['paused'] ?? ''}',
  ];
  return parts.join(' ').toLowerCase();
}

bool _watchFailed(Map<String, Object?>? payload) {
  if (payload == null) return false;
  final state = _watchNormalizedState(payload);
  return state.contains('failed') ||
      state.contains('error') ||
      state.contains('interrupt') ||
      state.contains('canceled') ||
      '${payload['error'] ?? ''}'.trim().isNotEmpty;
}

bool _watchWaiting(Map<String, Object?>? payload) {
  if (payload == null) return false;
  final state = _watchNormalizedState(payload);
  return state.contains('waiting') ||
      state.contains('pending') ||
      state.contains('awaiting') ||
      state.contains('needsverify') ||
      state.contains('needs_you') ||
      state.contains('unknown') ||
      payload['expired'] == true;
}

bool _watchTimedOut(Map<String, Object?>? payload) {
  if (payload == null) return false;
  final state = _watchNormalizedState(payload);
  return state.contains('timeout') ||
      state.contains('timedout') ||
      state.contains('expired') ||
      payload['expired'] == true;
}

bool _watchResultPresent(Map<String, Object?>? payload) {
  if (payload == null) return false;
  final state = _watchNormalizedState(payload);
  final result = payload['result'];
  final resultText = '${payload['resultText'] ?? ''}'.trim();
  final output = '${payload['output'] ?? ''}'.trim();
  final receipts = payload['receipts'];
  return state.contains('done') ||
      state.contains('success') ||
      state.contains('complete') ||
      state.contains('succeed') ||
      state.contains('fulfilled') ||
      (result != null && '${result}'.trim().isNotEmpty && '${result}' != '') ||
      resultText.isNotEmpty ||
      output.isNotEmpty ||
      (receipts is List && receipts.isNotEmpty) ||
      (payload['completionReason'] ?? '').toString().trim().isNotEmpty;
}

bool _mozeWatchConditionMatches({
  required MozeWatchRule rule,
  required MozeWatchEvaluation evaluation,
  required MozeWatchedFile current,
  required MozeWatchedFile? previous,
  required bool removed,
}) {
  final condition = rule.condition.trim().toLowerCase();
  if (condition.isEmpty || condition == 'any_change') {
    return evaluation.changed;
  }
  if (condition == 'content_changed') {
    return evaluation.changed &&
        (evaluation.changeKind == 'content_changed' ||
            evaluation.changeKind == 'added');
  }
  if (condition == 'file_added') {
    return evaluation.changeKind == 'added';
  }
  if (condition == 'file_replaced') {
    return !removed &&
        previous != null &&
        evaluation.changed &&
        evaluation.changeKind == 'content_changed';
  }
  if (condition == 'file_removed') {
    return removed;
  }
  if (removed || !evaluation.changed) return false;
  final currentPayload = _watchPayload(current);
  final previousPayload = previous == null ? null : _watchPayload(previous);
  final failedNow = _watchFailed(currentPayload);
  final waitingNow = _watchWaiting(currentPayload);
  final failedBefore = _watchFailed(previousPayload);
  final waitingBefore = _watchWaiting(previousPayload);
  switch (condition) {
    case 'failed':
      return failedNow && !failedBefore;
    case 'failed_or_waiting':
      return (failedNow || waitingNow) && !(failedBefore || waitingBefore);
    case 'waiting':
      return waitingNow && !waitingBefore;
    case 'timeout':
      return _watchTimedOut(currentPayload) && !_watchTimedOut(previousPayload);
    case 'recovered':
      return (failedBefore || waitingBefore) && !failedNow && !waitingNow;
    case 'result_arrived':
      return _watchResultPresent(currentPayload) &&
          !_watchResultPresent(previousPayload);
    default:
      return evaluation.changed;
  }
}

/// Deterministic, pure folder watch check. Consecutive saves within
/// [debounceMs] are merged; temp files ignored; repeated same-content saves
/// do not notify; stopAt/maxNotifications/paused/permission revocation apply.
MozeWatchCheckResult mozeCheckFolderWatch({
  required MozeWatchRule rule,
  required List<MozeWatchedFile> files,
  required int nowMs,
  bool permissionGranted = true,
  bool online = true,
  bool dryRun = false,
  int debounceMs = 1200,
  bool establishBaseline = false,
  bool deferBurst = false,
}) {
  final notes = <String>[];
  if (!permissionGranted) {
    notes.add('目录权限已撤销：停止读取与预览');
    return MozeWatchCheckResult(
      ruleId: rule.id,
      notifications: const [],
      nextRule: dryRun
          ? rule
          : rule.copyWith(
              lastCheckAtMs: nowMs,
              lastReason: 'permission_revoked',
              clearSnapshot: true,
              clearLastChanges: true,
              clearLastNotifiedSignature: true,
            ),
      checkedFiles: 0,
      notes: notes,
      isDryRun: dryRun,
    );
  }
  if (!online) {
    final gaps = [
      ...rule.offlineGaps,
      (start: rule.lastSuccessAtMs ?? nowMs, end: nowMs)
    ];
    notes.add('离线：记录漏检范围，下次打开/在线 Mac 时检查');
    return MozeWatchCheckResult(
        ruleId: rule.id,
        notifications: const [],
        nextRule: dryRun
            ? rule
            : rule.copyWith(
                offlineGaps: gaps, lastReason: 'offline', lastCheckAtMs: nowMs),
        checkedFiles: 0,
        notes: notes,
        isDryRun: dryRun);
  }
  if (!rule.enabled || rule.paused) {
    notes.add(rule.paused ? '规则已暂停：试算不通知' : '规则未启用');
    return MozeWatchCheckResult(
        ruleId: rule.id,
        notifications: const [],
        nextRule: rule,
        checkedFiles: files.length,
        notes: notes,
        isDryRun: dryRun);
  }
  if (rule.stopAtMs > 0 && nowMs > rule.stopAtMs) {
    notes.add('规则已到期停止');
    return MozeWatchCheckResult(
        ruleId: rule.id,
        notifications: const [],
        nextRule: rule,
        checkedFiles: files.length,
        notes: notes,
        isDryRun: dryRun);
  }
  final prevSnap = rule.lastSnapshot ?? const <String, Map<String, Object?>>{};
  final eligible = files.where((f) => !mozeIsTempWatchFile(f.name)).toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  final checked = eligible.length;

  MapEntry<String, Map<String, Object?>>? findPrevious(MozeWatchedFile f) {
    final key = f.path.trim().isNotEmpty ? f.path.trim() : f.name;
    final exact = prevSnap[key];
    if (exact != null) return MapEntry(key, exact);
    for (final entry in prevSnap.entries) {
      if (entry.key == f.name ||
          entry.value['name'] == f.name ||
          entry.value['path'] == f.path) {
        return entry;
      }
    }
    return null;
  }

  if (establishBaseline) {
    final baseline = <String, Map<String, Object?>>{
      for (final f in eligible)
        (f.path.trim().isNotEmpty ? f.path.trim() : f.name):
            _watchSnapshotEntry(
          f,
          debounceUntilMs: nowMs + debounceMs,
        ),
    };
    notes.add('已建立首次检查基线；现有内容不会当作新变化');
    return MozeWatchCheckResult(
      ruleId: rule.id,
      notifications: const [],
      nextRule: dryRun
          ? rule
          : rule.copyWith(
              lastCheckAtMs: nowMs,
              lastSuccessAtMs: nowMs,
              lastReason: 'baseline_established',
              lastSnapshot: baseline,
              offlineGaps: const [],
              lastChanges: const [],
              clearLastNotifiedSignature: true,
            ),
      checkedFiles: checked,
      notes: notes,
      isDryRun: dryRun,
      changes: const [],
      triggers: const [],
    );
  }

  final nextSnap = <String, Map<String, Object?>>{};
  final notifications = <String>[];
  final triggers = <String>[];
  final changes = <MozeWatchFileChange>[];
  var conditionRejected = false;
  var pendingStaged = false;
  final matchedPreviousKeys = <String>{};
  final action = rule.action.trim().isEmpty ? 'notify' : rule.action.trim();

  void acceptChange({
    required MozeWatchedFile current,
    required MozeWatchedFile? previous,
    required MozeWatchEvaluation evaluation,
    required bool removed,
    required String signatureSeed,
  }) {
    final matches = _mozeWatchConditionMatches(
      rule: rule,
      evaluation: evaluation,
      current: current,
      previous: previous,
      removed: removed,
    );
    if (!matches) {
      conditionRejected = true;
      notes.add('变化未满足触发条件（${rule.condition}）: ${current.name}');
      return;
    }
    changes.add(MozeWatchFileChange(
      path: current.path,
      name: current.name,
      changeKind: evaluation.changeKind,
      summary: evaluation.summary,
      version: current.version ?? evaluation.fileVersion,
      modifiedMs: current.modifiedMs,
      bytes: current.bytes,
      beforeBytes: previous?.bytes,
      canSummarize: evaluation.canSummarize,
      truncated: evaluation.truncated,
      diffs: evaluation.diffs,
      reason: evaluation.reason,
    ));
    if (dryRun || action == 'record_only') {
      if (!dryRun && action == 'record_only') {
        notes.add('已记录变化（不发送提醒）: ${current.name}');
      }
      return;
    }
    if (rule.notifyCount + triggers.length >= rule.maxNotifications) {
      notes.add('变化已达到提醒上限，未再次触发: ${current.name}');
      return;
    }
    final signature =
        '$signatureSeed|${current.version ?? current.content?.hashCode ?? current.bytes}|${current.content?.hashCode ?? 0}';
    if (rule.lastNotifiedSignature == signature) {
      notes.add('相同变化已提醒过，不重复触发: ${current.name}');
      return;
    }
    final message = removed
        ? '${rule.name}: 文件已移除（${current.name}${previous?.version != null ? " v${previous!.version}" : ""}）'
        : '${rule.name}: ${evaluation.summary}（文件 ${current.name}${(current.version ?? evaluation.fileVersion) != null ? " v${current.version ?? evaluation.fileVersion}" : ""}）';
    triggers.add(message);
    if (action == 'notify') notifications.add(message);
    notes.add(
      action == 'create_todo'
          ? '满足条件，将创建本地待办: ${current.name}'
          : '满足条件，已生成提醒: ${current.name}',
    );
  }

  for (final f in eligible) {
    final key = f.path.trim().isNotEmpty ? f.path.trim() : f.name;
    final previousEntry = findPrevious(f);
    if (previousEntry != null) matchedPreviousKeys.add(previousEntry.key);
    final rawPrev = previousEntry?.value;
    final pending = rawPrev != null && rawPrev['pendingKind'] is String;
    final wasRemoved = rawPrev != null && rawPrev['removed'] == true;
    final stableRaw = pending
        ? (rawPrev['pendingAbsent'] == true ? null : _watchStableBase(rawPrev))
        : (wasRemoved ? null : rawPrev);
    final previousStable = _watchFileFromSnapshot(
      stableRaw,
      fallback: f,
    );
    final previousObserved =
        wasRemoved ? null : _watchFileFromSnapshot(rawPrev, fallback: f);
    final evaluation = mozeEvaluateFileChange(
      current: f,
      previous: previousStable,
    );
    final observedEvaluation = mozeEvaluateFileChange(
      current: f,
      previous: previousObserved,
    );
    final prevDebounce = rawPrev == null ? 0 : _watchDebounceUntil(rawPrev);

    if (!deferBurst) {
      final inBurst = rawPrev != null && nowMs < prevDebounce;
      if (evaluation.changed) {
        if (inBurst) {
          notes.add('连续保存在合并窗口内，未重复通知: ${f.name}');
        } else {
          acceptChange(
            current: f,
            previous: previousStable,
            evaluation: evaluation,
            removed: false,
            signatureSeed: '${rule.id}|${f.path}|change',
          );
        }
      } else if (observedEvaluation.changeKind == 'same_content_touched') {
        notes.add('${f.name} 内容未变，仅时间变化，不通知');
      }
      nextSnap[key] = _watchSnapshotEntry(
        f,
        debounceUntilMs: nowMs + debounceMs,
      );
      continue;
    }

    // Debounced production path: stage the first observation, extend the
    // quiet window on each new save, and settle once after saves stop.
    if (!evaluation.changed) {
      if (pending && _watchPendingKind(rawPrev, 'change')) {
        notes.add('内容在合并期内恢复到上次基线，取消待发送变化: ${f.name}');
      } else if (observedEvaluation.changeKind == 'same_content_touched') {
        notes.add('${f.name} 内容未变，仅时间变化，不通知');
      }
      nextSnap[key] = _watchSnapshotEntry(
        f,
        debounceUntilMs: nowMs + debounceMs,
      );
      continue;
    }

    if (debounceMs <= 0) {
      acceptChange(
        current: f,
        previous: previousStable,
        evaluation: evaluation,
        removed: false,
        signatureSeed: '${rule.id}|${f.path}|change',
      );
      nextSnap[key] = _watchSnapshotEntry(
        f,
        debounceUntilMs: nowMs,
      );
      continue;
    }

    if (pending && nowMs >= prevDebounce) {
      acceptChange(
        current: f,
        previous: previousStable,
        evaluation: evaluation,
        removed: false,
        signatureSeed: '${rule.id}|${f.path}|change',
      );
      nextSnap[key] = _watchSnapshotEntry(
        f,
        debounceUntilMs: nowMs + debounceMs,
      );
      notes.add('合并窗口结束，已按最终版本结算: ${f.name}');
      continue;
    }

    final pendingSince = pending && rawPrev['pendingSinceMs'] is num
        ? (rawPrev['pendingSinceMs'] as num).toInt()
        : nowMs;
    nextSnap[key] = _watchSnapshotEntry(
      f,
      debounceUntilMs: nowMs + debounceMs,
      pendingBase: stableRaw,
      pendingAbsent: stableRaw == null,
      pendingKind: 'change',
      pendingSinceMs: pendingSince,
    );
    pendingStaged = true;
    notes.add(
      pending
          ? '仍在连续保存合并窗口内，已延长等待并保留最早基线: ${f.name}'
          : '检测到变化，等待合并窗口结束再提醒: ${f.name}',
    );
  }

  // Detect removals/tombstones. A removed file is only reported once; a file
  // that disappears during a pending addition simply cancels the unannounced
  // addition.
  for (final entry in prevSnap.entries) {
    if (matchedPreviousKeys.contains(entry.key)) continue;
    final raw = entry.value;
    final wasRemoved = raw['removed'] == true;
    final pendingKind =
        raw['pendingKind'] is String ? raw['pendingKind'] as String : null;
    final fallbackName =
        raw['name'] is String ? raw['name'] as String : entry.key;
    final fallbackPath =
        raw['path'] is String ? raw['path'] as String : entry.key;
    final fallback = MozeWatchedFile(
      path: fallbackPath,
      name: fallbackName,
      modifiedMs:
          raw['modifiedMs'] is num ? (raw['modifiedMs'] as num).toInt() : 0,
      bytes: raw['bytes'] is num ? (raw['bytes'] as num).toInt() : 0,
      content: raw['content'] is String ? raw['content'] as String : null,
      version: raw['signature'] is String ? raw['signature'] as String : null,
    );
    if (wasRemoved && pendingKind == null) {
      nextSnap[entry.key] = Map<String, Object?>.from(raw);
      continue;
    }
    final stableRaw = pendingKind != null
        ? (raw['pendingAbsent'] == true ? null : _watchStableBase(raw))
        : raw;
    final previousStable = _watchFileFromSnapshot(
      stableRaw,
      fallback: fallback,
    );
    if (previousStable == null) {
      nextSnap[entry.key] = {
        'path': fallbackPath,
        'name': fallbackName,
        'removed': true,
        'removedNotified': true,
      };
      notes.add('未通知的新增文件在合并期内消失，不触发: $fallbackName');
      continue;
    }
    final removedEval = MozeWatchEvaluation(
      changed: true,
      changeKind: 'removed',
      diffs: const [],
      canSummarize: false,
      summary: '文件已移除 ${fallback.name}',
      notify: true,
      reason: 'removed',
      fileVersion: previousStable.version,
    );
    if (deferBurst && debounceMs > 0) {
      final prevDebounce = _watchDebounceUntil(raw);
      if (pendingKind == 'removed' && nowMs < prevDebounce) {
        nextSnap[entry.key] = {
          'path': fallbackPath,
          'name': fallbackName,
          'removed': true,
          'pendingKind': 'removed',
          'pendingBase': stableRaw,
          'pendingSinceMs': raw['pendingSinceMs'] ?? nowMs,
          'debounceUntilMs': nowMs + debounceMs,
        };
        pendingStaged = true;
        notes.add('文件移除仍在合并窗口内，延长等待: $fallbackName');
      } else if (pendingKind == 'removed') {
        acceptChange(
          current: fallback,
          previous: previousStable,
          evaluation: removedEval,
          removed: true,
          signatureSeed: '${rule.id}|${fallback.path}|removed',
        );
        nextSnap[entry.key] = {
          'path': fallbackPath,
          'name': fallbackName,
          'removed': true,
          'removedNotified': true,
        };
        notes.add('合并窗口结束，已结算文件移除: $fallbackName');
      } else {
        nextSnap[entry.key] = {
          'path': fallbackPath,
          'name': fallbackName,
          'removed': true,
          'pendingKind': 'removed',
          'pendingBase': stableRaw,
          'pendingSinceMs': nowMs,
          'debounceUntilMs': nowMs + debounceMs,
        };
        pendingStaged = true;
        notes.add('检测到文件移除，等待合并窗口结束: $fallbackName');
      }
      continue;
    }
    acceptChange(
      current: fallback,
      previous: previousStable,
      evaluation: removedEval,
      removed: true,
      signatureSeed: '${rule.id}|${fallback.path}|removed',
    );
    nextSnap[entry.key] = {
      'path': fallbackPath,
      'name': fallbackName,
      'removed': true,
      'removedNotified': true,
    };
  }

  int? scheduledRecheckAtMs;
  if (deferBurst) {
    for (final entry in nextSnap.values) {
      if (entry['pendingKind'] == null) continue;
      final due = _watchDebounceUntil(entry);
      if (scheduledRecheckAtMs == null || due > scheduledRecheckAtMs) {
        scheduledRecheckAtMs = due;
      }
    }
  }

  final nextCount = rule.notifyCount +
      (dryRun || action == 'record_only' ? 0 : triggers.length);
  final reason = dryRun
      ? 'dry_run'
      : pendingStaged
          ? 'change_pending_merge'
          : action == 'record_only' && changes.isNotEmpty
              ? 'recorded_change'
              : triggers.isNotEmpty
                  ? triggers.join('; ')
                  : conditionRejected
                      ? 'change_did_not_match_condition'
                      : changes.isNotEmpty
                          ? 'changed_below_threshold'
                          : 'no_change';
  final newRule = dryRun
      ? rule
      : rule.copyWith(
          notifyCount: nextCount,
          lastCheckAtMs: nowMs,
          lastSuccessAtMs: nowMs,
          lastReason: reason,
          lastNotifiedSignature: triggers.isNotEmpty
              ? eligible
                  .map((f) =>
                      '${f.name}|${f.path}|${f.version ?? f.content?.hashCode ?? f.bytes}|${f.content?.hashCode ?? 0}')
                  .join(',')
              : rule.lastNotifiedSignature,
          lastSnapshot: nextSnap,
          offlineGaps: const [],
          lastChanges: changes.isNotEmpty ? changes : rule.lastChanges,
        );
  if (dryRun) notes.add('试算：零写入、零通知、零模型调用');
  return MozeWatchCheckResult(
    ruleId: rule.id,
    notifications: dryRun ? const [] : notifications,
    nextRule: newRule,
    checkedFiles: checked,
    notes: notes,
    isDryRun: dryRun,
    changes: changes,
    triggers: dryRun ? const [] : triggers,
    scheduledRecheckAtMs: dryRun ? null : scheduledRecheckAtMs,
  );
}
