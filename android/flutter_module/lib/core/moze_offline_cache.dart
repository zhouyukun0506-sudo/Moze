import 'dart:collection';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../features/v070/privacy_exclusions_080.dart';
import 'moze_bridge.dart';

/// Read-only local cache of recently visited remote/cloud conversation
/// snapshots so opening an offline remote thread still renders readable history
/// immediately alongside an explicit offline/outbox indicator.
class MozeOfflineThreadSnapshot {
  const MozeOfflineThreadSnapshot({
    required this.workspaceScope,
    required this.botId,
    required this.groupId,
    required this.threadId,
    required this.title,
    required this.savedAtMs,
    required this.messages,
  });

  final String workspaceScope;
  final String botId;
  final String groupId;
  final String threadId;
  final String title;
  final int savedAtMs;
  final List<Map<String, Object?>> messages;

  String get cacheKey => '$workspaceScope|$botId|$groupId|$threadId';

  Map<String, Object?> toJson() => {
        'workspaceScope': workspaceScope,
        'botId': botId,
        'groupId': groupId,
        'threadId': threadId,
        'title': title,
        'savedAtMs': savedAtMs,
        'messages': messages,
      };

  static MozeOfflineThreadSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
    final scope = '${map['workspaceScope'] ?? ''}'.trim();
    final threadId = '${map['threadId'] ?? ''}'.trim();
    if (scope.isEmpty || threadId.isEmpty) return null;
    final rawMsgs = map['messages'];
    final messages = <Map<String, Object?>>[];
    if (rawMsgs is List) {
      for (final item in rawMsgs) {
        if (item is Map) {
          messages.add(Map<String, Object?>.from(item));
        }
      }
    }
    return MozeOfflineThreadSnapshot(
      workspaceScope: scope,
      botId: '${map['botId'] ?? ''}',
      groupId: '${map['groupId'] ?? ''}',
      threadId: threadId,
      title: '${map['title'] ?? ''}',
      savedAtMs: (map['savedAtMs'] as num?)?.toInt() ?? 0,
      messages: List<Map<String, Object?>>.unmodifiable(messages),
    );
  }
}

class MozeOfflineThreadCache {
  MozeOfflineThreadCache({
    this.storageKey = 'mozeOfflineThreads087',
    this.maxEntries = 16,
    this.maxMessagesPerThread = 60,
  });

  static final MozeOfflineThreadCache shared = MozeOfflineThreadCache();

  final String storageKey;
  final int maxEntries;
  final int maxMessagesPerThread;
  final LinkedHashMap<String, MozeOfflineThreadSnapshot> _lru =
      LinkedHashMap<String, MozeOfflineThreadSnapshot>();
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    await MozePrivacyExclusions.shared.ensureLoaded();
    var pruned = false;
    try {
      final raw = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getWidgetState', {'key': storageKey})
          .timeout(const Duration(seconds: 4));
      final items = raw?['items'];
      if (items is List) {
        for (final entry in items) {
          final snap = MozeOfflineThreadSnapshot.fromJson(entry);
          if (snap == null) {
            pruned = true;
            continue;
          }
          if (!snap.workspaceScope.startsWith('mac:') ||
              MozePrivacyExclusions.shared.isPrivateThread(snap.threadId)) {
            pruned = true;
            continue;
          }
          _lru[snap.cacheKey] = snap;
        }
      }
      if (pruned) {
        await _persist();
      }
    } on MissingPluginException {
      // Standalone unit tests run without platform channel.
    } on PlatformException {
      // Degrade silently to in-memory cache.
    }
  }

  MozeOfflineThreadSnapshot? lookup({
    required String workspaceScope,
    String botId = '',
    String groupId = '',
    required String threadId,
  }) {
    final key = '$workspaceScope|$botId|$groupId|$threadId';
    return _lru[key];
  }

  Future<void> record({
    required String workspaceScope,
    String botId = '',
    String groupId = '',
    required String threadId,
    required String title,
    required List<Map<String, Object?>> messages,
    bool isIncognito = false,
  }) async {
    // Only remote ("mac:...") snapshots need an offline fallback cache, and
    // incognito/local threads must never be written into widgetState storage.
    if (isIncognito ||
        MozePrivacyExclusions.shared.isPrivateThread(threadId) ||
        !workspaceScope.startsWith('mac:') ||
        threadId.trim().isEmpty) {
      return;
    }
    final trimmed = messages.length > maxMessagesPerThread
        ? messages.sublist(messages.length - maxMessagesPerThread)
        : messages;
    final sanitized = <Map<String, Object?>>[
      for (final m in trimmed)
        <String, Object?>{
          if (m['id'] != null) 'id': m['id'],
          if (m['role'] != null) 'role': m['role'],
          if (m['senderName'] != null) 'senderName': m['senderName'],
          if (m['text'] != null) 'text': m['text'],
          if (m['createdAt'] != null) 'createdAt': m['createdAt'],
        }
    ];
    final snap = MozeOfflineThreadSnapshot(
      workspaceScope: workspaceScope,
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      title: title,
      savedAtMs: DateTime.now().millisecondsSinceEpoch,
      messages: List<Map<String, Object?>>.unmodifiable(sanitized),
    );
    _lru.remove(snap.cacheKey);
    _lru[snap.cacheKey] = snap;
    while (_lru.length > maxEntries) {
      _lru.remove(_lru.keys.first);
    }
    await _persist();
  }

  Future<void> evictThread({
    required String workspaceScope,
    String botId = '',
    String groupId = '',
    required String threadId,
  }) async {
    await ensureLoaded();
    final key = '$workspaceScope|$botId|$groupId|$threadId';
    if (_lru.remove(key) != null) {
      await _persist();
    }
  }

  Future<void> evictByThreadId(String threadId) async {
    final target = threadId.trim();
    if (target.isEmpty) return;
    await ensureLoaded();
    final keysToRemove = [
      for (final entry in _lru.entries)
        if (entry.value.threadId == target) entry.key,
    ];
    if (keysToRemove.isEmpty) return;
    for (final key in keysToRemove) {
      _lru.remove(key);
    }
    await _persist();
  }

  String exportSummaryJson() => jsonEncode({
        'entries': _lru.length,
        'keys': _lru.keys.toList(),
      });

  Future<void> _persist() async {
    try {
      await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': storageKey,
        'state': {
          'v': 1,
          'items': [for (final s in _lru.values) s.toJson()],
        },
      });
    } on MissingPluginException {
      // Safe no-op in pure Dart/Flutter widget tests.
    } on PlatformException {
      // Best-effort offline cache.
    }
  }

  void resetForTest() {
    _lru.clear();
    _loaded = false;
  }
}
