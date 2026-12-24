// Moze 0.7.0 F6 delegation controller: real paired-Mac Companion flows.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/moze_bridge.dart';
import '../../handoff_history.dart';
import '../v060/editable_doc.dart';
import '../v060/source_ref.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'followup_watch_700.dart';
import 'v070_platform.dart';
import '../../core/moze_diagnostics_log.dart';

class MozeV070DelegationController extends ChangeNotifier {
  MozeV070DelegationController._();
  static final MozeV070DelegationController shared =
      MozeV070DelegationController._();

  final Map<String, bool> _busy = {};
  final Map<String, String> _errors = {};
  final Map<String, String> _progress = {};
  final Map<String, MozeDelegationCandidate> _candidates = {};
  final Set<String> _openedPaths = {};
  int _seq = 0;

  bool isBusy(String planId) => _busy[planId] == true;
  String? errorFor(String planId) => _errors[planId];
  String? progressFor(String planId) => _progress[planId];
  bool wasOpened(String? path) =>
      path != null && path.isNotEmpty && _openedPaths.contains(path);

  void _setBusy(String planId, bool busy, {String? error, String? progress}) {
    _busy[planId] = busy;
    if (error != null) {
      _errors[planId] = error;
    } else if (busy) {
      _errors.remove(planId);
    }
    if (progress != null) _progress[planId] = progress;
    if (!busy) _progress.remove(planId);
    notifyListeners();
  }

  static String? _deviceIdOf(MozeDelegationPlan plan, String prefix) {
    for (final s in plan.steps) {
      if (s.deviceId.startsWith(prefix))
        return s.deviceId.substring(prefix.length);
    }
    return null;
  }

  static bool _needsReconfirmation(MozeDelegationPlan plan) =>
      plan.status == 'awaitingUser' || plan.steps.any((s) => s.needsReconfirm);

  static bool _matchesSelectedIdentity(
    MozeDelegationPlan plan,
    MozeDelegationCandidate candidate,
  ) {
    final expectedName = plan.receipts['selected_name']?.trim();
    if (expectedName != null &&
        expectedName.isNotEmpty &&
        expectedName != candidate.name) {
      return false;
    }
    final expectedPath = plan.receipts['selected_path']?.trim();
    if (expectedPath != null &&
        expectedPath.isNotEmpty &&
        expectedPath != candidate.path) {
      return false;
    }
    final expectedBytes =
        int.tryParse(plan.receipts['selected_bytes']?.trim() ?? '');
    if (expectedBytes != null && expectedBytes != candidate.bytes) return false;
    final transfer = plan.steps.where((s) => s.id == 'transfer').firstOrNull;
    final expectedDigest = [
      plan.receipts['selected_digest'],
      transfer?.inputVersion,
    ]
        .whereType<String>()
        .map((s) => s.trim().toLowerCase())
        .firstWhere((s) => s.isNotEmpty, orElse: () => '');
    if (expectedDigest.isNotEmpty) {
      final actual =
          (candidate.digest ?? candidate.version).trim().toLowerCase();
      if (actual != expectedDigest) return false;
    }
    return true;
  }

  /// Reads the per-device grants confirmed by the paired Mac. This is a
  /// read-only preflight; mutating grants still happens on the Mac.
  Future<
      ({
        Set<String> capabilities,
        bool paired,
        bool online,
        String? error,
        String? status,
      })> loadCapabilities(String deviceId) async {
    if (!mozeValidHandoffDeviceId(deviceId) &&
        !RegExp(r'^[A-Za-z0-9_.:-]{1,120}$').hasMatch(deviceId)) {
      return (
        capabilities: const <String>{},
        paired: false,
        online: false,
        error: '已配对电脑编号无效',
        status: 'invalid',
      );
    }
    try {
      final res = await MozeV070Native.instance
          .computerCapabilities(deviceId: deviceId);
      if (res['ok'] != true) {
        final status =
            res['status'] as String? ?? res['code'] as String? ?? 'unavailable';
        final fallback = switch (status) {
          'unpaired' || 'revoked' => '这台 Mac 的配对或授权已撤销，请重新配对',
          'offline' || 'timeout' => 'Mac 当前离线，稍后重新连接后再试',
          'permission' || 'permission_denied' => '这台 Mac 尚未确认所需权限',
          _ => '无法读取这台 Mac 的权限状态',
        };
        return (
          capabilities: const <String>{},
          paired: status != 'unpaired' && status != 'revoked',
          online: status != 'offline' && status != 'timeout',
          error: (res['error'] as String?)?.trim().isNotEmpty == true
              ? (res['error'] as String).trim()
              : fallback,
          status: status,
        );
      }
      final raw = res['capabilities'];
      final caps = <String>{};
      if (raw is Map) {
        for (final entry in raw.entries) {
          if (entry.value == true) caps.add('${entry.key}');
        }
      }
      return (
        capabilities: Set.unmodifiable(caps),
        paired: res['paired'] != false,
        online: true,
        error: null,
        status: null,
      );
    } catch (e) {
      return (
        capabilities: const <String>{},
        paired: false,
        online: false,
        error: '无法读取权限状态：$e',
        status: 'unavailable',
      );
    }
  }

  Future<({bool ok, String? status, String? error})> _validatePlanWithRemote(
    MozeDelegationPlan plan,
  ) async {
    final macId = _deviceIdOf(plan, 'mac:');
    if (macId == null) {
      return (ok: false, status: 'invalid', error: '委托缺少目标 Mac');
    }
    final loaded = await loadCapabilities(macId);
    if (loaded.error != null) {
      return (
        ok: false,
        status: loaded.status ?? 'unavailable',
        error: loaded.error
      );
    }
    final macCaps = loaded.capabilities;
    final phoneCaps = <String>{
      'pair',
      if (macCaps.contains('transferFile')) 'transferFile',
      if (macCaps.contains('assistantFiles')) 'assistantFiles',
    };
    final checked = mozeValidateDelegationPlan(
      plan,
      {
        'mac:$macId': macCaps,
        'phone': phoneCaps,
      },
      pairedDevices: {'phone', 'mac:$macId'},
    );
    if (!checked.ok) {
      return (
        ok: false,
        status: 'permission',
        error: checked.errors.join('；'),
      );
    }
    return (ok: true, status: null, error: null);
  }

  static MozeDelegationCandidate _candidateFromRaw(Map<String, Object?> m) =>
      MozeDelegationCandidate(
        id: m['id'] is String ? m['id'] as String : '',
        name: m['name'] is String ? m['name'] as String : '',
        path: (m['relativePath'] ?? m['path'] ?? m['name']) is String
            ? (m['relativePath'] ?? m['path'] ?? m['name']) as String
            : '',
        version: m['version'] is String
            ? m['version'] as String
            : (m['sha256'] as String? ?? ''),
        modifiedMs:
            m['modifiedMs'] is num ? (m['modifiedMs'] as num).toInt() : 0,
        bytes: m['bytes'] is num ? (m['bytes'] as num).toInt() : 0,
        digest: m['sha256'] is String
            ? m['sha256'] as String
            : (m['version'] as String?),
      );

  /// Lists real candidates from the Mac's user-selected shared directory.
  Future<
      ({
        List<MozeDelegationCandidate> candidates,
        String? label,
        String? error
      })> listCandidates(String deviceId, {String? name}) async {
    final res = await MozeV070Native.instance
        .delegateList(deviceId: deviceId, name: name);
    if (res['ok'] != true) {
      final code = res['status'] ?? res['code'] ?? 'failed';
      final msg = res['error'] as String?;
      final friendly = switch (code) {
        'unpaired' => '这台 Mac 尚未配对或配对已撤销',
        'offline' => 'Mac 当前离线',
        'permission' => 'Mac 未允许文件访问；请在 Mac 的远程访问设置中授予文件权限',
        'needs_directory' => '请先在 Mac 端选择要共享的目录',
        'revoked' => '这台 Mac 的配对或权限已撤销',
        'unsupported' => 'Mac 上的 Companion 版本不支持委托',
        _ => msg ?? '无法读取 Mac 共享目录',
      };
      return (
        candidates: const <MozeDelegationCandidate>[],
        label: null,
        error: friendly
      );
    }
    final raw = res['candidates'];
    final list = <MozeDelegationCandidate>[];
    if (raw is List) {
      for (final row in raw) {
        if (row is! Map) continue;
        final c = _candidateFromRaw(Map<String, Object?>.from(row));
        if (c.id.isNotEmpty && c.name.isNotEmpty) list.add(c);
      }
    }
    return (
      candidates: list,
      label: res['sharedDirLabel'] as String?,
      error: null
    );
  }

  /// Creates a structured transfer plan from real Mac candidates. The plan
  /// does not transfer anything until the user picks one and confirms.
  Future<({MozeDelegationPlan? plan, String? error})> createFileTransferPlan({
    required String workspace,
    required String deviceId,
    required String deviceLabel,
    String? requestedName,
    required List<MozeDelegationCandidate> candidates,
    int? nowMs,
  }) async {
    if (candidates.isEmpty) {
      return (plan: null, error: 'Mac 共享目录里没有匹配的文件');
    }
    final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final planId = 'f6_${at}_${++_seq}';
    final rawPlan = mozePlanMacFileTransfer(
      planId: planId,
      workspace: workspace,
      macDeviceId: deviceId,
      candidates: candidates,
      recipientDeviceId: 'phone',
      nowMs: at,
      requestedName: requestedName,
    );
    final plan = nowMs == null
        ? rawPlan.copyWith(expiresAtMs: at + const Duration(hours: 24).inMilliseconds)
        : rawPlan;
    for (final c in candidates) {
      _candidates['$planId|${c.id}'] = c;
    }
    await MozeAssistant700Store.shared.upsertPlan(workspace, plan);
    _errors.remove(planId);
    notifyListeners();
    return (plan: plan, error: null);
  }

  Future<void> selectCandidate(String workspace, String planId,
      MozeDelegationCandidate candidate) async {
    _candidates['$planId|${candidate.id}'] = candidate;
    await MozeAssistant700Store.shared.applyPlanEvent(
      workspace,
      planId,
      MozeDelegationEvent(
          kind: 'select',
          selectedFileId: candidate.id,
          fileVersion: candidate.version),
    );
    final store = MozeAssistant700Store.shared;
    final plan =
        store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
    if (plan != null) {
      final destinationPref = mozeResolvePreference(
        prefs: store.prefsFor(workspace),
        kind: MozePrefKind.fileDestination,
        workspace: workspace,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      final destinationToken =
          '${destinationPref.value ?? ''}'.trim().toLowerCase() == 'inbox'
              ? 'inbox'
              : 'task';
      await store.upsertPlan(
        workspace,
        plan.copyWith(receipts: {
          ...plan.receipts,
          'selected_name': candidate.name,
          'selected_path': candidate.path,
          'selected_bytes': '${candidate.bytes}',
          'selected_digest': candidate.digest ?? candidate.version,
          'selected_destination': destinationToken,
          'selected_destination_source': destinationPref.sourceLabel,
          'selected_recipient': plan.recipientDeviceId ?? 'phone',
          if (_deviceIdOf(plan, 'mac:') case final deviceId?)
            'selected_device': deviceId,
        }),
      );
    }
    notifyListeners();
  }

  Future<MozeDelegationCandidate?> _resolveCandidate(
    String workspace,
    MozeDelegationPlan plan,
    String deviceId,
  ) async {
    final id = plan.selectedFileId;
    if (id == null || id.isEmpty) return null;
    final cached = _candidates['${plan.id}|$id'];
    if (cached != null) return cached;
    // After restart: re-list real candidates and match the stable candidate id.
    final listed = await listCandidates(deviceId);
    if (listed.error != null) {
      _errors[plan.id] = listed.error!;
      return null;
    }
    final match = listed.candidates.where((c) => c.id == id).firstOrNull;
    if (match == null) return null;
    _candidates['${plan.id}|$id'] = match;
    return match;
  }

  Future<bool> _blockIfExpired(String workspace, MozeDelegationPlan plan) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (plan.status == 'expired') {
      _errors[plan.id] = '委托已过期，未执行；请重新发起委托';
      notifyListeners();
      return true;
    }
    if (plan.isExpiredAt(now)) {
      await MozeAssistant700Store.shared
          .upsertPlan(workspace, plan.copyWith(status: 'expired'));
      _errors[plan.id] = '委托已过期，未执行；请重新发起委托';
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Explicit user action ("把这份传到手机"): fetch the one selected file,
  /// verify identity/size/digest, and record the receipt. Idempotent: if the
  /// file already arrived, the native bridge reuses it without re-transfer.
  Future<Map<String, Object?>> sendSelectedToPhone(
    String workspace,
    String planId, {
    bool userConfirmed = false,
    bool verifyOnly = false,
  }) async {
    final store = MozeAssistant700Store.shared;
    final plan =
        store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
    if (plan == null)
      return const {'ok': false, 'status': 'missing', 'error': '委托不存在'};
    if (await _blockIfExpired(workspace, plan)) {
      return {'ok': false, 'status': 'expired', 'error': _errors[planId]};
    }
    if (plan.status == 'cancelled' ||
        (plan.steps.any((s) =>
                s.id == 'transfer' &&
                s.status == MozeDelegationStepStatus.done) &&
            plan.steps.any((s) =>
                s.id == 'verify' &&
                s.status == MozeDelegationStepStatus.done))) {
      return {'ok': true, 'status': 'already_completed', 'existing': true};
    }
    if (plan.selectedFileId == null || plan.selectedFileId!.isEmpty) {
      return const {
        'ok': false,
        'status': 'not_selected',
        'error': '请先核对版本并选定一份文件'
      };
    }
    final destinationPref = mozeResolvePreference(
      prefs: store.prefsFor(workspace),
      kind: MozePrefKind.fileDestination,
      workspace: workspace,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    final destinationToken =
        '${destinationPref.value ?? ''}'.trim().toLowerCase();
    final fileDestination = destinationToken == 'inbox' ? 'inbox' : 'task';
    final currentRecipient = plan.recipientDeviceId ?? 'phone';
    final confirmedDestination = plan.receipts['selected_destination'];
    final confirmedRecipient = plan.receipts['selected_recipient'];
    if ((confirmedDestination != null &&
            confirmedDestination != fileDestination) ||
        (confirmedRecipient != null &&
            confirmedRecipient != currentRecipient)) {
      await store.applyPlanEvent(
        workspace,
        planId,
        const MozeDelegationEvent(kind: 'fileReplaced'),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      _errors[planId] = '文件去向或接收设备已变化，旧确认已失效，请重新确认';
      notifyListeners();
      return const {
        'ok': false,
        'status': 'needs_reconfirmation',
        'error': '文件去向或接收设备已变化，旧确认已失效，请重新确认',
      };
    }
    if (_needsReconfirmation(plan)) {
      return const {
        'ok': false,
        'status': 'needs_reconfirmation',
        'error': '文件版本、去向或确认条件已变化，请重新核对并确认这一份'
      };
    }
    if (!userConfirmed) {
      return const {
        'ok': false,
        'status': 'needs_confirmation',
        'error': '需要你明确点“把这份传到手机”才会传输'
      };
    }
    if (isBusy(planId))
      return const {'ok': false, 'status': 'busy', 'error': '正在处理中'};
    final deviceId = _deviceIdOf(plan, 'mac:');
    if (deviceId == null)
      return const {'ok': false, 'status': 'invalid', 'error': '委托缺少目标 Mac'};
    final preflight = await _validatePlanWithRemote(plan);
    if (!preflight.ok) {
      return {
        'ok': false,
        'status': preflight.status ?? 'permission',
        'error': preflight.error ?? '委托所需权限尚未确认',
      };
    }
    final candidate = await _resolveCandidate(workspace, plan, deviceId);
    if (candidate == null) {
      _errors[planId] = '选定文件已发生变化或不可用，请重新选择版本';
      notifyListeners();
      return const {
        'ok': false,
        'status': 'changed',
        'error': '选定文件已发生变化或不可用，请重新选择版本'
      };
    }
    if (!_matchesSelectedIdentity(plan, candidate)) {
      await store.applyPlanEvent(
        workspace,
        planId,
        MozeDelegationEvent(
          kind: 'fileReplaced',
          fileVersion: candidate.version,
        ),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      _errors[planId] = '选定文件已被替换或摘要变化，旧确认已失效，请重新核对';
      notifyListeners();
      return {
        'ok': false,
        'status': 'changed',
        'code': 'needs_reconfirmation',
        'error': '选定文件已被替换或摘要变化，旧确认已失效，请重新核对',
      };
    }
    final transferStep =
        plan.steps.where((s) => s.id == 'transfer').firstOrNull;
    final verifyStep = plan.steps.where((s) => s.id == 'verify').firstOrNull;
    // Timeout/lost-receipt recovery is read-only until an existing output is
    // actually found. Never turn a verification click into a second write.
    final mustVerifyFirst = verifyOnly ||
        plan.status == 'needsVerify' ||
        transferStep?.status == MozeDelegationStepStatus.awaitingVerify ||
        (transferStep?.status == MozeDelegationStepStatus.done &&
            verifyStep?.status != MozeDelegationStepStatus.done);
    _setBusy(planId, true, progress: '正在从 Mac 读取 ${candidate.name}…');
    var current = plan;
    Future<void> apply(MozeDelegationEvent ev,
        {bool verifyFound = false}) async {
      final r = await store.applyPlanEvent(workspace, planId, ev,
          verifyFoundOutput: verifyFound,
          nowMs: DateTime.now().millisecondsSinceEpoch);
      current = r.plan;
    }

    try {
      // If a previous attempt paused the plan, starting the transfer requires resume.
      if (current.paused) {
        return const {
          'ok': false,
          'status': 'paused',
          'error': '委托已暂停；继续后才会传输'
        };
      }
      await apply(
          const MozeDelegationEvent(kind: 'stepStarted', stepId: 'transfer'));
      final transferId =
          'tx_${mozeSha256Hex('${planId}|${candidate.id}|${candidate.version}').substring(0, 20)}';
      final res = await MozeV070Native.instance.delegateFetch({
        'deviceId': deviceId,
        'planId': planId,
        'candidateId': candidate.id,
        'name': candidate.name,
        'size': candidate.bytes,
        'sha256': candidate.digest ?? candidate.version,
        'transferId': transferId,
        'verifyOnly': mustVerifyFirst,
        'destination': fileDestination,
      });
      final status = res['status'] as String? ?? 'failed';
      if (res['ok'] == true && status == 'received') {
        final path = res['path'] as String?;
        final sha =
            res['sha256'] as String? ?? candidate.digest ?? candidate.version;
        final receipt = 'rcpt_${sha.substring(0, sha.length.clamp(0, 16))}';
        await apply(MozeDelegationEvent(
          kind: 'stepSucceeded',
          stepId: 'transfer',
          receiptId: receipt,
          resultLocation: path,
          digest: sha,
        ));
        await apply(MozeDelegationEvent(
          kind: 'stepSucceeded',
          stepId: 'verify',
          receiptId: receipt,
          resultLocation: path,
          digest: sha,
        ));
        final latestPlan =
            store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
        if (latestPlan != null) {
          await store.upsertPlan(
            workspace,
            latestPlan.copyWith(receipts: {
              ...latestPlan.receipts,
              'file_destination': fileDestination,
              'file_destination_source': destinationPref.sourceLabel,
            }),
          );
        }
        final digestEv = MozeEvidenceEvent(
          id: 'file_${planId}_$receipt',
          kind: 'file_received',
          atMs: DateTime.now().millisecondsSinceEpoch,
          workspace: workspace,
          deliverableName: candidate.name,
          fileDigest: sha,
          deviceId: deviceId,
          fromDeviceId: deviceId,
          fileVersion: candidate.version,
          sourceId: 'plan:$planId',
        );
        // Fulfil only follow-up cases explicitly bound to this plan/device/file.
        for (final c in store.casesFor(workspace)) {
          if (c.status != MozeFollowUpStatus.fulfilled &&
              c.status != MozeFollowUpStatus.cancelled) {
            if (c.evidenceKind == 'file_received' &&
                c.allowedDeviceIds.contains(deviceId) &&
                (c.deliverableName == null ||
                    c.deliverableName == candidate.name) &&
                (c.evidenceSourceId == null ||
                    c.evidenceSourceId == 'plan:$planId')) {
              await store.applyFollowUpEvidence(workspace, c.id, [digestEv]);
            }
          }
        }
        // Integrate with the existing metadata-only handoff history. This is
        // best-effort after the byte digest has already been verified.
        if (mozeValidHandoffScope(workspace) &&
            mozeValidHandoffDeviceId(deviceId)) {
          await MozeHandoffLedger.instance.recordMacToPhoneReceipt(
            macId: deviceId,
            workspace: workspace,
            requestedName: candidate.name,
            savedName: path == null || path.isEmpty
                ? candidate.name
                : path.split('/').last,
            size: candidate.bytes,
            sha256: sha,
            transferId: transferId,
            sourceDevice: deviceId,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
        if (path != null) _openedPaths.remove(path);
        _errors.remove(planId);
        return {
          'ok': true,
          'status': 'received',
          'path': path,
          'name': candidate.name,
          'bytes': candidate.bytes,
          'sha256': sha,
          'transferId': transferId,
          'reused': res['reused'] == true,
          'destination': fileDestination,
          'destinationSource': destinationPref.sourceLabel,
        };
      }
      if (status == 'changed') {
        await apply(MozeDelegationEvent(
          kind: 'fileReplaced',
          fileVersion: candidate.version,
        ));
        _errors[planId] = '文件已替换或摘要不一致，旧确认已失效，需要重新核对';
        return res;
      }
      if (status == 'not_found') {
        final transferDone = current.steps.any((s) =>
            s.id == 'transfer' && s.status == MozeDelegationStepStatus.done);
        await apply(MozeDelegationEvent(
          kind: transferDone ? 'timeout' : 'receiptLost',
          stepId: transferDone ? 'verify' : 'transfer',
        ));
        _errors[planId] = '尚未发现到达的文件，仍停在待核对；不会自动重复传输';
        return res;
      }
      if (status == 'offline' || status == 'timeout') {
        await apply(MozeDelegationEvent(kind: 'timeout', stepId: 'transfer'));
        _errors[planId] = 'Mac 暂时离线或超时；稍后“只读核对”会先查原任务，已到达就不会重传';
        return res;
      }
      final reason = (res['error'] as String?) ?? '传输失败';
      await apply(MozeDelegationEvent(
          kind: 'stepFailed', stepId: 'transfer', error: reason));
      _errors[planId] = reason;
      return res;
    } catch (e) {
      _errors[planId] = '传输失败：$e';
      return {'ok': false, 'status': 'failed', 'error': '$e'};
    } finally {
      _setBusy(planId, false);
    }
  }

  /// Read-only resume: first check existing output (no re-upload) and verify.
  Future<Map<String, Object?>> resumeVerify(
      String workspace, String planId) async {
    final plan = MozeAssistant700Store.shared
        .plansFor(workspace)
        .where((p) => p.id == planId)
        .firstOrNull;
    if (plan == null) return const {'ok': false, 'status': 'missing'};
    if (await _blockIfExpired(workspace, plan)) {
      return {'ok': false, 'status': 'expired', 'error': _errors[planId]};
    }
    if (plan.status == 'awaitingUser' &&
        plan.steps.any((s) => s.needsReconfirm)) {
      return const {
        'ok': false,
        'status': 'needs_reconfirmation',
        'error': '输入版本或去向变化，请重新确认'
      };
    }
    if (plan.steps.any((s) => s.id == 'createChecklist')) {
      if (plan.status == 'done' &&
          plan.steps.any((s) =>
              s.id == 'createChecklist' &&
              s.status == MozeDelegationStepStatus.done)) {
        return {
          'ok': true,
          'status': 'already_completed',
          'location': plan.steps
              .where((s) => s.id == 'createChecklist')
              .firstOrNull
              ?.resultLocation,
          'sha256': plan.steps
              .where((s) => s.id == 'createChecklist')
              .firstOrNull
              ?.digest,
        };
      }
      if (plan.status == 'paused') {
        return const {'ok': false, 'status': 'paused', 'error': '委托已暂停'};
      }
      return verifyPrepDoc(workspace, planId);
    }
    if (plan.status == 'paused') {
      return const {'ok': false, 'status': 'paused', 'error': '委托已暂停'};
    }
    if (plan.status == 'done') {
      return {'ok': true, 'status': 'already_completed'};
    }
    final transfer = plan.steps.where((s) => s.id == 'transfer').firstOrNull;
    if (transfer?.status == MozeDelegationStepStatus.awaitingVerify ||
        plan.status == 'needsVerify' ||
        plan.status == 'failed') {
      return sendSelectedToPhone(
        workspace,
        planId,
        userConfirmed: true,
        verifyOnly: true,
      );
    }
    return const {'ok': false, 'status': 'not_started', 'error': '尚未开始传输'};
  }

  /// Read-only verification for the Mac checklist output. Sends only the plan
  /// identity; never resends the document or asks the Mac to write again.
  Future<Map<String, Object?>> verifyPrepDoc(
    String workspace,
    String planId,
  ) async {
    final store = MozeAssistant700Store.shared;
    final plan =
        store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
    if (plan == null) {
      return const {'ok': false, 'status': 'missing', 'error': '委托不存在'};
    }
    if (await _blockIfExpired(workspace, plan)) {
      return {'ok': false, 'status': 'expired', 'error': _errors[planId]};
    }
    if (_needsReconfirmation(plan)) {
      return const {
        'ok': false,
        'status': 'needs_reconfirmation',
        'error': '输入、目标目录或确认条件已变化，请重新确认后再核对'
      };
    }
    final deviceId = _deviceIdOf(plan, 'mac:');
    if (deviceId == null) {
      return const {'ok': false, 'status': 'invalid', 'error': '委托缺少目标 Mac'};
    }
    final preflight = await _validatePlanWithRemote(plan);
    if (!preflight.ok) {
      return {
        'ok': false,
        'status': preflight.status ?? 'permission',
        'error': preflight.error ?? '核对所需权限尚未确认',
      };
    }
    if (isBusy(planId)) {
      return const {'ok': false, 'status': 'busy', 'error': '正在处理中'};
    }
    _setBusy(planId, true, progress: '只读核对 Mac 上的清单…');
    try {
      final res = await MozeV070Native.instance.delegateVerify(
        deviceId: deviceId,
        planId: planId,
      );
      final status = res['status'] as String? ?? 'failed';
      if (res['ok'] == true && status == 'verified') {
        final location = res['location'] as String?;
        final sha = res['sha256'] as String?;
        final bytes = res['bytes'] is num ? (res['bytes'] as num).toInt() : 0;
        final receipt =
            'rcpt_${(sha ?? '').padRight(8, '0').substring(0, 8)}${bytes}_$planId';
        await store.applyPlanEvent(
          workspace,
          planId,
          MozeDelegationEvent(
            kind: 'verifyExisting',
            stepId: 'createChecklist',
            receiptId: receipt,
            resultLocation: location,
            digest: sha,
          ),
          verifyFoundOutput: true,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        final updated =
            store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
        final returned =
            updated?.steps.where((s) => s.id == 'returnResult').firstOrNull;
        if (returned != null &&
            returned.status != MozeDelegationStepStatus.done &&
            updated?.status != 'cancelled') {
          await store.applyPlanEvent(
            workspace,
            planId,
            MozeDelegationEvent(
              kind: 'stepSucceeded',
              stepId: 'returnResult',
              receiptId: receipt,
              resultLocation: location,
              digest: sha,
            ),
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
        _errors.remove(planId);
        return {
          ...res,
          'ok': true,
          'status': 'verified',
          'existing': true,
          'fileName': location?.split('/').last,
          'receiptId': receipt,
        };
      }
      if (status == 'replaced' || status == 'not_found') {
        await store.applyPlanEvent(
          workspace,
          planId,
          MozeDelegationEvent(
            kind: 'stepFailed',
            stepId: 'createChecklist',
            error: status == 'replaced'
                ? 'Mac 上的清单被替换，摘要不一致，需要重新核对'
                : '未找到之前的清单，停在待核对，不会重复写入',
          ),
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
        _errors[planId] =
            status == 'replaced' ? 'Mac 上的清单已被替换，摘要不一致' : '未找到之前的清单，停在待核对';
        return res;
      }
      _errors[planId] = (res['error'] as String?) ?? '只读核对未完成';
      return res;
    } catch (e) {
      _errors[planId] = '只读核对失败：$e';
      return {'ok': false, 'status': 'failed', 'error': '$e'};
    } finally {
      _setBusy(planId, false);
    }
  }

  Future<MozeDelegationApplyResult?> transition(
      String workspace, String planId, MozeDelegationEvent ev,
      {bool verifyFound = false}) async {
    if (isBusy(planId)) return null;
    final r = await MozeAssistant700Store.shared.applyPlanEvent(
      workspace,
      planId,
      ev,
      verifyFoundOutput: verifyFound,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    notifyListeners();
    return r;
  }

  /// Explicitly renews a confirmation after inputs, target directory or
  /// recipient changed. Old receipts were cleared by the invalidation event;
  /// this only clears the confirmation gate and never executes a step.
  Future<MozeDelegationApplyResult?> confirmUpdatedInputs(
          String workspace, String planId) =>
      transition(
        workspace,
        planId,
        const MozeDelegationEvent(kind: 'confirm'),
      );

  Future<bool> createArrivalFollowUp(String workspace, String planId,
      {int? dueAtMs}) async {
    final store = MozeAssistant700Store.shared;
    final plan =
        store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
    if (plan == null || plan.selectedFileId == null) return false;
    final deviceId = _deviceIdOf(plan, 'mac:');
    if (deviceId == null) return false;
    final candidate = await _resolveCandidate(workspace, plan, deviceId);
    if (candidate == null) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    final c = MozeFollowUpCase(
      id: 'case_file_$planId',
      workspace: workspace,
      category: MozeFollowUpCategory.waitingDeviceOrRun,
      title: '等 ${candidate.name} 到达手机',
      deliverable: candidate.name,
      deliverableName: candidate.name,
      deliverableDigest: candidate.digest ?? candidate.version,
      dueAtMs: dueAtMs ?? now + 3600000,
      createdAtMs: now,
      counterpartName: 'Mac',
      evidenceKind: 'file_received',
      evidenceSourceId: 'plan:$planId',
      status: MozeFollowUpStatus.active,
      allowedDeviceIds: [deviceId],
      allowedAccounts: const [],
      allowedThreadIds: const [],
    );
    await store.upsertCase(workspace, c);
    return true;
  }

  /// Opens or reveals a verified phone-local received file. Outside the
  /// existing narrow file roots the native bridge refuses the request.
  Future<Map<String, Object?>> openReceivedFile(
    String path, {
    String action = 'open',
  }) async {
    final res = await MozeV070Native.instance.fileAction(
      action: action,
      path: path,
      name: path.split('/').last,
    );
    if (res['ok'] == true) {
      _openedPaths.add(path);
      notifyListeners();
    }
    return res;
  }

  /// Picks phone files and sends them through the existing verified desktop
  /// upload path (Companion `/api/companion/desktop/upload`). Material names
  /// and digests are recorded on the plan and returned for the editable
  /// pre-meeting checklist. Nothing is uploaded until the person picks and
  /// confirms in the platform picker.
  Future<({List<Map<String, Object?>> uploaded, String? error})>
      pickAndUploadMaterials(
    String workspace,
    String deviceId, {
    String? planId,
  }) async {
    final capability = await loadCapabilities(deviceId);
    if (capability.error != null) {
      return (
        uploaded: const <Map<String, Object?>>[],
        error: capability.error,
      );
    }
    if (!capability.capabilities.contains('transferFile') &&
        !capability.capabilities.contains('desktopFile')) {
      return (
        uploaded: const <Map<String, Object?>>[],
        error: '这台 Mac 尚未向此设备开启文件传输权限；请在 Mac 的远程访问设置中开启后再上传。',
      );
    }
    List<Object?>? picked;
    try {
      picked = await mozeFrontendChannel
          .invokeListMethod<Object?>('pickDesktopFiles');
    } on MissingPluginException {
      return (
        uploaded: const <Map<String, Object?>>[],
        error: '当前宿主不支持选择上传文件',
      );
    } on PlatformException catch (e) {
      return (
        uploaded: const <Map<String, Object?>>[],
        error: e.message ?? '无法打开文件选择器（${e.code}）',
      );
    }
    if (picked == null || picked.isEmpty) {
      return (uploaded: const <Map<String, Object?>>[], error: null);
    }
    final uploaded = <Map<String, Object?>>[];
    final store = MozeAssistant700Store.shared;
    var materialIndex = 0;
    if (planId != null) {
      final existingPlan =
          store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
      if (existingPlan != null) {
        for (final key in existingPlan.receipts.keys) {
          final match = RegExp(r'^material_(\d+)_name$').firstMatch(key);
          final n = int.tryParse(match?.group(1) ?? '') ?? 0;
          if (n > materialIndex) materialIndex = n;
        }
      }
    }
    try {
      for (final raw in picked.take(8)) {
        if (raw is! Map) continue;
        final handle = raw['handle'];
        final name = raw['name'];
        if (handle is! String || handle.isEmpty || name is! String) continue;
        final transferId = newHandoffTransferId();
        final res = await mozeFrontendChannel
            .invokeMapMethod<String, Object?>('uploadDesktopFile', {
          'id': deviceId,
          'handle': handle,
          'transferId': transferId,
          'workspace': workspace,
        });
        if (res == null || res['name'] is! String || res['size'] is! num) {
          return (
            uploaded: uploaded,
            error: 'Mac 没有返回可核实的文件回执',
          );
        }
        final savedName = res['name'] as String;
        final savedSize = (res['size'] as num).toInt();
        final sha = res['sha256'] is String ? res['sha256'] as String : null;
        final uploadId =
            res['uploadId'] is String ? res['uploadId'] as String : null;
        final record = <String, Object?>{
          'requestedName': name,
          'name': savedName,
          'bytes': savedSize,
          'sha256': sha,
          'uploadId': uploadId,
          'transferId': transferId,
        };
        uploaded.add(record);
        if (mozeValidHandoffScope(workspace) &&
            mozeValidHandoffDeviceId(deviceId)) {
          await MozeHandoffLedger.instance.recordPhoneToMacReceipt(
            macId: deviceId,
            workspace: workspace,
            requestedName: name,
            savedName: savedName,
            size: savedSize,
            sha256: sha,
            transferId: transferId,
            uploadId: uploadId,
            sourceDevice: 'phone',
          );
        }
      }
    } on PlatformException catch (e) {
      return (uploaded: uploaded, error: e.message ?? '上传失败');
    } catch (e) {
      return (uploaded: uploaded, error: '上传失败：$e');
    } finally {
      try {
        await mozeFrontendChannel.invokeMethod<void>('cancelDesktopUpload');
      } catch (e, st) {
          mozeLog.warn('v070_delegation', 'caught exception in v070_delegation', e, st);
        }
    }
    if (planId != null && uploaded.isNotEmpty) {
      final plan =
          store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
      if (plan != null) {
        final receipts = Map<String, String>.from(plan.receipts);
        for (final item in uploaded) {
          materialIndex++;
          receipts['material_${materialIndex}_name'] = '${item['name']}';
          receipts['material_${materialIndex}_sha256'] =
              '${item['sha256'] ?? ''}';
          receipts['material_${materialIndex}_bytes'] = '${item['bytes'] ?? 0}';
        }
        await store.upsertPlan(
          workspace,
          plan.copyWith(receipts: receipts),
        );
      }
    }
    notifyListeners();
    return (uploaded: uploaded, error: null);
  }

  // ---------------------------------------------------------- prep doc flow
  String _safeFileName(String title) {
    var t = title.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    if (t.isEmpty) t = '会前清单';
    if (t.length > 60) t = t.substring(0, 60);
    return '${t}_会前清单.md';
  }

  String buildPrepDocMarkdown({
    required String noticeTitle,
    MozeActionDraft? draft,
    required List<String> materialLines,
    required List<String> missingFields,
    int? tzOffsetMinutes,
  }) {
    final tz = tzOffsetMinutes ?? 540;
    final sb = StringBuffer()
      ..writeln('# 会前清单：${draft?.title ?? noticeTitle}')
      ..writeln()
      ..writeln('- 创建方式：Moze 0.7.0 结构化委托（无付费模型）');
    if (draft?.startAtMs != null) {
      final start = draft!.startAtMs!;
      sb.writeln(
          '- 时间：${mozeFormatLocalTime(start, tz, date: true)} ${mozeFormatLocalTime(start, tz)}（UTC${tz >= 0 ? '+' : ''}${tz ~/ 60}）');
      if (draft.endAtMs != null)
        sb.writeln('- 结束：${mozeFormatLocalTime(draft.endAtMs!, tz)}');
    } else {
      sb.writeln('- 时间：未提供');
    }
    sb.writeln(
        '- 地点：${draft?.location?.trim().isNotEmpty == true ? draft!.location : '未提供'}');
    if (draft?.counterpart != null && draft!.counterpart!.trim().isNotEmpty) {
      sb.writeln('- 对方：${draft.counterpart}');
    }
    if (draft != null && draft.bringItems.isNotEmpty) {
      sb.writeln('- 要带物品：${draft.bringItems.join('、')}');
    }
    if (draft?.followUpCondition != null &&
        draft!.followUpCondition!.trim().isNotEmpty) {
      sb.writeln('- 条件跟进：${draft.followUpCondition}');
    }
    sb.writeln();
    sb.writeln('## 待确认项');
    if (missingFields.isEmpty) {
      sb.writeln('- 无');
    } else {
      for (final f in missingFields) sb.writeln('- [ ] $f');
    }
    sb.writeln();
    sb.writeln('## 材料出处');
    if (materialLines.isEmpty) {
      sb.writeln('- 未附材料');
    } else {
      for (final line in materialLines) sb.writeln('- $line');
    }
    sb.writeln();
    sb.writeln('## 原始通知摘录');
    sb.writeln(draft?.rawText.trim().isNotEmpty == true
        ? draft!.rawText.trim()
        : noticeTitle);
    return sb.toString();
  }

  Future<({MozeDelegationPlan? plan, String? error})> createPrepPlan({
    required String workspace,
    required String deviceId,
    required String deviceLabel,
    required String noticeTitle,
    required List<String> materials,
    required List<String> missingFields,
    String targetDir = 'Mac 端选定目录',
    Map<String, String> initialReceipts = const {},
    int? nowMs,
  }) async {
    final at = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final planId = 'prep_${at}_${++_seq}';
    final plan = mozePlanMeetingPrepDoc(
      planId: planId,
      workspace: workspace,
      macDeviceId: deviceId,
      noticeTitle: noticeTitle,
      materials: materials,
      targetDir: targetDir,
      missingFields: missingFields,
      nowMs: at,
    );
    final planWithExpiry = nowMs == null
        ? plan.copyWith(expiresAtMs: at + const Duration(hours: 24).inMilliseconds)
        : plan;
    final storedPlan = initialReceipts.isEmpty
        ? planWithExpiry
        : planWithExpiry.copyWith(receipts: Map<String, String>.from(initialReceipts));
    await MozeAssistant700Store.shared.upsertPlan(workspace, storedPlan);
    _errors.remove(planId);
    notifyListeners();
    return (plan: storedPlan, error: null);
  }

  Future<Map<String, Object?>> executePrepDoc(
    String workspace,
    String planId, {
    required String title,
    required String content,
    String? fileName,
    bool userConfirmed = false,
    List<String> materialLines = const [],
    List<String> missingFields = const [],
  }) async {
    final store = MozeAssistant700Store.shared;
    final plan =
        store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
    if (plan == null)
      return const {'ok': false, 'status': 'missing', 'error': '委托不存在'};
    if (await _blockIfExpired(workspace, plan)) {
      return {'ok': false, 'status': 'expired', 'error': _errors[planId]};
    }
    if (!userConfirmed) {
      return const {
        'ok': false,
        'status': 'needs_confirmation',
        'error': '需要你明确确认才会在 Mac 上写文件'
      };
    }
    if (_needsReconfirmation(plan)) {
      return const {
        'ok': false,
        'status': 'needs_reconfirmation',
        'error': '输入、目标目录或确认条件已变化，请重新确认后再写入'
      };
    }
    if (plan.paused)
      return const {'ok': false, 'status': 'paused', 'error': '委托已暂停'};
    final checklist =
        plan.steps.where((s) => s.id == 'createChecklist').firstOrNull;
    final deliver = plan.steps.where((s) => s.id == 'deliverToMac').firstOrNull;
    if (plan.status == 'done' &&
        checklist?.status == MozeDelegationStepStatus.done) {
      return {
        'ok': true,
        'status': 'existing',
        'existing': true,
        'location': checklist?.resultLocation,
        'sha256': checklist?.digest,
        'fileName': checklist?.resultLocation?.split('/').last,
      };
    }
    if (plan.status == 'needsVerify' ||
        checklist?.status == MozeDelegationStepStatus.awaitingVerify) {
      final verified = await verifyPrepDoc(workspace, planId);
      if (verified['ok'] == true && verified['status'] == 'verified') {
        return {...verified, 'status': 'existing', 'existing': true};
      }
      return verified;
    }
    if (isBusy(planId))
      return const {'ok': false, 'status': 'busy', 'error': '正在处理中'};
    final deviceId = _deviceIdOf(plan, 'mac:');
    if (deviceId == null)
      return const {'ok': false, 'status': 'invalid', 'error': '委托缺少目标 Mac'};
    final preflight = await _validatePlanWithRemote(plan);
    if (!preflight.ok) {
      return {
        'ok': false,
        'status': preflight.status ?? 'permission',
        'error': preflight.error ?? '执行所需权限尚未确认',
      };
    }
    _setBusy(planId, true, progress: 'Mac 正在准备会前清单…');
    Future<void> apply(MozeDelegationEvent ev,
        {bool verifyFound = false}) async {
      await store.applyPlanEvent(workspace, planId, ev,
          verifyFoundOutput: verifyFound,
          nowMs: DateTime.now().millisecondsSinceEpoch);
    }

    try {
      final intake = plan.steps.where((s) => s.id == 'intake').firstOrNull;
      if (intake?.status == MozeDelegationStepStatus.awaitingUser) {
        await apply(
            const MozeDelegationEvent(kind: 'stepSucceeded', stepId: 'intake'));
      }
      if (deliver?.status == MozeDelegationStepStatus.failed) {
        await apply(
            const MozeDelegationEvent(kind: 'retry', stepId: 'deliverToMac'));
      }
      await apply(const MozeDelegationEvent(
          kind: 'stepStarted', stepId: 'deliverToMac'));
      await apply(const MozeDelegationEvent(
          kind: 'stepStarted', stepId: 'createChecklist'));
      final res = await MozeV070Native.instance.delegatePrepDoc({
        'deviceId': deviceId,
        'planId': planId,
        'title': title,
        'content': content,
        'fileName': fileName ?? _safeFileName(title),
        'materials': materialLines,
        'missingFields': missingFields,
      });
      final status = res['status'] as String? ?? 'failed';
      if (res['ok'] == true && (status == 'created' || status == 'existing')) {
        final location = res['location'] as String?;
        final sha = res['sha256'] as String?;
        final bytes = res['bytes'] is num ? (res['bytes'] as num).toInt() : 0;
        final receipt =
            'rcpt_${(sha ?? '').padRight(8, '0').substring(0, 8)}${bytes}_$planId';
        await apply(
            MozeDelegationEvent(kind: 'stepSucceeded', stepId: 'deliverToMac'));
        await apply(MozeDelegationEvent(
          kind: 'stepSucceeded',
          stepId: 'createChecklist',
          receiptId: receipt,
          resultLocation: location,
          digest: sha,
        ));
        await apply(MozeDelegationEvent(
          kind: 'stepSucceeded',
          stepId: 'returnResult',
          receiptId: receipt,
          resultLocation: location,
          digest: sha,
        ));
        String? localDocId;
        if (location != null && sha != null) {
          localDocId = await _ensureLocalPrepDoc(
            workspace,
            planId,
            title,
            content,
            location,
            sha,
          );
        }
        _errors.remove(planId);
        return {...res, if (localDocId != null) 'localDocId': localDocId};
      }
      if (status == 'needs_verify' || status == 'needs_directory') {
        await apply(const MozeDelegationEvent(
            kind: 'timeout', stepId: 'createChecklist'));
        _errors[planId] = (res['error'] as String?) ??
            (status == 'needs_directory'
                ? '请先在 Mac 端选择清单保存目录'
                : '需要核对 Mac 上已有文件');
        return res;
      }
      if (status == 'offline' || status == 'timeout') {
        await apply(
            const MozeDelegationEvent(kind: 'timeout', stepId: 'deliverToMac'));
        _errors[planId] = 'Mac 暂时离线；稍后会先核对是否已写入，不会重复创建';
        return res;
      }
      final reason = (res['error'] as String?) ?? 'Mac 写入失败';
      await apply(MozeDelegationEvent(
          kind: 'stepFailed', stepId: 'deliverToMac', error: reason));
      _errors[planId] = reason;
      return res;
    } catch (e) {
      _errors[planId] = '执行失败：$e';
      return {'ok': false, 'status': 'failed', 'error': '$e'};
    } finally {
      _setBusy(planId, false);
    }
  }

  Future<String?> _ensureLocalPrepDoc(
    String workspace,
    String planId,
    String title,
    String content,
    String macLocation,
    String sha,
  ) async {
    final store = MozeAssistant700Store.shared;
    final plan =
        store.plansFor(workspace).where((p) => p.id == planId).firstOrNull;
    if (plan == null) return null;
    final existingId = plan.receipts['local_doc'];
    final docs = MozeEditableDocStore.shared;
    await docs.loadWorkspace(workspace);
    if (existingId != null && docs.docById(workspace, existingId) != null) {
      return existingId;
    }
    final doc = docs.createFromSegments(
      workspace: workspace,
      title: title.trim().isEmpty ? '会前清单' : title.trim(),
      segments: [
        (
          text: content,
          source: MozeSourceRef(
            workspace: workspace,
            deviceId: plan.steps
                .where((s) => s.deviceId.startsWith('mac:'))
                .map((s) => s.deviceId.substring(4))
                .firstOrNull,
            contentDigest: sha,
            displayTitle: 'Mac 清单副本',
            displayFileName: macLocation.split('/').last,
            createdAtMs: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      ],
    );
    await store.upsertPlan(
      workspace,
      plan.copyWith(receipts: {...plan.receipts, 'local_doc': doc.id}),
    );
    return doc.id;
  }

  void resetForTest() {
    _busy.clear();
    _errors.clear();
    _progress.clear();
    _candidates.clear();
    _openedPaths.clear();
  }
}
