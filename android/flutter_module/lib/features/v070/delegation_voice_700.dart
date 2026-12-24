// Moze 0.7.0 (700) F6 delegation plans, F7 preference memory, F8 voice state.

import 'action_schedule_700.dart';

enum MozeDelegationStepMode {
  findCandidates,
  selectVersion,
  transferFile,
  createDoc,
  verifyDigest,
  returnResult,
  verifyOnly
}

enum MozeDelegationStepStatus {
  pending,
  awaitingUser,
  ready,
  running,
  done,
  failed,
  awaitingVerify,
  skipped,
  cancelled
}

class MozeDelegationStep {
  const MozeDelegationStep({
    required this.id,
    required this.title,
    required this.deviceId,
    required this.mode,
    required this.requiredCapability,
    required this.expectedResult,
    this.source,
    this.requiresDecision = false,
    this.optional = false,
    this.status = MozeDelegationStepStatus.pending,
    this.attempts = 0,
    this.inputVersion,
    this.receiptId,
    this.resultLocation,
    this.digest,
    this.error,
    this.needsReconfirm = false,
  });
  final String id;
  final String title;
  final String deviceId; // phone | mac:<id>
  final MozeDelegationStepMode mode;
  final String
      requiredCapability; // transferFile | assistantFiles | pair | remote | calendar
  final String expectedResult;
  final String? source;
  final bool requiresDecision;
  final bool optional;
  final MozeDelegationStepStatus status;
  final int attempts;
  final String? inputVersion;
  final String? receiptId;
  final String? resultLocation;
  final String? digest;
  final String? error;
  final bool needsReconfirm;

  MozeDelegationStep copyWith({
    MozeDelegationStepStatus? status,
    int? attempts,
    String? inputVersion,
    String? receiptId,
    String? resultLocation,
    String? digest,
    String? error,
    bool? needsReconfirm,
    bool clearError = false,
    bool clearReceipt = false,
    bool clearResultLocation = false,
    bool clearDigest = false,
    bool clearNeedsReconfirm = false,
  }) =>
      MozeDelegationStep(
        id: id,
        title: title,
        deviceId: deviceId,
        mode: mode,
        requiredCapability: requiredCapability,
        expectedResult: expectedResult,
        source: source,
        requiresDecision: requiresDecision,
        optional: optional,
        status: status ?? this.status,
        attempts: attempts ?? this.attempts,
        inputVersion: inputVersion ?? this.inputVersion,
        receiptId: clearReceipt ? null : (receiptId ?? this.receiptId),
        resultLocation: clearResultLocation
            ? null
            : (resultLocation ?? this.resultLocation),
        digest: clearDigest ? null : (digest ?? this.digest),
        error: clearError ? null : (error ?? this.error),
        needsReconfirm: clearNeedsReconfirm
            ? false
            : (needsReconfirm ?? this.needsReconfirm),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'deviceId': deviceId,
        'mode': mode.name,
        'requiredCapability': requiredCapability,
        'expectedResult': expectedResult,
        if (source != null) 'source': source,
        'requiresDecision': requiresDecision,
        'optional': optional,
        'status': status.name,
        'attempts': attempts,
        if (inputVersion != null) 'inputVersion': inputVersion,
        if (receiptId != null) 'receiptId': receiptId,
        if (resultLocation != null) 'resultLocation': resultLocation,
        if (digest != null) 'digest': digest,
        if (error != null) 'error': error,
        'needsReconfirm': needsReconfirm,
      };
  static MozeDelegationStep? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String) return null;
    return MozeDelegationStep(
      id: id,
      title: raw['title'] is String ? raw['title'] as String : '',
      deviceId: raw['deviceId'] is String ? raw['deviceId'] as String : 'phone',
      mode: MozeDelegationStepMode.values.firstWhere(
          (m) => m.name == raw['mode'],
          orElse: () => MozeDelegationStepMode.findCandidates),
      requiredCapability: raw['requiredCapability'] is String
          ? raw['requiredCapability'] as String
          : 'assistantFiles',
      expectedResult: raw['expectedResult'] is String
          ? raw['expectedResult'] as String
          : '',
      source: raw['source'] is String ? raw['source'] as String : null,
      requiresDecision: raw['requiresDecision'] == true,
      optional: raw['optional'] == true,
      status: MozeDelegationStepStatus.values.firstWhere(
          (s) => s.name == raw['status'],
          orElse: () => MozeDelegationStepStatus.pending),
      attempts: raw['attempts'] is num ? (raw['attempts'] as num).toInt() : 0,
      inputVersion:
          raw['inputVersion'] is String ? raw['inputVersion'] as String : null,
      receiptId: raw['receiptId'] is String ? raw['receiptId'] as String : null,
      resultLocation: raw['resultLocation'] is String
          ? raw['resultLocation'] as String
          : null,
      digest: raw['digest'] is String ? raw['digest'] as String : null,
      error: raw['error'] is String ? raw['error'] as String : null,
      needsReconfirm: raw['needsReconfirm'] == true,
    );
  }
}

class MozeDelegationPlan {
  const MozeDelegationPlan({
    required this.id,
    required this.workspace,
    required this.title,
    required this.initiatorDevice,
    required this.steps,
    required this.createdAtMs,
    this.status = 'ready',
    this.paused = false,
    this.selectedFileId,
    this.recipientDeviceId,
    this.targetDir,
    this.receipts = const {},
    this.expiresAtMs,
  });
  final String id;
  final String workspace;
  final String title;
  final String initiatorDevice;
  final List<MozeDelegationStep> steps;
  final int createdAtMs;
  final String
      status; // ready | running | awaitingUser | paused | done | failed | cancelled | needsVerify
  final bool paused;
  final String? selectedFileId;
  final String? recipientDeviceId;
  final String? targetDir;
  final Map<String, String> receipts;
  final int? expiresAtMs;

  int? get effectiveExpiresAtMs => expiresAtMs;

  bool isExpiredAt(int nowMs) =>
      expiresAtMs != null &&
      status != 'done' && status != 'cancelled' && status != 'expired' &&
      nowMs > expiresAtMs!;

  MozeDelegationPlan copyWith({
    List<MozeDelegationStep>? steps,
    String? status,
    bool? paused,
    String? selectedFileId,
    String? recipientDeviceId,
    String? targetDir,
    Map<String, String>? receipts,
    int? expiresAtMs,
    bool clearExpiresAt = false,
  }) =>
      MozeDelegationPlan(
        id: id,
        workspace: workspace,
        title: title,
        initiatorDevice: initiatorDevice,
        steps: steps ?? this.steps,
        createdAtMs: createdAtMs,
        status: status ?? this.status,
        paused: paused ?? this.paused,
        selectedFileId: selectedFileId ?? this.selectedFileId,
        recipientDeviceId: recipientDeviceId ?? this.recipientDeviceId,
        targetDir: targetDir ?? this.targetDir,
        receipts: receipts ?? this.receipts,
        expiresAtMs: clearExpiresAt ? null : (expiresAtMs ?? this.expiresAtMs),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'title': title,
        'initiatorDevice': initiatorDevice,
        'steps': [for (final s in steps) s.toJson()],
        'createdAtMs': createdAtMs,
        'status': status,
        'paused': paused,
        if (selectedFileId != null) 'selectedFileId': selectedFileId,
        if (recipientDeviceId != null) 'recipientDeviceId': recipientDeviceId,
        if (targetDir != null) 'targetDir': targetDir,
        'receipts': receipts,
        if (expiresAtMs != null) 'expiresAtMs': expiresAtMs,
      };
  static MozeDelegationPlan? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    if (id is! String || ws is! String) return null;
    return MozeDelegationPlan(
      id: id,
      workspace: ws,
      title: raw['title'] is String ? raw['title'] as String : '',
      initiatorDevice: raw['initiatorDevice'] is String
          ? raw['initiatorDevice'] as String
          : 'phone',
      steps: raw['steps'] is List
          ? (raw['steps'] as List)
              .map(MozeDelegationStep.fromJson)
              .whereType<MozeDelegationStep>()
              .toList(growable: false)
          : const [],
      createdAtMs:
          raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      status: raw['status'] is String ? raw['status'] as String : 'ready',
      paused: raw['paused'] == true,
      expiresAtMs: raw['expiresAtMs'] is num ? (raw['expiresAtMs'] as num).toInt() : null,
      selectedFileId: raw['selectedFileId'] is String
          ? raw['selectedFileId'] as String
          : null,
      recipientDeviceId: raw['recipientDeviceId'] is String
          ? raw['recipientDeviceId'] as String
          : null,
      targetDir: raw['targetDir'] is String ? raw['targetDir'] as String : null,
      receipts: raw['receipts'] is Map
          ? {
              for (final e in (raw['receipts'] as Map).entries)
                '${e.key}': '${e.value}'
            }
          : const {},
    );
  }
}

class MozeDelegationCandidate {
  const MozeDelegationCandidate({
    required this.id,
    required this.name,
    required this.path,
    required this.version,
    required this.modifiedMs,
    required this.bytes,
    this.digest,
  });
  final String id;
  final String name;
  final String path;
  final String version;
  final int modifiedMs;
  final int bytes;
  final String? digest;
}

/// Prepares a deterministic file-fetch-and-transfer plan. Candidates with the
/// same name stay separate options; only the user-selected one is transferred.
MozeDelegationPlan mozePlanMacFileTransfer({
  required String planId,
  required String workspace,
  required String macDeviceId,
  required List<MozeDelegationCandidate> candidates,
  required String recipientDeviceId,
  required int nowMs,
  String? requestedName,
}) {
  final matches = candidates
      .where((c) => requestedName == null || c.name == requestedName)
      .toList();
  final steps = <MozeDelegationStep>[
    MozeDelegationStep(
      id: 'find',
      title: '在指定共享目录查找候选文件',
      deviceId: 'mac:$macDeviceId',
      mode: MozeDelegationStepMode.findCandidates,
      requiredCapability: 'assistantFiles',
      expectedResult: '列出 ${matches.length} 份候选（同名不同版本分别列出）',
      source: 'sharedDir',
      status: MozeDelegationStepStatus.done,
    ),
    MozeDelegationStep(
      id: 'select',
      title: '等待你核对版本并选定一份',
      deviceId: 'phone',
      mode: MozeDelegationStepMode.selectVersion,
      requiredCapability: 'pair',
      expectedResult: '仅选定的 1 份进入传输',
      requiresDecision: true,
      status: matches.length == 1
          ? MozeDelegationStepStatus.ready
          : MozeDelegationStepStatus.awaitingUser,
    ),
    MozeDelegationStep(
      id: 'transfer',
      title: '把选定的这一份传到手机',
      deviceId: 'mac:$macDeviceId',
      mode: MozeDelegationStepMode.transferFile,
      requiredCapability: 'transferFile',
      expectedResult: '手机接收端字节摘要一致',
      status: MozeDelegationStepStatus.pending,
    ),
    MozeDelegationStep(
      id: 'verify',
      title: '回读摘要并标记已收到（未打开）',
      deviceId: recipientDeviceId,
      mode: MozeDelegationStepMode.verifyDigest,
      requiredCapability: 'transferFile',
      expectedResult: '回执可见，状态“手机已收到，尚未打开”',
      status: MozeDelegationStepStatus.pending,
    ),
  ];
  return MozeDelegationPlan(
    id: planId,
    workspace: workspace,
    title: '从 Mac 取最新版到手机',
    initiatorDevice: recipientDeviceId,
    steps: steps,
    createdAtMs: nowMs,
    recipientDeviceId: recipientDeviceId,
  );
}

/// Second real flow: phone hands a notice + materials to Mac, Mac creates an
/// editable pre-meeting checklist inside the user-selected directory only.
MozeDelegationPlan mozePlanMeetingPrepDoc({
  required String planId,
  required String workspace,
  required String macDeviceId,
  required String noticeTitle,
  required List<String> materials,
  required String targetDir,
  required List<String> missingFields,
  required int nowMs,
}) {
  final steps = <MozeDelegationStep>[
    MozeDelegationStep(
      id: 'intake',
      title: '核对会议通知与材料',
      deviceId: 'phone',
      mode: MozeDelegationStepMode.verifyOnly,
      requiredCapability: 'pair',
      expectedResult:
          missingFields.isEmpty ? '输入齐全' : '缺项：${missingFields.join("、")}',
      status: missingFields.isEmpty
          ? MozeDelegationStepStatus.done
          : MozeDelegationStepStatus.awaitingUser,
      requiresDecision: missingFields.isNotEmpty,
      optional: true,
    ),
    MozeDelegationStep(
      id: 'deliverToMac',
      title: '把通知与 ${materials.length} 份材料交给指定 Mac',
      deviceId: 'mac:$macDeviceId',
      mode: MozeDelegationStepMode.transferFile,
      requiredCapability: 'transferFile',
      expectedResult: 'Mac 收到通知与材料（不扩大搜索范围）',
      status: MozeDelegationStepStatus.pending,
    ),
    MozeDelegationStep(
      id: 'createChecklist',
      title: '在选定目录新建可编辑会前清单',
      deviceId: 'mac:$macDeviceId',
      mode: MozeDelegationStepMode.createDoc,
      requiredCapability: 'assistantFiles',
      expectedResult:
          '生成含日程、待确认项、材料出处的清单：${noticeTitle.trim().isEmpty ? "会前清单" : noticeTitle}',
      status: MozeDelegationStepStatus.pending,
    ),
    MozeDelegationStep(
      id: 'returnResult',
      title: '把结果与可打开位置回传手机',
      deviceId: 'mac:$macDeviceId',
      mode: MozeDelegationStepMode.returnResult,
      requiredCapability: 'transferFile',
      expectedResult: '手机看到结果摘要与打开/定位入口',
      status: MozeDelegationStepStatus.pending,
    ),
  ];
  return MozeDelegationPlan(
    id: planId,
    workspace: workspace,
    title: '准备会前清单',
    initiatorDevice: 'phone',
    steps: steps,
    createdAtMs: nowMs,
    targetDir: targetDir,
  );
}

/// Validates per-device capability grants before any step starts. No
/// natural-language shell; unknown/unpaired devices fail closed.
({bool ok, List<String> errors}) mozeValidateDelegationPlan(
  MozeDelegationPlan plan,
  Map<String, Set<String>> deviceCapabilities, {
  Set<String> pairedDevices = const {},
}) {
  final errors = <String>[];
  for (final s in plan.steps) {
    if (s.status == MozeDelegationStepStatus.done ||
        s.status == MozeDelegationStepStatus.skipped) continue;
    final caps = deviceCapabilities[s.deviceId];
    if (caps == null) {
      errors.add('步骤「${s.title}」无法执行：设备 ${s.deviceId} 未配对或不可用');
      continue;
    }
    if (!s.deviceId.startsWith('mac:') || !pairedDevices.contains(s.deviceId)) {
      if (!pairedDevices.contains(s.deviceId)) {
        errors.add('步骤「${s.title}」无法执行：缺少配对/授权 (${s.deviceId})');
      }
    }
    if (!caps.contains(s.requiredCapability)) {
      errors.add('步骤「${s.title}」缺少权限 ${s.requiredCapability}（不能用其他能力或转交绕过）');
    }
  }
  return (ok: errors.isEmpty, errors: errors);
}

class MozeDelegationEvent {
  const MozeDelegationEvent({
    required this.kind,
    this.stepId,
    this.receiptId,
    this.resultLocation,
    this.digest,
    this.error,
    this.fileVersion,
    this.recipientDeviceId,
    this.selectedFileId,
  });
  final String kind;
  // stepStarted | stepSucceeded | receiptLost | timeout | duplicateReceipt |
  // verifyExisting | cancel | pause | resume | retry | fileReplaced | select
  final String? stepId;
  final String? receiptId;
  final String? resultLocation;
  final String? digest;
  final String? error;
  final String? fileVersion;
  final String? recipientDeviceId;
  final String? selectedFileId;
}

class MozeDelegationApplyResult {
  const MozeDelegationApplyResult(this.plan, this.note,
      {this.duplicate = false, this.needsConfirmation = false});
  final MozeDelegationPlan plan;
  final String note;
  final bool duplicate;
  final bool needsConfirmation;
}

MozeDelegationApplyResult mozeApplyDelegationEvent(
  MozeDelegationPlan plan,
  MozeDelegationEvent event, {
  bool verifyFoundOutput = false,
  int? nowMs,
}) {
  final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  if (plan.status != 'cancelled' && plan.status != 'done' &&
      event.kind != 'cancel' &&
      (plan.status == 'expired' || plan.isExpiredAt(at))) {
    final expiredPlan = plan.status == 'expired' ? plan : plan.copyWith(status: 'expired');
    return MozeDelegationApplyResult(expiredPlan, '委托已过期，不执行新的步骤', duplicate: true);
  }
  if (plan.status == 'expired' && event.kind != 'cancel') {
    return MozeDelegationApplyResult(plan, '委托已过期，不再执行', duplicate: true);
  }
  final receipts = Map<String, String>.from(plan.receipts);
  final steps = plan.steps.toList(growable: true);
  int idxOf(String? id) => steps.indexWhere((s) => s.id == id);
  switch (event.kind) {
    case 'select':
      if (event.selectedFileId == null)
        return MozeDelegationApplyResult(plan, '未选定文件');
      final sel = idxOf('select');
      final tr = idxOf('transfer');
      final verify = idxOf('verify');
      final sameSelection = plan.selectedFileId == event.selectedFileId &&
          (event.fileVersion == null ||
              tr < 0 ||
              steps[tr].inputVersion == event.fileVersion) &&
          (sel < 0 || !steps[sel].needsReconfirm);
      if (sel >= 0) {
        steps[sel] = steps[sel].copyWith(
          status: MozeDelegationStepStatus.done,
          clearError: true,
          clearNeedsReconfirm: true,
        );
      }
      if (sameSelection) {
        if (tr >= 0) {
          final pending = steps[tr].status == MozeDelegationStepStatus.pending;
          steps[tr] = steps[tr].copyWith(
            status: pending ? MozeDelegationStepStatus.ready : null,
            inputVersion: event.fileVersion ?? steps[tr].inputVersion,
            clearError: true,
            clearNeedsReconfirm: true,
          );
        }
        if (verify >= 0) {
          steps[verify] = steps[verify].copyWith(
            clearError: true,
            clearNeedsReconfirm: true,
          );
        }
        return MozeDelegationApplyResult(
            plan.copyWith(
              steps: steps,
              status: plan.status == 'cancelled'
                  ? 'cancelled'
                  : (plan.paused ? 'paused' : 'running'),
            ),
            '已确认这一份，只传这一份');
      }
      // A different file or a changed version invalidates every old transfer
      // receipt and result. The person must confirm this new identity before
      // any step runs again.
      if (tr >= 0) {
        steps[tr] = steps[tr].copyWith(
          status: MozeDelegationStepStatus.ready,
          inputVersion: event.fileVersion,
          clearReceipt: true,
          clearResultLocation: true,
          clearDigest: true,
          clearError: true,
          clearNeedsReconfirm: true,
        );
        receipts.remove('transfer');
      }
      if (verify >= 0) {
        steps[verify] = steps[verify].copyWith(
          status: MozeDelegationStepStatus.pending,
          clearReceipt: true,
          clearResultLocation: true,
          clearDigest: true,
          clearError: true,
          clearNeedsReconfirm: true,
        );
        receipts.remove('verify');
      }
      return MozeDelegationApplyResult(
          plan.copyWith(
              steps: steps,
              selectedFileId: event.selectedFileId,
              receipts: receipts,
              status: 'running'),
          '已选定 1 份，只传这一份');
    case 'stepStarted':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (steps[i].needsReconfirm || plan.status == 'awaitingUser') {
        return MozeDelegationApplyResult(plan, '旧确认已失效，请重新确认输入与去向',
            needsConfirmation: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.skipped ||
          steps[i].status == MozeDelegationStepStatus.cancelled) {
        return MozeDelegationApplyResult(plan, '步骤已跳过或取消，不再启动',
            duplicate: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.done) {
        return MozeDelegationApplyResult(plan, '步骤已完成，不重复执行', duplicate: true);
      }
      steps[i] = steps[i].copyWith(
          status: MozeDelegationStepStatus.running,
          attempts: steps[i].attempts + 1);
      return MozeDelegationApplyResult(
          plan.copyWith(steps: steps, status: 'running'), '步骤开始');
    case 'stepSucceeded':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (steps[i].needsReconfirm || plan.status == 'awaitingUser') {
        return MozeDelegationApplyResult(plan, '旧确认已失效，忽略过期回执',
            needsConfirmation: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.skipped ||
          steps[i].status == MozeDelegationStepStatus.cancelled) {
        return MozeDelegationApplyResult(plan, '步骤已跳过或取消，忽略迟到结果',
            duplicate: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.done &&
          event.receiptId != null &&
          plan.receipts[steps[i].id] == event.receiptId) {
        return MozeDelegationApplyResult(plan, '重复回执已忽略，不重复写入',
            duplicate: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.done) {
        return MozeDelegationApplyResult(plan, '步骤已完成，迟到回执只读核对',
            duplicate: true);
      }
      steps[i] = steps[i].copyWith(
        status: MozeDelegationStepStatus.done,
        receiptId: event.receiptId ?? steps[i].receiptId,
        resultLocation: event.resultLocation ?? steps[i].resultLocation,
        digest: event.digest ?? steps[i].digest,
        clearNeedsReconfirm: true,
      );
      if (event.receiptId != null) receipts[steps[i].id] = event.receiptId!;
      // Next pending/ready step moves to ready unless paused.
      final next = steps.indexWhere((s) =>
          s.status == MozeDelegationStepStatus.pending ||
          s.status == MozeDelegationStepStatus.ready);
      if (next >= 0 && !plan.paused)
        steps[next] =
            steps[next].copyWith(status: MozeDelegationStepStatus.ready);
      final allDone = steps.every((s) =>
          s.status == MozeDelegationStepStatus.done ||
          s.status == MozeDelegationStepStatus.skipped);
      return MozeDelegationApplyResult(
          plan.copyWith(
              steps: steps,
              status: allDone ? 'done' : (plan.paused ? 'paused' : 'running'),
              receipts: receipts),
          allDone ? '全部步骤完成，可查看回执' : '步骤完成，继续下一步');
    case 'receiptLost':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (steps[i].status == MozeDelegationStepStatus.skipped ||
          steps[i].status == MozeDelegationStepStatus.cancelled) {
        return MozeDelegationApplyResult(plan, '步骤已跳过或取消，忽略回执丢失',
            duplicate: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.done) {
        return MozeDelegationApplyResult(plan, '已有回执，忽略重复结果', duplicate: true);
      }
      steps[i] = steps[i].copyWith(
          status: MozeDelegationStepStatus.awaitingVerify,
          error: '回执丢失，等待只读核对');
      return MozeDelegationApplyResult(
          plan.copyWith(steps: steps, status: 'needsVerify'),
          '回执丢失：停在待核对，不重复上传/写入');
    case 'timeout':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (steps[i].status == MozeDelegationStepStatus.skipped ||
          steps[i].status == MozeDelegationStepStatus.cancelled) {
        return MozeDelegationApplyResult(plan, '步骤已跳过或取消，忽略超时',
            duplicate: true);
      }
      if (steps[i].status == MozeDelegationStepStatus.done)
        return MozeDelegationApplyResult(plan, '已完成，忽略超时', duplicate: true);
      steps[i] = steps[i].copyWith(
          status: MozeDelegationStepStatus.awaitingVerify, error: '超时：先只读核对结果');
      return MozeDelegationApplyResult(
          plan.copyWith(steps: steps, status: 'needsVerify'), '超时先只读查结果');
    case 'verifyExisting':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (verifyFoundOutput) {
        steps[i] = steps[i].copyWith(
            status: MozeDelegationStepStatus.done,
            receiptId: event.receiptId ?? steps[i].receiptId,
            resultLocation: event.resultLocation ?? steps[i].resultLocation,
            error: null,
            clearError: true);
        if (event.receiptId != null) receipts[steps[i].id] = event.receiptId!;
        final next = steps.indexWhere((s) =>
            s.status == MozeDelegationStepStatus.pending ||
            s.status == MozeDelegationStepStatus.ready);
        if (next >= 0 && !plan.paused)
          steps[next] =
              steps[next].copyWith(status: MozeDelegationStepStatus.ready);
        final allDone = steps.every((s) =>
            s.status == MozeDelegationStepStatus.done ||
            s.status == MozeDelegationStepStatus.skipped);
        return MozeDelegationApplyResult(
            plan.copyWith(
                steps: steps,
                status: allDone ? 'done' : (plan.paused ? 'paused' : 'running'),
                receipts: receipts),
            '只读核对发现已有输出，不重复上传/写入');
      }
      return MozeDelegationApplyResult(plan, '只读核对未见输出，保持待核对');
    case 'pause':
      return MozeDelegationApplyResult(
          plan.copyWith(paused: true, status: 'paused'), '已暂停后续步骤，已完成结果保留');
    case 'resume':
      return MozeDelegationApplyResult(
          plan.copyWith(paused: false, status: 'running'), '继续执行');
    case 'cancel':
      for (var i = 0; i < steps.length; i++) {
        if (steps[i].status != MozeDelegationStepStatus.done) {
          steps[i] =
              steps[i].copyWith(status: MozeDelegationStepStatus.cancelled);
        }
      }
      return MozeDelegationApplyResult(
          plan.copyWith(steps: steps, status: 'cancelled'), '取消未执行步骤，已完成结果保留');
    case 'stepFailed':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (steps[i].status == MozeDelegationStepStatus.done) {
        return MozeDelegationApplyResult(plan, '步骤已完成，忽略失败回调', duplicate: true);
      }
      steps[i] = steps[i].copyWith(
          status: MozeDelegationStepStatus.failed,
          error: event.error ?? '步骤失败');
      return MozeDelegationApplyResult(
          plan.copyWith(steps: steps, status: 'failed'),
          '步骤失败：${event.error ?? "未知原因"}');
    case 'retry':
      final i = idxOf(event.stepId);
      if (i < 0 || steps[i].status != MozeDelegationStepStatus.failed) {
        return MozeDelegationApplyResult(plan, '只重试失败步骤');
      }
      steps[i] = steps[i].copyWith(
          status: MozeDelegationStepStatus.ready,
          error: null,
          clearError: true);
      return MozeDelegationApplyResult(
          plan.copyWith(steps: steps, status: 'running'), '仅重试失败的一步');
    case 'skip':
      final i = idxOf(event.stepId);
      if (i < 0) return MozeDelegationApplyResult(plan, '未知步骤被拒绝');
      if (!steps[i].optional) {
        return MozeDelegationApplyResult(plan, '必需步骤不能跳过');
      }
      if (steps[i].status == MozeDelegationStepStatus.done) {
        return MozeDelegationApplyResult(plan, '步骤已完成，不能改为跳过');
      }
      if (steps[i].status == MozeDelegationStepStatus.skipped) {
        return MozeDelegationApplyResult(plan, '步骤已跳过', duplicate: true);
      }
      steps[i] = steps[i].copyWith(
          status: MozeDelegationStepStatus.skipped,
          error: null,
          clearError: true);
      final next = steps.indexWhere((s) =>
          s.status == MozeDelegationStepStatus.pending ||
          s.status == MozeDelegationStepStatus.ready);
      if (next >= 0 && !plan.paused) {
        steps[next] =
            steps[next].copyWith(status: MozeDelegationStepStatus.ready);
      }
      final allDone = steps.every((s) =>
          s.status == MozeDelegationStepStatus.done ||
          s.status == MozeDelegationStepStatus.skipped);
      return MozeDelegationApplyResult(
        plan.copyWith(
          steps: steps,
          status: allDone ? 'done' : (plan.paused ? 'paused' : 'running'),
        ),
        '已跳过可选步骤，已完成结果保留',
      );
    case 'fileReplaced':
      // Content/recipient/device change invalidates old confirmation for steps not done.
      var changed = false;
      for (var i = 0; i < steps.length; i++) {
        final actionOrDecision = steps[i].requiresDecision ||
            steps[i].mode == MozeDelegationStepMode.transferFile ||
            steps[i].mode == MozeDelegationStepMode.createDoc;
        final finalStep = steps[i].status == MozeDelegationStepStatus.done ||
            steps[i].status == MozeDelegationStepStatus.skipped ||
            steps[i].status == MozeDelegationStepStatus.cancelled;
        if (actionOrDecision && !finalStep) {
          steps[i] = steps[i].copyWith(
              needsReconfirm: true,
              inputVersion: event.fileVersion ?? steps[i].inputVersion,
              clearReceipt: true,
              clearResultLocation: true,
              clearDigest: true,
              clearError: true);
          receipts.remove(steps[i].id);
          changed = true;
        }
      }
      if (changed)
        return MozeDelegationApplyResult(
            plan.copyWith(steps: steps, status: 'awaitingUser'),
            '输入版本/去向变化，旧确认失效，需要重新确认',
            needsConfirmation: true);
      return MozeDelegationApplyResult(plan, '无待确认步骤受影响');
    case 'confirm':
      if (plan.status == 'cancelled' || plan.status == 'done') {
        return MozeDelegationApplyResult(plan, '委托已结束，不能重新确认');
      }
      if (steps.any((s) => s.id == 'select') &&
          (plan.selectedFileId == null || plan.selectedFileId!.isEmpty)) {
        return MozeDelegationApplyResult(plan, '请先选定文件版本再确认');
      }
      var changed = plan.status == 'awaitingUser';
      for (var i = 0; i < steps.length; i++) {
        if (steps[i].needsReconfirm) {
          steps[i] = steps[i].copyWith(
            clearNeedsReconfirm: true,
            clearError: true,
          );
          changed = true;
        }
        if (steps[i].id == 'select' &&
            steps[i].status == MozeDelegationStepStatus.awaitingUser &&
            plan.selectedFileId != null) {
          steps[i] = steps[i].copyWith(status: MozeDelegationStepStatus.done);
          changed = true;
        }
      }
      if (!changed) {
        return MozeDelegationApplyResult(plan, '当前输入已经确认，无需重复确认',
            duplicate: true);
      }
      final allDone = steps.every((s) =>
          s.status == MozeDelegationStepStatus.done ||
          s.status == MozeDelegationStepStatus.skipped);
      return MozeDelegationApplyResult(
        plan.copyWith(
          steps: steps,
          status: plan.paused ? 'paused' : (allDone ? 'done' : 'running'),
        ),
        '已按当前输入、去向和接收设备重新确认',
      );
  }
  return MozeDelegationApplyResult(plan, '未知事件');
}

// ------------------------------------------------------------- F7 preferences

enum MozePrefScope { global, project, oneOff }

enum MozePrefSource { explicit, suggested }

enum MozePrefKind {
  earlyArrival,
  prepTime,
  quietHours,
  preferredDevice,
  fileDestination,
  replyStyle
}

class MozePreference {
  const MozePreference({
    required this.id,
    required this.kind,
    required this.scope,
    required this.source,
    required this.value,
    required this.createdAtMs,
    this.workspace = 'local',
    this.projectId,
    this.eventId,
    this.status = 'active', // active | disabled | expired
    this.label,
    this.expiresAtMs,
    this.sourceRef,
    this.locked = false,
  });
  final String id;
  final MozePrefKind kind;
  final MozePrefScope scope;
  final MozePrefSource source;
  final Object value;
  final int createdAtMs;
  final String workspace;
  final String? projectId;
  final String? eventId;
  final String status;
  final String? label;
  final int? expiresAtMs;
  final String? sourceRef;

  /// A locked explicit preference wins over conflicting wider preferences of
  /// the same kind, while one-off task exceptions still take precedence.
  final bool locked;

  bool get active => status == 'active';

  MozePreference copyWith({
    String? status,
    Object? value,
    String? label,
    String? sourceRef,
    int? expiresAtMs,
    bool clearExpiry = false,
    String? scopeLabel,
    bool? locked,
  }) =>
      MozePreference(
        id: id,
        kind: kind,
        scope: scope,
        source: source,
        value: value ?? this.value,
        createdAtMs: createdAtMs,
        workspace: workspace,
        projectId: projectId,
        eventId: eventId,
        status: status ?? this.status,
        label: label ?? this.label,
        expiresAtMs: clearExpiry ? null : (expiresAtMs ?? this.expiresAtMs),
        sourceRef: sourceRef ?? this.sourceRef,
        locked: locked ?? this.locked,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'scope': scope.name,
        'source': source.name,
        'value': value,
        'createdAtMs': createdAtMs,
        'workspace': workspace,
        if (projectId != null) 'projectId': projectId,
        if (eventId != null) 'eventId': eventId,
        'status': status,
        if (label != null) 'label': label,
        if (expiresAtMs != null) 'expiresAtMs': expiresAtMs,
        if (sourceRef != null) 'sourceRef': sourceRef,
        'locked': locked,
      };
  static MozePreference? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String) return null;
    return MozePreference(
      id: id,
      kind: MozePrefKind.values.firstWhere((k) => k.name == raw['kind'],
          orElse: () => MozePrefKind.earlyArrival),
      scope: MozePrefScope.values.firstWhere((s) => s.name == raw['scope'],
          orElse: () => MozePrefScope.global),
      source: MozePrefSource.values.firstWhere((s) => s.name == raw['source'],
          orElse: () => MozePrefSource.explicit),
      value: raw['value'] ?? 0,
      createdAtMs:
          raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      workspace:
          raw['workspace'] is String ? raw['workspace'] as String : 'local',
      projectId: raw['projectId'] is String ? raw['projectId'] as String : null,
      eventId: raw['eventId'] is String ? raw['eventId'] as String : null,
      status: raw['status'] is String ? raw['status'] as String : 'active',
      label: raw['label'] is String ? raw['label'] as String : null,
      expiresAtMs: raw['expiresAtMs'] is num
          ? (raw['expiresAtMs'] as num).toInt()
          : null,
      sourceRef: raw['sourceRef'] is String ? raw['sourceRef'] as String : null,
      locked: raw['locked'] == true,
    );
  }
}

class MozePrefResolution {
  const MozePrefResolution({
    required this.value,
    required this.prefId,
    required this.scope,
    required this.sourceLabel,
    this.pref,
    this.ignoreMemory = false,
  });
  final Object? value;
  final String? prefId;
  final MozePrefScope? scope;
  final String sourceLabel;
  final MozePreference? pref;
  final bool ignoreMemory;
}

String mozePreferenceDisplayValue(MozePrefKind kind, Object? value) {
  if (kind == MozePrefKind.quietHours) {
    if (value is Map) {
      final a = value['startHour'], b = value['endHour'];
      if (a is num && b is num) {
        String two(int n) => n.toString().padLeft(2, '0');
        return '${two(a.toInt() % 24)}:00–${two(b.toInt() % 24)}:00';
      }
    }
    return '$value';
  }
  return '${value ?? ''}';
}

String? mozePreferenceValidationError(MozePrefKind kind, Object? value) {
  switch (kind) {
    case MozePrefKind.earlyArrival:
      final n = value is num ? value.toInt() : int.tryParse('$value');
      if (n == null || n < 0 || n > 240) return '提前到场需为 0–240 分钟';
      return null;
    case MozePrefKind.prepTime:
      final n = value is num ? value.toInt() : int.tryParse('$value');
      if (n == null || n < 0 || n > 480) return '准备时间需为 0–480 分钟';
      return null;
    case MozePrefKind.quietHours:
      if (value is! Map) return '安静时段需要开始和结束小时';
      final a = value['startHour'], b = value['endHour'];
      if (a is! num || b is! num) return '安静时段需要开始和结束小时';
      if (a < 0 || a > 23 || b < 0 || b > 23) return '小时需为 0–23';
      return null;
    case MozePrefKind.preferredDevice:
    case MozePrefKind.fileDestination:
    case MozePrefKind.replyStyle:
      final s = '${value ?? ''}'.trim();
      if (s.isEmpty) return '请填写内容';
      if (s.length > 240 || RegExp(r'[\x00-\x1f\x7f]').hasMatch(s))
        return '内容过长或包含非法字符';
      return null;
  }
}

/// Resolves effective preference with precedence: explicit one-off exception
/// for this event > locked project > explicit global > confirmed suggestion.
/// Expired/disabled/wrong-workspace entries are ignored. ignoreMemory returns
/// null and explains fields to fill.
MozePrefResolution mozeResolvePreference({
  required List<MozePreference> prefs,
  required MozePrefKind kind,
  required String workspace,
  required int nowMs,
  String? projectId,
  String? eventId,
  String? projectLockKind,
  bool ignoreMemory = false,
  Set<String> ignoreIds = const {},
}) {
  if (ignoreMemory) {
    return const MozePrefResolution(
        value: null,
        prefId: null,
        scope: null,
        sourceLabel: '本次不使用个人记忆，对应字段需手动填写',
        ignoreMemory: true);
  }
  bool valid(MozePreference p) =>
      p.active &&
      p.kind == kind &&
      p.workspace == workspace &&
      !ignoreIds.contains(p.id) &&
      (p.expiresAtMs == null || p.expiresAtMs! > nowMs);
  MozePreference? pick(bool Function(MozePreference) test) {
    final list = prefs.where((p) => valid(p) && test(p)).toList()
      ..sort((a, b) {
        if (a.scope == b.scope) return b.createdAtMs.compareTo(a.createdAtMs);
        return a.scope.index.compareTo(b.scope.index);
      });
    return list.isEmpty ? null : list.first;
  }

  // One-off exception is the highest priority for this event only.
  var p = pick((x) =>
      x.scope == MozePrefScope.oneOff &&
      x.eventId == eventId &&
      eventId != null);
  // A locked project preference is an explicit scope lock and overrides a
  // conflicting global value. Unlocked project values remain lower priority
  // than an explicit global setting.
  if (projectId != null) {
    final projectPrefs = prefs
        .where((x) =>
            valid(x) &&
            x.scope == MozePrefScope.project &&
            x.projectId == projectId)
        .toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    if (projectLockKind == null || projectLockKind == kind.name) {
      p ??= projectPrefs.where((x) => x.locked).firstOrNull;
    }
  }
  p ??= pick((x) =>
      x.scope == MozePrefScope.global &&
      x.source == MozePrefSource.explicit &&
      x.locked);
  p ??= pick((x) =>
      x.scope == MozePrefScope.global && x.source == MozePrefSource.explicit);
  if (projectId != null &&
      (projectLockKind == null || projectLockKind == kind.name)) {
    final projectPrefs = prefs
        .where((x) =>
            valid(x) &&
            x.scope == MozePrefScope.project &&
            x.projectId == projectId)
        .toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    p ??= projectPrefs.firstOrNull;
  }
  p ??= pick((x) =>
      x.scope == MozePrefScope.global && x.source == MozePrefSource.suggested);
  if (p == null)
    return const MozePrefResolution(
        value: null, prefId: null, scope: null, sourceLabel: '未设置');
  final display = mozePreferenceDisplayValue(kind, p.value);
  final label = switch (kind) {
    MozePrefKind.earlyArrival =>
      '提前 $display 分钟，来自${p.scope == MozePrefScope.oneOff ? "本次例外" : p.scope == MozePrefScope.project ? "项目偏好" : "你的会议偏好"}',
    MozePrefKind.prepTime =>
      '准备 $display 分钟，来自${p.scope == MozePrefScope.oneOff ? "本次例外" : p.scope == MozePrefScope.project ? "项目偏好" : "你的出发准备偏好"}',
    MozePrefKind.quietHours => '安静时段 $display',
    MozePrefKind.preferredDevice => '偏好设备 $display',
    MozePrefKind.fileDestination => '文件去向 $display',
    MozePrefKind.replyStyle => '回复习惯 $display',
  };
  return MozePrefResolution(
      value: p.value,
      prefId: p.id,
      scope: p.scope,
      pref: p,
      sourceLabel: p.sourceRef != null ? '$label（来源：${p.sourceRef}）' : label);
}

bool mozeIsSensitivePreferenceText(String text) {
  return RegExp(
    r'验证码|密码|口令|住址|家庭地址|身份证|护照号|银行卡|卡号|'
    r'联系人资料|通讯录|私人文件|token|api[_-]?key|secret|password|bearer\s',
    caseSensitive: false,
  ).hasMatch(text);
}

/// Resolves quiet hours from F7 preferences for F3 notifications.
({int startHour, int endHour, String sourceLabel, String? prefId})?
    mozeQuietHoursFor({
  required List<MozePreference> prefs,
  required String workspace,
  required int nowMs,
}) {
  final res = mozeResolvePreference(
      prefs: prefs,
      kind: MozePrefKind.quietHours,
      workspace: workspace,
      nowMs: nowMs);
  final v = res.value;
  if (v is Map && v['startHour'] is num && v['endHour'] is num) {
    final s = (v['startHour'] as num).toInt();
    final e = (v['endHour'] as num).toInt();
    if (s >= 0 && s <= 23 && e >= 0 && e <= 23) {
      return (
        startHour: s,
        endHour: e,
        sourceLabel: res.sourceLabel,
        prefId: res.prefId
      );
    }
  }
  return null;
}

/// Suggests a preference after repeated occurrence; never auto-writes active.
MozePreference? mozeSuggestPreferenceFromHistory({
  required List<int> seenValues,
  required MozePrefKind kind,
  required String id,
  required String workspace,
  required int nowMs,
}) {
  if (seenValues.length < 2) return null;
  final counts = <int, int>{};
  for (final v in seenValues) counts[v] = (counts[v] ?? 0) + 1;
  final best = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
  if (best.value < 2) return null;
  return MozePreference(
    id: id,
    kind: kind,
    scope: MozePrefScope.global,
    source: MozePrefSource.suggested,
    value: best.key,
    createdAtMs: nowMs,
    workspace: workspace,
    status: 'disabled',
    label: '建议记住：${best.key}',
    sourceRef: '对话中重复出现 ${best.value} 次（待确认）',
  );
}

// ------------------------------------------------------------- F8 voice state

enum MozeVoicePhase {
  idle,
  listening,
  transcribing,
  thinking,
  speaking,
  paused,
  ended
}

class MozeVoiceSnapshot {
  const MozeVoiceSnapshot({
    required this.phase,
    required this.turnId,
    required this.transcript,
    required this.interim,
    required this.canInterrupt,
    required this.notice,
    this.draft,
    this.rawAudioStored = false,
  });
  final MozeVoicePhase phase;
  final int turnId;
  final String transcript;
  final String interim;
  final bool canInterrupt;
  final String notice;
  final MozeActionDraft? draft;
  final bool rawAudioStored;
}

class MozeVoiceController {
  MozeVoicePhase _phase = MozeVoicePhase.idle;
  int _turn = 0;
  String _transcript = '';
  String _interim = '';
  String _notice = '';
  MozeActionDraft? _draft;
  final List<String> _history = [];
  bool _textOnly = false;

  MozeVoiceSnapshot get snapshot => MozeVoiceSnapshot(
        phase: _phase,
        turnId: _turn,
        transcript: _transcript,
        interim: _interim,
        canInterrupt: _phase == MozeVoicePhase.speaking ||
            _phase == MozeVoicePhase.listening,
        notice: _notice,
        draft: _draft,
        rawAudioStored: false,
      );
  List<String> get history => List.unmodifiable(_history);
  bool get textOnly => _textOnly;

  void start({bool textOnly = false, MozeActionDraft? resumeDraft}) {
    _turn++;
    _phase = MozeVoicePhase.listening;
    _interim = '';
    _transcript = '';
    _draft = resumeDraft ?? _draft;
    _notice = textOnly ? '仅输出文字（不朗读）' : '正在听取（不保存原始录音）';
    _textOnly = textOnly;
  }

  void onPartial(String text, {int? turnId}) {
    if (turnId != null && turnId != _turn) return; // stale callback ignored
    if (_phase != MozeVoicePhase.listening &&
        _phase != MozeVoicePhase.transcribing) return;
    _interim = text;
    _phase = MozeVoicePhase.transcribing;
  }

  /// Commits a spoken phrase; an edit phrase ("改成四点，地点不变") updates the
  /// same draft instead of creating a second item.
  void onFinal(String text, {int? turnId, int? tzOffsetMinutes}) {
    if (turnId != null && turnId != _turn) return;
    if (_phase == MozeVoicePhase.idle || _phase == MozeVoicePhase.ended) return;
    _history.add(text);
    _interim = '';
    _transcript = text;
    final isEdit =
        RegExp(r'改成|改到|改为|换成|提前到|推迟到').hasMatch(text) && _draft != null;
    if (isEdit) {
      _draft = mozeApplyActionEdit(_draft!, text,
          tzOffsetMinutes: tzOffsetMinutes ?? _draft!.tzOffsetMinutes);
      _notice = '已更新同一草案';
    } else if (RegExp(r'地点不变|时间不变').hasMatch(text) && _draft != null) {
      _draft = mozeApplyActionEdit(_draft!, text,
          tzOffsetMinutes: tzOffsetMinutes ?? _draft!.tzOffsetMinutes);
      _notice = '已按改口更新同一草案';
    } else if (_draft != null &&
        _draft!.startAtMs != null &&
        !mozeHasPrimaryTimePhrase(text) &&
        RegExp(r'过去|路程|路上|提前|没收到|未收到|提醒|不要替|别替|带上|带').hasMatch(text)) {
      final tz = tzOffsetMinutes ?? _draft!.tzOffsetMinutes;
      final meetStart = _draft!.startAtMs!;
      final supp = mozeParseActionDraftSegment(
        text,
        workspace: _draft!.workspace,
        receivedAtMs: meetStart,
        tzOffsetMinutes: tz,
      );
      if (supp != null) {
        var fAt = supp.followUpAtMs;
        if (fAt != null) {
          final meetLocal = DateTime.fromMillisecondsSinceEpoch(
              meetStart + tz * 60000,
              isUtc: true);
          final fLocal = DateTime.fromMillisecondsSinceEpoch(fAt + tz * 60000,
              isUtc: true);
          var h = fLocal.hour;
          if (meetLocal.hour >= 12 && h >= 1 && h <= 7) h += 12;
          fAt = DateTime.utc(meetLocal.year, meetLocal.month, meetLocal.day, h,
                      fLocal.minute)
                  .millisecondsSinceEpoch -
              tz * 60000;
        }
        _draft = _draft!.copyWith(
          travelMinutes: supp.travelMinutes ?? _draft!.travelMinutes,
          prepMinutes: supp.prepMinutes ?? _draft!.prepMinutes,
          earlyArrivalMinutes:
              supp.earlyArrivalMinutes ?? _draft!.earlyArrivalMinutes,
          bringItems:
              supp.bringItems.isNotEmpty ? supp.bringItems : _draft!.bringItems,
          followUpCondition:
              supp.followUpCondition ?? _draft!.followUpCondition,
          followUpAtMs: fAt ?? _draft!.followUpAtMs,
          followUpLeadingMinutes:
              supp.followUpLeadingMinutes ?? _draft!.followUpLeadingMinutes,
          forbidAutoSend: supp.forbidAutoSend || _draft!.forbidAutoSend,
          counterpart: supp.counterpart ?? _draft!.counterpart,
        );
        _notice = '已把补充条件合并到同一草案';
      }
    } else {
      _draft = mozeParseActionDraftSegment(
        text,
        workspace: _draft?.workspace ?? 'local',
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
        tzOffsetMinutes: tzOffsetMinutes ?? 540,
      );
      _notice = '已生成候选动作，需确认';
    }
    _phase = _textOnly ? MozeVoicePhase.transcribing : MozeVoicePhase.speaking;
  }

  /// Button interrupt: stop speaking immediately, keep transcript/draft.
  void interruptSpeech() {
    if (_phase == MozeVoicePhase.speaking) {
      _turn++;
      _phase = MozeVoicePhase.listening;
      _interim = '';
      _notice = '已打断朗读，可继续说';
    }
  }

  /// Invalidate stale audio callbacks after stopping.
  void stop({String reason = 'user'}) {
    _turn++;
    _phase = MozeVoicePhase.idle;
    _interim = '';
    _notice = switch (reason) {
      'bluetooth' => '蓝牙切换，已安全停止录音与朗读',
      'headset' => '耳机拔出，已安全停止',
      'route_changed' => '音频设备已切换，已安全停止录音与朗读',
      'audio_focus' => '系统来电或其他音频占用，已安全停止',
      'lock' => '锁屏，已暂停并停止外放',
      'permission_denied' || 'revoked' => '麦克风权限已撤销，已停止',
      'background' => '应用进入后台，已停止',
      'workspace_changed' => '已切换工作区，语音已停止',
      'dismissed' => '已关闭语音面板，草稿仍保留',
      _ => '已停止，麦克风已释放',
    };
  }

  void onRouteChange(String route, {bool speakingOnExternal = false}) {
    final normalized = switch (route) {
      'bluetooth_lost' || 'bluetooth' => 'bluetooth',
      'headset_unplugged' || 'headset' => 'headset',
      'permission_denied' || 'revoked' => 'revoked',
      _ => route,
    };
    if (const {
      'bluetooth',
      'headset',
      'route_changed',
      'audio_focus',
      'lock',
      'background',
      'revoked',
      'workspace_changed',
      'dismissed',
    }.contains(normalized)) {
      stop(reason: normalized);
    }
  }

  /// Confirm candidate only after explicit trusted-surface confirmation.
  MozeActionDraft? confirmCandidate() {
    if (_draft == null) return null;
    final confirmed = _draft!.copyWith(confirmed: true);
    _draft = confirmed;
    _phase = MozeVoicePhase.ended;
    _notice = '候选动作已确认（语音本身不直接执行）';
    return confirmed;
  }

  void clear() {
    _turn++;
    _phase = MozeVoicePhase.idle;
    _transcript = '';
    _interim = '';
    _draft = null;
    _notice = '';
  }
}
