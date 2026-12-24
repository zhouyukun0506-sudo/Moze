/// Identity, target-selection and confirmation guards for handing a task
/// artifact to an explicitly chosen device. Nothing here guesses a file path,
/// picks the first device, or retries a stale target.
library;

import 'handoff_history.dart';

enum MozeArtifactHandoffBlock {
  none,
  sourceIdentityMissing,
  sourceChanged,
  noTargetSelected,
  targetChanged,
  targetOffline,
  targetRevoked,
  targetPermissionMissing,
  unsupported,
}

class MozeArtifactSource {
  const MozeArtifactSource({
    required this.name,
    required this.artifactRef,
    this.size,
    this.verified = false,
  });

  final String name;
  final String? artifactRef;
  final int? size;
  final bool verified;

  bool get hasReliableIdentity =>
      verified && mozeValidHandoffArtifactRef(artifactRef);
}

class MozeArtifactTarget {
  const MozeArtifactTarget({
    required this.id,
    required this.label,
    required this.online,
    required this.paired,
    this.revoked = false,
    this.fileAllowed = true,
    this.epoch,
  });

  final String id;
  final String label;
  final bool online;
  final bool paired;
  final bool revoked;
  final bool fileAllowed;
  final Object? epoch;

  static MozeArtifactTarget? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id)) {
      return null;
    }
    final rawLabel = raw['label'] ?? raw['serverName'] ?? raw['name'];
    final label = rawLabel is String &&
            rawLabel.trim().isNotEmpty &&
            rawLabel.length <= 80 &&
            !RegExp(r'[\x00-\x1f\x7f]').hasMatch(rawLabel)
        ? rawLabel.trim()
        : 'Mac';
    final state = '${raw['state'] ?? ''}';
    final paired = raw.containsKey('paired')
        ? raw['paired'] == true
        : state != 'revoked' && state != 'expired' && state != 'unpaired';
    final fileAllowed = raw['fileAllowed'] == true ||
        raw['desktopFileAccess'] == true ||
        raw['filesAllowed'] == true;
    return MozeArtifactTarget(
      id: id,
      label: label,
      online: raw['online'] == true && paired,
      paired: paired,
      revoked: raw['revoked'] == true || state == 'revoked' || state == 'expired',
      fileAllowed: fileAllowed,
      epoch: raw['pairedAt'] ?? raw['epoch'] ?? raw['accountId'],
    );
  }
}

class MozeArtifactHandoffPreview {
  const MozeArtifactHandoffPreview({
    required this.source,
    required this.target,
    required this.block,
  });

  final MozeArtifactSource source;
  final MozeArtifactTarget? target;
  final MozeArtifactHandoffBlock block;

  bool get canSubmit => block == MozeArtifactHandoffBlock.none && target != null;

  String get sourceName => source.name;
  String get targetLabel => target?.label ?? '';
  int? get size => source.size;
  String get direction => 'phoneToMac';
}

class MozeArtifactHandoffRequest {
  const MozeArtifactHandoffRequest({
    required this.sourceName,
    required this.size,
    required this.artifactRef,
    required this.targetId,
    required this.targetLabel,
    required this.direction,
    required this.targetEpoch,
  });

  final String sourceName;
  final int? size;
  final String artifactRef;
  final String targetId;
  final String targetLabel;
  final String direction;
  final Object? targetEpoch;
}

class MozeTaskArtifactHandoffPlanner {
  const MozeTaskArtifactHandoffPlanner();

  MozeArtifactHandoffPreview preview({
    required MozeArtifactSource source,
    required MozeArtifactTarget? target,
  }) {
    if (!source.hasReliableIdentity) {
      return MozeArtifactHandoffPreview(
          source: source,
          target: target,
          block: MozeArtifactHandoffBlock.sourceIdentityMissing);
    }
    if (target == null) {
      return MozeArtifactHandoffPreview(
          source: source,
          target: null,
          block: MozeArtifactHandoffBlock.noTargetSelected);
    }
    return MozeArtifactHandoffPreview(
      source: source,
      target: target,
      block: _targetBlock(target),
    );
  }

  MozeArtifactHandoffBlock _targetBlock(MozeArtifactTarget target) {
    if (target.revoked || !target.paired) {
      return MozeArtifactHandoffBlock.targetRevoked;
    }
    if (!target.online) return MozeArtifactHandoffBlock.targetOffline;
    if (!target.fileAllowed) {
      return MozeArtifactHandoffBlock.targetPermissionMissing;
    }
    return MozeArtifactHandoffBlock.none;
  }

  /// Re-checks the freshly loaded target list immediately before submit.
  /// A different first item, a replaced pairing, an offline target or a
  /// revoked grant blocks submission instead of silently switching devices.
  MozeArtifactHandoffBlock validateForSubmit(
    MozeArtifactHandoffPreview preview, {
    required List<MozeArtifactTarget> freshTargets,
    bool sourceStillVerified = true,
  }) {
    if (!preview.source.hasReliableIdentity || !sourceStillVerified) {
      return MozeArtifactHandoffBlock.sourceIdentityMissing;
    }
    final pinned = preview.target;
    if (pinned == null) return MozeArtifactHandoffBlock.noTargetSelected;
    final matches = freshTargets.where((row) => row.id == pinned.id).toList();
    if (matches.length != 1) return MozeArtifactHandoffBlock.targetChanged;
    final fresh = matches.single;
    if (fresh.epoch != null &&
        pinned.epoch != null &&
        fresh.epoch != pinned.epoch) {
      return MozeArtifactHandoffBlock.targetChanged;
    }
    final block = _targetBlock(fresh);
    return block;
  }

  MozeArtifactHandoffRequest? request(MozeArtifactHandoffPreview preview) {
    final target = preview.target;
    if (!preview.canSubmit || target == null) return null;
    return MozeArtifactHandoffRequest(
      sourceName: preview.source.name,
      size: preview.source.size,
      artifactRef: preview.source.artifactRef!,
      targetId: target.id,
      targetLabel: target.label,
      direction: preview.direction,
      targetEpoch: target.epoch,
    );
  }

  String blockMessage(MozeArtifactHandoffBlock block, bool zh) =>
      switch (block) {
        MozeArtifactHandoffBlock.none => '',
        MozeArtifactHandoffBlock.sourceIdentityMissing => zh
            ? '这条产物没有可靠的文件标识，不能发起交接。'
            : 'This artifact has no reliable file identity, so it cannot be handed off.',
        MozeArtifactHandoffBlock.sourceChanged => zh
            ? '源文件已变化，请刷新任务后重新确认。'
            : 'The source changed. Refresh the task and confirm again.',
        MozeArtifactHandoffBlock.noTargetSelected => zh
            ? '请先明确选择目标设备。'
            : 'Choose a target device explicitly first.',
        MozeArtifactHandoffBlock.targetChanged => zh
            ? '目标设备或配对已变化，已阻止提交；请重新选择设备。'
            : 'The target device or pairing changed. Submission was blocked; choose the device again.',
        MozeArtifactHandoffBlock.targetOffline => zh
            ? '目标设备当前离线，连接后再提交。'
            : 'The target is offline. Connect it before submitting.',
        MozeArtifactHandoffBlock.targetRevoked => zh
            ? '目标设备的配对或授权已撤销，不能提交。'
            : 'The target pairing or grant was revoked, so submission is blocked.',
        MozeArtifactHandoffBlock.targetPermissionMissing => zh
            ? '目标设备未授权文件传输，请先在设备上允许。'
            : 'File transfer is not allowed on the target. Allow it on the device first.',
        MozeArtifactHandoffBlock.unsupported => zh
            ? '目标设备当前无法接收这项交接。'
            : 'The target cannot accept this handoff right now.',
      };
}
