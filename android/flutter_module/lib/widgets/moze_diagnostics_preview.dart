export '../open_failure_diagnostics.dart';

/// Pure allowlist model for the redacted diagnostics preview.
///
/// Only stable, non-identifying fields are rendered: app version, build number,
/// platform, client type, source commit, service status and an error category.
/// Raw messages, credentials, device identifiers and paths never enter the
/// preview text or clipboard payload.
class MozeDiagnosticsPreview {
  const MozeDiagnosticsPreview({
    required this.appVersion,
    required this.buildNumber,
    required this.platform,
    required this.platformVersion,
    required this.sdk,
    required this.clientType,
    required this.sourceCommit,
    required this.serviceStatus,
    required this.serverVersion,
    required this.recentErrorCategory,
  });

  final String appVersion;
  final String buildNumber;
  final String platform;
  final String platformVersion;
  final String? sdk;
  final String clientType;
  final String? sourceCommit;
  final String serviceStatus;
  final String? serverVersion;
  final String recentErrorCategory;

  static final RegExp _version = RegExp(
      r'^[0-9]{1,6}(?:\.[0-9]{1,6}){0,3}(?:[-+][0-9A-Za-z]{1,12})?$');
  static final RegExp _build = RegExp(r'^[0-9]{1,12}$');
  static final RegExp _commit = RegExp(r'^[0-9a-fA-F]{7,40}$');
  static final RegExp _os = RegExp(
      r'^(?:macOS |Android )?[0-9][0-9A-Za-z._ -]{0,24}$');
  static final RegExp _sdk = RegExp(r'^[0-9]{1,4}$');
  static const Set<String> _clientTypes = {'daily', 'community'};
  static const Set<String> _serviceStatuses = {
    'connected',
    'not_answering',
    'unknown',
  };
  static const Set<String> _categories = {
    'none',
    'tls',
    'auth',
    'network',
    'model',
    'permission',
    'storage',
    'runtime',
    'other',
  };

  static String? _clean(Object? value, RegExp pattern) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty || !pattern.hasMatch(trimmed)) return null;
    return trimmed;
  }

  static String _classifyPhase(Object? phase) {
    final text = '${phase ?? ''}'.trim().toUpperCase();
    if (text.isEmpty || text == 'READY' || text == 'RUNNING') return 'none';
    if (text == 'ERROR' || text == 'FAILED') return 'runtime';
    return 'other';
  }

  factory MozeDiagnosticsPreview.fromMaps(
    Map<String, Object?> about,
    Map<String, Object?>? nativePreview, {
    required String fallbackPlatform,
  }) {
    final native = nativePreview ?? const <String, Object?>{};
    final appVersion = _clean(
            native['appVersion'] ?? about['appVersion'], _version) ??
        '0.0.0';
    final buildSource = native['buildNumber'] ?? about['versionCode'];
    final build =
        _clean('${buildSource ?? ''}', _build) ?? '0';
    final platformRaw = '${native['platform'] ?? fallbackPlatform}'.trim();
    final platform =
        platformRaw == 'macos' || platformRaw == 'macOS' ? 'macos' : 'android';
    final platformVersion = _clean(
            native['osVersion'] ??
                (platform == 'android' ? about['android'] : about['sdk']),
            _os) ??
        '';
    final sdkSource = native['sdk'] ?? about['sdk'];
    final sdk = _clean('${sdkSource ?? ''}', _sdk);
    final clientRaw = '${native['clientType'] ?? about['clientType'] ?? ''}'.trim().toLowerCase();
    final clientType = _clientTypes.contains(clientRaw) ? clientRaw : 'unknown';
    final sourceCommit =
        _clean(native['sourceCommit'] ?? about['sourceCommit'], _commit)
            ?.toLowerCase();
    final serverVersion = _clean(
        native['serverVersion'] ?? about['serverVersion'], _version);
    final nativeStatus = '${native['serviceStatus'] ?? ''}'.trim();
    final serviceStatus = _serviceStatuses.contains(nativeStatus)
        ? nativeStatus
        : serverVersion != null
            ? 'connected'
            : '${about['harnessPhase'] ?? ''}'.trim().isEmpty
                ? 'unknown'
                : 'not_answering';
    final nativeCategory = '${native['recentErrorCategory'] ?? ''}'.trim();
    final recentErrorCategory = _categories.contains(nativeCategory)
        ? nativeCategory
        : _classifyPhase(about['harnessPhase']);
    return MozeDiagnosticsPreview(
      appVersion: appVersion,
      buildNumber: build,
      platform: platform,
      platformVersion: platformVersion,
      sdk: sdk,
      clientType: clientType,
      sourceCommit: sourceCommit,
      serviceStatus: serviceStatus,
      serverVersion: serverVersion,
      recentErrorCategory: recentErrorCategory,
    );
  }

  String previewText(String Function(String en, String zh) t) {
    final platformLabel = platform == 'macos' ? 'macOS' : 'Android';
    // macOS already shows its version in the About header; keep the preview
    // to the platform name there so the same version is not listed twice.
    final platformLine = platform == 'macos'
        ? platformLabel
        : [
            platformLabel,
            if (platformVersion.isNotEmpty) platformVersion,
            if (sdk != null) 'SDK $sdk',
          ].join(' ');
    final clientLabel = switch (clientType) {
      'daily' => t('Daily', '日用版'),
      'community' => t('Community', '社区版'),
      _ => t('Unknown', '未知'),
    };
    final sourceLabel = sourceCommit ?? t('unavailable', '不可用');
    final serviceLabel = switch (serviceStatus) {
      'connected' => t('Connected', '已连接'),
      'not_answering' => t('Not answering', '未响应'),
      _ => t('Unknown', '未知'),
    };
    final serviceLine = [
      serviceLabel,
      if (serverVersion != null) serverVersion!,
    ].join(' · ');
    final errorLabel = switch (recentErrorCategory) {
      'none' => t('None', '无'),
      'tls' => t('Certificate / TLS', '证书 / TLS'),
      'auth' => t('Authorization', '鉴权'),
      'network' => t('Network', '网络'),
      'model' => t('Model service', '模型服务'),
      'permission' => t('Permission', '权限'),
      'storage' => t('Storage / files', '存储 / 文件'),
      'runtime' => t('Runtime', '运行时'),
      _ => t('Other', '其他'),
    };
    return [
      'Moze $appVersion ($buildNumber)',
      t('Platform: $platformLine', '平台：$platformLine'),
      t('Client type: $clientLabel', '客户端类型：$clientLabel'),
      t('Source commit: $sourceLabel', '来源提交：$sourceLabel'),
      t('Service status: $serviceLine', '服务状态：$serviceLine'),
      t('Recent error: $errorLabel', '最近错误类别：$errorLabel'),
    ].join('\n');
  }
}

/// D12: Formats the privacy-preserving open process timing trace (enums + integer
/// durations + manual retry count only; never conversation/device IDs or paths).
String formatRedactedProcessTrace(
  Map<String, Object?> traceMap,
  String Function(String en, String zh) t,
) {
  if (traceMap.isEmpty) {
    return t('Recent open trace: none', '最近打开耗时：暂无记录');
  }
  final source = '${traceMap['source'] ?? 'unknown'}';
  final retries = traceMap['manualRetryCount'] is num
      ? (traceMap['manualRetryCount'] as num).toInt()
      : 0;
  final rawPhases = traceMap['phases'];
  final phaseParts = <String>[];
  if (rawPhases is Map) {
    for (final entry in rawPhases.entries) {
      if (entry.value is num) {
        phaseParts.add('${entry.key}:${(entry.value as num).toInt()}ms');
      }
    }
  }
  final timeline = phaseParts.isEmpty ? 'pending' : phaseParts.join(' -> ');
  return [
    t(
      'Open trace ($source, manual retries: $retries)',
      '打开耗时（来源：$source，手动重试次数：$retries）',
    ),
    timeline,
  ].join('\n');
}
