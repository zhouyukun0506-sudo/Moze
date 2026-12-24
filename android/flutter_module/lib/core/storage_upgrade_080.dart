class MozeStorageCategories {
  const MozeStorageCategories({
    required this.cacheBytes,
    required this.downloadsBytes,
    required this.projectMaterialsBytes,
    required this.backupBytes,
  });

  final int cacheBytes;
  final int downloadsBytes;
  final int projectMaterialsBytes;
  final int backupBytes;

  Map<String, int> get asMap => {
        'cache': cacheBytes,
        'downloads': downloadsBytes,
        'projectMaterials': projectMaterialsBytes,
        'backups': backupBytes,
      };
}

/// Cleaning preview NEVER includes backups or project materials by default.
class MozeStorageCleanPreview {
  const MozeStorageCleanPreview({
    required this.categories,
    required this.includedCategories,
    required this.cleanableBytes,
    required this.keptBytes,
  });

  final MozeStorageCategories categories;
  final List<String> includedCategories;
  final int cleanableBytes;
  final int keptBytes;
}

MozeStorageCleanPreview buildMozeStorageCleanPreview(
  MozeStorageCategories c, {
  Set<String> includeCategories = const {'cache'},
}) {
  const allowedCleanable = {'cache', 'downloads'};
  final included = [
    for (final k in includeCategories)
      if (allowedCleanable.contains(k)) k,
  ]..sort();
  var cleanable = 0;
  for (final k in included) {
    if (k == 'cache') cleanable += c.cacheBytes;
    if (k == 'downloads') cleanable += c.downloadsBytes;
  }
  final total = c.cacheBytes + c.downloadsBytes + c.projectMaterialsBytes + c.backupBytes;
  return MozeStorageCleanPreview(
    categories: c,
    includedCategories: included,
    cleanableBytes: cleanable,
    keptBytes: total - cleanable,
  );
}

class MozeUpgradeCheckResult {
  const MozeUpgradeCheckResult({
    required this.allowed,
    required this.reasons,
  });
  final bool allowed;
  final List<String> reasons;
}

/// Pre-install verification of channel, build identity, signature and a
/// recoverable backup; refuses to treat a blank install as an upgrade.
MozeUpgradeCheckResult verifyMozeUpgradePackage({
  required String installedChannel,
  required String candidateChannel,
  required String installedBuildId,
  required String candidateBuildId,
  required bool signatureMatches,
  required bool hasVerifiedRecoverableBackup,
  required bool schemaCompatible,
}) {
  final reasons = <String>[];
  if (installedChannel != candidateChannel) {
    reasons.add('渠道不一致（$installedChannel → $candidateChannel），拒绝跨渠道覆盖');
  }
  if (candidateBuildId.trim().isEmpty || candidateBuildId == installedBuildId) {
    reasons.add('构建身份缺失或与当前安装完全相同，拒绝无差异重包');
  }
  if (!signatureMatches) reasons.add('签名密钥或证书摘要不匹配，拒绝安装');
  if (!hasVerifiedRecoverableBackup) reasons.add('缺少已验证的可恢复备份，拒绝升级');
  if (!schemaCompatible) reasons.add('数据 schema 不兼容，禁止用旧二进制直接打开新库或强行升级');
  return MozeUpgradeCheckResult(allowed: reasons.isEmpty, reasons: reasons);
}
