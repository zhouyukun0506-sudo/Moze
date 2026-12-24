/// Shared validation for API keys, service addresses and connection fields.
///
/// Rules are deliberately format-agnostic: keys are not required to carry a
/// provider prefix, but surrounding whitespace is trimmed and internal
/// whitespace or control characters are rejected so the value cannot be
/// corrupted or echoed through logs. Error identifiers never contain the
/// rejected value.
library;

enum MozeFieldIssue {
  required,
  tooLong,
  controlCharacters,
  whitespace,
  invalidUrl,
  urlScheme,
  urlCredentials,
  urlQuery,
}

class MozeCredentialRules {
  static const int maxApiKeyLength = 512;
  static const int maxSecretLength = 8192;
  static const int maxServiceUrlLength = 300;
  static const int maxPoolBaseUrlLength = 512;
  static const int maxModelIdLength = 160;
  static const int maxKeyLabelLength = 64;
  static const int maxVaultNameLength = 256;
  static const int maxCliCommandLength = 1024;
  static const int maxAuthCodeLength = 512;

  static final RegExp _control = RegExp(r'[\u0000-\u001f\u007f-\u009f]');
  static final RegExp _whitespace = RegExp(r'\s', unicode: true);

  static bool hasControl(String value) => _control.hasMatch(value);
  static bool hasWhitespace(String value) => _whitespace.hasMatch(value);

  /// Validates an API key or token field. The caller saves the trimmed value.
  static MozeFieldIssue? apiKey(String raw, {int maxLength = maxApiKeyLength}) {
    final value = raw.trim();
    if (value.isEmpty) return MozeFieldIssue.required;
    if (value.length > maxLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    if (hasWhitespace(value)) return MozeFieldIssue.whitespace;
    return null;
  }

  /// Validates a generic secret value (vault entries may be passphrases).
  static MozeFieldIssue? secretValue(String raw, {int maxLength = maxSecretLength}) {
    final value = raw.trim();
    if (value.isEmpty) return MozeFieldIssue.required;
    if (value.length > maxLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    return null;
  }

  /// Validates a base URL or model-service endpoint. HTTP is accepted only for
  /// loopback or private-LAN hosts, matching the server's endpoint rules.
  static MozeFieldIssue? serviceUrl(
    String raw, {
    bool optional = false,
    int maxLength = maxServiceUrlLength,
  }) {
    final value = raw.trim();
    if (value.isEmpty) return optional ? null : MozeFieldIssue.required;
    if (value.length > maxLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    if (hasWhitespace(value)) return MozeFieldIssue.whitespace;
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) return MozeFieldIssue.invalidUrl;
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return MozeFieldIssue.urlScheme;
    }
    if (uri.userInfo.isNotEmpty) return MozeFieldIssue.urlCredentials;
    if (uri.hasQuery || uri.hasFragment) return MozeFieldIssue.urlQuery;
    if (uri.scheme == 'http' && !_isLoopbackOrLan(uri.host)) {
      return MozeFieldIssue.urlScheme;
    }
    return null;
  }

  static MozeFieldIssue? modelId(String raw, {int maxLength = maxModelIdLength}) {
    final value = raw.trim();
    if (value.isEmpty) return MozeFieldIssue.required;
    if (value.length > maxLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    return null;
  }

  static MozeFieldIssue? keyLabel(String raw, {bool optional = false}) {
    final value = raw.trim();
    if (value.isEmpty) return optional ? null : MozeFieldIssue.required;
    if (value.length > maxKeyLabelLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    return null;
  }

  static MozeFieldIssue? vaultName(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return MozeFieldIssue.required;
    if (value.length > maxVaultNameLength) return MozeFieldIssue.tooLong;
    if (hasControl(value) || hasWhitespace(value)) {
      return hasControl(value)
          ? MozeFieldIssue.controlCharacters
          : MozeFieldIssue.whitespace;
    }
    return null;
  }

  static MozeFieldIssue? cliCommand(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return MozeFieldIssue.required;
    if (value.length > maxCliCommandLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    return null;
  }

  static MozeFieldIssue? authCode(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return MozeFieldIssue.required;
    if (value.length > maxAuthCodeLength) return MozeFieldIssue.tooLong;
    if (hasControl(value)) return MozeFieldIssue.controlCharacters;
    if (hasWhitespace(value)) return MozeFieldIssue.whitespace;
    return null;
  }

  static String issueText(
    MozeFieldIssue issue,
    String Function(String en, String zh) t,
  ) =>
      switch (issue) {
        MozeFieldIssue.required => t('Required', '必填'),
        MozeFieldIssue.tooLong => t('Too long', '内容过长'),
        MozeFieldIssue.controlCharacters =>
          t('Control characters are not allowed', '不能包含控制字符'),
        MozeFieldIssue.whitespace =>
          t('Spaces and line breaks are not allowed', '不能包含空格或换行'),
        MozeFieldIssue.invalidUrl => t('Enter a valid URL', '请输入有效的网址'),
        MozeFieldIssue.urlScheme => t(
            'Use https, or http only for a local address',
            '请使用 HTTPS；仅本机地址可用 HTTP'),
        MozeFieldIssue.urlCredentials =>
          t('Remove credentials from the URL', '请移除网址中的凭据'),
        MozeFieldIssue.urlQuery => t('Remove query parameters and fragments from the URL',
            '请移除网址中的查询参数和片段'),
      };

  static bool _isLoopbackOrLan(String hostname) {
    var host = hostname.toLowerCase();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    if (host == 'localhost' || host == '::1' || host == '0:0:0:0:0:0:0:1') {
      return true;
    }
    if (host.endsWith('.local')) return true;
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = [for (final part in parts) int.tryParse(part)];
    if (octets.any((value) => value == null || value < 0 || value > 255)) {
      return false;
    }
    final a = octets[0]!, b = octets[1]!;
    if (a == 127) return true;
    if (a == 10) return true;
    if (a == 192 && b == 168) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }
}
