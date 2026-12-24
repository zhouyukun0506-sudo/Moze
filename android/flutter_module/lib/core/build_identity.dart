String _cleanChannel(Object? raw) {
  final s = '$raw'.trim();
  if (s.isEmpty || s == 'null') return 'unknown';
  // Never leak filesystem paths in a copied build summary.
  return s.replaceAll(RegExp(r'[/\\]'), '.');
}

String shortSha(Object? raw, {int length = 12}) {
  final s = '$raw'.trim();
  if (s.length < length || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(s.substring(0, length))) {
    return 'unverified';
  }
  return s.substring(0, length).toLowerCase();
}

String? _cleanCommit(Object? raw) {
  final s = '$raw'.trim().toLowerCase();
  return RegExp(r'^[0-9a-f]{7,40}$').hasMatch(s) ? s : null;
}

/// Redacted, copyable build identity distinguishing otherwise identical 0.7.0(700) builds.
String formatMozeBuildIdentitySummary(Map<String, Object?> info, {String? platformLabel}) {
  final name = '${info['appVersion'] ?? ''}'.trim();
  final build = '${info['versionCode'] ?? ''}'.trim();
  final versionPart = [
    if (RegExp(r'^[0-9]+(?:\.[0-9]+){1,3}$').hasMatch(name)) name,
    if (RegExp(r'^[0-9]+$').hasMatch(build)) '($build)',
  ].join(' ');
  final platform = platformLabel ?? ('${info['sdk'] ?? 'platform'}');
  final channel = _cleanChannel(info['channel'] ?? info['packageName']);
  final binSha = '${info['binarySha256'] ?? ''}';
  final rtSha = '${info['runtimeEntrySha256'] ?? ''}';
  final commit = _cleanCommit(info['sourceCommit']);
  final lines = <String>[
    'Moze ${versionPart.isEmpty ? 'unknown' : versionPart} · $platform',
    'channel: $channel',
    if (commit != null) 'commit: $commit',
    'binary-sha256: ${binSha.length == 64 ? binSha : shortSha(binSha, length: 64)}',
    'runtime-entry-sha256: ${rtSha.length == 64 ? rtSha : shortSha(rtSha, length: 64)}',
    if (info['assetHash'] is String && (info['assetHash'] as String).isNotEmpty)
      'asset-manifest-hash: ${info['assetHash']}',
    if (info['serverVersion'] is String && (info['serverVersion'] as String).isNotEmpty)
      'server-version: ${info['serverVersion']}',
  ];
  return lines.join('\n');
}

String mozeShortBuildIdentityLine(Map<String, Object?> info) {
  final bin = shortSha(info['binarySha256']);
  final rt = shortSha(info['runtimeEntrySha256']);
  final commit = _cleanCommit(info['sourceCommit']);
  final commitPart = commit == null
      ? ''
      : ' · commit ${commit.substring(0, commit.length < 12 ? commit.length : 12)}';
  return '构建标识 ${_cleanChannel(info['channel'] ?? info['packageName'])}$commitPart · bin $bin · 运行时 $rt';
}
