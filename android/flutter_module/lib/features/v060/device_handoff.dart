import 'package:flutter/foundation.dart';
import '../../core/moze_bridge.dart';
import 'source_ref.dart';
import '../../core/moze_diagnostics_log.dart';

enum MozeContinuationUiStatus {
  idle,
  sending,
  waitingPeer,
  accepted,
  needsVerify,
  revoked,
  rejected,
  later,
  failed,
}

class MozeContinuationConsent {
  const MozeContinuationConsent({
    this.includeLocation = true,
    this.includeDraft = false,
    this.includeDocCopy = false,
    this.includeAttachments = false,
  });

  final bool includeLocation;
  final bool includeDraft;
  final bool includeDocCopy;
  final bool includeAttachments;

  Map<String, Object?> toJson() => {
        'includeLocation': includeLocation,
        'includeDraft': includeDraft,
        'includeDocCopy': includeDocCopy,
        'includeAttachments': includeAttachments,
      };
}

class MozeContinuationHandoffRecord {
  const MozeContinuationHandoffRecord({
    required this.handoffId,
    required this.direction,
    required this.deviceId,
    required this.deviceLabel,
    required this.workspaceScope,
    required this.hasSharedWorkspaceAccess,
    required this.location,
    required this.status,
    required this.writeCount,
    required this.updatedAtMs,
    this.createdAtMs,
    this.confirmedAtMs,
    this.draftText,
    this.docTitle,
    this.docMarkdown,
    this.attachments = const [],
  });

  final String handoffId;
  final String direction; // phoneToMac | macToPhone
  final String deviceId;
  final String deviceLabel;
  final String workspaceScope;
  final bool hasSharedWorkspaceAccess;
  final Map<String, Object?> location;
  final String status; // pending | accepted | later | rejected | revoked | expired
  final int writeCount;
  final int updatedAtMs;
  final int? createdAtMs;
  final int? confirmedAtMs;
  final String? draftText;
  final String? docTitle;
  final String? docMarkdown;
  final List<Map<String, Object?>> attachments;

  String get contentSummary {
    final parts = <String>[];
    if (draftText != null && draftText!.isNotEmpty) parts.add('Draft');
    if (docMarkdown != null) parts.add('Doc copy');
    if (attachments.isNotEmpty) parts.add('${attachments.length} attachment(s)');
    if (parts.isEmpty) parts.add('Location only');
    return parts.join(' · ');
  }

  static MozeContinuationHandoffRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['handoffId'];
    final dir = raw['direction'];
    final dev = raw['deviceId'];
    if (id is! String || dir is! String || dev is! String) return null;
    final docCopy = raw['docCopy'] is Map ? raw['docCopy'] as Map : null;
    final rawAttach = raw['attachments'] is List ? raw['attachments'] as List : const [];
    return MozeContinuationHandoffRecord(
      handoffId: id,
      direction: dir,
      deviceId: dev,
      deviceLabel: (raw['deviceLabel'] as String?) ?? dev,
      workspaceScope: (raw['workspaceScope'] as String?) ?? 'local',
      hasSharedWorkspaceAccess: raw['hasSharedWorkspaceAccess'] == true,
      location: raw['location'] is Map
          ? Map<String, Object?>.from(raw['location'] as Map)
          : const {'kind': 'composer'},
      status: (raw['status'] as String?) ?? 'pending',
      writeCount: raw['writeCount'] is num ? (raw['writeCount'] as num).toInt() : 0,
      updatedAtMs: raw['updatedAtMs'] is num
          ? (raw['updatedAtMs'] as num).toInt()
          : (raw['updatedAt'] is num ? (raw['updatedAt'] as num).toInt() : 0),
      createdAtMs: raw['createdAtMs'] is num
          ? (raw['createdAtMs'] as num).toInt()
          : (raw['createdAt'] is num ? (raw['createdAt'] as num).toInt() : null),
      confirmedAtMs: raw['confirmedAtMs'] is num
          ? (raw['confirmedAtMs'] as num).toInt()
          : (raw['confirmedAt'] is num ? (raw['confirmedAt'] as num).toInt() : null),
      draftText: raw['draftText'] is String ? raw['draftText'] as String : null,
      docTitle: docCopy?['title'] is String ? docCopy!['title'] as String : null,
      docMarkdown: docCopy?['markdown'] is String ? docCopy!['markdown'] as String : null,
      attachments: [
        for (final a in rawAttach)
          if (a is Map) Map<String, Object?>.from(a),
      ],
    );
  }
}

/// Manages F5 bidirectional device continuation handoffs and UI 9 in-place status.
/// Never overwrites existing drafts on acceptance, never auto-sends, and clears
/// nothing in the sender's composer when accepted.
class MozeContinuationController extends ChangeNotifier {
  MozeContinuationController._();
  static final MozeContinuationController shared = MozeContinuationController._();

  final List<MozeContinuationHandoffRecord> _items = <MozeContinuationHandoffRecord>[];
  final Map<String, String> _localIndependentDrafts = <String, String>{};
  MozeContinuationUiStatus _lastStatus = MozeContinuationUiStatus.idle;
  String? _lastHandoffId;
  String? _lastDeviceLabel;
  int? _lastVerifiedAtMs;
  String? _lastError;
  int _seq = 0;

  List<MozeContinuationHandoffRecord> get items => List.unmodifiable(_items);
  MozeContinuationUiStatus get lastStatus => _lastStatus;
  String? get lastHandoffId => _lastHandoffId;
  String? get lastDeviceLabel => _lastDeviceLabel;
  int? get lastVerifiedAtMs => _lastVerifiedAtMs;
  String? get lastError => _lastError;

  List<MozeContinuationHandoffRecord> get incomingPending => _items
      .where((i) => i.status == 'pending' || i.status == 'later')
      .toList(growable: false);

  String? independentDraftFor(String key) => _localIndependentDrafts[key];

  Future<MozeContinuationHandoffRecord?> offerHandoff({
    required String deviceId,
    required String deviceLabel,
    required String workspaceScope,
    required bool hasSharedWorkspaceAccess,
    required Map<String, Object?> location,
    required MozeContinuationConsent consent,
    String? draftText,
    Map<String, Object?>? docCopy,
    List<Map<String, Object?>>? attachments,
    String? existingHandoffId,
  }) async {
    if (!hasSharedWorkspaceAccess &&
        (consent.includeDraft || consent.includeAttachments) &&
        !consent.includeDocCopy) {
      _lastStatus = MozeContinuationUiStatus.failed;
      _lastError =
          'Peer lacks access to this workspace; select only location or an authorized document copy.';
      notifyListeners();
      return null;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final handoffId =
        existingHandoffId ?? 'hoff_${mozeSha256Hex('$deviceId|$now|${++_seq}').substring(0, 16)}';
    _lastStatus = MozeContinuationUiStatus.sending;
    _lastHandoffId = handoffId;
    _lastDeviceLabel = deviceLabel;
    _lastError = null;
    notifyListeners();

    final args = <String, Object?>{
      'schemaVersion': 1,
      'handoffId': handoffId,
      'deviceId': deviceId,
      'workspaceScope': workspaceScope,
      'hasSharedWorkspaceAccess': hasSharedWorkspaceAccess,
      'location': location,
      'contentConsent': consent.toJson(),
      if (consent.includeDraft && draftText != null) 'draftText': draftText,
      if (consent.includeDocCopy && docCopy != null) 'docCopy': docCopy,
      if (consent.includeAttachments && attachments != null)
        'attachments': attachments,
    };

    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'offerContinuationHandoff',
        args,
      );
      final rec = MozeContinuationHandoffRecord.fromJson(res?['handoff']);
      if (rec != null) {
        _upsert(rec);
        _lastStatus = rec.status == 'accepted'
            ? MozeContinuationUiStatus.accepted
            : MozeContinuationUiStatus.waitingPeer;
        _lastVerifiedAtMs = DateTime.now().millisecondsSinceEpoch;
        notifyListeners();
        return rec;
      }
      _lastStatus = MozeContinuationUiStatus.needsVerify;
      notifyListeners();
      return null;
    } catch (e) {
      // Dropped receipt / timeout: mark as needsVerify instead of blindly resending!
      _lastStatus = MozeContinuationUiStatus.needsVerify;
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> refreshInbox({required String workspaceScope, String? deviceId}) async {
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'listContinuationHandoffs',
        {
          'workspaceScope': workspaceScope,
          if (deviceId != null) 'deviceId': deviceId,
        },
      );
      final raw = res?['items'] is List ? res!['items'] as List : const [];
      for (final row in raw) {
        final rec = MozeContinuationHandoffRecord.fromJson(row);
        if (rec != null) _upsert(rec);
      }
      notifyListeners();
    } catch (e, st) {
          mozeLog.warn('device_handoff', 'caught exception in device_handoff.notifyListeners', e, st);
        }
  }

  /// Strictly read-only verification after a dropped receipt or interruption.
  Future<MozeContinuationHandoffRecord?> verifyReadOnly({
    required String handoffId,
    required String deviceId,
    required String workspaceScope,
  }) async {
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'verifyContinuationHandoff',
        {
          'handoffId': handoffId,
          'deviceId': deviceId,
          'workspace': workspaceScope,
        },
      );
      final rec = MozeContinuationHandoffRecord.fromJson(res?['handoff']);
      if (rec != null) {
        _upsert(rec);
        _lastVerifiedAtMs = DateTime.now().millisecondsSinceEpoch;
        _lastStatus = switch (rec.status) {
          'accepted' => MozeContinuationUiStatus.accepted,
          'revoked' => MozeContinuationUiStatus.revoked,
          'rejected' => MozeContinuationUiStatus.rejected,
          _ => MozeContinuationUiStatus.waitingPeer,
        };
        _lastError = null;
        notifyListeners();
        return rec;
      }
      return null;
    } catch (e) {
      _lastStatus = MozeContinuationUiStatus.needsVerify;
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  /// Accepts, defers, or rejects an incoming handoff. When accepted and the
  /// receiver already has a draft, saves into an independent draft without
  /// overwriting or auto-sending, and waits if CJK IME is actively composing.
  Future<MozeContinuationHandoffRecord?> respond({
    required MozeContinuationHandoffRecord item,
    required String decision, // accept | later | reject
    required String workspaceScope,
    bool isComposing = false,
  }) async {
    if (decision == 'accept' && isComposing) {
      _lastError = 'Finish or cancel IME composition before inserting handoff text.';
      notifyListeners();
      return null;
    }
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'respondContinuationHandoff',
        {
          'handoffId': item.handoffId,
          'decision': decision,
          'deviceId': item.deviceId,
          'workspace': workspaceScope,
        },
      );
      final rec = MozeContinuationHandoffRecord.fromJson(res?['handoff']);
      if (rec != null) {
        _upsert(rec);
        if (decision == 'accept' && rec.draftText != null) {
          final threadKey = (rec.location['threadId'] as String?) ?? rec.handoffId;
          _localIndependentDrafts['$workspaceScope:$threadKey'] = rec.draftText!;
        }
        notifyListeners();
        return rec;
      }
      return null;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<bool> revoke({
    required String handoffId,
    required String deviceId,
    required String workspaceScope,
  }) async {
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'revokeContinuationHandoff',
        {
          'handoffId': handoffId,
          'deviceId': deviceId,
          'workspace': workspaceScope,
        },
      );
      final rec = MozeContinuationHandoffRecord.fromJson(res?['handoff']);
      if (rec != null) _upsert(rec);
      _lastStatus = MozeContinuationUiStatus.revoked;
      _lastError = null;
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  void _upsert(MozeContinuationHandoffRecord rec) {
    final idx = _items.indexWhere((i) => i.handoffId == rec.handoffId);
    if (idx >= 0) {
      _items[idx] = rec;
    } else {
      _items.insert(0, rec);
    }
  }

  @visibleForTesting
  void seedForTest(MozeContinuationHandoffRecord rec) {
    _upsert(rec);
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _items.clear();
    _localIndependentDrafts.clear();
    _lastStatus = MozeContinuationUiStatus.idle;
    _lastHandoffId = null;
    _lastDeviceLabel = null;
    _lastVerifiedAtMs = null;
    _lastError = null;
  }
}
