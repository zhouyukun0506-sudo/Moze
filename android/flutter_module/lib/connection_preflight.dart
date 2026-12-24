/// Read-only connection preflight, pairing failure classification, and
/// privacy-safe diagnostics.
///
/// The models deliberately accept only fixed enum codes. Raw host replies,
/// addresses, certificate fingerprints, device identifiers and exception
/// messages never become part of a report or copied diagnostics.
library;

enum MozePreflightPhase { host, identity, pairing, capabilities }

enum MozePreflightState { confirmed, notAllowed, unverified, unavailable }

enum MozePreflightCode {
  reachable,
  offline,
  networkUnavailable,
  timeout,
  certificateChanged,
  certificatePinned,
  unencrypted,
  pairingValid,
  pairingRevoked,
  pairingExpired,
  clientTooOld,
  unsupported,
  pairingUnavailable,
  capabilitiesChecked,
  capabilitiesPartial,
  notChecked,
  unknown,
}

class MozePreflightStep {
  const MozePreflightStep({
    required this.phase,
    required this.state,
    required this.code,
    this.durationMs,
    this.at,
  });

  final MozePreflightPhase phase;
  final MozePreflightState state;
  final MozePreflightCode code;
  final int? durationMs;
  final DateTime? at;

  bool get confirmed => state == MozePreflightState.confirmed;
}

enum MozeCapabilityKind { workspace, files, desktop }

enum MozeCapabilityStatus {
  available,
  allowedUnverified,
  unavailable,
  notAllowed,
  unverified,
}

enum MozeCapabilityReason {
  none,
  screenRecordingMissing,
  accessibilityMissing,
  desktopServiceUnavailable,
  clientTooOld,
  permissionDenied,
  notChecked,
}

class MozeCapabilityResult {
  const MozeCapabilityResult({
    required this.kind,
    required this.status,
    this.reason = MozeCapabilityReason.none,
    this.checkedAt,
  });

  final MozeCapabilityKind kind;
  final MozeCapabilityStatus status;
  final MozeCapabilityReason reason;
  final DateTime? checkedAt;

  bool get usable => status == MozeCapabilityStatus.available;
}

/// One immutable, parsed connection check result.
class MozeConnectionPreflight {
  const MozeConnectionPreflight({
    required this.checkedAt,
    required this.totalDurationMs,
    required this.steps,
    required this.capabilities,
  });

  final DateTime checkedAt;
  final int totalDurationMs;
  final Map<MozePreflightPhase, MozePreflightStep> steps;
  final Map<MozeCapabilityKind, MozeCapabilityResult> capabilities;

  static const _states = {
    'confirmed': MozePreflightState.confirmed,
    'notAllowed': MozePreflightState.notAllowed,
    'not_allowed': MozePreflightState.notAllowed,
    'unverified': MozePreflightState.unverified,
    'unavailable': MozePreflightState.unavailable,
    'failed': MozePreflightState.unavailable,
  };

  static const _codes = {
    'reachable': MozePreflightCode.reachable,
    'offline': MozePreflightCode.offline,
    'network_unavailable': MozePreflightCode.networkUnavailable,
    'timeout': MozePreflightCode.timeout,
    'certificate_changed': MozePreflightCode.certificateChanged,
    'certificate_pinned': MozePreflightCode.certificatePinned,
    'unencrypted': MozePreflightCode.unencrypted,
    'pairing_valid': MozePreflightCode.pairingValid,
    'pairing_revoked': MozePreflightCode.pairingRevoked,
    'pairing_expired': MozePreflightCode.pairingExpired,
    'client_too_old': MozePreflightCode.clientTooOld,
    'unsupported': MozePreflightCode.unsupported,
    'pairing_unavailable': MozePreflightCode.pairingUnavailable,
    'capabilities_checked': MozePreflightCode.capabilitiesChecked,
    'capabilities_partial': MozePreflightCode.capabilitiesPartial,
    'not_checked': MozePreflightCode.notChecked,
  };

  static const _phases = {
    'host': MozePreflightPhase.host,
    'identity': MozePreflightPhase.identity,
    'pairing': MozePreflightPhase.pairing,
    'capabilities': MozePreflightPhase.capabilities,
  };

  /// Parses only fixed fields from the native result. Unknown content is
  /// discarded instead of being rendered later.
  factory MozeConnectionPreflight.fromBridge(
    Object? raw, {
    DateTime Function()? clock,
  }) {
    final now = (clock ?? DateTime.now)();
    final map = raw is Map ? raw : const {};
    final checkedRaw = map['checkedAt'];
    final checkedAt = checkedRaw is int &&
            checkedRaw > 0 &&
            checkedRaw < 8640000000000000
        ? DateTime.fromMillisecondsSinceEpoch(checkedRaw)
        : now;
    final total = map['durationMs'];
    final totalMs = total is int && total >= 0 && total < 3600000 ? total : 0;

    final parsed = <MozePreflightPhase, MozePreflightStep>{
      for (final phase in MozePreflightPhase.values)
        phase: MozePreflightStep(
          phase: phase,
          state: MozePreflightState.unverified,
          code: MozePreflightCode.notChecked,
        ),
    };
    final rows = map['steps'];
    if (rows is List) {
      for (final row in rows.take(12)) {
        if (row is! Map) continue;
        final phase = _phases[row['phase']];
        if (phase == null) continue;
        final state = _states[row['state']] ?? MozePreflightState.unavailable;
        final code = _codes[row['code']] ?? MozePreflightCode.unknown;
        final duration = row['durationMs'];
        final atRaw = row['at'];
        parsed[phase] = MozePreflightStep(
          phase: phase,
          state: state,
          code: code,
          durationMs:
              duration is int && duration >= 0 && duration < 3600000
                  ? duration
                  : null,
          at: atRaw is int && atRaw > 0 && atRaw < 8640000000000000
              ? DateTime.fromMillisecondsSinceEpoch(atRaw)
              : null,
        );
      }
    }

    final capabilities = <MozeCapabilityKind, MozeCapabilityResult>{
      for (final kind in MozeCapabilityKind.values)
        kind: MozeCapabilityResult(
          kind: kind,
          status: MozeCapabilityStatus.unverified,
          reason: MozeCapabilityReason.notChecked,
          checkedAt: checkedAt,
        ),
    };
    final rawCaps = map['capabilities'];
    if (rawCaps is Map) {
      for (final kind in MozeCapabilityKind.values) {
        final row = rawCaps[kind.name];
        if (row is! Map) continue;
        final grant = row['grant'];
        final available = row['available'];
        final reason = _reason(row['reason']);
        MozeCapabilityStatus status;
        if (grant == 'not_allowed' || grant == 'notAllowed') {
          status = MozeCapabilityStatus.notAllowed;
        } else if (grant != 'allowed') {
          status = available == 'unavailable'
              ? MozeCapabilityStatus.unavailable
              : MozeCapabilityStatus.unverified;
        } else {
          status = switch (available) {
            'available' => MozeCapabilityStatus.available,
            'unavailable' => MozeCapabilityStatus.unavailable,
            _ => MozeCapabilityStatus.allowedUnverified,
          };
        }
        capabilities[kind] = MozeCapabilityResult(
          kind: kind,
          status: status,
          reason: reason,
          checkedAt: checkedAt,
        );
      }
    }
    return MozeConnectionPreflight(
      checkedAt: checkedAt,
      totalDurationMs: totalMs,
      steps: Map.unmodifiable(parsed),
      capabilities: Map.unmodifiable(capabilities),
    );
  }

  static MozeCapabilityReason _reason(Object? raw) => switch (raw) {
        'screen_recording_missing' =>
          MozeCapabilityReason.screenRecordingMissing,
        'accessibility_missing' => MozeCapabilityReason.accessibilityMissing,
        'desktop_service_unavailable' =>
          MozeCapabilityReason.desktopServiceUnavailable,
        'client_too_old' => MozeCapabilityReason.clientTooOld,
        'permission_denied' => MozeCapabilityReason.permissionDenied,
        'not_checked' => MozeCapabilityReason.notChecked,
        _ => MozeCapabilityReason.none,
      };

  MozePreflightStep step(MozePreflightPhase phase) =>
      steps[phase] ?? MozePreflightStep(
        phase: phase,
        state: MozePreflightState.unverified,
        code: MozePreflightCode.notChecked,
      );

  MozeCapabilityResult capability(MozeCapabilityKind kind) =>
      capabilities[kind] ?? MozeCapabilityResult(
        kind: kind,
        status: MozeCapabilityStatus.unverified,
        reason: MozeCapabilityReason.notChecked,
        checkedAt: checkedAt,
      );

  bool get hostReachable => step(MozePreflightPhase.host).confirmed;
  bool get identityVerified => step(MozePreflightPhase.identity).confirmed;
  bool get paired => step(MozePreflightPhase.pairing).confirmed;

  /// The single most useful next issue: reachability first, then identity,
  /// pairing, then capability availability.
  MozePreflightPhase? get primaryIssue {
    for (final phase in MozePreflightPhase.values) {
      if (!step(phase).confirmed) return phase;
    }
    if (capabilities.values.any((cap) =>
        cap.status != MozeCapabilityStatus.available)) {
      return MozePreflightPhase.capabilities;
    }
    return null;
  }

  bool get usable =>
      hostReachable &&
      identityVerified &&
      paired &&
      capabilities.values
          .every((cap) => cap.status == MozeCapabilityStatus.available);

  /// Fixed vocabulary only; callers pass this to a preview or clipboard.
  String diagnosticText({required bool zh}) {
    final b = StringBuffer()
      ..writeln((zh ? '连接自检（仅固定分类与耗时）' : 'Connection check (fixed categories and timing only)') +
          ' · ${totalDurationMs} ms');
    for (final phase in MozePreflightPhase.values) {
      final s = step(phase);
      final ms = s.durationMs == null ? '' : ' · ${s.durationMs} ms';
      b.writeln(
          '${zh ? _phaseZh(phase) : _phaseEn(phase)}: ${zh ? _stateZh(s.state) : _stateEn(s.state)} · ${zh ? _codeZh(s.code) : _codeEn(s.code)}$ms');
    }
    for (final kind in MozeCapabilityKind.values) {
      final c = capability(kind);
      final label = zh ? _capKindZh(kind) : _capKindEn(kind);
      final status = zh ? _capStatusZh(c.status) : _capStatusEn(c.status);
      final reason = c.reason == MozeCapabilityReason.none
          ? ''
          : ' · ${zh ? _reasonZh(c.reason) : _reasonEn(c.reason)}';
      b.writeln('$label: $status$reason');
    }
    b.writeln(zh
        ? '未包含：地址、证书指纹、设备标识、配对码、令牌、路径、正文。'
        : 'Excluded: addresses, certificate fingerprints, device IDs, pairing codes, tokens, paths and content.');
    return b.toString().trimRight();
  }

  static String _phaseEn(MozePreflightPhase p) => switch (p) {
        MozePreflightPhase.host => 'Host reachable',
        MozePreflightPhase.identity => 'TLS identity',
        MozePreflightPhase.pairing => 'Paired credential',
        MozePreflightPhase.capabilities => 'Capabilities',
      };
  static String _phaseZh(MozePreflightPhase p) => switch (p) {
        MozePreflightPhase.host => '主机可达',
        MozePreflightPhase.identity => 'TLS 身份',
        MozePreflightPhase.pairing => '配对凭据',
        MozePreflightPhase.capabilities => '能力',
      };
  static String _stateEn(MozePreflightState s) => switch (s) {
        MozePreflightState.confirmed => 'Confirmed',
        MozePreflightState.notAllowed => 'Not allowed',
        MozePreflightState.unverified => 'Not yet verified',
        MozePreflightState.unavailable => 'Temporarily unavailable',
      };
  static String _stateZh(MozePreflightState s) => switch (s) {
        MozePreflightState.confirmed => '已确认',
        MozePreflightState.notAllowed => '未授权',
        MozePreflightState.unverified => '尚未核实',
        MozePreflightState.unavailable => '暂不可用',
      };
  static String _codeEn(MozePreflightCode c) => switch (c) {
        MozePreflightCode.reachable => 'reachable',
        MozePreflightCode.offline => 'offline',
        MozePreflightCode.networkUnavailable => 'network unavailable',
        MozePreflightCode.timeout => 'timed out',
        MozePreflightCode.certificateChanged => 'certificate changed',
        MozePreflightCode.certificatePinned => 'pinned certificate verified',
        MozePreflightCode.unencrypted => 'not encrypted',
        MozePreflightCode.pairingValid => 'credential accepted',
        MozePreflightCode.pairingRevoked => 'revoked or expired',
        MozePreflightCode.pairingExpired => 'expired',
        MozePreflightCode.clientTooOld => 'client update required',
        MozePreflightCode.unsupported => 'unsupported host method',
        MozePreflightCode.pairingUnavailable => 'pairing status unavailable',
        MozePreflightCode.capabilitiesChecked => 'checked',
        MozePreflightCode.capabilitiesPartial => 'some capabilities unverified',
        MozePreflightCode.notChecked => 'not yet checked',
        MozePreflightCode.unknown => 'reason not classified',
      };
  static String _codeZh(MozePreflightCode c) => switch (c) {
        MozePreflightCode.reachable => '可达',
        MozePreflightCode.offline => '离线',
        MozePreflightCode.networkUnavailable => '网络不可用',
        MozePreflightCode.timeout => '超时',
        MozePreflightCode.certificateChanged => '证书已变化',
        MozePreflightCode.certificatePinned => '证书指纹已核对',
        MozePreflightCode.unencrypted => '未加密连接',
        MozePreflightCode.pairingValid => '凭据有效',
        MozePreflightCode.pairingRevoked => '已撤销或过期',
        MozePreflightCode.pairingExpired => '已过期',
        MozePreflightCode.clientTooOld => '需要更新客户端',
        MozePreflightCode.unsupported => '宿主不支持只读检查',
        MozePreflightCode.pairingUnavailable => '配对状态暂不可用',
        MozePreflightCode.capabilitiesChecked => '已检查',
        MozePreflightCode.capabilitiesPartial => '部分能力尚未核实',
        MozePreflightCode.notChecked => '尚未检查',
        MozePreflightCode.unknown => '原因尚未归类',
      };
  static String _capKindEn(MozeCapabilityKind k) => switch (k) {
        MozeCapabilityKind.workspace => 'Workspace',
        MozeCapabilityKind.files => 'Files',
        MozeCapabilityKind.desktop => 'Desktop',
      };
  static String _capKindZh(MozeCapabilityKind k) => switch (k) {
        MozeCapabilityKind.workspace => '工作区',
        MozeCapabilityKind.files => '文件',
        MozeCapabilityKind.desktop => '桌面',
      };
  static String _capStatusEn(MozeCapabilityStatus s) => switch (s) {
        MozeCapabilityStatus.available => 'Available',
        MozeCapabilityStatus.allowedUnverified => 'Allowed, not yet verified',
        MozeCapabilityStatus.unavailable => 'Temporarily unavailable',
        MozeCapabilityStatus.notAllowed => 'Not allowed',
        MozeCapabilityStatus.unverified => 'Not yet verified',
      };
  static String _capStatusZh(MozeCapabilityStatus s) => switch (s) {
        MozeCapabilityStatus.available => '可用',
        MozeCapabilityStatus.allowedUnverified => '已授权但未验证',
        MozeCapabilityStatus.unavailable => '暂不可用',
        MozeCapabilityStatus.notAllowed => '未授权',
        MozeCapabilityStatus.unverified => '尚未核实',
      };
  static String _reasonEn(MozeCapabilityReason r) => switch (r) {
        MozeCapabilityReason.screenRecordingMissing => 'macOS Screen Recording missing',
        MozeCapabilityReason.accessibilityMissing => 'macOS Accessibility missing',
        MozeCapabilityReason.desktopServiceUnavailable => 'Mac desktop service unavailable',
        MozeCapabilityReason.clientTooOld => 'client update required',
        MozeCapabilityReason.permissionDenied => 'host permission refused',
        MozeCapabilityReason.notChecked => 'not checked',
        MozeCapabilityReason.none => '',
      };
  static String _reasonZh(MozeCapabilityReason r) => switch (r) {
        MozeCapabilityReason.screenRecordingMissing => '缺少 macOS 屏幕录制权限',
        MozeCapabilityReason.accessibilityMissing => '缺少 macOS 辅助功能权限',
        MozeCapabilityReason.desktopServiceUnavailable => 'Mac 桌面服务暂不可用',
        MozeCapabilityReason.clientTooOld => '需要更新客户端',
        MozeCapabilityReason.permissionDenied => 'Mac 拒绝授权',
        MozeCapabilityReason.notChecked => '尚未检查',
        MozeCapabilityReason.none => '',
      };
}

// ---------------------------------------------------------------------------
// Pairing failure classification. Only structured codes from the bridge are
// used; a generic message is never mined to invent a cause.
// ---------------------------------------------------------------------------

enum MozePairingFailureKind {
  hostNotFound,
  networkUnavailable,
  codeInvalid,
  codeExpired,
  codeAlreadyUsed,
  hostRejected,
  certificateChanged,
  clientTooOld,
  badQr,
  unknown,
}

class MozePairingFailure {
  const MozePairingFailure(this.kind);

  final MozePairingFailureKind kind;

  static MozePairingFailure fromCode(String? rawCode) {
    final code = (rawCode ?? '').toLowerCase();
    if (code == 'pairing_host_not_found' || code == 'pairing_offline') {
      return const MozePairingFailure(MozePairingFailureKind.hostNotFound);
    }
    if (code == 'pairing_network_unavailable' ||
        code == 'pairing_network') {
      return const MozePairingFailure(
          MozePairingFailureKind.networkUnavailable);
    }
    if (code == 'pairing_code_expired' || code == 'pairing_expired') {
      return const MozePairingFailure(MozePairingFailureKind.codeExpired);
    }
    if (code == 'pairing_code_used' ||
        code == 'pairing_already_used' ||
        code == 'pairing_replayed') {
      return const MozePairingFailure(MozePairingFailureKind.codeAlreadyUsed);
    }
    if (code == 'pairing_code_wrong' || code == 'pairing_code_invalid') {
      return const MozePairingFailure(MozePairingFailureKind.codeInvalid);
    }
    if (code == 'pairing_host_rejected' ||
        code == 'pairing_too_many' ||
        code == 'pairing_device_limit' ||
        code == 'pairing_not_open' ||
        code == 'pairing_rejected') {
      return const MozePairingFailure(MozePairingFailureKind.hostRejected);
    }
    if (code == 'pairing_certificate_changed' ||
        code == 'pairing_tls_changed') {
      return const MozePairingFailure(
          MozePairingFailureKind.certificateChanged);
    }
    if (code == 'pairing_client_too_old' || code == 'client_upgrade_required') {
      return const MozePairingFailure(MozePairingFailureKind.clientTooOld);
    }
    if (code == 'pairing_bad_qr' ||
        code == 'pairing_bad_invite' ||
        code == 'pairing_code_malformed') {
      return const MozePairingFailure(MozePairingFailureKind.badQr);
    }
    return const MozePairingFailure(MozePairingFailureKind.unknown);
  }

  String message(bool zh) => switch (kind) {
        MozePairingFailureKind.hostNotFound => zh
            ? '没有找到这台 Mac。请确认电脑在线、Moze 已开启，并连接同一 Wi-Fi。'
            : 'This Mac was not found. Check that it is online and on the same Wi-Fi.',
        MozePairingFailureKind.networkUnavailable => zh
            ? '当前网络不可用。请先恢复 Wi-Fi 或网络，再重新连接。'
            : 'The network is unavailable. Reconnect the network, then try again.',
        MozePairingFailureKind.codeInvalid => zh
            ? '配对码无效、已过期或已被使用。请在 Mac 上重新生成配对码或二维码。'
            : 'The code is invalid, expired or already used. Create a fresh code or QR on the Mac.',
        MozePairingFailureKind.codeExpired => zh
            ? '配对码已过期。请在 Mac 上重新生成后再扫码。'
            : 'The pairing code expired. Create a fresh code on the Mac and scan it again.',
        MozePairingFailureKind.codeAlreadyUsed => zh
            ? '这个配对码已被使用。请在 Mac 上生成新的配对码。'
            : 'This pairing code was already used. Create a new one on the Mac.',
        MozePairingFailureKind.hostRejected => zh
            ? 'Mac 拒绝了这次配对。请查看 Mac 上的配对状态或已配对设备数量。'
            : 'The Mac rejected pairing. Check the pairing state or device limit on the Mac.',
        MozePairingFailureKind.certificateChanged => zh
            ? 'Mac 的安全身份已变化，手机未信任新证书。请在 Mac 核对后重新配对。'
            : 'The Mac identity changed and the new certificate was not trusted. Verify on the Mac and pair again.',
        MozePairingFailureKind.clientTooOld => zh
            ? '这台 Mac 需要更新手机端 Moze 后再配对。请先更新应用。'
            : 'This Mac requires a newer phone app. Update Moze first.',
        MozePairingFailureKind.badQr => zh
            ? '这个二维码不是当前 Moze Mac 配对码，或已损坏。请重新生成并扫描。'
            : 'This is not a current Moze Mac pairing QR, or it is damaged. Create and scan a fresh one.',
        MozePairingFailureKind.unknown => zh
            ? '配对没有完成。请保持页面，回到扫码入口重试或查看 Mac 上的配对状态。'
            : 'Pairing did not finish. Stay on this page, try scanning again, or check pairing on the Mac.',
      };

  /// Only actions that make sense for the classified cause.
  String actionLabel(bool zh) => switch (kind) {
        MozePairingFailureKind.hostNotFound ||
        MozePairingFailureKind.networkUnavailable ||
        MozePairingFailureKind.codeInvalid ||
        MozePairingFailureKind.codeExpired ||
        MozePairingFailureKind.codeAlreadyUsed ||
        MozePairingFailureKind.hostRejected ||
        MozePairingFailureKind.certificateChanged ||
        MozePairingFailureKind.badQr ||
        MozePairingFailureKind.unknown =>
          zh ? '回到扫码重试' : 'Try QR again',
        MozePairingFailureKind.clientTooOld =>
          zh ? '更新手机端 Moze' : 'Update Moze on this phone',
      };

  bool get canRetryScan => kind != MozePairingFailureKind.clientTooOld;
}

extension MozeCapabilityLabel on MozeCapabilityStatus {
  String label(bool zh) => switch (this) {
        MozeCapabilityStatus.available => zh ? '可用' : 'Available',
        MozeCapabilityStatus.allowedUnverified =>
          zh ? '已授权但未验证' : 'Allowed · not yet verified',
        MozeCapabilityStatus.unavailable => zh ? '暂不可用' : 'Temporarily unavailable',
        MozeCapabilityStatus.notAllowed => zh ? '未授权' : 'Not allowed',
        MozeCapabilityStatus.unverified => zh ? '尚未核实' : 'Not yet verified',
      };
}
