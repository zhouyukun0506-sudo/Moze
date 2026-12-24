import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/moze_bridge.dart';

/// Shared in-process + durable exclusion set for permission-revoked sources and
/// private sessions. Both search and model-context assembly consult this set.
class MozePrivacyExclusions extends ChangeNotifier {
  MozePrivacyExclusions({this.storageKey = 'mozePrivacyExcl080', this.persist = true});

  static final MozePrivacyExclusions shared =
      MozePrivacyExclusions();

  final String storageKey;
  final bool persist;
  bool loaded = false;

  final Set<String> revokedThreadIds = {};
  final Set<String> revokedBotIds = {};
  final Set<String> revokedRoots = {};
  final Set<String> privateThreadIds = {};
  final Map<String, String> reasons = {};

  bool isRevokedThread(String? id) => id != null && id.isNotEmpty && revokedThreadIds.contains(id);
  bool isRevokedBot(String? id) => id != null && id.isNotEmpty && revokedBotIds.contains(id);
  bool isRevokedPath(String? path) =>
      path != null && path.isNotEmpty &&
      revokedRoots.any((r) => path == r || path.startsWith('$r/'));
  bool isPrivateThread(String? id) => id != null && id.isNotEmpty && privateThreadIds.contains(id);

  bool isPrivateSourceRef(String? ref) {
    if (ref == null || ref.isEmpty || privateThreadIds.isEmpty) return false;
    return privateThreadIds.any((t) => ref.contains(t));
  }

  String? exclusionReasonForHit(Map<String, Object?> hit) {
    if (hit['accessState'] == 'revoked' || hit['revoked'] == true) {
      return '${hit['revokeReason'] ?? '来源权限已撤销'}';
    }
    final tid = hit['threadId'] as String?;
    if (isPrivateThread(tid)) return '私密会话不进入检索与模型上下文';
    if (isRevokedThread(tid)) return reasons['thread:$tid'] ?? '会话来源权限已撤销';
    final bid = hit['botId'] as String?;
    if (isRevokedBot(bid)) return reasons['bot:$bid'] ?? '助手来源权限已撤销';
    for (final key in ['path', 'sourcePath', 'workspaceRoot']) {
      final v = hit[key] as String?;
      if (isRevokedPath(v)) {
        for (final r in revokedRoots) {
          if (v == r || v!.startsWith('$r/')) return reasons['root:$r'] ?? '目录授权已撤销';
        }
      }
    }
    return null;
  }

  bool isExcludedFromModelContext(Map<String, Object?> item) =>
      exclusionReasonForHit(item) != null ||
      item['private'] == true ||
      item['isPrivate'] == true;

  List<Map<String, Object?>> filterAllowedSearchHits(
      Iterable<Map<String, Object?>> hits) {
    return [
      for (final h in hits)
        if (!isExcludedFromModelContext(h)) h,
    ];
  }

  void revokeThread(String threadId, {String reason = '来源权限已撤销'}) {
    if (threadId.isEmpty) return;
    revokedThreadIds.add(threadId);
    reasons['thread:$threadId'] = reason;
    _changed();
  }

  void revokeBot(String botId, {String reason = '助手来源权限已撤销'}) {
    if (botId.isEmpty) return;
    revokedBotIds.add(botId);
    reasons['bot:$botId'] = reason;
    _changed();
  }

  void revokeRoot(String rootPath, {String reason = '目录授权已撤销'}) {
    if (rootPath.isEmpty) return;
    revokedRoots.add(rootPath);
    reasons['root:$rootPath'] = reason;
    _changed();
  }

  void restoreRoot(String rootPath) {
    revokedRoots.remove(rootPath);
    reasons.remove('root:$rootPath');
    _changed();
  }

  void markPrivate(String threadId) {
    if (threadId.isEmpty) return;
    privateThreadIds.add(threadId);
    reasons['private:$threadId'] = '私密会话';
    _changed();
  }

  void unmarkPrivate(String threadId) {
    privateThreadIds.remove(threadId);
    reasons.remove('private:$threadId');
    _changed();
  }

  void _changed() {
    notifyListeners();
    if (persist) unawaitedSave();
  }

  Future<void> unawaitedSave() async {
    try {
      await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': storageKey,
        'state': toJson(),
      });
    } on MissingPluginException {
      // Pure tests without native channel keep in-memory semantics.
    } on PlatformException {
      // Persistence failure leaves memory state in effect; never re-expose revoked data.
    }
  }

  Future<void> ensureLoaded() async {
    if (loaded || !persist) {
      loaded = true;
      return;
    }
    loaded = true;
    try {
      final res = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getWidgetState', {'key': storageKey})
          .timeout(const Duration(seconds: 5));
      if (res != null && res.isNotEmpty) fromJson(res);
    } on MissingPluginException {
      // Standalone widget/unit tests without native bridge.
    } on PlatformException {
      // Keep current safe in-memory exclusions.
    }
  }

  Map<String, Object?> toJson() => {
        'revokedThreads': revokedThreadIds.toList()..sort(),
        'revokedBots': revokedBotIds.toList()..sort(),
        'revokedRoots': revokedRoots.toList()..sort(),
        'privateThreads': privateThreadIds.toList()..sort(),
        'reasons': Map<String, String>.from(reasons),
      };

  void fromJson(Map<String, Object?> raw) {
    Set<String> readSet(String k) =>
        {for (final e in (raw[k] as List? ?? const [])) '$e'};
    revokedThreadIds
      ..clear()
      ..addAll(readSet('revokedThreads'));
    revokedBotIds
      ..clear()
      ..addAll(readSet('revokedBots'));
    revokedRoots
      ..clear()
      ..addAll(readSet('revokedRoots'));
    privateThreadIds
      ..clear()
      ..addAll(readSet('privateThreads'));
    reasons.clear();
    final r = raw['reasons'];
    if (r is Map) {
      for (final e in r.entries) {
        reasons['${e.key}'] = '${e.value}';
      }
    }
  }

  void resetForTest() {
    revokedThreadIds.clear();
    revokedBotIds.clear();
    revokedRoots.clear();
    privateThreadIds.clear();
    reasons.clear();
    loaded = false;
    notifyListeners();
  }
}
