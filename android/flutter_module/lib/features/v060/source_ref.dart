import 'dart:convert';

enum MozeSourceAccessState {
  available,
  revoked,
  deleted,
  offline,
  unverified,
}

/// Pure-Dart SHA-256 helper so content digests stay consistent with Kotlin/TS
/// without adding external pub dependencies.
String mozeSha256Hex(String input) {
  final bytes = utf8.encode(input);
  const k = <int>[
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];
  final h = <int>[
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ];

  final bitLen = bytes.length * 8;
  final paddedLen = ((bytes.length + 9 + 63) ~/ 64) * 64;
  final padded = List<int>.filled(paddedLen, 0);
  for (var i = 0; i < bytes.length; i++) {
    padded[i] = bytes[i];
  }
  padded[bytes.length] = 0x80;
  for (var i = 0; i < 8; i++) {
    padded[paddedLen - 1 - i] = (bitLen >> (i * 8)) & 0xff;
  }

  int rotr(int x, int n) => ((x & 0xffffffff) >>> n) | ((x << (32 - n)) & 0xffffffff);

  final w = List<int>.filled(64, 0);
  for (var offset = 0; offset < padded.length; offset += 64) {
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] = ((padded[j] << 24) |
              (padded[j + 1] << 16) |
              (padded[j + 2] << 8) |
              padded[j + 3]) &
          0xffffffff;
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    var a = h[0], b = h[1], c = h[2], d = h[3];
    var e = h[4], f = h[5], g = h[6], hh = h[7];

    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (hh + s1 + ch + k[i] + w[i]) & 0xffffffff;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;

      hh = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    h[0] = (h[0] + a) & 0xffffffff;
    h[1] = (h[1] + b) & 0xffffffff;
    h[2] = (h[2] + c) & 0xffffffff;
    h[3] = (h[3] + d) & 0xffffffff;
    h[4] = (h[4] + e) & 0xffffffff;
    h[5] = (h[5] + f) & 0xffffffff;
    h[6] = (h[6] + g) & 0xffffffff;
    h[7] = (h[7] + hh) & 0xffffffff;
  }

  final buf = StringBuffer();
  for (final word in h) {
    buf.write(word.toRadixString(16).padLeft(8, '0'));
  }
  return buf.toString();
}

/// Unified provenance reference across branches, compares, context folders,
/// editable docs, cross-device handoffs, and follow-up reminders.
/// Display names/filenames are strictly presentational and never used as
/// authorization or identity proofs.
class MozeSourceRef {
  const MozeSourceRef({
    this.schemaVersion = 1,
    required this.workspace,
    this.deviceId,
    this.botId,
    this.groupId,
    this.threadId,
    this.messageId,
    this.branchOriginId,
    this.runId,
    this.docId,
    this.docVersionId,
    this.contentDigest,
    this.displayTitle,
    this.displayFileName,
    this.createdAtMs,
  });

  final int schemaVersion;
  final String workspace;
  final String? deviceId;
  final String? botId;
  final String? groupId;
  final String? threadId;
  final String? messageId;
  final String? branchOriginId;
  final String? runId;
  final String? docId;
  final String? docVersionId;
  final String? contentDigest;

  /// Presentation only: never use for auth, merge, or identity equivalence.
  final String? displayTitle;

  /// Presentation only: never use for file identity equivalence.
  final String? displayFileName;
  final int? createdAtMs;

  String get identityKey => [
        workspace,
        deviceId ?? '',
        botId ?? '',
        groupId ?? '',
        threadId ?? '',
        messageId ?? '',
        runId ?? '',
        docId ?? '',
        docVersionId ?? '',
        contentDigest ?? '',
      ].join('|');

  bool get hasMessageTarget =>
      (threadId?.isNotEmpty == true) && (messageId?.isNotEmpty == true);

  bool get hasRunTarget => runId?.isNotEmpty == true;

  bool get hasDocTarget => docId?.isNotEmpty == true;

  MozeSourceRef copyWith({
    String? workspace,
    String? deviceId,
    String? botId,
    String? groupId,
    String? threadId,
    String? messageId,
    String? branchOriginId,
    String? runId,
    String? docId,
    String? docVersionId,
    String? contentDigest,
    String? displayTitle,
    String? displayFileName,
    int? createdAtMs,
  }) =>
      MozeSourceRef(
        schemaVersion: schemaVersion,
        workspace: workspace ?? this.workspace,
        deviceId: deviceId ?? this.deviceId,
        botId: botId ?? this.botId,
        groupId: groupId ?? this.groupId,
        threadId: threadId ?? this.threadId,
        messageId: messageId ?? this.messageId,
        branchOriginId: branchOriginId ?? this.branchOriginId,
        runId: runId ?? this.runId,
        docId: docId ?? this.docId,
        docVersionId: docVersionId ?? this.docVersionId,
        contentDigest: contentDigest ?? this.contentDigest,
        displayTitle: displayTitle ?? this.displayTitle,
        displayFileName: displayFileName ?? this.displayFileName,
        createdAtMs: createdAtMs ?? this.createdAtMs,
      );

  Map<String, Object?> toJson() => {
        'schemaVersion': schemaVersion,
        'workspace': workspace,
        if (deviceId != null) 'deviceId': deviceId,
        if (botId != null) 'botId': botId,
        if (groupId != null) 'groupId': groupId,
        if (threadId != null) 'threadId': threadId,
        if (messageId != null) 'messageId': messageId,
        if (branchOriginId != null) 'branchOriginId': branchOriginId,
        if (runId != null) 'runId': runId,
        if (docId != null) 'docId': docId,
        if (docVersionId != null) 'docVersionId': docVersionId,
        if (contentDigest != null) 'contentDigest': contentDigest,
        if (displayTitle != null) 'displayTitle': displayTitle,
        if (displayFileName != null) 'displayFileName': displayFileName,
        if (createdAtMs != null) 'createdAtMs': createdAtMs,
      };

  /// Export-safe label stripping internal IDs, local paths, and private URLs.
  String redactedLabel({bool includeSource = false}) {
    if (!includeSource) return '';
    final raw = (displayFileName ?? displayTitle ?? '').trim();
    if (raw.isEmpty) return '';
    final noPaths = raw
        .replaceAll(RegExp(r'(/[A-Za-z0-9_.\-]+){2,}'), '[path]')
        .replaceAll(RegExp(r'[A-Za-z]:\\[^\s]+'), '[path]')
        .replaceAll(RegExp(r'https?://(?:127\.0\.0\.1|localhost|10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.)[^\s]*'), '[private-link]');
    return noPaths;
  }

  static MozeSourceRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ws = raw['workspace'];
    if (ws is! String || ws.trim().isEmpty) return null;
    String? str(String key) {
      final v = raw[key];
      return v is String && v.trim().isNotEmpty ? v.trim() : null;
    }

    final created = raw['createdAtMs'];
    return MozeSourceRef(
      schemaVersion: 1, // Idempotent migration of legacy/v0 records to v1.
      workspace: ws.trim(),
      deviceId: str('deviceId'),
      botId: str('botId'),
      groupId: str('groupId'),
      threadId: str('threadId'),
      messageId: str('messageId'),
      branchOriginId: str('branchOriginId'),
      runId: str('runId'),
      docId: str('docId'),
      docVersionId: str('docVersionId'),
      contentDigest: str('contentDigest'),
      displayTitle: str('displayTitle'),
      displayFileName: str('displayFileName'),
      createdAtMs: created is num ? created.toInt() : null,
    );
  }
}

/// Strips internal paths, internal IDs, private/local URLs, and credentials
/// from exported Markdown/text unless explicitly opted in.
String mozeRedactExportText(String input, {bool keepPrivateUrls = false}) {
  var out = input
      .replaceAll(RegExp(r'/Users/[^\s)>\]"]+'), '[local-path]')
      .replaceAll(RegExp(r'/home/[^\s)>\]"]+'), '[local-path]')
      .replaceAll(RegExp(r'/data/(?:user/\d+|data)/[^\s)>\]"]+'), '[app-path]')
      .replaceAll(RegExp(r'\bgh[oprs]_[A-Za-z0-9]{16,}\b'), '[redacted-token]')
      .replaceAll(RegExp(r'\bsk-[A-Za-z0-9_-]{16,}\b'), '[redacted-key]')
      .replaceAll(RegExp(r'\bthread_[A-Za-z0-9_-]{6,}\b'), '[thread]')
      .replaceAll(RegExp(r'\bbot_[A-Za-z0-9_-]{6,}\b'), '[assistant]');
  if (!keepPrivateUrls) {
    out = out.replaceAll(
      RegExp(r'https?://(?:127\.0\.0\.1|localhost|100\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|10\.\d+\.\d+\.\d+)(?::\d+)?[^\s)>\]"]*'),
      '[internal-url]',
    );
  }
  return out;
}

/// D07: Truncates long filenames in the middle while preserving the extension.
String mozeMiddleEllipsisFilename(String name, {int maxChars = 28}) {
  final trimmed = name.trim();
  if (trimmed.length <= maxChars || maxChars < 8) return trimmed;
  final dot = trimmed.lastIndexOf('.');
  final hasExt =
      dot > 0 && dot >= trimmed.length - 8 && dot < trimmed.length - 1;
  final ext = hasExt ? trimmed.substring(dot) : '';
  final base = hasExt ? trimmed.substring(0, dot) : trimmed;
  final budget = maxChars - ext.length - 1;
  if (budget <= 2) {
    return '${trimmed.substring(0, maxChars - 1)}…';
  }
  final head = (budget * 0.6).ceil();
  final tail = budget - head;
  if (tail <= 0) {
    return '${base.substring(0, budget)}…$ext';
  }
  return '${base.substring(0, head)}…${base.substring(base.length - tail)}$ext';
}
