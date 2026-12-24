import 'dart:async';

import 'core/moze_bridge.dart';
import 'core/moze_diagnostics_log.dart';

// ---------------------------------------------------------------------------
// Return to last work + shared-grant content gate (506 item 26, 507 items
// 13-18). Only conversation identity and a reading position are persisted.
// Drafts, approvals, remote control and keyboard input are never replayed.
// ---------------------------------------------------------------------------

String _stableDigest(String value) {
  var a = 0x811c9dc5;
  var b = 0x9e3779b9;
  for (final unit in value.codeUnits) {
    a = ((a ^ unit) * 0x01000193) & 0xffffffff;
    b = ((b ^ (unit ^ 0x5bd1e995)) * 0x85ebca6b) & 0xffffffff;
    b = ((b << 13) | (b >> 19)) & 0xffffffff;
  }
  String hex(int v) => (v & 0xffffffff).toRadixString(16).padLeft(8, '0');
  return '${hex(a)}${hex(b)}${hex(a ^ b)}${hex((a + b) & 0xffffffff)}';
}

final _resumeId = RegExp(r'^[A-Za-z0-9_-]{1,120}$');
final _resumeMessageId = RegExp(r'^[^\x00-\x1f\x7f]{1,200}$');
final _resumeGrant = RegExp(r'^[A-Za-z0-9_-]{4,120}$');
final _scopePattern = RegExp(r'^(local|mac:[A-Za-z0-9_-]{1,80})$');

bool _validScope(Object? value) =>
    value is String && _scopePattern.hasMatch(value);

class MozeReadingTarget {
  const MozeReadingTarget({
    this.anchorMessageId,
    required this.fraction,
    required this.anchorFound,
    required this.usable,
  });

  final String? anchorMessageId;
  final double fraction;
  final bool anchorFound;
  final bool usable;
}

/// Resolve a stored reading position against the messages that are actually
/// loaded now. A missing anchor never jumps to a guessed message.
MozeReadingTarget mozeResolveReadingPosition({
  required Iterable<String> messageIds,
  String? anchorMessageId,
  double fraction = 0,
}) {
  final ids = messageIds.toSet();
  final validAnchor = anchorMessageId != null &&
      _resumeMessageId.hasMatch(anchorMessageId) &&
      ids.contains(anchorMessageId);
  final cleanFraction =
      fraction.isFinite ? fraction.clamp(0.0, 1.0).toDouble() : 0.0;
  return MozeReadingTarget(
    anchorMessageId: validAnchor ? anchorMessageId : null,
    fraction: cleanFraction,
    anchorFound: validAnchor,
    usable: validAnchor || cleanFraction > 0,
  );
}

/// Reading progress measured from the top of the conversation (0 = oldest,
/// 1 = latest). Chat transcripts are rendered in a reversed list, so offset 0
/// is the latest message and offset maxScrollExtent is the oldest.
double mozeReadingFractionForOffset({
  required double offset,
  required double maxScrollExtent,
}) {
  if (!offset.isFinite || !maxScrollExtent.isFinite || maxScrollExtent <= 0) {
    return 1;
  }
  final clamped = offset.clamp(0.0, maxScrollExtent).toDouble();
  return (1 - clamped / maxScrollExtent).clamp(0.0, 1.0).toDouble();
}

double mozeScrollOffsetForFraction({
  required double fraction,
  required double maxScrollExtent,
}) {
  final clean = fraction.isFinite ? fraction.clamp(0.0, 1.0).toDouble() : 1.0;
  if (!maxScrollExtent.isFinite || maxScrollExtent <= 0) return 0;
  return ((1 - clean) * maxScrollExtent)
      .clamp(0.0, maxScrollExtent)
      .toDouble();
}

class MozeWorkspaceResumeEntry {
  const MozeWorkspaceResumeEntry({
    required this.workspace,
    this.deviceId,
    required this.botId,
    required this.groupId,
    required this.threadId,
    this.messageId,
    this.fraction = 0,
    required this.savedAtMs,
    this.shareGrantId,
    this.shareExpiresAtMs,
  });

  final String workspace;
  final String? deviceId;
  final String botId;
  final String groupId;
  final String threadId;
  final String? messageId;
  final double fraction;
  final int savedAtMs;
  final String? shareGrantId;
  final int? shareExpiresAtMs;

  bool get isShared => shareGrantId != null;

  /// A resume scene needs either a stable message anchor or a reading
  /// fraction. Conversation identity alone is not a reading position.
  bool get hasReadingPosition =>
      (messageId != null && messageId!.trim().isNotEmpty) || fraction > 0;

  Map<String, Object?> toRecord() => {
        'workspace': workspace,
        if (deviceId != null) 'deviceId': deviceId,
        'botId': botId,
        'groupId': groupId,
        'threadId': threadId,
        if (messageId != null) 'messageId': messageId,
        'fraction': fraction,
        'savedAt': savedAtMs,
        if (shareGrantId != null) 'shareGrantId': shareGrantId,
        if (shareExpiresAtMs != null) 'shareExpiresAt': shareExpiresAtMs,
      };

  static MozeWorkspaceResumeEntry? fromRecord(Object? raw, String workspace) {
    if (raw is! Map) return null;
    const allowed = {
      'workspace',
      'deviceId',
      'botId',
      'groupId',
      'threadId',
      'messageId',
      'fraction',
      'savedAt',
      'shareGrantId',
      'shareExpiresAt',
    };
    if (raw.keys.any((key) => !allowed.contains(key))) return null;
    if (raw['workspace'] != workspace) return null;
    final deviceId = raw['deviceId'];
    final botId = raw['botId'];
    final groupId = raw['groupId'];
    final threadId = raw['threadId'];
    final messageId = raw['messageId'];
    final fraction = raw['fraction'];
    final savedAt = raw['savedAt'];
    final grant = raw['shareGrantId'];
    final expires = raw['shareExpiresAt'];
    if (deviceId != null &&
        (deviceId is! String || !_resumeId.hasMatch(deviceId))) {
      return null;
    }
    if (botId is! String || !_resumeId.hasMatch(botId)) return null;
    if (groupId is! String ||
        (groupId.isNotEmpty && !_resumeId.hasMatch(groupId))) {
      return null;
    }
    if (botId.isEmpty && groupId.isEmpty) return null;
    if (threadId is! String || !_resumeId.hasMatch(threadId)) return null;
    if (messageId != null &&
        (messageId is! String || !_resumeMessageId.hasMatch(messageId))) {
      return null;
    }
    if (fraction is! num ||
        !fraction.isFinite ||
        fraction < 0 ||
        fraction > 1) {
      return null;
    }
    if (savedAt is! int || savedAt <= 0 || savedAt > 8640000000000000) {
      return null;
    }
    if (grant != null &&
        (grant is! String || !_resumeGrant.hasMatch(grant))) {
      return null;
    }
    if (expires != null &&
        (expires is! int || expires <= 0 || expires > 8640000000000000)) {
      return null;
    }
    return MozeWorkspaceResumeEntry(
      workspace: workspace,
      deviceId: deviceId as String?,
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      messageId: messageId as String?,
      fraction: fraction.toDouble(),
      savedAtMs: savedAt,
      shareGrantId: grant as String?,
      shareExpiresAtMs: expires as int?,
    );
  }
}

/// What returning to a workspace is allowed to do. Everything that could send,
/// approve, control a desktop or inject input is deliberately false.
class MozeResumePlan {
  const MozeResumePlan(this.entry);
  final MozeWorkspaceResumeEntry entry;

  bool get restoresConversation => true;
  bool get autoSendsDraft => false;
  bool get autoApproves => false;
  bool get restoresRemoteControl => false;
  bool get replaysKeyboardEvents => false;
  bool get restoresDraftText => false;

  String? get anchorMessageId => entry.messageId;
  double get fraction => entry.fraction;
  bool get shared => entry.isShared;

  MozeReadingTarget readingFor(Iterable<String> messageIds) =>
      mozeResolveReadingPosition(
        messageIds: messageIds,
        anchorMessageId: entry.messageId,
        fraction: entry.fraction,
      );
}

enum MozeResumeStatus { none, resume, accessExpired }

class MozeResumeDecision {
  const MozeResumeDecision._(this.status, this.plan);
  final MozeResumeStatus status;
  final MozeResumePlan? plan;
  bool get canResume => status == MozeResumeStatus.resume && plan != null;
  bool get accessExpired => status == MozeResumeStatus.accessExpired;
}

/// Durable last-work marker per workspace scope (device + workspace + optional
/// user partition). Stores identifiers and a reading fraction only: no message
/// text, draft body, attachment bytes, credentials or peer handles.
class MozeWorkspaceResumeStore {
  MozeWorkspaceResumeStore._(this.workspace, this.userKey, this.storageKey);

  final String workspace;
  final String userKey;
  final String storageKey;

  // One store per workspace scope per isolate. Platform-channel continuations
  // may resume in a different Zone than the caller, so zone-keyed instances
  // would lose the entry between capture and return.
  static final Map<String, MozeWorkspaceResumeStore> _stores =
      <String, MozeWorkspaceResumeStore>{};

  static DateTime Function() clock = DateTime.now;

  static String storageKeyFor(String workspace, {String userKey = ''}) =>
      userKey.isEmpty
          ? 'moze_resume_${_stableDigest('ws:$workspace')}'
          : 'moze_resume_${_stableDigest('ws:$workspace|u:$userKey')}';

  static MozeWorkspaceResumeStore forWorkspace(String workspace,
          {String userKey = ''}) =>
      _stores.putIfAbsent(
          '$workspace\u0000$userKey',
          () => MozeWorkspaceResumeStore._(
              workspace, userKey, storageKeyFor(workspace, userKey: userKey)));

  static Map<String, MozeWorkspaceResumeEntry> knownEntries() => {
        for (final store in _stores.values)
          if (store._entry != null) store.workspace: store._entry!,
      };

  static int _generation = 0;

  static void resetForTesting() {
    _generation++;
    for (final store in _stores.values) {
      store._entry = null;
      store._loaded = false;
      store._loading = null;
      store._writing = null;
    }
    _stores.clear();
    clock = DateTime.now;
  }

  MozeWorkspaceResumeEntry? _entry;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void>? _writing;

  MozeWorkspaceResumeEntry? get cachedEntry => _entry;
  bool get hasStoredEntry => _entry != null;

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': storageKey},
      ).timeout(const Duration(seconds: 5));
      if (raw == null || raw.isEmpty) return;
      if (raw['v'] != 1 || raw['workspace'] != workspace) return;
      final entry = MozeWorkspaceResumeEntry.fromRecord(raw['entry'], workspace);
      if (entry == null) return;
      // An in-memory write made before load finished stays authoritative.
      _entry ??= entry;
    } catch (e, st) {
          // Missing plugin or malformed state: keep in-memory state only.
          mozeLog.warn('workspace_resume', 'caught exception in workspace_resume.fromRecord', e, st);
        } finally {
      _loaded = true;
      _loading = null;
    }
  }

  Future<bool> _persist() {
    final state = <String, Object?>{
      'v': 1,
      'workspace': workspace,
      'entry': _entry?.toRecord(),
    };
    final previous = _writing;
    final gen = _generation;
    Future<bool> task() async {
      if (previous != null) {
        try {
          await previous;
        } catch (e, st) {
          mozeLog.warn('workspace_resume', 'caught exception in workspace_resume.task', e, st);
        }
      }
      if (gen != _generation) return false;
      try {
        await mozeFrontendChannel.invokeMethod<void>(
          'saveWidgetState',
          {'key': storageKey, 'state': state},
        ).timeout(const Duration(seconds: 5));
        return true;
      } catch (_) {
        // Best effort; resume is optional UI state, never authorization.
        return false;
      }
    }

    final next = task();
    _writing = next.then<void>((_) {});
    return next.whenComplete(() {
      if (identical(_writing, next)) _writing = null;
    });
  }

  Future<bool> tryRemember({
    String? deviceId,
    required String botId,
    required String groupId,
    required String threadId,
    String? messageId,
    double fraction = 0,
    DateTime? now,
    String? shareGrantId,
    DateTime? shareExpiresAt,
  }) async {
    if (!_validScope(workspace)) return false;
    await ensureLoaded();
    final at = now ?? clock();
    final entry = MozeWorkspaceResumeEntry(
      workspace: workspace,
      deviceId: deviceId,
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      messageId: messageId,
      fraction: fraction,
      savedAtMs: at.millisecondsSinceEpoch,
      shareGrantId: shareGrantId,
      shareExpiresAtMs: shareExpiresAt?.millisecondsSinceEpoch,
    );
    // Round-trip validation keeps stored state within the same strict shape
    // used on load, so malformed entries are never written.
    if (MozeWorkspaceResumeEntry.fromRecord(entry.toRecord(), workspace) ==
        null) {
      return false;
    }
    final previous = _entry;
    _entry = entry;
    final ok = await _persist();
    if (!ok) {
      // A failed save keeps the previous scene rather than a half-applied one.
      _entry = previous;
    }
    return ok;
  }

  Future<void> remember({
    String? deviceId,
    required String botId,
    required String groupId,
    required String threadId,
    String? messageId,
    double fraction = 0,
    DateTime? now,
    String? shareGrantId,
    DateTime? shareExpiresAt,
  }) async {
    await tryRemember(
      deviceId: deviceId,
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      messageId: messageId,
      fraction: fraction,
      now: now,
      shareGrantId: shareGrantId,
      shareExpiresAt: shareExpiresAt,
    );
  }

  Future<void> forget() async {
    await ensureLoaded();
    if (_entry == null) return;
    _entry = null;
    await _persist();
  }

  /// Returns a resume plan only while access is still valid. Expired or
  /// withdrawn shared grants purge the stored entry and return no content.
  Future<MozeResumeDecision> restore({
    DateTime? now,
    String? currentShareGrantId,
    bool Function(MozeWorkspaceResumeEntry entry)? isAccessValid,
  }) async {
    await ensureLoaded();
    final entry = _entry;
    if (entry == null) {
      return const MozeResumeDecision._(MozeResumeStatus.none, null);
    }
    final at = now ?? clock();
    var accessOk = true;
    if (entry.shareGrantId != null) {
      if (currentShareGrantId == null ||
          currentShareGrantId != entry.shareGrantId) {
        accessOk = false;
      }
      final expires = entry.shareExpiresAtMs;
      if (expires != null && expires <= at.millisecondsSinceEpoch) {
        accessOk = false;
      }
    }
    if (accessOk && isAccessValid != null && !isAccessValid(entry)) {
      accessOk = false;
    }
    if (!accessOk) {
      _entry = null;
      await _persist();
      return const MozeResumeDecision._(MozeResumeStatus.accessExpired, null);
    }
    return MozeResumeDecision._(
        MozeResumeStatus.resume, MozeResumePlan(entry));
  }
}

// ---------------------------------------------------------------------------
// Shared grant cache + controller (507 item 16).
// ---------------------------------------------------------------------------

enum MozeSharedInvalidation {
  none,
  revoked,
  unpaired,
  expired,
  deviceChanged,
  background,
  workspaceChanged,
  relayLost,
  newGrant,
  cleared,
}

/// Short-lived cache for shared peer titles/indices. Content is visible only
/// while the exact same live relay, device and grant are still valid.
class MozeSharedGrantCache<T> {
  String? _deviceId;
  String? _grantId;
  DateTime? _expiresAt;
  Map<String, T>? _items;
  bool _verified = false;
  int _revision = 0;
  MozeSharedInvalidation _lastInvalidation = MozeSharedInvalidation.none;

  int get revision => _revision;
  bool get isVerified => _verified && _items != null;
  MozeSharedInvalidation get lastInvalidation => _lastInvalidation;
  String? get boundDeviceId => _items == null ? null : _deviceId;
  String? get boundGrantId => _items == null ? null : _grantId;
  DateTime? get boundExpiresAt => _items == null ? null : _expiresAt;

  void publish({
    required String deviceId,
    required String grantId,
    required DateTime expiresAt,
    required Map<String, T> items,
  }) {
    if (deviceId.isEmpty || grantId.isEmpty) {
      revoke(reason: MozeSharedInvalidation.cleared);
      return;
    }
    _deviceId = deviceId;
    _grantId = grantId;
    _expiresAt = expiresAt;
    _items = Map<String, T>.unmodifiable(items);
    _verified = true;
    _lastInvalidation = MozeSharedInvalidation.none;
    _revision++;
  }

  /// Publish only when a live round trip just verified exactly the expected
  /// device + grant. Any mismatch clears stale content instead of showing it.
  bool publishVerified({
    required String? deviceId,
    required String? grantId,
    required DateTime? expiresAt,
    required bool verificationPassed,
    required bool relayAlive,
    required Map<String, T> items,
    String? expectedDeviceId,
    String? expectedGrantId,
    bool foreground = true,
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    MozeSharedInvalidation? invalid;
    if (!verificationPassed) {
      invalid = MozeSharedInvalidation.revoked;
    } else if (!foreground) {
      invalid = MozeSharedInvalidation.background;
    } else if (!relayAlive) {
      invalid = MozeSharedInvalidation.relayLost;
    } else if (deviceId == null || deviceId.isEmpty) {
      invalid = MozeSharedInvalidation.deviceChanged;
    } else if (grantId == null || grantId.isEmpty) {
      invalid = MozeSharedInvalidation.newGrant;
    } else if (expiresAt == null || !expiresAt.isAfter(at)) {
      invalid = MozeSharedInvalidation.expired;
    } else if (expectedDeviceId == null || expectedDeviceId != deviceId) {
      invalid = MozeSharedInvalidation.deviceChanged;
    } else if (expectedGrantId == null || expectedGrantId != grantId) {
      invalid = MozeSharedInvalidation.newGrant;
    }
    if (invalid != null) {
      revoke(reason: invalid);
      return false;
    }
    publish(
      deviceId: deviceId!,
      grantId: grantId!,
      expiresAt: expiresAt!,
      items: items,
    );
    return true;
  }

  Map<String, T>? visible({
    required String deviceId,
    required String grantId,
    required bool relayAlive,
    bool foreground = true,
    DateTime? now,
  }) {
    final items = _items;
    final at = now ?? DateTime.now();
    if (items == null) return null;
    if (!_verified) {
      revoke(reason: MozeSharedInvalidation.revoked);
      return null;
    }
    MozeSharedInvalidation? reason;
    if (!foreground) {
      reason = MozeSharedInvalidation.background;
    } else if (!relayAlive) {
      reason = MozeSharedInvalidation.relayLost;
    } else if (_deviceId != deviceId) {
      reason = MozeSharedInvalidation.deviceChanged;
    } else if (_grantId != grantId) {
      reason = MozeSharedInvalidation.newGrant;
    } else if (_expiresAt == null || !_expiresAt!.isAfter(at)) {
      reason = MozeSharedInvalidation.expired;
    }
    if (reason != null) {
      revoke(reason: reason);
      return null;
    }
    return items;
  }

  /// Clear cached content when the invalidated device or grant matches what
  /// this cache currently holds. Unrelated peers keep their own content.
  bool invalidate({
    String? deviceId,
    String? grantId,
    MozeSharedInvalidation reason = MozeSharedInvalidation.revoked,
  }) {
    if (_items == null) return false;
    if (deviceId == null && grantId == null) {
      revoke(reason: reason);
      return true;
    }
    final deviceHit = deviceId != null && deviceId == _deviceId;
    final grantHit = grantId != null && grantId == _grantId;
    if (deviceHit || grantHit) {
      revoke(reason: reason);
      return true;
    }
    return false;
  }

  bool expireIfNeeded({DateTime? now}) {
    final expires = _expiresAt;
    if (_items == null || expires == null) return false;
    if (expires.isAfter(now ?? DateTime.now())) return false;
    revoke(reason: MozeSharedInvalidation.expired);
    return true;
  }

  bool matches({required String? deviceId, required String? grantId}) =>
      _items != null && _deviceId == deviceId && _grantId == grantId;

  void revoke({
    MozeSharedInvalidation reason = MozeSharedInvalidation.revoked,
  }) {
    final hadContent = _items != null || _deviceId != null || _grantId != null;
    _deviceId = null;
    _grantId = null;
    _expiresAt = null;
    _items = null;
    _verified = false;
    if (hadContent || _lastInvalidation == MozeSharedInvalidation.none) {
      _lastInvalidation = reason;
      _revision++;
    }
  }

  void clear({
    MozeSharedInvalidation reason = MozeSharedInvalidation.cleared,
  }) =>
      revoke(reason: reason);

  bool get hasContent => _items != null;
  int get length => _items?.length ?? 0;
}

class MozeSharedPeerPreview {
  const MozeSharedPeerPreview({required this.title, this.thumbnailRef});
  final String title;
  final String? thumbnailRef;
}

enum MozeSharedAccessState {
  none,
  needsVerification,
  active,
  revoked,
  unpaired,
  expired,
  deviceChanged,
  hidden,
}

/// Owns the live shared-grant gate. Peer titles and previews (names and
/// thumbnails) are derived copies only: revoking, unpairing, expiry, device
/// change or going to background clears them together with the grant state,
/// and local workspace data is never touched.
class MozeSharedGrantController {
  MozeSharedGrantController({DateTime Function()? clock, this.onChanged})
      : clock = clock ?? DateTime.now;

  DateTime Function() clock;
  void Function()? onChanged;

  final MozeSharedGrantCache<List<String>> index =
      MozeSharedGrantCache<List<String>>();
  final MozeSharedGrantCache<MozeSharedPeerPreview> previews =
      MozeSharedGrantCache<MozeSharedPeerPreview>();

  String? _deviceId;
  String? _grantId;
  DateTime? _expiresAt;
  MozeSharedAccessState _state = MozeSharedAccessState.none;
  bool _relayAlive = false;
  bool _foreground = true;
  MozeSharedInvalidation _lastReason = MozeSharedInvalidation.none;

  bool get foreground => _foreground;
  MozeSharedInvalidation get lastReason => _lastReason;

  MozeSharedAccessState get state {
    expireIfNeeded();
    return _state;
  }

  bool get isActive => state == MozeSharedAccessState.active;
  bool get needsVerification {
    final s = state;
    return s == MozeSharedAccessState.needsVerification ||
        s == MozeSharedAccessState.deviceChanged ||
        s == MozeSharedAccessState.hidden ||
        s == MozeSharedAccessState.none;
  }

  /// Device/grant identifiers are only exposed while the gate is active.
  String? get deviceId => isActive ? _deviceId : null;
  String? get grantId => isActive ? _grantId : null;
  DateTime? get expiresAt => isActive ? _expiresAt : null;
  String? get boundDeviceId => _deviceId;
  String? get boundGrantId => _grantId;
  DateTime? get cacheExpiresAt => index.boundExpiresAt;
  bool get hasDerivedContent => index.hasContent || previews.hasContent;

  void _notify() => onChanged?.call();

  bool expireIfNeeded({DateTime? now}) {
    if (_state != MozeSharedAccessState.active) return false;
    final expires = _expiresAt;
    if (expires == null || expires.isAfter(now ?? clock())) return false;
    _relayAlive = false;
    _state = MozeSharedAccessState.expired;
    _lastReason = MozeSharedInvalidation.expired;
    index.revoke(reason: MozeSharedInvalidation.expired);
    previews.revoke(reason: MozeSharedInvalidation.expired);
    _notify();
    return true;
  }

  /// Host reports the selected shared device/grant. First bind, device change
  /// or grant change clears derived titles/previews and requires a fresh live
  /// verification before anything can be shown.
  bool bindGrant({
    String? deviceId,
    String? grantId,
    DateTime? expiresAt,
  }) {
    final nextDevice =
        (deviceId == null || deviceId.isEmpty) ? null : deviceId;
    final nextGrant = (grantId == null || grantId.isEmpty) ? null : grantId;
    if (nextDevice == null || nextGrant == null) {
      final hadGrant = _deviceId != null || _grantId != null;
      _deviceId = nextDevice;
      _grantId = nextGrant;
      _expiresAt = expiresAt;
      _relayAlive = false;
      _state = nextDevice == null && nextGrant == null
          ? MozeSharedAccessState.none
          : MozeSharedAccessState.revoked;
      if (hadGrant || index.hasContent || previews.hasContent) {
        _lastReason = MozeSharedInvalidation.revoked;
        index.revoke(reason: MozeSharedInvalidation.revoked);
        previews.revoke(reason: MozeSharedInvalidation.revoked);
        _notify();
      }
      return false;
    }
    final sameActive = _state == MozeSharedAccessState.active &&
        _foreground &&
        _deviceId == nextDevice &&
        _grantId == nextGrant &&
        _expiresAt == expiresAt &&
        _relayAlive;
    if (sameActive) return true;
    final changed = _deviceId != nextDevice ||
        _grantId != nextGrant ||
        _expiresAt != expiresAt;
    final deviceChanged = _deviceId != null && _deviceId != nextDevice;
    final grantChanged = _grantId != null && _grantId != nextGrant;
    _deviceId = nextDevice;
    _grantId = nextGrant;
    _expiresAt = expiresAt;
    _relayAlive = false;
    _state = deviceChanged
        ? MozeSharedAccessState.deviceChanged
        : MozeSharedAccessState.needsVerification;
    final reason = deviceChanged
        ? MozeSharedInvalidation.deviceChanged
        : grantChanged
            ? MozeSharedInvalidation.newGrant
            : MozeSharedInvalidation.cleared;
    _lastReason = reason;
    if (index.hasContent || previews.hasContent || changed) {
      index.revoke(reason: reason);
      previews.revoke(reason: reason);
    }
    _notify();
    return false;
  }

  /// Publish index/preview content only after a live round trip verified the
  /// exact bound device + grant. A failed, expired, hidden or mismatched check
  /// clears all derived content instead of keeping stale names or thumbnails.
  bool publishVerified({
    required String? deviceId,
    required String? grantId,
    DateTime? expiresAt,
    required bool verified,
    required bool relayAlive,
    Map<String, List<String>>? titles,
    Map<String, MozeSharedPeerPreview>? peerPreviews,
    DateTime? now,
  }) {
    final at = now ?? clock();
    if (!_foreground) {
      _state = MozeSharedAccessState.hidden;
      _relayAlive = false;
      _lastReason = MozeSharedInvalidation.background;
      index.revoke(reason: MozeSharedInvalidation.background);
      previews.revoke(reason: MozeSharedInvalidation.background);
      _notify();
      return false;
    }
    if (deviceId == null ||
        deviceId.isEmpty ||
        grantId == null ||
        grantId.isEmpty ||
        _deviceId != deviceId ||
        _grantId != grantId) {
      final deviceMismatch = deviceId != null && _deviceId != deviceId;
      _state = _deviceId == null && _grantId == null
          ? MozeSharedAccessState.needsVerification
          : deviceMismatch
              ? MozeSharedAccessState.deviceChanged
              : MozeSharedAccessState.needsVerification;
      _relayAlive = false;
      final reason = deviceMismatch
          ? MozeSharedInvalidation.deviceChanged
          : MozeSharedInvalidation.newGrant;
      _lastReason = reason;
      index.revoke(reason: reason);
      previews.revoke(reason: reason);
      _notify();
      return false;
    }
    final nextExpiry = expiresAt ?? _expiresAt;
    final expired = nextExpiry != null && !nextExpiry.isAfter(at);
    if (!verified || !relayAlive || expired) {
      _expiresAt = nextExpiry;
      _state = expired
          ? MozeSharedAccessState.expired
          : MozeSharedAccessState.needsVerification;
      _relayAlive = false;
      final reason = expired
          ? MozeSharedInvalidation.expired
          : _lastReason == MozeSharedInvalidation.unpaired
              ? MozeSharedInvalidation.unpaired
              : MozeSharedInvalidation.revoked;
      _lastReason = reason;
      index.revoke(reason: reason);
      previews.revoke(reason: reason);
      _notify();
      return false;
    }
    _expiresAt = nextExpiry;
    _relayAlive = true;
    _state = MozeSharedAccessState.active;
    _lastReason = MozeSharedInvalidation.none;
    // Bounded cache lifetime even when the grant carries no explicit expiry.
    final cacheExpiry = nextExpiry ?? at.add(const Duration(seconds: 60));
    index.publish(
      deviceId: deviceId,
      grantId: grantId,
      expiresAt: cacheExpiry,
      items: titles ?? const <String, List<String>>{},
    );
    previews.publish(
      deviceId: deviceId,
      grantId: grantId,
      expiresAt: cacheExpiry,
      items: peerPreviews ?? const <String, MozeSharedPeerPreview>{},
    );
    _notify();
    return true;
  }

  Map<String, List<String>>? visibleTitles({required bool relayAlive}) {
    if (expireIfNeeded()) return null;
    final device = _deviceId;
    final grant = _grantId;
    if (!_foreground ||
        _state != MozeSharedAccessState.active ||
        device == null ||
        grant == null) {
      return null;
    }
    final items = index.visible(
      deviceId: device,
      grantId: grant,
      relayAlive: relayAlive,
      foreground: _foreground,
      now: clock(),
    );
    if (items == null) {
      _relayAlive = false;
      if (index.lastInvalidation == MozeSharedInvalidation.expired &&
          _expiresAt != null &&
          !_expiresAt!.isAfter(clock())) {
        _state = MozeSharedAccessState.expired;
        _lastReason = MozeSharedInvalidation.expired;
        previews.revoke(reason: MozeSharedInvalidation.expired);
      } else if (index.lastInvalidation == MozeSharedInvalidation.relayLost) {
        _lastReason = MozeSharedInvalidation.relayLost;
      }
      return null;
    }
    return items;
  }

  List<String> titlesFor(String section, {required bool relayAlive}) =>
      visibleTitles(relayAlive: relayAlive)?[section] ?? const <String>[];

  MozeSharedPeerPreview? visiblePreview(
    String conversationId, {
    required bool relayAlive,
  }) {
    if (expireIfNeeded()) return null;
    final device = _deviceId;
    final grant = _grantId;
    if (!_foreground ||
        _state != MozeSharedAccessState.active ||
        device == null ||
        grant == null) {
      return null;
    }
    final items = previews.visible(
      deviceId: device,
      grantId: grant,
      relayAlive: relayAlive,
      foreground: _foreground,
      now: clock(),
    );
    return items?[conversationId];
  }

  /// Revoke (or unpair) a grant/device. Matching derived titles/previews and
  /// grant state are cleared immediately; another peer's state is untouched.
  void revoke({
    String? deviceId,
    String? grantId,
    MozeSharedInvalidation reason = MozeSharedInvalidation.revoked,
  }) {
    final scoped = deviceId != null || grantId != null;
    final deviceHit = deviceId != null && deviceId == _deviceId;
    final grantHit = grantId != null && grantId == _grantId;
    if (scoped && !deviceHit && !grantHit) {
      // Still make sure a stale cache for that peer cannot survive.
      index.invalidate(deviceId: deviceId, grantId: grantId, reason: reason);
      previews.invalidate(deviceId: deviceId, grantId: grantId, reason: reason);
      return;
    }
    _relayAlive = false;
    if (_deviceId != null || _grantId != null || _state != MozeSharedAccessState.none) {
      _state = reason == MozeSharedInvalidation.unpaired
          ? MozeSharedAccessState.unpaired
          : MozeSharedAccessState.revoked;
    }
    _lastReason = reason;
    index.revoke(reason: reason);
    previews.revoke(reason: reason);
    _deviceId = null;
    _grantId = null;
    _expiresAt = null;
    _notify();
  }

  void unpair({String? deviceId}) => revoke(
        deviceId: deviceId,
        reason: MozeSharedInvalidation.unpaired,
      );

  void onBackground() {
    _foreground = false;
    _relayAlive = false;
    if (_state == MozeSharedAccessState.active) {
      _state = MozeSharedAccessState.hidden;
    }
    _lastReason = MozeSharedInvalidation.background;
    index.revoke(reason: MozeSharedInvalidation.background);
    previews.revoke(reason: MozeSharedInvalidation.background);
    _notify();
  }

  void onForeground() {
    if (_foreground) return;
    _foreground = true;
    _relayAlive = false;
    if (_state == MozeSharedAccessState.hidden) {
      _state = _deviceId != null && _grantId != null
          ? MozeSharedAccessState.needsVerification
          : MozeSharedAccessState.none;
    }
    _notify();
  }

  void clear({MozeSharedInvalidation reason = MozeSharedInvalidation.cleared}) {
    _relayAlive = false;
    _lastReason = reason;
    index.revoke(reason: reason);
    previews.revoke(reason: reason);
    _notify();
  }
}

// ---------------------------------------------------------------------------
// Live-scene persistence + restore priority controller (507 items 13-14, 17).
// ---------------------------------------------------------------------------

/// Final identity + reading position emitted when a chat page closes, so
/// the controller can still persist the scene after static hooks clear.
class MozeChatLeaving {
  const MozeChatLeaving({
    this.scope,
    required this.botId,
    required this.groupId,
    this.threadId,
    this.messageId,
    required this.fraction,
  });

  final String? scope;
  final String botId;
  final String groupId;
  final String? threadId;
  final String? messageId;
  final double fraction;
}

class MozeLiveScene {
  const MozeLiveScene({
    required this.scope,
    this.deviceId,
    this.botId = '',
    this.groupId = '',
    this.threadId,
    this.messageId,
    this.fraction = 0,
    this.shareGrantId,
    this.shareExpiresAt,
    this.draftCount = 0,
    this.attachmentCount = 0,
    this.composing = false,
    this.savable = true,
  });

  final String scope;
  final String? deviceId;
  final String botId;
  final String groupId;
  final String? threadId;
  final String? messageId;
  final double fraction;
  final String? shareGrantId;
  final DateTime? shareExpiresAt;
  final int draftCount;
  final int attachmentCount;
  final bool composing;
  final bool savable;

  bool get hasConversation =>
      threadId != null &&
      threadId!.isNotEmpty &&
      (botId.isNotEmpty || groupId.isNotEmpty);

  bool get hasReadingPosition =>
      (messageId != null && messageId!.trim().isNotEmpty) ||
      (fraction.isFinite && fraction > 0);

  MozeLiveScene copyWith({
    String? scope,
    String? deviceId,
    String? botId,
    String? groupId,
    String? threadId,
    String? messageId,
    double? fraction,
    String? shareGrantId,
    DateTime? shareExpiresAt,
    int? draftCount,
    int? attachmentCount,
    bool? composing,
    bool? savable,
  }) =>
      MozeLiveScene(
        scope: scope ?? this.scope,
        deviceId: deviceId ?? this.deviceId,
        botId: botId ?? this.botId,
        groupId: groupId ?? this.groupId,
        threadId: threadId ?? this.threadId,
        messageId: messageId ?? this.messageId,
        fraction: fraction ?? this.fraction,
        shareGrantId: shareGrantId ?? this.shareGrantId,
        shareExpiresAt: shareExpiresAt ?? this.shareExpiresAt,
        draftCount: draftCount ?? this.draftCount,
        attachmentCount: attachmentCount ?? this.attachmentCount,
        composing: composing ?? this.composing,
        savable: savable ?? this.savable,
      );
}

/// Unfinished input that a workspace switch must protect (item 17).
class MozeSwitchInputProtection {
  const MozeSwitchInputProtection({
    this.drafts = 0,
    this.attachments = 0,
    this.uploads = 0,
    this.composing = false,
    this.savable = true,
  });

  factory MozeSwitchInputProtection.fromScene(
    MozeLiveScene? scene, {
    int impactDrafts = 0,
    int uploads = 0,
  }) {
    final sceneDrafts = scene?.draftCount ?? 0;
    return MozeSwitchInputProtection(
      drafts: sceneDrafts > impactDrafts ? sceneDrafts : impactDrafts,
      attachments: scene?.attachmentCount ?? 0,
      uploads: uploads,
      composing: scene?.composing ?? false,
      savable: scene?.savable ?? true,
    );
  }

  final int drafts;
  final int attachments;
  final int uploads;
  final bool composing;
  final bool savable;

  bool get hasUnfinishedInput => drafts > 0 || attachments > 0 || composing;
  bool get hasAny => hasUnfinishedInput || uploads > 0;
  bool get canSaveInput => hasUnfinishedInput && savable;
  bool get saveRequired => hasUnfinishedInput;
  bool get blocked => hasUnfinishedInput && !savable;
}

class MozeResumeCardModel {
  const MozeResumeCardModel({
    required this.scope,
    required this.plan,
    this.conversationTitle,
    this.thumbnailRef,
    this.shared = false,
  });

  final String scope;
  final MozeResumePlan plan;
  final String? conversationTitle;
  final String? thumbnailRef;
  final bool shared;

  bool get hasValidScene =>
      plan.entry.hasReadingPosition &&
      plan.entry.workspace == scope &&
      (!shared || plan.entry.isShared);
}

enum MozeSceneSaveStatus { saved, skipped, failed, expired }

class MozeSceneSaveResult {
  const MozeSceneSaveResult(this.status, {this.scope, this.reason});
  final MozeSceneSaveStatus status;
  final String? scope;
  final String? reason;
  bool get saved => status == MozeSceneSaveStatus.saved;
  bool get failed => status == MozeSceneSaveStatus.failed;

  String message(bool zh) => switch (status) {
        MozeSceneSaveStatus.saved => zh ? '已保存阅读位置。' : 'Reading position saved.',
        MozeSceneSaveStatus.skipped => zh ? '没有可保存的会话现场。' : 'No conversation scene to save.',
        MozeSceneSaveStatus.failed => zh
            ? '未能保存阅读位置，原现场保持不变。'
            : 'Could not save the reading position. Nothing was changed.',
        MozeSceneSaveStatus.expired =>
          zh ? '共享授权已失效，已清除对应现场。' : 'Shared access expired; the saved scene was cleared.',
      };
}

enum MozeRestoreOutcome {
  none,
  resume,
  accessExpired,
  supersededByManualChoice,
  supersededByExplicitTarget,
  supersededByNewerInput,
  scopeChanged,
}

class MozeRestoreResult {
  const MozeRestoreResult(this.outcome, {this.scope, this.plan});
  final MozeRestoreOutcome outcome;
  final String? scope;
  final MozeResumePlan? plan;

  bool get canResume => outcome == MozeRestoreOutcome.resume && plan != null;
  bool get accessExpired => outcome == MozeRestoreOutcome.accessExpired;

  bool get suppressed => switch (outcome) {
        MozeRestoreOutcome.supersededByManualChoice ||
        MozeRestoreOutcome.supersededByExplicitTarget ||
        MozeRestoreOutcome.supersededByNewerInput ||
        MozeRestoreOutcome.scopeChanged =>
          true,
        _ => false,
      };
}

/// Captures the live scene before leaving/switching/backgrounding, restores
/// it with strict priority fencing, and exposes only valid "continue last
/// reading" cards for the current workspace.
class MozeWorkspaceResumeController {
  MozeWorkspaceResumeController({
    String? userKey,
    DateTime Function()? clock,
    this.activeScopeProvider,
    this.liveSceneProvider,
    this.liveGrantProvider,
    this.shareExpiresAtProvider,
    this.isAccessValid,
    this.onChanged,
    MozeSharedGrantController? sharedGrants,
  })  : userKey = userKey ?? '',
        clock = clock ?? (() => MozeWorkspaceResumeStore.clock()),
        sharedGrants = sharedGrants ??
            MozeSharedGrantController(
                clock: clock ?? (() => MozeWorkspaceResumeStore.clock()));

  final String userKey;
  DateTime Function() clock;

  /// Callbacks injected by main.dart: active workspace scope, live chat +
  /// reading anchor + device, and the current shared grant/expiry.
  String? Function()? activeScopeProvider;
  MozeLiveScene? Function()? liveSceneProvider;
  String? Function()? liveGrantProvider;
  DateTime? Function()? shareExpiresAtProvider;
  bool Function(MozeWorkspaceResumeEntry entry)? isAccessValid;
  void Function()? onChanged;
  final MozeSharedGrantController sharedGrants;

  String? _activeScope;
  String? _manualScope;
  int _manualRevision = 0;
  int _explicitRevision = 0;
  int _explicitHandledRevision = 0;
  int _inputRevision = 0;
  String? _inputScope;
  int _scopeRevision = 0;
  ({String? scope, String? messageId, double fraction})? _lastReading;
  MozeRestoreResult? _lastRestore;
  final Map<String, Future<void>> _writes = <String, Future<void>>{};

  String? get activeScope => _activeScope ?? activeScopeProvider?.call();
  String? get manualScope => _manualScope;
  int get manualRevision => _manualRevision;
  int get explicitRevision => _explicitRevision;
  int get inputRevision => _inputRevision;
  int get scopeRevision => _scopeRevision;
  bool get hasPendingExplicit => _explicitRevision > _explicitHandledRevision;
  String? get pendingExplicitScope =>
      hasPendingExplicit ? _pendingExplicitScope : null;
  String? _pendingExplicitScope;
  MozeRestoreResult? get lastRestoreResult => _lastRestore;
  MozeResumePlan? get lastPlan =>
      _lastRestore?.canResume == true ? _lastRestore!.plan : null;

  void _notify() => onChanged?.call();

  void setActiveScope(String? scope) {
    final next = _validScope(scope) ? scope : null;
    if (_activeScope == next) return;
    _activeScope = next;
    _scopeRevision++;
    _lastRestore = null;
    _notify();
  }

  /// The person picked a workspace manually (picker, cancel, or manual tap).
  /// Every restore request started earlier is fenced off permanently.
  void noteManualChoice({String? scope}) {
    _manualRevision++;
    _scopeRevision++;
    final next = _validScope(scope) ? scope : activeScope;
    if (next != null) _activeScope = next;
    _manualScope = next ?? _activeScope;
    // A manual choice supersedes an older pending explicit target too.
    _explicitHandledRevision = _explicitRevision;
    _pendingExplicitScope = null;
    _lastRestore = null;
    _notify();
  }

  /// A notification tap or deep link arrived. Passive restores started before
  /// (or while) it is pending are suppressed; explicit routing wins.
  void noteExplicitTarget({String? scope}) {
    _explicitRevision++;
    _pendingExplicitScope = _validScope(scope) ? scope : null;
    _lastRestore = null;
    _notify();
  }

  void noteExplicitHandled() {
    if (_explicitHandledRevision == _explicitRevision) return;
    _explicitHandledRevision = _explicitRevision;
    _pendingExplicitScope = null;
    _notify();
  }

  /// Newer typing/attachments beat any older asynchronous restore or draft.
  void noteNewerInput({String? scope}) {
    _inputRevision++;
    _inputScope = _validScope(scope) ? scope : activeScope;
    _notify();
  }

  int get inputChainRevision => _inputRevision;
  bool isInputCurrent(int revision) => revision == _inputRevision;

  /// Latest reading anchor observed from the chat page for the current scope.
  void noteReadingAnchor(String? messageId, double fraction, {String? scope}) {
    final targetScope = _validScope(scope) ? scope : activeScope;
    final cleanId = messageId != null &&
            messageId.length <= 200 &&
            _resumeMessageId.hasMatch(messageId)
        ? messageId
        : null;
    final cleanFraction = fraction.isFinite
        ? fraction.clamp(0.0, 1.0).toDouble()
        : 0.0;
    _lastReading = (
      scope: targetScope,
      messageId: cleanId,
      fraction: cleanFraction,
    );
  }

  double clockMs() => clock().millisecondsSinceEpoch.toDouble();

  MozeWorkspaceResumeStore _storeFor(String scope) =>
      MozeWorkspaceResumeStore.forWorkspace(scope, userKey: userKey);

  MozeLiveScene? _resolveScene(MozeLiveScene? explicit) {
    final base = explicit ?? liveSceneProvider?.call();
    if (base == null) return null;
    if (!_validScope(base.scope)) return null;
    var scene = base;
    final reading = _lastReading;
    if (reading != null &&
        reading.scope == scene.scope &&
        scene.messageId == null &&
        !(scene.fraction.isFinite && scene.fraction > 0)) {
      scene = scene.copyWith(
        messageId: reading.messageId,
        fraction: reading.fraction,
      );
    }
    return scene;
  }

  String? _cleanMessageId(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > 200) return null;
    if (!_resumeMessageId.hasMatch(trimmed)) return null;
    return trimmed;
  }

  Future<MozeSceneSaveResult> _saveSceneNow(
      String scope, MozeLiveScene scene) async {
    if (!_validScope(scope) || !scene.hasConversation) {
      return MozeSceneSaveResult(MozeSceneSaveStatus.skipped,
          scope: scope, reason: 'no-conversation');
    }
    final threadId = scene.threadId!;
    final botId = scene.botId;
    final groupId = scene.groupId;
    if (!_resumeId.hasMatch(threadId) ||
        (botId.isNotEmpty && !_resumeId.hasMatch(botId)) ||
        (groupId.isNotEmpty && !_resumeId.hasMatch(groupId))) {
      return MozeSceneSaveResult(MozeSceneSaveStatus.skipped,
          scope: scope, reason: 'invalid-ids');
    }
    final messageId = _cleanMessageId(scene.messageId);
    var fraction = scene.fraction.isFinite
        ? scene.fraction.clamp(0.0, 1.0).toDouble()
        : 0.0;
    if (messageId == null && fraction <= 0) {
      return MozeSceneSaveResult(MozeSceneSaveStatus.skipped,
          scope: scope, reason: 'no-reading-position');
    }
    final current = activeScope;
    final grantId = scene.shareGrantId ??
        ((current == null || current == scope) ? liveGrantProvider?.call() : null);
    DateTime? expiry;
    if (grantId != null) {
      expiry = scene.shareExpiresAt ?? shareExpiresAtProvider?.call();
      final live = liveGrantProvider?.call();
      if (live != null && live != grantId) {
        final store = _storeFor(scope);
        await store.forget();
        _lastRestore = MozeRestoreResult(MozeRestoreOutcome.accessExpired,
            scope: scope);
        _notify();
        return MozeSceneSaveResult(MozeSceneSaveStatus.expired,
            scope: scope, reason: 'grant-mismatch');
      }
      if (expiry != null && !expiry.isAfter(clock())) {
        final store = _storeFor(scope);
        await store.forget();
        _lastRestore = MozeRestoreResult(MozeRestoreOutcome.accessExpired,
            scope: scope);
        _notify();
        return MozeSceneSaveResult(MozeSceneSaveStatus.expired,
            scope: scope, reason: 'grant-expired');
      }
    }
    final store = _storeFor(scope);
    bool ok;
    try {
      ok = await store.tryRemember(
        deviceId: scene.deviceId,
        botId: botId,
        groupId: groupId,
        threadId: threadId,
        messageId: messageId,
        fraction: fraction,
        now: clock(),
        shareGrantId: grantId,
        shareExpiresAt: expiry,
      );
    } catch (_) {
      ok = false;
    }
    if (ok) {
      // A fresh saved scene for this scope replaces any stale expired flag.
      if (_lastRestore?.scope == scope &&
          _lastRestore?.outcome != MozeRestoreOutcome.resume) {
        _lastRestore = null;
      }
      _notify();
      return MozeSceneSaveResult(MozeSceneSaveStatus.saved, scope: scope);
    }
    _notify();
    return MozeSceneSaveResult(MozeSceneSaveStatus.failed, scope: scope);
  }

  Future<MozeSceneSaveResult> _enqueueSave(
    String scope,
    MozeLiveScene scene,
  ) {
    final previous = _writes[scope] ?? Future<void>.value();
    final next = previous.then((_) => _saveSceneNow(scope, scene));
    final tail = next.then<void>((_) {}, onError: (_) {});
    _writes[scope] = tail;
    tail.whenComplete(() {
      if (identical(_writes[scope], tail)) _writes.remove(scope);
    });
    return next;
  }

  /// Save the current conversation + reading anchor (leaving the chat page).
  Future<MozeSceneSaveResult> recordLeave({MozeLiveScene? scene}) async {
    final resolved = _resolveScene(scene);
    if (resolved == null) {
      return const MozeSceneSaveResult(MozeSceneSaveStatus.skipped,
          reason: 'no-scene');
    }
    return _enqueueSave(resolved.scope, resolved);
  }

  /// Save the scene being left and fence every older async restore with the
  /// manual choice of [toScope]. Prefer the switchWorkspace flow so a failed
  /// commit can keep the original scene and scope.
  Future<MozeSceneSaveResult> recordSwitch({
    String? toScope,
    MozeLiveScene? fromScene,
    bool markManual = true,
  }) async {
    final from = activeScope;
    var resolved = _resolveScene(fromScene);
    if (resolved != null && from != null && resolved.scope != from && fromScene == null) {
      resolved = resolved.copyWith(scope: from);
    }
    var result = const MozeSceneSaveResult(MozeSceneSaveStatus.skipped,
        reason: 'no-scene');
    if (resolved != null) result = await recordLeave(scene: resolved);
    if (markManual) {
      final target = _validScope(toScope) ? toScope : null;
      if (target != null) {
        // recordLeave already saved the leaving scene under its own scope.
        noteManualChoice(scope: target);
      } else {
        noteManualChoice();
      }
      _lastReading = null;
    }
    return result;
  }

  /// Entering background: persist the live scene and hide shared-grant
  /// derived content (titles/previews) until a fresh verified foreground read.
  Future<MozeSceneSaveResult> onBackground({MozeLiveScene? scene}) async {
    sharedGrants.onBackground();
    final resolved = _resolveScene(scene);
    MozeSceneSaveResult result;
    if (resolved == null) {
      result = const MozeSceneSaveResult(MozeSceneSaveStatus.skipped,
          reason: 'no-scene');
    } else {
      result = await recordLeave(scene: resolved);
    }
    _notify();
    return result;
  }

  void onForeground() {
    sharedGrants.onForeground();
    _notify();
  }

  MozeRestoreResult _suppressed(String scope, MozeRestoreOutcome outcome) {
    final result = MozeRestoreResult(outcome, scope: scope);
    _lastRestore = result;
    _notify();
    return result;
  }

  /// Restore the saved scene for [scope]. Passive calls (explicit=false) lose
  /// to a manual choice, a pending explicit notification/deep link, newer
  /// input, or a workspace change that happened before or during the await.
  Future<MozeRestoreResult> restoreFor(
    String scope, {
    String? currentGrant,
    String? Function()? liveGrant,
    bool explicit = false,
    bool Function(MozeWorkspaceResumeEntry entry)? isAccessValidCheck,
  }) async {
    if (!_validScope(scope)) {
      return MozeRestoreResult(MozeRestoreOutcome.none, scope: scope);
    }
    final accessCheck = isAccessValidCheck ?? isAccessValid;
    final grantAtStart =
        currentGrant ?? liveGrant?.call() ?? liveGrantProvider?.call();
    if (!explicit) {
      if (hasPendingExplicit) {
        return _suppressed(scope, MozeRestoreOutcome.supersededByExplicitTarget);
      }
      if (_inputRevision > 0 && _inputScope == scope) {
        return _suppressed(scope, MozeRestoreOutcome.supersededByNewerInput);
      }
    }
    final startActive = activeScope;
    if (startActive != null && startActive != scope) {
      return _suppressed(
        scope,
        _manualScope != null && _manualScope != scope
            ? MozeRestoreOutcome.supersededByManualChoice
            : MozeRestoreOutcome.scopeChanged,
      );
    }
    if (startActive == null &&
        !explicit &&
        _manualScope != null &&
        _manualScope != scope) {
      return _suppressed(scope, MozeRestoreOutcome.supersededByManualChoice);
    }
    final startManual = _manualRevision;
    final startExplicit = _explicitRevision;
    final startInput = _inputRevision;
    final startScopeRevision = _scopeRevision;
    final store = _storeFor(scope);
    MozeResumeDecision decision;
    try {
      decision = await store.restore(
        now: clock(),        currentShareGrantId: grantAtStart,
        isAccessValid: accessCheck,
      );
    } catch (_) {
      return MozeRestoreResult(MozeRestoreOutcome.none, scope: scope);
    }
    // Priority fencing after the async load: an old request can never pull a
    // person who already chose another workspace back to an offline Mac.
    if (_manualRevision != startManual) {
      return _suppressed(scope, MozeRestoreOutcome.supersededByManualChoice);
    }
    if (!explicit &&
        (_explicitRevision != startExplicit || hasPendingExplicit)) {
      return _suppressed(scope, MozeRestoreOutcome.supersededByExplicitTarget);
    }
    if (!explicit && _inputRevision != startInput) {
      return _suppressed(scope, MozeRestoreOutcome.supersededByNewerInput);
    }
    final nowActive = activeScope;
    if (nowActive != null && nowActive != scope) {
      return _suppressed(
        scope,
        _scopeRevision != startScopeRevision &&
                _manualScope != null &&
                _manualScope != scope
            ? MozeRestoreOutcome.supersededByManualChoice
            : MozeRestoreOutcome.scopeChanged,
      );
    }
    if (decision.status == MozeResumeStatus.accessExpired) {
      final result =
          MozeRestoreResult(MozeRestoreOutcome.accessExpired, scope: scope);
      _lastRestore = result;
      _notify();
      return result;
    }
    final plan = decision.plan;
    if (decision.status != MozeResumeStatus.resume || plan == null) {
      final result = MozeRestoreResult(MozeRestoreOutcome.none, scope: scope);
      _lastRestore = result;
      _notify();
      return result;
    }
    if (plan.entry.isShared) {
      final grantNow =
          liveGrant?.call() ?? liveGrantProvider?.call() ?? grantAtStart;
      final expires = plan.entry.shareExpiresAtMs;
      final expired =
          expires != null && expires <= clock().millisecondsSinceEpoch;
      final denied = accessCheck != null && !accessCheck(plan.entry);
      if (grantNow != plan.entry.shareGrantId || expired || denied) {
        await store.forget();
        final result =
            MozeRestoreResult(MozeRestoreOutcome.accessExpired, scope: scope);
        _lastRestore = result;
        _notify();
        return result;
      }
    }
    if (!plan.entry.hasReadingPosition) {
      final result = MozeRestoreResult(MozeRestoreOutcome.none, scope: scope);
      _lastRestore = result;
      _notify();
      return result;
    }
    if (explicit && _explicitRevision == startExplicit) {
      _explicitHandledRevision = _explicitRevision;
      _pendingExplicitScope = null;
    }
    final result =
        MozeRestoreResult(MozeRestoreOutcome.resume, scope: scope, plan: plan);
    _lastRestore = result;
    _notify();
    return result;
  }

  /// Whether the current workspace has a valid reading scene to continue.
  /// Shared scenes require the exact live grant and an unexpired timestamp.
  bool shouldShowContinue(String scope, {String? currentGrant}) {
    if (!_validScope(scope)) return false;
    final active = activeScope;
    if (active != null && active != scope) return false;
    if (_lastRestore?.scope == scope &&
        _lastRestore?.outcome == MozeRestoreOutcome.accessExpired) {
      return false;
    }
    final entry = _storeFor(scope).cachedEntry;
    if (entry == null || !entry.hasReadingPosition) return false;
    if (entry.isShared) {
      final grant = currentGrant ?? liveGrantProvider?.call();
      if (grant == null || grant != entry.shareGrantId) return false;
      final expires = entry.shareExpiresAtMs;
      if (expires != null && expires <= clock().millisecondsSinceEpoch) {
        return false;
      }
      final check = isAccessValid;
      if (check != null && !check(entry)) return false;
    }
    return true;
  }

  /// Complete card data for the current workspace, or null when no valid
  /// scene exists. Expired/revoked/hidden shared grants expose neither peer
  /// conversation names nor thumbnails.
  MozeResumeCardModel? resumeCard(
    String scope, {
    String? conversationTitle,
    String? thumbnailRef,
    String? currentGrant,
  }) {
    if (!hasValidContinue(scope, currentGrant: currentGrant)) return null;
    final entry = _storeFor(scope).cachedEntry;
    if (entry == null) return null;
    if (entry.isShared) {
      final state = sharedGrants.state;
      if (state != MozeSharedAccessState.none) {
        final live = state == MozeSharedAccessState.active &&
            sharedGrants.deviceId == entry.deviceId &&
            sharedGrants.grantId == entry.shareGrantId;
        if (!live) return null;
      }
    }
    return MozeResumeCardModel(
      scope: scope,
      plan: MozeResumePlan(entry),
      conversationTitle: conversationTitle,
      thumbnailRef: thumbnailRef,
      shared: entry.isShared,
    );
  }

  bool hasValidContinue(String scope, {String? currentGrant}) =>
      shouldShowContinue(scope, currentGrant: currentGrant);

  /// Clear only the current workspace's reading position. Conversations,
  /// drafts, files, tasks and other workspaces' scenes are never touched.
  Future<bool> clearReading(String scope) async {
    if (!_validScope(scope)) return false;
    final active = activeScope;
    if (active != null && active != scope) return false;
    final store = _storeFor(scope);
    await store.ensureLoaded();
    if (store.cachedEntry == null) return false;
    await store.forget();
    if (_lastRestore?.scope == scope) _lastRestore = null;
    _notify();
    return true;
  }

  /// Revoke/unpair/expire/device-change of a shared grant clears derived
  /// shared content and any stored scene bound to that device/grant while
  /// leaving local workspace data untouched.
  Future<void> revokeShared({
    String? deviceId,
    String? grantId,
    MozeSharedInvalidation reason = MozeSharedInvalidation.revoked,
  }) async {
    sharedGrants.revoke(deviceId: deviceId, grantId: grantId, reason: reason);
    final scopes = <String>{};
    if (deviceId != null && deviceId.isNotEmpty) scopes.add('mac:$deviceId');
    final everything = deviceId == null && grantId == null;
    for (final row in MozeWorkspaceResumeStore.knownEntries().entries) {
      final entry = row.value;
      if (grantId != null && entry.shareGrantId == grantId) {
        scopes.add(row.key);
      }
      if (deviceId != null &&
          (entry.deviceId == deviceId || row.key == 'mac:$deviceId')) {
        scopes.add(row.key);
      }
      if (everything && entry.isShared && row.key != 'local') {
        scopes.add(row.key);
      }
    }
    for (final scope in scopes) {
      if (!_validScope(scope) || scope == 'local') continue;
      final store = _storeFor(scope);
      await store.ensureLoaded();
      final entry = store.cachedEntry;
      if (entry == null) continue;
      final matchesDevice = deviceId != null &&
          (entry.deviceId == deviceId || scope == 'mac:$deviceId');
      final matchesGrant = grantId != null && entry.shareGrantId == grantId;
      final matchUnsharedDevice = deviceId != null &&
          scope == 'mac:$deviceId' &&
          reason != MozeSharedInvalidation.none;
      final drop = everything
          ? entry.isShared || scope.startsWith('mac:')
          : (matchesDevice || matchesGrant || matchUnsharedDevice);
      if (drop) {
        await store.forget();
        if (_lastRestore?.scope == scope) _lastRestore = null;
      }
    }
    _notify();
  }

  /// Clock in milliseconds for diagnostics without exposing identifiers.
  int get clockNowMs => clock().millisecondsSinceEpoch;
}
